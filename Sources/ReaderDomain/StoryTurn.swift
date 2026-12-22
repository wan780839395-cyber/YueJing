import Foundation
import GRDB

/// Message boundaries survive swipes, exports and changes to the active persona.
/// An ordinary pre-v24 turn has no envelope and still represents a user/assistant pair.
public enum StoryMessageKind: String, Codable, Sendable {
    case pair, user, assistant, system, narrator, ooc
}

struct StoryMessageEnvelope: Codable, Equatable, Sendable {
    var kind: StoryMessageKind
    var player: String?
    var speaker: String?
    var speakerID: UUID?
    var originalUser: Data?
    var originalReply: Data?
    var originalSwipe: Data?
    var trailingSwipeInfo: [Data]?
    var hidden: Bool?
    var timestamp: Date?
    var lastInContextMessageID: Int?
    // A pair has independent user and assistant message dictionaries. Each
    // alternate carries only its own reply data and never addresses it by index.
    var userVariables: Data?
    var replyVariables: Data?
    var trailingReplyVariables: [Data]?
    var swipeIndex: Int?
    var userHearing: [String: StoryHearing]?
    var replyHearing: [String: StoryHearing]?
    // This marker can only be issued by a reviewed native append. Never
    // derive deletion rights from a plugin field or an imported JSONL extra.
    var pluginAuthored: Bool?

    static func decode(_ data: Data?) throws -> Self? {
        try data.map { try JSONDecoder().decode(Self.self, from: $0) }
    }
}

/// A saved branch turn. Sequence starts at one.
public struct StoryTurn: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let sequence: Int
    public let action: String
    public let narration: String
    public let modelName: String?
    let envelope: StoryMessageEnvelope?
    // Only transient read copies carry this marker. Original rows stay writable
    // for the player, and never contain the projected text as a replacement.
    let hearingDigest: String?
    public var isHearingProjection: Bool { hearingDigest != nil }
    public var messageKind: StoryMessageKind { envelope?.kind ?? .pair }
    public var playerName: String? { envelope?.player }
    public var speakerName: String? { envelope?.speaker }
    public var speakerID: UUID? { envelope?.speakerID }
    public var isSystem: Bool { messageKind == .system || envelope?.hidden == true }
    public var canContinueReply: Bool {
        !isSystem && (messageKind == .pair || messageKind == .assistant || messageKind == .narrator)
    }
    public var userText: String? {
        switch messageKind {
        case .pair, .user, .ooc: return action
        default: return nil
        }
    }
    public var assistantText: String? {
        switch messageKind {
        case .user, .ooc: return nil
        default: return narration
        }
    }

    /// An imported message can consist entirely of an attachment or whitespace.
    /// Preserve its exact text when only the other side or metadata changes.
    public static func acceptsMessageText(_ text: String, replacing original: String?) -> Bool {
        if text.rangeOfCharacter(from: .whitespacesAndNewlines.inverted) != nil { return true }
        guard let original else { return false }
        return text.utf8.elementsEqual(original.utf8)
    }

    init(id: UUID, sequence: Int, action: String, narration: String, modelName: String? = nil,
         envelope: StoryMessageEnvelope? = nil, hearingDigest: String? = nil) {
        self.hearingDigest = hearingDigest
        self.id = id; self.sequence = sequence; self.action = action
        self.narration = narration; self.modelName = modelName
        self.envelope = envelope
    }
}

public enum StoryTurnError: Error, LocalizedError {
    case invalidAction, staleCount, unavailableSession, storage

    public var errorDescription: String? {
        switch self {
        case .invalidAction: return "行动不能为空。"
        case .staleCount: return "回合数不一致，请刷新后再行动。"
        case .unavailableSession: return "故事或对应版本的书籍已不可用。"
        case .storage: return "本地回合无法读取或保存。"
        }
    }

    // Do not expose GRDB diagnostics, SQL arguments, paths or player text.
    static func protect<T>(_ operation: () throws -> T) throws -> T {
        do { return try operation() }
        catch is CancellationError { throw CancellationError() }
        catch let error as Self { throw error }
        catch { throw Self.storage }
    }
}

