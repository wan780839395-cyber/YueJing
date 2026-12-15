import Foundation
import GRDB

public enum StoryInteractionMode: String, CaseIterable, Codable, Sendable {
    case dialogue, roleplay, observe

    public var title: String {
        switch self {
        case .dialogue: return "对话"
        case .roleplay: return "扮演"
        case .observe: return "旁观"
        }
    }

    public var guidance: String {
        switch self {
        case .dialogue: return "以当前讲者的口吻直接回应，给玩家留出接话空间。"
        case .roleplay: return "玩家扮演自己的角色。描写场景、其他人物与行动结果，玩家的决定由本人作出。"
        case .observe: return "玩家在场外旁观，可以给出导演提示。不要把提示当作人物台词，也不要将玩家写入场景。"
        }
    }
}

/// The player can keep several identities in one branch. Card definitions are never personas.
public struct StoryPersona: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var description: String
    public var usesCharacterProfile: Bool

    public init(id: UUID = UUID(), name: String, description: String = "", usesCharacterProfile: Bool = false) {
        self.id = id
        self.name = name
        self.description = description
        self.usesCharacterProfile = usesCharacterProfile
    }
}

public struct StoryCastMember: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var card: StoryCardFields
    public var isPresent: Bool
    public var includeWorldBook: Bool
    /// Explicit request for a newly joined member. Never persisted with the live roster.
    public var importBookOnJoin: Bool?
    public var modelProfileID: UUID?
    /// Device-local voice reference, never used in the model's request.
    public var speechVoiceID: String?
    public var privateKnowledge: [StorySpeakerKnowledge] = []

    public init(id: UUID = UUID(), card: StoryCardFields, isPresent: Bool = true, includeWorldBook: Bool = true) {
        self.id = id
        self.card = card
        self.isPresent = isPresent
        self.includeWorldBook = includeWorldBook
    }

    public init(name: String, description: String = "") {
        self.init(card: StoryCardFields(name: name, description: description, personality: "", scenario: "",
                                        firstMessage: "", mesExample: "", systemPrompt: "",
                                        postHistoryInstructions: "", alternateGreetings: [], regexRules: []))
    }
}

public struct StoryGreeting: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let text: String
}

public extension StoryCardFields {
    var hasEmbeddedBook: Bool { embeddedWorldBook != nil }
    mutating func setScriptIncluded(_ included: Bool, id: String) {
        var muted = Set(mutedScriptIDs ?? [])
        if included { muted.remove(id) } else { muted.insert(id) }
        mutedScriptIDs = muted.isEmpty ? nil : muted.sorted()
    }

    mutating func setRegexEnabled(_ enabled: Bool, at index: Int) {
        guard regexRules.indices.contains(index) else { return }
        let rule = regexRules[index]
        regexRules[index] = .init(name: rule.name, pattern: rule.pattern, replacement: rule.replacement,
                                  trimStrings: rule.trimStrings, substituteRegex: rule.substituteRegex,
                                  enabled: enabled, stages: rule.stages, placement: rule.placement,
                                  minDepth: rule.minDepth, maxDepth: rule.maxDepth, runOnEdit: rule.runOnEdit,
                                  scriptID: rule.scriptID, explicitEmptyPlacement: rule.explicitEmptyPlacement)
    }

    var promptName: String {
        Self.resolvedPromptName(name: name, nickname: nickname)
    }

    internal static func resolvedPromptName(name: String, nickname: String?) -> String {
        let alias = nickname?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return alias.isEmpty ? name.trimmingCharacters(in: .whitespacesAndNewlines) : alias
    }

    /// Retain source numbering even when first_mes or earlier alternatives are empty.
    func greetings(group: Bool) -> [StoryGreeting] {
        var choices: [StoryGreeting] = []
        func add(_ id: String, _ title: String, _ text: String) {
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                choices.append(.init(id: id, title: title, text: text))
            }
        }
        add("first", "首条消息", firstMessage)
        for (index, text) in alternateGreetings.enumerated() {
            add("alt-\(index)", "备选开场 \(index + 1)", text)
        }
        if group {
            for (index, text) in (groupOnlyGreetings ?? []).enumerated() {
                add("group-\(index)", "群聊开场 \(index + 1)", text)
            }
        }
        return choices
    }
}

