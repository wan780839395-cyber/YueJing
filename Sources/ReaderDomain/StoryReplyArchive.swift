import Foundation
import GRDB

/// A reply and precisely the evidence that belongs to that rendering of the turn.
/// Only inactive replies are encoded. The selected reply stays in the normal SQL
/// tables, so all existing readers see a single authoritative timeline.
struct StoryReplyArchive: Codable, Sendable {
    struct Vector: Codable, Sendable {
        let snippet: String
        let json: String
        let space: String
    }
    var turn: StoryTurn
    var consequence: String
    var sourceSession: String?
    var sourceTurn: String?
    var job: String?
    var facts: [StoryMemoryFact] = []
    var clips: [StoryRecallClip] = []
    var summaries: [String] = []
    var activations: [String] = []
    var vector: Vector?
    var state: StoryTimelineState?

    static func capture(_ turn: StoryTurn, sessionID id: UUID, includeState: Bool, textOnly: Bool = false,
                        in db: Database) throws -> Self {
        let key = turn.id.uuidString
        guard let row = try Row.fetchOne(db, sql: """
            SELECT consequence,sourceSessionID,sourceTurnID FROM storyTurns WHERE id=? AND sessionID=?
            """, arguments: [key, id.uuidString]) else { throw StoryTurnError.staleCount }
        var result = Self(turn: turn, consequence: row["consequence"], sourceSession: row["sourceSessionID"],
                          sourceTurn: row["sourceTurnID"])
        if textOnly { return result }
        result.job = try String.fetchOne(db, sql: "SELECT state FROM storyMemoryJobs WHERE turnID=?", arguments: [key])
        result.facts = try Row.fetchAll(db, sql: """
            SELECT kind,subject,value,evidence FROM storyMemoryEvents WHERE turnID=? ORDER BY kind,subject
            """, arguments: [key]).map {
                StoryMemoryFact(kind: $0["kind"], subject: $0["subject"], value: $0["value"], evidence: $0["evidence"])
            }
        result.clips = try Row.fetchAll(db, sql: """
            SELECT entity,quote,byteStart FROM storyRecallClips WHERE turnID=? ORDER BY byteStart
            """, arguments: [key]).map {
                StoryRecallClip(entity: $0["entity"], quote: $0["quote"], byteStart: $0["byteStart"])
            }
        result.summaries = try String.fetchAll(db, sql: "SELECT text FROM storyAnalysisSummaries WHERE turnID=? ORDER BY rowid", arguments: [key])
        result.activations = try String.fetchAll(db, sql: "SELECT entryID FROM storyWorldBookActivations WHERE turnID=?", arguments: [key])
        if let vector = try Row.fetchOne(db, sql: """
            SELECT textSnippet,vectorJSON,spaceID FROM storyVectorMemory WHERE sessionID=? AND turnSequence=?
            """, arguments: [id.uuidString, turn.sequence]) {
            result.vector = .init(snippet: vector["textSnippet"], json: vector["vectorJSON"], space: vector["spaceID"])
        }
        if includeState { result.state = try StoryTimelineState.capture(id, in: db) }
        return result
    }

    func saveChoice(sessionID id: UUID, ordinal: Int, in db: Database) throws {
        let data = try JSONEncoder().encode(self)
        try db.execute(sql: """
            INSERT INTO storyReplyChoices(sessionID,sequence,ordinal,payload) VALUES(?,?,?,?)
            """, arguments: [id.uuidString, turn.sequence, ordinal, data])
    }

    mutating func remap(using mapping: inout StoryForkMapping) throws {
        if let state { self.state = try mapping.copy(state) }
        activations = activations.map { mapping.entries[$0] ?? $0 }
    }

