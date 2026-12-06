import Foundation

public enum StoryCanonEventStatus: String, Codable, Sendable {
    case pending, triggered, altered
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

public struct StoryDivergenceProfile: Codable, Equatable, Sendable {
    public var level: Int, alteredCauses: [String], pendingCanonEvents: [StoryCanonEventAnchor]

    public init(level: Int = 0, alteredCauses: [String] = [], pendingCanonEvents: [StoryCanonEventAnchor] = []) {
        self.level = level; self.alteredCauses = alteredCauses; self.pendingCanonEvents = pendingCanonEvents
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
        guard !pending.isEmpty || !altered.isEmpty else { return "" }
        var lines = ["本分支与原著的分歧度：\(profile.level)"]
        if !pending.isEmpty {
            lines.append("原著未改变的远期事件（若未被前期因果破坏仍可能发生）：")
            lines += pending.map { "- " + $0 }
        }
        if !altered.isEmpty {
            lines.append("已被玩家改写的因果（必须严格遵守，不可回退原著）：")
            lines += altered.map { "- " + $0 }
        }
        return lines.joined(separator: "\n")
    }
}
