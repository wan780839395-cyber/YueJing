import Foundation

/// The reply can be replaced without changing its turn number. Selecting another
/// speaker or persona can also change the view without editing the transcript.
/// Keep this immutable snapshot local. It is never encoded in a model request.
public final class StoryWorldTarget: Identifiable, Equatable, Sendable {
    public var id: UUID { replyID ?? sessionID }
    public var sessionID: UUID { owner.id }
    public let turn: Int
    private let owner: StorySession
    private let replyID: UUID?
    private let revision: Int

    fileprivate init(_ session: StorySession, _ tip: StoryTurn?, _ revision: Int) {
        owner = session
        replyID = tip?.id
        turn = tip?.sequence ?? 0
        self.revision = revision
    }
    func matches(_ session: StorySession, _ tip: StoryTurn?, _ revision: Int,
                 scene: StoryWorldFrame? = nil) -> Bool {
        guard replyID == tip?.id, turn == (tip?.sequence ?? 0), owner.isSameCast(as: session) else { return false }
        if self.revision == revision { return true }
        guard let scene else { return false }
        if let tip {
            return StoryWorldJournal.isDirectorAnnotation(tip, in: scene, sessionID: session.id,
                                                          from: self.revision, to: revision)
        }
        guard turn == 0 else { return false }
        return StoryWorldJournal.isOpeningDirectorAnnotation(session, in: scene,
                                                             from: self.revision, to: revision)
    }
    public static func == (lhs: StoryWorldTarget, rhs: StoryWorldTarget) -> Bool {
        lhs.revision == rhs.revision && lhs.replyID == rhs.replyID && lhs.turn == rhs.turn && lhs.owner == rhs.owner
    }
}

public struct StoryWorldBookSuggestion: Sendable, Equatable, Identifiable {
    public let id = UUID()
    public let content, evidence: String
    public let keywords: [String]
    let sessionID: UUID
    let target: StoryWorldTarget
    let cursor: StoryWorldCursor
}

/// A visible recovery action belongs to one saved reply, even if another reply
/// takes the same turn number while the settings sheet is open.
public struct StoryWorldRecovery: Equatable, Sendable {
    public var sessionID: UUID { target.sessionID }
    public var turn: Int { target.turn }
    let target: StoryWorldTarget
}

extension LibraryStore {
    private func currentWorld(_ id: UUID) throws -> (StorySession, StoryTurn?, Int, StoryWorldFrame?) {
        let session = try storyCastSnapshot(id)
        guard !session.isPureTavern else { throw StoryTaskProblem.disabled }
        let tip = try worldTip(sessionID: id, asReader: session)
        let frame = StoryWorldJournal.latest(id)
        guard frame?.cursor == StoryWorldJournal.head(id) else { throw StoryTaskProblem.changed }
        return (session, tip.turn, tip.revision, frame)
    }

    public func worldPlanTarget(sessionID id: UUID, turn: Int) throws -> StoryWorldTarget {
        let (session, tip, revision, _) = try currentWorld(id)
        guard (tip?.sequence ?? 0) == turn else { throw StoryTaskProblem.changed }
        return StoryWorldTarget(session, tip, revision)
    }

    private func editableWorld(_ id: UUID, expected: StoryWorldTarget? = nil) throws -> StoryWorldFrame {
        let (session, turn, revision, current) = try currentWorld(id)
        if let expected, !expected.matches(session, turn, revision, scene: current) { throw StoryTaskProblem.changed }
        if let current, current.cursor.turn == (turn?.sequence ?? 0) { return current }
        return StoryWorldFrame(turn: turn?.sequence ?? 0, prior: current, stage: .init(),
                               source: nil, settings: .load())
    }

    public func planWorldEvent(sessionID id: UUID, title raw: String, subjects: [String], afterMinutes: Int, certain: Bool,
                               channel: String, expectedTurn: Int, expected: StoryWorldTarget? = nil) throws {
        let title = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, afterMinutes >= 0 else { throw StoryTaskProblem.noEvidence }
        var frame = try editableWorld(id, expected:expected)
        guard expectedTurn == frame.cursor.turn else { throw StoryTaskProblem.changed }
        let due = frame.state.minute.addingReportingOverflow(afterMinutes)
        guard !due.overflow else { throw StoryTaskProblem.noEvidence }
        let event = StoryWorldPlan(title: title, dueMinute: due.partialValue, subjects: subjects, certain: certain,
                                   channel: channel, createdTurn: frame.cursor.turn)
        if afterMinutes == 0 && certain {
            frame.news.append(event.arrival(turn: frame.cursor.turn))
        } else {
            frame.state.schedule(event)
            guard frame.state.plans.contains(event) else { throw StoryTaskProblem.noEvidence }
        }
        try persistWorld(frame, id: id)
    }

