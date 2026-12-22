import Foundation
import GRDB

public struct StoryReplyCandidate: Identifiable, Equatable, Sendable {
    public let id: Int
    public let action: String
    public let narration: String
    public let speaker: String?
    public let model: String?
    public let location: String?
    public let items: [String]
    public let changes: [String]
    public let selected: Bool

    init(_ choice: StoryReplyArchive, ordinal: Int, selected: Bool) {
        self.id = ordinal
        self.action = choice.turn.action
        self.narration = choice.turn.narration
        self.speaker = choice.turn.speakerName
        self.model = choice.turn.modelName
        self.location = choice.state?.projection.anchor.currentLocation
        self.items = choice.state?.projection.anchor.keyItems ?? []
        self.changes = choice.facts.map { "\($0.subject) · \($0.value)" }
        self.selected = selected
    }
}

enum StoryReplyRows {
    static func selected(_ sequence: Int, sessionID id: UUID, in db: Database) throws -> Int {
        try Int.fetchOne(db, sql: "SELECT selected FROM storyTurnFrames WHERE sessionID=? AND sequence=?",
                         arguments: [id.uuidString, sequence]) ?? 0
    }

    static func alternatives(_ sequence: Int, sessionID id: UUID, in db: Database) throws -> [(Int, StoryReplyArchive)] {
        let rows = try Row.fetchAll(db, sql: """
            SELECT ordinal,payload FROM storyReplyChoices WHERE sessionID=? AND sequence=? ORDER BY ordinal
            """, arguments: [id.uuidString, sequence])
        return try rows.map { row in
            try Task.checkCancellation()
            let reply = try JSONDecoder().decode(StoryReplyArchive.self, from: row["payload"] as Data)
            guard reply.turn.sequence == sequence else { throw StoryTurnError.storage }
            return (row["ordinal"], reply)
        }
    }

