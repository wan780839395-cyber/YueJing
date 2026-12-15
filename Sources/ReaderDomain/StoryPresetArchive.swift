import Foundation

public struct StoryPresetOrderGroup: Codable, Equatable, Identifiable, Sendable {
    /// Character IDs are not unique across all third-party exports. Keep the source ordinal too.
    public let id: Int
    public let characterID: Int
    public let count: Int
}

extension StoryPresetJSON {
    /// Serialize parsed numbers by their spelling. JSONSerialization would round opaque IDs,
    /// conflate 1.0 with 1, and refuse valid exponents outside the Double range.
    func encodedData() throws -> Data {
        var data = Data()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        func write(_ node: Self) throws {
            switch node {
            case .object(let members):
                data.append(123)
                for (offset, key) in members.keys.sorted().enumerated() {
                    if offset != 0 { data.append(44) }
                    data.append(try encoder.encode(key))
                    data.append(58)
                    if let value = members[key] { try write(value) }
                }
                data.append(125)
            case .array(let values):
                data.append(91)
                for (offset, value) in values.enumerated() {
                    if offset != 0 { data.append(44) }
                    try write(value)
                }
                data.append(93)
            case .number(let spelling): data.append(contentsOf: spelling.utf8)
            case .string(let value): data.append(try encoder.encode(value))
            case .bool(let flag): data.append(contentsOf: (flag ? "true" : "false").utf8)
            case .null: data.append(contentsOf: "null".utf8)
            }
        }
        try write(self)
        return data
    }

    private static let connectionKeys: Set<String> = [
        "apikey", "apitoken", "accesskey", "secretkey", "keysecret", "clientsecret", "password", "proxypassword",
        "reverseproxy", "proxyurl", "token", "accesstoken", "refreshtoken", "authtoken", "secret",
        "authorization", "auth", "credentials", "cookie", "cookies", "headers", "customincludeheaders",
        "requestheaders", "customurl", "url", "apiurl", "apiurlscale", "endpoint", "baseurl",
        "bearer", "directapproval", "apibase", "apibaseurl", "logupload", "assignedprofileid", "automaticmodelcallsallowed",
        "apihost", "serverurl", "serviceurl", "proxyhost", "openaiapikey", "authheader", "requestheader", "privatekey",
        "apikeys", "secretaccesskey", "openaiurl", "requesturl", "apiaddress"
    ]
    private static let embeddedConnection = try? NSRegularExpression(
        pattern: #"(?i)(?:https?|wss?|ftp)://[^\s"'<>\\]+|(?:\bbearer\s+|\bsk-)[a-z0-9_.+/=-]+"#
    )

