import Foundation

/// Global player variables are a separate namespace from session variables and Keychain settings.
public enum StoryGlobalVariablesStore {
    private static let key = "story.tavern.globalVariables.v1"
    private static let lock = NSLock()
    private static func snapshot(_ defaults: UserDefaults) -> [String: String] {
        defaults.dictionary(forKey: key) as? [String: String] ?? [:]
    }
    public static func load(defaults: UserDefaults = .standard) -> [String: String] { lock.withLock { snapshot(defaults) } }
    public static func save(_ values: [String: String], defaults: UserDefaults = .standard) { lock.withLock { defaults.set(values, forKey: key) } }
    public static func get(_ name: String, defaults: UserDefaults = .standard) -> String? { load(defaults: defaults)[name] }
    public static func set(_ value: String?, forKey name: String, defaults: UserDefaults = .standard) {
        lock.withLock { var values = snapshot(defaults); values[name] = value; defaults.set(values, forKey: key) }
    }
    public static func clear(defaults: UserDefaults = .standard) { lock.withLock { defaults.removeObject(forKey: key) } }
    static func merge(_ updates: [String: String]) {
        guard !updates.isEmpty else { return }
        lock.withLock { UserDefaults.standard.set(snapshot(.standard).merging(updates) { _, new in new }, forKey: key) }
    }
}
