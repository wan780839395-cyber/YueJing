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
        if let frozen = d.historyRevision {
            guard try Int.fetchOne(db, sql: "SELECT historyRevision FROM storySessions WHERE id=?",
                                   arguments: [s.id.uuidString]) == frozen else { throw StoryTurnError.staleCount }
        }
        if let choices = d.playerChoices, choices != StoryPlayerChoices(StoryDivergenceStore.load(sessionID: s.id)) {
            throw StoryTurnError.staleCount
        }
        try d.worldBookAccess?.validate(for: s, in: db)
        try d.hookWrite?.validate(for: d, in: db)
        if let previous = d.dataBank {
            let current = try StoryDataBankRows.snapshot(for: s, in: db)
            guard previous.sameInputs(as: current) else { throw StoryTurnError.staleCount }
        }
        let expectedInDB = d.replacingTurnID == nil ? d.expectedCount : (d.expectedCount + 1)
        guard d.expectedCount >= 0, let _ = try Int.fetchOne(db, sql: """
            SELECT 1 FROM storySessions s LEFT JOIN books b ON b.id=s.bookID AND b.versionID=s.versionID
            WHERE s.id=? AND s.bookID IS ? AND s.versionID IS ? AND s.presetID IS ?
              AND (s.bookID IS NULL OR b.id IS NOT NULL)
              AND (SELECT COUNT(*) FROM storyTurns t WHERE t.sessionID=s.id)=?
            """, arguments: [s.id.uuidString, s.isStandalone ? nil : s.bookID,
                             s.isStandalone ? nil : s.versionID, s.presetID, expectedInDB]) else {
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

    static func commit(_ d: StoryGenerationDraft, text: String, in db: Database) throws
        -> (StoryTurn, StorySceneProjection?, [String], StoryTurn?) {
        try check(d, in: db)
        let restored = try StoryReplyRows.prepareCommit(d, in: db)
        var envelope = d.replyEnvelope
        if envelope == nil, d.session.profile?.cast != nil || d.session.speakerCard != nil || d.action.isEmpty || d.presetID != nil {
            envelope = .init(kind: d.action.isEmpty ? .assistant : .pair,
                             player: d.session.playerName, speaker: d.session.characterName,
                             speakerID: d.session.speakerID, timestamp: Date())
        }
        if d.replacingTurnID != nil {
            if envelope == nil { envelope = .init(kind: d.action.isEmpty ? .assistant : .pair) }
            envelope?.swipeIndex = try StoryReplyRows.selected(d.expectedCount + 1, sessionID: d.session.id, in: db)
        }
        envelope?.lastInContextMessageID = d.contextReport.firstIncludedMessageID
        let t = StoryTurn(id: d.id, sequence: d.expectedCount + 1, action: d.replayedPlayerText ?? d.action, narration: text,
                          modelName: d.model, envelope: envelope)
        if let envelope {
            let data = try JSONEncoder().encode(envelope)
            try db.execute(sql: """
                INSERT INTO storyTurns(id,sessionID,sequence,action,narration,consequence,messageJSON)
                VALUES(?,?,?,?,?,?,?)
                """, arguments: [t.id.uuidString, d.session.id.uuidString, t.sequence, t.action, text, String(text.suffix(80)), data])
        } else {
            try db.execute(sql: """
                INSERT INTO storyTurns(id,sessionID,sequence,action,narration,consequence) VALUES(?,?,?,?,?,?)
                """, arguments: [t.id.uuidString, d.session.id.uuidString, t.sequence, t.action, t.narration, String(text.suffix(80))])
        }
        // v14 enqueues the pending job via the origin INSERT trigger in this writer transaction.
        try db.execute(sql: """
            INSERT INTO storyModelOrigins(turnID,modelName) VALUES(?,?)
            """, arguments: [t.id.uuidString, d.model])
        if let previous = restored.continued, previous.turn.id == d.continuation?.id, !previous.facts.isEmpty,
           previous.job == "pending" || (try? StoryMemoryFact.validate(previous.facts,narration:previous.turn.narration)) == nil {
            if let proof = StoryMemoryEvidence.continued(previous, additions:d.continuationFacts ?? d.memoryWithoutSidecar,
                                                         narration:text) {
                try StoryMemoryRows.persist(proof,turnID:t.id,in:db)
            }
        } else if let local = d.memoryWithoutSidecar {
            try StoryMemoryRows.finishWithoutSidecar(sessionID: d.session.id, turn: t, local: local, in: db)
        } else if let previous = restored.continued, previous.job == "done", let additions = d.continuationFacts {
            // Revalidate the whole body before carrying forward any evidence from the old ID.
            let complete = previous.facts + additions
            if (try? StoryMemoryFact.validate(complete, narration: text)) != nil {
                try StoryMemoryRows.apply(d.session.id, turnID: t.id, narration: text, changes: complete, in: db)
            }
        }
        let clips = StoryRecallClips.carryingForward(restored.continued?.clips ?? [], adding: d.recallClips, narration: text)
        for clip in clips {
            try db.execute(sql: "INSERT INTO storyRecallClips(turnID,entity,quote,byteStart) VALUES(?,?,?,?)",
                           arguments: [t.id.uuidString, clip.entity, clip.quote, clip.byteStart])
        }
        try Task.checkCancellation()
        return (t, restored.projection, restored.continued?.activations ?? [], restored.continued?.turn)
    }
}
