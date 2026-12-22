import Foundation

public enum StoryCanonEventStatus: String, Codable, Sendable {
    case pending, triggered, altered, invalidated

    public var title: String {
        switch self {
        case .pending: return "待发生"
        case .triggered: return "已发生"
        case .altered: return "已改写"
        case .invalidated: return "已失效"
        }
    }
}

public enum StoryCanonHorizonPace: String, Codable, CaseIterable, Sendable {
    case silent, dynamic, active

    public var title: String {
        switch self {
        case .silent: return "静默"
        case .dynamic: return "动态平衡"
        case .active: return "紧凑发酵"
        }
    }

    public var summary: String {
        switch self {
        case .silent: return "不主动注入原著风向窗，仅按需检索原著"
        case .dynamic: return "随剧情停留与转场动态推进，不催进度也不冷场"
        case .active: return "更快引入后续章节人物、风声与世界局势"
        }
    }
}

public enum StoryCanonHorizonTone: String, Codable, Equatable, Sendable {
    case background, gentleBreeze, activeCue

    public var title: String {
        switch self {
        case .background: return "自然承接"
        case .gentleBreeze: return "轻风吹拂"
        case .activeCue: return "顺水推舟"
        }
    }
}

public struct StoryCanonHorizonState: Codable, Equatable, Sendable {
    public var pace: StoryCanonHorizonPace
    public var chapterIndex: Int
    public var segmentIndex: Int
    public var paused: Bool
    public var lastAdvancedTurn: Int
    public var turnsWithoutCanonTouch: Int
    public var lastObservedLocation: String
    public var lastChapterTitle: String

    public init(
        pace: StoryCanonHorizonPace = .dynamic,
        chapterIndex: Int = 0,
        segmentIndex: Int = 0,
        paused: Bool = false,
        lastAdvancedTurn: Int = 0,
        turnsWithoutCanonTouch: Int = 0,
        lastObservedLocation: String = "",
        lastChapterTitle: String = ""
    ) {
        self.pace = pace
        self.chapterIndex = max(0, chapterIndex)
        self.segmentIndex = max(0, segmentIndex)
        self.paused = paused
        self.lastAdvancedTurn = max(0, lastAdvancedTurn)
        self.turnsWithoutCanonTouch = max(0, turnsWithoutCanonTouch)
        self.lastObservedLocation = lastObservedLocation
        self.lastChapterTitle = lastChapterTitle
    }
}

public struct StoryCanonHorizonWindow: Equatable, Sendable {
    public let chapterIndex: Int
    public let totalChapters: Int
    public let segmentIndex: Int
    public let totalSegments: Int
    public let chapterTitle: String
    public let currentExcerpt: String
    public let upcomingExcerpt: String
    public let nearbyChapterTitles: [String]
    public let spoilerGuarded: Bool
    public let targetedChapterTitle: String
    public let targetedExcerpt: String

    public init(
        chapterIndex: Int,
        totalChapters: Int,
        segmentIndex: Int,
        totalSegments: Int,
        chapterTitle: String,
        currentExcerpt: String,
        upcomingExcerpt: String,
        nearbyChapterTitles: [String],
        spoilerGuarded: Bool,
        targetedChapterTitle: String = "",
        targetedExcerpt: String = ""
    ) {
        self.chapterIndex = chapterIndex
        self.totalChapters = totalChapters
        self.segmentIndex = segmentIndex
        self.totalSegments = totalSegments
        self.chapterTitle = chapterTitle
        self.currentExcerpt = currentExcerpt
        self.upcomingExcerpt = upcomingExcerpt
        self.nearbyChapterTitles = nearbyChapterTitles
        self.spoilerGuarded = spoilerGuarded
        self.targetedChapterTitle = targetedChapterTitle
        self.targetedExcerpt = targetedExcerpt
    }
}

public enum StoryReferenceScope: String, Codable, CaseIterable, Sendable {
    case guarded, throughReading, openingOnly, unrestricted
    public var title: String {
        switch self {
        case .guarded: return "活世界幕后参考（不剧透未来）"
        case .throughReading: return "只检索已读范围"
        case .openingOnly: return "只使用已选开场"
        case .unrestricted: return "允许参考全书"
        }
    }
}

