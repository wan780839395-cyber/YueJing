import Foundation

public enum StoryWorldActivity: String, Sendable, CaseIterable, Codable {
    case light, dynamic, autonomous
    public var title: String {
        switch self {
        case .light: "轻量世界"
        case .dynamic: "动态世界"
        case .autonomous: "高度自治"
        }
    }
}

public enum StoryWorldStrategy: String, Sendable, CaseIterable, Codable {
    case lean, balanced, independent
    public var title: String {
        switch self {
        case .lean: "精简"
        case .balanced: "均衡"
        case .independent: "独立"
        }
    }
}

public struct StorySceneExtraction: Codable, Equatable, Sendable {
    public var presetSummaries = true
    public var pluginVariables = true
    public var narration = true
    /// Literal tag names and one mapping per line. Player text is never executable.
    public var tags = "summary,scene,scene_card,场记,小总结"
    public var fields = ""
    public var variables = ""
    public init() {}
    var fieldMap: [String: String] { Self.mapping(fields) }
    var pathMap: [String: String] { Self.mapping(variables) }
    var names: [String] {
        tags.components(separatedBy: CharacterSet(charactersIn: "，,、\n "))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty && $0.allSatisfy { $0.isLetter || $0.isNumber || "_-".contains($0) } }
    }
    private static func mapping(_ text: String) -> [String: String] {
        var map = [String: String]()
        for row in text.split(whereSeparator: \.isNewline) {
            let parts = row.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            if parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty { map[parts[0]] = parts[1] }
        }
        return map
    }
}

public struct StoryWorldSettings: Codable, Equatable, Sendable {
    public var enabled = true
    public var people = true
    public var storytelling = true
    public var visualContinuity = true
    public var world = true
    public var activity = StoryWorldActivity.light
    public var strategy = StoryWorldStrategy.lean
    public var extraction = StorySceneExtraction()
    public var automaticPeople = false
    public var automaticWorld = false
    /// When true, every turn with visible prose runs a lightweight AI cast & scene check
    /// instead of relying on local regexes or first-turn-only scans.
    public var perTurnCastReview = false
    /// Number of turns between automatic offstage world evolution runs:
    /// 0 = manual only, 1 = every turn, 5 = every 5 turns (recommended), 10 = every 10 turns.
    public var worldEvolutionInterval = 1
    /// When true, offstage world evolution runs in its own independent pipeline instead of sharing the turn cast-review request.
    public var separateWorldInference = false
    public var peopleProfile, worldProfile, worldBookProfile: UUID?
    public var peoplePrompt = ""
    private var portraitDirection: String?
    /// Optional for older settings. Editing the preset never queues a portrait.
    public var portraitPrompt: String {
        get { portraitDirection ?? "" }
        set { portraitDirection = newValue.isEmpty ? nil : newValue }
    }
    public var worldPrompt = ""
    public var worldBookPrompt = ""
    /// A calendar is a convention of this particular setting. Fictional time never follows wall time.
    public var daysPerYear = 365
    public var daysPerMonth = 30
    public var hoursPerDay = 24
    public init() {}

    public static let evolutionIntervalOptions: [(turns: Int, title: String)] = [
        (5, "每 5 幕推演（推荐）"),
        (10, "每 10 幕推演"),
        (0, "仅手动推演"),
        (1, "每幕检查")
    ]

    public var evolutionIntervalTitle: String {
        Self.evolutionIntervalOptions.first(where: { $0.turns == worldEvolutionInterval })?.title
            ?? (worldEvolutionInterval <= 0 ? "仅手动推演" : "每 \(worldEvolutionInterval) 幕推演")
    }

