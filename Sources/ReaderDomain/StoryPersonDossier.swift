import Foundation

public protocol StoryPersonChoice: CaseIterable, Hashable, RawRepresentable, Sendable where RawValue == String {
    var title: String { get }
}

extension StoryPersonChoice {
    static func matching(_ value: String) -> Self? {
        allCases.first { $0.rawValue.caseInsensitiveCompare(value) == .orderedSame || $0.title == value }
    }
}

public enum StoryPersonOrigin: String, StoryPersonChoice, Codable {
    case player, canon, card, worldbook, story, plugin, inferred
    public var title: String {
        switch self {
        case .player: "玩家设定"
        case .canon: "原著"
        case .card: "角色卡"
        case .worldbook: "世界书"
        case .story: "剧情"
        case .plugin: "插件"
        case .inferred: "智能补全"
        }
    }
}

public enum StoryPersonLife: String, StoryPersonChoice, Codable {
    case unknown, alive, missing, rumoredDead, deceased
    public var title: String {
        switch self {
        case .unknown: "生死未明"
        case .alive: "健在"
        case .missing: "失踪"
        case .rumoredDead: "传闻身死"
        case .deceased: "确认离世"
        }
    }
}

public enum StoryPersonPresence: String, StoryPersonChoice, Codable {
    case unknown, present, away, longAbsent
    public var title: String {
        switch self {
        case .unknown: "去向未明"
        case .present: "在场"
        case .away: "不在场"
        case .longAbsent: "长期未见"
        }
    }
}

public enum StoryPersonCompanionship: String, StoryPersonChoice, Codable {
    case none, travelling, departed
    public var title: String {
        switch self {
        case .none: "未同行"
        case .travelling: "同行"
        case .departed: "已离队"
        }
    }
}

public enum StoryPersonSignificance: String, StoryPersonChoice, Codable {
    case major, supporting, minor
    public var title: String {
        switch self {
        case .major: "主要人物"
        case .supporting: "配角"
        case .minor: "暂记路人"
        }
    }
}

public enum StoryPersonAxis: String, StoryPersonChoice, Codable {
    case label, trust, closeness, dependence, admiration, vigilance, guilt, gratitude, affection, resentment
    public var title: String {
        switch self {
        case .label: "关系"
        case .trust: "信任"
        case .closeness: "亲近"
        case .dependence: "依赖"
        case .admiration: "敬佩"
        case .vigilance: "戒备"
        case .guilt: "愧疚"
        case .gratitude: "恩情"
        case .affection: "爱慕"
        case .resentment: "怨恨"
        }
    }
}

public enum StoryPersonField: String, StoryPersonChoice, Codable {
    case gender, birthday, age, apparentAge, species, faction, occupation, realm, identity, mentor, face, body, skin, hairColor, eyeColor, marks, hairstyle, accessories, belongings, personality, innerSelf, strengths, flaws, likes, dislikes, habits, speech, past, regret, memories, values, goal, ambition, obsession, attachment, skills, location, injuries, mood, condition, action
    public var title: String {
        switch self {
        case .gender: "性别"
        case .birthday: "生日"
        case .age: "年龄"
        case .apparentAge: "外貌年龄"
        case .species: "种族"
        case .faction: "势力"
        case .occupation: "职业"
        case .realm: "境界"
        case .identity: "身份"
        case .mentor: "师承"
        case .face: "五官"
        case .body: "体型"
        case .skin: "肤色"
        case .hairColor: "发色"
        case .eyeColor: "瞳色"
        case .marks: "特殊印记"
        case .hairstyle: "发型"
        case .accessories: "饰品"
        case .belongings: "随身物品"
        case .personality: "性格"
        case .innerSelf: "内心"
        case .strengths: "优点"
        case .flaws: "缺点"
        case .likes: "喜好"
        case .dislikes: "厌恶"
        case .habits: "习惯"
        case .speech: "说话方式"
        case .past: "过往"
        case .regret: "遗憾"
        case .memories: "重要回忆"
        case .values: "信念"
        case .goal: "当前目标"
        case .ambition: "长期目标"
        case .obsession: "执念"
        case .attachment: "情感表达"
        case .skills: "能力"
        case .location: "位置"
        case .injuries: "伤势"
        case .mood: "情绪"
        case .condition: "身体状态"
        case .action: "当前行动"
        }
    }
}

