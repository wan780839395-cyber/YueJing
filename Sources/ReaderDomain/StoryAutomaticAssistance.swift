import Foundation

extension LibraryService {
    /// The turn, its plugin variables, the local scene and any valid memory
    /// sidecar are committed before this point. Only local registration is awaited.
    func scheduleAutomaticAssistance(owner: StorySession, turn: StoryTurn, rules: [StoryStageRule],
                                     settings: StoryWorldSettings?, fallback: StoryModelConfiguration?,
                                     environment: StoryAutomaticEnvironment = .live,
                                     completion: @escaping StoryCompletion) async {
        guard !turn.isSystem, turn.messageKind != .ooc, !rules.isEmpty || settings != nil else { return }
        let id = owner.id
        guard await environment.scheduler.automaticTextAvailability(sessionID:id, turn:turn.sequence) != .textDisabled else { return }
        let active = settings == environment.settings() && !owner.isPureTavern ? settings : nil
        do {
            guard let batch = try await store.registerAutomaticWork(owner:owner, turn:turn, rules:rules, settings:active) else { return }
            let hasPeopleWork = batch.tickets.contains { $0.kind == .people }
            let castBarrierToken = hasPeopleWork ? StoryCastIndexingBarrier.shared.begin(sessionID: id, turn: turn.sequence) : nil
            let releaseBarrier: (@Sendable () -> Void)?
            if let castBarrierToken {
                releaseBarrier = {
                    StoryCastIndexingBarrier.shared.end(sessionID: id, turn: turn.sequence, token: castBarrierToken)
                }
            } else {
                releaseBarrier = nil
            }
            storyPluginHost.enqueueAnalysis(sessionID: id, automatic: true, onFinish: releaseBarrier) { [weak self] in
                defer { releaseBarrier?() }
                return await self?.runAutomaticAssistance(batch, fallback:fallback, environment:environment,
                                                          castBarrierToken: castBarrierToken, completion:completion)
            }
        } catch {
            guard !Task.isCancelled else { return }
            await environment.scheduler.noteFailure(rules.isEmpty ? .world : .memory,
                sessionID:id, turn:turn.sequence, error:error)
        }
    }

    func runAutomaticAssistance(_ batch: StoryAutomaticBatch, fallback: StoryModelConfiguration?,
                                environment: StoryAutomaticEnvironment,
                                castBarrierToken: UUID? = nil,
                                completion: @escaping StoryCompletion) async -> StorySummaryDraft? {
        let planner = StoryAutomaticPlanner(batch:batch, store:store, environment:environment, fallback:fallback)
        let scheduler = environment.scheduler, id = batch.sessionID, turn = batch.turn.sequence
        var activeCastToken = castBarrierToken
        defer {
            if let token = activeCastToken {
                StoryCastIndexingBarrier.shared.end(sessionID: id, turn: turn, token: token)
            }
        }
        guard var open = try? await store.currentAutomaticWork(batch) else { return nil }
        var draft: StorySummaryDraft?
        while let primary = batch.lead(in:open) {
            guard !Task.isCancelled else { break }
            if let blocker = await scheduler.automaticTextAvailability(sessionID:id, turn:turn) {
                await planner.deferWork(open, status:blocker == .budget ? .budget : .paused)
                break
            }
            var sent: StoryAutomaticRequest?
            do {
                let packet = try await planner.next(primary, open:open)
                sent = packet
                open.subtract(packet.slots)
                let value = try await runAutomaticRequest(packet, planner:planner, completion:completion)
                if let value { draft = value }
                // A scene accepts one assessment of a purpose per turn. If
                // the model could only fit some introductions, carry the rest.
                if packet.purposes.contains(.people) {
                    let later = Set(batch.tickets.filter { $0.kind == .people && open.contains($0.slot) }.map(\.slot))
                    open.subtract(later)
                    await planner.deferWork(later, status:.context)
                    if let token = activeCastToken {
                        StoryCastIndexingBarrier.shared.end(sessionID: id, turn: turn, token: token)
                        activeCastToken = nil
                    }
                }
            } catch is CancellationError {
                if Task.isCancelled { break }
                if let sent {
                    try? await store.settleAutomaticWork(batch, slots:sent.slots, status:.changed, attempted:false)
                } else { break }
            } catch {
                let slots = sent?.slots ?? [primary.slot]
                open.subtract(slots)
                let status = StoryAutomaticStatus.reason(for:error)
                let attempted = sent != nil && (status == .interrupted || status == .partial || status == .context)
                try? await store.settleAutomaticWork(batch, slots:slots, status:status, attempted:attempted)
                if sent == nil { await scheduler.noteFailure(primary.kind, sessionID:id, turn:turn, error:error) }
                if (sent?.stage != nil || primary.kind == .memory), status != .changed,
                   status != .budget, status != .paused, !Task.isCancelled {
                    await StoryAuxiliaryModelNoticeCenter.shared.report(.init(kind:.stageSummary, sessionID:id,
                        taskName:"阶段摘要", modelName:sent?.configuration.model, error:error))
                }
                if case StoryTurnError.staleCount = error { break }
            }
        }
        return draft
    }

