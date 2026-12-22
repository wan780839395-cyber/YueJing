import Foundation

public enum StoryTaskKind: String, Sendable, Codable, CaseIterable {
    case story, memory, memoryRepair, people, world, worldBook, director, illustration, portrait

    public var title: String {
        switch self {
        case .story: "正文创作"
        case .memory: "阶段整理"
        case .memoryRepair: "本幕记忆补记"
        case .people: "人物补全"
        case .world: "世界推演"
        case .worldBook: "世界书整理"
        case .director: "专业导演"
        case .illustration: "场景插图"
        case .portrait: "人物定妆"
        }
    }
    var isImage: Bool { self == .illustration || self == .portrait }
}

public enum StoryTaskProblem: LocalizedError, Equatable, Sendable {
    case disabled, textDisabled, budget, timeout, changed, unsupported, noEvidence, notReady
    public var errorDescription: String? {
        switch self {
        case .disabled: "请先在「世界与场记」里打开对应功能。"
        case .textDisabled: "已关闭自动辅助文字请求。"
        case .budget: "本幕自动请求额度已用完。需要时可以手动执行。"
        case .timeout: "辅助任务已超时，正文仍然保留。"
        case .changed: "剧情、人物或配置已经改变，请查看当前一幕后重试。"
        case .unsupported: "无法识别这份方案，原有设置已保留。"
        case .noEvidence: "没有取得可以采用的新信息。"
        case .notReady: "先完成一幕剧情再试。"
        }
    }
}

public struct StoryTaskPolicy: Codable, Equatable, Sendable {
    public var automaticText = true
    public var textBudget: Int?
    public var imageBudget: Int?
    public var simultaneous = 2
    public var timeoutSeconds: Int?
    public var retries = 0

    public init() {}
    public static func load(defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: key), let value = try? JSONDecoder().decode(Self.self, from: data) else { return .init() }
        return value
    }
    private static let key = "story.world.taskPolicy.v1"
    public func save(defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }
}

