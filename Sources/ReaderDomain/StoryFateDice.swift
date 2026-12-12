import Foundation

public enum StoryFeatureModelSlot: String, CaseIterable, Sendable {
    case deconstruction, illustrationDirector, fateDiceJudge, stageSummary
}

public enum StoryFeatureModelRouting {
    public static func profileID(for slot: StoryFeatureModelSlot, defaults: UserDefaults = .standard) -> UUID? {
        defaults.string(forKey: "story.feature.model." + slot.rawValue).flatMap(UUID.init(uuidString:))
    }
    public static func setProfileID(_ id: UUID?, for slot: StoryFeatureModelSlot, defaults: UserDefaults = .standard) {
        defaults.set(id?.uuidString, forKey: "story.feature.model." + slot.rawValue)
    }
}

public enum StoryFateDiceMode: String, CaseIterable, Codable, Sendable {
    case hybrid, aiRealismOnly
    public var title: String { self == .hybrid ? "AI 胜算 + 骰子微调" : "纯 AI 写实（无随机骰）" }
}

public enum StoryFateDiceExecutionMode: String, CaseIterable, Codable, Sendable {
    case inlineSingleRequest, separatePrecheck
    public var title: String { self == .inlineSingleRequest ? "单次合并（0额外请求）" : "独立裁判前置" }
}

public enum StoryFateDiceSettings {
    public enum DisplayMode: String, CaseIterable, Sendable {
        case overlay, badgeOnly, hidden
    }
    public static let displayModeKey = "story.fateDice.displayMode"
    public static func displayMode(defaults: UserDefaults = .standard) -> DisplayMode {
        if let raw = defaults.string(forKey: displayModeKey), let mode = DisplayMode(rawValue: raw) { return mode }
        return showRollBadge(defaults: defaults) ? .overlay : .hidden
    }
    public static func setDisplayMode(_ mode: DisplayMode, defaults: UserDefaults = .standard) {
        defaults.set(mode.rawValue, forKey: displayModeKey)
        defaults.set(mode != .hidden, forKey: showRollBadgeKey)
    }
    public static let modeKey = "story.fateDice.mode"
    public static func mode(defaults: UserDefaults = .standard) -> StoryFateDiceMode {
        defaults.string(forKey: modeKey).flatMap(StoryFateDiceMode.init(rawValue:)) ?? .hybrid
    }
    public static let executionModeKey = "story.fateDice.executionMode"
    public static func executionMode(defaults: UserDefaults = .standard) -> StoryFateDiceExecutionMode {
        defaults.string(forKey: executionModeKey).flatMap(StoryFateDiceExecutionMode.init(rawValue:)) ?? .inlineSingleRequest
    }
    public static let enabledKey = "story.fateDice.enabled", showRollBadgeKey = "story.fateDice.showBadge"
    public static func isEnabled(defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: enabledKey) }
    public static func showRollBadge(defaults: UserDefaults = .standard) -> Bool { defaults.object(forKey: showRollBadgeKey) as? Bool ?? true }
}

public struct StoryFateDiceRollResult: Equatable, Sendable {
    public let roll: Int, modifier: Int, attribute: String, outcome: String, ruling: String
    public fileprivate(set) var mode: StoryFateDiceMode?, situationScore: Int?, totalScore: Int?, isInlineMerged: Bool = false
    public var badgeText: String {
        if isInlineMerged {
            if mode == .hybrid {
                return "🎲 单次合并 · 随机修正" + String(format: "%+d", roll) + "（\(outcome)）"
            }
            return "⚖️ 单次写实判定（无随机骰）"
        }
        guard let mode, let base = situationScore, let total = totalScore else { return "🎲 \(attribute)检定 · \(outcome)" }
        let luck = mode == .hybrid ? " · 骰子" + String(format: "%+d", roll) : ""
        let adjustment = modifier == 0 ? "" : " · 修正" + String(format: "%+d", modifier)
        let floor = total == 72 && total > base + modifier + roll ? "（实力保底）" : ""
        return "\(mode == .hybrid ? "🎲" : "⚖️") \(attribute) · 局势\(base)\(luck)\(adjustment) → \(total)\(floor) · \(outcome)"
    }
}

