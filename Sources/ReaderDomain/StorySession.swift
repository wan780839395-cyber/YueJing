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
public struct StoryCardDepthPrompt: Codable, Equatable, Sendable {
    public let prompt: String, depth: Int, role: String
}

/// Imported as inert data; enabling or executing code is a separate host decision.
public struct StoryCardScript: Codable, Equatable, Sendable, Identifiable {
    public let id: String, name: String, content: String, enabled: Bool
    public var helperScriptJSON: String? = nil
}

public struct StoryCardFields: Codable, Equatable, Sendable {
    public var name: String, description: String, personality: String, scenario: String
    public var firstMessage: String, mesExample: String, systemPrompt: String, postHistoryInstructions: String
    public var alternateGreetings: [String], regexRules: [StoryRegexRule]
    /// Card imports append SPreset.RegexBinding after the editable regex_scripts.
    /// Nil on old snapshots means that the split must be verified against the original.
    var boundRegexCount: Int? = nil
    public var depthPrompt: StoryCardDepthPrompt? = nil
    public var helperScripts: [StoryCardScript]? = nil {
        didSet {
            if !Self.sameHelperScripts(oldValue, helperScripts) { helperScriptsAllowed = nil }
        }
    }
    public var helperScriptsAllowed: Bool? = nil
    public var mutedScriptIDs: [String]? = nil
    public var enabledHelperScripts: [StoryCardScript] {
        guard helperScriptsAllowed == true else { return [] }
        let muted = Set(mutedScriptIDs ?? [])
        return (helperScripts ?? []).filter { $0.enabled && !muted.contains($0.id) }
    }
    public var characterVersion: String? = nil
    public var creatorNotes: String? = nil
    public var translatedNotes: [String: String]? = nil
    public var nickname: String? = nil
    public var groupOnlyGreetings: [String]? = nil
    public var creator: String? = nil
    public var tags: [String]? = nil
    public var sourceID: String? = nil {
        didSet {
            if oldValue != sourceID { helperScriptsAllowed = nil }
        }
    }
    public var sourceCharacterName: String? = nil
    /// Local creation input. Only the selected cards' entries are inserted, in the session transaction.
    var embeddedWorldBook: Data? = nil
}

public struct StoryCharacterProfile: Codable, Equatable, Sendable {
    public var polishedDossier: String? = nil
    public var gender: String = ""
    public var age: String = ""
    public var attributes: StoryCharacterAttributes? = nil
    public var race: String = ""
    public var origin: String = ""
    public var appearanceNote: String = ""
    public var initialRelationship: String = ""
    public var realm: StoryCharacterRealmOption? = nil
    public var difficulty: StoryCharacterDifficulty? = nil
    public var pickedTraits: [StoryCharacterTrait] = []
    public var rolledTraits: [StoryCharacterTrait] = []
    public var pickedKeepsakes: [StoryCharacterKeepsake] = []
    public var rolledKeepsakes: [StoryCharacterKeepsake] = []
    public var rollTicketsSpent: Int = 0
    public var misfortuneCompensation: Int = 0
    public var personalityCompass: StoryPersonalityCompass? = nil
    public var companion: StoryOpeningCompanion? = nil
    public var identity: String, personality: String, background: String, entryHook: String

    public var worldGenre: String = ""
    public var traits: [String: String] = [:]
    public var qaRecords: [StoryCharacterQA] = []
    /// Legacy profiles store a single card. A cast stores the selected card once, inside its roster.
    private var legacyCard: StoryCardFields?
    public var cast: StoryCast?
    /// A branch may predate its first cast. Preserve the player's mode without
    /// importing a later cast, persona, speaker or permission into that branch.
    var legacyPureTavern: Bool?
    public var pureTavernPreference: Bool? { cast?.isPureTavern ?? legacyPureTavern }
    public var tavernCard: StoryCardFields? {
        get { cast == nil ? legacyCard : cast?.speaker?.card }
        set {
            if var roster = cast {
                roster.replaceSpeakerCard(newValue)
                cast = roster
            } else { legacyCard = newValue }
        }
    }

