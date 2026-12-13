import Foundation
import Testing
@testable import ReaderDomain

struct StoryTaskSchedulerTests {
    actor Counter {
        private(set) var attempts = 0
        private(set) var peak = 0
        private var running = 0
        func submit() -> Int {
            attempts += 1
            return attempts
        }
        func work() async throws {
            running += 1
            defer { running -= 1 }
            peak = max(peak, running)
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func waiting(_ scheduler: StoryTaskScheduler, session: UUID, attempts: Int) async throws -> UUID {
        let clock = ContinuousClock()
        let end = clock.now.advanced(by: .seconds(5))
        while clock.now < end {
            try Task.checkCancellation()
            let items = await scheduler.snapshot(sessionID: session, turn: 1)
            if let row = items.entries.first(where: { $0.phase == .waiting && $0.attempts == attempts }) { return row.id }
            await Task.yield()
        }
        throw StoryTaskProblem.timeout
    }

    @Test func saveFailureNeverRetriesAnAdmittedRequest() async throws {
        let session = UUID(), calls = Counter()
        var policy = StoryTaskPolicy()
        policy.retries = 2
        let scheduler = StoryTaskScheduler(policy:policy)
        let failure = StoryModelTransportError.http(503)
        await #expect(throws:failure) {
            let _: Int = try await scheduler.runPersisting(.memory, sessionID:session, turn:1, automatic:true,
                operation:{
                    StoryTaskUsage.received(.init(inputTokens:3,outputTokens:5,totalTokens:8,isPartial:false))
                    return await calls.submit()
                }, save:{ _ in
                    let live = await scheduler.snapshot(sessionID:session,turn:1)
                    #expect(live.running == 1 && live.entries.first?.phase == .running)
                    throw failure
                })
        }
        let settled = await scheduler.snapshot(sessionID:session,turn:1)
        let entry = try #require(settled.entries.first)
        #expect(entry.phase == .failed && entry.attempts == 1 && entry.usage?.totalTokens == 8)
        #expect(settled.textAttempts == 1 && settled.running == 0)
        #expect(await calls.attempts == 1)
    }

    @Test func automaticLimitsCountNetworkAttemptsPerBranchTurnAndKind() async throws {
        let session = UUID(), other = UUID(), calls = Counter()
        var policy = StoryTaskPolicy()
        policy.imageBudget = 1
        policy.textBudget = 1
        let scheduler = StoryTaskScheduler(policy: policy)
        func execute(_ kind: StoryTaskKind, _ id: UUID, _ turn: Int, auto: Bool = true) async throws -> Int {
            try await scheduler.run(kind, sessionID: id, turn: turn, automatic: auto) { await calls.submit() }
        }
        #expect(try await execute(.world, session, 1) == 1)
        await #expect(throws: StoryTaskProblem.budget) { try await execute(.director, session, 1) }
        #expect(try await execute(.illustration, session, 1) == 2)
        await #expect(throws: StoryTaskProblem.budget) { try await execute(.portrait, session, 1) }
        #expect(try await execute(.world, session, 1, auto: false) == 3)
        #expect(try await execute(.people, session, 2) == 4)
        #expect(try await execute(.people, other, 1) == 5)
        let snapshot = await scheduler.snapshot(sessionID: session, turn: 1)
        #expect(snapshot.textAttempts == 1 && snapshot.imageAttempts == 1 && snapshot.running == 0)
        #expect(snapshot.entries.filter { $0.phase == .stopped && $0.attempts == 0 }.count == 2)
        await scheduler.clear(sessionID: session)
        #expect(await scheduler.snapshot(sessionID: session, turn: 1).entries.isEmpty)
        #expect(await scheduler.snapshot(sessionID: other, turn: 1).textAttempts == 1)
    }

    @Test(.timeLimit(.minutes(1))) func pausedQueueLeavesStoryManualAndOtherBranchesUsable() async throws {
        let session = UUID(), calls = Counter(), scheduler = StoryTaskScheduler(policy: .init())
        await scheduler.pause(true, sessionID: session)
        let task = Task {
            try await scheduler.run(.memory, sessionID: session, turn: 1, automatic: true) { await calls.submit() }
        }
        defer { task.cancel() }
        let id = try await waiting(scheduler, session: session, attempts: 0)
        let story = try await scheduler.run(.story, sessionID: session, turn: 1, automatic: false) { await calls.submit() }
        let manual = try await scheduler.run(.people, sessionID: session, turn: 1, automatic: false) { await calls.submit() }
        let other = try await scheduler.run(.memory, sessionID: UUID(), turn: 1, automatic: true) { await calls.submit() }
        let order: [Int] = [story, manual, other]
        #expect(order == [1, 2, 3])
        await scheduler.cancelWaiting(id: id)
        await #expect(throws: CancellationError.self) { try await task.value }
        let final = await scheduler.snapshot(sessionID: session, turn: 1)
        #expect(final.textAttempts == 0 && final.waiting == 0)
        #expect(final.entries.first(where: { $0.id == id })?.phase == .cancelled)
        #expect(await calls.attempts == 3)
    }

    @Test(.timeLimit(.minutes(1))) func resumeRechecksPermissionBeforeSpendingAndClearReleasesWaiter() async throws {
        let session = UUID(), calls = Counter(), scheduler = StoryTaskScheduler(policy: .init())
        await scheduler.pause(true, sessionID: session)
        let task = Task {
            try await scheduler.run(.people, sessionID: session, turn: 1, automatic: true) { await calls.submit() }
        }
        defer { task.cancel() }
        _ = try await waiting(scheduler, session: session, attempts: 0)
        var changed = StoryTaskPolicy()
        changed.automaticText = false
        await scheduler.configure(changed)
        await scheduler.pause(false, sessionID: session)
        await #expect(throws: StoryTaskProblem.textDisabled) { try await task.value }
        await scheduler.pause(true, sessionID: session)
        let image = Task {
            try await scheduler.run(.portrait, sessionID: session, turn: 1, automatic: true) { await calls.submit() }
        }
        defer { image.cancel() }
        _ = try await waiting(scheduler, session: session, attempts: 0)
        await scheduler.clear(sessionID: session)
        await #expect(throws: CancellationError.self) { try await image.value }
        #expect(await calls.attempts == 0)
        await #expect(throws: StoryTaskProblem.changed) {
            try await scheduler.run(.world, sessionID: session, turn: 1, automatic: true,
                                    admissionCheck: { throw StoryTaskProblem.changed }) { await calls.submit() }
        }
        #expect(await scheduler.snapshot(sessionID: session, turn: 1).textAttempts == 0)
    }

