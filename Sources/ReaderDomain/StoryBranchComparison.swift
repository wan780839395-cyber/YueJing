import Foundation
import GRDB

/// Two branches never share row ids. Compare authorship and visible text, then show
/// factual deltas with their original evidence. This is an on-demand, local read.
public struct StoryBranchComparison: Equatable, Sendable {
    public struct Detail: Equatable, Hashable, Sendable {
        public let label: String
        public let text: String
        public let sequence: Int?
        public let evidence: String?

        init(_ label: String, _ text: String, sequence: Int? = nil, evidence: String? = nil) {
            self.label = label
            self.text = text
            self.sequence = sequence
            self.evidence = evidence
        }
    }

    public struct Side: Equatable, Sendable {
        public let player: String
        public let title: String
        public let turns: [StoryTurn]
        public let uniqueDetails: [Detail]
    }

    public let forkSequence: Int
    public let matchingThrough: Int
    public let parent: Side?
    public let branch: Side
    public var firstDifference: Int? {
        guard let parent else { return nil }
        return matchingThrough < max(parent.turns.count, branch.turns.count) ? matchingThrough + 1 : nil
    }

    private static func same(_ a: StoryTurn, _ b: StoryTurn) -> Bool {
        a.userText == b.userText && a.assistantText == b.assistantText &&
        a.playerName == b.playerName && a.speakerName == b.speakerName &&
        a.messageKind == b.messageKind && a.isSystem == b.isSystem
    }

    static func read(sessionID: UUID, in db: Database) throws -> Self {
        func load(_ id: UUID) throws -> StorySession? {
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM storySessions WHERE id=?", arguments: [id.uuidString]) else {
                return nil
            }
            return try StoryRows.decode(row)
        }
        guard let child = try load(sessionID), let parentID = child.parentSessionID,
              let fork = child.forkSequence else { throw StoryTurnError.unavailableSession }
        let ancestor = try load(parentID)
        let left = try ancestor.map { try StoryTurnRows.list(sessionID: $0.id, in: db) } ?? []
        let right = try StoryTurnRows.list(sessionID: sessionID, in: db)
        var common = 0
        for (a, b) in zip(left, right) {
            try Task.checkCancellation()
            guard same(a, b) else { break }
            common += 1
        }
        let a = try ancestor.map { try details($0.id, in: db) } ?? []
        let b = try details(sessionID, in: db)
        let onlyLeft = Set(a).subtracting(b)
        let onlyRight = Set(b).subtracting(a)
        return Self(forkSequence: fork, matchingThrough: common,
                    parent: ancestor.map { Side(player: $0.playerName, title: $0.bookTitle, turns: left,
                                                uniqueDetails: a.filter(onlyLeft.contains)) },
                    branch: Side(player: child.playerName, title: child.bookTitle, turns: right,
                                 uniqueDetails: b.filter(onlyRight.contains)))
    }

    private static func details(_ id: UUID, in db: Database) throws -> [Detail] {
        let scene = StorySceneProjection.current(id)
        var result: [Detail] = []
        func add(_ label: String, _ text: String, sequence: Int? = nil) {
            if !text.isEmpty { result.append(Detail(label, text, sequence: sequence)) }
        }
        add("时间", scene.anchor.currentTime)
        add("位置", scene.anchor.currentLocation)
        add("在场", scene.anchor.presentCharacters.joined(separator: "、"))
        add("持有物", scene.anchor.keyItems.joined(separator: "、"))
        for fact in scene.facts {
            add("\(fact.kind.displayTitle) · \(fact.subject)", fact.detail, sequence: fact.turnSequence)
        }
        for character in scene.characters {
            add("\(character.name) · 造型", [character.appearanceTokens, character.outfitTokens, character.lastChangeNote]
                .filter { !$0.isEmpty }.joined(separator: " · "))
        }
        for cause in scene.divergence.alteredCauses { add("改写的因果", cause) }
        for event in scene.divergence.pendingCanonEvents {
            let status = event.status == .pending ? "待发生" : (event.status == .triggered ? "已发生" : "已改写")
            add("\(status) · \(event.chapterTitle)", [event.summary, event.note].filter { !$0.isEmpty }.joined(separator: " · "))
        }
        for plan in scene.divergence.offstageThreads {
            add("\(plan.actorName) · \(plan.resolved ? "已结束" : "场外行动")",
                [plan.goal, plan.progress, plan.revealThrough].filter { !$0.isEmpty }.joined(separator: " · "))
        }
        let rows = try Row.fetchAll(db, sql: """
            WITH ranked AS (
                SELECT e.kind, e.subject, e.value, e.evidence, t.sequence,
                    ROW_NUMBER() OVER (PARTITION BY e.kind,e.subject ORDER BY t.sequence DESC) AS rank
                FROM storyMemoryEvents e JOIN storyTurns t ON e.turnID=t.id
                JOIN storyMemoryJobs j ON j.turnID=t.id
                WHERE t.sessionID=? AND j.state='done'
            )
            SELECT kind,subject,value,evidence,sequence FROM ranked WHERE rank=1 ORDER BY sequence,kind,subject
            """, arguments: [id.uuidString])
        for row in rows {
            try Task.checkCancellation()
            let subject: String = row["subject"], kind: String = row["kind"]
            result.append(Detail("\(subject) · \(kind)", row["value"], sequence: row["sequence"], evidence: row["evidence"]))
        }
        return result
    }
}