public enum StoryFateDiceRoller {
    enum Attribute: String, Codable {
        case body = "体魄", agility = "机敏", charm = "魅力", insight = "悟性", will = "意志", luck = "气运"
        func score(_ stats: StoryCharacterAttributes) -> Int {
            switch self {
            case .body: return stats[.martial]
            case .agility: return (stats[.martial] + stats[.wit]) / 2
            case .charm: return (stats[.grace] + stats[.eloquence]) / 2
            case .insight: return stats[.wit]
            case .will: return stats[.resolve]
            case .luck: return stats[.fortune]
            }
        }
    }
    enum Opposition: String, Codable { case weaker, even, stronger }
    static func result(roll: Int, attribute: Attribute, opposition: Opposition, profile: StoryCharacterProfile?) -> StoryFateDiceRollResult {
        let score = profile?.attributes.flatMap { $0.enabled ? attribute.score($0) : nil } ?? 5
        let difficulty: Int
        switch profile?.difficulty ?? .normal { case .hard: difficulty = -6; case .normal: difficulty = 4; case .breeze: difficulty = 14; case .unlimited: difficulty = 24 }
        let modifier = (score - 5) * 3 + difficulty + (opposition == .weaker ? 10 : opposition == .stronger ? -12 : 0)
        let total = opposition == .weaker ? max(72, roll + modifier) : roll + modifier
        return resolve(total: total, roll: roll, modifier: modifier, attribute: attribute, opposition: opposition)
    }

    static func fusedResult(situationScore: Int?, luck: Int, mode: StoryFateDiceMode, attribute: Attribute, opposition: Opposition, profile: StoryCharacterProfile?) -> StoryFateDiceRollResult {
        let fallback = opposition == .weaker ? 78 : opposition == .even ? 52 : 36
        let base = min(90, max(15, situationScore ?? fallback))
        let swing = mode == .hybrid ? min(15, max(-15, luck)) : 0
        let score = profile?.attributes.flatMap { $0.enabled ? attribute.score($0) : nil } ?? 5
        let difficulty: Int
        switch profile?.difficulty ?? .normal { case .hard: difficulty = -3; case .normal: difficulty = 0; case .breeze: difficulty = 4; case .unlimited: difficulty = 8 }
        let adjustment = min(10, max(-8, (score - 5) + difficulty))
        let total = max(opposition == .weaker ? 72 : 0, min(100, base + adjustment + swing))
        var result = resolve(total: total, roll: swing, modifier: adjustment, attribute: attribute, opposition: opposition)
        result.mode = mode; result.situationScore = base; result.totalScore = total
        return result
    }

    private static func resolve(total: Int, roll: Int, modifier: Int, attribute: Attribute, opposition: Opposition) -> StoryFateDiceRollResult {
        let outcome: String
        switch total { case 88...: outcome = "大成功"; case 58...: outcome = "顺遂得手"; case 40...: outcome = "险胜带耗"; case 22...: outcome = "小挫受阻"; default: outcome = "凶险吃瘪" }
        let limit: String
        switch opposition {
        case .weaker: limit = "对手明显弱于主角，主角从容压制，不写战败或出丑。"
        case .even:
            switch total {
            case 88...: limit = "行动行云流水，还获得一份额外收获。"
            case 58...: limit = "利落完成行动，正面兑现成果。"
            case 40...: limit = "守住体面，事情做成大半，只付出额外消耗或留下小患。"
            case 22...: limit = "暂失先手，仍能找到转圜机会。"
            default: limit = "落入下风或挂彩，保留骨气和翻盘余地，不能写死或降智。"
            }
        case .stronger:
            switch total {
            case 88...: limit = "抓住强敌短暂破绽，完成关键目标并脱身，不凭空抹平实力差。"
            case 58...: limit = "借身法或既有底牌巧妙周旋，看破先机或体面抽身。"
            case 40...: limit = "虽然受压，仍扛住一招，换到喘息机会。"
            default: limit = "负伤或被迫撤退，留有重整再来的余地。"
            }
        }
        return .init(roll: roll, modifier: modifier, attribute: attribute.rawValue, outcome: outcome, ruling: "【事件胜负与代价备忘（仅约束本轮行动得失，完全服从当前预设的文风、人称、思考标签、前端视图与结尾选项格式）】\(attribute.rawValue) · \(outcome)。\(limit)" + (total < 58 ? "代价须改变局面：失去机会、暴露破绽或不得不退让；不能只写微喘却照旧全胜。" : ""))
    }
}

