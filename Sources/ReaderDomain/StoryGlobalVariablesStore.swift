import Foundation

/// Global player variables are a separate namespace from session variables and Keychain settings.
public enum StoryGlobalVariablesStore {
    /// Publish only the fact of a change. Observers read the current values after
    /// the writer releases its lock. Isolated test suites cannot refresh the UI.
    public static let didChangeNotification = Notification.Name("story.tavern.globalVariables.changed")
    private static let key = "story.tavern.globalVariables.v1"
    private static let lock = NSLock()
    private static func snapshot(_ defaults: UserDefaults) -> [String: String] {
        defaults.dictionary(forKey: key) as? [String: String] ?? [:]
    }
    public static func load(defaults: UserDefaults = .standard) -> [String: String] { lock.withLock { snapshot(defaults) } }
    private static func notify(_ defaults: UserDefaults) {
        guard defaults === UserDefaults.standard else { return }
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
    }

    public static func save(_ values: [String: String], defaults: UserDefaults = .standard) {
        let changed = lock.withLock {
            guard snapshot(defaults) != values else { return false }
            defaults.set(values, forKey: key)
            return true
        }
        if changed { notify(defaults) }
    }
    public static func get(_ name: String, defaults: UserDefaults = .standard) -> String? { load(defaults: defaults)[name] }
    public static func set(_ value: String?, forKey name: String, defaults: UserDefaults = .standard) {
        _ = update(name, defaults) { _ in value }
    }
    public static func apply(_ addition: StoryVariableAddition, forKey name: String, defaults: UserDefaults = .standard) -> String {
        update(name, defaults) { addition.applying(to: $0) } ?? ""
    }
    private static func update(_ name: String, _ defaults: UserDefaults, transform: (String?) -> String?) -> String? {
        let (result, changed) = lock.withLock {
            var values = snapshot(defaults)
            let value = transform(values[name])
            guard values[name] != value else { return (value, false) }
            values[name] = value
            defaults.set(values, forKey: key)
            return (value, true)
        }
        if changed { notify(defaults) }
        return result
    }
    public static func clear(defaults: UserDefaults = .standard) {
        let changed = lock.withLock {
            let hadValues = !snapshot(defaults).isEmpty
            defaults.removeObject(forKey: key)
            return hadValues
        }
        if changed { notify(defaults) }
    }
    public static func sharedKey(_ name: String, duringRewindOf id: UUID) -> Bool {
        let session = id.uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        return !name.lowercased().replacingOccurrences(of: "-", with: "").contains(session)
    }

    static func visible(_ input: [String: String], sessionID: UUID, rewinding: Bool) -> [String: String] {
        guard rewinding else { return input }
        return input.filter { sharedKey($0.key, duringRewindOf: sessionID) }
    }

    /// Both arguments are snapshots of the same set of visible keys. A missing
    /// key in the new snapshot is a deletion. Other pages keep their own edits.
    @discardableResult
    public static func mergeIfUnchanged(_ changes: [String: String], original: [String: String],
                                        defaults: UserDefaults = .standard) -> Bool {
        let outcome = lock.withLock {
            var latest = snapshot(defaults)
            var applied = true, changed = false
            for name in Set(original.keys).union(changes.keys) where changes[name] != original[name] {
                if latest[name] == changes[name] { continue }
                guard latest[name] == original[name] else { applied = false; continue }
                latest[name] = changes[name]
                changed = true
            }
            if changed { defaults.set(latest, forKey: key) }
            return (applied, changed)
        }
        if outcome.1 { notify(defaults) }
        return outcome.0
    }

}

public extension StoryVariableSnapshot {
    /// Full snapshot imports and deletions can originate in another sheet or
    /// the persistent browser. Only the destination branch UUID is announced.
    static let didReplaceNotification = Notification.Name("story.tavern.branchVariables.replaced")
}