extension StoryPersonField {
    public static let sections: [(title: String, fields: [Self])] = [
        ("身份", [.gender, .birthday, .age, .apparentAge, .species]),
        ("来历", [.faction, .occupation, .realm, .identity, .mentor]),
        ("外貌", [.face, .body, .skin, .hairColor, .eyeColor, .marks, .hairstyle, .accessories, .belongings]),
        ("性情", [.personality, .innerSelf, .strengths, .flaws, .likes, .dislikes, .habits, .speech]),
        ("经历与志向", [.past, .regret, .memories, .values, .goal, .ambition, .obsession, .attachment, .skills]),
        ("近况", [.location, .injuries, .mood, .condition, .action])
    ]

    static func resolve(_ key: String) -> Self? {
        switch key {
        case "实际年龄": .age
        case "外表年龄": .apparentAge
        case "种属", "race": .species
        case "外貌特征", "面容": .face
        case "特征", "印记": .marks
        case "爱好", "偏好": .likes
        case "厌恶事物": .dislikes
        case "口头禅", "口癖": .speech
        case "小动作", "行为习惯": .habits
        case "目标": .goal
        case "抱负": .ambition
        case "状态": .condition
        default: matching(key)
        }
    }
}

/// Provenance belongs to the individual fact. A late fill cannot roll back a later
/// revelation, and replacing one aspect of a relationship leaves the others intact.
public struct StoryPersonFact: Codable, Equatable, Sendable {
    public let value: String
    public let origin: StoryPersonOrigin
    public let turn: Int

    var establishedIdentity: Bool {
        switch origin {
        case .player, .canon, .card, .worldbook: true
        case .story, .plugin, .inferred: false
        }
    }

    func accepts(_ origin: StoryPersonOrigin, turn: Int) -> Bool {
        guard self.turn <= turn, origin != .inferred else { return false }
        if origin == .player || self.origin == .inferred { return true }
        return self.origin != .player || turn > self.turn
    }
}

public struct StoryPersonBond: Codable, Equatable, Sendable {
    var dimensions: [String: StoryPersonFact] = [:]
    public init() {}

    public subscript(_ axis: StoryPersonAxis) -> String {
        dimensions[axis.rawValue]?.value ?? ""
    }

    public var isEmpty: Bool { dimensions.isEmpty }
    public var description: String {
        StoryPersonAxis.allCases.compactMap { axis -> String? in
            guard let value = dimensions[axis.rawValue]?.value else { return nil }
            return axis == .label ? value : "\(axis.title) · \(value)"
        }.joined(separator: "，")
    }

    @discardableResult
    mutating func assign(_ value: String, axis: StoryPersonAxis, origin: StoryPersonOrigin, turn: Int) -> Bool {
        let key = axis.rawValue
        if let previous = dimensions[key] {
            guard previous.value != value, previous.accepts(origin, turn: turn) else { return false }
        }
        if value.isEmpty {
            guard origin == .player else { return false }
            return dimensions.removeValue(forKey: key) != nil
        }
        dimensions[key] = StoryPersonFact(value: value, origin: origin, turn: turn)
        return true
    }
}

public struct StoryPersonMilestone: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let turn: Int
    public let origin: StoryPersonOrigin
    public let summary: String
    public let reason: String
    public let targetID: UUID?
}

