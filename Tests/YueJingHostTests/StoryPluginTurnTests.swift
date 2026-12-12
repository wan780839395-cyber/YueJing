import Foundation
import Testing
@testable import ReaderDomain
@testable import YueJing

@MainActor
@Suite(.serialized)
struct StoryPluginTurnTests {
    private func room(group: Bool = false) -> StorySession {
        var cast = StoryCast(playerName: "Lee", characterName: "Anne", isPureTavern: true)
        if group { cast.add(StoryCastMember(name: "Pat")) }
        return StorySession(id: UUID(), bookID: "", versionID: "", bookTitle: "Field notes", roleKind: .original,
            roleName: "Lee", premise: "", opening: "", presetID: nil, createdAt: Date(),
            profile: cast.applying(to: .init()))
    }

    private func body(_ room: StorySession) -> [String: Any] {
        ["type": "generatePluginTurn", "session": room.id.uuidString, "pageID": "p", "callId": "p:3",
         "tip": NSNull(), "revision": "1", "generationType": "normal", "forceGroup": false, "action": "Ask"]
    }

    @Test func pluginCannotSupplyCredentialsAProviderAnApprovalOrAnotherBranch() {
        let session = room()
        func parse(_ fields: [String: Any]) -> StoryPluginTurnRequest.Input? {
            let merged = body(session).merging(fields, uniquingKeysWith: { _, new in new })
            return .init(merged, sessionID: session.id, pageID: "p")
        }
        #expect(parse([:])?.action == "Ask")
        for key in ["profile", "headers", "model", "endpoint", "approved", "proposed"] {
            #expect(parse([key: "untrusted"]) == nil)
        }
        #expect(parse(["session": UUID().uuidString]) == nil)
        #expect(parse(["callId": "previous:1"]) == nil)
        #expect(parse(["generationType": "continue", "action": ""]) == nil)
        #expect(parse(["generationType": "quiet"]) == nil)
    }

    @Test func pluginTurnNeedsTheVisibleGroupAndExactTipAndCanBeClaimedOnce() throws {
        let session = room(group: true)
        var payload = body(session)
        payload["forceGroup"] = true
        let valid = try #require(StoryPluginTurnRequest.Input(payload, sessionID: session.id, pageID: "p"))
        var callbacks = 0
        let request = StoryPluginTurnRequest(input: valid, session: session, expected: []) { _, _ in callbacks += 1 }
        let different = StoryTurn(id: UUID(), sequence: 1, action: "Knock", narration: "Wait")
        #expect(!request.claim(session, turns: [different]))
        #expect(!request.claim(room(), turns: []))
        #expect(request.claim(session, turns: []))
        #expect(!request.claim(session, turns: []))
        request.cancel()
        request.end(result: "late")
        #expect(callbacks == 1 && request.finished)
        let single = room()
        payload["session"] = single.id.uuidString
        let other = try #require(StoryPluginTurnRequest.Input(payload, sessionID: single.id, pageID: "p"))
        let refused = StoryPluginTurnRequest(input: other, session: single, expected: []) { _, _ in }
        #expect(!refused.claim(single, turns: []))
    }

    @Test func onlyTheMatchingDraftCanApproveAndCancellationSettlesTheWait() async throws {
        let session = room()
        let input = try #require(StoryPluginTurnRequest.Input(body(session), sessionID: session.id, pageID: "p"))
        let endpoint = try #require(URL(string: "https://example.invalid/v1/chat/completions"))
        let draft = try StoryGenerationBuilder.prepare(session: session, turns: [], preset: nil, action: "Ask",
            configuration: .init(endpoint: endpoint, model: "fixture"))
        for approve in [true, false] {
            let request = StoryPluginTurnRequest(input: input, session: session, expected: []) { _, _ in }
            #expect(request.claim(session, turns: []))
            let decision = Task { @MainActor in
                guard request.draft?.id == draft.id else { request.cancel(); return false }
                request.approve(UUID())
                let untouched = request.draft?.id == draft.id
                if approve { request.approve(draft.id) } else { request.cancel() }
                return untouched
            }
            let accepted = await request.review(draft)
            let exact = await decision.value
            #expect(exact)
            #expect(accepted == approve && request.draft == nil)
            request.end()
        }
    }
}
