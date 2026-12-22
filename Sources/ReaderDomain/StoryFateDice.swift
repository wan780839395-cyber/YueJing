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
    public var title: String { self == .hybrid ? "合理性 + 因果变数" : "纯 AI 写实（无随机）" }
}

public enum StoryFateDiceExecutionMode: String, CaseIterable, Codable, Sendable {
    case inlineSingleRequest, separatePrecheck
    public var title: String { self == .inlineSingleRequest ? "单次合并（0额外请求）" : "独立裁判前置" }
}

/// Controls how often non-trivial, contested turns tilt toward complications or silver linings.
public enum StoryFateIntensity: String, CaseIterable, Codable, Sendable {
    case restrained, balanced, turbulent
    public var title: String {
        switch self {
        case .restrained: return "克制写实"
        case .balanced: return "跌宕奇遇"
        case .turbulent: return "风云莫测"
        }
    }
    public var detail: String {
        switch self {
        case .restrained: return "多数回合顺势推进，仅在明显风险或连顺偏久时温和起波澜。"
        case .balanced: return "推荐：有来有回，防无脑连顺也防连崩，偶有稀缺奇遇入口。"
        case .turbulent: return "博弈与暗流更紧凑，但仍严守场景与角色实力合理性。"
        }
    }
}

/// Two-dimensional causal outcome (outcome x side-effect) designed for any genre/worldview.
public enum StoryFateQuadrant: String, CaseIterable, Codable, Sendable {
    case calm, smooth, gainWithCost, lossWithGain, setback

    public var title: String {
        switch self {
        case .calm: return "平静推进"
        case .smooth: return "顺遂如愿"
        case .gainWithCost: return "得中有患"
        case .lossWithGain: return "失中得机"
        case .setback: return "受阻带耗"
        }
    }

    public var symbol: String {
        switch self {
        case .calm: return "☁️"
        case .smooth: return "✨"
        case .gainWithCost: return "⚡"
        case .lossWithGain: return "🌿"
        case .setback: return "🌊"
        }
    }

    public var narrativeGuidance: String {
        switch self {
        case .calm:
            return "顺应当前场景与人物常理自然推进，不强行制造波折。"
        case .smooth:
            return "正面办成眼前目标，展现主角的筹备、能力或临场判断，但不无故夸大实力。"
        case .gainWithCost:
            return "眼前所求达成，但顺带引出合乎世界逻辑的后置涟漪（暴露线索、惊动某方注意、消耗筹码或欠下人情），波折可自然落在主角短板或高调行为的余波上。"
        case .lossWithGain:
            return "正面意图受阻或被打断，却在当前场景已有细节里阴差阳错收获贴地气的小转机（摸清对手习惯、听出话里破绽、赢得旁人留意或避开暗坑）；只落合乎常理的小收获，绝不凭空掉神兵宝物。"
        case .setback:
            return "确实付出可见代价（失了先手、受小伤、消耗资源或被迫退让），让局面产生真实压力与转折，但保留翻盘余地，绝不写死或降智。"
        }
    }
}

/// Lightweight per-branch elastic momentum state (no fixed cycles, no mechanical patterns).
public struct StoryFateBranchState: Codable, Equatable, Sendable {
    public var smoothStreak: Int
    public var setbackStreak: Int
    public var turnsSinceWonder: Int
    public var nextWonderThreshold: Int

    public init(smoothStreak: Int = 0, setbackStreak: Int = 0, turnsSinceWonder: Int = 0, nextWonderThreshold: Int = 11) {
        self.smoothStreak = max(0, smoothStreak)
        self.setbackStreak = max(0, setbackStreak)
        self.turnsSinceWonder = max(0, turnsSinceWonder)
        self.nextWonderThreshold = max(8, min(16, nextWonderThreshold))
    }
}

public enum StoryFateMomentumStore {
    private static let keyPrefix = "story.fateMomentum.v1."
    private static let lock = NSLock()

    private static func key(for sessionID: UUID) -> String { keyPrefix + sessionID.uuidString }

