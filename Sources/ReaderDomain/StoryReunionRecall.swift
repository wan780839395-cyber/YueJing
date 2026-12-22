import Foundation
import GRDB

/// Retrieve *mentions*, not character identities or facts. The model chooses names and quotes
/// at write time. Branch membership and quoted bytes are non-negotiable at retrieval time.
enum StoryReunionRecall {
    static let selectionSQL = """
        WITH scope(branch,cut,action,lastTurn) AS (VALUES(?,?,?,?)),
        scene(tail) AS (
            SELECT substr(t.narration,-1600) FROM storyTurns t,scope s
            WHERE t.sessionID=s.branch AND t.sequence<=s.lastTurn ORDER BY t.sequence DESC LIMIT 1
        ), hits AS (
            SELECT t.id AS turnID,t.sequence,c.entity,c.quote,c.byteStart,
                CASE WHEN instr(s.action,c.entity)>0 THEN 2 ELSE 1 END AS priority
            FROM scope s JOIN storyTurns t ON t.sessionID=s.branch AND t.sequence<s.cut
            JOIN storyRecallClips c ON c.turnID=t.id CROSS JOIN scene
            WHERE (instr(s.action,c.entity)>0 OR instr(scene.tail,c.entity)>0)
              AND substr(CAST(t.narration AS BLOB),c.byteStart+1,length(CAST(c.quote AS BLOB)))=CAST(c.quote AS BLOB)
        ), anchors AS (
            SELECT *,row_number() OVER(PARTITION BY turnID,byteStart ORDER BY priority DESC,length(entity) DESC,entity,quote) AS sameAnchor FROM hits
        ), ranked AS (
            SELECT *,row_number() OVER(PARTITION BY entity ORDER BY priority DESC,sequence DESC,byteStart,quote) AS perEntity
            FROM anchors WHERE sameAnchor=1
        ) SELECT turnID,sequence,entity,quote,byteStart,priority FROM ranked WHERE perEntity<=2
          ORDER BY priority DESC,perEntity,sequence DESC,byteStart,entity,quote LIMIT 4
        """

    static func entries(branch: String, recentStart: Int, action: String, through sequence: Int, in db: Database) throws -> [StoryBriefEntry] {
        guard recentStart > 1 else { return [] }
        let rows = try Row.fetchAll(db, sql: selectionSQL, arguments: [branch, recentStart, action, sequence])
        return try rows.map { row in
            try Task.checkCancellation()
            let sequence: Int = row["sequence"], entity: String = row["entity"], quote: String = row["quote"]
            let priority: Int = row["priority"], start: Int = row["byteStart"]
            guard let id = UUID(uuidString: row["turnID"]) else { throw StoryTurnError.storage }
            let reason = priority == 2 ? "本轮行动提及" : "上一幕正文提及"
            return StoryBriefEntry(.reunionQuote, "第\(sequence)回合 · \(entity) · \(reason)：「\(quote)」",
                                   reason + "同一称呼；逐字旧引文，不证明身份、在场或知情", sequence: sequence,
                                   sourceTurnID: id, sourceUTF8Offset: start)
        }
    }
}