    /// Recreate the owning turn, then replay pending → evidence → done. The immutable
    /// triggers stay enabled, including when the edited source was inherited from a fork.
    func insert(sessionID id: UUID, turnID: UUID, in db: Database) throws -> StoryTurn {
        let key = turnID.uuidString
        let message = try turn.envelope.map { try JSONEncoder().encode($0) }
        try db.execute(sql: """
            INSERT INTO storyTurns(id,sessionID,sequence,action,narration,consequence,sourceSessionID,sourceTurnID,messageJSON)
            VALUES(?,?,?,?,?,?,?,?,?)
            """, arguments: [key, id.uuidString, turn.sequence, turn.action, turn.narration,
                             consequence, sourceSession, sourceTurn, message])
        if let model = turn.modelName {
            try db.execute(sql: "INSERT INTO storyModelOrigins(turnID,modelName) VALUES(?,?)", arguments: [key, model])
            if sourceTurn != nil, job != nil {
                try db.execute(sql: "INSERT INTO storyMemoryJobs(turnID) VALUES(?)", arguments: [key])
            }
        }
        for fact in facts {
            try db.execute(sql: """
                INSERT INTO storyMemoryEvents(turnID,kind,subject,value,evidence) VALUES(?,?,?,?,?)
                """, arguments: [key, fact.kind, fact.subject, fact.value, fact.evidence])
        }
        if job == "done" {
            try db.execute(sql: "UPDATE storyMemoryJobs SET state='done' WHERE turnID=? AND state='pending'", arguments: [key])
            guard db.changesCount == 1 else { throw StoryTurnError.storage }
        }
        for clip in clips {
            try db.execute(sql: "INSERT INTO storyRecallClips(turnID,entity,quote,byteStart) VALUES(?,?,?,?)",
                           arguments: [key, clip.entity, clip.quote, clip.byteStart])
        }
        for text in summaries {
            try db.execute(sql: "INSERT INTO storyAnalysisSummaries(turnID,text) VALUES(?,?)", arguments: [key, text])
        }
        for entryID in activations {
            try db.execute(sql: """
                INSERT INTO storyWorldBookActivations(turnID,entryID) SELECT ?,id FROM storyWorldBookEntries
                WHERE id=? AND (sessionID IS NULL OR sessionID=?)
                """, arguments: [key, entryID, id.uuidString])
        }
        if let vector {
            try db.execute(sql: """
                INSERT INTO storyVectorMemory(sessionID,turnSequence,textSnippet,vectorJSON,spaceID) VALUES(?,?,?,?,?)
                """, arguments: [id.uuidString, turn.sequence, vector.snippet, vector.json, vector.space])
        }
        return StoryTurn(id: turnID, sequence: turn.sequence, action: turn.action, narration: turn.narration,
                         modelName: turn.modelName, envelope: turn.envelope)
    }

    private static func sameVisibleText(_ original: String, _ updated: String) -> Bool {
        func visible(_ source: String) -> String {
            StoryProseControls.cleaned(StoryMemorySource(source).text).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return visible(original).utf8.elementsEqual(visible(updated).utf8)
    }

    mutating func revise(action: String?, narration: String?) {
        let newAction = action ?? turn.action
        let newText = narration ?? turn.narration
        if !newText.utf8.elementsEqual(turn.narration.utf8) {
            consequence = String(newText.suffix(80))
            let oldFacts = facts
            let hadGaps = job != "done"
            let sameProse = (!oldFacts.isEmpty || !clips.isEmpty) && Self.sameVisibleText(turn.narration, newText)
            facts = []
            clips = sameProse ? StoryRecallClips.carryingForward(clips, adding: [], narration: newText) : []
            if turn.modelName != nil && !turn.isSystem {
                job = "pending"
                // Cleaning control bytes or a hidden panel need not undo a verified
                // repair. Never transfer evidence across changes to the visible story.
                if sameProse, !oldFacts.isEmpty,
                   let bytes = try? JSONEncoder().encode(oldFacts),
                   let proof = try? StoryMemoryEvidence.verify(String(decoding: bytes, as: UTF8.self),
                                                               narration: newText, previous: []) {
                    facts = proof.additions
                    if !hadGaps && proof.unverified == 0 { job = "done" }
                } else if let proof = StoryMemoryEvidence.local(newText) {
                    facts = proof.additions
                    if proof.unverified == 0 { job = "done" }
                }
            }
        }
        if !newAction.utf8.elementsEqual(turn.action.utf8) {
            activations = []
            if turn.assistantText == nil { consequence = String(newAction.suffix(80)) }
        }
        summaries = []
        vector = nil
        turn = StoryTurn(id: turn.id, sequence: turn.sequence, action: newAction, narration: newText,
                         modelName: turn.modelName, envelope: turn.envelope)
    }
}