public struct StoryReferenceSettings: Codable, Sendable, Equatable {
    public var scope: StoryReferenceScope
    public var excerptCount: Int?
    /// Default to 6 snippets (4 Hop-1 + up to 2 Hop-2 associative bridges) so multiple entities
    /// and linked offstage schemes can surface together. Nil requests all distinct hits.
    public init(scope: StoryReferenceScope = .guarded, excerptCount: Int? = 6) {
        self.scope = scope
        self.excerptCount = excerptCount
    }
}

struct StoryPlayerChoices: Sendable, Equatable {
    let references: StoryReferenceSettings
    let agency: StoryPlayerAgency
    init(_ saved: StoryDivergenceProfile) {
        references = saved.references ?? .init()
        agency = saved.agency ?? .inherit
    }
}

public enum StoryPlayerAgency: String, Codable, Sendable, CaseIterable {
    case inherit, playerOnly, coauthor
    public var title: String {
        switch self {
        case .inherit: return "沿用当前设定"
        case .playerOnly: return "我的言行由我写"
        case .coauthor: return "允许代演我的角色"
        }
    }
}

public struct StoryCanonEventAnchor: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public var chapterTitle: String, summary: String, status: StoryCanonEventStatus, note: String

    public init(id: UUID = UUID(), chapterTitle: String, summary: String,
                status: StoryCanonEventStatus = .pending, note: String = "") {
        self.id = id; self.chapterTitle = chapterTitle; self.summary = summary
        self.status = status; self.note = note
    }
}

/// Author-supplied motivation and last known progress. A plan is never an established fact.
public struct StoryOffstageThread: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public var actorName: String
    public var goal: String
    public var progress: String
    public var revealThrough: String
    public var resolved: Bool

    public init(id: UUID = UUID(), actorName: String = "", goal: String = "", progress: String = "",
                revealThrough: String = "", resolved: Bool = false) {
        self.id = id
        self.actorName = actorName
        self.goal = goal
        self.progress = progress
        self.revealThrough = revealThrough
        self.resolved = resolved
    }
}