    static func candidates(for expected: StoryTurn, sessionID id: UUID, in db: Database) throws -> [StoryReplyCandidate] {
        let turn = try LibraryStore.savedTurn(sessionID: id, turnID: expected.id, in: db)
        guard turn == expected else { throw StoryTurnError.staleCount }
        let active = try selected(turn.sequence, sessionID: id, in: db)
        var result = try alternatives(turn.sequence, sessionID: id, in: db).map {
            StoryReplyCandidate($0.1, ordinal: $0.0, selected: false)
        }
        if result.isEmpty {
            // The composer only needs to know that a swipe control is unnecessary.
            let current = StoryReplyArchive(turn: turn, consequence: "")
            return [.init(current, ordinal: active, selected: true)]
        }
        var current = try StoryReplyArchive.capture(turn, sessionID: id, includeState: false, in: db)
        if let count = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM storyTurns WHERE sessionID=?", arguments: [id.uuidString]) {
            current.state = try StoryTimelineState.prefix(turn.sequence, of: count, sessionID: id, in: db)
        }
        result.append(.init(current, ordinal: active, selected: true))
        return result.sorted { $0.id < $1.id }
    }

    static func retire(_ turn: StoryTurn, sessionID id: UUID, in db: Database) throws {
        try db.execute(sql: "DELETE FROM storyTurns WHERE sessionID=? AND id=? AND sequence=?",
                       arguments: [id.uuidString, turn.id.uuidString, turn.sequence])
        guard db.changesCount == 1 else { throw StoryTurnError.staleCount }
    }

    /// A slot belongs to the branch/sequence. Archive the live version only when it
    /// becomes inactive, including any later repairs and completed stage analyses.
    static func archiveLatest(_ turn: StoryTurn, sessionID id: UUID, selecting target: Int?, continuingInPlace: Bool = false, in db: Database) throws -> StoryReplyArchive {
        let key = id.uuidString
        let sequence = turn.sequence
        guard try Int.fetchOne(db, sql: "SELECT MAX(sequence) FROM storyTurns WHERE sessionID=?", arguments: [key]) == sequence else {
            throw StoryTurnError.staleCount
        }
        try db.execute(sql: """
            INSERT INTO storyTurnFrames(sessionID,sequence) VALUES(?,?) ON CONFLICT(sessionID,sequence) DO NOTHING
            """, arguments: [key, sequence])
        if try Bool.fetchOne(db, sql: """
            SELECT beforeDigest IS NULL AND legacyBaseline IS NULL FROM storyTurnFrames WHERE sessionID=? AND sequence=?
            """, arguments: [key, sequence]) == true {
            let initial = try StoryTimelineState.prefix(sequence - 1, of: sequence, sessionID: id, localRewind: true, in: db)
            try initial.saveLegacyBaseline(sequence, sessionID: id, in: db)
        }
        let ordinal = try selected(sequence, sessionID: id, in: db)
        var archive = try StoryReplyArchive.capture(turn, sessionID: id, includeState: true, in: db)
        if continuingInPlace {
            // A plugin may hold the active swipe index across an await. Keep
            // that index and put our recoverable copy in a fresh slot.
            guard target == nil, let slot = try Int.fetchOne(db, sql: """
                SELECT MAX(?, COALESCE(MAX(ordinal), -1)) + 1 FROM storyReplyChoices WHERE sessionID=? AND sequence=?
                """, arguments: [ordinal, key, sequence]) else { throw StoryTurnError.storage }
            var saved = turn.envelope ?? StoryMessageEnvelope(kind: turn.messageKind)
            saved.swipeIndex = slot
            archive.turn = StoryTurn(id: turn.id, sequence: sequence, action: turn.action, narration: turn.narration,
                                     modelName: turn.modelName, envelope: saved)
            try archive.saveChoice(sessionID: id, ordinal: slot, in: db)
            try retire(turn, sessionID: id, in: db)
            return archive
        }
        try archive.saveChoice(sessionID: id, ordinal: ordinal, in: db)
        let next: Int
        if let target {
            next = target
            try db.execute(sql: "DELETE FROM storyReplyChoices WHERE sessionID=? AND sequence=? AND ordinal=?",
                           arguments: [key, sequence, target])
            guard db.changesCount == 1 else { throw StoryTurnError.staleCount }
        } else {
            guard let slot = try Int.fetchOne(db, sql: """
                SELECT MAX(ordinal)+1 FROM storyReplyChoices WHERE sessionID=? AND sequence=?
                """, arguments: [key, sequence]) else { throw StoryTurnError.storage }
            next = slot
        }
        try db.execute(sql: "UPDATE storyTurnFrames SET selected=? WHERE sessionID=? AND sequence=?",
                       arguments: [next, key, sequence])
        try retire(turn, sessionID: id, in: db)
        return archive
    }

    /// Only the tip can change in place. The UI offers a fork for earlier messages.
    static func select(_ ordinal: Int, sessionID id: UUID, expected: StoryTurn, in db: Database) throws -> (StoryTurn, StorySceneProjection?) {
        let turn = try LibraryStore.savedTurn(sessionID: id, turnID: expected.id, in: db)
        guard turn == expected else { throw StoryTurnError.staleCount }
        if try selected(turn.sequence, sessionID: id, in: db) == ordinal { return (turn, nil) }
        guard let bytes = try Data.fetchOne(db, sql: """
            SELECT payload FROM storyReplyChoices WHERE sessionID=? AND sequence=? AND ordinal=?
            """, arguments: [id.uuidString, turn.sequence, ordinal]) else { throw StoryTurnError.staleCount }
        var choice = try JSONDecoder().decode(StoryReplyArchive.self, from: bytes)
        guard choice.turn.sequence == turn.sequence else { throw StoryTurnError.storage }
        _ = try archiveLatest(turn, sessionID: id, selecting: ordinal, in: db)
        let restoredState = try choice.state ?? StoryTimelineState.legacyBaseline(turn.sequence, sessionID: id, in: db)
        guard var restoredState else { throw StoryTurnError.storage }
        let ownership = try StoryWorldBookOwnership.LiveRows(sessionID: id, in: db)
        let transferred = ownership.reconcile(&restoredState)
        choice.activations.removeAll { transferred.contains($0) }
        restoredState.projection.keepPlayerChoices(from: StoryDivergenceStore.load(sessionID: id))
        try restoredState.restore(sessionID: id, in: db)
        // Fresh ID rejects a late reply, even after an A → B → A selection.
        let restored = try choice.insert(sessionID: id, turnID: UUID(), in: db)
        try Task.checkCancellation()
        return (restored, restoredState.projection)
    }

    static func prepareCommit(_ draft: StoryGenerationDraft, in db: Database) throws
        -> (projection: StorySceneProjection?, continued: StoryReplyArchive?) {
        let id = draft.session.id
        let sequence = draft.expectedCount + 1
        guard let replacing = draft.replacingTurnID else {
            let state = try StoryTimelineState.capture(id, in: db)
            try state.saveFrame(sequence, sessionID: id, in: db)
            return (nil, nil)
        }
        let current = try LibraryStore.savedTurn(sessionID: id, turnID: replacing, in: db)
        guard current.sequence == sequence else { throw StoryTurnError.staleCount }
        let archived = try archiveLatest(current, sessionID: id, selecting: nil,
                                         continuingInPlace: draft.keepsPluginSwipe && draft.generationType == .continue, in: db)
        if draft.generationType == .continue { return (nil, archived) }
        if draft.replayedPlayerText != nil, let bytes = draft.replyEnvelope?.userVariables,
           bytes != current.envelope?.userVariables {
            try StoryMessageVariableRows.sharePlayerVariables(bytes, from: current, sessionID: id, in: db)
        }
        let prefix = try StoryTimelineState.prefix(sequence - 1, of: sequence, sessionID: id, localRewind: true, in: db)
        try prefix.restore(sessionID: id, in: db)
        return (prefix.projection, nil)
    }

    static func revise(_ turn: StoryTurn, sessionID id: UUID, action: String?, narration: String?, in db: Database) throws
        -> (StoryTurn, StorySceneProjection?) {
        let actionChanged = !(action ?? turn.action).utf8.elementsEqual(turn.action.utf8)
        if !actionChanged,
           (narration ?? turn.narration).utf8.elementsEqual(turn.narration.utf8) { return (turn, nil) }
        var edited = try StoryReplyArchive.capture(turn, sessionID: id, includeState: false, in: db)
        edited.revise(action: action, narration: narration)
        try retire(turn, sessionID: id, in: db)
        let replacement = try edited.insert(sessionID: id, turnID: turn.id, in: db)
        let projection = turn.isSystem ? nil : try StoryAnalysisInvalidation.apply(
            from: turn.sequence, actionChanged: actionChanged, sessionID: id, in: db)
        try Task.checkCancellation()
        return (replacement, projection)
    }
}
