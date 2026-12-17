import Foundation

public enum StoryCharacterDifficulty: String, CaseIterable, Codable, Sendable {
    case hard, normal, breeze, unlimited

    public var title: String {
        switch self {
        case .hard: return "困难"
        case .normal: return "普通"
        case .breeze: return "小爽"
        case .unlimited: return "超爽"
        }
    }

    public var subtitle: String {
        switch self {
        case .hard: return "24点 · 步步为营"
        case .normal: return "36点 · 有舍有得"
        case .breeze: return "52点 · 顺风开局"
        case .unlimited: return "∞点 · 自由畅玩"
        }
    }

    public var pointBudget: Int? {
        switch self {
        case .hard: return 24
        case .normal: return 36
        case .breeze: return 52
        case .unlimited: return nil
        }
    }

    public var defaultAttributes: StoryCharacterAttributes {
        switch self {
        case .hard: return StoryCharacterAttributes(uniform: 3)
        case .normal, .unlimited: return .balanced
        case .breeze: return StoryCharacterAttributes(scores: [6, 6, 6, 5, 5, 5])
        }
    }
}

public enum StoryTraitTier: String, Codable, Sendable, CaseIterable {
    case flaw, common, fine, rare, legendary

    public var title: String {
        switch self {
        case .flaw: return "负向短板"
        case .common: return "凡品"
        case .fine: return "良品"
        case .rare: return "珍品"
        case .legendary: return "绝品"
        }
    }
}

public struct StoryCharacterTrait: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let tier: StoryTraitTier
    /// Negative for `.flaw` (bonus points returned), positive for beneficial traits.
    public let cost: Int
    public let category: String
    public let summary: String
    public let promptRule: String

    public init(id: String, name: String, tier: StoryTraitTier, cost: Int, category: String, summary: String, promptRule: String) {
        self.id = id; self.name = name; self.tier = tier; self.cost = cost
        self.category = category; self.summary = summary; self.promptRule = promptRule
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawID = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        id = rawID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "tr_" + UUID().uuidString : rawID
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        let rawTier = (try c.decodeIfPresent(String.self, forKey: .tier) ?? "").lowercased()
        if let parsed = StoryTraitTier(rawValue: rawTier) {
            tier = parsed
        } else if rawTier.contains("短板") || rawTier.contains("flaw") {
            tier = .flaw
        } else if rawTier.contains("绝品") || rawTier.contains("legendary") {
            tier = .legendary
        } else if rawTier.contains("珍品") || rawTier.contains("rare") {
            tier = .rare
        } else if rawTier.contains("良品") || rawTier.contains("fine") {
            tier = .fine
        } else {
            tier = .common
        }
        let rawCost = try c.decodeIfPresent(Int.self, forKey: .cost)
        switch tier {
        case .flaw:
            let v = rawCost ?? -2
            cost = min(-2, max(-3, v > 0 ? -v : v))
        case .common:
            cost = min(2, max(1, rawCost ?? 2))
        case .fine:
            cost = min(4, max(3, rawCost ?? 3))
        case .rare:
            cost = min(6, max(5, rawCost ?? 5))
        case .legendary:
            cost = min(9, max(8, rawCost ?? 8))
        }
        let rawCat = (try c.decodeIfPresent(String.self, forKey: .category) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        category = rawCat.isEmpty ? "本书专属" : rawCat
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        promptRule = try c.decodeIfPresent(String.self, forKey: .promptRule) ?? ""
    }

    public var bonusPoints: Int { tier == .flaw ? max(0, -cost) : 0 }
    public var spentPoints: Int { tier == .flaw ? 0 : max(0, cost) }
}

public enum StoryKeepsakeTier: String, Codable, Sendable, CaseIterable {
    case common, treasured, relic

    public var title: String {
        switch self {
        case .common: return "凡物"
        case .treasured: return "秘宝"
        case .relic: return "异宝"
        }
    }
}

