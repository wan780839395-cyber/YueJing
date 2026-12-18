import Foundation

// A prompt controller stores alternative bodies by prompt identifier, alongside
// its current selection and per-mode preferences. Its namespace is not fixed.
// Other extension namespaces, script trees and the source document stay native.
private extension StoryPresetJSON {
    func referencesPrompts(_ ids: Set<Data>) -> Bool {
        guard let values = object, !values.isEmpty else { return false }
        // A single key collision in a settings object does not make it a
        // prompt pack. Look for an actual identifier -> text dictionary.
        if values.allSatisfy({ $0.value.string != nil && ids.contains(Data($0.key.utf8)) }) { return true }
        return values.values.contains { $0.referencesPrompts(ids) }
    }

    func promptData() -> Self {
        switch self {
        case .object(let fields):
            var result: [String: Self] = [:]
            for (key, value) in fields {
                guard !["__proto__", "prototype", "constructor"].contains(key) else { continue }
                // These already have separate, permission-aware host projections.
                switch key.lowercased().filter(\.isLetter) {
                case "tavernhelper", "spreset", "regexscripts", "regexbinding", "presetallowedregex",
                     "toolbindings", "variables", "scheduledtasks", "scripts", "script", "javascript",
                     "private", "credentials", "connection", "connectionmanager", "customincludebody":
                    continue
                default: result[key] = value.promptData()
                }
            }
            return .object(result)
        case .array(let values): return .array(values.map { $0.promptData() })
        default: return self
        }
    }

    var promptProjection: Self { promptData().withoutConnectionSettings(forHost: true) }

    // Only rows with hidden data need a match. An edited anonymous row has
    // no stable identity. A unique, unchanged projection can still move.
    enum RowKey: Hashable {
        case id(String, Data)
        case anonymous(Data)
    }

    func rowKey() throws -> RowKey {
        for key in ["id", "identifier"] {
            guard let value = object?[key] else { continue }
            switch value {
            case .string(let id) where !id.isEmpty: return .id(key, try value.encodedData())
            case .number: return .id(key, try value.encodedData())
            default: continue
            }
        }
        return .anonymous(try encodedData())
    }

    func applyingVisibleChanges(from before: Self, to after: Self) throws -> Self {
        if before == after { return self }
        if self == before { return after }
        if let raw = array, let old = before.array, var edited = after.array, raw.count == old.count {
            let prior = try Dictionary(grouping: old.indices) { try old[$0].rowKey() }
            let next = try Dictionary(grouping: edited.indices) { try edited[$0].rowKey() }
            for i in old.indices where raw[i] != old[i] {
                let key = try old[i].rowKey()
                guard prior[key]?.count == 1, let matches = next[key], matches.count == 1 else {
                    throw StoryPresetStorageError.protectedExtensionEdit
                }
                let j = matches[0]
                edited[j] = try raw[i].applyingVisibleChanges(from: old[i], to: edited[j])
            }
            return .array(edited)
        }
        guard var original = object, let old = before.object, let edited = after.object else {
            throw StoryPresetStorageError.protectedExtensionEdit
        }
        for key in old.keys where edited[key] == nil {
            guard original[key] == old[key] else { throw StoryPresetStorageError.protectedExtensionEdit }
            original.removeValue(forKey: key)
        }
        for (key, value) in edited where old[key] != value {
            if let raw = original[key] {
                guard let prior = old[key] else { throw StoryPresetStorageError.protectedExtensionEdit }
                original[key] = try raw.applyingVisibleChanges(from: prior, to: value)
            } else {
                original[key] = value
            }
        }
        return .object(original)
    }
}

/// Keep the archive copy only for mixed fields. Fully private fields stay in
/// the source document. Validate edits before acknowledging a page write.
struct StoryPresetPromptField: Codable, Equatable, Sendable {
    let visible: String?
    let archive: String?

    init(raw: StoryPresetJSON, projected: StoryPresetJSON?) {
        guard let projected, let bytes = try? projected.encodedData(),
              (try? JSONSerialization.jsonObject(with: bytes, options: .fragmentsAllowed)) != nil else {
            visible = nil
            archive = nil
            return
        }
        if raw == projected {
            archive = nil
        } else if let original = try? raw.encodedData() {
            archive = String(decoding: original, as: UTF8.self)
        } else {
            visible = nil
            archive = nil
            return
        }
        visible = String(decoding: bytes, as: UTF8.self)
    }