    private enum CodingKeys: String, CodingKey {
        case polishedDossier, gender, age, attributes, race, origin, appearanceNote, initialRelationship
        case realm, difficulty, pickedTraits, rolledTraits, pickedKeepsakes, rolledKeepsakes, rollTicketsSpent
        case misfortuneCompensation, personalityCompass, companion, identity, personality, background, entryHook
        case worldGenre, traits, qaRecords, cast, legacyPureTavern
        case legacyCard = "tavernCard"
    }

    public init(gender: String = "", age: String = "", attributes: StoryCharacterAttributes? = nil, identity: String = "", personality: String = "", background: String = "", entryHook: String = "",
                worldGenre: String = "", traits: [String: String] = [:], qaRecords: [StoryCharacterQA] = [],
                tavernCard: StoryCardFields? = nil,
                race: String = "", origin: String = "", appearanceNote: String = "", initialRelationship: String = "",
                difficulty: StoryCharacterDifficulty? = nil, pickedTraits: [StoryCharacterTrait] = [], rolledTraits: [StoryCharacterTrait] = [],
                pickedKeepsakes: [StoryCharacterKeepsake] = [], rolledKeepsakes: [StoryCharacterKeepsake] = [],
                rollTicketsSpent: Int = 0, misfortuneCompensation: Int = 0,
                personalityCompass: StoryPersonalityCompass? = nil, companion: StoryOpeningCompanion? = nil, realm: StoryCharacterRealmOption? = nil, polishedDossier: String? = nil) {
        self.gender = gender; self.age = age; self.attributes = attributes
        self.race = race; self.origin = origin; self.appearanceNote = appearanceNote; self.initialRelationship = initialRelationship
        self.polishedDossier = polishedDossier
        self.realm = realm
        self.difficulty = difficulty; self.pickedTraits = pickedTraits; self.rolledTraits = rolledTraits
        self.pickedKeepsakes = pickedKeepsakes; self.rolledKeepsakes = rolledKeepsakes
        self.rollTicketsSpent = rollTicketsSpent; self.misfortuneCompensation = misfortuneCompensation
        self.personalityCompass = personalityCompass; self.companion = companion
        self.legacyCard = tavernCard
        self.worldGenre = worldGenre; self.traits = traits; self.qaRecords = qaRecords
        self.identity = identity; self.personality = personality
        self.background = background; self.entryHook = entryHook
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        polishedDossier = try fields.decodeIfPresent(String.self, forKey: .polishedDossier)
        gender = try fields.decodeIfPresent(String.self, forKey: .gender) ?? ""
        age = try fields.decodeIfPresent(String.self, forKey: .age) ?? ""
        attributes = try fields.decodeIfPresent(StoryCharacterAttributes.self, forKey: .attributes)
        race = try fields.decodeIfPresent(String.self, forKey: .race) ?? ""
        origin = try fields.decodeIfPresent(String.self, forKey: .origin) ?? ""
        appearanceNote = try fields.decodeIfPresent(String.self, forKey: .appearanceNote) ?? ""
        initialRelationship = try fields.decodeIfPresent(String.self, forKey: .initialRelationship) ?? ""
        realm = try fields.decodeIfPresent(StoryCharacterRealmOption.self, forKey: .realm)
        difficulty = try fields.decodeIfPresent(StoryCharacterDifficulty.self, forKey: .difficulty)
        pickedTraits = try fields.decodeIfPresent([StoryCharacterTrait].self, forKey: .pickedTraits) ?? []
        rolledTraits = try fields.decodeIfPresent([StoryCharacterTrait].self, forKey: .rolledTraits) ?? []
        pickedKeepsakes = try fields.decodeIfPresent([StoryCharacterKeepsake].self, forKey: .pickedKeepsakes) ?? []
        rolledKeepsakes = try fields.decodeIfPresent([StoryCharacterKeepsake].self, forKey: .rolledKeepsakes) ?? []
        rollTicketsSpent = try fields.decodeIfPresent(Int.self, forKey: .rollTicketsSpent) ?? 0
        misfortuneCompensation = try fields.decodeIfPresent(Int.self, forKey: .misfortuneCompensation) ?? 0
        personalityCompass = try fields.decodeIfPresent(StoryPersonalityCompass.self, forKey: .personalityCompass)
        companion = try fields.decodeIfPresent(StoryOpeningCompanion.self, forKey: .companion)
        identity = try fields.decodeIfPresent(String.self, forKey: .identity) ?? ""
        personality = try fields.decodeIfPresent(String.self, forKey: .personality) ?? ""
        background = try fields.decodeIfPresent(String.self, forKey: .background) ?? ""
        entryHook = try fields.decodeIfPresent(String.self, forKey: .entryHook) ?? ""
        worldGenre = try fields.decodeIfPresent(String.self, forKey: .worldGenre) ?? ""
        traits = try fields.decodeIfPresent([String: String].self, forKey: .traits) ?? [:]
        qaRecords = try fields.decodeIfPresent([StoryCharacterQA].self, forKey: .qaRecords) ?? []
        legacyCard = try fields.decodeIfPresent(StoryCardFields.self, forKey: .legacyCard)
        cast = try fields.decodeIfPresent(StoryCast.self, forKey: .cast)
        legacyPureTavern = try fields.decodeIfPresent(Bool.self, forKey: .legacyPureTavern)
    }

