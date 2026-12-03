import Foundation
import Testing
@testable import ReaderDomain

struct StoryRelayTests {
    typealias C = StoryRelayCorpus

    @Test func originalRelayChecksEvidenceAndChoiceScope() throws {
        try C.checkManifest()
        try checkStoryPerspectiveProjection()
        try checkStoryDraftChoiceEditing()
        let legacy = StoryMemoryFact(kind: "possession", subject: "地图", value: "甲", evidence: "甲拿着地图。")
        #expect(throws: (any Error).self) { try StoryMemoryFact.validate([legacy], narration: legacy.evidence + "有人转述，钟舌不见了。") }
        #expect(StoryMemoryProtocol.localProposal(C.heard) == [C.report])
        #expect(StoryMemoryProtocol.localProposal(C.seen) == [C.sight])
        #expect(StoryActionSuggestions.choices(for: C.firstScene) == [C.suggestion, C.alternative])
        func opening(_ name: String, _ kind: StoryRoleKind, _ text: String) -> [String] {
            let s = StorySession(id: UUID(), bookID: "test", versionID: "v", bookTitle: "样本", roleKind: kind, roleName: name, premise: "", opening: text, presetID: nil, createdAt: Date())
            return StoryActionSuggestions.openingChoices(for: s)
        }
        let excerpt = "我叫纪弦。" + C.firstScene
        #expect(opening("纪弦", .canon, excerpt) == [C.suggestion, C.alternative])
        #expect(opening("阿绫", .canon, excerpt).isEmpty)
        #expect(opening("纪弦", .original, excerpt).isEmpty)
        #expect(opening("纪弦", .canon, C.firstScene).isEmpty)
        for text in [C.heard.replacingOccurrences(of: "我听", with: "阿绫听"), C.heard + "阿朔离开了。", "灯灭了。", "“" + C.heard + "”", C.seen] {
            #expect(StoryActionSuggestions.choices(for: text).isEmpty)
        }
    }

    @Test func editedActionAloneSurvivesAndRelayStaysPrivate() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let a = try await f.service.startStory(book: book, roleKind: .original, roleName: "校钟人", premise: "")
        let b = try await f.service.startStory(book: book, roleKind: .original, roleName: "校钟人", premise: "")
        var cfg = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!, model: "fixture")
        cfg.runtime.contextTurnLimit = 8
        func response(_ text: String, _ fact: StoryMemoryFact) throws -> String {
            text + StoryMemoryProtocol.marker + String(decoding: try JSONEncoder().encode([fact]), as: UTF8.self)
        }
        let first = try await f.service.prepareStoryGeneration(session: a, expectedCount: 0, action: "我走近钟台。", configuration: cfg)
        let reportBody = try response(C.firstScene, C.report)
        let one = try await f.service.runConfirmedStoryGeneration(first) { _,_ in reportBody }
        let choices = StoryActionSuggestions.choices(for: one.narration)
        try #require(choices == [C.suggestion, C.alternative])
        // Distinct draft boundaries: preview only, interrupted after confirming, then edited & completed.
        guard case let .fill(selected) = StoryDraftChoiceEdit.decide(draft: "", choice: choices[0]) else {
            Issue.record("Suggestion did not enter the editable draft"); return
        }
        #expect(StoryDraftChoiceEdit.decide(draft: C.edited, choice: choices[1]) == .offerAppend)
        let dismissed = try await f.service.prepareStoryGeneration(session: a, expectedCount: 1, action: selected, configuration: cfg)
        #expect(dismissed.messages.last?.content == choices[0])
        let beforeCancel = try await f.service.store.storyMemoryContext(sessionID: a.id, action: "核对", recentStart: 1)
        let cancel = try await f.service.prepareStoryGeneration(session: a, expectedCount: 1, action: C.abandoned, configuration: cfg)
        await #expect(throws: CancellationError.self) { try await f.service.runConfirmedStoryGeneration(cancel) { _,_ in throw CancellationError() } }
        #expect(try await f.service.store.storyTurns(sessionID: a.id) == [one])
        let afterCancel = try await f.service.store.storyMemoryContext(sessionID: a.id, action: "核对", recentStart: 1)
        #expect(beforeCancel.entries == afterCancel.entries && beforeCancel.revision == afterCancel.revision)
        let edited = try await f.service.prepareStoryGeneration(session: a, expectedCount: 1, action: C.edited, configuration: cfg)
        let sightBody = try response(C.seen, C.sight)
        let two = try await f.service.runConfirmedStoryGeneration(edited) { _,bytes in
            let object = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            let messages = try #require(object["messages"] as? [[String: String]])
            #expect(messages == edited.messages.map { ["role": $0.role, "content": $0.content] })
            #expect(messages.last?["content"] == C.edited)
            for text in choices + [C.abandoned] { #expect(!messages.contains { $0["content"]?.contains(text) == true }) }
            return sightBody
        }
        #expect(two.action == C.edited && two.narration == C.seen)
        // Move both source turns outside the eight-turn transcript. Only the ledger and bounded
        // historical quotations can carry them into the reopened draft.
        for count in 2..<10 {
            let d = try await f.service.prepareStoryGeneration(session: a, expectedCount: count, action: "我等报时。", configuration: cfg)
            _ = try await f.service.runConfirmedStoryGeneration(d) { _,_ in "钟摆掠过刻线。" + StoryMemoryProtocol.marker + "[]" }
        }
        let reopened = LibraryService(store: try LibraryStore(root: f.managed))
        let draft = try await reopened.prepareStoryGeneration(session: a, expectedCount: 10, action: "我对照两次位置。", configuration: cfg)
        let context = try #require(draft.messages.first { $0.content.hasPrefix("本局已整理的现状") }?.content)
        #expect(context.contains("玩家本人的认知") && context.contains(C.report.subject) && context.contains(C.sight.subject))
        #expect(!context.contains("其他人物的执笔参考"))
        let rows = draft.sceneBrief.entries, knowledge = rows.filter { $0.layer == .characterKnowledge }
        #expect(knowledge.count == 2 && knowledge.allSatisfy { $0.holder == "我" })
        for (seq,fact) in [(1,C.report),(2,C.sight)] {
            #expect(knowledge.contains { $0.sequence == seq && $0.text.contains(fact.subject) && $0.text.contains(fact.value) })
            #expect(rows.contains { $0.layer == .historicalQuote && $0.holder == "我" && $0.text.contains(fact.evidence) })
        }
        #expect(!rows.contains { $0.layer == .branchState || $0.layer == .unresolved })
        let stored = try await reopened.store.storyTurns(sessionID: a.id)
        for text in choices + [C.abandoned] {
            #expect(!stored.contains { $0.action.contains(text) || $0.narration.contains(text) })
            #expect(!draft.messages.contains { $0.content.contains(text) })
        }
        let sibling = try await reopened.prepareStoryGeneration(session: b, expectedCount: 0, action: "我等报时。", configuration: cfg)
        #expect(!sibling.messages.contains { $0.content.contains("雾钟校时簿") })
    }
}
