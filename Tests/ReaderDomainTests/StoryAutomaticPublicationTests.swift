import Foundation
import Testing
@testable import ReaderDomain

extension StoryAutomaticEnvironment {
    /// No selected summary profile in this fixture. Exercise the committed
    /// story fallback without reading a simulator's Keychain or shared budget.
    static func stageFixture() -> Self {
        .init(scheduler: StoryTaskScheduler(policy: .init()), settings: {
            var settings = StoryWorldSettings()
            settings.enabled = false
            return settings
        }, resolve: { kind, _, fallback in
            let started = ProcessInfo.processInfo.systemUptime
            defer {
                print("STAGE_RESOLVE start=\(started) duration=\(ProcessInfo.processInfo.systemUptime - started) qos=\(Task.currentPriority.rawValue)")
            }
            guard kind == .memory, let fallback, fallback.endpoint.host == "fixture.invalid",
                  fallback.directStorySend else { throw StoryModelVaultError.directSendNotApproved }
            let defaults = try #require(UserDefaults(suiteName: "StageFixture." + UUID().uuidString))
            let selection = try StoryModelVault.selectFeatureConfiguration(for: .stageSummary, fallback: fallback,
                                                                           defaults: defaults, readSummary: { nil })
            let selected = try #require(selection)
            try StoryModelVault.verifyAutomaticFallback(selected, fallback: fallback, defaults: defaults, currentChat: { fallback })
            return selected
        })
    }
}

