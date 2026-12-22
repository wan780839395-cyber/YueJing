import Foundation
import GRDB

extension LibraryService {
    /// `0` branches at the opening. Reserve only the source branch across the store actor hop.
    public func forkStory(sessionID: UUID, after sequence: Int, expectedCount: Int) async throws -> StorySession {
        try Task.checkCancellation()
        guard activeStoryGenerations.insert(sessionID).inserted else { throw StoryGenerationError.busy }
        defer { activeStoryGenerations.remove(sessionID) }
        return try await store.forkStory(sessionID: sessionID, after: sequence, expectedCount: expectedCount)
    }
}

enum StoryForkRows {
    // Positive unique sequence numbers (v11): max == count iff the entire source is contiguous.
    private static let historySQL = """
        SELECT COALESCE(MAX(sequence),0) FROM storyTurns WHERE sessionID=? HAVING COUNT(*)=?
        """
    private static let sessionSQL = """
        INSERT INTO storySessions(id,bookID,versionID,bookTitle,roleKind,roleName,premise,opening,presetID,
                                  createdAt,parentSessionID,forkSequence)
        SELECT ?,s.bookID,s.versionID,s.bookTitle,s.roleKind,s.roleName,s.premise,s.opening,s.presetID,?,s.id,?
        FROM storySessions s LEFT JOIN books b ON b.id=s.bookID AND b.versionID=s.versionID
        WHERE s.id=? AND (s.bookID IS NULL OR b.id IS NOT NULL)
        """
    private static let prefixSQL = """
        SELECT id FROM storyTurns WHERE sessionID=? AND sequence<=? ORDER BY sequence
        """
    private static let turnSQL = """
        INSERT INTO storyTurns(id,sessionID,sequence,action,narration,consequence,sourceSessionID,sourceTurnID,messageJSON)
        SELECT ?,?,sequence,action,narration,consequence,COALESCE(sourceSessionID,sessionID),COALESCE(sourceTurnID,id),messageJSON
        FROM storyTurns WHERE id=?
        """
    private static let originSQL = """
        INSERT INTO storyModelOrigins(turnID,modelName) SELECT ?,modelName FROM storyModelOrigins WHERE turnID=?
        """
    private static let clipsSQL = """
        INSERT INTO storyRecallClips(turnID,entity,quote,byteStart) SELECT ?,entity,quote,byteStart FROM storyRecallClips WHERE turnID=?
        """
    private static let jobSQL = """
        INSERT INTO storyMemoryJobs(turnID) SELECT ? FROM storyMemoryJobs WHERE turnID=?
        """
    private static let eventsSQL = """
        INSERT INTO storyMemoryEvents(turnID,kind,subject,value,evidence)
        SELECT ?,kind,subject,value,evidence FROM storyMemoryEvents WHERE turnID=?
        """
    private static let finishSQL = """
        UPDATE storyMemoryJobs SET state='done' WHERE turnID=?
        AND EXISTS(SELECT 1 FROM storyMemoryJobs WHERE turnID=? AND state='done')
        """

    private static let summariesSQL = """
        INSERT INTO storyAnalysisSummaries(turnID,text)
        SELECT ?,text FROM storyAnalysisSummaries WHERE turnID=? ORDER BY rowid
        """
    private static let vectorsSQL = """
        INSERT INTO storyVectorMemory(sessionID,turnSequence,textSnippet,vectorJSON,spaceID)
        SELECT ?,turnSequence,textSnippet,vectorJSON,spaceID FROM storyVectorMemory
        WHERE sessionID=? AND turnSequence<=?
        """
    private static let activationSQL = """
        INSERT INTO storyWorldBookActivations(turnID,entryID)
        SELECT ?,id FROM storyWorldBookEntries WHERE id=? AND (sessionID IS NULL OR sessionID=?)
        """

