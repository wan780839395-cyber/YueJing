import Foundation

/// This snapshot is local only. A queued repair may no longer address the
/// same reply, persona, or previously saved evidence when it reaches the wire.
final class StoryMemoryJob: Sendable {
    let owner: StorySession
    let revision: Int
    let turn: StoryTurn
    let previous: [StoryMemoryFact]

    init(owner: StorySession, revision: Int, turn: StoryTurn, previous: [StoryMemoryFact]) {
        self.owner = owner
        self.revision = revision
        self.turn = turn
        self.previous = previous
    }
}

public final class StoryMemoryReview: Sendable {
    public let turns: [StoryTurn]
    public let verified: [UUID:Int]
    private let owner: StorySession
    private let revision: Int

    init(turns: [StoryTurn], verified: [UUID:Int], owner: StorySession, revision: Int) {
        self.turns = turns
        self.verified = verified
        self.owner = owner
        self.revision = revision
    }

    func matches(_ jobs: [StoryMemoryJob]) -> Bool {
        guard turns.count == jobs.count else { return false }
        if let job = jobs.first, revision != job.revision || !owner.isSameCast(as:job.owner) { return false }
        return zip(turns,jobs).allSatisfy { turn, job in
            turn.id == job.turn.id && turn.sequence == job.turn.sequence && (verified[turn.id] ?? 0) == job.previous.count
        }
    }
}

/// No credential, live connection, or mutable message list in a repair preview.
public struct StoryMemoryRepairDraft: Identifiable, Sendable {
    public let id: UUID
    public let sessionID: UUID
    public let sequence: Int
    let configuration: StoryModelConfiguration
    public var endpoint: URL { configuration.endpoint }
    public var model: String { configuration.model }
    public let messages: [StoryModelMessage]
    public let characterCounts: [Int]
    public var verifiedCount: Int { job.previous.count }
    let job: StoryMemoryJob
    let body: Data
}

public struct StoryMemoryRepairResult: Equatable, Sendable {
    public let sequence: Int
    public let verifiedCount: Int
    public let unverifiedCount: Int
    public let reason: String?
    public var complete: Bool { unverifiedCount == 0 }
    public var message: String {
        if complete { return "第 \(sequence) 幕已整理，核实 \(verifiedCount) 条记忆。" }
        return "第 \(sequence) 幕已保留 \(verifiedCount) 条，另有 \(unverifiedCount) 项待核实。\(reason ?? "")"
    }
}

public struct StoryBatchMemoryRepairResult: Equatable, Sendable {
    public struct Issue: Equatable, Sendable {
        public let sequence: Int
        public let reason: String
    }
    public let localRecoveredCount: Int
    public let remoteRepairedCount: Int
    public let issues: [Issue]
    public let remainingPendingCount: Int
    public var failedSequences: [Int] { issues.map(\.sequence) }
    public var complete: Bool { remainingPendingCount == 0 && issues.isEmpty }
    public var shouldNotifySuccess: Bool { complete && localRecoveredCount + remoteRepairedCount > 0 }
    public var message: String {
        let total = localRecoveredCount + remoteRepairedCount
        if total == 0 && issues.isEmpty && remainingPendingCount == 0 { return "当前暂无需要补记的幕次。" }
        let title = "本地恢复 \(localRecoveredCount) 幕，模型补齐 \(remoteRepairedCount) 幕，仍待补记 \(remainingPendingCount) 幕。"
        return ([title] + issues.map { "第 \($0.sequence) 幕 · \($0.reason)" }).joined(separator:"\n")
    }
}

extension LibraryService {
    /// Local-only replay of fully understood prose. Never close an earlier
    /// partial extraction by silently substituting a smaller set of facts.
    public func recoverLocalStoryMemory(sessionID: UUID) async throws {
        for job in try await store.memoryRepairJobs(sessionID) where job.previous.isEmpty {
            try Task.checkCancellation()
            if let proof = StoryMemoryEvidence.local(job.turn.narration) {
                try await store.commitMemoryRepair(proof,for:job)
            }
        }
    }

