import CryptoKit
import Foundation
import GRDB

/// These choices describe a character's perspective on one message.
/// The unmodified transcript always belongs to the player.
public enum StoryHearing: Equatable, Sendable, Codable {
    case direct
    case absent
    case report(String)

    func text(_ original: String?) -> String? {
        guard let original else { return nil }
        switch self {
        case .direct: return original
        case .absent: return nil
        case .report(let value): return "【转述，非亲历】" + value
        }
    }
}

public struct StoryHearingPlan: Sendable {
    public struct Line: Identifiable, Sendable, Equatable {
        public let turn: StoryTurn
        public let isUser: Bool
        public let text: String
        public let author: String
        public var id: String { turn.id.uuidString + (isUser ? "/user" : "/response") }
    }

    public let session: StorySession
    public let members: [StoryCastMember]
    public let lines: [Line]
    let revision: Int
    private let turns: [StoryTurn]
    private let original: [String: [String: StoryHearing]]
    private var rules: [String: [String: StoryHearing]]

    init(session: StorySession, history: (turns: [StoryTurn], revision: Int)) {
        self.session = session
        members = session.profile?.cast?.members ?? []
        revision = history.revision
        turns = history.turns
        var rows: [Line] = []
        var assignments: [String: [String: StoryHearing]] = [:]
        for turn in history.turns where !turn.isSystem {
            if let text = turn.userText, !text.isEmpty {
                let line = Line(turn: turn, isUser: true, text: text, author: turn.playerName ?? session.playerName)
                rows.append(line)
                assignments[line.id] = turn.envelope?.userHearing
            }
            if let text = turn.assistantText, !text.isEmpty {
                let by = turn.messageKind == .narrator ? "旁白" : turn.speakerName ?? session.characterName
                let line = Line(turn: turn, isUser: false, text: text, author: by)
                rows.append(line)
                assignments[line.id] = turn.envelope?.replyHearing
            }
        }
        lines = rows
        rules = assignments
        original = assignments
    }

    public var hasChanges: Bool { rules != original }
    public var hasEmptyReports: Bool {
        rules.values.contains { group in
            group.values.contains {
                guard case .report(let text) = $0 else { return false }
                return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }
    }

    public func hearing(for member: UUID, at line: Line) -> StoryHearing {
        rules[line.id]?[member.uuidString] ?? .direct
    }

    public mutating func setHearing(_ hearing: StoryHearing, for member: UUID, at line: Line) {
        guard members.contains(where: { $0.id == member }) else { return }
        var group = rules[line.id] ?? [:]
        if hearing == .direct { group.removeValue(forKey: member.uuidString) }
        else { group[member.uuidString] = hearing }
        rules[line.id] = group.isEmpty ? nil : group
    }

    func save(in db: Database) throws -> [StoryTurn] {
        try Task.checkCancellation()
        let id = session.id, key = id.uuidString
        guard !hasEmptyReports else { throw StoryTurnError.invalidAction }
        guard try Int.fetchOne(db, sql: "SELECT historyRevision FROM storySessions WHERE id=?", arguments: [key]) == revision,
              try StoryTurnRows.list(sessionID: id, in: db) == turns else { throw StoryTurnError.staleCount }
        let changes = Dictionary(grouping: lines.filter { rules[$0.id] != original[$0.id] }, by: { $0.turn.id })
        let encoder = JSONEncoder()
        for turn in turns {
            guard let changed = changes[turn.id] else { continue }
            try Task.checkCancellation()
            var envelope = turn.envelope ?? .init(kind: turn.messageKind)
            for line in changed {
                if line.isUser { envelope.userHearing = rules[line.id] }
                else { envelope.replyHearing = rules[line.id] }
            }
            let data = try encoder.encode(envelope)
            try db.execute(sql: "UPDATE storyTurns SET messageJSON=? WHERE sessionID=? AND id=? AND sequence=?",
                           arguments: [data, key, turn.id.uuidString, turn.sequence])
            guard db.changesCount == 1 else { throw StoryTurnError.staleCount }
            // A physical player message can own many replies. A rewritten
            // action at that same sequence is a different message.
            if changed.contains(where: \.isUser), turn.messageKind == .pair {
                for (ordinal, saved) in try StoryReplyRows.alternatives(turn.sequence, sessionID: id, in: db)
                    where turn.sharesPlayerMessage(with: saved.turn) {
                    var choice = saved
                    let t = saved.turn
                    var details = t.envelope ?? .init(kind: t.messageKind)
                    details.userHearing = envelope.userHearing
                    choice.turn = StoryTurn(id: t.id, sequence: t.sequence, action: t.action, narration: t.narration,
                                            modelName: t.modelName, envelope: details)
                    let bytes = try encoder.encode(choice)
                    try db.execute(sql: "UPDATE storyReplyChoices SET payload=? WHERE sessionID=? AND sequence=? AND ordinal=?",
                                   arguments: [bytes, key, turn.sequence, ordinal])
                    guard db.changesCount == 1 else { throw StoryTurnError.staleCount }
                }
            }
        }
        try Task.checkCancellation()
        return try StoryTurnRows.list(sessionID: id, in: db)
    }
}

public extension StorySession {
    /// Sequence numbers, turn IDs and side boundaries are stable. Hidden
    /// lines become empty placeholders so they cannot feed history macros.
    func heardTurn(_ turn: StoryTurn) -> StoryTurn {
        guard !isPlayerImpersonation, !isNarratorGeneration, !turn.isSystem, !turn.isHearingProjection,
              let member = speakerID?.uuidString, var details = turn.envelope else { return turn }
        let player = details.userHearing?[member] ?? .direct
        let reply = details.replyHearing?[member] ?? .direct
        guard player != .direct || reply != .direct else { return turn }
        let action = player.text(turn.userText)
        let response = reply.text(turn.assistantText)
        if player != .direct {
            details.userVariables = nil
            details.originalUser = nil
            details.player = action == nil ? nil : "转述"
        }
        if reply != .direct {
            details.speakerID = nil
            details.speaker = response == nil ? nil : "转述"
            details.replyVariables = nil
            details.trailingReplyVariables = nil
            details.originalReply = nil
            details.originalSwipe = nil
            details.trailingSwipeInfo = nil
            details.swipeIndex = nil
        }
        switch (action != nil, response != nil) {
        case (true, true): details.kind = .pair
        case (true, false): details.kind = turn.messageKind == .ooc ? .ooc : .user
        case (false, true): details.kind = turn.messageKind == .narrator ? .narrator : .assistant
        case (false, false): details.kind = .system; details.hidden = true
        }
        details.lastInContextMessageID = nil
        details.userHearing = nil
        details.replyHearing = nil
        var hash = SHA256()
        hash.update(data: Data((member + "/" + turn.id.uuidString).utf8))
        for hearing in [player, reply] {
            switch hearing {
            case .direct: hash.update(data: Data([0]))
            case .absent: hash.update(data: Data([1]))
            case .report(let text):
                hash.update(data: Data([2]))
                hash.update(data: Data(SHA256.hash(data: Data(text.utf8))))
            }
        }
        return .init(id: turn.id, sequence: turn.sequence, action: action ?? "", narration: response ?? "",
                     modelName: reply == .direct ? turn.modelName : nil, envelope: details,
                     hearingDigest: Data(hash.finalize()).base64EncodedString())
    }

