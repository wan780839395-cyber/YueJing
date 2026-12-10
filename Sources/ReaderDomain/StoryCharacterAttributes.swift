import Foundation

public enum StoryCharacterAttributeKey: String, CaseIterable, Codable, Sendable {
    case grace, martial, wit, eloquence, resolve, fortune

    public var title: String {
        switch self {
        case .grace: return "风骨"
        case .martial: return "身手"
        case .wit: return "心智"
        case .eloquence: return "口才"
        case .resolve: return "意志"
        case .fortune: return "福缘"
        }
    }

    public var detail: String {
        switch self {
        case .grace: return "容仪气度、初见印象与吸引力"
        case .martial: return "体魄敏捷、实战反应与抗击打"
        case .wit: return "洞察细节、识破伪装与临危推演"
        case .eloquence: return "言辞交涉、套话试探与亲和说服"
        case .resolve: return "抗压韧性、抵御威压诱惑与逆境定力"
        case .fortune: return "误打误撞遇贵人、逢凶化吉与关键机运"
        }
    }

    public func tierLabel(for score: Int) -> String {
        switch score {
        case ...2: return "短板"
        case 3...4: return "略弱"
        case 5: return "寻常"
        case 6...7: return "擅长"
        default: return "卓绝"
        }
    }

    fileprivate var high: String {
        switch self {
        case .grace: return "初次见面的人容易先注意到他的气度，陌生人愿意多听两句；但这不保证对方的立场。"
        case .martial: return "遇到近身冲突时反应利落，能抢到先手或全身而退；仍受伤势、人数与地形限制。"
        case .wit: return "常能先一步发现细节矛盾和伪装，会在危机里快速推演；信息不足时同样会判断失误。"
        case .eloquence: return "擅长措辞、套话与安抚，谈判容易得到回应；谎言一旦与证据冲突仍会被识破。"
        case .resolve: return "面对威压、诱惑与长期消耗时有定力，不会轻易改口；这也可能让他固执。"
        case .fortune: return "偶尔会在关键时刻遇到可用的人或转机；运气只提供机会，不抹去代价。"
        }
    }

    fileprivate var low: String {
        switch self {
        case .grace: return "给人的第一印象平淡或不易亲近，旁人不会自动给予额外信任。"
        case .martial: return "正面冲突吃亏明显，受伤和体力消耗应真实体现，不能写成轻松压制。"
        case .wit: return "容易漏掉细节或被表象带偏，需要旁人提醒或事后才发现破绽。"
        case .eloquence: return "表达直白或笨拙，说服和试探不会自然成功，容易让场面僵住。"
        case .resolve: return "遭遇施压或诱惑时容易动摇，需要外力支撑才能坚持立场。"
        case .fortune: return "机缘稀薄，不宜让关键帮助或好运无故出现，成败多靠自身准备。"
        }
    }
}

/// A fixed-budget character sheet. It supplies soft narrative constraints, not a dice or success engine.
public struct StoryCharacterAttributes: Codable, Equatable, Sendable {
    public static let totalBudget = 30
    public static let minScore = 1
    public static let maxScore = 10

    public var enabled: Bool
    private var scores: [String: Int]

    public init(enabled: Bool = true) {
        self.enabled = enabled
        scores = Dictionary(uniqueKeysWithValues: StoryCharacterAttributeKey.allCases.map { ($0.rawValue, 5) })
    }

    private init(_ values: [Int]) {
        enabled = true
        scores = Dictionary(uniqueKeysWithValues: zip(StoryCharacterAttributeKey.allCases, values).map { ($0.rawValue, $1) })
    }

    init(uniform value: Int) {
        self.init(Array(repeating: value, count: StoryCharacterAttributeKey.allCases.count))
    }

    init(scores values: [Int]) {
        self.init(values)
    }

    public static var balanced: Self { .init() }

