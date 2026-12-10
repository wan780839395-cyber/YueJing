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

    public static let builtInCatalog: [StoryCharacterKeepsake] = [
        .init(id: "ks_brass_compass", name: "缺角铜罗盘", tier: .common, cost: 1, description: "指针总在暗处微颤，辨向颇准。", promptRule: "随身携带缺角铜罗盘，遇岔路或迷雾时可凭指针微颤辨别大致方位，但不能直接指出机关或宝物。"),
        .init(id: "ks_ink_letter", name: "未拆旧信封", tier: .common, cost: 1, description: "火漆早已磨损，收信人写着模糊姓氏。", promptRule: "怀揣一封未拆旧信，可在需要时作为来历凭证或引发旧相识试探，内容未拆前不得自行编造真相。"),
        .init(id: "ks_iron_dagger", name: "磨钝护身短刃", tier: .common, cost: 2, description: "刃口不起眼，胜在顺手耐磨。", promptRule: "随身带有磨钝的护身短刃，可用于割绳、防身或近身格挡，但难以硬撼神兵利器。"),
        .init(id: "ks_herb_pouch", name: "干草止血囊", tier: .common, cost: 2, description: "混着苦艾与止血散，能救急不能起死回生。", promptRule: "配有干草止血囊，轻伤时可自行敷药缓痛，重伤仍需寻医或休养。"),
        .init(id: "ks_jade_pendant", name: "温润断纹玉佩", tier: .treasured, cost: 3, description: "内里隐有旧家徽记，贴身佩戴冬暖夏凉。", promptRule: "佩戴温润断纹玉佩，遇到识货之人或特定世家门人时会引来打量与试探，亦能略微定神。"),
        .init(id: "ks_shadow_cloak", name: "灰鼠夜行斗篷", tier: .treasured, cost: 3, description: "布料吸光不反潮，夜色下极不显眼。", promptRule: "身着灰鼠夜行斗篷，夜间潜行与隐匿身形时更难被常人察觉，强光与近距搜查下仍会暴露。"),
        .init(id: "ks_cipher_ring", name: "暗格银戒", tier: .treasured, cost: 4, description: "戒面可旋开半寸，藏有一枚细针与药丸。", promptRule: "戴有暗格银戒，危急时可暗中取出细针开锁或应急，动作须合乎常理且仅限一次突发应急。"),
        .init(id: "ks_ledger_token", name: "黑铁行会筹牌", tier: .treasured, cost: 4, description: "地下行当通行的老筹牌，认识它的人不多。", promptRule: "持有黑铁行会筹牌，在黑市、客栈暗桩或消息贩子处可换取一次问路或赊账便利，但会留下踪迹。"),
        .init(id: "ks_soul_lantern", name: "幽微引路灯", tier: .relic, cost: 5, description: "无油自燃的寸许小灯，只在险地微亮。", promptRule: "随身携有幽微引路灯，靠近诡异、杀机或隐蔽阵法时灯焰会轻晃示警，但不替角色做出应对决定。"),
        .init(id: "ks_mirror_shard", name: "半片古镜", tier: .relic, cost: 6, description: "镜面映人略慢半拍，偶尔照出言行之外的破绽。", promptRule: "怀有半片古镜，对镜自照或暗中映照他人时能察觉轻微伪装或幻象波动，强行窥探会消耗心神。"),
        .init(id: "ks_seal_stone", name: "无字镇魂印", tier: .relic, cost: 7, description: "重逾寻常石块，握在掌心时杂念自消。", promptRule: "持有无字镇魂印，遭遇精神冲击、魅惑或极度混乱场面时可稳住神智一次，之后会暂失灵光数日。")
    ]
}

public struct StoryCharacterRealmOption: Identifiable, Codable, Equatable, Sendable {
    public let id: String, name: String, cost: Int, summary: String, promptRule: String

    public init(id: String, name: String, cost: Int, summary: String, promptRule: String) {
        self.id = id; self.name = name; self.cost = cost; self.summary = summary; self.promptRule = promptRule
    }
}

public struct StoryCharacterBuildLedger: Equatable, Sendable {
    public static let rollCost = 2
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

    public static func rollTraits<G: RandomNumberGenerator>(
        excluding ownedIDs: Set<String>,
        negativeCount: Int,
        ledger: StoryCharacterBuildLedger,
        catalog: [StoryCharacterTrait] = StoryCharacterTraitCatalog.all,
        using generator: inout G
    ) -> TraitRollOffer? {
        let charge = ledger.difficulty == .unlimited ? 0 : StoryCharacterBuildLedger.rollCost
        if let remaining = ledger.remainingPoints, remaining < charge { return nil }
        let allowFlaw = negativeCount < StoryCharacterBuildLedger.maxNegativeTraits
        let pool = catalog.filter { !ownedIDs.contains($0.id) && (allowFlaw || $0.tier != .flaw) }
        guard pool.count >= 3 else { return nil }
        var nonFlaws = pool.filter { $0.tier != .flaw }.shuffled(using: &generator)
        var flaws = pool.filter { $0.tier == .flaw }.shuffled(using: &generator)
        var picks: [StoryCharacterTrait] = []
        if allowFlaw, !flaws.isEmpty, Int.random(in: 0..<5, using: &generator) == 0 {
            picks.append(flaws.removeFirst())
        }
        while picks.count < 3, !nonFlaws.isEmpty {
            picks.append(nonFlaws.removeFirst())
        }
        while picks.count < 3, !flaws.isEmpty {
            picks.append(flaws.removeFirst())
        }
        return .init(candidates: picks.shuffled(using: &generator), chargedTickets: charge)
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
        let available = pool.filter { !ownedIDs.contains($0.id) }.shuffled(using: &generator)
        guard !available.isEmpty else { return nil }
        return .init(candidates: Array(available.prefix(3)), chargedTickets: charge)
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
