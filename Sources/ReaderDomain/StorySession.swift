import Foundation
import GRDB

public enum StoryRoleKind: String, Codable, Hashable, Sendable { case canon, original }

public struct StoryCharacterQA: Codable, Equatable, Sendable {
    public var dimension: String, question: String, answer: String

    public init(dimension: String, question: String, answer: String) {
        self.dimension = dimension; self.question = question; self.answer = answer
    }
}

/// Branch-owned input for character-card markers. Never inferred from the player Q&A or canon.
public struct StoryCardFields: Codable, Equatable, Sendable {
    public let name: String, description: String, personality: String, scenario: String
    public let firstMessage: String, mesExample: String, systemPrompt: String, postHistoryInstructions: String
    public let alternateGreetings: [String], regexRules: [StoryRegexRule]
}

public struct StoryCharacterProfile: Codable, Equatable, Sendable {
    public var gender: String = ""
    public var age: String = ""
    public var attributes: StoryCharacterAttributes? = nil
    public var identity: String, personality: String, background: String, entryHook: String

    public var worldGenre: String = ""
    public var traits: [String: String] = [:]
    public var qaRecords: [StoryCharacterQA] = []
    public var tavernCard: StoryCardFields?

    public init(gender: String = "", age: String = "", attributes: StoryCharacterAttributes? = nil, identity: String = "", personality: String = "", background: String = "", entryHook: String = "",
                worldGenre: String = "", traits: [String: String] = [:], qaRecords: [StoryCharacterQA] = [],
                tavernCard: StoryCardFields? = nil) {
        self.gender = gender; self.age = age; self.attributes = attributes
        self.tavernCard = tavernCard
        self.worldGenre = worldGenre; self.traits = traits; self.qaRecords = qaRecords
        self.identity = identity; self.personality = personality
        self.background = background; self.entryHook = entryHook
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        gender = try fields.decodeIfPresent(String.self, forKey: .gender) ?? ""
        age = try fields.decodeIfPresent(String.self, forKey: .age) ?? ""
        attributes = try fields.decodeIfPresent(StoryCharacterAttributes.self, forKey: .attributes)
        identity = try fields.decodeIfPresent(String.self, forKey: .identity) ?? ""
        personality = try fields.decodeIfPresent(String.self, forKey: .personality) ?? ""
        background = try fields.decodeIfPresent(String.self, forKey: .background) ?? ""
        entryHook = try fields.decodeIfPresent(String.self, forKey: .entryHook) ?? ""
        worldGenre = try fields.decodeIfPresent(String.self, forKey: .worldGenre) ?? ""
        traits = try fields.decodeIfPresent([String: String].self, forKey: .traits) ?? [:]
        qaRecords = try fields.decodeIfPresent([StoryCharacterQA].self, forKey: .qaRecords) ?? []
        tavernCard = try fields.decodeIfPresent(StoryCardFields.self, forKey: .tavernCard)
    }

    var promptText: String { formattedAnchorText }

    public var formattedAnchorText: String {
        let fields = [("世界观", worldGenre), ("身份", identity), ("性格", personality),
                      ("来历", background), ("入场契机", entryHook)]
        var lines = (fields + traits.sorted { $0.key < $1.key }.map { ($0.key, $0.value) })
            .filter { !$0.1.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { "\($0.0)：\($0.1)" }
        for qa in qaRecords where !qa.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("\(qa.dimension)｜问：\(qa.question)\n答：\(qa.answer)")
        }
        func clean(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        var head: [String] = []
        if !clean(gender).isEmpty { head.append("性别：" + clean(gender)) }
        if !clean(age).isEmpty { head.append("年龄：" + clean(age)) }
        if let attributes, attributes.enabled {
            head.append("六维属性（总点数 \(StoryCharacterAttributes.totalBudget)）：" + attributes.summaryLine)
            let lines = attributes.narrativeAnchorLines
            if !lines.isEmpty { head.append("属性只作剧情软约束，不是判定骰；演绎时参考：\n" + lines.map { "- " + $0 }.joined(separator: "\n")) }
        }
        guard !lines.isEmpty || !head.isEmpty else { return "" }
        return (head + ["【角色基调与防 OOC 档案】", "整个故事须保持档案中的性别、年龄、性格底色、说话风格、特质与世界观定位，不得无故性格突变或 OOC。"] + lines).joined(separator: "\n")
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
    public var profile: StoryCharacterProfile? = nil
    public var customOpening: String? = nil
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

    public func updateStoryOpening(sessionID: UUID, customOpening: String?, profile: StoryCharacterProfile? = nil) async throws -> StorySession {
        try await store.updateStoryProfileAndOpening(sessionID: sessionID, profile: profile, customOpening: customOpening)
    }

    public func updateStoryProfile(sessionID: UUID, profile: StoryCharacterProfile?) async throws -> StorySession {
        try await store.updateStoryProfile(sessionID: sessionID, profile: profile)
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
