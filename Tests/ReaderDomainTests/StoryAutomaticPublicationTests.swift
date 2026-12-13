import Foundation
import Testing
@testable import ReaderDomain

struct StoryAutomaticPublicationTests {
    private struct Plugin: StoryRecurringTask {
        func summary(for turn: StoryTurn, sessionID: UUID) async -> String? {
            "PLUGIN_\(turn.sequence)"
        }
    }

    private actor Probe {
        private(set) var calls = 0
        func reply() -> String {
            calls += 1
            return #"{"summary":"SAVED_STAGE"}"#
        }
    }

    private func makeRoom(_ fixture: EPUBLibraryFixture) async throws -> StorySession {
        let cast = StoryCast(playerName: "访客", characterName: "守门人", isPureTavern: false)
        return try await fixture.service.startStory(book: nil, roleKind: .original, roleName: "访客", premise: "",
                                                     profile: cast.applying(to: .init()), title: "渡船")
    }

    private func makeEnvironment() throws -> (StoryModelConfiguration, StoryAutomaticEnvironment) {
        let endpoint = try #require(URL(string: "https://fixture.invalid/v1/chat/completions"))
        let configuration = StoryModelConfiguration(endpoint: endpoint, model: "fixture", directStorySend: true)
        let scheduler = StoryTaskScheduler(policy: .init())
        return (configuration, StoryAutomaticEnvironment(scheduler: scheduler, settings: {
            var settings = StoryWorldSettings()
            settings.enabled = false
            return settings
        }, resolve: { _, _, _ in configuration }))
    }

    @Test(.timeLimit(.minutes(1))) func pausedAutomationCannotBlockAPluginOrTheNextPrompt() async throws {
        let fixture = try EPUBLibraryFixture()
        defer { fixture.remove() }
        let session = try await makeRoom(fixture)
        let id = session.id
        defer {
            StoryWorldJournal.clear(id)
            StoryCharacterVisualStore.clear(sessionID: id)
            StoryContinuityLedgerStore.clear(sessionID: id)
        }
        let service = fixture.service
        let (configuration, environment) = try makeEnvironment()
        let scheduler = environment.scheduler
        let probe = Probe()
        await scheduler.pause(true, sessionID: id)
        // Only a deadlock escape. The assertions concern ordering and requests,
        // not an arbitrary prompt preparation time.
        let rescue = Task {
            try await Task.sleep(for: .seconds(30))
            await scheduler.pause(false, sessionID: id)
        }
        defer { rescue.cancel() }
        var tavern = StoryTavernConfiguration()
        tavern.illustrationMode = .off
        tavern.automaticEnvironment = environment
        tavern.plugins = [StoryRecurringTaskPlugin(every: 1, enabled: true, task: Plugin()),
                          StoryRecurringTaskPlugin(every: 1, enabled: true)]
        func prepare(_ count: Int) async throws -> StoryGenerationDraft {
            try await service.prepareStoryGeneration(session: session, expectedCount: count, action: "看向河面。",
                                                      configuration: configuration, preset: nil, tavern: tavern)
        }
        func play(_ draft: StoryGenerationDraft) async throws -> StoryTurn {
            try await service.runConfirmedStoryGeneration(draft, analysisCompletion: { _, _ in
                await probe.reply()
            }) { _, _ in "渡船向岸边驶来。" }
        }
        let opening = try await prepare(0)
        _ = try await play(opening)
        let until = ContinuousClock.now.advanced(by: .seconds(10))
        var status = await scheduler.snapshot(sessionID: id, turn: 1)
        while status.waiting == 0 && ContinuousClock.now < until {
            try await Task.sleep(for: .milliseconds(10))
            status = await scheduler.snapshot(sessionID: id, turn: 1)
        }
        #expect(status.paused && status.waiting == 1)
        let second = try await prepare(1)
        #expect(second.messages.contains { $0.content.contains("PLUGIN_1") })
        let latest = try await play(second)
        let third = try await prepare(2)
        let text = third.messages.map(\.content).joined(separator: "\n")
        #expect(text.contains("PLUGIN_1") && text.contains("PLUGIN_2"))
        #expect(!text.contains("SAVED_STAGE"))
        let waiting = await scheduler.snapshot(sessionID: id, turn: 1)
        #expect(waiting.paused && waiting.textAttempts == 0)
        #expect(await probe.calls == 0)
        await scheduler.pause(false, sessionID: id)
        let joined = await service.storySummaryDrafts(sessionID: id)
        #expect(await probe.calls == 1)
        #expect(joined.map(\.text) == ["PLUGIN_1", "PLUGIN_2", "SAVED_STAGE"])
        #expect(joined.last?.turnID == latest.id)
        let fresh = try await prepare(2)
        #expect(fresh.messages.contains { $0.content.contains("SAVED_STAGE") })
    }

    @Test func automaticReceiptsCannotRestoreInvalidatedSummaries() async throws {
        let fixture = try EPUBLibraryFixture()
        defer { fixture.remove() }
        let room = try await makeRoom(fixture)
        let id = room.id
        defer {
            StoryWorldJournal.clear(id)
            StoryCharacterVisualStore.clear(sessionID: id)
            StoryContinuityLedgerStore.clear(sessionID: id)
        }
        let store = fixture.store
        let service = fixture.service
        let (configuration, environment) = try makeEnvironment()
        let turn = try await service.writeStoryMessage("船未靠岸。", kind: .assistant, session: room, after: nil)
        await service.scheduleAutomaticAssistance(owner: room, turn: turn, rules: [.init(interval: 1)],
                                                  settings: nil, fallback: configuration, environment: environment) { _, _ in
            #"{"summary":"原船停靠旧码头。"}"#
        }
        let first = await service.storySummaryDrafts(sessionID: id)
        #expect(first.map(\.text) == ["原船停靠旧码头。"])
        // Bypass the service's task cancellation: a committed editor can
        // revoke a summary while the completed task remains in memory.
        let edited = try await store.editStoryTurn(sessionID: id, turnID: turn.id,
                                                    action: nil, narration: "船已改道。")
        #expect(edited.id == turn.id)
        let removed = await service.storySummaryDrafts(sessionID: id)
        let empty = try await service.tavernSummary(sessionID: id, turns: [edited])
        #expect(removed.isEmpty && empty.isEmpty)
        let replacement = try await StoryBranchAnalysis.prepare(turn: edited, interval: 1, sessionID: id, store: store)
        _ = try await replacement.apply(#"{"summary":"后来改去新码头。"}"#, store: store)
        let current = try await service.tavernSummary(sessionID: id, turns: [edited])
        #expect(current == "后来改去新码头。")
        // A manual result for the same ID is not the earlier task's receipt.
        #expect(await service.storySummaryDrafts(sessionID: id).isEmpty)
        _ = try await service.popLastStoryTurn(sessionID: id, expectedCount: 1)
        #expect(try await service.savedStorySummaries(sessionID: id).isEmpty)
        #expect(await service.storySummaryDrafts(sessionID: id).isEmpty)
    }
}