public struct StoryCharacterKeepsake: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let tier: StoryKeepsakeTier
    public let cost: Int
    public let description: String
    public let promptRule: String

    public init(id: String, name: String, tier: StoryKeepsakeTier, cost: Int, description: String, promptRule: String) {
        self.id = id; self.name = name; self.tier = tier; self.cost = cost
        self.description = description; self.promptRule = promptRule
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawID = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        id = rawID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? UUID().uuidString : rawID
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        let rawTier = (try c.decodeIfPresent(String.self, forKey: .tier) ?? "").lowercased()
        if let parsed = StoryKeepsakeTier(rawValue: rawTier) {
            tier = parsed
        } else if rawTier.contains("异宝") || rawTier.contains("relic") {
            tier = .relic
        } else if rawTier.contains("秘宝") || rawTier.contains("treasured") {
            tier = .treasured
        } else {
            tier = .common
        }
        cost = try c.decodeIfPresent(Int.self, forKey: .cost) ?? (tier == .common ? 1 : (tier == .treasured ? 3 : 5))
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        promptRule = try c.decodeIfPresent(String.self, forKey: .promptRule) ?? ""
    }

    public static let builtInCatalog: [StoryCharacterKeepsake] = StoryCharacterKeepsakeCatalog.all
}

public struct StoryCharacterRealmOption: Identifiable, Codable, Equatable, Sendable {
    public let id: String, name: String, cost: Int, summary: String, promptRule: String

    public init(id: String, name: String, cost: Int, summary: String, promptRule: String) {
        self.id = id; self.name = name; self.cost = cost; self.summary = summary; self.promptRule = promptRule
    }
}

public struct StoryCharacterBuildLedger: Equatable, Sendable {
    public static let rollCost = 3
    public static let maxNegativeTraits = 2

    public let difficulty: StoryCharacterDifficulty
    public let baseBudget: Int?
    public let realmSpent: Int
    public let attributeSpent: Int
    public let pickedTraitSpent: Int
    public let pickedKeepsakeSpent: Int
    public let rollTicketsSpent: Int
    public let negativeBonus: Int
    public let misfortuneCompensation: Int
    public let remainingPoints: Int?

    public static func compute(
        difficulty: StoryCharacterDifficulty,
        attributes: StoryCharacterAttributes,
        pickedTraits: [StoryCharacterTrait],
        rolledTraits: [StoryCharacterTrait] = [],
        pickedKeepsakes: [StoryCharacterKeepsake],
        rolledKeepsakes: [StoryCharacterKeepsake] = [],
        rollTicketsSpent: Int = 0,
        misfortuneCompensation: Int = 0, realmSpent: Int = 0
    ) -> Self {
        let attrSpent = attributes.enabled ? attributes.totalAllocated : 0
        let traitSpent = pickedTraits.reduce(0) { $0 + $1.spentPoints }
        let keepsakeSpent = pickedKeepsakes.reduce(0) { $0 + max(0, $1.cost) }
        let negBonus = (pickedTraits + rolledTraits).reduce(0) { $0 + $1.bonusPoints }
        let tickets = difficulty == .unlimited ? 0 : max(0, rollTicketsSpent)
        let comp = difficulty == .unlimited ? 0 : max(0, misfortuneCompensation)
        let realm = max(0, realmSpent)
        let remaining = difficulty.pointBudget.map {
            $0 + negBonus + comp - attrSpent - traitSpent - keepsakeSpent - tickets - realm
        }
        return .init(
            difficulty: difficulty,
            baseBudget: difficulty.pointBudget,
            realmSpent: realm, attributeSpent: attrSpent,
            pickedTraitSpent: traitSpent,
            pickedKeepsakeSpent: keepsakeSpent,
            rollTicketsSpent: tickets,
            negativeBonus: negBonus,
            misfortuneCompensation: comp,
            remainingPoints: remaining
        )
    }

    public static func canAddTrait(
        _ trait: StoryCharacterTrait,
        currentPicked: [StoryCharacterTrait],
        currentRolled: [StoryCharacterTrait],
        ledger: Self
    ) -> Bool {
        let all = currentPicked + currentRolled
        guard !all.contains(where: { $0.id == trait.id }) else { return false }
        if trait.tier == .flaw {
            return all.filter { $0.tier == .flaw }.count < maxNegativeTraits
        }
        return ledger.remainingPoints.map { $0 >= trait.spentPoints } ?? true
    }

    public static func canRemovePickedTrait(_ trait: StoryCharacterTrait, ledger: Self) -> Bool {
        guard trait.tier == .flaw else { return true }
        return ledger.remainingPoints.map { $0 >= trait.bonusPoints } ?? true
    }