    public func finishWorldEvent(sessionID id: UUID, plan: StoryWorldPlan, confirmed: Bool,
                                 expected: StoryWorldTarget? = nil) throws {
        var frame = try editableWorld(id, expected:expected)
        guard plan.known, frame.state.plans.contains(plan) else { throw StoryTaskProblem.changed }
        frame.state.plans.removeAll { $0.id == plan.id }
        if confirmed {
            frame.news.append(plan.arrival(turn:frame.cursor.turn, confirmedAt:frame.state.minute))
        }
        try persistWorld(frame, id: id)
    }

    private func persistWorld(_ frame: StoryWorldFrame, id: UUID) throws {
        let current = StoryWorldJournal.head(id)
        if current == frame.cursor { try StoryWorldJournal.revise(frame, sessionID:id) }
        else {
            guard frame.previous == current else { throw StoryTaskProblem.changed }
            try StoryWorldJournal.stage(frame, sessionID: id, expected: current)
            StoryWorldJournal.publish(frame.cursor, sessionID: id)
        }
    }

    private func recoverySource(_ id: UUID) throws -> (session: StorySession, turn: StoryTurn, target: StoryWorldRecovery) {
        let (session, tip, revision, frame) = try currentWorld(id)
        guard let tip, tip.canContinueReply, !session.heardTurn(tip).isHearingProjection,
              (frame?.cursor.turn ?? 0) < tip.sequence || (frame?.cursor.turn == tip.sequence && frame?.source == nil),
              tip.narration.contains(where: { !$0.isWhitespace }) else { throw StoryTaskProblem.notReady }
        return (session, tip, StoryWorldRecovery(target:StoryWorldTarget(session, tip, revision)))
    }

    /// Called only for a missing scene after the local overview is already available.
    /// Never expose the contents of a restricted turn, including why it was restricted.
    public func worldRecoveryTarget(sessionID id: UUID, turn: Int) throws -> StoryWorldRecovery? {
        do {
            let target = try recoverySource(id).target
            return target.turn == turn ? target : nil
        } catch StoryTaskProblem.notReady {
            return nil
        }
    }

    /// Manual recovery only re-reads public, saved prose. It does not replay a
    /// plugin, arm automatic portraits or send a model request.
    public func recoverWorldScene(sessionID id: UUID, expected: StoryWorldRecovery? = nil) throws {
        let (session, turn, target) = try recoverySource(id)
        if let expected, expected != target { throw StoryTaskProblem.changed }
        let settings = StoryWorldSettings.load()
        guard settings.enabled else { throw StoryTaskProblem.disabled }
        try StoryWorldProcessor.record(session: session, turn: turn, raw: nil, variables: [:],
            excludedTags: [], settings: settings, armPortraits: false)
    }

    func worldJobs(sessionID id: UUID, after turn: StoryTurn, settings: StoryWorldSettings,
                   owner: StorySession? = nil) throws -> [StoryWorldInference.Work] {
        try automaticScene(sessionID:id, after:turn, settings:settings, owner:owner)?.jobs ?? []
    }

    func automaticScene(sessionID id: UUID, after turn: StoryTurn, settings: StoryWorldSettings,
                        owner: StorySession?, pending: Set<UUID> = [], deferredWorld: Bool = false) throws
        -> (jobs: [StoryWorldInference.Work], waiting: Set<UUID>)? {
        let (session, current, revision, frame) = try currentWorld(id)
        guard owner?.isSameCast(as:session) != false,
              let frame, let current, current.id == turn.id, frame.cursor.turn == turn.sequence,
              frame.source?.turnID == turn.id, !current.isSystem, current.messageKind != .ooc,
              frame.source?.contentDigest == StoryIllustrationSource(turn:turn).contentDigest,
              StoryWorldJournal.positions(.init(turn:current), frame:frame, sessionID:id) != nil else { return nil }
        let people = StoryPeople.project(session: session, sheets: StoryCharacterVisualStore.load(sessionID:id))
        let target = StoryWorldTarget(session, current, revision)
        let waiting = StoryWorldInference.waitingPeople(people, ids:pending)
        var jobs = StoryWorldInference.jobs(settings:settings, frame:frame, people:people,
                                            deferredPeople:waiting, deferredWorld:deferredWorld)
        for i in jobs.indices { jobs[i].origin = target }
        return (jobs, waiting)
    }