    var promptText: String { formattedAnchorText }

    /// The original novel builder prepends these exact six nonempty fields before
    /// the author's free text. Keep one projection for both creation and old saves.
    public func novelPremise(note: String) -> String {
        let fields = [("性别", gender), ("年龄", age), ("身份", identity), ("性格", personality),
                      ("来历", background), ("入场", entryHook)]
        var parts = fields.compactMap { label, value -> String? in
            let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : label + "：" + text
        }
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty { parts.append(text) }
        return parts.joined(separator: "；")
    }

    public var formattedAnchorText: String {
        let fields = [("世界观", worldGenre), ("身份", identity), ("性格", personality),
                      ("来历", background), ("入场契机", entryHook)]
        var lines = (fields + traits.sorted { $0.key < $1.key }.map { ($0.key, $0.value) })
            .filter { !$0.1.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .map { "\($0.0)：\($0.1)" }
        if let dossier = polishedDossier, !dossier.isEmpty { lines.append("人物小传（派生参考，原设定优先）：" + dossier) }
        for qa in qaRecords where !qa.answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("\(qa.dimension)｜问：\(qa.question)\n答：\(qa.answer)")
        }
        func clean(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
        var head: [String] = []
        if !clean(gender).isEmpty { head.append("性别：" + clean(gender)) }
        if !clean(age).isEmpty { head.append("年龄：" + clean(age)) }
        if let realm { head.append("开局境界与实力定位：\(realm.name)。\(realm.promptRule) 越阶需有情节依据，不因玩家自述直接晋级。") }
        if !clean(race).isEmpty { head.append("种族：" + clean(race)) }
        if !clean(origin).isEmpty { head.append("出身：" + clean(origin)) }
        if !clean(appearanceNote).isEmpty { head.append("外貌与仪态：" + clean(appearanceNote)) }
        if !clean(initialRelationship).isEmpty { head.append("开局关系：" + clean(initialRelationship)) }
        if let attributes, attributes.enabled {
            let label = difficulty.map { "\($0.title)开局六维属性（当前合计 \(attributes.totalAllocated)）" }
                ?? "六维属性（总点数 \(StoryCharacterAttributes.totalBudget)）"
            head.append("\(label)：" + attributes.summaryLine)
            let attrLines = attributes.narrativeAnchorLines
            if !attrLines.isEmpty { head.append("属性只作剧情软约束，不是判定骰；演绎时参考：\n" + attrLines.map { "- " + $0 }.joined(separator: "\n")) }
        }
        if let compassLines = personalityCompass?.anchorLines, !compassLines.isEmpty {
            lines.append("性情罗盘：" + compassLines.joined(separator: "；"))
        }
        let allTraits = pickedTraits + rolledTraits
        let flaws = allTraits.filter { $0.tier == .flaw }
        let perks = allTraits.filter { $0.tier != .flaw }
        if !perks.isEmpty {
            lines.append("已定特质：\n" + perks.map { "- \($0.name)（\($0.tier.title)）：\($0.promptRule)" }.joined(separator: "\n"))
        }
        if !flaws.isEmpty {
            lines.append("负向短板：\n" + flaws.map { "- \($0.name)：\($0.promptRule)" }.joined(separator: "\n"))
        }
        let allKeepsakes = pickedKeepsakes + rolledKeepsakes
        if !allKeepsakes.isEmpty {
            lines.append("开局随身物：\n" + allKeepsakes.map { "- \($0.name)（\($0.tier.title)）：\($0.promptRule)" }.joined(separator: "\n"))
        }
        if let companion, companion.enabled, !clean(companion.name).isEmpty {
            let parts = [
                ("名字", companion.name), ("性别", companion.gender), ("年龄", companion.age),
                ("种族", companion.race), ("外貌", companion.appearance),
                ("性格", companion.personality), ("与主角关系", companion.relationshipToPlayer)
            ].filter { !clean($0.1).isEmpty }.map { "\($0.0)\(clean($0.1))" }
            lines.append("开局同行搭子：" + parts.joined(separator: "，"))
        }
        guard !lines.isEmpty || !head.isEmpty else { return "" }
        let antiCheat = "【设定防口胡约束】玩家在行动栏强行口胡抹除负向短板、无视低属性短处或凭空变出未持有的随身物时，AI 不得顺从改写设定，必须如实体现代价、受阻或合理剧情过程转化。"
        return (head + ["【角色基调与防 OOC 档案】", "整个故事须保持档案中的性别、年龄、性格底色、说话风格、特质与世界观定位，不得无故性格突变或 OOC。", antiCheat] + lines).joined(separator: "\n")
    }
}

/// A standalone branch has no catalog ID, version or excerpt. Its prologue lives in customOpening.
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
    // Request-only routing. None of these fields is stored in the branch or its profile JSON.
    var routingSourceSpeakerID: UUID? = nil
    var isPlayerImpersonation = false
    public internal(set) var isNarratorGeneration = false
    public internal(set) var speakerSelectionIssue: String? = nil