    public static func load(sessionID: UUID, defaults: UserDefaults = .standard) -> StoryFateBranchState {
        lock.withLock {
            guard let data = defaults.data(forKey: key(for: sessionID)),
                  let state = try? JSONDecoder().decode(StoryFateBranchState.self, from: data) else {
                let threshold = Int.random(in: 8...16)
                return StoryFateBranchState(nextWonderThreshold: threshold)
            }
            return state
        }
    }

    public static func save(_ state: StoryFateBranchState, sessionID: UUID, defaults: UserDefaults = .standard) {
        lock.withLock {
            if let data = try? JSONEncoder().encode(state) {
                defaults.set(data, forKey: key(for: sessionID))
            }
        }
    }

    public static func clear(sessionID: UUID, defaults: UserDefaults = .standard) {
        lock.withLock { defaults.removeObject(forKey: key(for: sessionID)) }
    }

    /// Advance branch momentum only after a turn actually commits.
    /// Trivial/calm turns never build up "smoothStreak" (drinking tea is not a winning streak).
    @discardableResult
    public static func recordTurn(
        sessionID: UUID,
        quadrant: StoryFateQuadrant,
        wonderTriggered: Bool = false,
        nextThreshold: Int? = nil,
        defaults: UserDefaults = .standard
    ) -> StoryFateBranchState {
        var state = load(sessionID: sessionID, defaults: defaults)
        if wonderTriggered {
            state.turnsSinceWonder = 0
            state.nextWonderThreshold = max(8, min(16, nextThreshold ?? Int.random(in: 8...16)))
        } else {
            state.turnsSinceWonder += 1
        }
        switch quadrant {
        case .calm:
            // Routine/trivial turns never inflate winning streak or setback streak.
            break
        case .smooth:
            state.smoothStreak = min(8, state.smoothStreak + 1)
            state.setbackStreak = 0
        case .gainWithCost:
            // Soft release of winning-streak pressure without resetting everything rigidly.
            state.smoothStreak = max(0, state.smoothStreak - 1)
            state.setbackStreak = 0
        case .lossWithGain:
            state.smoothStreak = 0
            state.setbackStreak = 0
        case .setback:
            state.smoothStreak = 0
            state.setbackStreak = min(4, state.setbackStreak + 1)
        }
        save(state, sessionID: sessionID, defaults: defaults)
        return state
    }
}

/// Elastic probability engine that prevents monotonous winning streaks AND consecutive frustration
/// without ever following a predictable fixed cycle.
public enum StoryFateMomentumEngine {
    public struct Weights: Equatable, Sendable {
        public let smooth: Double
        public let gainWithCost: Double
        public let lossWithGain: Double
        public let setback: Double
    }

    public static func weights(
        state: StoryFateBranchState,
        fortune: Int,
        difficulty: StoryCharacterDifficulty?,
        intensity: StoryFateIntensity
    ) -> Weights {
        // Base probabilities before elastic nudging (no fixed period).
        var smooth: Double
        var gainWithCost: Double
        var lossWithGain: Double
        var setback: Double
        switch intensity {
        case .restrained:
            smooth = 0.50; gainWithCost = 0.20; lossWithGain = 0.16; setback = 0.14
        case .balanced:
            smooth = 0.36; gainWithCost = 0.25; lossWithGain = 0.21; setback = 0.18
        case .turbulent:
            smooth = 0.26; gainWithCost = 0.30; lossWithGain = 0.23; setback = 0.21
        }

        // Difficulty gently shifts baseline without breaking rationality.
        switch difficulty ?? .normal {
        case .hard:
            smooth -= 0.06; gainWithCost += 0.03; setback += 0.05; lossWithGain -= 0.02
        case .normal:
            break
        case .breeze:
            smooth += 0.06; lossWithGain += 0.04; setback -= 0.07; gainWithCost -= 0.03
        case .unlimited:
            smooth += 0.12; lossWithGain += 0.04; setback -= 0.10; gainWithCost -= 0.06
        }

        // Fortune (1..10, neutral 5) directly drives the second axis (silver lining vs hidden cost).
        let fortuneDelta = Double(max(1, min(10, fortune)) - 5) // -4 .. +5
        lossWithGain += fortuneDelta * 0.028
        gainWithCost -= fortuneDelta * 0.018
        setback -= fortuneDelta * 0.010

        // Elastic rubber band for winning streaks: gradually nudges complication odds upward
        // without creating a hard "turn 4 always fails" pattern.
        if state.smoothStreak > 0 {
            let drift = min(0.28, Double(state.smoothStreak) * 0.075)
            smooth -= drift
            gainWithCost += drift * 0.52
            lossWithGain += drift * 0.24
            setback += drift * 0.24
        }

        // Elastic protection against consecutive frustration: never force 3+ pure setbacks in a row.
        if state.setbackStreak >= 2 {
            let relief = max(0, setback - 0.04)
            setback = 0.04
            smooth += relief * 0.55
            lossWithGain += relief * 0.45
        } else if state.setbackStreak == 1 {
            // Keep real tension on the second turn, only gently easing pure setback.
            let ease = min(0.05, setback * 0.25)
            setback -= ease
            lossWithGain += ease * 0.65
            smooth += ease * 0.35
        }

        let s = max(0.05, smooth)
        let gc = max(0.05, gainWithCost)
        let lg = max(0.05, lossWithGain)
        let sb = max(0.03, setback)
        let total = s + gc + lg + sb
        return Weights(smooth: s / total, gainWithCost: gc / total, lossWithGain: lg / total, setback: sb / total)
    }

