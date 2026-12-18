import Foundation

/// Select work before entering the scheduler. A slot can participate in at most
/// one operation on this turn, including when the response is only partially valid.
struct StoryAutomaticPlanner: Sendable {
    let batch: StoryAutomaticBatch
    let store: LibraryStore
    let environment: StoryAutomaticEnvironment
    let fallback: StoryModelConfiguration?

    private func stage(_ ticket: StoryAutomaticTicket) async throws -> StoryAutomaticStage {
        guard let rule = batch.rules.first(where: { $0.slot == ticket.slot }), rule.isCurrent() else {
            throw StoryTaskProblem.changed
        }
        let config = try environment.resolve(.memory, nil, fallback)
        // The live transport also checks this against the vault immediately before sending.
        if rule.followsPreferences, !config.directStorySend { throw StoryModelVaultError.directSendNotApproved }
        let start = ticket.since - min(ticket.since, rule.interval)
        func prepared(compact: Bool) async throws -> StoryAutomaticStage {
            let value = try await StoryBranchAnalysis.prepare(turn:batch.turn, interval:batch.turn.sequence - start,
                sessionID:batch.sessionID, store:store, customPromptTemplate:rule.template, owner:batch.owner,
                compactPriorTurns:compact)
            guard value.revision == batch.revision else { throw StoryTaskProblem.changed }
            return .init(rule:rule, prepared:value, configuration:config)
        }
        do {
            let full = try await prepared(compact:false)
            if rule.template == nil, config.runtime.contextWindow != nil {
                let body = try full.prepared.body(configuration:config)
                guard StoryAutomaticRequest.fits(body, model:config) else { throw StoryGenerationError.budget }
            }
            return full
        } catch StoryGenerationError.budget where rule.template == nil && batch.turn.sequence - start > 1 {
            // Reuse already published notes locally, without a summarizer call.
            return try await prepared(compact:true)
        }
    }

    /// A combined scene is preferred only when it includes the oldest eligible
    /// ticket. Splitting by purpose preserves the original delayed-world scope.
    private func candidates(for primary: StoryAutomaticTicket,
                            open: Set<String>) -> [StoryWorldInference.Work] {
        var results: [StoryWorldInference.Work] = []
        for original in batch.work {
            var job = original
            var purposes = job.purposes
            let targets = job.targets.filter { open.contains(StoryAutomaticTicket.person($0)) }
            let review = job.reviewCast && open.contains(StoryAutomaticTicket.cast)
            if !review && targets.isEmpty { purposes.remove(.people) }
            if !open.contains("world") { purposes.remove(.world) }
            guard !purposes.isEmpty, primary.kind == .memory || purposes.contains(primary.kind) else { continue }
            if let person = primary.personID, !targets.contains(person) { continue }
            job = .init(kind:purposes.contains(.world) ? .world : .people, purposes:purposes, targets:targets,
                        origin:original.origin, deferredWorld:original.deferredWorld, reviewCast:review)
            results.append(job)
            if purposes.count > 1 {
                if primary.kind != .world {
                    results.append(.init(kind:.people, purposes:[.people], targets:targets, origin:job.origin, reviewCast:review))
                }
                if primary.kind != .people {
                    results.append(.init(kind:.world, purposes:[.world], targets:[], origin:job.origin,
                                         deferredWorld:job.deferredWorld))
                }
            }
        }
        return results
    }

    private func scene(_ job: StoryWorldInference.Work) async throws -> StoryWorldRequest {
        guard let settings = batch.settings, settings == environment.settings() else { throw StoryTaskProblem.changed }
        let model = try environment.resolve(job.kind, settings, fallback)
        guard model.directStorySend else { throw StoryModelVaultError.directSendNotApproved }
        for kind in job.purposes where kind != job.kind {
            let other = try environment.resolve(kind, settings, fallback)
            guard StoryAutomaticEnvironment.canCombine(model, other) else { throw StoryTaskProblem.changed }
        }
        let prepared = try await store.prepareWorldRequest(job, sessionID:batch.sessionID, settings:settings,
                                                           configuration:model, automatic:true, expected:batch.turn.id)
        return await LibraryService(store: store).attachCanonReferencesIfNeeded(prepared)
    }

    func next(_ primary: StoryAutomaticTicket, open: Set<String>) async throws -> StoryAutomaticRequest {
        guard try await store.currentAutomaticWork(batch).contains(primary.slot) else { throw StoryTaskProblem.changed }
        try Task.checkCancellation()
        let mainIsStage = primary.kind == .memory
        let stageTicket = batch.tickets.first { open.contains($0.slot) && $0.kind == .memory }
        var analysis: StoryAutomaticStage?
        if mainIsStage {
            analysis = try await stage(primary)
            if analysis?.prepared.canShare != true || batch.settings?.strategy != .balanced {
                return try .init(stage:analysis, scene:nil)
            }
        }
        var failure: Error = StoryTaskProblem.changed
        for job in candidates(for:primary, open:open) {
            try Task.checkCancellation()
            do {
                let request = try await scene(job)
                if request.canShare {
                    if !mainIsStage, let stageTicket, batch.rules.contains(where: {
                        $0.slot == stageTicket.slot && $0.template == nil
                    }) {
                        analysis = try? await stage(stageTicket)
                    }
                    if let analysis {
                        do { return try .init(stage:analysis, scene:request) }
                        catch StoryGenerationError.budget {
                            if job.purposes == [.people], job.targets.count + (job.reviewCast ? 1 : 0) > 1,
                               let smaller = try await fittingPeople(job, stage:analysis, requireStage:true) {
                                return smaller
                            }
                        } catch StoryTaskProblem.changed {
                            // Different authority or disclosure boundary. Each
                            // purpose can still use its own standalone protocol.
                        }
                    }
                }
                if !mainIsStage { return try .init(stage:nil, scene:request) }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failure = error
                // A long guest list must not permanently block one otherwise
                // eligible person. Use the current model's capacity, not a fixed cast limit.
                if case StoryGenerationError.budget = error, job.purposes == [.people], job.targets.count + (job.reviewCast ? 1 : 0) > 1,
                   let smaller = try await fittingPeople(job, stage:analysis, requireStage:mainIsStage) { return smaller }
            }
        }
        if mainIsStage { return try .init(stage:analysis, scene:nil) }
        throw failure
    }

    private func fittingPeople(_ job: StoryWorldInference.Work, stage: StoryAutomaticStage?,
                               requireStage: Bool) async throws -> StoryAutomaticRequest? {
        let ordered = batch.tickets.filter {
            if let person = $0.personID { return job.targets.contains(person) }
            return job.reviewCast && $0.slot == StoryAutomaticTicket.cast
        }
        var low = 1, high = ordered.count - 1
        var best: StoryAutomaticRequest?
        while low <= high {
            try Task.checkCancellation()
            let mid = low + (high - low) / 2
            let slice = ordered.prefix(mid)
            let part = StoryWorldInference.Work(kind:.people, purposes:[.people], targets:Set(slice.compactMap(\.personID)),
                                                 origin:job.origin, reviewCast:slice.contains { $0.slot == StoryAutomaticTicket.cast })
            do {
                let request = try await scene(part)
                if let stage, let joined = try? StoryAutomaticRequest(stage:stage, scene:request) {
                    best = joined
                } else if !requireStage {
                    best = try .init(stage:nil, scene:request)
                } else { high = mid - 1; continue }
                low = mid + 1
            } catch StoryGenerationError.budget { high = mid - 1 }
        }
        return best
    }
}