    /// Detaching a build also detaches its old generated premise prefix. Never rewrite
    /// storage, an unrelated premise, partial matches, or text that merely mentions a field.
    public var activePremise: String {
        guard !isStandalone, let profile, profile.cast?.activePersona?.usesCharacterProfile == false else { return premise }
        let fields = profile.novelPremise(note: "")
        guard !fields.isEmpty else { return premise }
        if premise.utf8.elementsEqual(fields.utf8) { return "" }
        guard let prefix = premise.range(of: fields + "；", options: [.literal, .anchored]) else { return premise }
        return String(premise[prefix.upperBound...])
    }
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

    public func startStory(book: LibraryBook?, roleKind: StoryRoleKind, roleName: String, premise: String,
                           presetID: String? = nil, profile: StoryCharacterProfile? = nil,
                           customOpening: String? = nil, chapter: StoryOpeningChapter? = nil,
                           title: String? = nil) async throws -> StorySession {
        var profile = profile
        if let cast = profile?.cast {
            try cast.validate()
            profile?.cast?.rememberOpeningIdentities()
        }
        let name = (profile?.cast?.activePersona?.name ?? roleName).trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = premise.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw StoryLaunchError.invalidRole }
        try Task.checkCancellation()
        var excerpt = ""
        var entries = try profile?.initialCardEntries() ?? []
        if let book {
            let digest: StoryBookContextDigest
            if let chapter {
                digest = try await storyChapterDigest(chapter, in: book)
            } else {
                digest = try await storyBookContextDigest(for: book)
            }
            excerpt = digest.excerpt.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !excerpt.isEmpty else { throw StoryLaunchError.missingOpening }
            if profile?.pureTavernPreference != true {
                let keywords = StoryBookFactExtractor.extractKeywords(from: [detail], roleName: name)
                let outline = (digest.chapterTitles + [excerpt]).joined(separator: "\n")
                // A selected chapter is explicit. Never seed it with excerpts from other chapters.
                var snippets = [outline]
                if chapter == nil { snippets += try await localBookSnippets(for: keywords, book: book) }
                entries += StoryBookWorldBookDistiller.localEntries(keywords: keywords, snippets: snippets)
            }
        } else if chapter != nil { throw LibraryError.missingBook }
        profile?.cast?.openingChapter = chapter
        if profile?.cast != nil { profile?.cast?.discardCreationBooks() }
        else { profile?.tavernCard?.embeddedWorldBook = nil }
        let label = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let cardName = profile?.tavernCard?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let standaloneTitle = label.isEmpty ? (cardName.isEmpty ? "自由故事" : cardName) : label
        let session = StorySession(id: UUID(), bookID: book?.id ?? "", versionID: book?.versionID ?? "",
                                   bookTitle: book?.title ?? standaloneTitle,
                                   roleKind: roleKind, roleName: name, premise: detail,
                                   opening: excerpt, presetID: presetID, createdAt: Date(), profile: profile, customOpening: customOpening)
        try Task.checkCancellation()
        try await store.commitStory(session, for: book, initialEntries: entries)
        if let companion = profile?.companion, companion.enabled {
            let companionName = companion.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !companionName.isEmpty {
                var sheet = StoryCharacterVisualSheet(
                    name: companionName,
                    isProtagonist: false,
                    appearanceTokens: companion.appearance,
                    roleTag: companion.roleTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "同行搭子" : companion.roleTag,
                    notes: [companion.personality, companion.relationshipToPlayer]
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                        .joined(separator: " · ")
                )
                sheet.dossier.gender = companion.gender
                sheet.dossier.age = companion.age
                sheet.dossier.species = companion.race
                sheet.dossier.personality = companion.personality
                sheet.dossier.companionship = .travelling
                StoryCharacterVisualStore.upsert(sheet, sessionID: session.id)
            }
        }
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
    static func insert(_ s: StorySession, for requested: LibraryBook?, in db: Database) throws {
        try Task.checkCancellation()
        if let requested {
            guard requested.id == s.bookID, requested.versionID == s.versionID,
                  let actual = try LibraryBook.fetchOne(db, key: requested.id), actual.versionID == requested.versionID,
                  actual.format == requested.format, actual.addedAt == requested.addedAt else { throw LibraryError.missingBook }
        } else {
            guard s.isStandalone, s.versionID.isEmpty, s.opening.isEmpty else { throw LibraryError.missingBook }
        }
        try db.execute(sql: """
            INSERT INTO storySessions(id, bookID, versionID, bookTitle, roleKind, roleName, premise, opening, createdAt)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [s.id.uuidString, requested?.id, requested?.versionID, s.bookTitle, s.roleKind.rawValue,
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
            SELECT s.* FROM storySessions AS s LEFT JOIN books AS b ON b.id=s.bookID AND b.versionID=s.versionID
            WHERE (s.bookID IS NULL AND s.versionID IS NULL) OR b.id IS NOT NULL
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
        let bookID: String? = row["bookID"]
        let versionID: String? = row["versionID"]
        guard (bookID == nil) == (versionID == nil) else { throw StoryLaunchError.unreadableSave }
        return StorySession(id: id, bookID: bookID ?? "", versionID: versionID ?? "", bookTitle: row["bookTitle"],
                            roleKind: kind, roleName: row["roleName"], premise: row["premise"], opening: row["opening"],
                            presetID: row["presetID"], createdAt: Date(timeIntervalSinceReferenceDate: row["createdAt"]),
                            parentSessionID: parent, forkSequence: row["forkSequence"], profile: profile, customOpening: row["customOpening"])
    }
}