    init(edit: StoryPresetJSON, replacing previous: Self?) throws {
        visible = String(decoding: try edit.encodedData(), as: UTF8.self)
        guard let previous else { archive = nil; return }
        guard let before = previous.visible else { throw StoryPresetStorageError.protectedExtensionEdit }
        guard let source = previous.archive else { archive = nil; return }
        var raw = try StoryPresetJSONReader(Data(source.utf8))
        var old = try StoryPresetJSONReader(Data(before.utf8))
        let merged = try raw.read().applyingVisibleChanges(from: old.read(), to: edit)
        archive = String(decoding: try merged.encodedData(), as: UTF8.self)
    }
}

extension StoryPresetVersion {
    private static func isConsoleExtensionNamespace(_ name: String) -> Bool {
        let lower = name.lowercased()
        let canonical = lower.filter(\.isLetter)
        switch canonical {
        case "tavernhelper", "spreset", "regexscripts", "regexbinding", "presetallowedregex",
             "toolbindings", "variables", "scheduledtasks", "scripts", "script", "javascript",
             "private", "credentials", "connection", "connectionmanager", "customincludebody", "logupload":
            return false
        default:
            return lower.contains("console") || lower.hasSuffix("_state") || lower.hasSuffix("_config")
                || lower == "catgod_oracle" || lower == "baibaitoolkit"
        }
    }

    mutating func capturePromptExtensions(from root: [String: StoryPresetJSON]) {
        let ids = Set((root["prompts"]?.array ?? []).compactMap { $0.object?["identifier"]?.string.map { Data($0.utf8) } })
        var captured: [String: [String: StoryPresetPromptField]] = [:]
        for (name, value) in root["extensions"]?.object ?? [:] {
            let consoleNamespace = Self.isConsoleExtensionNamespace(name)
            guard let original = value.object, consoleNamespace || value.referencesPrompts(ids),
                  let safe = StoryPresetJSON.object([name: value]).promptProjection.object?[name],
                  consoleNamespace || safe.referencesPrompts(ids), let fields = safe.object else { continue }
            captured[name] = original.reduce(into: [:]) { result, field in
                result[field.key] = StoryPresetPromptField(raw: field.value, projected: fields[field.key])
            }
        }
        promptExtensionFields = captured
    }

    public var promptExtensionsForHost: [String: Any] {
        (promptExtensionFields ?? [:]).mapValues { fields in
            fields.compactMapValues { field -> Any? in
                guard let visible = field.visible else { return nil }
                return try? JSONSerialization.jsonObject(with: Data(visible.utf8), options: .fragmentsAllowed)
            }
        }
    }

    /// The page supplies only changed fields. Never accept another namespace,
    /// an executable setting or a request to edit native permissions.
    public mutating func applyPromptExtensionChanges(_ patch: [String: Any]) throws {
        guard !patch.isEmpty else { return }
        guard var next = promptExtensionFields, JSONSerialization.isValidJSONObject(patch) else {
            throw StoryPresetStorageError.protectedExtensionEdit
        }
        var reader = try StoryPresetJSONReader(JSONSerialization.data(withJSONObject: patch))
        let changes = try reader.read()
        guard changes == changes.promptProjection, let spaces = changes.object else {
            throw StoryPresetStorageError.protectedExtensionEdit
        }
        for (name, value) in spaces {
            guard let updates = value.object else { throw StoryPresetStorageError.protectedExtensionEdit }
            var fields = next[name] ?? (Self.isConsoleExtensionNamespace(name) ? [:] : nil)
            guard var resolvedFields = fields else { throw StoryPresetStorageError.protectedExtensionEdit }
            for (key, field) in updates {
                resolvedFields[key] = try StoryPresetPromptField(edit: field, replacing: resolvedFields[key])
            }
            next[name] = resolvedFields
        }
        promptExtensionFields = next
    }

    func mergePromptExtensions(into root: inout [String: StoryPresetJSON]) throws {
        guard let changes = promptExtensionFields, !changes.isEmpty,
              var extensions = root["extensions"]?.object else { return }
        for (name, fields) in changes {
            var target = extensions[name]?.object ?? [:]
            for (key, field) in fields {
                guard let encoded = field.archive ?? field.visible else { continue }
                var reader = try StoryPresetJSONReader(Data(encoded.utf8))
                target[key] = try reader.read()
            }
            extensions[name] = .object(target)
        }
        root["extensions"] = .object(extensions)
    }
}
