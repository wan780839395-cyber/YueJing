import Foundation
import GRDB

/// Only fields the summary worker is allowed to write. A manual edit adopts
/// the current text and clears its automatic undo history.
struct StoryWorldBookChange: Codable, Equatable, Sendable {
    let sequence: Int
    let priorContent: String?
    let priorKeywords: [String]
}

extension StoryWorldBookRecord {
    mutating func rememberAnalysis(at sequence: Int, inserted: Bool) {
        var history = analysisHistory ?? []
        if history.last?.sequence != sequence {
            history.append(.init(sequence: sequence, priorContent: inserted ? nil : content,
                                 priorKeywords: inserted ? [] : keywords))
        }
        analysisHistory = history
    }

    func undoingAnalysis(from sequence: Int) -> Self? {
        guard var history = analysisHistory else { return self }
        var copy = self
        while let change = history.last, change.sequence >= sequence {
            guard let prior = change.priorContent else { return nil }
            copy.content = prior
            copy.keywords = change.priorKeywords
            history.removeLast()
        }
        copy.analysisHistory = history.isEmpty ? nil : history
        return copy
    }
}

extension StorySceneProjection {
    mutating func invalidateAnalysis(from sequence: Int, baseline: Self) {
        if let current = worldCursor, current.turn >= sequence { worldCursor = baseline.worldCursor }
        let preserved = divergence
        divergence = baseline.divergence
        keepPlayerChoices(from: preserved)
        divergence.forbiddenEvents = preserved.forbiddenEvents
        if let preservedHorizon = preserved.horizon {
            var restoredHorizon = divergence.horizon ?? StoryCanonHorizonState()
            restoredHorizon.pace = preservedHorizon.pace
            restoredHorizon.paused = preservedHorizon.paused
            divergence.horizon = restoredHorizon
        }
        let earlierFacts = Dictionary(baseline.facts.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        facts = facts.compactMap { fact in
            guard !fact.locked, let turn = fact.automaticTurn, turn >= sequence else { return fact }
            return earlierFacts[fact.id]
        }
        let earlierCharacters = Dictionary(baseline.characters.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        characters = characters.compactMap { sheet in
            guard let turn = sheet.automaticTurn, turn >= sequence else { return sheet }
            return earlierCharacters[sheet.id]
        }
        guard anchor.effectiveTurnIndex >= sequence else { return }
        let changed = anchor
        anchor = baseline.anchor
        let manual = changed.manuallyEditedFields
        if manual.contains("currentTime") { anchor.currentTime = changed.currentTime }
        if manual.contains("currentLocation") {
            anchor.currentLocation = changed.currentLocation
            if !changed.currentLocation.isEmpty, !anchor.visitedLocations.contains(changed.currentLocation) {
                anchor.visitedLocations.append(changed.currentLocation)
            }
        }
        if manual.contains("presentCharacters") {
            anchor.presentCharacters = changed.presentCharacters
            for name in changed.presentCharacters where !anchor.metCharacters.contains(name) { anchor.metCharacters.append(name) }
        }
        if manual.contains("keyItems") { anchor.keyItems = changed.keyItems }
        anchor.manuallyEditedFields.formUnion(manual)
        if !manual.isEmpty { anchor.effectiveTurnIndex = changed.effectiveTurnIndex }
    }

    func publishCorrection(to id: UUID) {
        StoryContinuityLedgerStore.restore(facts, anchor: anchor, sessionID: id)
        StoryCharacterVisualStore.restoreAfterStoryEdit(characters, sessionID: id)
        StoryDivergenceStore.save(divergence, sessionID: id)
        StoryWorldJournal.publish(worldCursor, sessionID: id)
    }
}

private extension StoryTimelineState {
    mutating func invalidateAnalysis(from sequence: Int, baseline: StorySceneProjection,
                                     priorActivations: [String: Int]?) {
        projection.invalidateAnalysis(from: sequence, baseline: baseline)
        entries = entries.compactMap { $0.undoingAnalysis(from: sequence) }
        let retained = Set(entries.map(\.id))
        entryOrder = entryOrder.filter { retained.contains($0.key) }
        activations = activations.filter { retained.contains($0.key) }
        if let priorActivations {
            // Keep later, independent hits. Only replace a timer started by
            // the edited action, removing it if there was no preceding hit.
            for (id, started) in activations where started == sequence {
                activations[id] = priorActivations[id]
            }
        }
    }
}

extension StoryAnalysisPublication {
    enum LoreWrite {
        case insert(StoryWorldBookRecord, order: Int64?)
        case replace(original: StoryWorldBookRecord, saved: StoryWorldBookRecord)
    }

    /// A model can repeat a fact from the live context, or propose a change
    /// rejected by a lock or a later turn. Neither belongs in an older frame.
    fileprivate func acceptedChanges(sessionID: UUID, sequence: Int)
        -> (updates: Self, priorFacts: [UUID: StoryContinuityFact]) {
        let defaults = destination.defaults
        var accepted: StoryContinuityLedgerDelta?
        var priorFacts: [UUID: StoryContinuityFact] = [:]
        if let delta {
            let facts = StoryContinuityLedgerStore.load(sessionID: sessionID, defaults: defaults)
            let anchor = StoryContinuityLedgerStore.loadStateAnchor(sessionID: sessionID, defaults: defaults)
            let result = StoryContinuityLedgerStore.applying(delta, to: facts, anchor: anchor, effectiveTurnIndex: sequence)
            let previous = Dictionary(facts.map { ($0.id, $0) }, uniquingKeysWith: { _, newer in newer })
            let changed = result.facts.filter { previous[$0.id] != $0 }
            for fact in changed { priorFacts[fact.id] = previous[fact.id] }
            let next = result.stateAnchor
            if !changed.isEmpty || next != anchor {
                accepted = .init(facts: changed,
                    currentTime: next.currentTime == anchor.currentTime ? nil : delta.currentTime,
                    currentLocation: next.currentLocation == anchor.currentLocation ? nil : delta.currentLocation,
                    presentCharacters: next.presentCharacters == anchor.presentCharacters ? nil : delta.presentCharacters,
                    keyItems: next.keyItems == anchor.keyItems ? nil : delta.keyItems)
            }
        }
        var acceptedVisuals: [StoryCharacterVisualStore.PreparedUpdate] = []
        if !visuals.isEmpty {
            var current = StoryCharacterVisualStore.load(sessionID: sessionID, defaults: defaults)
            var ignored: [StoryFavorabilityShiftSignal] = []
            for var update in visuals {
                guard let target = StoryCharacterVisualStore.applyForPublication(&update, to: &current, shifts: &ignored,
                    effectiveTurnIndex: sequence, sessionID: sessionID, defaults: defaults) else { continue }
                update.requiredID = target.id
                acceptedVisuals.append(update)
            }
        }
        return (.init(destination: destination, delta: accepted, visuals: acceptedVisuals), priorFacts)
    }

    /// A hidden note can own unrelated edits. Apply the visible turn's new
    /// analysis to each frame's own values, never a copy of the live tip.
    fileprivate func merge(into state: inout StoryTimelineState, sequence: Int,
                           priorFacts: [UUID: StoryContinuityFact], writes: [LoreWrite]) {
        for write in writes {
            switch write {
            case .insert(let row, let order):
                guard !state.entries.contains(where: { $0.id == row.id }) else { continue }
                state.entries.append(row)
                state.entryOrder[row.id] = order
            case .replace(let original, let saved):
                // A row added, edited or reassigned after this frame is not its original.
                guard let index = state.entries.firstIndex(of: original) else { continue }
                state.entries[index] = saved
            }
        }
        if var delta {
            delta.facts.removeAll { fact in
                if let prior = priorFacts[fact.id] { return !state.projection.facts.contains(prior) }
                return state.projection.facts.contains {
                    $0.kind == fact.kind && $0.subject.caseInsensitiveCompare(fact.subject) == .orderedSame
                }
            }
            let result = StoryContinuityLedgerStore.applying(delta, to: state.projection.facts,
                anchor: state.projection.anchor, effectiveTurnIndex: sequence)
            state.projection.facts = result.facts
            state.projection.anchor = result.stateAnchor
        }
        var ignored: [StoryFavorabilityShiftSignal] = []
        for update in visuals {
            StoryCharacterVisualStore.apply(update, to: &state.projection.characters, shifts: &ignored,
                                             effectiveTurnIndex: sequence)
        }
    }
}

enum StoryAnalysisInvalidation {
    static func updateHiddenSuffix(after sequence: Int, sessionID id: UUID, publication: StoryAnalysisPublication,
                                   writes: [StoryAnalysisPublication.LoreWrite], in db: Database) throws {
        let (accepted, priorFacts) = publication.acceptedChanges(sessionID: id, sequence: sequence)
        guard !writes.isEmpty || accepted.delta != nil || !accepted.visuals.isEmpty else { return }
        func merge(_ state: inout StoryTimelineState) {
            accepted.merge(into: &state, sequence: sequence, priorFacts: priorFacts, writes: writes)
        }
        try updateChoices(after: sequence, sessionID: id, in: db) { choice in
            guard var state = choice.state else { return false }
            merge(&state)
            guard state != choice.state else { return false }
            choice.state = state
            return true
        }
        try updateFrames(after: sequence, sessionID: id, in: db, transform: merge)
        try updateLegacyBaselines(after: sequence, sessionID: id, in: db, transform: merge)
    }

    /// An edit does not re-run plugins or ask a model to rewrite later turns.
    /// Retract derived summaries, including inactive alternatives and rewind points,
    /// so a later swipe or fork cannot silently reinstate them.
    static func apply(from sequence: Int, actionChanged: Bool, sessionID id: UUID, in db: Database) throws -> StorySceneProjection {
        let key = id.uuidString
        let frame = try StoryTimelineState.before(sequence, sessionID: id, in: db)
        let baseline = frame?.projection ?? StorySceneProjection.current(id, through: sequence - 1)
        let priorActivations: [String: Int]? = actionChanged
            ? try StoryTimelineState.priorActivations(before: sequence, frame: frame, sessionID: id, in: db)
            : nil
        try db.execute(sql: """
            DELETE FROM storyAnalysisSummaries WHERE turnID IN
                (SELECT id FROM storyTurns WHERE sessionID=? AND sequence>=?)
            """, arguments: [key, sequence])
        try db.execute(sql: "DELETE FROM storyVectorMemory WHERE sessionID=? AND turnSequence>=?", arguments: [key, sequence])
        let local = try StoryWorldBookRecord.fetchAll(db, sql: """
            SELECT * FROM storyWorldBookEntries WHERE sessionID=? AND analysisHistory IS NOT NULL
            """, arguments: [key])
        for item in local {
            try Task.checkCancellation()
            if let restored = item.undoingAnalysis(from: sequence) {
                if restored != item { try restored.update(db) }
            } else {
                try db.execute(sql: "DELETE FROM storyWorldBookEntries WHERE sessionID=? AND id=?", arguments: [key, item.id])
            }
        }
        try updateChoices(after: sequence, sessionID: id, in: db) { choice in
            let previous = choice.state
            choice.state?.invalidateAnalysis(from: sequence, baseline: baseline, priorActivations: priorActivations)
            if previous == choice.state, choice.summaries.isEmpty, choice.vector == nil { return false }
            choice.summaries = []
            choice.vector = nil
            return true
        }
        try updateFrames(after: sequence, sessionID: id, in: db) { next in
            next.invalidateAnalysis(from: sequence, baseline: baseline, priorActivations: priorActivations)
        }
        try updateLegacyBaselines(after: sequence, sessionID: id, in: db) { previous in
            previous.invalidateAnalysis(from: sequence, baseline: baseline, priorActivations: priorActivations)
        }
        var current = StorySceneProjection.current(id)
        current.invalidateAnalysis(from: sequence, baseline: baseline)
        return current
    }

    private static func updateChoices(after sequence: Int, sessionID id: UUID, in db: Database,
                                      transform: (inout StoryReplyArchive) -> Bool) throws {
        let key = id.uuidString
        // Other versions of the edited slot precede the edit. Only descendants depend on it.
        let keys = try Row.fetchAll(db, sql: """
            SELECT sequence, ordinal FROM storyReplyChoices WHERE sessionID=? AND sequence>?
            """, arguments: [key, sequence])
        for row in keys {
            try Task.checkCancellation()
            let index: Int = row["sequence"], ordinal: Int = row["ordinal"]
            let args: StatementArguments = [key, index, ordinal]
            guard let data = try Data.fetchOne(db, sql: "SELECT payload FROM storyReplyChoices WHERE sessionID=? AND sequence=? AND ordinal=?",
                                               arguments: args) else { throw StoryTurnError.storage }
            var choice = try JSONDecoder().decode(StoryReplyArchive.self, from: data)
            guard transform(&choice) else { continue }
            let bytes = try JSONEncoder().encode(choice)
            try db.execute(sql: "UPDATE storyReplyChoices SET payload=? WHERE sessionID=? AND sequence=? AND ordinal=?",
                           arguments: [bytes, key, index, ordinal])
        }
    }

    private static func updateFrames(after sequence: Int, sessionID id: UUID, in db: Database,
                                     transform: (inout StoryTimelineState) -> Void) throws {
        let key = id.uuidString
        // A digest may be shared with an earlier frame. Repoint only the affected suffix.
        let digests = try String.fetchAll(db, sql: """
            SELECT DISTINCT beforeDigest FROM storyTurnFrames
            WHERE sessionID=? AND sequence>? AND beforeDigest IS NOT NULL
            """, arguments: [key, sequence])
        for digest in digests {
            try Task.checkCancellation()
            guard let data = try Data.fetchOne(db, sql: "SELECT payload FROM storyBranchSnapshots WHERE sessionID=? AND digest=?",
                                               arguments: [key, digest]) else { throw StoryTurnError.storage }
            let saved = try JSONDecoder().decode(StoryTimelineState.self, from: data)
            var next = saved
            transform(&next)
            if next == saved { continue }
            let replacement = try next.saveSnapshot(sessionID: id, in: db)
            try db.execute(sql: """
                UPDATE storyTurnFrames SET beforeDigest=?
                WHERE sessionID=? AND sequence>? AND beforeDigest=?
                """, arguments: [replacement, key, sequence, digest])
            try db.execute(sql: """
                DELETE FROM storyBranchSnapshots WHERE sessionID=? AND digest=?
                AND NOT EXISTS(SELECT 1 FROM storyTurnFrames WHERE sessionID=? AND beforeDigest=?)
                """, arguments: [key, digest, key, digest])
        }
    }

    private static func updateLegacyBaselines(after sequence: Int, sessionID id: UUID, in db: Database,
                                              transform: (inout StoryTimelineState) -> Void) throws {
        let key = id.uuidString
        let oldSlots = try Int.fetchAll(db, sql: """
            SELECT sequence FROM storyTurnFrames WHERE sessionID=? AND sequence>? AND legacyBaseline IS NOT NULL
            """, arguments: [key, sequence])
        for index in oldSlots {
            try Task.checkCancellation()
            guard var previous = try StoryTimelineState.legacyBaseline(index, sessionID: id, in: db) else { continue }
            transform(&previous)
            let data = try JSONEncoder().encode(previous)
            try db.execute(sql: "UPDATE storyTurnFrames SET legacyBaseline=? WHERE sessionID=? AND sequence=?",
                           arguments: [data, key, index])
        }
    }
}