public struct StoryCast: Codable, Equatable, Sendable {
    public var personas: [StoryPersona]
    public var members: [StoryCastMember]
    public internal(set) var relationships: [StoryCastRelationship]?
    public internal(set) var chapterBindings: [StoryCardChapterBinding]?
    public var personaID: UUID
    public var speakerID: UUID?
    public var speakerMode: StoryGroupSpeakerMode = .manual
    public var mode: StoryInteractionMode
    public var isPureTavern: Bool
    public internal(set) var openingChapter: StoryOpeningChapter?
    private var openingPlayer: String?
    fileprivate var openingCharacter: String?
    public private(set) var openingSpeakerID: UUID?

    public init(playerName: String = "玩家", characterName: String = "", persona: String = "",
                mode: StoryInteractionMode = .dialogue, isPureTavern: Bool = true) {
        let player = StoryPersona(name: playerName, description: persona)
        personas = [player]
        personaID = player.id
        members = characterName.isEmpty ? [] : [StoryCastMember(name: characterName)]
        speakerID = members.first?.id
        self.mode = mode
        self.isPureTavern = isPureTavern
    }

    public init(session: StorySession) {
        self.init(playerName: session.roleName, mode: session.interactionMode, isPureTavern: session.isPureTavern)
        if let existing = session.profile?.cast {
            self = existing
        } else {
            personas[0].usesCharacterProfile = true
            if let card = session.profile?.tavernCard { add(.init(card: card)) }
            rememberOpeningIdentities()
        }
    }

    public var activePersona: StoryPersona? { personas.first { $0.id == personaID } }
    public var presentMembers: [StoryCastMember] { members.filter(\.isPresent) }
    public var speaker: StoryCastMember? {
        members.first { $0.isPresent && $0.id == speakerID } ?? members.first(where: \.isPresent)
    }
    public var greetings: [StoryGreeting] { speaker?.card.greetings(group: presentMembers.count > 1) ?? [] }
    public var isValid: Bool { (try? validate()) != nil }

    public mutating func add(_ member: StoryCastMember) {
        let needsSpeaker = speaker == nil
        members.append(member)
        if needsSpeaker && member.isPresent { speakerID = member.id }
    }

    public mutating func setPresent(_ present: Bool, id: UUID) {
        guard let index = members.firstIndex(where: { $0.id == id }) else { return }
        members[index].isPresent = present
        speakerID = speaker?.id
    }

    public mutating func removeMember(id: UUID) {
        members.removeAll { $0.id == id }
        relationships?.removeAll { $0.source == id || $0.target == .member(id) }
        chapterBindings?.removeAll { $0.memberID == id }
        speakerID = speaker?.id
    }

    public mutating func removePersona(id: UUID) {
        guard personas.count > 1 else { return }
        personas.removeAll { $0.id == id }
        relationships?.removeAll { $0.target == .persona(id) }
        if personaID == id, let first = personas.first { personaID = first.id }
    }

    mutating func replaceSpeakerCard(_ card: StoryCardFields?) {
        if let current = speaker, let index = members.firstIndex(where: { $0.id == current.id }) {
            if let card { members[index].card = card }
            else { removeMember(id: current.id) }
        } else if let card { add(.init(card: card)) }
    }

    public func applying(to profile: StoryCharacterProfile) -> StoryCharacterProfile {
        var copy = profile
        copy.cast = nil
        copy.tavernCard = nil
        copy.legacyPureTavern = nil
        copy.cast = self
        return copy
    }