    public static func rollQuadrant(
        state: StoryFateBranchState,
        fortune: Int,
        difficulty: StoryCharacterDifficulty?,
        intensity: StoryFateIntensity,
        unit: Double = Double.random(in: 0..<1)
    ) -> StoryFateQuadrant {
        let w = weights(state: state, fortune: fortune, difficulty: difficulty, intensity: intensity)
        let u = max(0.0, min(0.999999, unit))
        if u < w.smooth { return .smooth }
        if u < w.smooth + w.gainWithCost { return .gainWithCost }
        if u < w.smooth + w.gainWithCost + w.lossWithGain { return .lossWithGain }
        return .setback
    }

    /// Rare wonder window is completely decoupled from setbacks (no farming wonders by losing).
    /// Requires a randomized long cooldown (8..16 turns) plus a fortune-weighted probability roll.
    public static func shouldOfferWonderWindow(
        state: StoryFateBranchState,
        fortune: Int,
        intensity: StoryFateIntensity,
        unit: Double = Double.random(in: 0..<1)
    ) -> Bool {
        guard state.turnsSinceWonder >= state.nextWonderThreshold else { return false }
        let base: Double = switch intensity {
        case .restrained: 0.14
        case .balanced: 0.22
        case .turbulent: 0.30
        }
        let fortuneBonus = Double(max(1, min(10, fortune)) - 5) * 0.025
        let overdueBonus = Double(min(6, state.turnsSinceWonder - state.nextWonderThreshold)) * 0.03
        let chance = max(0.05, min(0.60, base + fortuneBonus + overdueBonus))
        return max(0.0, min(0.999999, unit)) < chance
    }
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
    public static let intensityKey = "story.fateDice.intensity"
    public static func intensity(defaults: UserDefaults = .standard) -> StoryFateIntensity {
        defaults.string(forKey: intensityKey).flatMap(StoryFateIntensity.init(rawValue:)) ?? .balanced
    }
    public static func setIntensity(_ value: StoryFateIntensity, defaults: UserDefaults = .standard) {
        defaults.set(value.rawValue, forKey: intensityKey)
    }
    public static let enabledKey = "story.fateDice.enabled", showRollBadgeKey = "story.fateDice.showBadge"
    public static func isEnabled(defaults: UserDefaults = .standard) -> Bool { defaults.bool(forKey: enabledKey) }
    public static func showRollBadge(defaults: UserDefaults = .standard) -> Bool { defaults.object(forKey: showRollBadgeKey) as? Bool ?? true }
}

public struct StoryFateDiceRollResult: Equatable, Sendable {
    public let roll: Int, modifier: Int, attribute: String, outcome: String, ruling: String
    public fileprivate(set) var mode: StoryFateDiceMode?, situationScore: Int?, totalScore: Int?, isInlineMerged: Bool = false
    public var quadrant: StoryFateQuadrant? = nil
    public var wonderOffered: Bool = false
    public var reason: String? = nil