/// Player-visible facts only. Unrevealed world events never enter this projection.
/// The player's private notes are deliberately separate from searchable and sendable fields.
public struct StoryPersonDossier: Codable, Equatable, Sendable {
    public var isKnown = true
    public var isPinned = false
    public var isArchived = false
    public var significance: StoryPersonSignificance?
    public var appearanceTurns: [Int] = []
    public var groups: [String] = []
    public var privateNotes = ""
    public var customFields: [String: String] = [:]
    public var firstSeenTurn: Int?
    public var lastSeenTurn: Int?
    public internal(set) var relations: [UUID: StoryPersonBond] = [:]
    public internal(set) var history: [StoryPersonMilestone] = []
    private var facts: [String: StoryPersonFact] = [:]
    private var lockedFields: Set<String> = []
    // Only an opening default may follow later profile edits. Player edits and
    // story-time changes remove this marker, including edits to an empty field.
    private var projectedFields: Set<String> = []

    /// One-turn minor extras stay archived in the temporary pool until they reappear,
    /// reveal a real name, or are manually promoted by the reader.
    public var isMinorTransient: Bool {
        significance == .minor && isArchived && !isPinned
    }

    private enum CodingKeys: String, CodingKey {
        case isKnown, isPinned, isArchived, significance, appearanceTurns, groups, privateNotes, customFields, firstSeenTurn, lastSeenTurn
        case relations, history, facts, lockedFields, projectedFields
    }

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isKnown = try c.decodeIfPresent(Bool.self, forKey: .isKnown) ?? true
        isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
        isArchived = try c.decodeIfPresent(Bool.self, forKey: .isArchived) ?? false
        significance = try c.decodeIfPresent(StoryPersonSignificance.self, forKey: .significance)
        appearanceTurns = try c.decodeIfPresent([Int].self, forKey: .appearanceTurns) ?? []
        groups = try c.decodeIfPresent([String].self, forKey: .groups) ?? []
        privateNotes = try c.decodeIfPresent(String.self, forKey: .privateNotes) ?? ""
        customFields = try c.decodeIfPresent([String: String].self, forKey: .customFields) ?? [:]
        firstSeenTurn = try c.decodeIfPresent(Int.self, forKey: .firstSeenTurn)
        lastSeenTurn = try c.decodeIfPresent(Int.self, forKey: .lastSeenTurn)
        relations = try c.decodeIfPresent([UUID: StoryPersonBond].self, forKey: .relations) ?? [:]
        history = try c.decodeIfPresent([StoryPersonMilestone].self, forKey: .history) ?? []
        facts = try c.decodeIfPresent([String: StoryPersonFact].self, forKey: .facts) ?? [:]
        lockedFields = try c.decodeIfPresent(Set<String>.self, forKey: .lockedFields) ?? []
        projectedFields = try c.decodeIfPresent(Set<String>.self, forKey: .projectedFields) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        if !isKnown { try c.encode(false, forKey: .isKnown) }
        if isPinned { try c.encode(true, forKey: .isPinned) }
        if isArchived { try c.encode(true, forKey: .isArchived) }
        try c.encodeIfPresent(significance, forKey: .significance)
        if !appearanceTurns.isEmpty { try c.encode(appearanceTurns, forKey: .appearanceTurns) }
        if !groups.isEmpty { try c.encode(groups, forKey: .groups) }
        if !privateNotes.isEmpty { try c.encode(privateNotes, forKey: .privateNotes) }
        if !customFields.isEmpty { try c.encode(customFields, forKey: .customFields) }
        try c.encodeIfPresent(firstSeenTurn, forKey: .firstSeenTurn)
        try c.encodeIfPresent(lastSeenTurn, forKey: .lastSeenTurn)
        if !relations.isEmpty { try c.encode(relations, forKey: .relations) }
        if !history.isEmpty { try c.encode(history, forKey: .history) }
        if !facts.isEmpty { try c.encode(facts, forKey: .facts) }
        if !lockedFields.isEmpty { try c.encode(lockedFields.sorted(), forKey: .lockedFields) }
        if !projectedFields.isEmpty { try c.encode(projectedFields.sorted(), forKey: .projectedFields) }
    }

    public func fact(_ field: StoryPersonField) -> StoryPersonFact? {
        guard let fact = facts[field.rawValue], !fact.value.isEmpty else { return nil }
        return fact
    }
    func hasStatus(_ key: String) -> Bool { facts[key] != nil }
    func hasStatusValue(_ key: String, _ value: String) -> Bool { facts[key]?.value == value }
    func isStatusLocked(_ key: String) -> Bool { lockedFields.contains(key) }
    public func isLocked(_ field: StoryPersonField) -> Bool { lockedFields.contains(field.rawValue) }

    public mutating func setLocked(_ locked: Bool, for field: StoryPersonField) {
        if locked { lockedFields.insert(field.rawValue) } else { lockedFields.remove(field.rawValue) }
    }

    public subscript(_ field: StoryPersonField) -> String {
        get { facts[field.rawValue]?.value ?? "" }
        set { edit(newValue, key: field.rawValue) }
    }

    public var life: StoryPersonLife {
        get { StoryPersonLife(rawValue: facts["life"]?.value ?? "") ?? .unknown }
        set { edit(newValue.rawValue, key: "life") }
    }

    public var presence: StoryPersonPresence {
        get { StoryPersonPresence(rawValue: facts["presence"]?.value ?? "") ?? .unknown }
        set { edit(newValue.rawValue, key: "presence") }
    }

    public var companionship: StoryPersonCompanionship {
        get { StoryPersonCompanionship(rawValue: facts["companionship"]?.value ?? "") ?? .none }
        set { edit(newValue.rawValue, key: "companionship") }
    }

    public var gender: String { get { self[.gender] } set { self[.gender] = newValue } }
    public var birthday: String { get { self[.birthday] } set { self[.birthday] = newValue } }
    public var age: String { get { self[.age] } set { self[.age] = newValue } }
    public var apparentAge: String { get { self[.apparentAge] } set { self[.apparentAge] = newValue } }
    public var species: String { get { self[.species] } set { self[.species] = newValue } }
    public var faction: String { get { self[.faction] } set { self[.faction] = newValue } }
    public var occupation: String { get { self[.occupation] } set { self[.occupation] = newValue } }
    public var realm: String { get { self[.realm] } set { self[.realm] = newValue } }
    public var identity: String { get { self[.identity] } set { self[.identity] = newValue } }
    public var mentor: String { get { self[.mentor] } set { self[.mentor] = newValue } }
    public var face: String { get { self[.face] } set { self[.face] = newValue } }
    public var body: String { get { self[.body] } set { self[.body] = newValue } }
    public var skin: String { get { self[.skin] } set { self[.skin] = newValue } }
    public var hairColor: String { get { self[.hairColor] } set { self[.hairColor] = newValue } }
    public var eyeColor: String { get { self[.eyeColor] } set { self[.eyeColor] = newValue } }
    public var marks: String { get { self[.marks] } set { self[.marks] = newValue } }
    public var hairstyle: String { get { self[.hairstyle] } set { self[.hairstyle] = newValue } }
    public var accessories: String { get { self[.accessories] } set { self[.accessories] = newValue } }
    public var belongings: String { get { self[.belongings] } set { self[.belongings] = newValue } }
    public var personality: String { get { self[.personality] } set { self[.personality] = newValue } }
    public var innerSelf: String { get { self[.innerSelf] } set { self[.innerSelf] = newValue } }
    public var strengths: String { get { self[.strengths] } set { self[.strengths] = newValue } }
    public var flaws: String { get { self[.flaws] } set { self[.flaws] = newValue } }
    public var likes: String { get { self[.likes] } set { self[.likes] = newValue } }
    public var dislikes: String { get { self[.dislikes] } set { self[.dislikes] = newValue } }
    public var habits: String { get { self[.habits] } set { self[.habits] = newValue } }
    public var speech: String { get { self[.speech] } set { self[.speech] = newValue } }
    public var past: String { get { self[.past] } set { self[.past] = newValue } }
    public var regret: String { get { self[.regret] } set { self[.regret] = newValue } }
    public var memories: String { get { self[.memories] } set { self[.memories] = newValue } }
    public var values: String { get { self[.values] } set { self[.values] = newValue } }
    public var goal: String { get { self[.goal] } set { self[.goal] = newValue } }
    public var ambition: String { get { self[.ambition] } set { self[.ambition] = newValue } }
    public var obsession: String { get { self[.obsession] } set { self[.obsession] = newValue } }
    public var attachment: String { get { self[.attachment] } set { self[.attachment] = newValue } }
    public var skills: String { get { self[.skills] } set { self[.skills] = newValue } }
    public var location: String { get { self[.location] } set { self[.location] = newValue } }
    public var injuries: String { get { self[.injuries] } set { self[.injuries] = newValue } }
    public var mood: String { get { self[.mood] } set { self[.mood] = newValue } }
    public var condition: String { get { self[.condition] } set { self[.condition] = newValue } }
    public var action: String { get { self[.action] } set { self[.action] = newValue } }

    public var identityDescription: String {
        describe([.gender, .species, .age, .apparentAge])
    }

    public var appearanceDescription: String {
        describe([.face, .body, .skin, .hairColor, .eyeColor, .marks, .hairstyle, .accessories])
    }

    public func describe(_ fields: [StoryPersonField]) -> String {
        guard isKnown else { return "" }
        return fields.compactMap { field -> String? in
            guard let fact = fact(field), !fact.value.isEmpty else { return nil }
            return "\(field.title) · \(fact.value)"
        }.joined(separator: "，")
    }

    private mutating func edit(_ value: String, key: String) {
        let old = facts[key]
        guard value != old?.value else { return }
        projectedFields.remove(key)
        if value.isEmpty { facts.removeValue(forKey: key) }
        else { facts[key] = .init(value: value, origin: .player, turn: old?.turn ?? 0) }
    }

    private static let identityKeys: Set<String> = ["gender", "age", "birthday", "species"]
    static let unknownValues: Set<String> = [
        "", "未知", "暂不明", "未设定", "未填写", "待定", "不详", "不明", "未揭晓", "未公开",
        "unknown", "undefined", "null", "tbd", "n/a", "?", "？"
    ]

    /// Do not infer a revision of a player's age or gender from a costume
    /// description. A confirmed body change explicitly clears the old fact first.
    @discardableResult
    mutating func assign(_ value: String, key: String, origin: StoryPersonOrigin, turn: Int) -> Bool {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !Self.unknownValues.contains(value.lowercased()), origin == .player || !lockedFields.contains(key) else { return false }
        if let old = facts[key], !Self.unknownValues.contains(old.value.lowercased()) {
            if Self.identityKeys.contains(key), old.establishedIdentity, origin != .player { return false }
            guard old.value != value, old.accepts(origin, turn: turn) else { return false }
        }
        projectedFields.remove(key)
        facts[key] = .init(value: value, origin: origin, turn: turn)
        return true
    }

    mutating func seed(_ data: [StoryPersonField: String], source: StoryPersonOrigin) {
        for (field, raw) in data where !isLocked(field) {
            let key = field.rawValue
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let old = facts[key]
            // A deliberate deletion must survive reopening, including the
            // portrait path which also projects the original player profile.
            if old?.origin == .player, old?.value.isEmpty == true { continue }
            guard !Self.unknownValues.contains(value.lowercased()) else {
                if projectedFields.remove(key) != nil { facts.removeValue(forKey: key) }
                continue
            }
            if let old, !projectedFields.contains(key), !Self.unknownValues.contains(old.value.lowercased()) {
                guard old.origin == .inferred || (Self.identityKeys.contains(key) && !old.establishedIdentity) else { continue }
            }
            facts[key] = .init(value: value, origin: source, turn: 0)
            projectedFields.insert(key)
        }
    }

    mutating func seedPresence(_ presence: StoryPersonPresence) {
        if let origin = facts["presence"]?.origin, origin != .card { return }
        assign(presence.rawValue, key: "presence", origin: .card, turn: 0)
    }

    mutating func remember(turn: Int, origin: StoryPersonOrigin, changes: [String], reason: String, target: UUID? = nil) {
        guard !changes.isEmpty || !reason.isEmpty else { return }
        let summary = changes.joined(separator: " · ")
        let latest = history.last
        guard latest?.turn != turn || latest?.summary != summary || latest?.reason != reason
            || latest?.targetID != target else { return }
        history.append(.init(id: UUID(), turn: turn, origin: origin, summary: summary, reason: reason, targetID: target))
    }

    public mutating func recordEdit(from old: Self, turn: Int, reason: String) {
        var changes: [String] = []
        for field in StoryPersonField.allCases where self[field] != old[field] {
            let value = self[field].trimmingCharacters(in: .whitespacesAndNewlines)
            projectedFields.remove(field.rawValue)
            facts[field.rawValue] = .init(value: value, origin: .player, turn: turn)
            changes.append(Self.change(field.title, old[field], value))
        }
        let statuses = [("life", life.title, old.life.title), ("presence", presence.title, old.presence.title),
                        ("companionship", companionship.title, old.companionship.title)]
        for (key, title, previous) in statuses where title != previous {
            if let value = facts[key]?.value { facts[key] = .init(value: value, origin: .player, turn: turn) }
            changes.append("\(previous) → \(title)")
        }
        if presence == .present && old.presence != .present { observe(turn) }
        remember(turn: turn, origin: .player, changes: changes, reason: reason)
    }

    mutating func observe(_ turn: Int) {
        firstSeenTurn = min(firstSeenTurn ?? turn, turn)
        lastSeenTurn = max(lastSeenTurn ?? turn, turn)
    }

    mutating func recordAppearance(_ turn: Int) {
        observe(turn)
        if turn >= 0 && !appearanceTurns.contains(turn) {
            appearanceTurns.append(turn)
            appearanceTurns.sort()
        }
    }

    mutating func merge(from other: StoryPersonDossier, excludingSelf selfID: UUID) {
        isPinned = isPinned || other.isPinned
        if isMinorTransient && !other.isMinorTransient {
            significance = other.significance ?? .major
            isArchived = false
        } else if significance == nil, let otherSig = other.significance, otherSig != .minor {
            significance = otherSig
        }
        for turn in other.appearanceTurns {
            recordAppearance(turn)
        }
        if let first = other.firstSeenTurn {
            firstSeenTurn = min(firstSeenTurn ?? first, first)
        }
        if let last = other.lastSeenTurn {
            lastSeenTurn = max(lastSeenTurn ?? last, last)
        }
        for group in other.groups where !groups.contains(group) {
            groups.append(group)
        }
        if privateNotes.isEmpty {
            privateNotes = other.privateNotes
        } else if !other.privateNotes.isEmpty && !privateNotes.contains(other.privateNotes) {
            privateNotes += "\n" + other.privateNotes
        }
        for (k, v) in other.customFields where customFields[k]?.isEmpty != false && !v.isEmpty {
            customFields[k] = v
        }
        for (key, fact) in other.facts {
            guard !lockedFields.contains(key), !Self.unknownValues.contains(fact.value.lowercased()) else { continue }
            if facts[key] == nil || Self.unknownValues.contains(facts[key]?.value.lowercased() ?? "") {
                facts[key] = fact
                projectedFields.remove(key)
            }
        }
        for (targetID, bond) in other.relations where targetID != selfID {
            if relations[targetID] == nil {
                relations[targetID] = bond
            }
        }
        for item in other.history {
            if !history.contains(where: { $0.turn == item.turn && $0.summary == item.summary && $0.reason == item.reason }) {
                history.append(item)
            }
        }
        history.sort { $0.turn < $1.turn }
    }

    static func change(_ title: String, _ old: String, _ new: String) -> String {
        let next = new.isEmpty ? "已清除" : new
        return old.isEmpty ? "\(title) · \(next)" : "\(title) · \(old) → \(next)"
    }
}