    @Test(.timeLimit(.minutes(1))) func changesDuringAdmissionCannotChargeOrSendWhilePausedOrCancelled() async throws {
        let session = UUID(), calls = Counter(), checks = Counter()
        let scheduler = StoryTaskScheduler(policy: .init())
        let pending = Task {
            try await scheduler.run(.people, sessionID: session, turn: 1, automatic: true, admissionCheck: {
                if await checks.submit() == 1 { await scheduler.pause(true, sessionID: session) }
            }) { await calls.submit() }
        }
        defer { pending.cancel() }
        let clock = ContinuousClock()
        let end = clock.now.advanced(by: .seconds(5))
        while !(await scheduler.snapshot(sessionID: session, turn: 1)).paused {
            if clock.now >= end { throw StoryTaskProblem.timeout }
            try Task.checkCancellation()
            await Task.yield()
        }
        #expect(await scheduler.snapshot(sessionID: session, turn: 1).textAttempts == 0)
        #expect(await calls.attempts == 0)
        await scheduler.pause(false, sessionID: session)
        #expect(try await pending.value == 1)
        await #expect(throws: CancellationError.self) {
            try await scheduler.run(.portrait, sessionID: session, turn: 1, automatic: true, admissionCheck: {
                let current = await scheduler.snapshot(sessionID: session, turn: 1)
                let job = try #require(current.entries.first { $0.kind == .portrait })
                await scheduler.cancelWaiting(id: job.id)
            }) { await calls.submit() }
        }
        let final = await scheduler.snapshot(sessionID: session, turn: 1)
        #expect(final.imageAttempts == 0 && final.textAttempts == 1)
        #expect(await calls.attempts == 1)
        #expect(final.entries.first { $0.kind == .portrait }?.phase == .cancelled)
    }

    @Test(.timeLimit(.minutes(1))) func transientRetriesAreOptionalAndNeverReissueStoryImagesOrRefusals() async throws {
        let session = UUID(), calls = Counter()
        var policy = StoryTaskPolicy()
        policy.retries = 1
        let scheduler = StoryTaskScheduler(policy: policy)
        let answer: Int = try await scheduler.run(.people, sessionID: session, turn: 1, automatic: true) {
            let attempt = await calls.submit()
            if attempt == 1 { throw StoryModelConnectionError.dns }
            return attempt
        }
        #expect(answer == 2)
        let snapshot = await scheduler.snapshot(sessionID: session, turn: 1)
        #expect(snapshot.textAttempts == 2 && snapshot.entries.count == 1 && snapshot.entries.first?.attempts == 2)
        for (kind, code, auto) in [(StoryTaskKind.story,503,false),(.portrait,503,true),(.illustration,503,true),
                                   (.world,503,false),(.memory,429,true),(.world,401,true),(.director,504,true)] {
            let failure = StoryModelTransportError.http(code)
            await #expect(throws: failure) {
                try await scheduler.run(kind, sessionID: session, turn: 2, automatic: auto) { () async throws -> String in
                    _ = await calls.submit()
                    throw failure
                }
            }
        }
        #expect(await calls.attempts == 9)
    }

    @Test(.timeLimit(.minutes(1))) func backoffFreesCapacityAndCanBeCancelledWithoutSecondSubmission() async throws {
        let id = UUID(), calls = Counter(), releases = Counter()
        var policy = StoryTaskPolicy()
        policy.retries = 1
        policy.simultaneous = 1
        let scheduler = StoryTaskScheduler(policy: policy)
        let job = Task {
            try await scheduler.run(.director, sessionID: id, turn: 1, automatic: true,
                                    releaseForWait: { _ = await releases.submit() }) { () async throws -> String in
                _ = await calls.submit()
                await scheduler.pause(true, sessionID: id)
                throw StoryModelTransportError.http(503)
            }
        }
        defer { job.cancel() }
        let entry = try await waiting(scheduler, session: id, attempts: 1)
        let direct = try await scheduler.run(.illustration, sessionID: id, turn: 1, automatic: false) { await calls.submit() }
        #expect(direct == 2)
        await scheduler.cancelWaiting(id: entry)
        await #expect(throws: CancellationError.self) { try await job.value }
        #expect(await releases.attempts == 1)
        await scheduler.pause(false, sessionID: id)
        let snapshot = await scheduler.snapshot(sessionID: id, turn: 1)
        #expect(snapshot.waiting == 0 && snapshot.running == 0 && snapshot.textAttempts == 1)
        #expect(await calls.attempts == 2)

        let other = Task {
            try await scheduler.run(.world, sessionID: id, turn: 2, automatic: true) { () async throws -> String in
                _ = await calls.submit()
                await scheduler.pause(true, sessionID: id)
                throw StoryModelTransportError.http(503)
            }
        }
        defer { other.cancel() }
        _ = try await waiting(scheduler, session: id, attempts: 1)
        policy.retries = 0
        await scheduler.configure(policy)
        await scheduler.pause(false, sessionID: id)
        await #expect(throws: StoryModelTransportError.http(503)) { try await other.value }
        #expect(await calls.attempts == 3)
        #expect(await scheduler.snapshot(sessionID: id, turn: 2).textAttempts == 1)
    }

    @Test(.timeLimit(.minutes(1))) func boundedConcurrentJobsReleaseTheirSlotsOnTimeout() async throws {
        let id = UUID(), calls = Counter()
        var policy = StoryTaskPolicy()
        policy.simultaneous = 2
        policy.timeoutSeconds = 1
        let scheduler = StoryTaskScheduler(policy: policy)
        await #expect(throws: StoryTaskProblem.timeout) {
            try await scheduler.run(.director, sessionID: id, turn: 1, automatic: true) {
                try await Task.sleep(for: .seconds(20))
            }
        }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for i in 0..<12 {
                group.addTask {
                    try await scheduler.run(.people, sessionID: id, turn: i, automatic: true) { try await calls.work() }
                }
            }
            try await group.waitForAll()
        }
        #expect(await calls.peak == 2)
        let state = await scheduler.snapshot(sessionID: id, turn: 1)
        #expect(state.running == 0 && state.waiting == 0)
        #expect(state.entries.filter { $0.phase == .failed && $0.attempts == 1 }.count == 1)
    }
}