    func prepareWorldRequest(_ work: StoryWorldInference.Work, sessionID id: UUID, settings: StoryWorldSettings,
                             configuration: StoryModelConfiguration, automatic: Bool,
                             expected: UUID? = nil,
                             retry: StoryPendingAssistance.Retry? = nil) throws -> StoryWorldRequest {
        let (session, tip, revision, frame) = try currentWorld(id)
        if let target = work.origin, !target.matches(session, tip, revision, scene: frame) { throw StoryTaskProblem.changed }
        if let expected {
            guard tip?.id == expected, frame?.cursor.turn == tip?.sequence else { throw StoryTaskProblem.changed }
        }
        if automatic {
            guard configuration.directStorySend else { throw StoryModelVaultError.directSendNotApproved }
            guard let frame, !work.purposes.isEmpty, settings.strategy != .lean,
                  work.purposes.isDisjoint(with:frame.assists),
                  !work.purposes.contains(.people) || settings.automaticPeople,
                  !work.purposes.contains(.world) || settings.automaticWorld else { throw StoryTaskProblem.changed }
        }
        if work.kind != .people || retry != nil {
            guard let tip, let frame, frame.cursor.turn == tip.sequence, frame.source != nil,
                  StoryWorldJournal.positions(.init(turn:tip), frame:frame, sessionID:id) != nil
            else { throw StoryTaskProblem.notReady }
        }
        let sheets = StoryPeople.project(session:session, sheets:StoryCharacterVisualStore.load(sessionID:id))
        return try StoryWorldInference.prepare(work:work, sessionID:id, configuration:configuration,
            settings:settings, automatic:automatic, frame:frame, turn:tip, revision:revision, sheets:sheets,
            origin:StoryWorldTarget(session, tip, revision), retry:retry)
    }

    @discardableResult
    func validateWorldRequest(_ request: StoryWorldRequest,
                              readSettings: @Sendable () -> StoryWorldSettings = { .load() }) throws
        -> (saved: [StoryCharacterVisualSheet], projected: [StoryCharacterVisualSheet]) {
        try Task.checkCancellation()
        let id = request.sessionID
        let (session, tip, revision, frame) = try currentWorld(id)
        guard request.origin?.matches(session, tip, revision, scene: request.kind == .worldBook ? nil : frame) == true,
              frame?.cursor == request.cursor,
              request.source?.turnID == tip?.id, request.turn == (tip?.sequence ?? 0),
              request.settings == readSettings() else { throw StoryTaskProblem.changed }
        if let retry = request.retry { try validateAssistanceTickets(retry) }
        if let tip, let source = request.source {
            let current = StoryIllustrationSource(turn:tip)
            if source.contentDigest != current.contentDigest {
                guard let frame, frame.source?.contentDigest == source.contentDigest,
                      StoryWorldJournal.positions(current, frame:frame, sessionID:id) != nil else { throw StoryTaskProblem.changed }
            }
        } else if tip == nil, let source = request.source {
            guard let frame, frame.cursor.turn == 0,
                  frame.source?.contentDigest == source.contentDigest ||
                    StoryWorldJournal.positions(source, frame: frame, sessionID: id) != nil else {
                throw StoryTaskProblem.changed
            }
            if let openingText = session.displayOpening ?? session.customOpening,
               !openingText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let chapterTitle = session.profile?.cast?.openingChapter?.title
                let currentOpening = StoryIllustrationSource(opening: openingText, chapterTitle: chapterTitle)
                guard currentOpening.contentDigest == source.contentDigest ||
                        StoryWorldJournal.positions(currentOpening, frame: frame, sessionID: id) != nil else {
                    throw StoryTaskProblem.changed
                }
            }
        }
        let saved = StoryCharacterVisualStore.load(sessionID:id)
        let people = StoryPeople.project(session:session, sheets:saved)
        let byID = Dictionary(people.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        if request.reviewCast, !request.isManualRescan, StoryContinuityLedgerStore.loadStateAnchor(sessionID: id)
            .manuallyEditedFields.contains("presentCharacters") { throw StoryTaskProblem.changed }
        // Validate target actors strictly on text/identity fields while allowing concurrent
        // same-body portrait creation or lock changes (portraits are preserved during merge).
        for actor in request.actors.values {
            guard let person = byID[actor.id], person.dossier == actor.dossier,
                  person.aliases == actor.aliases,
                  person.isProtagonist == actor.isProtagonist,
                  person.name == actor.name, person.bodyIdentity == actor.bodyIdentity,
                  person.appearanceTokens == actor.appearanceTokens, person.outfitTokens == actor.outfitTokens else {
                throw StoryTaskProblem.changed
            }
        }
        // Background knownCast entries are read-only context; only reject if an entry was
        // deleted, renamed, or replaced its body identity while the request was in flight.
        for actor in request.knownCast.values where request.actors[actor.id] == nil {
            guard let person = byID[actor.id],
                  person.isProtagonist == actor.isProtagonist,
                  person.name == actor.name,
                  person.bodyIdentity == actor.bodyIdentity else {
                throw StoryTaskProblem.changed
            }
        }
        // Keep undisclosed names reserved for local collision checks only.
        // They never enter the wire projection or the visible roster.
        if request.reviewCast {
            return (saved, people + saved.filter { !$0.dossier.isKnown })
        }
        return (saved, people)
    }