struct StoryTurnContext: Decodable, FetchableRecord {
    let roleName: String
    let roleKind: StoryRoleKind
    let premise: String
    let opening: String
}

enum StoryTurnRows {
    private struct State: Decodable, FetchableRecord {
        let n: Int
        let consequence: String?
    }

    private struct Saved: Decodable, FetchableRecord {
        let id: String
        let sequence: Int
        let action: String
        let narration: String
        let messageJSON: Data?
    }

    private static func context(_ key: String, in db: Database) throws -> StoryTurnContext {
        guard let context = try StoryTurnContext.fetchOne(db, sql: """
            SELECT s.roleName, s.roleKind, s.premise, s.opening
            FROM storySessions AS s LEFT JOIN books AS b ON b.id=s.bookID AND b.versionID=s.versionID
            WHERE s.id=? AND (s.bookID IS NULL OR b.id IS NOT NULL)
            """, arguments: [key]) else { throw StoryTurnError.unavailableSession }
        guard !context.roleName.isEmpty else { throw StoryTurnError.storage }
        return context
    }

    static func list(sessionID: UUID, in db: Database) throws -> [StoryTurn] {
        try Task.checkCancellation()
        let key = sessionID.uuidString
        _ = try context(key, in: db)
        let records = try Saved.fetchAll(db, sql: """
            SELECT id, sequence, action, narration, messageJSON FROM storyTurns WHERE sessionID=? ORDER BY sequence ASC
            """, arguments: [key])
        let origins = try StoryGenerationRows.origins(sessionKey: key, in: db)
        return try records.enumerated().map { index, row in
            try Task.checkCancellation()
            guard let id = UUID(uuidString: row.id), row.sequence == index + 1 else { throw StoryTurnError.storage }
            return StoryTurn(id: id, sequence: row.sequence, action: row.action, narration: row.narration,
                             modelName: origins[row.id], envelope: try StoryMessageEnvelope.decode(row.messageJSON))
        }
    }

    private static func visibleConsequence(_ key: String, in db: Database) throws -> String? {
        let rows = try Row.fetchCursor(db, sql: """
            SELECT messageJSON,consequence FROM storyTurns WHERE sessionID=? ORDER BY sequence DESC
            """, arguments: [key])
        while let row = try rows.next() {
            try Task.checkCancellation()
            let message = try StoryMessageEnvelope.decode(row["messageJSON"])
            if message?.hidden != true && message?.kind != .system { return row["consequence"] as String }
        }
        return nil
    }

    // Called inside DatabaseQueue.write: the catalog check, count compare, previous consequence
    // and insertion all see one writer transaction, including across different store instances.
    static func play(sessionID: UUID, expectedCount: Int, action: String, in db: Database) throws -> StoryTurn {
        try Task.checkCancellation()
        let action = action.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !action.isEmpty else { throw StoryTurnError.invalidAction }
        let key = sessionID.uuidString
        let context = try Self.context(key, in: db)
        guard let state = try State.fetchOne(db, sql: """
            SELECT history.n, t.consequence FROM
                (SELECT COUNT(*) AS n FROM storyTurns WHERE sessionID=? HAVING COUNT(*)=?) AS history
            LEFT JOIN storyTurns AS t ON t.sessionID=? AND t.sequence=history.n
            """, arguments: [key, expectedCount, key]) else { throw StoryTurnError.staleCount }
        guard state.n == 0 || state.consequence != nil else { throw StoryTurnError.storage }
        let sequence = state.n + 1
        let previous = try visibleConsequence(key, in: db)
        let beat = StoryTurnProse.compose(context, action: action, sequence: sequence, previous: previous)
        let turn = StoryTurn(id: UUID(), sequence: sequence, action: action, narration: beat.narration)
        try db.execute(sql: """
            INSERT INTO storyTurns(id, sessionID, sequence, action, narration, consequence) VALUES (?, ?, ?, ?, ?, ?)
            """, arguments: [turn.id.uuidString, key, sequence, action, turn.narration, beat.consequence])
        try Task.checkCancellation() // Throw before GRDB commits, not after returning to the caller.
        return turn
    }
}