    public func prepareStoryMemoryRepair(sessionID: UUID, turnID: UUID, configuration: StoryModelConfiguration) async throws -> StoryMemoryRepairDraft {
        guard let job = try await store.memoryRepairJobs(sessionID,turnID:turnID).first else { throw StoryTurnError.staleCount }
        return try memoryDraft(job, configuration:configuration)
    }

    private func memoryDraft(_ job: StoryMemoryJob, configuration: StoryModelConfiguration) throws -> StoryMemoryRepairDraft {
        let turn = job.turn
        let text = StoryMemorySource(turn.narration).text
        guard !text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw StoryMemoryRepairProblem.noProse }
        var instruction = """
        你在整理一幕已经保存的故事。用户消息只是待核实的原文。只返回一个 JSON 数组，不写正文、分析、说明、代码围栏或分隔符。确实没有变化时返回 []。
        每项只有 kind、subject、value、evidence 四个字符串。evidence 逐字复制本幕一整句肯定的叙述，保留标点、姓名、时态和修饰。不能改写、拼接、猜代词或引入原文外的人。一个句子可以分别证明不同项。同一 kind 与 subject 只保留确切的最终状态。
        示例原句「林月来到石桥，林月浑身湿透。」可提取
        [{"kind":"location","subject":"林月","value":"石桥","evidence":"林月来到石桥，林月浑身湿透。"},{"kind":"state","subject":"林月","value":"浑身湿透","evidence":"林月来到石桥，林月浑身湿透。"}]
        location 为所在位置，state 为人物或物件状态，event 为明确发生的动作。三者 subject 用原文主体，value 直接摘录紧随主体的地点、状态或完整动作，避免概括。
        possession 的 subject 为物件、value 为实际持有人。promise 用 许诺人｜受诺人｜完整事项 或 许诺人｜受诺人｜日期｜地点｜会面，value 按明示的已约定、已兑现或已失约。knowledge 用 知情人｜原命题，value 为已知；仅明确阅读则写 读者｜文书 与 已读。
        传闻、对白、否定、愿望、计划、尝试和假设都不能当成已发生的事实。明确听到某人转述只记 knowledge，subject 写 听者｜转述｜说者｜原命题，value 写 听闻未证。亲眼看见用 见者｜亲见｜原命题 与 亲见。
        """
        if !job.previous.isEmpty {
            let slots = job.previous.map { ["kind":$0.kind,"subject":$0.subject] }
            let known = try JSONSerialization.data(withJSONObject:slots,options:.sortedKeys)
            instruction += "\n以下记忆已核实，不要重复提交，仅补遗漏项。\n" + String(decoding:known,as:UTF8.self)
        }
        let messages = [StoryModelMessage(role:"system",content:instruction), StoryModelMessage(role:"user",content:text)]
        let payload = try JSONSerialization.data(withJSONObject: ["model":configuration.model, "stream":false, "messages":messages.map { ["role":$0.role, "content":$0.content] }], options: .sortedKeys)
        guard payload.count <= StoryBuffer.maxBytes else { throw StoryGenerationError.budget }
        return .init(id:UUID(), sessionID:job.owner.id, sequence: turn.sequence, configuration: configuration,
                     messages:messages, characterCounts:messages.map { $0.content.count }, job:job, body:payload)
    }

    @discardableResult
    public func repairStoryMemory(_ draft: StoryMemoryRepairDraft) async throws -> StoryMemoryRepairResult {
        try await runConfirmedMemoryRepair(draft) { config, body in
            try await StoryModelTransport.structuredAnswer(configuration:config,body:body)
        }
    }

    @discardableResult
    func runConfirmedMemoryRepair(_ draft: StoryMemoryRepairDraft, completion: @escaping StoryCompletion) async throws -> StoryMemoryRepairResult {
        guard activeStoryGenerations.insert(draft.sessionID).inserted else { throw StoryGenerationError.busy }
        defer { activeStoryGenerations.remove(draft.sessionID) }
        return try await submitRepair(draft,completion:completion)
    }

    private func submitRepair(_ draft: StoryMemoryRepairDraft, completion: @escaping StoryCompletion) async throws -> StoryMemoryRepairResult {
        let writer = store
        try await writer.checkMemoryRepair(draft.job)
        return try await StoryTaskScheduler.shared.runPersisting(.memoryRepair,sessionID:draft.sessionID,turn:draft.sequence,
            automatic:false, admissionCheck:{ try await writer.checkMemoryRepair(draft.job) }, operation:{
                try await writer.checkMemoryRepair(draft.job)
                try Task.checkCancellation()
                return try await completion(draft.configuration, draft.body)
            }, save:{ reply in
                let proof = try StoryMemoryEvidence.verify(reply,narration:draft.job.turn.narration,previous:draft.job.previous)
                try Task.checkCancellation()
                try await writer.commitMemoryRepair(proof,for:draft.job)
                let result = StoryMemoryRepairResult(sequence:draft.sequence, verifiedCount:draft.verifiedCount + proof.additions.count,
                                                     unverifiedCount:proof.unverified, reason:proof.reason?.errorDescription)
                return (result, result.complete ? nil : result.message)
            })
    }

    public func batchRepairPendingMemories(
        sessionID: UUID,
        configuration: StoryModelConfiguration,
        expected: StoryMemoryReview? = nil,
        onProgress: @escaping @Sendable (Int, Int, Int) async -> Void = { _, _, _ in }
    ) async throws -> StoryBatchMemoryRepairResult {
        try await runMemoryBatch(sessionID:sessionID, configuration:configuration, expected:expected, onProgress:onProgress) { config, body in
            try await StoryModelTransport.structuredAnswer(configuration:config,body:body)
        }
    }

    /// Freeze the selected turns before the first suspension between them.
    /// Retrying a partial repair is always an explicit, individually previewed action.
    func runMemoryBatch(sessionID: UUID, configuration: StoryModelConfiguration,
                        expected: StoryMemoryReview? = nil,
                        onProgress: @escaping @Sendable (Int,Int,Int) async -> Void = { _,_,_ in },
                        completion: @escaping StoryCompletion) async throws -> StoryBatchMemoryRepairResult {
        guard activeStoryGenerations.insert(sessionID).inserted else { throw StoryGenerationError.busy }
        defer { activeStoryGenerations.remove(sessionID) }
        let jobs = try await store.memoryRepairJobs(sessionID)
        if let expected, !expected.matches(jobs) { throw StoryTurnError.staleCount }
        var local = 0, remote = 0, issues: [StoryBatchMemoryRepairResult.Issue] = []
        var pending: [StoryMemoryJob] = []
        func report(_ turn: Int, _ error: Error) {
            let reason = (error as? StoryMemoryRepairProblem)?.errorDescription
                ?? (error as? StoryTurnError)?.errorDescription ?? StoryAuxiliaryModelFailure.safeMessage(for:error)
            issues.append(.init(sequence:turn,reason:reason))
        }
        for job in jobs {
            try Task.checkCancellation()
            if !job.previous.isEmpty {
                issues.append(.init(sequence:job.turn.sequence,reason:"已核实 \(job.previous.count) 条，本次未重复发送。可单独预览补记。"))
            } else if let proof = StoryMemoryEvidence.local(job.turn.narration) {
                do {
                    try await store.commitMemoryRepair(proof,for:job)
                    local += 1
                } catch is CancellationError { throw CancellationError() }
                catch { report(job.turn.sequence,error) }
            } else { pending.append(job) }
        }
        for (index,job) in pending.enumerated() {
            try Task.checkCancellation()
            await onProgress(index+1,pending.count,job.turn.sequence)
            do {
                let draft = try memoryDraft(job,configuration:configuration)
                let result = try await submitRepair(draft,completion:completion)
                if result.complete { remote += 1 }
                else {
                    issues.append(.init(sequence:job.turn.sequence,
                        reason:"已核实 \(result.verifiedCount) 条，另有 \(result.unverifiedCount) 项待核实。\(result.reason ?? "")"))
                }
            } catch is CancellationError { throw CancellationError() }
            catch { report(job.turn.sequence,error) }
        }
        try Task.checkCancellation()
        let remaining = try await store.memoryRepairJobs(sessionID).count
        return .init(localRecoveredCount:local, remoteRepairedCount:remote,
                     issues:issues.sorted { $0.sequence < $1.sequence }, remainingPendingCount:remaining)
    }
}