    func finishWorldRequest(_ request: StoryWorldRequest, reply: String,
                            readSettings: @Sendable () -> StoryWorldSettings = { .load() }) throws -> StoryWorldBookSuggestion? {
        let (old, projected) = try validateWorldRequest(request, readSettings:readSettings)
        let id = request.sessionID
        if request.kind == .worldBook {
            struct Proposal: Decodable { let keywords: [String], content: String, evidence: String }
            guard let target = request.origin, let cursor = request.cursor, let frame = StoryWorldJournal.read(cursor,sessionID:id),
                  let sanitized = StoryModelJSONSanitizer.sanitizedContainer(from: StoryThinkingExtractor.extract(from: reply).prose, open: "{", close: "}"),
                  let result = try? JSONDecoder().decode(Proposal.self, from:Data(sanitized.utf8)),
                  !result.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !result.evidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  frame.stage.summary.contains(result.evidence) || frame.stage.paragraphs.contains(where: { $0.contains(result.evidence) })
            else { throw StoryTaskProblem.noEvidence }
            let keywords = result.keywords.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            guard !keywords.isEmpty else { throw StoryTaskProblem.noEvidence }
            return .init(content:result.content, evidence:result.evidence, keywords:keywords, sessionID:id,
                         target:target, cursor:cursor)
        }
        var frame = try editableWorld(id)
        let delta: StorySceneCast.Delta
        if request.reviewCast {
            delta = try StoryWorldInference.mergeAutomatic(reply, for: request, frame: &frame, current: projected).delta
        } else {
            delta = try StoryWorldInference.merge(StoryWorldReply.decode(reply), for: request, frame: &frame, current: projected)
        }
        try persistWorldResult(request, frame:frame, delta:delta, old:old)
        try? retireAutomaticScene(request, changed:delta.ids)
        return nil
    }

