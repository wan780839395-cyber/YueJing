import Foundation

/// A reusable player-authored template, not a copy of a branch, imported card, or relationship history.
public struct StoryCharacterCardTemplate: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String, gender: String, age: String, identity: String, personality: String, background: String, entryHook: String
    public var attributes: StoryCharacterAttributes?
    public var traits: [String: String], appearanceAnchor: String
    public private(set) var updatedAt: Date

    public init(name: String, profile: StoryCharacterProfile, visualSheet: StoryCharacterVisualSheet? = nil) {
        id = UUID(); updatedAt = Date(); self.name = name
        gender = profile.gender; age = profile.age; attributes = profile.attributes; identity = profile.identity; personality = profile.personality
        background = profile.background; entryHook = profile.entryHook; traits = profile.traits
        if let visualSheet, visualSheet.isProtagonist { appearanceAnchor = visualSheet.appearanceAnchor }
        else { appearanceAnchor = "" }
    }

    public func applying(to profile: StoryCharacterProfile) -> StoryCharacterProfile {
        var updated = profile
        updated.gender = gender; updated.age = age; updated.attributes = attributes; updated.identity = identity; updated.personality = personality
        updated.background = background; updated.entryHook = entryHook; updated.traits = traits
        updated.qaRecords = [] // Superseded answers should not contradict the selected template.
        return updated
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id); name = try c.decode(String.self, forKey: .name)
        gender = try c.decode(String.self, forKey: .gender); age = try c.decodeIfPresent(String.self, forKey: .age) ?? ""
        attributes = try c.decodeIfPresent(StoryCharacterAttributes.self, forKey: .attributes)
        identity = try c.decode(String.self, forKey: .identity); personality = try c.decode(String.self, forKey: .personality)
        background = try c.decode(String.self, forKey: .background); entryHook = try c.decode(String.self, forKey: .entryHook)
        traits = try c.decode([String: String].self, forKey: .traits); appearanceAnchor = try c.decode(String.self, forKey: .appearanceAnchor)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
    }

    fileprivate mutating func markSaved() { updatedAt = Date() }
}

public enum StoryCharacterCardStore {
    private static let key = "story.characterCardTemplates.v1"
    private static let lock = NSLock()

    public static func load(defaults: UserDefaults = .standard) throws -> [StoryCharacterCardTemplate] {
        guard let value = defaults.object(forKey: key) else { return [] }
        guard let data = value as? Data else { throw CocoaError(.coderReadCorrupt) }
        return try JSONDecoder().decode([StoryCharacterCardTemplate].self, from: data)
    }

    private static func update(_ defaults: UserDefaults, _ change: (inout [StoryCharacterCardTemplate]) -> Void) throws {
        lock.lock(); defer { lock.unlock() }
        var templates = try load(defaults: defaults)
        change(&templates)
        defaults.set(try JSONEncoder().encode(templates), forKey: key)
    }

    public static func save(_ template: StoryCharacterCardTemplate, defaults: UserDefaults = .standard) throws {
        try update(defaults) { templates in
            templates.removeAll { $0.id == template.id }
            var newest = template; newest.markSaved()
            templates.insert(newest, at: 0)
        }
    }

    public static func delete(id: UUID, defaults: UserDefaults = .standard) throws {
        try update(defaults) { $0.removeAll { $0.id == id } }
    }
}