    public static let presets: [(name: String, attributes: StoryCharacterAttributes)] = [
        ("均衡", .init([5, 5, 5, 5, 5, 5])),
        ("清冷剑骨", .init([7, 8, 5, 2, 6, 2])),
        ("玲珑谋士", .init([4, 2, 9, 8, 4, 3])),
        ("孤勇铁骨", .init([3, 8, 4, 2, 9, 4])),
        ("红尘游侠", .init([5, 7, 4, 5, 3, 6]))
    ]

    public static func random<G: RandomNumberGenerator>(totalBudget: Int = totalBudget, using generator: inout G) -> Self {
        let keysCount = StoryCharacterAttributeKey.allCases.count
        let clamped = min(keysCount * maxScore, max(keysCount * minScore, totalBudget))
        var values = Array(repeating: minScore, count: keysCount)
        var remaining = clamped - values.reduce(0, +)
        while remaining > 0 {
            let index = Int.random(in: values.indices, using: &generator)
            if values[index] < maxScore { values[index] += 1; remaining -= 1 }
        }
        return .init(values)
    }

    public static func random(totalBudget: Int = totalBudget) -> Self {
        var generator = SystemRandomNumberGenerator()
        return random(totalBudget: totalBudget, using: &generator)
    }

    public subscript(key: StoryCharacterAttributeKey) -> Int {
        get { scores[key.rawValue] ?? 5 }
        set { scores[key.rawValue] = newValue }
    }

    public var totalAllocated: Int { StoryCharacterAttributeKey.allCases.reduce(0) { $0 + self[$1] } }
    public var remainingPoints: Int { Self.totalBudget - totalAllocated }
    public var isBalanced: Bool {
        remainingPoints == 0 && StoryCharacterAttributeKey.allCases.allSatisfy { (Self.minScore...Self.maxScore).contains(self[$0]) }
    }

    /// An increase needs unspent points from `budgetRemaining` (nil = unlimited); either direction must stay inside 1...10.
    public func adjusted(_ key: StoryCharacterAttributeKey, by delta: Int, budgetRemaining: Int?) -> Self {
        let next = self[key] + delta
        guard (Self.minScore...Self.maxScore).contains(next) else { return self }
        if delta > 0, let budgetRemaining {
            guard delta <= budgetRemaining else { return self }
        }
        var copy = self
        copy[key] = next
        return copy
    }

    public func adjusted(_ key: StoryCharacterAttributeKey, by delta: Int) -> Self {
        adjusted(key, by: delta, budgetRemaining: remainingPoints)
    }

    public var narrativeAnchorLines: [String] {
        let keys = StoryCharacterAttributeKey.allCases
        if keys.allSatisfy({ self[$0] == 5 }) {
            return ["全项 5/10·寻常：按普通人水准随剧情常理发展，不加额外光环也不无故短板。"]
        }
        var lines: [String] = []
        var hasAverage = false
        for key in keys {
            let score = self[key]
            switch score {
            case ...2:
                lines.append("\(key.title) \(score)/10·\(key.tierLabel(for: score))（吃亏明显）：" + key.low)
            case 3...4:
                lines.append("\(key.title) \(score)/10·\(key.tierLabel(for: score))：日常勉强应付，遇行家或高压易露怯吃力。")
            case 5:
                hasAverage = true
            case 6...7:
                lines.append("\(key.title) \(score)/10·\(key.tierLabel(for: score))：高于常人，细节更稳但非碾压。")
            default:
                let note = score >= 9 ? "（尤甚）" : ""
                lines.append("\(key.title) \(score)/10·\(key.tierLabel(for: score))\(note)：" + key.high)
            }
        }
        if hasAverage { lines.append("其余寻常项（5/10）：按普通人水准随剧情常理发展。") }
        if let strong = keys.max(by: { self[$0] < self[$1] }),
           let weak = keys.min(by: { self[$0] < self[$1] }),
           self[strong] > self[weak] {
            lines.append("相对倾向：相比「\(weak.title)」，更习惯倚重「\(strong.title)」破局，遇前者考验时易谨慎避让或吃亏。")
        }
        return lines
    }

    var summaryLine: String {
        StoryCharacterAttributeKey.allCases.map { "\($0.title)\(self[$0])" }.joined(separator: "、")
    }
}