/// Observe the actual scheduler entry while the test's independent reader
/// joins the same background worker a caller of storySummaryDrafts would.
/// The next prompt remains free to run before this reader returns.
func awaitPausedStoryJob(_ service: LibraryService, scheduler: StoryTaskScheduler,
                         sessionID id: UUID, timeout: Duration) async throws -> UUID {
    // A worker returning before scheduling and a watchdog firing during
    // preparation are different failures. Preserve the original time limits.
    enum Observation: Sendable { case inspect, workerEnded, deadline }
    let began = ContinuousClock.now
    print("QUEUE_WATCH start=\(ProcessInfo.processInfo.systemUptime) qos=\(Task.currentPriority.rawValue)")
    let (changes, signal) = AsyncStream<Observation>.makeStream()
    let center = NotificationCenter.default
    let token = center.addObserver(forName: StoryTaskScheduler.didChange, object: nil, queue: nil) { note in
        if note.object as? UUID == id { signal.yield(.inspect) }
    }
    let timer = Task {
        try await Task.sleep(for: timeout)
        _ = signal.yield(.deadline)
    }
    defer {
        timer.cancel()
        center.removeObserver(token)
        signal.finish()
    }
    let reader = Task {
        _ = await service.storySummaryDrafts(sessionID: id)
        _ = signal.yield(.workerEnded)
    }
    // Subscribe before inspecting the snapshot, including already queued work.
    signal.yield(.inspect)
    var reason = "cancelled"
    for await event in changes {
        guard case .inspect = event else { reason = String(describing: event); break }
        let snapshot = await scheduler.snapshot(sessionID: id, turn: 1)
        if let job = snapshot.entries.first(where: { $0.phase == .waiting }) {
            #expect(snapshot.paused && snapshot.waiting == 1 && snapshot.textAttempts == 0)
            #expect(job.automatic && job.turn == 1 && job.attempts == 0)
            print("Paused queue observed in \(began.duration(to: ContinuousClock.now)), purposes: \(job.purposes.map(\.rawValue))")
            return job.id
        }
    }
    let state = await scheduler.snapshot(sessionID: id, turn: 1)
    let elapsed = began.duration(to: ContinuousClock.now)
    let pending = try? await service.pendingStoryAssistance(sessionID: id)
    Issue.record("No paused job (\(reason), \(elapsed)). Registered: \(pending?.map(\.kind) ?? []), phases: \(state.entries.map(\.phase)), attempts: \(state.textAttempts)")
    await service.cancelStoryAnalyses(sessionID: id)
    await scheduler.pause(false, sessionID: id)
    await reader.value
    throw StoryTaskProblem.timeout
}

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
        return (configuration, .stageFixture())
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
        let waitingID = try await awaitPausedStoryJob(service, scheduler: scheduler, sessionID: id, timeout: .seconds(10))
        let second = try await prepare(1)
        #expect(second.messages.contains { $0.content.contains("PLUGIN_1") })
        let latest = try await play(second)
        let third = try await prepare(2)
        let text = third.messages.map(\.content).joined(separator: "\n")
        #expect(text.contains("PLUGIN_1") && text.contains("PLUGIN_2"))
        #expect(!text.contains("SAVED_STAGE"))
        let waiting = await scheduler.snapshot(sessionID: id, turn: 1)
        #expect(waiting.paused && waiting.textAttempts == 0)
        #expect(waiting.entries.contains { $0.id == waitingID && $0.phase == .waiting })
        #expect(await probe.calls == 0)
        await scheduler.pause(false, sessionID: id)
        let joined = await service.storySummaryDrafts(sessionID: id)
        #expect(await probe.calls == 1)
        #expect(joined.map(\.text) == ["PLUGIN_1", "PLUGIN_2", "SAVED_STAGE"])
        #expect(joined.last?.turnID == latest.id)
        let fresh = try await prepare(2)
        #expect(fresh.messages.contains { $0.content.contains("SAVED_STAGE") })
    }

    // Diagnostic run only. The two paths stop before scheduler admission.
    // Alternate the order on one committed input, both with and without an
    // immediate reader. Waiting on task.value can promote its effective priority.
    @Test func phaseProbeComparesPreparationOfOneUnsentStageAtTwoPriorities() async throws {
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
        let (configuration, environment) = try makeEnvironment()
        let turn = try await fixture.service.writeStoryMessage("船未靠岸。", kind: .assistant, session: room, after: nil)
        let registered = try await store.registerAutomaticWork(owner: room, turn: turn, rules: [.init(interval: 1)], settings: nil)
        let batch = try #require(registered)
        let planner = StoryAutomaticPlanner(batch: batch, store: store, environment: environment, fallback: configuration)
        let order: [TaskPriority] = [.background, .utility, .utility, .background]
        for join in [false, true] {
            for requested in order {
                let (finished, signal) = AsyncStream<Void>.makeStream()
                let start = ContinuousClock.now
                let operation = Task.detached(priority: requested) { () throws -> StoryAutomaticRequest in
                    defer { signal.finish() }
                    let began = ContinuousClock.now
                    let initial = Task.currentPriority.rawValue
                    let origin = ProcessInfo.processInfo.systemUptime
                    let open = try await store.currentAutomaticWork(batch)
                    let read = ContinuousClock.now
                    guard let first = batch.lead(in: open) else { throw StoryTaskProblem.changed }
                    let packet = try await planner.next(first, open: open)
                    let end = ContinuousClock.now
                    print("STAGE_PROBE origin=\(origin) join=\(join) requested=\(requested.rawValue) actual=\(initial)/\(Task.currentPriority.rawValue) start=\(start.duration(to: began)) read=\(began.duration(to: read)) prepare=\(read.duration(to: end))")
                    return packet
                }
                if !join { for await _ in finished {} }
                let packet = try await operation.value
                #expect(packet.purposes == [.memory] && !packet.body.isEmpty)
                #expect(packet.slots == Set(batch.tickets.map(\.slot)))
            }
        }
        let snapshot = await environment.scheduler.snapshot(sessionID: id, turn: 1)
        #expect(snapshot.entries.isEmpty && snapshot.textAttempts == 0)
        #expect(try await fixture.service.pendingStoryAssistance(sessionID: id).map(\.kind) == [.memory])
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
