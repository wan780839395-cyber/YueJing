import Foundation
import Testing
@testable import ReaderDomain

struct StoryWorldBookTimingTests {
    private func start(_ f: EPUBLibraryFixture) async throws -> (StorySession, StoryWorldBookRecord) {
        let cast = StoryCast(playerName: "访客", characterName: "守门人", isPureTavern: true)
        let room = try await f.service.startStory(book: nil, roleKind: .original, roleName: "访客", premise: "",
                                                  profile: cast.applying(to: .init()))
        var entry = StoryWorldBookRecord(sessionID: room.id, keywords: ["signal"], content: "beacon-note", scanDepth: 0)
        var triggers = StoryWorldBook.Triggers()
        triggers.sticky = 1
        entry.triggers = triggers
        try await f.store.saveStoryWorldBookEntry(entry)
        return (room, entry)
    }

    private func prepare(_ f: EPUBLibraryFixture, _ room: StorySession, count: Int, action: String,
                         replacing turn: StoryTurn? = nil) async throws -> StoryGenerationDraft {
        let endpoint = try #require(URL(string: "https://fixture.invalid/v1/chat/completions"))
        var options = StoryTavernConfiguration()
        options.illustrationMode = .off
        return try await f.service.prepareStoryGeneration(session: room, expectedCount: count, action: action,
            configuration: .init(endpoint: endpoint, model: "fixture"), tavern: options, replacingLatestTurnID: turn?.id)
    }

    private func generate(_ f: EPUBLibraryFixture, _ room: StorySession, count: Int, action: String,
                          replacing turn: StoryTurn? = nil) async throws -> StoryTurn {
        let draft = try await prepare(f, room, count: count, action: action, replacing: turn)
        return try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "回应" }
    }

    private func timers(_ store: LibraryStore, _ room: StorySession, through: Int? = nil,
                        count: Int? = nil) async throws -> [String: Int] {
        let options = try await store.storyTavernConfiguration(for: room.id, request: .init(),
                                                               through: through, expectedCount: count)
        return options.worldBook.lastActivation
    }

    @Test func editedActionCannotReactivateStickyEntryOnRerollOrPop() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let (room, entry) = try await start(f)
        let first = try await generate(f, room, count: 0, action: "signal")
        let preview = try await prepare(f, room, count: 1, action: "wait")
        #expect(String(decoding: preview.body, as: UTF8.self).contains(entry.content))
        let second = try await f.service.runConfirmedStoryGeneration(preview) { _, _ in "回应" }
        #expect(try await timers(f.store, room) == [entry.id: 1])
        _ = try await f.service.editStoryTurn(sessionID: room.id, turnID: first.id, action: "walk", narration: nil, expected: first)
        let reopened = try LibraryStore(root: f.managed)
        #expect(try await timers(reopened, room, through: 1, count: 2).isEmpty)
        let reroll = try await prepare(f, room, count: 2, action: second.action, replacing: second)
        #expect(!String(decoding: reroll.body, as: UTF8.self).contains(entry.content))
        _ = try await f.service.runConfirmedStoryGeneration(reroll) { _, _ in "另一条回应" }
        _ = try await f.service.popLastStoryTurn(sessionID: room.id, expectedCount: 2)
        #expect(try await timers(reopened, room).isEmpty)
    }

    @Test func earlierHitSurvivesLatestActionEditAndDeletedLiveEntryOnFork() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let (room, entry) = try await start(f)
        _ = try await generate(f, room, count: 0, action: "signal")
        _ = try await generate(f, room, count: 1, action: "wait")
        let third = try await generate(f, room, count: 2, action: "signal")
        _ = try await generate(f, room, count: 3, action: "wait")
        #expect(try await timers(f.store, room) == [entry.id: 3])
        // The parent no longer has either activation row. Only the frames
        // still know which timer belongs to the local book at this fork point.
        try await f.store.deleteStoryWorldBookEntry(id: entry.id)
        _ = try await f.service.editStoryTurn(sessionID: room.id, turnID: third.id, action: "walk", narration: nil, expected: third)
        let child = try await f.service.forkStory(sessionID: room.id, after: 3, expectedCount: 4)
        let records = try await f.store.storyWorldBookEntries(sessionID: child.id)
        let copy = try #require(records.first { $0.content == entry.content })
        #expect(copy.id != entry.id)
        #expect(try await timers(f.store, child) == [copy.id: 1])
        #expect(try await timers(f.store, room).isEmpty)
    }

    @Test func laterSwipesKeepIndependentHitsAndReplyOnlyEditsKeepTimers() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let (room, entry) = try await start(f)
        let first = try await generate(f, room, count: 0, action: "signal")
        _ = try await generate(f, room, count: 1, action: "wait")
        let third = try await generate(f, room, count: 2, action: "walk")
        let alternative = try await generate(f, room, count: 3, action: "signal", replacing: third)
        let revised = try await f.service.editStoryTurn(sessionID: room.id, turnID: first.id, action: nil,
                                                       narration: "改写回复", expected: first)
        #expect(try await timers(f.store, room, through: 2, count: 3) == [entry.id: 1])
        #expect(try await timers(f.store, room) == [entry.id: 3])
        _ = try await f.service.editStoryTurn(sessionID: room.id, turnID: revised.id, action: "wait",
                                             narration: nil, expected: revised)
        #expect(try await timers(f.store, room) == [entry.id: 3])
        let older = try await f.service.selectStoryReply(0, sessionID: room.id, expected: alternative)
        #expect(try await timers(f.store, room).isEmpty)
        _ = try await f.service.selectStoryReply(1, sessionID: room.id, expected: older)
        #expect(try await timers(f.store, room) == [entry.id: 3])
    }

    @Test func editingOneCandidatePreservesItsSiblingAtTheSameSequence() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let (room, entry) = try await start(f)
        let first = try await generate(f, room, count: 0, action: "signal")
        let other = try await generate(f, room, count: 1, action: "signal again", replacing: first)
        let revised = try await f.service.editStoryTurn(sessionID: room.id, turnID: other.id, action: "walk",
                                                       narration: nil, expected: other)
        #expect(try await timers(f.store, room).isEmpty)
        let restored = try await f.service.selectStoryReply(0, sessionID: room.id, expected: revised)
        #expect(restored.action == first.action)
        #expect(try await timers(f.store, room) == [entry.id: 1])
        _ = try await f.service.selectStoryReply(1, sessionID: room.id, expected: restored)
        #expect(try await timers(f.store, room).isEmpty)
    }
}