    private func runAutomaticRequest(_ packet: StoryAutomaticRequest, planner: StoryAutomaticPlanner,
                                     completion: @escaping StoryCompletion) async throws -> StorySummaryDraft? {
        let environment = planner.environment, writer = store, batch = planner.batch
        let scope = packet.scene?.scope, attempt = UUID()
        let id = batch.sessionID
        let kind = packet.stage == nil ? packet.scene?.kind ?? .people : .memory
        defer { if let scope { releaseWorldRequest(scope, attempt:attempt) } }
        return try await environment.scheduler.runPersisting(kind, sessionID:id, turn:batch.turn.sequence,
            automatic:true, purposes:packet.purposes,
            onWaitingCancellation: {
                try? await writer.cancelAutomaticWork(batch, slots:packet.slots)
            }, admissionCheck: {
                if let scope { try await self.claimWorldRequest(scope, attempt:attempt) }
                guard packet.slots.isSubset(of:try await writer.currentAutomaticWork(batch)) else { throw StoryTaskProblem.changed }
                try await packet.validate(store:writer, environment:environment, fallback:planner.fallback)
            }, releaseForWait: {
                if let scope { await self.releaseWorldRequest(scope, attempt:attempt) }
            }, operation: {
                guard packet.slots.isSubset(of:try await writer.currentAutomaticWork(batch)) else { throw StoryTaskProblem.changed }
                try await packet.validate(store:writer, environment:environment, fallback:planner.fallback)
                if packet.stage != nil {
                    return try await StoryRequestMeasure.run(sessionID:id, role:.stageSummary) {
                        try await completion(packet.configuration, packet.body)
                    }
                }
                return try await completion(packet.configuration, packet.body)
            }, save: { reply in
                try await planner.publish(reply, for:packet)
            })
    }
}

extension StoryAutomaticStatus {
    static func reason(for error: Error) -> Self {
        switch error {
        case StoryTaskProblem.budget: return .budget
        case StoryTaskProblem.textDisabled, StoryTaskProblem.disabled: return .paused
        case StoryTaskProblem.changed, StoryTurnError.staleCount, StoryGenerationError.busy: return .changed
        case StoryGenerationError.budget: return .context
        case is StoryModelVaultError, StoryGenerationError.needsSummaryProfile: return .configuration
        case StoryTaskProblem.noEvidence, StoryGenerationError.incomplete, is DecodingError: return .partial
        default: return .interrupted
        }
    }
}

extension StoryAutomaticPlanner {
    func deferWork(_ slots: Set<String>, status: StoryAutomaticStatus) async {
        guard !slots.isEmpty else { return }
        do {
            try await store.settleAutomaticWork(batch, slots:slots, status:status, attempted:false)
            let kinds = Set(batch.tickets.filter { slots.contains($0.slot) }.map(\.kind))
            for kind in StoryTaskKind.allCases where kinds.contains(kind) {
                await environment.scheduler.noteDeferred(kind, sessionID:batch.sessionID,
                    turn:batch.turn.sequence, detail:status.detail)
            }
        } catch {
            if let ticket = batch.tickets.first(where: { slots.contains($0.slot) }) {
                await environment.scheduler.noteFailure(ticket.kind, sessionID:batch.sessionID,
                    turn:batch.turn.sequence, error:error)
            }
        }
    }

    /// Each writer validates its own snapshot and completes its own transaction.
    /// Neither a malformed neighbour nor a failed save can replay the HTTP call.
    func publish(_ reply: String, for packet: StoryAutomaticRequest) async throws
        -> (result: StorySummaryDraft?, pending: String?) {
        try Task.checkCancellation()
        let knownScene = packet.scene.flatMap { $0.canShare ? $0.input : nil } ?? ""
        let parts = try StoryAutomaticSections(reply, stage:packet.stage != nil, scene:packet.scene != nil,
                                               publicInput:packet.stage?.prepared.input ?? "", publicScene:knownScene)
        var completed = Set<String>()
        var draft: StorySummaryDraft?
        var saved = false
        var failure: Error = StoryTaskProblem.noEvidence
        // A scene checks the original person snapshots. Stage updates then rebase
        // on those writes, so an older visual fact cannot undo a new one.
        if let request = packet.scene, let raw = parts.scene {
            do {
                try packet.verifyScene(environment:environment, fallback:fallback)
                let outcome = try await store.finishAutomaticWorld(request, reply:raw, readSettings:environment.settings, batch:batch)
                completed.formUnion(outcome.completedPeople.map(StoryAutomaticTicket.person))
                if outcome.castReviewed { completed.insert(StoryAutomaticTicket.cast) }
                if outcome.worldComplete { completed.insert("world") }
                saved = !outcome.applied.isEmpty
            } catch { failure = error }
        }
        if let stage = packet.stage, let raw = parts.stage {
            do {
                try Task.checkCancellation()
                try packet.verifyStage(environment:environment, fallback:fallback)
                draft = try await stage.prepared.apply(raw, store:store,
                    settlement:.automatic(slot:stage.rule.slot, review:batch.review))
                completed.insert(stage.rule.slot)
                saved = true
                await StoryAuxiliaryModelNoticeCenter.shared.clear(sessionID:batch.sessionID, kind:.stageSummary)
            } catch { failure = error }
        }
        guard saved else { throw failure }
        let remaining = packet.slots.subtracting(completed)
        guard !remaining.isEmpty else { return (draft, nil) }
        let reason = StoryAutomaticStatus.reason(for:failure)
        try await store.settleAutomaticWork(batch, slots:remaining, status:reason, attempted:true)
        let pending = Set(batch.tickets.filter { remaining.contains($0.slot) }.map(\.kind))
        let titles = packet.purposes.filter { pending.contains($0) }.map(\.title).joined(separator:"、")
        return (draft, titles + "待处理。" + reason.detail)
    }
}