    private enum CodingKeys: String, CodingKey {
        case enabled, people, storytelling, visualContinuity, world, activity, strategy, extraction
        case automaticPeople, automaticWorld, perTurnCastReview, worldEvolutionInterval, separateWorldInference
        case peopleProfile, worldProfile, worldBookProfile, peoplePrompt, portraitDirection
        case worldPrompt, worldBookPrompt, daysPerYear, daysPerMonth, hoursPerDay
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        people = try c.decodeIfPresent(Bool.self, forKey: .people) ?? true
        storytelling = try c.decodeIfPresent(Bool.self, forKey: .storytelling) ?? true
        visualContinuity = try c.decodeIfPresent(Bool.self, forKey: .visualContinuity) ?? true
        world = try c.decodeIfPresent(Bool.self, forKey: .world) ?? true
        activity = try c.decodeIfPresent(StoryWorldActivity.self, forKey: .activity) ?? .light
        strategy = try c.decodeIfPresent(StoryWorldStrategy.self, forKey: .strategy) ?? .lean
        extraction = try c.decodeIfPresent(StorySceneExtraction.self, forKey: .extraction) ?? .init()
        automaticPeople = try c.decodeIfPresent(Bool.self, forKey: .automaticPeople) ?? false
        automaticWorld = try c.decodeIfPresent(Bool.self, forKey: .automaticWorld) ?? false
        perTurnCastReview = try c.decodeIfPresent(Bool.self, forKey: .perTurnCastReview) ?? true
        worldEvolutionInterval = try c.decodeIfPresent(Int.self, forKey: .worldEvolutionInterval) ?? 5
        separateWorldInference = try c.decodeIfPresent(Bool.self, forKey: .separateWorldInference) ?? true
        peopleProfile = try c.decodeIfPresent(UUID.self, forKey: .peopleProfile)
        worldProfile = try c.decodeIfPresent(UUID.self, forKey: .worldProfile)
        worldBookProfile = try c.decodeIfPresent(UUID.self, forKey: .worldBookProfile)
        peoplePrompt = try c.decodeIfPresent(String.self, forKey: .peoplePrompt) ?? ""
        portraitDirection = try c.decodeIfPresent(String.self, forKey: .portraitDirection)
        worldPrompt = try c.decodeIfPresent(String.self, forKey: .worldPrompt) ?? ""
        worldBookPrompt = try c.decodeIfPresent(String.self, forKey: .worldBookPrompt) ?? ""
        daysPerYear = try c.decodeIfPresent(Int.self, forKey: .daysPerYear) ?? 365
        daysPerMonth = try c.decodeIfPresent(Int.self, forKey: .daysPerMonth) ?? 30
        hoursPerDay = try c.decodeIfPresent(Int.self, forKey: .hoursPerDay) ?? 24
    }

    private static let key = "story.world.settings.v1"
    public static func load(defaults: UserDefaults = .standard) -> Self {
        if let data = defaults.data(forKey: key), let value = try? JSONDecoder().decode(Self.self, from: data) {
            return value
        }
        var fresh = Self()
        fresh.perTurnCastReview = true
        fresh.worldEvolutionInterval = 5
        fresh.separateWorldInference = true
        return fresh
    }
    public func save(defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }

    public enum Module: String, CaseIterable, Codable, Sendable {
        case portrait, people, world, rules
        public var title: String {
            switch self {
            case .portrait: "定妆预设"
            case .people: "人物补全"
            case .world: "世界推演"
            case .rules: "场记提取"
            }
        }
    }

    private struct Calendar: Codable {
        let daysPerYear, daysPerMonth, hoursPerDay: Int
    }
    private struct Transfer: Codable {
        let format: String
        let calendar: Calendar?
        let activity: StoryWorldActivity?
        let portraitPrompt, peoplePrompt, worldPrompt, worldBookPrompt: String?
        let extraction: StorySceneExtraction?
    }

    /// No endpoint, activation switch, profile ID, saved story, calendar events or permission is shared.
    public func export(_ modules: Set<Module> = Set(Module.allCases)) throws -> Data {
        guard !modules.isEmpty else { throw StoryTaskProblem.unsupported }
        let calendar = Calendar(daysPerYear: daysPerYear, daysPerMonth: daysPerMonth, hoursPerDay: hoursPerDay)
        let payload = Transfer(format: "yuejing.world.v1",
                               calendar: modules.contains(.world) ? calendar : nil,
                               activity: modules.contains(.world) ? activity : nil,
                               portraitPrompt: modules.contains(.portrait) ? portraitPrompt : nil,
                               peoplePrompt: modules.contains(.people) ? peoplePrompt : nil,
                               worldPrompt: modules.contains(.world) ? worldPrompt : nil,
                               worldBookPrompt: modules.contains(.world) ? worldBookPrompt : nil,
                               extraction: modules.contains(.rules) ? extraction : nil)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(payload)
    }

    public func importing(_ data: Data) throws -> Self {
        guard let preset = try? JSONDecoder().decode(Transfer.self, from: data), preset.format == "yuejing.world.v1",
              preset.portraitPrompt != nil || preset.worldPrompt != nil || preset.worldBookPrompt != nil ||
              preset.peoplePrompt != nil || preset.extraction != nil || preset.calendar != nil || preset.activity != nil
        else { throw StoryTaskProblem.unsupported }
        var copy = self
        if let values = preset.calendar {
            guard values.daysPerMonth > 0, values.daysPerYear > 0, values.hoursPerDay > 0 else { throw StoryTaskProblem.unsupported }
            copy.daysPerMonth = values.daysPerMonth
            copy.daysPerYear = values.daysPerYear
            copy.hoursPerDay = values.hoursPerDay
        }
        if let value = preset.extraction { copy.extraction = value }
        if let value = preset.activity { copy.activity = value }
        if let value = preset.portraitPrompt { copy.portraitPrompt = value }
        if let value = preset.peoplePrompt { copy.peoplePrompt = value }
        if let value = preset.worldPrompt { copy.worldPrompt = value }
        if let value = preset.worldBookPrompt { copy.worldBookPrompt = value }
        return copy
    }
}
