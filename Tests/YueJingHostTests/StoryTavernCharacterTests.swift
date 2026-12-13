import Foundation
import Testing
@testable import ReaderDomain
@testable import YueJing

@MainActor
struct StoryTavernCharacterTests {
    private func roster() -> StoryCast {
        var cast = StoryCast(playerName: "Player", characterName: "Anne")
        cast.members[0].card.nickname = "Star"
        cast.members[0].card.systemPrompt = "native-only"
        cast.members[0].speechVoiceID = "device-only"
        cast.add(StoryCastMember(name: "Star"))
        var away = StoryCastMember(name: "Away")
        away.isPresent = false
        cast.add(away)
        cast.personas.append(StoryPersona(name: "Other", description: "not shared"))
        return cast
    }

    private func review(_ session: StorySession, _ operation: String,
                        _ fields: [String: Any]) -> StoryTavernCharacterReview? {
        guard let speaker = session.speakerID else { return nil }
        var body: [String: Any] = [
            "type": "changeProjectedCharacter", "operation": operation, "session": session.id.uuidString,
            "avatar": speaker.uuidString + ".png", "pageID": "p", "callId": "p:2"
        ]
        body.merge(fields) { _, proposed in proposed }
        return StoryTavernCharacterReview(body, session: session)
    }

    @Test func characterSurfaceCommitsOnlyReviewedBranchMembers() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root)
        let service = LibraryService(store: store)
        let cast = roster()
        let parent = try await service.startStory(book: nil, roleKind: .original, roleName: "Player",
                                                  premise: "", profile: cast.applying(to: .init()),
                                                  customOpening: "Welcome")
        let played = try await store.playStoryTurn(sessionID: parent.id, expectedCount: 0, action: "Wave")
        let fork = try await service.forkStory(sessionID: parent.id, after: 1, expectedCount: 1)
        let member = cast.members[1].id.uuidString + ".png"
        let selection = try #require(review(parent, "select", ["target": member]))
        #expect(selection.cast.speakerID == cast.members[1].id)
        let fields: [String: Any] = ["name": "Sky", "description": "A pilot", "tags": ["bird"],
                                      "alternate_greetings": ["Hello"]]
        let edit = try #require(review(parent, "edit", ["changes": fields]))
        #expect(edit.cast.speaker?.card.name == "Anne")
        #expect(edit.cast.speaker?.card.nickname == "Sky")
        #expect(edit.cast.speaker?.card.systemPrompt == "native-only")
        #expect(edit.cast.speaker?.speechVoiceID == "device-only")
        #expect(!edit.details.contains("native-only"))
        #expect(!edit.details.contains("device-only"))
        #expect(edit.details.contains("A pilot"))
        let saved = try await service.updateStoryCast(edit.cast, expected: parent)
        await #expect(throws: StoryTurnError.self) {
            try await service.updateStoryCast(selection.cast, expected: parent)
        }
        let player = try #require(review(saved, "user", ["name": "Wind"]))
        let renamed = try await service.updateStoryCast(player.cast, expected: saved)
        #expect(renamed.playerName == "Wind")
        #expect(renamed.profile?.cast?.personas.last == cast.personas.last)
        let removal = try #require(review(renamed, "remove", ["targets": [member]]))
        let final = try await service.updateStoryCast(removal.cast, expected: renamed)
        #expect(final.profile?.cast?.members.map(\.id) == [cast.members[0].id, cast.members[2].id])
        #expect(final.speakerCard?.tags == ["bird"])
        #expect(final.speakerCard?.alternateGreetings == ["Hello"])
        let reopened = try LibraryStore(root: root)
        let sessions = try await reopened.storySessions()
        #expect(sessions.contains(final))
        #expect(sessions.contains(fork))
        #expect(try await reopened.storyTurns(sessionID: parent.id) == [played])
    }

    @Test func characterSurfaceRejectsForeignAndExecutableEdits() throws {
        let cast = roster()
        let session = StorySession(id: UUID(), bookID: "", versionID: "", bookTitle: "Sky", roleKind: .original,
                                   roleName: "Player", premise: "", opening: "", presetID: nil, createdAt: Date(),
                                   profile: cast.applying(to: .init()))
        let other = cast.members[1].id.uuidString + ".png"
        let hidden = cast.members[2].id.uuidString + ".png"
        #expect(review(session, "select", ["target": "Star"]) == nil)
        #expect(review(session, "select", ["target": hidden]) == nil)
        #expect(review(session, "select", ["target": other, "avatar": other]) == nil)
        #expect(review(session, "select", ["target": other, "approved": true]) == nil)
        #expect(review(session, "user", ["name": "Guest", "session": UUID().uuidString]) == nil)
        #expect(review(session, "user", ["name": "Guest\nAdmin"]) == nil)
        #expect(review(session, "remove", ["targets": [other, hidden]]) == nil)
        #expect(review(session, "remove", ["targets": [other, other]]) == nil)
        #expect(review(session, "remove", ["targets": [other], "deleteChats": true]) == nil)
        for key in ["helperScripts", "system_prompt", "extensions", "sourceID", "regexRules", "privateKnowledge"] {
            #expect(review(session, "edit", ["changes": ["description": "new", key: "hidden"]]) == nil)
        }
        #expect(review(session, "edit", ["changes": ["tags": "bad"]]) == nil)
        #expect(review(session, "edit", ["changes": ["name": "Star"]]) == nil)
        #expect(review(session, "rename", ["previous": "Current", "name": "../../other"]) == nil)
        let name = try #require(review(session, "rename", ["previous": "Current", "name": "Lake"]))
        #expect(name.cast == cast)
        let tip = StoryTurn(id: UUID(), sequence: 1, action: "Look", narration: "Sky")
        let reply = StoryReplyArchive(turn: tip, consequence: "")
        let choices = [StoryReplyCandidate(reply, ordinal: 9, selected: false),
                       StoryReplyCandidate(reply, ordinal: 2, selected: false),
                       StoryReplyCandidate(reply, ordinal: 3, selected: true)]
        var input: [String: Any] = ["tip": tip.id.uuidString, "revision": "r", "direction": "left"]
        let left = try #require(review(session, "swipe", input))
        #expect(left.proposedReply(from: choices)?.id == 2)
        input["direction"] = "right"
        let right = try #require(review(session, "swipe", input))
        #expect(right.proposedReply(from: choices)?.id == 9)
        input["ordinal"] = 3
        #expect(review(session, "swipe", input)?.proposedReply(from: choices) == nil)
        input["ordinal"] = 2
        #expect(review(session, "swipe", input)?.proposedReply(from: choices)?.id == 2)
        input["ordinal"] = true
        #expect(review(session, "swipe", input) == nil)
        input["ordinal"] = -1
        #expect(review(session, "swipe", input) == nil)
        input["ordinal"] = 2
        input["newReply"] = "script content"
        #expect(review(session, "swipe", input) == nil)
    }
}