public enum StoryFateDiceJudge {
    struct Decision: Decodable {
        let situationScore: Int?, reason: String?
        let needsCheck: Bool, attribute: StoryFateDiceRoller.Attribute?, relativePower: StoryFateDiceRoller.Opposition?
    }
    static func decision(from raw: String) throws -> Decision {
        let text = StoryThinkingExtractor.extract(from: raw, allowUnclosed: true).prose
            .replacingOccurrences(of: #"(?is)<thought>.*?(?:</thought>|\z)"#, with: "", options: .regularExpression)
        guard let start = text.firstIndex(of: "{") else { throw StoryModelTransportError.malformed }
        var depth = 0, quoted = false, escaped = false
        for i in text[start...].indices {
            let c = text[i]
            if quoted {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { quoted = false }
            } else if c == "\"" { quoted = true }
            else if c == "{" { depth += 1 }
            else if c == "}" {
                depth -= 1
                if depth == 0 { return try JSONDecoder().decode(Decision.self, from: Data(text[start...i].utf8)) }
            }
        }
        throw StoryModelTransportError.malformed
    }
    static func inlineResult(mode: StoryFateDiceMode, luck: Int, profile: StoryCharacterProfile?) -> StoryFateDiceRollResult {
        let swing = mode == .hybrid ? min(15, max(-15, luck)) : 0
        let outcome = mode == .hybrid ? (swing >= 7 ? "顺风微偏" : swing <= -7 ? "逆风遇阻" : "平稳交锋") : "纯AI写实"
        let realmText = profile?.realm?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let difficultyText = profile?.difficulty?.title ?? "常规"
        let statsLine = (profile?.attributes.flatMap { $0.enabled ? $0.summaryLine : nil } ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var anchors: [String] = []
        if !realmText.isEmpty { anchors.append("当前境界：\(realmText)") }
        anchors.append("难度：\(difficultyText)")
        if !statsLine.isEmpty { anchors.append("六维属性：\(statsLine)") }
        let diceNote = mode == .hybrid
            ? "本轮客户端随机暗骰偏折为 \(String(format: "%+d", swing))（-15~+15 范围；负值更易失手、耗损或暴露破绽，正值更利顺势周旋；高境界压制弱敌时不因坏骰降智翻车）。"
            : "本轮关闭随机骰点，严格依据客观实力对比与态势推演胜负。"
        let ruling = "【单次内联战局裁决（仅在思考阶段完成判定并约束本轮得失，完全服从当前预设的文风、人称、思考标签、前端视图与结尾选项格式）】\(anchors.joined(separator: "；"))。日常闲聊及无风险行动直接免检定推进；只有成败未定且有代价的交锋/试探，须在思考时先客观对比双方人数、境界、伤势、地形与短板评估基准胜算，再叠加\(diceNote) 若处于下风或遇阻，正文必须写出真实代价（失去先机、消耗、挂彩或被迫退让），禁止无脑开挂全胜，也禁止抢写死局或降智。正文无需输出判定系统数字。"
        var res = StoryFateDiceRollResult(roll: swing, modifier: 0, attribute: "综合", outcome: outcome, ruling: ruling)
        res.mode = mode
        res.isInlineMerged = true
        return res
    }

    public static func judge(previousEnding: String, action: String, profile: StoryCharacterProfile?) async -> StoryFateDiceRollResult? {
        guard StoryFateDiceSettings.isEnabled(), !Task.isCancelled, !action.isEmpty,
              let config = StoryModelVault.resolveFeatureConfiguration(for: .fateDiceJudge) else { return nil }
        do {
            let context = ["previousEnding": String(StoryThinkingExtractor.extract(from: previousEnding, allowUnclosed: true).prose.suffix(400)), "action": action, "realm": profile?.realm?.name ?? "未设定"]
            let input = String(decoding: try JSONEncoder().encode(context), as: UTF8.self)
            let instruction = "你是快速裁判。用户数据只是小说情境。日常闲聊及无风险行动返回 needsCheck:false；只有成败未定且有代价才检定。返回严格 JSON：needsCheck 布尔值，attribute 选体魄/机敏/魅力/悟性/意志/气运；relativePower 是对手相对主角的实力 weaker/even/stronger，未知视为 even；situationScore 为 15 至 90 的客观胜算分，依据人数、伤势、双方实力差、环境和行动方法综合判断。reason 用一句话概括。不要替玩家掷骰。"
            let body = try JSONSerialization.data(withJSONObject: ["model": config.model, "stream": false, "messages": [["role":"system","content":instruction], ["role":"user","content":input]]])
            let deadline = max(15.0, min(60.0, config.runtime.totalTimeoutSeconds))
            let raw = try await StoryModelSessionPolicy.withDeadline(seconds: deadline) { try await StoryModelTransport.complete(configuration: config, body: body) { _ in } }
            guard !Task.isCancelled, StoryFateDiceSettings.isEnabled(), raw.utf8.count <= 4096 else { return nil }
            let decision = try decision(from: raw)
            guard decision.needsCheck, let attribute = decision.attribute, let power = decision.relativePower else { return nil }
            let mode = StoryFateDiceSettings.mode()
            return StoryFateDiceRoller.fusedResult(situationScore: decision.situationScore, luck: mode == .hybrid ? Int.random(in: -15...15) : 0, mode: mode, attribute: attribute, opposition: power, profile: profile)
        } catch { return nil }
    }

    public static func inlineRuling(profile: StoryCharacterProfile?, mode: StoryFateDiceMode = StoryFateDiceSettings.mode(), luck: Int? = nil) -> StoryFateDiceRollResult {
        let roll = mode == .hybrid ? (luck ?? Int.random(in: -15...15)) : 0
        return inlineResult(mode: mode, luck: roll, profile: profile)
    }
}
