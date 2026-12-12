import Foundation

public enum StoryCanonEventStatus: String, Codable, Sendable {
    case pending, triggered, altered
}

public enum StoryReferenceScope: String, Codable, CaseIterable, Sendable {
    case guarded, throughReading, openingOnly, unrestricted
    public var title: String {
        switch self {
        case .guarded: return "未读内容仅作保密参考"
        case .throughReading: return "只检索已读范围"
        case .openingOnly: return "只使用已选开场"
        case .unrestricted: return "允许参考全书"
        }
    }
}

public struct StoryReferenceSettings: Codable, Sendable, Equatable {
    public var scope: StoryReferenceScope
    public var excerptCount: Int?
    /// Retain the old three-excerpt default for an existing branch. Nil is an explicit
    /// request to consider all distinct hits, still subject to the model context.
    public init(scope: StoryReferenceScope = .guarded, excerptCount: Int? = 3) {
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
    public var offstageThreads: [StoryOffstageThread] {
        get { plans ?? [] }
        set { plans = newValue.isEmpty ? nil : newValue }
    }

    public init(level: Int = 0, alteredCauses: [String] = [], pendingCanonEvents: [StoryCanonEventAnchor] = [],
                offstageThreads: [StoryOffstageThread] = []) {
        self.level = level; self.alteredCauses = alteredCauses; self.pendingCanonEvents = pendingCanonEvents
        self.plans = offstageThreads.isEmpty ? nil : offstageThreads
    }
}

public enum StoryDivergenceStore {
    private static func key(_ sessionID: UUID) -> String {
        "YueJing.ReaderDomain.StoryDivergence.v1.\(sessionID.uuidString)"
    }

    public static func load(sessionID: UUID) -> StoryDivergenceProfile {
        guard let data = UserDefaults.standard.data(forKey: key(sessionID)),
              let profile = try? JSONDecoder().decode(StoryDivergenceProfile.self, from: data) else { return .init() }
        return profile
    }

    public static func save(_ profile: StoryDivergenceProfile, sessionID: UUID) {
        guard let data = try? JSONEncoder().encode(profile) else { return }
        UserDefaults.standard.set(data, forKey: key(sessionID))
    }

    public static func clear(sessionID: UUID) {
        UserDefaults.standard.removeObject(forKey: key(sessionID))
    }
}

public enum StoryCanonTimeline {
    public static func buildPromptBlock(from profile: StoryDivergenceProfile) -> String {
        var pending: [String] = []
        var altered = profile.alteredCauses.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        for anchor in profile.pendingCanonEvents {
            let event = [anchor.chapterTitle, anchor.summary].filter { !$0.isEmpty }.joined(separator: "：")
            switch anchor.status {
            case .pending:
                pending.append([event, anchor.note].filter { !$0.isEmpty }.joined(separator: "；"))
            case .altered:
                altered.append("原事件「\(event)」已被改写" + (anchor.note.isEmpty ? "" : "：\(anchor.note)"))
            case .triggered: continue // Already happened; never offer it as a future event.
            }
        }
        let active = profile.offstageThreads.filter { !$0.resolved && !$0.actorName.isEmpty && !$0.goal.isEmpty }
        var lines: [String] = []
        switch profile.agency ?? .inherit {
        case .inherit: break
        case .playerOnly: lines.append("玩家角色的台词、想法和动作只由玩家提供。写出环境与其他人的反应，在下一次选择前停下。")
        case .coauthor: lines.append("玩家明确允许共同演绎玩家角色，可根据其已知动机补写言行。新的玩家决定始终优先。")
        }
        if !pending.isEmpty || !altered.isEmpty { lines.append("本分支与原著的分歧度：\(profile.level)") }
        if !pending.isEmpty {
            lines.append("原著未改变的远期事件（若未被前期因果破坏仍可能发生）：")
            lines += pending.map { "- " + $0 }
        }
        if !altered.isEmpty {
            lines.append("已被玩家改写的因果（必须严格遵守，不可回退原著）：")
            lines += altered.map { "- " + $0 }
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
