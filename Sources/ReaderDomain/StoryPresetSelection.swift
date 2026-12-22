import Foundation

/// Shared by the theater, the browser host, and the task panel. A nil explicit
/// request on the generation builder still means "send without a preset".
public enum StoryPresetSelection {
    public static func active(sessionPresetID: String?, defaults: UserDefaults = .standard) -> String? {
        active(sessionPresetID: sessionPresetID, globalID: defaults.string(forKey: "story.globalPresetID"),
               disabled: defaults.bool(forKey: "story.globalPresetDisabled"))
    }

    public static func active(sessionPresetID: String?, globalID: String?, disabled: Bool) -> String? {
        guard !disabled else { return nil }
        return nonempty(globalID) ?? nonempty(sessionPresetID)
    }

    /// A visible button is owned by the version in its panel. Never dispatch
    /// that button to a same-named task on a different preset.
    static func manual(panelID: String?, sessionPresetID: String?) -> String? {
        nonempty(panelID) ?? nonempty(sessionPresetID)
    }

    private static func nonempty(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }
}
