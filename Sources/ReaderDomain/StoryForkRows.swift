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
        FROM storySessions s JOIN books b ON b.id=s.bookID AND b.versionID=s.versionID WHERE s.id=?
        """
    private static let prefixSQL = """
        SELECT id FROM storyTurns WHERE sessionID=? AND sequence<=? ORDER BY sequence
        """
    private static let turnSQL = """
        INSERT INTO storyTurns(id,sessionID,sequence,action,narration,consequence,sourceSessionID,sourceTurnID)
        SELECT ?,?,sequence,action,narration,consequence,COALESCE(sourceSessionID,sessionID),COALESCE(sourceTurnID,id)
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

    /// Called in one writer transaction. Only UUIDs cross into Swift for prefix cloning.
    static func fork(sessionID: UUID, after sequence: Int, expectedCount: Int, in db: Database) throws -> StorySession {
        try Task.checkCancellation()
        guard sequence >= 0, sequence <= expectedCount else {
            throw StoryTurnError.staleCount
        }
        let source = sessionID.uuidString, child = UUID().uuidString
        guard let last = try Int.fetchOne(db, sql: historySQL, arguments: [source, expectedCount]) else {
            throw StoryTurnError.staleCount
        }
        guard last == expectedCount else { throw StoryTurnError.storage }
        try db.execute(sql: sessionSQL, arguments: [child, Date().timeIntervalSinceReferenceDate, sequence, source])
        guard db.changesCount == 1 else { throw StoryTurnError.unavailableSession }
        try db.execute(sql: """
            UPDATE storySessions SET (profileJSON,customOpening) =
            (SELECT profileJSON,customOpening FROM storySessions WHERE id=?) WHERE id=?
            """, arguments: [source, child])
        let ids = try String.fetchAll(db, sql: prefixSQL, arguments: [source, sequence])
        guard ids.count == sequence else { throw StoryTurnError.storage }
        for original in ids {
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
        }
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM storySessions WHERE id=?", arguments: [child]) else {
            throw StoryTurnError.storage
        }
        let session = try StoryRows.decode(row)
        try Task.checkCancellation()
        return session
    }
}
