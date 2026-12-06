import Foundation
import GRDB

public enum StoryRoleKind: String, Codable, Hashable, Sendable { case canon, original }

public struct StoryCharacterProfile: Codable, Equatable, Sendable {
    public var identity: String, personality: String, background: String, entryHook: String

    public init(identity: String = "", personality: String = "", background: String = "", entryHook: String = "") {
        self.identity = identity; self.personality = personality
        self.background = background; self.entryHook = entryHook
    }

    var promptText: String {
        "身份：\(identity)\n性格：\(personality)\n来历：\(background)\n入场契机：\(entryHook)"
    }
}

/// A local branch, never a reading session. The opening is a bounded original excerpt, not generated prose.
public struct StorySession: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let bookID: String
    public let versionID: String
    public let bookTitle: String
    public let roleKind: StoryRoleKind
    public let roleName: String
    public let premise: String
    public let opening: String
    public let presetID: String?
    public let createdAt: Date
    public internal(set) var parentSessionID: UUID? = nil
    public internal(set) var forkSequence: Int? = nil
    public internal(set) var profile: StoryCharacterProfile? = nil
    public internal(set) var customOpening: String? = nil
}

public enum StoryLaunchError: Error, LocalizedError {
    case invalidRole, missingOpening, unreadableSave
    public var errorDescription: String? {
        switch self {
        case .invalidRole: return "角色名不能为空。"
        case .missingOpening: return "无法取得这本书的开篇文字，尚未创建故事。"
        case .unreadableSave: return "本地故事记录无法读取，原记录已保留。"
        }
    }
}

extension LibraryService {
    public func startStory(book: LibraryBook, roleKind: StoryRoleKind, roleName: String,
                           premise: String, presetID: String? = nil) async throws -> StorySession {
        try await startStory(book: book, roleKind: roleKind, roleName: roleName, premise: premise,
                             presetID: presetID, profile: nil, customOpening: nil)
    }

    public func startStory(book: LibraryBook, roleKind: StoryRoleKind, roleName: String, premise: String,
                           presetID: String? = nil, profile: StoryCharacterProfile? = nil,
                           customOpening: String? = nil) async throws -> StorySession {
        let name = roleName.trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = premise.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw StoryLaunchError.invalidRole }
        try Task.checkCancellation()
        let digest = try await storyBookContextDigest(for: book)
        let excerpt = digest.excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !excerpt.isEmpty else { throw StoryLaunchError.missingOpening }
        let session = StorySession(id: UUID(), bookID: book.id, versionID: book.versionID, bookTitle: book.title,
                                   roleKind: roleKind, roleName: name, premise: detail,
                                   opening: excerpt, presetID: presetID, createdAt: Date(), profile: profile, customOpening: customOpening)
        let keywords = StoryBookFactExtractor.extractKeywords(from: [detail], roleName: name)
        let snippets = try await localBookSnippets(for: keywords, book: book)
        let outline = (digest.chapterTitles + [excerpt]).joined(separator: "\n")
        let entries = StoryBookWorldBookDistiller.localEntries(keywords: keywords, snippets: [outline] + snippets)
        try await store.commitStory(session, for: book, initialEntries: entries)
        return session
    }

    public func updateStoryOpening(sessionID: UUID, customOpening: String?) async throws -> StorySession {
        try await store.updateStoryOpening(sessionID: sessionID, customOpening: customOpening)
    }
}

// Keep DB access behind LibraryStore's existing actor and writer transaction. UUIDs are explicitly TEXT.
enum StoryRows {
    static func insert(_ s: StorySession, for requested: LibraryBook, in db: Database) throws {
        try Task.checkCancellation()
        guard let actual = try LibraryBook.fetchOne(db, key: requested.id), actual.versionID == requested.versionID,
              actual.format == requested.format, actual.addedAt == requested.addedAt else { throw LibraryError.missingBook }
        try db.execute(sql: """
            INSERT INTO storySessions(id, bookID, versionID, bookTitle, roleKind, roleName, premise, opening, createdAt)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [s.id.uuidString, s.bookID, s.versionID, s.bookTitle, s.roleKind.rawValue,
                              s.roleName, s.premise, s.opening, s.createdAt.timeIntervalSinceReferenceDate])
        if s.profile != nil || s.customOpening != nil {
            let json = try s.profile.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
            try db.execute(sql: "UPDATE storySessions SET profileJSON=?, customOpening=? WHERE id=?",
                           arguments: [json, s.customOpening, s.id.uuidString])
        }
        if let id = s.presetID { try StoryPresetRows.bind(id, session: s.id, in: db) }
        try Task.checkCancellation()
    }

    static func list(in db: Database) throws -> [StorySession] {
        try Row.fetchAll(db, sql: """
            SELECT s.* FROM storySessions AS s JOIN books AS b ON b.id=s.bookID AND b.versionID=s.versionID
            ORDER BY s.createdAt DESC, s.id
            """).map(decode)
    }

    static func decode(_ row: Row) throws -> StorySession {
        guard let id = UUID(uuidString: row["id"]), let kind = StoryRoleKind(rawValue: row["roleKind"]) else {
            throw StoryLaunchError.unreadableSave
        }
        let parentKey: String? = row["parentSessionID"]
        let parent = parentKey.flatMap(UUID.init(uuidString:))
        guard parentKey == nil || parent != nil else { throw StoryLaunchError.unreadableSave }
        let json: String? = row["profileJSON"]
        let profile = try json.map { try JSONDecoder().decode(StoryCharacterProfile.self, from: Data($0.utf8)) }
        return StorySession(id: id, bookID: row["bookID"], versionID: row["versionID"], bookTitle: row["bookTitle"],
                            roleKind: kind, roleName: row["roleName"], premise: row["premise"], opening: row["opening"],
                            presetID: row["presetID"], createdAt: Date(timeIntervalSinceReferenceDate: row["createdAt"]),
                            parentSessionID: parent, forkSequence: row["forkSequence"], profile: profile, customOpening: row["customOpening"])
    }
}
