import Foundation

/// No credential, live connection, or mutable message list in a repair preview.
public struct StoryMemoryRepairDraft: Identifiable, Sendable {
    public let id: UUID
    public let sessionID: UUID
    public let sequence: Int
    // The same URL and model may have different chat and summary credentials.
    // Freeze only the routing metadata. The transport still checks the live vault.
    let configuration: StoryModelConfiguration
    public var endpoint: URL { configuration.endpoint }
    public var model: String { configuration.model }
    public let messages: [StoryModelMessage]
    let turnID: UUID
    let narration: String
    let body: Data
}

public struct StoryBatchMemoryRepairResult: Equatable, Sendable {
    public let localRecoveredCount: Int
    public let remoteRepairedCount: Int
    public let failedSequences: [Int]
    public let remainingPendingCount: Int
}

extension LibraryService {
    /// Local-only replay of fully understood prose; never guesses from the player's action.
    public func recoverLocalStoryMemory(sessionID: UUID) async throws {
        for turn in try await store.storyMemoryPending(sessionID: sessionID) {
            try Task.checkCancellation()
            if let changes = StoryMemoryProtocol.localProposal(turn.narration) {
                try await store.applyMemory(sessionID: sessionID, turnID: turn.id, narration: turn.narration, changes: changes)
            }
        }
    }

    public func prepareStoryMemoryRepair(sessionID: UUID, turnID: UUID, configuration: StoryModelConfiguration) async throws -> StoryMemoryRepairDraft {
        let jobs = try await store.storyMemoryPending(sessionID: sessionID)
        guard let turn = jobs.first(where: { $0.id == turnID }) else { throw StoryTurnError.staleCount }
        let messages = [StoryModelMessage(role: "system", content: StoryMemoryProtocol.instruction + "\n现在是对已保存回合的补记。只返回候选 JSON 数组，不要分隔符，不要续写、改写或输出正文。只用本幕可证实的事实，不把对白、尝试、假设或传闻当成事实。"), StoryModelMessage(role: "user", content: turn.narration)]
        let payload = try JSONSerialization.data(withJSONObject: ["model":configuration.model, "stream":false, "messages":messages.map { ["role":$0.role, "content":$0.content] }], options: .sortedKeys)
        guard payload.count <= StoryBuffer.maxBytes else { throw StoryGenerationError.budget }
        return .init(id: UUID(), sessionID: sessionID, sequence: turn.sequence, configuration: configuration,
                     messages: messages, turnID: turn.id, narration: turn.narration, body: payload)
    }

    public func repairStoryMemory(_ draft: StoryMemoryRepairDraft) async throws {
        try await runConfirmedMemoryRepair(draft) { config, body in
            try await StoryModelTransport.complete(configuration: config, body: body) { _ in }
        }
    }

    // Same branch lock as generation: parallel taps must never start a second billable call.
    func runConfirmedMemoryRepair(_ draft: StoryMemoryRepairDraft, completion: @Sendable (StoryModelConfiguration, Data) async throws -> String) async throws {
        guard activeStoryGenerations.insert(draft.sessionID).inserted else { throw StoryGenerationError.busy }
        defer { activeStoryGenerations.remove(draft.sessionID) }
        let pending = try await store.storyMemoryPending(sessionID: draft.sessionID)
        guard pending.contains(where: { $0.id == draft.turnID && $0.sequence == draft.sequence && $0.narration.utf8.elementsEqual(draft.narration.utf8) }) else { throw StoryTurnError.staleCount }
        try Task.checkCancellation()
        let reply = try await completion(draft.configuration, draft.body)
        let changes = try StoryMemoryProtocol.parseChanges(reply, narration: draft.narration)
        try Task.checkCancellation()
        try await store.applyMemory(sessionID:draft.sessionID, turnID:draft.turnID, narration:draft.narration, changes:changes)
    }

    /// User-confirmed batch repair of all pending memory jobs in a branch.
    /// First recovers everything provable locally at zero cost, then repairs remaining turns sequentially.
    public func batchRepairPendingMemories(
        sessionID: UUID,
        configuration: StoryModelConfiguration,
        onProgress: @escaping @Sendable (Int, Int, Int) async -> Void = { _, _, _ in }
    ) async throws -> StoryBatchMemoryRepairResult {
        let beforeLocal = try await store.storyMemoryPending(sessionID: sessionID).count
        try await recoverLocalStoryMemory(sessionID: sessionID)
        let pendingAfterLocal = try await store.storyMemoryPending(sessionID: sessionID)
        let localRecovered = max(0, beforeLocal - pendingAfterLocal.count)
        guard !pendingAfterLocal.isEmpty else {
            return StoryBatchMemoryRepairResult(
                localRecoveredCount: localRecovered,
                remoteRepairedCount: 0,
                failedSequences: [],
                remainingPendingCount: 0
            )
        }
        var remoteRepaired = 0
        var failedSequences: [Int] = []
        let total = pendingAfterLocal.count
        for (index, turn) in pendingAfterLocal.enumerated() {
            try Task.checkCancellation()
            await onProgress(index + 1, total, turn.sequence)
            do {
                let draft = try await prepareStoryMemoryRepair(sessionID: sessionID, turnID: turn.id, configuration: configuration)
                try await repairStoryMemory(draft)
                remoteRepaired += 1
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failedSequences.append(turn.sequence)
            }
        }
        let remaining = (try? await store.storyMemoryPending(sessionID: sessionID).count) ?? failedSequences.count
        return StoryBatchMemoryRepairResult(
            localRecoveredCount: localRecovered,
            remoteRepairedCount: remoteRepaired,
            failedSequences: failedSequences,
            remainingPendingCount: remaining
        )
    }
}