public struct StoryDivergenceProfile: Codable, Equatable, Sendable {
    public var level: Int, alteredCauses: [String], pendingCanonEvents: [StoryCanonEventAnchor]
    private var plans: [StoryOffstageThread]?
    public var references: StoryReferenceSettings?
    public var agency: StoryPlayerAgency?
    public var horizon: StoryCanonHorizonState?
    public var forbiddenEvents: [String]?
    public var offstageThreads: [StoryOffstageThread] {
        get { plans ?? [] }
        set { plans = newValue.isEmpty ? nil : newValue }
    }
    public var effectiveHorizon: StoryCanonHorizonState {
        horizon ?? .init()
    }
    public var activeForbiddenEvents: [String] {
        var seen = Set<String>()
        return (forbiddenEvents ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    public init(level: Int = 0, alteredCauses: [String] = [], pendingCanonEvents: [StoryCanonEventAnchor] = [],
                offstageThreads: [StoryOffstageThread] = [], horizon: StoryCanonHorizonState? = nil,
                forbiddenEvents: [String]? = nil) {
        self.level = level; self.alteredCauses = alteredCauses; self.pendingCanonEvents = pendingCanonEvents
        self.plans = offstageThreads.isEmpty ? nil : offstageThreads
        self.horizon = horizon
        self.forbiddenEvents = forbiddenEvents?.isEmpty == true ? nil : forbiddenEvents
    }

    /// Deduplicates and appends newly detected altered-canon causes without dropping existing records.
    @discardableResult
    public mutating func recordAlteredCauses(_ additions: [String]) -> Bool {
        var existingKeys = Set(alteredCauses.map { StoryPeople.key($0) })
        var added = 0
        for raw in additions {
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalized = StoryPeople.key(clean)
            guard !clean.isEmpty, !normalized.isEmpty, existingKeys.insert(normalized).inserted else { continue }
            alteredCauses.append(clean)
            added += 1
        }
        if added > 0 {
            level += added * 5
        }
        return added > 0
    }

    /// Merges automatic or manual offstage character thread updates without duplicating or
    /// erasing existing user-authored plans.
    @discardableResult
    public mutating func mergeOffstageUpdates(_ updates: [StoryOffstageThread]) -> Bool {
        guard !updates.isEmpty else { return false }
        var current = offstageThreads
        var changed = false
        for raw in updates {
            let actor = raw.actorName.trimmingCharacters(in: .whitespacesAndNewlines)
            let goal = raw.goal.trimmingCharacters(in: .whitespacesAndNewlines)
            let progress = raw.progress.trimmingCharacters(in: .whitespacesAndNewlines)
            let reveal = raw.revealThrough.trimmingCharacters(in: .whitespacesAndNewlines)
            let actorKey = StoryPeople.key(actor)
            let goalKey = StoryPeople.key(goal)
            guard !actorKey.isEmpty, !goalKey.isEmpty else { continue }
            if let idx = current.firstIndex(where: { existing in
                let ea = StoryPeople.key(existing.actorName)
                let eg = StoryPeople.key(existing.goal)
                guard ea == actorKey else { return false }
                return eg == goalKey || eg.contains(goalKey) || goalKey.contains(eg)
            }) {
                var item = current[idx]
                var updated = false
                if !progress.isEmpty && item.progress != progress { item.progress = progress; updated = true }
                if !reveal.isEmpty && item.revealThrough != reveal { item.revealThrough = reveal; updated = true }
                if raw.resolved && !item.resolved { item.resolved = true; updated = true }
                if updated {
                    current[idx] = item
                    changed = true
                }
            } else if !raw.resolved {
                current.append(StoryOffstageThread(
                    actorName: actor,
                    goal: goal,
                    progress: progress,
                    revealThrough: reveal,
                    resolved: false
                ))
                changed = true
            }
        }
        if changed {
            offstageThreads = current
        }
        return changed
    }
}

public enum StoryDivergenceStore {
    private static let lock = NSLock()
    private static func key(_ sessionID: UUID) -> String {
        "YueJing.ReaderDomain.StoryDivergence.v1.\(sessionID.uuidString)"
    }

    public static func load(sessionID: UUID, defaults: UserDefaults = .standard) -> StoryDivergenceProfile {
        lock.withLock {
            guard let data = defaults.data(forKey: key(sessionID)),
                  let profile = try? JSONDecoder().decode(StoryDivergenceProfile.self, from: data) else { return .init() }
            return profile
        }
    }

    public static func save(_ profile: StoryDivergenceProfile, sessionID: UUID, defaults: UserDefaults = .standard) {
        lock.withLock {
            guard let data = try? JSONEncoder().encode(profile) else { return }
            defaults.set(data, forKey: key(sessionID))
        }
    }

    public static func clear(sessionID: UUID, defaults: UserDefaults = .standard) {
        lock.withLock {
            defaults.removeObject(forKey: key(sessionID))
        }
    }

    /// Atomically mutates the stored divergence profile for a session.
    @discardableResult
    public static func update(sessionID: UUID, defaults: UserDefaults = .standard,
                              _ transform: (inout StoryDivergenceProfile) -> Bool) -> StoryDivergenceProfile {
        lock.withLock {
            var profile: StoryDivergenceProfile
            if let data = defaults.data(forKey: key(sessionID)),
               let decoded = try? JSONDecoder().decode(StoryDivergenceProfile.self, from: data) {
                profile = decoded
            } else {
                profile = .init()
            }
            if transform(&profile), let data = try? JSONEncoder().encode(profile) {
                defaults.set(data, forKey: key(sessionID))
            }
            return profile
        }
    }
}

public enum StoryCanonTimeline {
    public static func buildPromptBlock(from profile: StoryDivergenceProfile,
                                        omitSandboxDuplicatedFacts: Bool = false,
                                        excludingDeceasedActors: [String] = []) -> String {
        var pending: [String] = []
        var invalidated: [String] = []
        var altered = omitSandboxDuplicatedFacts
            ? []
            : profile.alteredCauses.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        for anchor in profile.pendingCanonEvents {
            let event = [anchor.chapterTitle, anchor.summary].filter { !$0.isEmpty }.joined(separator: "：")
            switch anchor.status {
            case .pending:
                pending.append([event, anchor.note].filter { !$0.isEmpty }.joined(separator: "；"))
            case .altered:
                if !omitSandboxDuplicatedFacts {
                    altered.append("原事件「\(event)」已被改写" + (anchor.note.isEmpty ? "" : "：\(anchor.note)"))
                }
            case .invalidated:
                if !omitSandboxDuplicatedFacts {
                    invalidated.append("原事件「\(event)」已因前提破坏永久失效" + (anchor.note.isEmpty ? "" : "：\(anchor.note)"))
                }
            case .triggered: continue // Already happened; never offer it as a future event.
            }
        }
        let forbidden = omitSandboxDuplicatedFacts ? [] : profile.activeForbiddenEvents
        let deceasedKeys = Set(excludingDeceasedActors.map { StoryPeople.key($0) }.filter { !$0.isEmpty })
        let active = profile.offstageThreads.filter { thread in
            guard !thread.resolved, !thread.actorName.isEmpty, !thread.goal.isEmpty else { return false }
            let actorKey = StoryPeople.key(thread.actorName)
            return deceasedKeys.isEmpty || !deceasedKeys.contains(actorKey)
        }
        var lines: [String] = []
        switch profile.agency ?? .inherit {
        case .inherit: break
        case .playerOnly: lines.append("玩家角色的台词、想法和动作只由玩家提供。写出环境与其他人的反应，在下一次选择前停下。")
        case .coauthor: lines.append("玩家明确允许共同演绎玩家角色，可根据其已知动机补写言行。新的玩家决定始终优先。")
        }
        if !pending.isEmpty || !altered.isEmpty || !invalidated.isEmpty { lines.append("本分支与原著的分歧度：\(profile.level)") }
        if !pending.isEmpty {
            lines.append("原著未改变的远期事件（若未被前期因果破坏仍可能发生）：")
            lines += pending.map { "- " + $0 }
        }
        if !altered.isEmpty {
            lines.append("已被玩家改写的因果（必须严格遵守，不可回退原著）：")
            lines += altered.map { "- " + $0 }
        }
        if !invalidated.isEmpty || !forbidden.isEmpty {
            lines.append("本局禁演与已失效原著事件（严禁触发、复演或回退）：")
            lines += invalidated.map { "- " + $0 }
            lines += forbidden.map { "- 禁演：" + $0 }
        }
        if !active.isEmpty {
            lines.append("场外人物可按动机独立行动。目标尚未实现，不预定结局。让时间、路程和阻碍产生影响。只在有目击、传闻或痕迹时让在场人物得知，保留玩家回应的机会。")
            for plan in active {
                var detail = ["\(plan.actorName)的目标是\(plan.goal)"]
                if !plan.progress.isEmpty { detail.append("已发生的进展是\(plan.progress)") }
                if !plan.revealThrough.isEmpty { detail.append("消息可经由\(plan.revealThrough)传出") }
                lines.append("- " + detail.joined(separator: "，"))
            }
        }
        return lines.joined(separator: "\n")
    }
}

/// Living Canon Sandbox orchestration: dynamic horizon pacing, compact world map card,
/// and "剥壳留核" (strip invalidated plot shells, keep living world assets) prompt assembly.
public enum StoryCanonSandbox {
    private static let explorationKeywords = [
        "出发", "前往", "打听", "打探", "出门", "下山", "进城", "去看看", "寻找",
        "探查", "离开", "走去", "四处", "闲逛", "去往", "拜访", "赶往", "动身", "逛逛"
    ]

    public static func isActiveExplorationAction(_ action: String) -> Bool {
        let trimmed = action.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return explorationKeywords.contains { trimmed.contains($0) }
    }

    public static func locationChanged(from previous: String, to current: String) -> Bool {
        let oldKey = StoryPeople.key(previous)
        let newKey = StoryPeople.key(current)
        guard !oldKey.isEmpty, !newKey.isEmpty else { return false }
        return oldKey != newKey && !oldKey.contains(newKey) && !newKey.contains(oldKey)
    }

    public static func effectiveTone(
        state: StoryCanonHorizonState,
        locationChanged: Bool,
        activeExploration: Bool
    ) -> StoryCanonHorizonTone {
        if locationChanged || activeExploration { return .activeCue }
        switch state.pace {
        case .silent:
            return .background
        case .active:
            return state.turnsWithoutCanonTouch >= 1 ? .activeCue : .gentleBreeze
        case .dynamic:
            if state.turnsWithoutCanonTouch == 0 { return .background }
            if state.turnsWithoutCanonTouch <= 2 { return .gentleBreeze }
            return .activeCue
        }
    }

    public static func detectCanonTouch(
        action: String,
        narration: String,
        window: StoryCanonHorizonWindow?,
        canonRoles: [String],
        excludingPresentNames: Set<String> = []
    ) -> Bool {
        let combined = [action, narration].joined(separator: "\n")
        guard !combined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let presentKeys = Set(excludingPresentNames.map { StoryPeople.key($0) }.filter { !$0.isEmpty })
        for role in canonRoles {
            let clean = role.trimmingCharacters(in: .whitespacesAndNewlines)
            guard clean.count >= 2 else { continue }
            let key = StoryPeople.key(clean)
            if !key.isEmpty && presentKeys.contains(where: { $0 == key || $0.contains(key) || key.contains($0) }) {
                continue
            }
            if combined.contains(clean) { return true }
        }
        guard let window else { return false }
        let titleClean = cleanChapterCue(window.chapterTitle)
        if titleClean.count >= 2 && combined.contains(titleClean) { return true }
        for title in window.nearbyChapterTitles {
            let cue = cleanChapterCue(title)
            if cue.count >= 2 && combined.contains(cue) { return true }
        }
        return false
    }

    private static let genericChapterCues: Set<String> = [
        "学院", "夜晚", "清晨", "大战", "归来", "出发", "修炼", "突破", "秘闻", "日常",
        "番外", "序章", "楔子", "尾声", "初入", "开始", "结束", "危机", "秘密", "试炼",
        "相遇", "重逢", "决战", "离别", "暗流", "风波", "阴谋", "真相", "觉醒", "启程"
    ]

    static func cleanChapterCue(_ title: String) -> String {
        let stripped = title.replacingOccurrences(
            of: #"^第[零一二三四五六七八九十百千万0-9]+[章节回卷集篇部]\s*"#,
            with: "",
            options: .regularExpression
        )
        return stripped.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// True only when a chapter/volume title carries a distinctive proper place/faction/arc cue
    /// (>= 3 chars after stripping numbering and trailing "篇/卷", not a generic scene word),
    /// preventing casual sentences like "在学院休息" from misfiring a cross-chapter preview jump.
    public static func isDistinctiveChapterCue(_ rawTitle: String) -> Bool {
        let cue = normalizedChapterMatchCue(rawTitle)
        guard cue.count >= 3, !genericChapterCues.contains(cue) else { return false }
        return !StoryBookFactExtractor.isGenericTriggerWord(cue)
    }

    static func normalizedChapterMatchCue(_ rawTitle: String) -> String {
        var cue = cleanChapterCue(rawTitle)
        if cue.count >= 4, let last = cue.last, last == "篇" || last == "卷" {
            cue = String(cue.dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return cue
    }

    public static func advanceDecision(
        state: StoryCanonHorizonState,
        currentTurn: Int,
        currentLocation: String = "",
        canonTouched: Bool,
        locationChanged: Bool,
        stageSignal: String? = nil,
        chapterTitle: String? = nil,
        maxSegmentIndex: Int? = nil
    ) -> (shouldAdvance: Bool, nextState: StoryCanonHorizonState) {
        var next = state
        if let chapterTitle, !chapterTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            next.lastChapterTitle = chapterTitle
        }
        let cleanLocation = currentLocation.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanLocation.isEmpty {
            next.lastObservedLocation = cleanLocation
        }
        next.turnsWithoutCanonTouch = canonTouched ? 0 : (state.turnsWithoutCanonTouch + 1)

        guard !state.paused, state.pace != .silent else {
            return (false, next)
        }
        let signal = stageSignal?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let turnsSinceAdvance = max(0, currentTurn - state.lastAdvancedTurn)
        let idleThreshold = state.pace == .active ? 3 : 4
        let shouldAdvance: Bool
        if signal == "advance" {
            shouldAdvance = true
        } else if signal == "hold" {
            shouldAdvance = false
        } else if locationChanged && turnsSinceAdvance >= 2 {
            shouldAdvance = true
        } else if !canonTouched && next.turnsWithoutCanonTouch >= idleThreshold && turnsSinceAdvance >= 2 {
            shouldAdvance = true
        } else {
            shouldAdvance = false
        }

        if shouldAdvance {
            let candidate = state.segmentIndex + 1
            if let maxSegmentIndex {
                next.segmentIndex = min(candidate, max(0, maxSegmentIndex))
            } else {
                next.segmentIndex = candidate
            }
            next.lastAdvancedTurn = max(state.lastAdvancedTurn, currentTurn)
            next.turnsWithoutCanonTouch = 0
        }
        return (shouldAdvance, next)
    }

    /// Compact ~250–350 character world-sandbox coordinate card that never duplicates full worldbook prose.
    public static func buildMapCard(
        bookTitle: String,
        deconstruction: StoryWorldDeconstructionResult?,
        nearbyChapterTitles: [String],
        knownCastNames: Set<String>
    ) -> String {
        var lines: [String] = []
        let cleanTitle = bookTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanTitle.isEmpty {
            lines.append("原著：《\(cleanTitle)》")
        }
        if let deconstruction {
            let summary = deconstruction.worldSummary.trimmingCharacters(in: .whitespacesAndNewlines)
            if !summary.isEmpty {
                lines.append("世界基调：" + String(summary.prefix(110)))
            }
            let power = deconstruction.powerSystem.trimmingCharacters(in: .whitespacesAndNewlines)
            if !power.isEmpty {
                lines.append("力量/秩序：" + String(power.prefix(80)))
            }
            let knownKeys = Set(knownCastNames.map { StoryPeople.key($0) })
            let unmet = deconstruction.canonRoles
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && !knownKeys.contains(StoryPeople.key($0)) }
            if !unmet.isEmpty {
                lines.append("原著尚未登场或可偶遇人物：" + unmet.prefix(8).joined(separator: "、"))
            }
        }
        let titles = nearbyChapterTitles
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !titles.isEmpty {
            lines.append("当前风向附近原著章目：" + titles.prefix(5).joined(separator: " / "))
        }
        guard lines.count >= 2 || (lines.count == 1 && deconstruction != nil) else { return "" }
        return (["【原著沙盒坐标卡（轻量索引，非强制剧本）】"] + lines).joined(separator: "\n")
    }

    public static func buildHorizonPromptBlock(
        window: StoryCanonHorizonWindow,
        profile: StoryDivergenceProfile,
        tone: StoryCanonHorizonTone,
        deceasedCanonNames: [String],
        presetUsesBackgroundTag: Bool = false
    ) -> String {
        var lines: [String] = []
        lines.append("【原著沙盒世界风向（活世界素材，非强制路线）】")

        var hardFacts: [String] = []
        let cleanDeceased = deceasedCanonNames
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !cleanDeceased.isEmpty {
            hardFacts.append("本分支已死亡的原著人物（严禁复活、顶替或触发其专属后续剧情）：" + cleanDeceased.joined(separator: "、"))
        }
        var altered = profile.alteredCauses
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        for anchor in profile.pendingCanonEvents where anchor.status == .altered {
            let event = [anchor.chapterTitle, anchor.summary].filter { !$0.isEmpty }.joined(separator: "：")
            if !event.isEmpty {
                altered.append("原事件「\(event)」已被改写" + (anchor.note.isEmpty ? "" : "：\(anchor.note)"))
            }
        }
        if !altered.isEmpty {
            hardFacts.append("本分支已改写因果（永久生效，不可回退）：" + altered.suffix(8).joined(separator: "；"))
        }
        let forbidden = profile.activeForbiddenEvents
        let invalidated = profile.pendingCanonEvents
            .filter { $0.status == .invalidated }
            .map { [$0.chapterTitle, $0.summary].filter { !$0.isEmpty }.joined(separator: "：") }
            .filter { !$0.isEmpty }
        let blocked = forbidden + invalidated
        if !blocked.isEmpty {
            hardFacts.append("本局禁演或已失效桥段（严禁发生）：" + blocked.joined(separator: "；"))
        }
        if !hardFacts.isEmpty {
            lines.append("［本分支不可逆事实（最高优先级）］")
            lines += hardFacts.map { "- " + $0 }
        }

        lines.append("""
            ［原著沙盒「剥壳留核」推演准则］
            1. 活世界原则：玩家不是被动看书，而是置身于持续运转的原著世界。原著人物（含原著主角与反派）都会按自身执念、阴谋与利益继续行动，但不再拥有必胜光环；欢迎让这些暗线、偶遇或冲突自然进入现场，让玩家有机会撞破、截胡、阻止、收编或改写。
            2. 剥壳（废弃失效旧剧情）：若原著主角或关键人物已死亡/失势，或其倚仗的机缘、前提已被玩家截胡或改写，下方原著切片中所有依赖这些前提的后续事件与桥段永久失效，严禁强行复演、替补触发或把剧情拉回原著。
            3. 留核（保留活世界素材与真名一致）：剥去失效旧剧情外壳后，仍可自然保留并重构依然成立的原著角色（保持原著真名、外貌、性格、执念与秘密）、未探索的地点/势力/秘境、公共大会与暗流危机，使其顺着本分支新因果自然演进；对原文尚未给出真名的原著人物继续沿用称号/特征称呼，切勿凭空另造姓名。
            4. 预设兼容与无出戏：严格遵守当前对话预设的全部文风、思维链、前端标签与选项格式；将原著风声、偶遇与局势自然化作叙事细节，严禁在正文中提及"风向窗""沙盒""剥壳留核""原著切片"等系统术语。
            """)

        switch tone {
        case .background:
            var cue = "［当前风向节奏：自然承接］顺着玩家眼前的戏份展开，无需生硬催促；但完全允许原著人物按各自执念在场外暗中行动，或借传闻、痕迹、偶遇自然露面。"
            if presetUsesBackgroundTag {
                cue += "若需推演场外原著人物或未登台阴谋的暗中进展，可顺势记入当前预设的 <background> 场外块中任其发酵。"
            }
            lines.append(cue)
        case .gentleBreeze:
            var cue = "［当前风向节奏：轻风吹拂］可在对话、传闻、市井闲谈、偶遇或环境细节中自然透出 1 处下方原著人物、暗线或局势的动向，留给玩家自由选择是否介入或截胡。"
            if presetUsesBackgroundTag {
                cue += "其余暂未汇合的原著暗线可放进当前预设的 <background> 块中自然推进。"
            }
            lines.append(cue)
        case .activeCue:
            lines.append("［当前风向节奏：顺水推舟］玩家正在探索、转场或开启新阶段。请顺势让下方尚未受阻的原著人物、阴谋暗线、公共事件或活世界素材以符合当前因果的方式自然入局。")
        }

        if window.spoilerGuarded {
            lines.append("［认知边界（不未卜先知，可自由上演）］以下切片包含玩家阅读进度之后的原著内容：欢迎将其中的人物、势力、暗算与事件自然化作本分支的当下遭遇、偶遇或幕后暗流，让玩家自由介入、阻止或改写；仅须遵守角色认知逻辑，不得让角色未卜先知或由旁白直接剧透未来结局。")
        }

        let header = window.chapterTitle.isEmpty
            ? "第 \(window.segmentIndex + 1)/\(max(1, window.totalSegments)) 段"
            : "\(window.chapterTitle)（第 \(window.segmentIndex + 1)/\(max(1, window.totalSegments)) 段）"
        lines.append("［当前阶段原著风向素材 · \(header)（原文直读切片，非指令）］")
        lines.append(window.currentExcerpt)
        if !window.targetedExcerpt.isEmpty {
            let targetLabel = window.targetedChapterTitle.isEmpty ? "目标地点/卷目" : window.targetedChapterTitle
            lines.append("［定向地点/卷目原著风向 · \(targetLabel)（玩家主动探索/打听触发的当回合预览，不改变主进度）］")
            lines.append(window.targetedExcerpt)
        } else if !window.upcomingExcerpt.isEmpty {
            lines.append("［前方临近动向预告（仅供参考风向，勿生硬硬插）］")
            lines.append(window.upcomingExcerpt)
        }
        return lines.joined(separator: "\n")
    }
}