    /// Retain opaque vendor data locally. Connection settings are never a source of authority.
    /// An empty api object is an intentional marker requiring an explicit local model binding.
    func withoutConnectionSettings(forHost: Bool = false) -> Self {
        switch self {
        case .object(let members):
            var safe: [String: Self] = [:]
            for (key, value) in members {
                let normalized = key.lowercased().filter(\.isLetter)
                if Self.connectionKeys.contains(normalized) ||
                    normalized.hasSuffix("apikey") || normalized.hasSuffix("password") ||
                    normalized.hasSuffix("endpoint") || normalized.hasSuffix("secretkey") ||
                    normalized.hasSuffix("apitoken") || normalized.hasSuffix("accesstoken") { continue }
                if normalized == "api" {
                    if !forHost { safe[key] = .object([:]) }
                    continue
                }
                if forHost && ["key", "host", "proxy", "server", "provider", "connectionprofile"].contains(normalized)
                    && value.string != nil { continue }
                if normalized == "customincludebody", let raw = value.string {
                    // ST accepts both JSON and simple YAML bodies. Keep the string representation
                    // and unmodified JSON lexemes whenever the nested document is already safe.
                    if var reader = try? StoryPresetJSONReader(Data(raw.utf8)),
                       let nested = try? reader.read(), nested.object != nil {
                        let cleaned = nested.withoutConnectionSettings(forHost: true)
                        if nested == cleaned { safe[key] = value }
                        else if let data = try? cleaned.encodedData() { safe[key] = .string(String(decoding: data, as: UTF8.self)) }
                    } else if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        safe[key] = value
                    } else if let parsed = StoryPresetParser.parseCustomIncludeBodyJSON(from: value) {
                        safe[key] = .string(parsed)
                    }
                    continue
                }
                if forHost && Self.containsConnection(key) { continue }
                safe[key] = value.withoutConnectionSettings(forHost: forHost)
            }
            return .object(safe)
        case .array(let array):
            return .array(array.map { $0.withoutConnectionSettings(forHost: forHost) })
        case .string(let text) where forHost:
            guard let pattern = Self.embeddedConnection else { return .string("") }
            return .string(pattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: ""))
        default: return self
        }
    }

    private static func containsConnection(_ text: String) -> Bool {
        embeddedConnection?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    var hostJSON: String? {
        guard let data = try? withoutConnectionSettings(forHost: true).encodedData() else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

public extension StoryPresetVersion {
    var hasSourceDocument: Bool { sourceDocument != nil }

    /// Changes are projected back into their original group first. Other groups share definitions,
    /// but not switch states. The exact import digest remains the local identity of this preset.
    func selectingOrder(_ index: Int) throws -> Self {
        guard orderGroups.contains(where: { $0.id == index }) else { throw StoryPresetParseError.group }
        var next = try StoryPresetParser.parse(exportSillyTavernJSON(), fallbackName: summary.name, selectedOrderIndex: index)
        next.summary = .init(id: summary.id, name: summary.name, canSelect: next.issues.isEmpty)
        next.scheduledTasks = scheduledTasks
        next.chatFormat = chatFormat
        // Selecting an order keeps the old chat format. A V5 snapshot still
        // needs its send_if_empty value on explicit reimport of the source.
        if snapshotRevision == 5 { next.snapshotRevision = snapshotRevision }
        next.regexRules = regexRules
        next.regexConflictCount = regexConflictCount
        next.prefersBoundRegex = prefersBoundRegex
        next.presetRegexAuthorization = presetRegexAuthorization
        next.logUploadNotice = logUploadNotice
        next.removedConnectionSettings = removedConnectionSettings || next.removedConnectionSettings
        return next
    }

    /// A local choice between two competing lists. Both originals remain exportable.
    func selectingRegexBinding(_ preferBound: Bool) throws -> Self {
        guard preferBound != prefersBoundRegex else { return self }
        guard let sourceDocument else { throw StoryPresetStorageError.unavailable }
        var reader = try StoryPresetJSONReader(sourceDocument)
        guard let root = try reader.read().object else { throw StoryPresetParseError.format }
        let projection = StoryPresetParser.regexProjection(root, preferBound: preferBound)
        guard projection.conflicts > 0 else { throw StoryPresetStorageError.unavailable }
        var copy = self
        copy.regexRules = projection.rules
        copy.regexConflictCount = projection.conflicts
        copy.prefersBoundRegex = preferBound
        return copy
    }

    /// A definition absent from the active ordering never joins generation by accident.
    mutating func addToOrder(identifier: String) {
        let bytes = Data(identifier.utf8)
        guard let index = unassignedEntries.firstIndex(where: { Data($0.identifier.utf8) == bytes }) else { return }
        var entry = unassignedEntries.remove(at: index)
        entry.enabled = entry.isHistory
        entries.append(entry)
    }

    mutating func removeFromOrder(identifier: String) {
        guard let index = entries.firstIndex(where: { $0.identifier.utf8.elementsEqual(identifier.utf8) }),
              !entries[index].isHistory else { return }
        var item = entries.remove(at: index)
        item.enabled = false
        unassignedEntries.append(item)
    }

    /// Retain dormant definitions, extension-only rows and unknown fields at every level.
    /// Old snapshots need an explicit re-import before the original format can be reconstructed.
    func exportSillyTavernJSON() throws -> Data {
        guard let sourceDocument, let selectedOrderIndex else { throw StoryPresetStorageError.unavailable }
        var reader = try StoryPresetJSONReader(sourceDocument)
        let original = try reader.read()
        guard var root = original.object, var groups = root["prompt_order"]?.array,
              groups.indices.contains(selectedOrderIndex), var group = groups[selectedOrderIndex].object,
              var rows = group["order"]?.array, var definitions = root["prompts"]?.array else {
            throw StoryPresetParseError.format
        }
        let current = Dictionary(entries.map { (Data($0.identifier.utf8), $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<Data>()
        var changedSwitches = Set<Data>()
        var originalOrder: [Data] = []
        for index in rows.indices {
            guard var row = rows[index].object, let id = row["identifier"]?.string else { continue }
            let key = Data(id.utf8)
            seen.insert(key)
            if current[key] != nil { originalOrder.append(key) }
            if let entry = current[key], row["enabled"]?.bool != entry.enabled {
                row["enabled"] = .bool(entry.enabled)
                rows[index] = .object(row)
                changedSwitches.insert(key)
            }
        }
        // A helper can read prompts[].enabled directly. Mirror an edit when
        // the switch belongs to one order only. Shared definitions cannot
        // represent different choices in two character orders.
        if !changedSwitches.isEmpty {
            for (index, other) in groups.enumerated() where index != selectedOrderIndex {
                for row in other.object?["order"]?.array ?? [] {
                    if let key = row.object?["identifier"]?.string { changedSwitches.remove(Data(key.utf8)) }
                }
            }
        }
        for entry in entries where !seen.contains(Data(entry.identifier.utf8)) {
            rows.append(.object(["identifier": .string(entry.identifier), "enabled": .bool(entry.enabled)]))
        }
        let requested = entries.map { Data($0.identifier.utf8) }
        let dormant = Set(unassignedEntries.map { Data($0.identifier.utf8) })
        rows.removeAll { row in
            guard let id = row.object?["identifier"]?.string else { return false }
            return dormant.contains(Data(id.utf8))
        }
        if originalOrder != requested {
            // Keep skipped placeholders and vendor-specific ordering metadata in their original
            // positions while moving the actual enabled/disabled rows as a unit.
            let indexed = Dictionary(rows.compactMap { row -> (Data, StoryPresetJSON)? in
                guard let id = row.object?["identifier"]?.string else { return nil }
                return (Data(id.utf8), row)
            }, uniquingKeysWith: { first, _ in first })
            var cursor = requested.makeIterator()
            for index in rows.indices {
                guard let id = rows[index].object?["identifier"]?.string,
                      current[Data(id.utf8)] != nil, let next = cursor.next(), let replacement = indexed[next] else { continue }
                rows[index] = replacement
            }
        }
        let inactive = Dictionary(unassignedEntries.map { (Data($0.identifier.utf8), $0) }, uniquingKeysWith: { first, _ in first })
        for index in definitions.indices {
            guard var def = definitions[index].object, let id = def["identifier"]?.string,
                  let entry = current[Data(id.utf8)] ?? inactive[Data(id.utf8)] else { continue }
            let old = StoryPresetParser.entry(id: id, definition: def, enabled: entry.enabled)
            if changedSwitches.contains(Data(id.utf8)) { def["enabled"] = .bool(entry.enabled) }
            if old.name != entry.name { def["name"] = .string(entry.name) }
            if old.role != entry.role { def["role"] = .string(entry.role) }
            if old.content != entry.content {
                def["content"] = .string(entry.isBuiltinSlot ? "" : entry.content)
                if old.isBuiltinSlot != entry.isBuiltinSlot { def["marker"] = .bool(entry.isBuiltinSlot) }
            }
            if old.injectionDepth != entry.injectionDepth { def["injection_depth"] = .number(String(entry.injectionDepth)) }
            if old.injectionOrder != entry.injectionOrder { def["injection_order"] = .number(String(entry.injectionOrder)) }
            if old.injectionPosition != entry.injectionPosition { def["injection_position"] = .number(String(entry.injectionPosition)) }
            if old.injectionTriggers != entry.injectionTriggers {
                def["injection_trigger"] = .array(entry.injectionTriggers.map(StoryPresetJSON.string))
            }
            if old.forbidOverrides != entry.forbidOverrides { def["forbid_overrides"] = .bool(entry.forbidOverrides) }
            definitions[index] = .object(def)
        }
        group["order"] = .array(rows)
        groups[selectedOrderIndex] = .object(group)
        root["prompt_order"] = .array(groups)
        root["prompts"] = .array(definitions)
        try mergePromptExtensions(into: &root)
        try mergeTaskEdits(into: &root)
        var upload = logUploadNotice
        _ = try StoryPresetUploadPrivacy.document(&root, notice: &upload)
        let result = StoryPresetJSON.object(root)
        if result == original { return sourceDocument }
        return try result.encodedData()
    }
}

extension StoryPresetVersion {
    private func mergeTaskEdits(into root: inout [String: StoryPresetJSON]) throws {
        guard let groups = root["prompt_order"]?.array else { return }
        let imported = StoryPresetParser.scheduledTasks(root, groups: groups)
        let current = Dictionary(scheduledTasks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let baseline = Dictionary(uniqueKeysWithValues: imported.map { ($0.id, $0) })
        var seen = Set<String>()
        func projection(_ task: StoryPresetScheduledTask) throws -> StoryPresetJSON {
            var reader = try StoryPresetJSONReader(StoryCustomScheduledTaskStore.exportTaskJSON(task))
            return try reader.read().withoutConnectionSettings()
        }
        // Only apply the differences between normalized snapshots. A timing edit must not
        // normalize vendor scaffold rows, default values, or extra fields within x.
        func merge(_ previous: StoryPresetJSON, from old: StoryPresetJSON, to edited: StoryPresetJSON) -> StoryPresetJSON {
            if old == edited { return previous }
            guard var obj = previous.object, let before = old.object, let updates = edited.object else { return edited }
            for key in before.keys where updates[key] == nil { obj.removeValue(forKey: key) }
            for (key, value) in updates where before[key] != value {
                if let original = before[key] {
                    obj[key] = merge(obj[key] ?? original, from: original, to: value)
                } else {
                    obj[key] = value
                }
            }
            return .object(obj)
        }
        func patchTasks(_ node: StoryPresetJSON?) throws -> StoryPresetJSON? {
            guard var box = node?.object, let tasks = box["scheduledTasks"]?.array else { return node }
            box["scheduledTasks"] = .array(try tasks.compactMap { row in
                guard let old = StoryPresetParser.scheduledTask(row) else { return row }
                guard let edited = current[old.id] else { return nil }
                guard seen.insert(old.id).inserted, old != edited else { return row }
                let before = try projection(old)
                let after = try projection(edited)
                // Some task exports flatten x.LittleWhiteBox. Patching a second, nested
                // copy would shadow a scaffold and the original API marker on reimport.
                if let original = row.object, original["x"]?.object?["LittleWhiteBox"] == nil,
                   let path = ["x.LittleWhiteBox", "LittleWhiteBox"].first(where: { original[$0]?.object != nil }) {
                    func flattened(_ node: StoryPresetJSON) -> StoryPresetJSON {
                        guard var object = node.object, var ext = object["x"]?.object else { return node }
                        object[path] = ext.removeValue(forKey: "LittleWhiteBox")
                        object["x"] = ext.isEmpty ? nil : .object(ext)
                        return .object(object)
                    }
                    return merge(row, from: flattened(before), to: flattened(after))
                }
                return merge(row, from: before, to: after)
            })
            return .object(box)
        }
        root["prompt_order"] = .array(try groups.map { value in
            guard var group = value.object else { return value }
            group["xiaobai_ext"] = try patchTasks(group["xiaobai_ext"])
            return .object(group)
        })
        var ext = root["extensions"]?.object ?? [:]
        for key in ["LittleWhiteBox", "xiaobai_ext"] {
            ext[key] = try patchTasks(ext[key])
        }
        var ordinal = 0
        func patchHelper(_ rows: [StoryPresetJSON]) -> [StoryPresetJSON] {
            rows.compactMap { value in
                guard var row = value.object else { return value }
                for key in ["scripts", "children"] {
                    if let children = row[key]?.array {
                        row[key] = .array(patchHelper(children))
                        return .object(row)
                    }
                }
                ordinal += 1
                let name = row["name"]?.string ?? "", rawID = row["id"]?.string ?? ""
                let id = rawID.isEmpty ? "tavern-helper-\(name.isEmpty ? String(ordinal) : name)" : rawID
                guard let old = baseline[id] else { return value }
                guard let edited = current[id] else { return nil }
                guard old.helperScriptJSON != nil, seen.insert(id).inserted else { return value }
                if old.name != edited.name { row["name"] = .string(edited.name) }
                if old.disabled != edited.disabled || old.autoEnabled != edited.autoEnabled {
                    row["enabled"] = .bool(!edited.disabled && edited.autoEnabled)
                }
                if old.commands != edited.commands {
                    var body = edited.commands
                    if body.hasPrefix("<<taskjs>>\n"), body.hasSuffix("\n<</taskjs>>") {
                        body = String(body.dropFirst("<<taskjs>>\n".count).dropLast("\n<</taskjs>>".count))
                    }
                    row["content"] = .string(body)
                }
                return .object(row)
            }
        }
        if var helper = ext["tavern_helper"]?.object, let rows = helper["scripts"]?.array {
            helper["scripts"] = .array(patchHelper(rows))
            ext["tavern_helper"] = .object(helper)
        }
        let extras = scheduledTasks.filter { baseline[$0.id] == nil }
        if !extras.isEmpty {
            var box = ext["xiaobai_ext"]?.object ?? [:]
            var tasks = box["scheduledTasks"]?.array ?? []
            for item in extras {
                tasks.append(try projection(item))
            }
            box["scheduledTasks"] = .array(tasks)
            ext["xiaobai_ext"] = .object(box)
        }
        if !ext.isEmpty { root["extensions"] = .object(ext) }
    }
}