    public init(roll: Int, modifier: Int, attribute: String, outcome: String, ruling: String,
                mode: StoryFateDiceMode? = nil, situationScore: Int? = nil, totalScore: Int? = nil,
                isInlineMerged: Bool = false, quadrant: StoryFateQuadrant? = nil,
                wonderOffered: Bool = false, reason: String? = nil) {
        self.roll = roll
        self.modifier = modifier
        self.attribute = attribute
        self.outcome = outcome
        self.ruling = ruling
        self.mode = mode
        self.situationScore = situationScore
        self.totalScore = totalScore
        self.isInlineMerged = isInlineMerged
        self.quadrant = quadrant
        self.wonderOffered = wonderOffered
        self.reason = reason
    }

    public var badgeText: String {
        if isInlineMerged {
            if mode == .hybrid {
                return "🎲 单次合并 · 随机修正" + String(format: "%+d", roll) + "（\(outcome)）"
            }
            return "⚖️ 单次写实判定（无随机骰）"
        }
        if let quadrant {
            let wonderTag = wonderOffered ? " · 稀缺机缘" : ""
            if let mode, let base = situationScore, let total = totalScore {
                let luck = mode == .hybrid ? " · 偏折" + String(format: "%+d", roll) : ""
                let adjustment = modifier == 0 ? "" : " · 修正" + String(format: "%+d", modifier)
                return "\(quadrant.symbol) \(quadrant.title) · \(attribute)（局势\(base)\(luck)\(adjustment) → \(total)）\(wonderTag)"
            }
            return "\(quadrant.symbol) \(quadrant.title) · \(attribute)\(wonderTag)"
        }
        guard let mode, let base = situationScore, let total = totalScore else { return "🎲 \(attribute)检定 · \(outcome)" }
        let luck = mode == .hybrid ? " · 骰子" + String(format: "%+d", roll) : ""
        let adjustment = modifier == 0 ? "" : " · 修正" + String(format: "%+d", modifier)
        let floor = total == 72 && total > base + modifier + roll ? "（实力保底）" : ""
        return "\(mode == .hybrid ? "🎲" : "⚖️") \(attribute) · 局势\(base)\(luck)\(adjustment) → \(total)\(floor) · \(outcome)"
    }
}

public enum StoryFateDiceJudgeOutcome: Equatable, Sendable {
    case ruled(StoryFateDiceRollResult)
    case skippedTrivial(reason: String?)
    case failed(String)
}

public enum StoryFateDiceRoller {
    enum Attribute: String, Codable {
        case body = "体魄", agility = "机敏", charm = "魅力", insight = "悟性", will = "意志", luck = "气运"
        case grace = "风骨", martial = "身手", wit = "心智", eloquence = "口才", fortune = "福缘"

        init?(flexible raw: String) {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let exact = Attribute(rawValue: trimmed) { self = exact; return }
            switch trimmed.lowercased() {
            case "grace", "风骨", "魅力", "容仪": self = .grace
            case "martial", "身手", "体魄", "武艺": self = .martial
            case "wit", "心智", "悟性", "洞察", "机敏": self = .wit
            case "eloquence", "口才", "交涉": self = .eloquence
            case "resolve", "意志", "定力": self = .will
            case "fortune", "福缘", "气运", "运气": self = .fortune
            default: return nil
            }
        }