    func hearsReplyDirectly(_ turn: StoryTurn) -> Bool {
        guard !isPlayerImpersonation, !isNarratorGeneration, let id = speakerID?.uuidString else { return true }
        return (turn.envelope?.replyHearing?[id] ?? .direct) == .direct
    }

    func heardTurns(_ turns: [StoryTurn]) -> [StoryTurn] {
        turns.map(heardTurn)
    }

    func hearingScopeKey(in turns: [StoryTurn]) -> String? {
        var hash = SHA256()
        var modified = false
        for turn in turns {
            guard let digest = heardTurn(turn).hearingDigest else { continue }
            modified = true
            hash.update(data: Data(digest.utf8))
        }
        return modified ? Data(hash.finalize()).base64EncodedString() : nil
    }
}

extension StorySession {
    func firstRestrictedSequence(in db: Database) throws -> Int? {
        guard !isPlayerImpersonation, !isNarratorGeneration, let member = speakerID?.uuidString else { return nil }
        let cursor = try Row.fetchCursor(db, sql: """
            SELECT sequence, messageJSON FROM storyTurns
            WHERE sessionID=? AND messageJSON IS NOT NULL ORDER BY sequence
            """, arguments: [id.uuidString])
        while let row = try cursor.next() {
            try Task.checkCancellation()
            guard let details = try StoryMessageEnvelope.decode(row["messageJSON"]),
                  details.kind != .system, details.hidden != true else { continue }
            if (details.userHearing?[member] ?? .direct) != .direct || (details.replyHearing?[member] ?? .direct) != .direct {
                return row["sequence"] as Int
            }
        }
        return nil
    }
}

extension StoryTavernConfiguration {
    mutating func setHearing(in turns: [StoryTurn]) {
        maskedActivations = Set(turns.filter(\.isHearingProjection).map(\.sequence))
        hearingFrom = maskedActivations.min()
    }
}

public extension Array where Element == StoryWorldBookRecord {
    /// A stage analysis can span many turns or build on the previous summary.
    /// Rewind only its automatic fields in this reader's copy of the entries.
    func excludingAnalysis(from first: Int?) -> Self {
        guard let first else { return self }
        return compactMap { $0.undoingAnalysis(from: first) }
    }
}

public extension LibraryService {
    func storyHearingPlan(for session: StorySession) async throws -> StoryHearingPlan {
        let history = try await store.storyGenerationHistory(for: session)
        return StoryHearingPlan(session: session, history: history)
    }

    func saveStoryHearing(_ plan: StoryHearingPlan) async throws -> [StoryTurn] {
        try Task.checkCancellation()
        let key = plan.session.id
        guard activeStoryGenerations.insert(key).inserted else { throw StoryGenerationError.busy }
        defer { activeStoryGenerations.remove(key) }
        let turns = try await store.saveStoryHearing(plan)
        storyPluginHost.invalidateAnalyses(sessionID: key)
        return turns
    }
}