    func preparePrologueCastRequest(sessionID id: UUID, openingText: String,
                                    settings: StoryWorldSettings,
                                    automatic: Bool = true,
                                    fallback: StoryModelConfiguration? = nil,
                                    explicitConfiguration: StoryModelConfiguration? = nil) throws -> StoryWorldRequest? {
        let (session, tip, _, _) = try currentWorld(id)
        guard tip == nil, !session.isPureTavern, settings.enabled else { return nil }
        let liveOpening = (session.displayOpening ?? session.customOpening)
            .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 } ?? openingText
        guard !liveOpening.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        guard let frame = try StoryWorldProcessor.recordOpening(session: session, openingText: liveOpening, settings: settings) else {
            return nil
        }
        guard settings.people, frame.cursor.turn == 0, !frame.assists.contains(.people) else { return nil }
        if automatic {
            guard settings.automaticPeople, settings.strategy != .lean else { return nil }
        }
        let sheets = StoryPeople.project(session: session, sheets: StoryCharacterVisualStore.load(sessionID: id))
        let job: StoryWorldInference.Work
        if automatic {
            let jobs = StoryWorldInference.jobs(settings: settings, frame: frame, people: sheets)
            guard let found = jobs.first(where: { $0.purposes.contains(.people) }) else { return nil }
            job = found
        } else {
            guard let found = StoryWorldInference.manualProloguePeopleJob(settings: settings, frame: frame, people: sheets) else {
                return nil
            }
            job = found
        }
        let config = try explicitConfiguration ?? StoryWorldInference.configuration(for: .people, settings: settings, fallback: fallback)
        return try prepareWorldRequest(job, sessionID: id, settings: settings, configuration: config, automatic: automatic)
    }

    func prepareSceneCastRescanRequest(sessionID id: UUID,
                                       settings: StoryWorldSettings,
                                       fallback: StoryModelConfiguration? = nil,
                                       explicitConfiguration: StoryModelConfiguration? = nil) throws -> StoryWorldRequest {
        let (session, tip, _, existingFrame) = try currentWorld(id)
        guard !session.isPureTavern, settings.enabled, settings.people else { throw StoryTaskProblem.disabled }
        let frame: StoryWorldFrame
        if let tip {
            if let existingFrame, existingFrame.cursor.turn == tip.sequence, existingFrame.source != nil {
                frame = existingFrame
            } else {
                guard let recorded = try StoryWorldProcessor.record(
                    session: session, turn: tip, raw: nil, variables: [:],
                    excludedTags: [], settings: settings, armPortraits: false
                ) else { throw StoryTaskProblem.noEvidence }
                frame = recorded
            }
        } else {
            let liveOpening = (session.displayOpening ?? session.customOpening)
                .flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
            guard let liveOpening,
                  let recorded = try StoryWorldProcessor.recordOpening(
                      session: session, openingText: liveOpening, settings: settings, armPortraits: false
                  ) else { throw StoryTaskProblem.noEvidence }
            frame = recorded
        }
        let sheets = StoryPeople.project(session: session, sheets: StoryCharacterVisualStore.load(sessionID: id))
        guard let job = StoryWorldInference.manualSceneCastJob(settings: settings, frame: frame, people: sheets) else {
            throw StoryTaskProblem.noEvidence
        }
        let config = try explicitConfiguration ?? StoryWorldInference.configuration(for: .people, settings: settings, fallback: fallback)
        return try prepareWorldRequest(job, sessionID: id, settings: settings, configuration: config, automatic: false)
    }

    func finishAutomaticWorld(_ request: StoryWorldRequest, reply: String,
                              readSettings: @Sendable () -> StoryWorldSettings, batch: StoryAutomaticBatch) throws
        -> (completedPeople: Set<UUID>, castReviewed: Bool, worldComplete: Bool, applied: Set<StoryTaskKind>) {
        let (old, projected) = try validateWorldRequest(request, readSettings:readSettings)
        var slots = Set(request.targets.map(StoryAutomaticTicket.person))
        if request.reviewCast { slots.insert(StoryAutomaticTicket.cast) }
        if request.includesWorld { slots.insert("world") }
        guard batch.sessionID == request.sessionID, slots.isSubset(of:try currentAutomaticWork(batch)) else {
            throw StoryTaskProblem.changed
        }
        var frame = try editableWorld(request.sessionID)
        let result = try StoryWorldInference.mergeAutomatic(reply, for:request, frame:&frame, current:projected)
        if !result.applied.isEmpty {
            try persistWorldResult(request, frame:frame, delta:result.delta, old:old)
            // Finish before the next turn can register. The projected dossier
            // and world clock also record success if the app exits between stores.
            var completed = Set(result.completedPeople.map(StoryAutomaticTicket.person))
            if result.castReviewed { completed.insert(StoryAutomaticTicket.cast) }
            if result.worldComplete { completed.insert("world") }
            try settleAutomaticWork(batch, slots:completed, status:nil, attempted:true)
        }
        return (result.completedPeople, result.castReviewed, result.worldComplete, result.applied)
    }

    private func persistWorldResult(_ request: StoryWorldRequest, frame next: StoryWorldFrame,
                                    delta changes: StorySceneCast.Delta, old: [StoryCharacterVisualSheet]) throws {
        let id = request.sessionID
        var frame = next
        var delta = changes
        // Persist the identities behind a newly completed companion's ties, including the opening
        // persona. Projecting an entire hand into a save here would mutate unrelated people.
        let original = Set(old.map(\.id))
        let linked = Set(delta.sheets.filter { delta.ids.contains($0.id) }.flatMap { $0.dossier.relations.keys })
        for index in delta.sheets.indices where !original.contains(delta.sheets[index].id) &&
            linked.contains(delta.sheets[index].id) && delta.sheets[index].dossier.isKnown {
            delta.sheets[index].effectiveTurnIndex = request.turn
            delta.sheets[index].automaticTurn = request.turn
            delta.ids.insert(delta.sheets[index].id)
        }
        frame.cursor = StoryWorldCursor(turn:request.turn)
        try Task.checkCancellation()
        try StoryWorldJournal.stage(frame, sessionID:id, expected:request.cursor)
        try StoryCharacterVisualStore.commitScene(delta, replacing:old, sessionID:id, defaults:.standard)
        if request.reviewCast, let present = frame.stage.present,
           !StoryContinuityLedgerStore.loadStateAnchor(sessionID: id).manuallyEditedFields.contains("presentCharacters") {
            StoryContinuityLedgerStore.applyScene(.init(presentCharacters: present), sessionID: id, turn: request.turn, defaults: .standard)
        }
        StoryWorldJournal.publish(frame.cursor, sessionID:id)
        StoryCharacterVisualStore.notifyChanges(sessionID:id, ids:delta.ids, portraitIDs:delta.portraitIDs, defaults:.standard)
    }

    public func adoptWorldSuggestion(_ suggestion: StoryWorldBookSuggestion) throws {
        let id = suggestion.sessionID
        let (session, tip, revision, frame) = try currentWorld(id)
        guard suggestion.target.matches(session, tip, revision), frame?.cursor == suggestion.cursor, tip?.sequence == suggestion.cursor.turn
        else { throw StoryTaskProblem.changed }
        let existing = try storyWorldBookEntries(sessionID: id)
        guard !existing.contains(where: { $0.content == suggestion.content }) else { throw StoryTaskProblem.noEvidence }
        let row = StoryWorldBookRecord(sessionID:id, keywords:suggestion.keywords, content:suggestion.content)
        try saveOwnedStoryWorldBookEntry(row, replacing:nil, in:id)
    }
}