        func score(_ stats: StoryCharacterAttributes) -> Int {
            switch self {
            case .body, .martial: return stats[.martial]
            case .agility: return (stats[.martial] + stats[.wit]) / 2
            case .charm: return (stats[.grace] + stats[.eloquence]) / 2
            case .grace: return stats[.grace]
            case .insight, .wit: return stats[.wit]
            case .eloquence: return stats[.eloquence]
            case .will: return stats[.resolve]
            case .luck, .fortune: return stats[.fortune]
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
        let situationScore: Int?
        let reason: String?
        let needsCheck: Bool
        let attribute: StoryFateDiceRoller.Attribute?
        let relativePower: StoryFateDiceRoller.Opposition?
        let tier: String?
        let quadrant: StoryFateQuadrant?
        let wonderFit: Bool?

        private enum CodingKeys: String, CodingKey {
            case situationScore, reason, needsCheck, attribute, relativePower, tier, quadrant, wonderFit
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            situationScore = try c.decodeIfPresent(Int.self, forKey: .situationScore)
            reason = try c.decodeIfPresent(String.self, forKey: .reason)
            tier = try c.decodeIfPresent(String.self, forKey: .tier)
            if let explicit = try c.decodeIfPresent(Bool.self, forKey: .needsCheck) {
                needsCheck = explicit
            } else {
                needsCheck = tier?.lowercased() == "contested"
            }
            if let attrRaw = try c.decodeIfPresent(String.self, forKey: .attribute) {
                attribute = StoryFateDiceRoller.Attribute(flexible: attrRaw)
            } else {
                attribute = nil
            }
            relativePower = try c.decodeIfPresent(StoryFateDiceRoller.Opposition.self, forKey: .relativePower)
            if let qRaw = try c.decodeIfPresent(String.self, forKey: .quadrant) {
                quadrant = StoryFateQuadrant(rawValue: qRaw)
            } else {
                quadrant = nil
            }
            wonderFit = try c.decodeIfPresent(Bool.self, forKey: .wonderFit)
        }
    }

    /// Strip thinking blocks, preset summary/comment trailers, and inline image tags so the
    /// arbiter always reads the real narrative ending instead of metadata footers.
    public static func cleanStoryEnding(from raw: String, maxChars: Int = 600) -> String {
        var text = StoryThinkingExtractor.extract(from: raw, allowUnclosed: true).prose
        let blockPatterns = [
            #"(?is)<think(?:_[a-z0-9]+)?\b[^>]*>.*?(?:</think(?:_[a-z0-9]+)?>|\z)"#,
            #"(?is)<thought\b[^>]*>.*?(?:</thought>|\z)"#,
            #"(?is)<summary\b[^>]*>.*?(?:</summary>|\z)"#,
            #"(?is)<comment\b[^>]*>.*?(?:</comment>|\z)"#,
            #"(?is)<status\b[^>]*>.*?(?:</status>|\z)"#,
            #"(?is)<options?\b[^>]*>.*?(?:</options?>|\z)"#,
            #"(?is)<script\b[^>]*>.*?(?:</script>|\z)"#,
            #"(?is)<style\b[^>]*>.*?(?:</style>|\z)"#
        ]
        for pattern in blockPatterns {
            text = text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        text = StoryImageTagParser.removingPrompts(from: text)
        // Strip remaining bare container tags like <game>, </game>, <content>, </content> while preserving prose inside.
        text = text.replacingOccurrences(of: #"</?[a-zA-Z][a-zA-Z0-9_-]*(?:\s[^>]*)?>"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.count > maxChars else { return text }
        return String(text.suffix(maxChars))
    }

    static func decision(from raw: String) throws -> Decision {
        let text = StoryThinkingExtractor.extract(from: raw, allowUnclosed: true).prose
            .replacingOccurrences(of: #"(?is)<thought>.*?(?:</thought>|\z)"#, with: "", options: .regularExpression)
        guard let sanitized = StoryModelJSONSanitizer.sanitizedContainer(from: text, open: "{", close: "}") else {
            throw StoryModelTransportError.malformed
        }
        return try JSONDecoder().decode(Decision.self, from: Data(sanitized.utf8))
    }

    static func inlineResult(
        mode: StoryFateDiceMode,
        luck: Int,
        profile: StoryCharacterProfile?,
        quadrant: StoryFateQuadrant? = nil,
        wonderOffered: Bool = false
    ) -> StoryFateDiceRollResult {
        let swing = mode == .hybrid ? min(15, max(-15, luck)) : 0
        let outcome = mode == .hybrid ? (swing >= 7 ? "顺风微偏" : swing <= -7 ? "逆风遇阻" : "平稳交锋") : "纯AI写实"
        let realmText = profile?.realm?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let difficultyText = profile?.difficulty?.title ?? "常规"
        let statsLine = (profile?.attributes.flatMap { $0.enabled ? $0.summaryLine : nil } ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let worldGenre = profile?.worldGenre.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var anchors: [String] = []
        if !worldGenre.isEmpty { anchors.append("世界观：\(worldGenre)") }
        if !realmText.isEmpty { anchors.append("当前实力定位：\(realmText)") }
        anchors.append("难度：\(difficultyText)")
        if !statsLine.isEmpty { anchors.append("六维属性：\(statsLine)") }
        let diceNote = mode == .hybrid
            ? "本轮因果偏折参考为 \(String(format: "%+d", swing))（-15~+15 范围）；"
            : "本轮关闭随机骰点，严格依据客观态势与角色能力推演；"
        let quadrantNote: String
        if mode == .hybrid, let quadrant, quadrant != .calm {
            quadrantNote = "在确有合理空间的前提下，本轮因果倾向偏向【\(quadrant.title)】：\(quadrant.narrativeGuidance)"
        } else {
            quadrantNote = "在确有合理空间的前提下，顺应实力对比与局势自然落笔成败与代价。"
        }
        let wonderNote = wonderOffered
            ? "【稀缺机缘窗口（可选）】仅当当前场景天然具备探索、陌生区域或风波变局的合理土壤时，才可结合主角福缘自然浮现一条带选择或考验的稀缺机缘线索；若此刻只是熟人日常或安全区，直接略过、绝不硬插。"
            : ""
        let ruling = """
        【单次内联战局裁决（仅在思考阶段完成判定并约束本轮得失，完全服从当前预设的文风、人称、思考标签、前端视图与结尾选项格式）】\(anchors.joined(separator: "；"))。
        1) 合理性总审（最高优先级）：先对照当前场景、双方实力差、主角六维属性、已定特质（含短板）与当前随身物判断——若本轮属于日常闲谈、举手之劳或己方绝对优势碾压，直接按常理干脆完成并忽略下方变数倾向，绝不无端生事或强行降智吃瘪；若主角特质或随身物正好克制风险，优先自然生效。
        2) 因果微调（仅在确有悬念、阻力、短板暴露或高调外溢时启用）：\(diceNote)\(quadrantNote) 落笔转机、破绽或隐患时可自然呼应主角的六维长短板、已有特质或当前随身物，若与当下情境无关则不必提及，严禁硬凑，也禁止写死局或降智。正文严禁露出任何系统词或点数。\(wonderNote.isEmpty ? "" : "\n3) " + wonderNote)
        """
        var res = StoryFateDiceRollResult(roll: swing, modifier: 0, attribute: "综合", outcome: outcome, ruling: ruling)
        res.mode = mode
        res.isInlineMerged = true
        res.quadrant = quadrant
        res.wonderOffered = wonderOffered
        return res
    }

    /// Build a rational, non-coercive inline ruling using per-branch elastic momentum (0 extra requests).
    public static func inlineRuling(
        profile: StoryCharacterProfile?,
        mode: StoryFateDiceMode = StoryFateDiceSettings.mode(),
        luck: Int? = nil,
        sessionID: UUID? = nil,
        intensity: StoryFateIntensity? = nil,
        defaults: UserDefaults = .standard
    ) -> StoryFateDiceRollResult {
        let fortune = profile?.attributes.flatMap { $0.enabled ? $0[.fortune] : nil } ?? 5
        let effectiveIntensity = intensity ?? StoryFateDiceSettings.intensity(defaults: defaults)
        let state = sessionID.map { StoryFateMomentumStore.load(sessionID: $0, defaults: defaults) } ?? StoryFateBranchState()
        let rolledQuadrant: StoryFateQuadrant? = mode == .hybrid
            ? StoryFateMomentumEngine.rollQuadrant(state: state, fortune: fortune, difficulty: profile?.difficulty, intensity: effectiveIntensity)
            : nil
        let offerWonder = mode == .hybrid && StoryFateMomentumEngine.shouldOfferWonderWindow(
            state: state, fortune: fortune, intensity: effectiveIntensity
        )
        let roll: Int
        if let luck {
            roll = mode == .hybrid ? luck : 0
        } else if mode == .hybrid {
            switch rolledQuadrant {
            case .smooth: roll = Int.random(in: 3...15)
            case .gainWithCost: roll = Int.random(in: 0...10)
            case .lossWithGain: roll = Int.random(in: -10...2)
            case .setback: roll = Int.random(in: -15 ... -4)
            case .calm, .none: roll = Int.random(in: -15...15)
            }
        } else {
            roll = 0
        }
        return inlineResult(mode: mode, luck: roll, profile: profile, quadrant: rolledQuadrant, wonderOffered: offerWonder)
    }

    /// Legacy convenience wrapper returning `StoryFateDiceRollResult?`.
    public static func judge(previousEnding: String, action: String, profile: StoryCharacterProfile?) async -> StoryFateDiceRollResult? {
        switch await evaluate(previousEnding: previousEnding, action: action, profile: profile) {
        case .ruled(let result): return result
        case .skippedTrivial, .failed: return nil
        }
    }

    /// Upgraded independent arbiter: strips preset footers, receives full character stats/traits/keepsakes
    /// and branch elastic momentum, applies the three-step rationality funnel, and surfaces errors cleanly
    /// instead of swallowing them silently.
    public static func evaluate(
        previousEnding: String,
        action: String,
        profile: StoryCharacterProfile?,
        sessionID: UUID? = nil,
        keyItems: [String] = [],
        defaults: UserDefaults = .standard
    ) async -> StoryFateDiceJudgeOutcome {
        guard StoryFateDiceSettings.isEnabled(defaults: defaults), !Task.isCancelled, !action.isEmpty else {
            return .skippedTrivial(reason: nil)
        }
        guard let config = StoryModelVault.resolveFeatureConfiguration(for: .fateDiceJudge) else {
            return .failed("未配置独立裁判模型（请在设置 → 模型配置中指定）")
        }
        let cleanEnding = cleanStoryEnding(from: previousEnding, maxChars: 600)
        let fortune = profile?.attributes.flatMap { $0.enabled ? $0[.fortune] : nil } ?? 5
        let effectiveIntensity = StoryFateDiceSettings.intensity(defaults: defaults)
        let state = sessionID.map { StoryFateMomentumStore.load(sessionID: $0, defaults: defaults) } ?? StoryFateBranchState()
        let mode = StoryFateDiceSettings.mode(defaults: defaults)
        let suggestedQuadrant = StoryFateMomentumEngine.rollQuadrant(
            state: state, fortune: fortune, difficulty: profile?.difficulty, intensity: effectiveIntensity
        )
        let wonderWindowOpen = mode == .hybrid && StoryFateMomentumEngine.shouldOfferWonderWindow(
            state: state, fortune: fortune, intensity: effectiveIntensity
        )

        var payload: [String: Any] = [
            "previousEnding": cleanEnding,
            "action": action,
            "realm": profile?.realm?.name ?? "未设定",
            "worldGenre": profile?.worldGenre.isEmpty == false ? (profile?.worldGenre ?? "") : "通用叙事",
            "difficulty": profile?.difficulty?.title ?? "常规",
            "wonderWindowOpen": wonderWindowOpen
        ]
        if let attrs = profile?.attributes, attrs.enabled {
            payload["attributes"] = attrs.summaryLine
        }
        let traitSummaries = ((profile?.pickedTraits ?? []) + (profile?.rolledTraits ?? []))
            .map { "\($0.name)（\($0.tier.title)）：\($0.summary)" }
        if !traitSummaries.isEmpty { payload["traits"] = traitSummaries }
        let keepsakes = ((profile?.pickedKeepsakes ?? []) + (profile?.rolledKeepsakes ?? []))
            .map { "\($0.name)：\($0.description)" }
        let combinedItems = keepsakes + keyItems.filter { item in !keepsakes.contains(where: { $0.contains(item) }) }
        if !combinedItems.isEmpty { payload["items"] = combinedItems }

        let instruction = """
        你是跨世界观叙事合理性裁判。用户数据只是小说情境。
        第一步（合理性总审，最高优先级）：先对照当前剧情、双方实力、主角六维（风骨/身手/心智/口才/意志/福缘）、特质（含短板）与随身物判断：
        - 若行动属于日常闲谈、举手之劳或己方绝对优势碾压（100% 易如反掌），返回 tier:"trivial" 且 needsCheck:false，绝不无端找茬；
        - 只有存在真实悬念、博弈、阻力、短板暴露或高调引动外界风波时，才返回 tier:"contested" 且 needsCheck:true。
        返回严格 JSON：
        - tier: "trivial" 或 "contested"
        - needsCheck: 布尔值（contested 为 true，trivial 为 false）
        - attribute: 选 风骨/身手/心智/口才/意志/福缘
        - relativePower: 对手相对主角实力 weaker/even/stronger，未知视为 even
        - situationScore: 15 至 90 的客观胜算分（综合实力差、人数、伤势、地形、特质与随身物）
        - wonderFit: 仅当输入 wonderWindowOpen 为 true 且当前场景天然具备探索/未知/风波土壤（非安全区熟人日常）时为 true，否则 false
        - reason: 用一句话客观概括理由。不要替玩家掷骰。
        """
        do {
            let input = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
            let body = try JSONSerialization.data(withJSONObject: [
                "model": config.model,
                "stream": false,
                "messages": [
                    ["role": "system", "content": instruction],
                    ["role": "user", "content": input]
                ]
            ])
            let deadline = max(15.0, min(60.0, config.runtime.totalTimeoutSeconds))
            let raw = try await StoryModelTransport.complete(
                configuration: config,
                body: body,
                perAttemptTimeoutSeconds: deadline
            ) { _ in }
            guard !Task.isCancelled, StoryFateDiceSettings.isEnabled(defaults: defaults) else {
                return .skippedTrivial(reason: nil)
            }
            let decision = try decision(from: raw)
            if decision.tier?.lowercased() == "trivial" || !decision.needsCheck {
                return .skippedTrivial(reason: decision.reason)
            }
            let attribute = decision.attribute ?? .wit
            let power = decision.relativePower ?? .even
            let luck = mode == .hybrid ? Int.random(in: -15...15) : 0
            var fused = StoryFateDiceRoller.fusedResult(
                situationScore: decision.situationScore, luck: luck, mode: mode,
                attribute: attribute, opposition: power, profile: profile
            )
            // Respect rationality floor: weaker opposition never forces a humiliating setback.
            let quadrant: StoryFateQuadrant
            if power == .weaker {
                quadrant = (mode == .hybrid && suggestedQuadrant == .gainWithCost) ? .gainWithCost : .smooth
            } else if mode == .aiRealismOnly {
                let total = fused.totalScore ?? 55
                quadrant = total >= 65 ? .smooth : (total >= 45 ? .gainWithCost : (total >= 30 ? .lossWithGain : .setback))
            } else {
                // Blend objective score with elastic two-dimensional quadrant so high advantage stays rational
                // while contested turns produce varied gainWithCost / lossWithGain dynamics.
                let total = fused.totalScore ?? 55
                if total >= 82 {
                    quadrant = suggestedQuadrant == .gainWithCost ? .gainWithCost : .smooth
                } else if total <= 26 {
                    quadrant = suggestedQuadrant == .lossWithGain ? .lossWithGain : .setback
                } else {
                    quadrant = suggestedQuadrant
                }
            }
            let wonderGranted = wonderWindowOpen && (decision.wonderFit == true)
            let wonderClause = wonderGranted
                ? "【稀缺机缘窗口】本幕场景契合未知探索或风波转折，可结合主角福缘自然呈现一条带选择或考验的稀缺机缘线索（非无脑白送）。"
                : ""
            let reasonNote = decision.reason.map { "（局势依据：\($0)）" } ?? ""
            let causalRuling = """
            【事件胜负与因果备忘（仅约束本轮行动得失，完全服从当前预设的文风、人称、思考标签、前端视图与结尾选项格式）】\(attribute.rawValue) · \(quadrant.title)\(reasonNote)。\(quadrant.narrativeGuidance) 须严守当前场景与双方实力逻辑；可自然呼应主角的六维长短板、已有特质或当前随身物（若无关则不提，严禁硬凑），正文严禁露出任何系统词或点数。\(wonderClause)
            """
            fused = StoryFateDiceRollResult(
                roll: fused.roll, modifier: fused.modifier, attribute: attribute.rawValue,
                outcome: quadrant.title, ruling: causalRuling, mode: mode,
                situationScore: fused.situationScore, totalScore: fused.totalScore,
                isInlineMerged: false, quadrant: quadrant, wonderOffered: wonderGranted,
                reason: decision.reason
            )
            return .ruled(fused)
        } catch is CancellationError {
            return .skippedTrivial(reason: nil)
        } catch {
            return .failed(StoryAuxiliaryModelFailure.safeMessage(for: error))
        }
    }
}
