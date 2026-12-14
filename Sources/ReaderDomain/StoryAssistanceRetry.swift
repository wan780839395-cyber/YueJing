import Foundation

extension LibraryStore {
    /// A row in the pending list is a snapshot, not permission to submit a
    /// later turn, another person's introduction or an unrelated world job.
    func previewAssistanceRetry(_ item: StoryPendingAssistance, sessionID id: UUID,
                                settings: StoryWorldSettings,
                                configuration: StoryModelConfiguration) throws -> StoryWorldRequest {
        guard let retry = item.retry, retry.sessionID == id,
              try pendingStoryAssistance(sessionID:id, failuresOnly:true).contains(item) else {
            throw StoryTaskProblem.changed
        }
        let work = StoryWorldInference.Work(kind:item.kind, purposes:[item.kind],
            targets:Set(retry.tickets.compactMap(\.personID)), deferredWorld:item.kind == .world,
            reviewCast:retry.tickets.contains { $0.slot == StoryAutomaticTicket.cast })
        let request = try prepareWorldRequest(work, sessionID:id, settings:settings,
            configuration:configuration, automatic:false, retry:retry)
        // Never truncate a preview or send an unseen extra packet.
        _ = try StoryAutomaticRequest(stage:nil, scene:request)
        return request
    }

    func assistanceRetryBatch(_ request: StoryWorldRequest) throws -> StoryAutomaticBatch {
        guard let retry = request.retry, retry.sessionID == request.sessionID else { throw StoryTaskProblem.changed }
        try validateAssistanceTickets(retry)
        let owner = try storyCastSnapshot(request.sessionID)
        let tip = try worldTip(sessionID:request.sessionID, asReader:owner)
        guard let turn = tip.turn, turn.id == request.source?.turnID,
              turn.sequence == request.turn,
              request.origin?.matches(owner, turn, tip.revision, scene: StoryWorldJournal.latest(request.sessionID)) == true
        else { throw StoryTaskProblem.changed }
        return StoryAutomaticBatch(owner:owner, turn:turn, revision:tip.revision, review:retry.review,
            settings:request.settings, rules:[], work:[], tickets:retry.tickets)
    }
}

extension LibraryService {
    public func previewStoryAssistanceRetry(_ item: StoryPendingAssistance,
                                            sessionID: UUID) async throws -> StoryWorldRequest {
        try await previewStoryAssistanceRetry(item, sessionID:sessionID, environment:.live)
    }

    func previewStoryAssistanceRetry(_ item: StoryPendingAssistance, sessionID: UUID,
                                     environment: StoryAutomaticEnvironment) async throws -> StoryWorldRequest {
        guard item.retry?.sessionID == sessionID, item.kind == .world || item.kind == .people else {
            throw StoryTaskProblem.changed
        }
        let settings = environment.settings()
        guard settings.enabled, item.kind == .world ? settings.world : settings.people else {
            throw StoryTaskProblem.disabled
        }
        let configuration = try environment.resolve(item.kind, settings, nil)
        return try await store.previewAssistanceRetry(item, sessionID:sessionID,
            settings:settings, configuration:configuration)
    }

    /// Each confirmation submits at most one attempt. A true result retires
    /// this selection. A partial result requires a fresh, narrower preview.
    public func retryStoryAssistance(_ request: StoryWorldRequest) async throws -> Bool {
        try await retryStoryAssistance(request, environment:.live) { configuration, body in
            try await StoryModelTransport.complete(configuration:configuration, body:body) { _ in }
        }
    }

    func retryStoryAssistance(_ request: StoryWorldRequest, environment: StoryAutomaticEnvironment,
                              completion: @escaping StoryCompletion) async throws -> Bool {
        guard !request.automatic, request.isAssistanceRetry else { throw StoryTaskProblem.changed }
        let scope = request.scope, attempt = UUID()
        // Claim synchronously, including the wait for the scheduler. A second
        // tap must not become a second paid attempt after the first finishes.
        try claimWorldRequest(scope, attempt:attempt)
        defer { releaseWorldRequest(scope, attempt:attempt) }

        let writer = store
        let batch = try await writer.assistanceRetryBatch(request)
        let packet = try StoryAutomaticRequest(stage:nil, scene:request)
        guard packet.slots == Set(batch.tickets.map(\.slot)) else { throw StoryTaskProblem.changed }
        let planner = StoryAutomaticPlanner(batch:batch, store:writer, environment:environment, fallback:nil)
        let validate: @Sendable () async throws -> Void = {
            try await packet.validate(store:writer, environment:environment, fallback:nil)
        }
        // Reuse publication and disclosure checks, not the automatic budget,
        // backoff, stage summary, plugins or main-story transport.
        return try await environment.scheduler.runPersisting(request.kind, sessionID:request.sessionID,
            turn:request.turn, automatic:false, purposes:packet.purposes, admissionCheck:validate, operation:{
                try await validate()
                return try await completion(packet.configuration, packet.body)
            }, save:{ reply in
                let receipt = try await planner.publish(reply, for:packet)
                return (result:receipt.pending == nil, pending:receipt.pending)
            })
    }
}