extension LibraryService {
    public nonisolated static var worldDidChange: Notification.Name { StoryWorldJournal.changed }
    public nonisolated func worldSnapshot(sessionID id: UUID) async throws -> StoryWorldSnapshot {
        let cursor = StoryWorldJournal.head(id)
        let latest = StoryWorldJournal.read(cursor, sessionID:id)
        guard cursor == nil || latest != nil else { throw StoryTaskProblem.changed }
        let events = latest?.news ?? []
        guard StoryWorldJournal.head(id) == cursor else { throw StoryTaskProblem.changed }
        return .init(latest, settings:.load(), reports:events)
    }

    public nonisolated func worldReports(sessionID id: UUID) async throws -> [StoryWorldEvent] {
        let cursor = StoryWorldJournal.head(id)
        let events = try StoryWorldJournal.events(id, startingAt:cursor, includeUnrevealed:false)
        guard StoryWorldJournal.head(id) == cursor else { throw StoryTaskProblem.changed }
        return events
    }

    /// Only the separate, explicitly confirmed yearbook can show unrevealed events.
    public nonisolated func worldYearbook(sessionID id: UUID) async throws -> [StoryWorldEvent] {
        let cursor = StoryWorldJournal.head(id)
        let events = try StoryWorldJournal.events(id, startingAt:cursor, includeUnrevealed:true)
        guard StoryWorldJournal.head(id) == cursor else { throw StoryTaskProblem.changed }
        return events
    }

    public func previewWorldRequest(sessionID: UUID, kind: StoryTaskKind, personID: UUID? = nil) async throws -> StoryWorldRequest {
        guard (kind == .people && personID != nil) || kind == .world || kind == .worldBook else { throw StoryTaskProblem.notReady }
        let targets = Set([personID].compactMap { $0 })
        let work = StoryWorldInference.Work(kind:kind, purposes:[kind], targets:targets)
        let settings = StoryWorldSettings.load()
        guard settings.enabled, kind != .people || settings.people, kind != .world || settings.world else {
            throw StoryTaskProblem.disabled
        }
        let config = try StoryWorldInference.configuration(for:kind, settings:settings)
        return try await store.prepareWorldRequest(work, sessionID:sessionID, settings:settings,
                                                   configuration:config, automatic:false)
    }

    public func sendWorldRequest(_ request: StoryWorldRequest) async throws -> StoryWorldBookSuggestion? {
        guard !request.automatic, !request.isAssistanceRetry else { throw StoryTaskProblem.changed }
        return try await runWorldRequest(request) { configuration, data in
            try await StoryModelTransport.complete(configuration:configuration, body:data) { _ in }
        }
    }

    /// Idempotently indexes the prologue (turn 0) cast, setting cues, and protagonist/companion dossiers.
    /// Safe to invoke when a new session opens or after saving a revised prologue; never repeats once
    /// the same prologue digest has already been indexed.
    public func indexPrologueCastIfNeeded(sessionID id: UUID, openingText: String,
                                          fallback: StoryModelConfiguration? = nil) async {
        try? await indexPrologueCastIfNeeded(sessionID: id, openingText: openingText, fallback: fallback,
                                             explicitConfiguration: nil,
                                             settings: StoryWorldSettings.load(), scheduler: .shared) { configuration, data in
            try await StoryModelTransport.complete(configuration: configuration, body: data) { _ in }
        }
    }

    /// Manual trigger from the World panel at turn 0 to extract or retry prologue characters immediately.
    /// Returns `true` when a prologue indexing request ran and persisted, or `false` when already indexed.
    @discardableResult
    public func syncPrologueCastNow(sessionID id: UUID, fallback: StoryModelConfiguration? = nil) async throws -> Bool {
        try await syncPrologueCastNow(sessionID: id, fallback: fallback, explicitConfiguration: nil,
                                      settings: StoryWorldSettings.load(), scheduler: .shared) { configuration, data in
            try await StoryModelTransport.complete(configuration: configuration, body: data) { _ in }
        }
    }

