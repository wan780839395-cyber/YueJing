import Foundation
import Testing
@testable import ReaderDomain

struct StoryReunionTests {
    @Test func modelRecallClipsAreOnlySourceReferences() throws { try checkStoryRecallClips() }

    @Test func forkedReunionGetsOnlyItsPastInConfirmedRequest() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let root = try await f.service.startStory(book: book, roleKind: .original, roleName: "巡尺人", premise: "")
        var cfg = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!, model: "fixture")
        cfg.runtime.contextTurnLimit = 8
        let common = "阿瓷把封蜡压成一枚弯月。", secret = "我听阿瓷说，《潮尺录》藏在木箱中。", alt = "阿瓷把竹签横在井沿。"
        let intro = "灯芯爆了一下。", action = "我把空碗往前推了一寸。"
        let fact = StoryMemoryFact(kind: "knowledge", subject: "我｜转述｜阿瓷｜《潮尺录》藏在木箱中", value: "听闻未证", evidence: secret)
        func response(_ text: String, clip: String? = nil, changes: [StoryMemoryFact] = []) throws -> String {
            var raw = text + StoryMemoryProtocol.marker + String(decoding: try JSONEncoder().encode(changes), as: UTF8.self)
            if let clip { raw += "\n<YJ_RECALL_V1>\n" + String(decoding: try JSONEncoder().encode([["entity":"阿瓷", "quote":clip]]), as: UTF8.self) }
            return raw
        }
        func turn(_ branch: StorySession, _ count: Int, _ raw: String) async throws {
            let d = try await f.service.prepareStoryGeneration(session: branch, expectedCount: count, action: "我抬起头。", configuration: cfg)
            _ = try await f.service.runConfirmedStoryGeneration(d) { _,_ in raw }
        }
        try await turn(root, 0, response(intro + common, clip: common))
        try await turn(root, 1, response(secret, clip: secret, changes: [fact]))
        let child = try await f.service.forkStory(sessionID: root.id, after: 1, expectedCount: 2)
        #expect(child.id != root.id && child.forkSequence == 1 && child.opening == root.opening)
        try await turn(child, 1, response(alt, clip: alt))
        for branch in [root, child] {
            for count in 2..<22 { try await turn(branch, count, response("盐花又结了薄薄一层。")) }
            try await turn(branch, 22, response("阿瓷从长街的另一头走来。"))
        }
        let reopened = LibraryService(store: try LibraryStore(root: f.managed))
        let saved = try await reopened.store.storySessions()
        for (id, own, forbidden) in [(root.id, secret, alt), (child.id, alt, secret)] {
            let branch = try #require(saved.first { $0.id == id })
            let d = try await reopened.prepareStoryGeneration(session: branch, expectedCount: 23, action: action, configuration: cfg)
            let refs = d.sceneBrief.entries.filter { $0.layer == .reunionQuote }
            let old = try #require(refs.first { $0.sequence == 1 && $0.text.contains(common) })
            #expect(old.sourceTurnID != nil && old.sourceUTF8Offset == intro.utf8.count)
            #expect(refs.contains { $0.sequence == 2 && $0.text.contains(own) })
            #expect(!refs.contains { $0.text.contains(forbidden) })
            #expect(d.sceneBrief.entries.contains { $0.layer == .characterKnowledge && $0.holder == "我" && $0.text.contains("潮尺录") } == (id == root.id))
            #expect(!d.sceneBrief.entries.contains { $0.layer == .recentNarration && ($0.text.contains(common) || $0.text.contains(own)) })
            let result = try await reopened.runConfirmedStoryGeneration(d) { _, bytes in
                let obj = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String:Any])
                let actual = try #require(obj["messages"] as? [[String:String]])
                #expect(actual == d.messages.map { ["role":$0.role, "content":$0.content] })
                #expect(actual.last?["content"] == action)
                let packet = actual.compactMap { $0["content"] }.joined(separator: "\n")
                #expect(packet.contains(common) && packet.contains(own) && !packet.contains(forbidden))
                return "瓷碗碰到石台，响了一声。" + StoryMemoryProtocol.marker + "[]"
            }
            #expect(result.sequence == 24)
        }
    }
}