    public static func canAddPickedKeepsake(
        _ item: StoryCharacterKeepsake,
        currentPicked: [StoryCharacterKeepsake],
        currentRolled: [StoryCharacterKeepsake],
        ledger: Self
    ) -> Bool {
        guard !(currentPicked + currentRolled).contains(where: { $0.id == item.id }) else { return false }
        return ledger.remainingPoints.map { $0 >= item.cost } ?? true
    }
}

public enum StoryBuildRollEngine {
    public struct TraitRollOffer: Equatable, Sendable {
        public let candidates: [StoryCharacterTrait]
        public let chargedTickets: Int
    }

    public struct KeepsakeRollOffer: Equatable, Sendable {
        public let candidates: [StoryCharacterKeepsake]
        public let chargedTickets: Int
    }

    private static func draw<Item, Tier: Hashable, G: RandomNumberGenerator>(_ groups: [Tier: [Item]], weights: [(Tier, Int)], using generator: inout G) -> Item? {
        let available = weights.filter { groups[$0.0] != nil }
        let total = available.reduce(0) { $0 + $1.1 }
        guard total > 0 else { return nil }
        var ticket = Int.random(in: 0..<total, using: &generator)
        for (tier, weight) in available {
            if ticket < weight { return groups[tier]?.randomElement(using: &generator) }
            ticket -= weight
        }
        return nil
    }

    public static func rollTraits<G: RandomNumberGenerator>(
        excluding ownedIDs: Set<String>,
        negativeCount: Int,
        ledger: StoryCharacterBuildLedger,
        catalog: [StoryCharacterTrait] = StoryCharacterTraitCatalog.all,
        using generator: inout G
    ) -> TraitRollOffer? {
        let charge = ledger.difficulty == .unlimited ? 0 : StoryCharacterBuildLedger.rollCost
        if let remaining = ledger.remainingPoints, remaining < charge { return nil }
        let groups = Dictionary(grouping: catalog.filter { !ownedIDs.contains($0.id) }, by: \.tier)
        let pick: StoryCharacterTrait?
        if negativeCount < StoryCharacterBuildLedger.maxNegativeTraits, let flaws = groups[.flaw],
           groups.count == 1 || Int.random(in: 0..<100, using: &generator) < 15 {
            pick = flaws.randomElement(using: &generator)
        } else {
            pick = draw(groups, weights: [(.common, 58), (.fine, 28), (.rare, 11), (.legendary, 3)], using: &generator)
        }
        return pick.map { .init(candidates: [$0], chargedTickets: charge) }
    }

    public static func rollTraits(
        excluding ownedIDs: Set<String>,
        negativeCount: Int,
        ledger: StoryCharacterBuildLedger,
        catalog: [StoryCharacterTrait] = StoryCharacterTraitCatalog.all
    ) -> TraitRollOffer? {
        var rng = SystemRandomNumberGenerator()
        return rollTraits(excluding: ownedIDs, negativeCount: negativeCount, ledger: ledger, catalog: catalog, using: &rng)
    }

    public static func acceptRolledTrait(
        _ trait: StoryCharacterTrait,
        difficulty: StoryCharacterDifficulty,
        negativeCount: Int,
        chargedTickets: Int
    ) -> (accepted: Bool, ticketRefund: Int, misfortuneBonus: Int) {
        if trait.tier == .flaw {
            guard negativeCount < StoryCharacterBuildLedger.maxNegativeTraits else { return (false, 0, 0) }
            let refund = difficulty == .unlimited ? 0 : chargedTickets
            let comp = difficulty == .unlimited ? 0 : 1
            return (true, refund, comp)
        }
        return (true, 0, 0)
    }

    public static func rollKeepsakes<G: RandomNumberGenerator>(
        excluding ownedIDs: Set<String>,
        pool: [StoryCharacterKeepsake] = StoryCharacterKeepsake.builtInCatalog,
        ledger: StoryCharacterBuildLedger,
        using generator: inout G
    ) -> KeepsakeRollOffer? {
        let charge = ledger.difficulty == .unlimited ? 0 : StoryCharacterBuildLedger.rollCost
        if let remaining = ledger.remainingPoints, remaining < charge { return nil }
        let groups = Dictionary(grouping: pool.filter { !ownedIDs.contains($0.id) }, by: \.tier)
        return draw(groups, weights: [(.common, 62), (.treasured, 30), (.relic, 8)], using: &generator)
            .map { .init(candidates: [$0], chargedTickets: charge) }
    }