    @discardableResult
    func syncPrologueCastNow(sessionID id: UUID,
                             fallback: StoryModelConfiguration? = nil,
                             explicitConfiguration: StoryModelConfiguration? = nil,
                             settings: StoryWorldSettings,
                             scheduler: StoryTaskScheduler,
                             completion: @escaping StoryCompletion) async throws -> Bool {
        guard settings.enabled, settings.people else { throw StoryTaskProblem.disabled }
        guard let request = try await store.preparePrologueCastRequest(
            sessionID: id, openingText: "", settings: settings, automatic: false,
            fallback: fallback, explicitConfiguration: explicitConfiguration
        ) else { return false }
        _ = try await runWorldRequest(request, scheduler: scheduler, readSettings: { settings }, completion: completion)
        return true
    }

    /// Manual one-tap rescan of the current scene's cast (prologue or any turn >= 1).
    /// Returns the number of characters added or updated without overwriting locked fields or portraits.
    @discardableResult
    public func rescanCurrentSceneCast(sessionID id: UUID, fallback: StoryModelConfiguration? = nil) async throws -> Int {
        try await rescanCurrentSceneCast(sessionID: id, fallback: fallback, explicitConfiguration: nil,
                                         settings: StoryWorldSettings.load(), scheduler: .shared) { configuration, data in
            try await StoryModelTransport.complete(configuration: configuration, body: data) { _ in }
        }
    }