    /// One writer snapshot. The same local ID map is used for timers, earlier frames,
    /// archived alternatives and the current definitions. No shared row is duplicated.
    static func fork(sessionID: UUID, after sequence: Int, expectedCount: Int,
                     childID: UUID = UUID(), transcript: StoryTranscriptPlan? = nil,
                     slots: [StoryTranscriptPlan.Slot] = [], connection: StoryBookConnection? = nil,
                     in db: Database) throws -> (StorySession, StorySceneProjection) {
        try Task.checkCancellation()
        guard sequence >= 0, sequence <= expectedCount else {
            throw StoryTurnError.staleCount
        }
        let source = sessionID.uuidString, child = childID.uuidString
        guard let last = try Int.fetchOne(db, sql: historySQL, arguments: [source, expectedCount]) else {
            throw StoryTurnError.staleCount
        }
        guard last == expectedCount else { throw StoryTurnError.storage }
        try db.execute(sql: sessionSQL, arguments: [child, Date().timeIntervalSinceReferenceDate, sequence, source])
        guard db.changesCount == 1 else { throw StoryTurnError.unavailableSession }
        try db.execute(sql: """
            UPDATE storySessions SET (profileJSON,customOpening,chatHeader) =
            (SELECT profileJSON,customOpening,chatHeader FROM storySessions WHERE id=?) WHERE id=?
            """, arguments: [source, child])
        // The imported JSONL index belongs to the old physical message list.
        // Leave unmodified forks byte-identical. A future local generation can
        // provide its own validated index through the normal export path.
        if sequence < expectedCount,
           let bytes = try Data.fetchOne(db, sql: "SELECT chatHeader FROM storySessions WHERE id=?", arguments: [child]) {
            var header = try StoryChatJSONL.object(bytes)
            if var metadata = header["chat_metadata"] as? [String: Any],
               metadata.removeValue(forKey: "lastInContextMessageId") != nil {
                header["chat_metadata"] = metadata
                let encoded = try StoryChatJSONL.bytes(header)
                try db.execute(sql: "UPDATE storySessions SET chatHeader=? WHERE id=?", arguments: [encoded, child])
            }
        }
        let ownership = try StoryWorldBookOwnership.LiveRows(sessionID: sessionID, in: db)
        var state = try StoryTimelineState.prefix(sequence, of: expectedCount, sessionID: sessionID,
                                                  ownership: ownership, in: db)
        if sequence < expectedCount {
            guard let live = try Row.fetchOne(db, sql: "SELECT profileJSON,bookID FROM storySessions WHERE id=?",
                                               arguments: [source]) else { throw StoryTurnError.unavailableSession }
            let bookID: String? = live["bookID"]
            state.profileJSON = try StoryBranchAccess.restoring(state.profileJSON, current: live["profileJSON"],
                                                               standalone: bookID == nil)
        }
        try connection?.attach(from: sessionID, to: childID, through: sequence, in: db)
        var mapping = StoryForkMapping(child: childID, connection: connection)
        let branch = try mapping.copy(state)
        try branch.restore(sessionID: childID, includeIdentity: true, in: db)
        try StoryDataBankRows.copyLinks(from: sessionID, to: childID, in: db)
        let ids = try String.fetchAll(db, sql: prefixSQL, arguments: [source, sequence])
        guard ids.count == sequence else { throw StoryTurnError.storage }
        for (offset, original) in ids.enumerated() {
            try Task.checkCancellation()
            let clone = UUID().uuidString
            try db.execute(sql: turnSQL, arguments: [clone, child, original])
            let pair: StatementArguments = [clone, original]
            try db.execute(sql: originSQL, arguments: pair)
            try db.execute(sql: clipsSQL, arguments: pair)
            // Replay the permitted pending -> events -> done order, never synthesizing an absent job.
            try db.execute(sql: jobSQL, arguments: pair)
            try db.execute(sql: eventsSQL, arguments: pair)
            try db.execute(sql: finishSQL, arguments: pair)
            try db.execute(sql: summariesSQL, arguments: [clone, original])
            let activations = try String.fetchAll(db, sql: "SELECT entryID FROM storyWorldBookActivations WHERE turnID=?", arguments: [original])
            for entry in activations {
                try db.execute(sql: activationSQL, arguments: [clone, mapping.entries[entry] ?? entry, child])
            }
            let index = offset + 1
            let selected = try StoryReplyRows.selected(index, sessionID: sessionID, in: db)
            let choices = try StoryReplyRows.alternatives(index, sessionID: sessionID, in: db)
            var legacy: StoryTimelineState?
            if var previous = try StoryTimelineState.before(index, sessionID: sessionID, in: db) {
                ownership.reconcile(&previous)
                let remapped = try mapping.copy(previous)
                try remapped.saveFrame(index, sessionID: childID, selected: selected, in: db)
            } else if !choices.isEmpty {
                try db.execute(sql: "INSERT INTO storyTurnFrames(sessionID,sequence,selected) VALUES(?,?,?)",
                               arguments: [child, index, selected])
                if var baseline = try StoryTimelineState.legacyBaseline(index, sessionID: sessionID, in: db) {
                    legacy = baseline
                    ownership.reconcile(&baseline)
                    try mapping.copy(baseline).saveLegacyBaseline(index, sessionID: childID, in: db)
                }
            }
            for (ordinal, archived) in choices {
                var copy = archived
                if copy.state == nil { copy.state = legacy }
                ownership.reconcile(&copy)
                if copy.sourceTurn == nil {
                    copy.sourceTurn = copy.turn.id.uuidString
                    copy.sourceSession = source
                }
                try copy.remap(using: &mapping)
                try copy.saveChoice(sessionID: childID, ordinal: ordinal, in: db)
            }
        }
        try branch.restoreActivations(sessionID: childID, in: db)
        try db.execute(sql: vectorsSQL, arguments: [child, source, sequence])
        try transcript?.append(slots, to: childID, state: branch, in: db)
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM storySessions WHERE id=?", arguments: [child]) else {
            throw StoryTurnError.storage
        }
        let session = try StoryRows.decode(row)
        try Task.checkCancellation()
        return (session, branch.projection)
    }
}