    public static func rollKeepsakes(
        excluding ownedIDs: Set<String>,
        pool: [StoryCharacterKeepsake] = StoryCharacterKeepsake.builtInCatalog,
        ledger: StoryCharacterBuildLedger
    ) -> KeepsakeRollOffer? {
        var rng = SystemRandomNumberGenerator()
        return rollKeepsakes(excluding: ownedIDs, pool: pool, ledger: ledger, using: &rng)
    }
}

public enum StoryPersonalityAxis: String, CaseIterable, Codable, Sendable {
    case speechTone, socialBias, romanceStance, conflictMethod, emotionalMask, ambitionPace

    public var leftLabel: String {
        switch self {
        case .speechTone: return "端方雅正"
        case .socialBias: return "一视同仁"
        case .romanceStance: return "清心寡欲"
        case .conflictMethod: return "圆融周旋"
        case .emotionalMask: return "深藏不露"
        case .ambitionPace: return "懒散乐子"
        }
    }

    public var rightLabel: String {
        switch self {
        case .speechTone: return "嘴欠逗趣"
        case .socialBias: return "偏心双标"
        case .romanceStance: return "风流多情"
        case .conflictMethod: return "暴烈干脆"
        case .emotionalMask: return "率性张扬"
        case .ambitionPace: return "步步算计"
        }
    }
}

public struct StoryPersonalityCompass: Codable, Equatable, Sendable {
    public struct AxisSetting: Codable, Equatable, Sendable {
        public var enabled: Bool
        /// -2...2: negative leans leftLabel, positive leans rightLabel, 0 is balanced.
        public var value: Int

        public init(enabled: Bool = true, value: Int = 0) {
            self.enabled = enabled
            self.value = min(2, max(-2, value))
        }
    }

    private var settings: [String: AxisSetting]
    public var biasTargetNote: String
    public var signatureCatchphrase: String

    public init(biasTargetNote: String = "", signatureCatchphrase: String = "") {
        self.settings = Dictionary(uniqueKeysWithValues: StoryPersonalityAxis.allCases.map { ($0.rawValue, AxisSetting()) })
        self.biasTargetNote = biasTargetNote
        self.signatureCatchphrase = signatureCatchphrase
    }

    public subscript(axis: StoryPersonalityAxis) -> AxisSetting {
        get { settings[axis.rawValue] ?? AxisSetting() }
        set { settings[axis.rawValue] = AxisSetting(enabled: newValue.enabled, value: newValue.value) }
    }

    public var anchorLines: [String] {
        var lines: [String] = []
        for axis in StoryPersonalityAxis.allCases {
            let s = self[axis]
            guard s.enabled else { continue }
            switch s.value {
            case -2: lines.append("\(axis.leftLabel)（极强）")
            case -1: lines.append("\(axis.leftLabel)（偏重）")
            case 1: lines.append("\(axis.rightLabel)（偏重）")
            case 2: lines.append("\(axis.rightLabel)（极强）")
            default: break
            }
        }
        let bias = biasTargetNote.trimmingCharacters(in: .whitespacesAndNewlines)
        if !bias.isEmpty { lines.append("偏心与雷区补充：\(bias)") }
        let phrase = signatureCatchphrase.trimmingCharacters(in: .whitespacesAndNewlines)
        if !phrase.isEmpty { lines.append("灵魂口癖/短句：\(phrase)") }
        return lines
    }
}

public struct StoryOpeningCompanion: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var name: String
    public var gender: String
    public var age: String
    public var race: String
    public var appearance: String
    public var personality: String
    public var relationshipToPlayer: String
    public var roleTag: String

    public init(
        enabled: Bool = false,
        name: String = "",
        gender: String = "",
        age: String = "",
        race: String = "",
        appearance: String = "",
        personality: String = "",
        relationshipToPlayer: String = "",
        roleTag: String = "同行搭子"
    ) {
        self.enabled = enabled; self.name = name; self.gender = gender; self.age = age
        self.race = race; self.appearance = appearance; self.personality = personality
        self.relationshipToPlayer = relationshipToPlayer; self.roleTag = roleTag
    }
}
