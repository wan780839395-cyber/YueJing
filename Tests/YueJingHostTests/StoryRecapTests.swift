import Foundation
import Testing
@testable import ReaderDomain
@testable import YueJing

struct StoryRecapTests {
    private func room() -> StorySession {
        StorySession(id: UUID(), bookID: "", versionID: "", bookTitle: "Moon", roleKind: .original,
                     roleName: "云", premise: "", opening: "", presetID: nil, createdAt: Date())
    }

    @Test func recapSearchesRenderedHistoryBySpeakerAndActWithoutExposingNotes() async throws {
        let session = room()
        let turns = [
            StoryTurn(id: UUID(), sequence: 1, action: "回家", narration: "<think>私语</think>门开了<summary>抵达故乡</summary>",
                      envelope: .init(kind: .pair, player: "Alix", speaker: "月")),
            StoryTurn(id: UUID(), sequence: 2, action: "隐藏", narration: "<summary>私语</summary>", envelope: .init(kind: .pair, hidden: true)),
            StoryTurn(id: UUID(), sequence: 3, action: "", narration: "<summary>私语</summary>", envelope: .init(kind: .system)),
            StoryTurn(id: UUID(), sequence: 4, action: "私语", narration: "", envelope: .init(kind: .ooc)),
            StoryTurn(id: UUID(), sequence: 5, action: "", narration: "日落<think><summary>私语</summary>",
                      envelope: .init(kind: .narrator))
        ]
        let pipeline = StoryRegexPipeline([try .init(.display, pattern: "门开了", replacement: "钟响了")])
        let index = try await StoryRecapIndex.build(session: session, turns: turns, pipeline: pipeline)
        #expect(index.entries.map(\.sequence) == [1, 5])
        #expect(StoryTurnSummaryRecap.entries(from: turns).map(\.text) == ["抵达故乡"])
        let all = try await index.matches(.init())
        #expect(all.map(\.id) == [turns[4].id, turns[0].id])
        let byName = try await index.matches(.init(query: "alix"))
        #expect(byName.first?.entry.sequence == 1 && byName.first?.fromSummary == true)
        let byNumber = try await index.matches(.init(query: " 5 "))
        #expect(byNumber.first?.entry.speakers == "旁白")
        let visible = try await index.matches(.init(query: "钟响"))
        #expect(visible.first?.hit == "钟响" && visible.first?.fromSummary == false)
        for query in ["私语", "门开了", "隐藏"] {
            let hits = try await index.matches(.init(query: query))
            #expect(hits.isEmpty)
        }
        let summaries = try await index.matches(.init(summariesOnly: true))
        #expect(summaries.map(\.id) == [turns[0].id])
        let prose = try await index.matches(.init(query: "钟响", summariesOnly: true))
        #expect(prose.isEmpty)
    }

    @Test func longLateHitStaysInContextAndTargetCannotJumpAcrossBranches() async throws {
        let session = room()
        let prior = String(repeating: "🧑🏿‍🚀", count: 180)
        let turn = StoryTurn(id: UUID(), sequence: 12, action: prior + "Ｒiver🌙", narration: "")
        let index = try await StoryRecapIndex.build(session: session, turns: [turn], pipeline: .init())
        let matches = try await index.matches(.init(query: "river"))
        let only = try #require(matches.first)
        #expect(only.leading == "…" + String(prior.suffix(26)))
        #expect(only.hit == "Ｒiver" && only.trailing == "🌙")
        let target = StoryRecapTarget(sessionID: session.id, turnID: turn.id)
        #expect(target.isPresent(in: session.id, turns: [turn]))
        #expect(!target.isPresent(in: UUID(), turns: [turn]))
        #expect(!target.isPresent(in: session.id, turns: []))
        let hidden = StoryTurn(id: turn.id, sequence: 12, action: "", narration: "", envelope: .init(kind: .assistant, hidden: true))
        #expect(!target.isPresent(in: session.id, turns: [hidden]))
    }
}
