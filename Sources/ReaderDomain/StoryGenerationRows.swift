import Foundation
import GRDB

enum StoryGenerationRows {
    static func origins(sessionKey: String, in db: Database) throws -> [String: String] {
        let rows = try Row.fetchAll(db, sql: """
            SELECT o.turnID, o.modelName FROM storyModelOrigins o JOIN storyTurns t ON t.id=o.turnID WHERE t.sessionID=?
            """, arguments: [sessionKey])
        var result: [String: String] = [:]
        for row in rows { let key: String = row["turnID"]; result[key] = row["modelName"] as String }
        return result
    }

    static func check(_ d: StoryGenerationDraft, in db: Database) throws {
        try Task.checkCancellation()
        let s = d.session
        let expectedInDB = d.replacingTurnID == nil ? d.expectedCount : (d.expectedCount + 1)
        guard d.expectedCount >= 0, let _ = try Int.fetchOne(db, sql: """
            SELECT 1 FROM storySessions s JOIN books b ON b.id=s.bookID AND b.versionID=s.versionID
            WHERE s.id=? AND s.bookID=? AND s.versionID=? AND s.presetID IS ?
              AND (SELECT COUNT(*) FROM storyTurns t WHERE t.sessionID=s.id)=?
            """, arguments: [s.id.uuidString, s.bookID, s.versionID, s.presetID, expectedInDB]) else {
            throw StoryTurnError.staleCount
        }
        if let replaceID = d.replacingTurnID {
            let latestID = try String.fetchOne(db, sql: """
                SELECT id FROM storyTurns WHERE sessionID=? ORDER BY sequence DESC LIMIT 1
                """, arguments: [s.id.uuidString])
            guard latestID == replaceID.uuidString else { throw StoryTurnError.staleCount }
        }
        // The prologue is editable: a confirmed preview must not silently use superseded context.
        let opening = try String.fetchOne(db, sql: "SELECT customOpening FROM storySessions WHERE id=?", arguments: [s.id.uuidString])
        guard opening == s.customOpening else { throw StoryTurnError.staleCount }
        try StoryMemoryRows.checkMemoryRevision(sessionID: s.id, revision: d.memoryRevision, in: db)
    }

    static func commit(_ d: StoryGenerationDraft, text: String, in db: Database) throws -> StoryTurn {
        try check(d, in: db)
        if let replaceID = d.replacingTurnID {
            try db.execute(sql: "DELETE FROM storyTurns WHERE sessionID=? AND id=?", arguments: [d.session.id.uuidString, replaceID.uuidString])
            guard db.changesCount == 1 else { throw StoryTurnError.staleCount }
        }
        let t = StoryTurn(id: d.id, sequence: d.expectedCount + 1, action: d.action, narration: text, modelName: d.model)
        try db.execute(sql: """
            INSERT INTO storyTurns(id,sessionID,sequence,action,narration,consequence) VALUES(?,?,?,?,?,?)
            """, arguments: [t.id.uuidString, d.session.id.uuidString, t.sequence, t.action, t.narration, String(text.suffix(80))])
        // v14 enqueues the pending job via the origin INSERT trigger in this writer transaction.
        try db.execute(sql: """
            INSERT INTO storyModelOrigins(turnID,modelName) VALUES(?,?)
            """, arguments: [t.id.uuidString, d.model])
        if let local = d.memoryWithoutSidecar {
            try StoryMemoryRows.finishWithoutSidecar(sessionID: d.session.id, turn: t, local: local, in: db)
        }
        for clip in d.recallClips {
            try db.execute(sql: "INSERT INTO storyRecallClips(turnID,entity,quote,byteStart) VALUES(?,?,?,?)",
                           arguments: [t.id.uuidString, clip.entity, clip.quote, clip.byteStart])
        }
        try Task.checkCancellation()
        return t
    }
}
