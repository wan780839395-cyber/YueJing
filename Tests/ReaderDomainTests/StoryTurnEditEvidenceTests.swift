import Foundation
import Testing
@testable import ReaderDomain

struct StoryTurnEditEvidenceTests {
    @Test func temporaryRecallNeverBorrowsAThoughtOrAnImagePromptAsEvidence() {
        let evidence = "甲拿着钥匙。"
        let fact = StoryMemoryFact(kind: "possession", subject: "钥匙", value: "甲", evidence: evidence)
        #expect(StoryMemoryProtocol.pendingFacts(evidence) == [fact])
        #expect(StoryMemoryProtocol.pendingFacts(evidence + evidence).isEmpty)
        #expect(StoryMemoryProtocol.pendingFacts(evidence + "尾句未完").isEmpty)
        let hidden = [
            "<think_nya>灯灭了。\(evidence)</think_nya>",
            "<thinking>传闻有误。</thinking>",
            "[img: [close-up] 灯灭了。\(evidence)]",
            StoryImageTagParser.tag(for: "影子] 灯灭了。" + evidence),
            "<!-- 灯灭了。" + evidence + " -->"
        ]
        for block in hidden {
            #expect(StoryMemorySource(block).text.isEmpty)
            #expect(StoryMemoryProtocol.pendingFacts(block).isEmpty)
            #expect(StoryMemoryProtocol.pendingFacts(block + evidence) == [fact])
            #expect(StoryMemoryProtocol.pendingFacts("甲拿着" + block + "钥匙。").isEmpty)
        }
        let front = "🌧️甲走过街口。"
        let markup = "<details><summary>选项</summary>\(evidence)</details><div>\(evidence)</div>"
        let story = front + markup + evidence + "<div>不完整"
        #expect(StoryFrontendBlockParser.literalProse(in: story) == [front, evidence])
        let projected = StoryMemorySource(story)
        #expect(projected.text == front + "\n" + evidence)
        let visible = (projected.text as NSString).range(of: evidence)
        #expect(projected.containsOriginal(evidence, at: visible, narration: story))
        for prompt in hidden[2...3] {
            #expect(StoryFrontendBlockParser.narrativeProse(in: front + prompt + evidence) == front + evidence)
        }
        let open = "[img: [close-up] 灯灭了。" + evidence
        #expect(StoryFrontendBlockParser.narrativeProse(in: front + open) == front)
        #expect(StoryMemorySource(open).text.isEmpty)
        #expect(StoryMemoryProtocol.pendingFacts(open).isEmpty)
    }

    @Test func controlCleanupKeepsVerifiedRepairThroughReopenButAStoryEditRetiresIt() async throws {
        let fixture = try EPUBLibraryFixture()
        defer { fixture.remove() }
        let cast = StoryCast(playerName: "我", mode: .roleplay, isPureTavern: false)
        let room = try await fixture.service.startStory(book: nil, roleKind: .original, roleName: "我", premise: "",
                                                        profile: cast.applying(to: .init()), title: "灯市")
        let config = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!, model: "offline")
        let draft = try await fixture.service.prepareStoryGeneration(session: room, expectedCount: 0, action: "跟上",
                                                                      configuration: config, preset: nil)
        let story = "林月来到石桥。\n[img: moonlight]\n<think_nya>未公开\u{7}</think_nya>"
        let turn = try await fixture.service.runConfirmedStoryGeneration(draft) { _, _ in
            story + StoryMemoryProtocol.marker + "{broken"
        }
        let pending = try await fixture.store.storyMemoryPending(sessionID: room.id)
        try #require(pending.map(\.id) == [turn.id])
        let repair = try await fixture.service.prepareStoryMemoryRepair(sessionID: room.id, turnID: turn.id,
                                                                        configuration: config)
        let receipt = try await fixture.service.runConfirmedMemoryRepair(repair) { _, _ in
            #"[{"kind":"location","subject":"林月","value":"石桥","evidence":"林月来到石桥。"}]"#
        }
        #expect(receipt.complete && receipt.verifiedCount == 1)
        let cleaned = StoryProseControls.cleaned(turn.narration)
        #expect(cleaned != turn.narration && cleaned.contains("[img: moonlight]"))
        let edited = try await fixture.service.editStoryTurn(sessionID: room.id, turnID: turn.id, action: nil,
                                                              narration: cleaned, expected: turn)
        let fresh = try LibraryStore(root: fixture.managed)
        #expect(try await fresh.storyTurns(sessionID: room.id) == [edited])
        #expect(try await fresh.storyMemoryPending(sessionID: room.id).isEmpty)
        let context = try await fresh.storyMemoryContext(sessionID: room.id, action: "林月", recentStart: 1)
        #expect(context.entries.contains { $0.text.contains("石桥") && $0.sequence == 1 })

        _ = try await fixture.service.editStoryTurn(sessionID: room.id, turnID: edited.id, action: nil,
                                                     narration: "林月来到北门。", expected: edited)
        let changed = try await fresh.storyMemoryContext(sessionID: room.id, action: "林月", recentStart: 1)
        #expect(!changed.entries.contains { $0.text.contains("石桥") })
    }

    @Test func cosmeticEditDoesNotUpgradeAPartialJobOrMoveClipsToUnverifiedOffsets() {
        let quote = "林月来到石桥。"
        let prior = "<think_nya>旧记</think_nya>" + quote
        let turn = StoryTurn(id: UUID(), sequence: 2, action: "跟上", narration: prior, modelName: "offline")
        let fact = StoryMemoryFact(kind: "location", subject: "林月", value: "石桥", evidence: quote)
        let clip = StoryRecallClip(entity: "林月", quote: quote, byteStart: prior.utf8.count - quote.utf8.count)
        var archive = StoryReplyArchive(turn: turn, consequence: prior, job: "pending", facts: [fact], clips: [clip])
        archive.revise(action: nil, narration: quote)
        #expect(archive.job == "pending" && archive.facts == [fact])
        #expect(archive.clips.isEmpty)
        archive.revise(action: nil, narration: "听说林月来到石桥。")
        #expect(!archive.facts.contains(fact))
    }
}