/// Admission is per auxiliary network attempt. A completed story never waits for a paused queue.
/// An explicit manual action bypasses the *automatic* budget only. Model consent is still checked at send.
public actor StoryTaskScheduler {
    public static let shared = StoryTaskScheduler()
    public static let didChange = Notification.Name("YueJing.StoryTaskScheduler.changed")

    public struct Entry: Identifiable, Sendable {
        public enum Phase: String, Sendable {
            case waiting = "等待中", running = "执行中", succeeded = "已完成", cancelled = "已取消"
            case stopped = "未发送", failed = "未完成", partial = "已部分保存", deferred = "待处理"
        }
        public let id, sessionID: UUID
        public let kind: StoryTaskKind
        public fileprivate(set) var purposes: [StoryTaskKind] = []
        public var title: String { (purposes.isEmpty ? [kind] : purposes).map(\.title).joined(separator: " · ") }
        public let turn: Int?
        public let automatic: Bool
        public let timestamp: Date
        public fileprivate(set) var phase: Phase
        public fileprivate(set) var attempts: Int = 0
        public fileprivate(set) var usage: StoryTaskUsage?
        public fileprivate(set) var reason: String?
    }

    public struct Snapshot: Sendable {
        public let entries: [Entry]
        public let paused: Bool
        public let textAttempts, imageAttempts: Int
        public var running: Int { entries.filter { $0.phase == .running }.count }
        public var waiting: Int { entries.filter { $0.phase == .waiting }.count }
    }

    private struct Scope: Hashable, Sendable {
        let sessionID: UUID
        let turn: Int?
    }
    private struct Counts: Codable, Sendable {
        var images = 0
        var text = 0
    }
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, Error>
    }

    private var pending: [Waiter] = []
    private var active = Set<UUID>()
    private var paused = Set<UUID>()
    private var ledger: [UUID: Entry] = [:]
    private var spent: [UUID: [Int: Counts]] = [:]
    private var unscoped: [UUID: Counts] = [:]
    private var retryDelays: [UUID: Task<Void, Error>] = [:]
    private var policy: StoryTaskPolicy
    private let persistent: Bool

    public init(policy: StoryTaskPolicy? = nil) {
        self.policy = policy ?? .load()
        persistent = policy == nil
    }

    public func snapshot(sessionID: UUID, turn: Int?) -> Snapshot {
        let counts = usage(.init(sessionID: sessionID, turn: turn))
        return Snapshot(entries: ledger.values.filter { $0.sessionID == sessionID }.sorted { $0.timestamp > $1.timestamp },
                        paused: paused.contains(sessionID), textAttempts: counts.text, imageAttempts: counts.images)
    }

    public func configure(_ new: StoryTaskPolicy) {
        policy = new
        if persistent { new.save() }
        admit()
        notify(nil)
    }

    public func pause(_ value: Bool, sessionID: UUID) {
        if value { paused.insert(sessionID) } else { paused.remove(sessionID) }
        admit()
        notify(sessionID)
    }

    public func cancelWaiting(id: UUID) { cancel(id) }

    public func clear(sessionID: UUID) {
        for id in ledger.values.filter({ $0.sessionID == sessionID && $0.phase == .waiting }).map(\.id) {
            cancel(id)
        }
        paused.remove(sessionID)
        spent.removeValue(forKey: sessionID)
        unscoped.removeValue(forKey: sessionID)
        ledger = ledger.filter { $0.value.sessionID != sessionID }
        if persistent { UserDefaults.standard.removeObject(forKey: Self.usageKey(sessionID)) }
        notify(sessionID)
    }

    public func run<T: Sendable>(_ kind: StoryTaskKind, sessionID: UUID, turn: Int?, automatic: Bool,
                                 admissionCheck: (@Sendable () async throws -> Void)? = nil,
                                 releaseForWait: (@Sendable () async -> Void)? = nil,
                                 operation: @escaping @Sendable () async throws -> T) async throws -> T {
        try await runPersisting(kind, sessionID:sessionID, turn:turn, automatic:automatic,
                                admissionCheck:admissionCheck, releaseForWait:releaseForWait,
                                operation:operation, save:{ ($0, nil) })
    }

    /// An admitted request may have incurred usage even if its answer is
    /// incomplete or cannot be saved. Keep the job running through the write.
    /// A save failure must never retry the network operation.
    func runPersisting<Response: Sendable, Result: Sendable>(
        _ kind: StoryTaskKind, sessionID: UUID, turn: Int?, automatic: Bool,
        purposes: [StoryTaskKind] = [],
        onWaitingCancellation: (@Sendable () async -> Void)? = nil,
        admissionCheck: (@Sendable () async throws -> Void)? = nil,
        releaseForWait: (@Sendable () async -> Void)? = nil,
        operation: @escaping @Sendable () async throws -> Response,
        save: @Sendable (Response) async throws -> (result: Result, pending: String?)
    ) async throws -> Result {
        let id = UUID()
        let scope = Scope(sessionID: sessionID, turn: turn)
        ledger[id] = .init(id: id, sessionID: sessionID, kind: kind, turn: turn, automatic: automatic,
                           timestamp: Date(), phase: .waiting)
        ledger[id]?.purposes = purposes
        notify(sessionID)
        do {
            if kind != .story { try await acquire(id) }
            defer {
                active.remove(id)
                admit()
            }
            while true {
                try Task.checkCancellation()
                guard ledger[id]?.phase == .waiting else { throw CancellationError() }
                if let admissionCheck { try await admissionCheck() }
                // Reading a branch or its current cast may suspend. Recheck the queue
                // before charging this attempt, including cancellations made in that gap.
                try Task.checkCancellation()
                guard ledger[id]?.phase == .waiting else { throw CancellationError() }
                if kind != .story, (automatic && paused.contains(sessionID)) || active.count > max(1, policy.simultaneous) {
                    active.remove(id)
                    if automatic, let releaseForWait { await releaseForWait() }
                    admit()
                    try await acquire(id)
                    continue
                }
                if let attempt = ledger[id]?.attempts, attempt > policy.retries { throw StoryTaskProblem.changed }
                try reserve(kind, scope: scope, automatic: automatic)
                ledger[id]?.attempts += 1
                ledger[id]?.phase = .running
                notify(sessionID)
                let answer: Response
                do {
                    let seconds = kind == .story ? nil : policy.timeoutSeconds
                    answer = try await StoryTaskUsage.registering(id) {
                        try await Self.perform(seconds: seconds, work: operation)
                    }
                } catch {
                    // Never replay an ambiguous stream, generated image, a refusal, or a user action.
                    guard kind != .story, !kind.isImage, automatic, Self.retryable(error),
                          let attempt = ledger[id]?.attempts, attempt <= policy.retries,
                          policy.automaticText, policy.textBudget.map({ usage(scope).text < $0 }) ?? true
                    else { throw error }
                    active.remove(id)
                    ledger[id]?.phase = .waiting
                    if let releaseForWait { await releaseForWait() }
                    guard ledger[id]?.phase == .waiting else { throw CancellationError() }
                    admit()
                    notify(sessionID)
                    try await delayRetry(id, attempt: attempt)
                    try await acquire(id)
                    guard attempt <= policy.retries else { throw error }
                    continue
                }
                try Task.checkCancellation()
                guard ledger[id] != nil else { throw CancellationError() }
                let receipt = try await save(answer)
                // The writer handles cancellation up to its transaction
                // boundary. A later dismissal must not undo a committed write.
                finish(id, receipt.pending == nil ? .succeeded : .partial, reason:receipt.pending)
                return receipt.result
            }
        } catch {
            if ledger[id]?.phase == .cancelled, !Task.isCancelled, let onWaitingCancellation {
                await onWaitingCancellation()
            }
            let cancelled = error is CancellationError || Task.isCancelled || ledger[id]?.phase == .cancelled
            let problem = error as? StoryTaskProblem
            let stopped = problem == .budget || problem == .textDisabled || problem == .disabled
            let detail = problem?.errorDescription ?? (error as? StoryMemoryRepairProblem)?.errorDescription
                ?? (error as? StoryTurnError)?.errorDescription
            let reason = cancelled ? nil : (detail ?? StoryAuxiliaryModelFailure.safeMessage(for:error))
            finish(id, cancelled ? .cancelled : stopped ? .stopped : .failed, reason: reason)
            throw error
        }
    }

    /// Planner hint only. reserve checks again after waiting, including for each retry.
    func automaticTextAvailability(sessionID: UUID, turn: Int) -> StoryTaskProblem? {
        guard policy.automaticText else { return .textDisabled }
        if let limit = policy.textBudget, usage(.init(sessionID: sessionID, turn: turn)).text >= limit { return .budget }
        return nil
    }

    func noteDeferred(_ kind: StoryTaskKind, sessionID: UUID, turn: Int, detail: String) {
        let id = UUID()
        ledger[id] = .init(id:id, sessionID:sessionID, kind:kind, turn:turn, automatic:true,
                           timestamp:Date(), phase:.waiting)
        finish(id, .deferred, reason:detail)
    }

    func noteFailure(_ kind: StoryTaskKind, sessionID: UUID, turn: Int, error: Error) {
        let id = UUID()
        ledger[id] = .init(id:id, sessionID:sessionID, kind:kind, turn:turn, automatic:true,
                           timestamp:Date(), phase:.waiting)
        let reason = (error as? StoryTaskProblem)?.errorDescription ?? StoryAuxiliaryModelFailure.safeMessage(for:error)
        finish(id, .stopped, reason:reason)
    }

    private static func perform<T: Sendable>(seconds: Int?, work: @escaping @Sendable () async throws -> T) async throws -> T {
        guard let seconds, seconds > 0 else { return try await work() }
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw StoryTaskProblem.timeout
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw CancellationError() }
            return result
        }
    }

    private static func retryable(_ error: Error) -> Bool {
        if let error = error as? StoryModelTransportError, case .http(let status) = error { return status == 503 }
        if (error as? StoryModelConnectionError) == .dns { return true }
        return (error as? URLError).map { [.cannotFindHost, .cannotConnectToHost, .dnsLookupFailed].contains($0.code) } ?? false
    }

    /// Backoff must not occupy a slot or prevent a manual action. It remains visible and cancellable.
    private func delayRetry(_ id: UUID, attempt: Int) async throws {
        let delay = Task<Void, Error> { try await Task.sleep(for: .seconds(attempt)) }
        retryDelays[id] = delay
        defer { retryDelays[id] = nil }
        try await withTaskCancellationHandler {
            try await delay.value
        } onCancel: {
            delay.cancel()
        }
        try Task.checkCancellation()
        guard ledger[id]?.phase == .waiting, !delay.isCancelled else { throw CancellationError() }
    }

    private func acquire(_ id: UUID) async throws {
        try Task.checkCancellation()
        guard ledger[id]?.phase == .waiting else { throw CancellationError() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                pending.append(.init(id: id, continuation: continuation))
                admit()
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }

    private func cancel(_ id: UUID) {
        guard ledger[id]?.phase == .waiting else { return }
        ledger[id]?.phase = .cancelled
        active.remove(id)
        retryDelays[id]?.cancel()
        if let index = pending.firstIndex(where: { $0.id == id }) {
            pending.remove(at: index).continuation.resume(throwing: CancellationError())
        }
        admit()
    }

    private func admit() {
        while active.count < max(1, policy.simultaneous) {
            guard let index = pending.firstIndex(where: {
                guard let job = ledger[$0.id] else { return true }
                return !job.automatic || !paused.contains(job.sessionID)
            }) else { break }
            let next = pending.remove(at: index)
            guard ledger[next.id]?.phase == .waiting else {
                next.continuation.resume(throwing: CancellationError())
                continue
            }
            active.insert(next.id)
            next.continuation.resume()
        }
    }

    private static func usageKey(_ id: UUID) -> String { "story.world.attempts.v1." + id.uuidString }
    private func usage(_ scope: Scope) -> Counts {
        guard let turn = scope.turn else { return unscoped[scope.sessionID] ?? Counts() }
        if spent[scope.sessionID] == nil {
            if persistent, let data = UserDefaults.standard.data(forKey: Self.usageKey(scope.sessionID)),
               let saved = try? JSONDecoder().decode([Int: Counts].self, from: data) {
                spent[scope.sessionID] = saved
            } else {
                spent[scope.sessionID] = [:]
            }
        }
        return spent[scope.sessionID]?[turn] ?? Counts()
    }

    private func reserve(_ kind: StoryTaskKind, scope: Scope, automatic: Bool) throws {
        guard kind != .story, automatic else { return }
        var counts = usage(scope)
        if kind.isImage {
            if let limit = policy.imageBudget, counts.images >= limit { throw StoryTaskProblem.budget }
            counts.images += 1
        } else {
            guard policy.automaticText else { throw StoryTaskProblem.textDisabled }
            if let limit = policy.textBudget, counts.text >= limit { throw StoryTaskProblem.budget }
            counts.text += 1
        }
        guard let turn = scope.turn else {
            unscoped[scope.sessionID] = counts
            return
        }
        spent[scope.sessionID, default: [:]][turn] = counts
        if persistent, let table = spent[scope.sessionID], let data = try? JSONEncoder().encode(table) {
            UserDefaults.standard.set(data, forKey: Self.usageKey(scope.sessionID))
        }
    }

    private func finish(_ id: UUID, _ phase: Entry.Phase, reason: String? = nil) {
        let usage = StoryTaskUsage.take(id)
        guard let session = ledger[id]?.sessionID else { return }
        ledger[id]?.usage = usage
        ledger[id]?.phase = phase
        ledger[id]?.reason = reason
        // Keep the same recent-history window as the app's request log. This never limits jobs or budgets.
        let history = ledger.values.filter { $0.sessionID == session && $0.phase != .waiting && $0.phase != .running }
        if history.count > 100, let oldest = history.min(by: { $0.timestamp < $1.timestamp }) {
            ledger.removeValue(forKey: oldest.id)
        }
        notify(session)
    }

    private func notify(_ session: UUID?) {
        NotificationCenter.default.post(name: Self.didChange, object: session)
    }
}