    func validate() throws {
        guard activePersona != nil, Set(personas.map(\.id)).count == personas.count,
              Set(members.map(\.id)).count == members.count,
              !personas.contains(where: { $0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              !members.contains(where: { $0.card.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              speakerID == speaker?.id, relationshipsAreValid else { throw StoryLaunchError.invalidRole }
    }

    mutating func rememberOpeningIdentities() {
        openingPlayer = activePersona?.name.trimmingCharacters(in: .whitespacesAndNewlines)
        openingCharacter = speaker?.card.promptName ?? "执笔者"
        openingSpeakerID = speaker?.id
    }

    mutating func discardCreationBooks() {
        // The session's world-book rows become authoritative. Carrying their original encoded
        // copy in every timeline frame wastes memory and risks resurrecting a deleted entry.
        for index in members.indices {
            members[index].card.embeddedWorldBook = nil
            members[index].importBookOnJoin = nil
        }
    }

    /// Resolve the two identity tokens in a single pass. Display cannot run variable or plugin macros.
    public func renderGreeting(_ text: String, originalIdentities: Bool = false) -> String {
        let player = (originalIdentities ? openingPlayer : nil) ?? activePersona?.name ?? "玩家"
        let name = (originalIdentities ? openingCharacter : nil) ?? speaker?.card.promptName ?? "执笔者"
        return Self.renderIdentities(text, player: player, name: name)
    }

    private static let greetingTokens = try? NSRegularExpression(
        pattern: #"\{\{\s*(user|char)\s*\}\}|<(user|char|bot)>"#, options: .caseInsensitive)

    /// Map an insertion point back to the user's greeting template, never into
    /// a variable name. The caller verifies the fully rendered result as well.
    func greetingOffset(_ displayed: Int, in raw: String) -> Int? {
        let input = raw as NSString
        var offset = displayed
        for match in Self.greetingTokens?.matches(in: raw, range: NSRange(location: 0, length: input.length)) ?? [] {
            if offset <= match.range.location { break }
            let replacement = renderGreeting(input.substring(with: match.range), originalIdentities: true)
            let length = replacement.utf16.count
            if offset < match.range.location + length { return nil }
            offset += match.range.length - length
        }
        return (0...input.length).contains(offset) ? offset : nil
    }

    static func renderIdentities(_ text: String, player: String, name: String) -> String {
        guard let regex = greetingTokens else { return text }
        let input = text as NSString
        let result = NSMutableString(string: text)
        for match in regex.matches(in: text, range: NSRange(location: 0, length: input.length)).reversed() {
            let token = input.substring(with: match.range(at: match.range(at: 1).location == NSNotFound ? 2 : 1)).lowercased()
            result.replaceCharacters(in: match.range, with: token == "user" ? player : name)
        }
        return result as String
    }
}

extension StoryCharacterProfile {
    func initialCardEntries(joining existing: Set<UUID>? = nil) throws -> [StoryWorldBookEntry] {
        let cards: [(StoryCardFields, UUID?)]
        if let cast {
            cards = cast.presentMembers.compactMap { member in
                if let existing {
                    guard !existing.contains(member.id), member.importBookOnJoin == true else { return nil }
                } else if !member.includeWorldBook { return nil }
                return (member.card, member.id)
            }
        } else { cards = tavernCard.map { [($0, nil)] } ?? [] }
        var entries: [StoryWorldBookEntry] = []
        for (card, memberID) in cards {
            try Task.checkCancellation()
            guard let data = card.embeddedWorldBook else { continue }
            var local = try StoryTavernCardParser.parseStandaloneWorldBook(data: data)
            for index in local.indices {
                local[index].triggers.sourceCard = card.sourceCharacterName ?? card.name
                local[index].triggers.speakerID = memberID
                if memberID == nil { local[index].triggers.speakerCardID = card.sourceID }
            }
            entries += local
        }
        return entries
    }
}

public extension StorySession {
    var isStandalone: Bool { bookID.isEmpty }
    var isPureTavern: Bool { profile?.pureTavernPreference ?? isStandalone }
    var interactionMode: StoryInteractionMode { profile?.cast?.mode ?? (isStandalone ? .dialogue : .roleplay) }
    var playerName: String { profile?.cast?.activePersona?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? roleName }
    /// Request-scoped projection. Keep the stored card and the branch's original cast intact.
    var speakerCard: StoryCardFields? {
        isNarratorGeneration || speakerSelectionIssue != nil ? nil : profile?.tavernCard
    }
    var characterName: String {
        if isNarratorGeneration { return "旁白" }
        let name = speakerCard?.promptName ?? ""
        return name.isEmpty ? "执笔者" : name
    }
    var activeCharacterNames: [String] {
        let members = profile?.cast?.presentMembers.map(\.card.promptName) ?? []
        return members.isEmpty ? [characterName] : members
    }
    var personaText: String {
        if let persona = profile?.cast?.activePersona {
            let anchor = persona.usesCharacterProfile ? profile?.formattedAnchorText ?? "" : ""
            return [persona.description, anchor].filter { !$0.isEmpty }.joined(separator: "\n")
        }
        let text = profile?.formattedAnchorText ?? ""
        return text.isEmpty ? premise : text
    }
    var displayOpening: String? {
        guard let customOpening else { return nil }
        return profile?.cast?.renderGreeting(customOpening, originalIdentities: true) ?? customOpening
    }
    var openingSpeakerName: String {
        if let original = profile?.cast?.openingCharacter { return original }
        let name = profile?.tavernCard?.promptName ?? ""
        return name.isEmpty ? "执笔者" : name
    }
    var openingSpeechVoiceID: String? {
        guard let cast = profile?.cast else { return nil }
        if let id = cast.openingSpeakerID {
            return cast.members.first(where: { $0.id == id })?.speechVoiceID
        }
        let name = openingSpeakerName
        let matches = cast.members.filter {
            $0.card.promptName.caseInsensitiveCompare(name) == .orderedSame
                || $0.card.name.caseInsensitiveCompare(name) == .orderedSame
        }
        return matches.count == 1 ? matches.first?.speechVoiceID : nil
    }

    /// Primary card slots are assembled by the preset pipeline. Only other present actors are described here.
    var castPrompt: String {
        guard !isNarratorGeneration, speakerSelectionIssue == nil, let cast = profile?.cast else { return "" }
        var lines = [cast.mode.guidance]
        if let speaker = cast.speaker {
            lines.append("当前讲者：\(characterName)")
            let knowledge = speakerKnowledge
            if !knowledge.isEmpty {
                lines.append("仅\(characterName)知晓的资料。其他人物不能据此行事，讲者也无需主动透露。")
                lines += knowledge.map { "- " + $0 }
            }
            for other in cast.presentMembers where other.id != speaker.id {
                let card = other.card
                let parts = [card.promptName, card.description, card.personality, card.scenario].map {
                    StoryCast.renderIdentities($0, player: playerName, name: card.promptName)
                }
                lines.append("其他在场人物：" + parts.filter { !$0.isEmpty }.joined(separator: " · "))
            }
        }
        return lines.joined(separator: "\n")
    }
}

extension LibraryService {
    public func updateStoryCast(_ cast: StoryCast, expected: StorySession) async throws -> StorySession {
        try Task.checkCancellation()
        guard activeStoryGenerations.insert(expected.id).inserted else { throw StoryGenerationError.busy }
        defer { activeStoryGenerations.remove(expected.id) }
        return try await store.updateStoryCast(cast, expected: expected)
    }
}

extension StoryRows {
    /// Check the live profile first. A newly joined member may explicitly import its
    /// own entries, without changing any existing entries, history, preset or opening.
    static func updateCast(_ cast: StoryCast, expected: StorySession, in db: Database) throws -> StorySession {
        try Task.checkCancellation()
        try cast.validate()
        let key = expected.id.uuidString
        func load() throws -> StorySession {
            guard let row = try Row.fetchOne(db, sql: """
                SELECT s.* FROM storySessions AS s LEFT JOIN books AS b ON b.id=s.bookID AND b.versionID=s.versionID
                WHERE s.id=? AND ((s.bookID IS NULL AND s.versionID IS NULL) OR b.id IS NOT NULL)
                """, arguments: [key]) else {
                throw StoryTurnError.unavailableSession
            }
            return try decode(row)
        }
        let live = try load()
        guard live.profile == expected.profile, live.roleName == expected.roleName,
              live.bookID == expected.bookID, live.versionID == expected.versionID else { throw StoryTurnError.staleCount }
        let oldIDs = Set(live.profile?.cast?.members.map(\.id) ?? [])
        if cast.members.contains(where: { $0.importBookOnJoin == true }) {
            let additions = try cast.applying(to: .init()).initialCardEntries(joining: oldIDs)
            for entry in additions {
                try Task.checkCancellation()
                try StoryWorldBookRecord(entry: entry, sessionID: live.id).insert(db)
            }
        }
        var roster = cast
        roster.discardCreationBooks()
        let profile = roster.applying(to: live.profile ?? .init())
        let json = String(decoding: try JSONEncoder().encode(profile), as: UTF8.self)
        let name = cast.activePersona?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? live.roleName
        try db.execute(sql: "UPDATE storySessions SET roleName=?, profileJSON=? WHERE id=?", arguments: [name, json, key])
        let updated = try load()
        try Task.checkCancellation()
        return updated
    }
}