    @discardableResult
    func rescanCurrentSceneCast(sessionID id: UUID,
                                fallback: StoryModelConfiguration? = nil,
                                explicitConfiguration: StoryModelConfiguration? = nil,
                                settings: StoryWorldSettings,
                                scheduler: StoryTaskScheduler,
                                completion: @escaping StoryCompletion) async throws -> Int {
        guard settings.enabled, settings.people else { throw StoryTaskProblem.disabled }
        let before = Dictionary(
            StoryCharacterVisualStore.load(sessionID: id).map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let request = try await store.prepareSceneCastRescanRequest(
            sessionID: id, settings: settings, fallback: fallback, explicitConfiguration: explicitConfiguration
        )
        _ = try await runWorldRequest(request, scheduler: scheduler, readSettings: { settings }, completion: completion)
        let after = StoryCharacterVisualStore.load(sessionID: id)
        return after.filter { before[$0.id] != $0 }.count
    }

    func indexPrologueCastIfNeeded(sessionID id: UUID, openingText: String,
                                   fallback: StoryModelConfiguration? = nil,
                                   explicitConfiguration: StoryModelConfiguration? = nil,
                                   settings: StoryWorldSettings,
                                   scheduler: StoryTaskScheduler,
                                   completion: @escaping StoryCompletion) async throws {
        let trimmed = openingText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, settings.enabled else { return }
        let barrierToken = StoryCastIndexingBarrier.shared.begin(sessionID: id, turn: 0)
        defer { StoryCastIndexingBarrier.shared.end(sessionID: id, turn: 0, token: barrierToken) }
        let request: StoryWorldRequest?
        do {
            request = try await store.preparePrologueCastRequest(
                sessionID: id, openingText: openingText, settings: settings, automatic: true,
                fallback: fallback, explicitConfiguration: explicitConfiguration
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch let problem as StoryTaskProblem where problem == .disabled || problem == .noEvidence || problem == .changed {
            throw problem
        } catch {
            await scheduler.noteFailure(.people, sessionID: id, turn: 0, error: error)
            throw error
        }
        guard let request else { return }
        guard await scheduler.automaticTextAvailability(sessionID: id, turn: 0) != .textDisabled else { return }
        _ = try await runWorldRequest(request, scheduler: scheduler, readSettings: { settings }, completion: completion)
    }

    func claimWorldRequest(_ scope: StoryWorldRequest.Scope, attempt: UUID) throws {
        if let running = runningWorldJobs[scope], running != attempt { throw StoryGenerationError.busy }
        runningWorldJobs[scope] = attempt
    }

    func releaseWorldRequest(_ scope: StoryWorldRequest.Scope, attempt: UUID) {
        if runningWorldJobs[scope] == attempt { runningWorldJobs[scope] = nil }
    }

    /// Locally enriches a cast-indexing request with 1–2 early descriptive original-book paragraphs
    /// for named canonical characters so their initial dossiers match the novel without spoiling secrets.
    func attachCanonReferencesIfNeeded(_ request: StoryWorldRequest) async -> StoryWorldRequest {
        guard request.includesPeople else { return request }
        guard let session = try? await store.storyCastSnapshot(request.sessionID),
              !session.isStandalone, !session.isPureTavern, !session.bookID.isEmpty else {
            return request
        }
        let divergence = StoryDivergenceStore.load(sessionID: session.id)
        let settings = divergence.references ?? .init()
        guard settings.scope != .openingOnly else { return request }
        let evidenceText = request.publicEvidence.joined(separator: "\n")
        var names: [String] = []
        var seen = Set<String>()
        func addName(_ raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 2, !StoryBookFactExtractor.isGenericTriggerWord(trimmed),
                  seen.insert(trimmed.lowercased()).inserted else { return }
            names.append(trimmed)
        }
        let candidateSheets = Array(request.actors.values) + Array(request.knownCast.values)
        var entityGroups: [[String]] = []
        // Prioritize unnamed canonical roles alongside named ones so initial appearance/outfit dossiers
        // align with the original book without exposing unrevealed true names.
        let orderedCandidates = candidateSheets.sorted { lhs, rhs in
            let lUnnamed = lhs.firstPublicTitle != nil
            let rUnnamed = rhs.firstPublicTitle != nil
            if lUnnamed != rUnnamed { return lUnnamed }
            return lhs.name < rhs.name
        }
        for sheet in orderedCandidates {
            if sheet.isProtagonist && session.roleKind != .canon { continue }
            let terms = StoryBookFactExtractor.searchableTermsForCharacter(
                name: sheet.name,
                aliases: sheet.aliases,
                firstPublicTitle: sheet.firstPublicTitle,
                roleTag: sheet.dossier.roleTag
            )
            guard !terms.isEmpty else { continue }
            let mentioned = request.targets.contains(sheet.id)
                || terms.contains(where: { evidenceText.localizedCaseInsensitiveContains($0) })
            if mentioned {
                entityGroups.append(terms)
                if let primaryTerm = terms.first {
                    addName(primaryTerm)
                }
            }
        }
        if request.reviewCast, !request.publicEvidence.isEmpty {
            let extracted = StoryBookFactExtractor.extractKeywords(
                from: request.publicEvidence,
                roleName: session.roleKind == .canon ? session.roleName : "",
                priorityEntityGroups: entityGroups
            )
            for term in extracted.prefix(6) {
                addName(term)
            }
        }
        guard !names.isEmpty else { return request }
        let snippets = (try? await canonCharacterReferences(for: Array(names.prefix(6)), session: session, settings: settings, maxPerName: 2)) ?? []
        guard !snippets.isEmpty else { return request }
        return request.attachingCanonReferences(snippets)
    }

    func runWorldRequest(_ request: StoryWorldRequest, scheduler: StoryTaskScheduler = .shared,
                         readSettings: @escaping @Sendable () -> StoryWorldSettings = { .load() },
                         completion: @escaping StoryCompletion) async throws -> StoryWorldBookSuggestion? {
        guard !request.isAssistanceRetry else { throw StoryTaskProblem.changed }
        let id = request.sessionID
        let scope = request.scope
        guard runningWorldJobs[scope] == nil else { throw StoryGenerationError.busy }
        let attempt = UUID()
        // Manual submissions claim the preview before the first suspension.
        // A world-book preview produces a proposal without moving the cursor,
        // so a second queued tap could otherwise pay again after the first.
        if !request.automatic { try claimWorldRequest(scope, attempt:attempt) }
        defer { releaseWorldRequest(scope, attempt: attempt) }
        let enriched = await attachCanonReferencesIfNeeded(request)
        let body = try enriched.body()
        try await store.validateWorldRequest(enriched, readSettings:readSettings)
        let writer = store
        return try await scheduler.run(enriched.kind, sessionID:id, turn:enriched.turn, automatic:enriched.automatic,
            admissionCheck: {
                // A paused background job has no claim on this frame. When it
                // resumes, validate it again before reserving its first attempt.
                try await self.claimWorldRequest(scope, attempt:attempt)
                _ = try await writer.validateWorldRequest(enriched, readSettings:readSettings)
            }, releaseForWait: {
                await self.releaseWorldRequest(scope, attempt: attempt)
            }) {
                try await writer.validateWorldRequest(enriched, readSettings:readSettings)
                let reply = try await completion(enriched.configuration, body)
                try Task.checkCancellation()
                guard reply.utf8.count <= StoryBuffer.maxBytes else { throw StoryGenerationError.budget }
                return try await writer.finishWorldRequest(enriched, reply:reply, readSettings:readSettings)
            }
    }
}
