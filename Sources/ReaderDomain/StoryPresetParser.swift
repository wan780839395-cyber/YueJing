import CryptoKit
import Foundation

public struct StoryPresetSummary: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let canSelect: Bool
}

public struct StoryPresetVersion: Codable, Equatable, Sendable {
    public let summary: StoryPresetSummary
    public var entries: [StoryPresetEntry]
    public let issues: [String]
    public let parameters: [String: String]
    public let ignoredFields: [String]
    public let regexRules: [StoryRegexRule]
    // On explicit re-import, replace pre-editor projections once; never reset an edited snapshot.
    var snapshotRevision = 2
}

extension StoryPresetVersion {
    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(summary: try fields.decode(StoryPresetSummary.self, forKey: .summary),
                  entries: try fields.decode([StoryPresetEntry].self, forKey: .entries),
                  issues: try fields.decode([String].self, forKey: .issues),
                  parameters: try fields.decode([String: String].self, forKey: .parameters),
                  ignoredFields: try fields.decode([String].self, forKey: .ignoredFields),
                  regexRules: try fields.decodeIfPresent([StoryRegexRule].self, forKey: .regexRules) ?? [])
        snapshotRevision = try fields.decodeIfPresent(Int.self, forKey: .snapshotRevision) ?? 0
    }
}

/// Inspection data, not executable rules: preserve ST pattern syntax and placement restrictions.
public struct StoryRegexRule: Codable, Equatable, Sendable {
    public enum Stage: String, Codable, Sendable { case source, promptHistory, display }
    public let name: String
    public let pattern: String
    public let replacement: String
    public let enabled: Bool
    public let stages: [Stage]
    public let placement: [Int]
    public let minDepth: Int?
    public let maxDepth: Int?

    public init(
        name: String,
        pattern: String,
        replacement: String,
        enabled: Bool,
        stages: [Stage],
        placement: [Int],
        minDepth: Int? = nil,
        maxDepth: Int? = nil
    ) {
        self.name = name
        self.pattern = pattern
        self.replacement = replacement
        self.enabled = enabled
        self.stages = stages
        self.placement = placement
        self.minDepth = minDepth
        self.maxDepth = maxDepth
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            name: try c.decode(String.self, forKey: .name),
            pattern: try c.decode(String.self, forKey: .pattern),
            replacement: try c.decode(String.self, forKey: .replacement),
            enabled: try c.decode(Bool.self, forKey: .enabled),
            stages: try c.decode([Stage].self, forKey: .stages),
            placement: try c.decode([Int].self, forKey: .placement),
            minDepth: try c.decodeIfPresent(Int.self, forKey: .minDepth),
            maxDepth: try c.decodeIfPresent(Int.self, forKey: .maxDepth)
        )
    }
}

// The editor round-trips ordinary entry fields. Give host slots an editable spelling,
// but never reinterpret matching literal text on import or legacy snapshot decode.
enum StoryPresetSlot: String, Sendable {
    case worldInfoBefore, worldInfoAfter, personaDescription, charDescription, charPersonality, scenario, dialogueExamples
    var template: String { "{{\(rawValue)}}" }
}

public struct StoryPresetEntry: Codable, Equatable, Sendable {
    public let identifier: String
    public let name: String
    public let role: String
    public let enabled: Bool
    public let content: String
    public let isHistory: Bool
    public let injectionPosition: Int
    public let injectionDepth: Int
    public let injectionOrder: Int
    let isBuiltinSlot: Bool
    var slot: StoryPresetSlot? { isBuiltinSlot ? StoryPresetSlot(rawValue: identifier) : nil }

    public init(identifier: String, name: String = "", role: String, enabled: Bool, content: String,
                isHistory: Bool, injectionPosition: Int = 0, injectionDepth: Int = 4, injectionOrder: Int = 100,
                isBuiltinSlot: Bool? = nil) {
        self.isBuiltinSlot = isBuiltinSlot ?? (StoryPresetSlot(rawValue: identifier)?.template == content)
        self.identifier = identifier
        self.name = name
        self.role = role
        self.enabled = enabled
        self.content = content
        self.isHistory = isHistory
        self.injectionPosition = injectionPosition
        self.injectionDepth = injectionDepth
        self.injectionOrder = injectionOrder
    }

    // Snapshots saved before depth injection contained only relative entries.
    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(identifier: try fields.decode(String.self, forKey: .identifier),
                  name: try fields.decodeIfPresent(String.self, forKey: .name) ?? "",
                  role: try fields.decode(String.self, forKey: .role),
                  enabled: try fields.decode(Bool.self, forKey: .enabled),
                  content: try fields.decode(String.self, forKey: .content),
                  isHistory: try fields.decode(Bool.self, forKey: .isHistory),
                  injectionPosition: try fields.decodeIfPresent(Int.self, forKey: .injectionPosition) ?? 0,
                  injectionDepth: try fields.decodeIfPresent(Int.self, forKey: .injectionDepth) ?? 4,
                  injectionOrder: try fields.decodeIfPresent(Int.self, forKey: .injectionOrder) ?? 100,
                  isBuiltinSlot: try fields.decodeIfPresent(Bool.self, forKey: .isBuiltinSlot) ?? false)
    }
}

/// Offline ST 1.12.12 Chat Completion subset. Entries are inspection data, not a
/// partially usable request. Only `canSelect` permits later use of the active rows.
enum StoryPresetParser {
    private typealias Object = [String: StoryPresetJSON]
    private static let builtins: Set<String> = [
        "main", "nsfw", "jailbreak", "enhanceDefinitions", "dialogueExamples", "worldInfoBefore",
        "worldInfoAfter", "charDescription", "charPersonality", "personaDescription", "scenario"
    ]
    private static let ignoredKeys: Set<String> = [
        "custom_url", "reverse_proxy", "proxy_password", "api_key", "api_url_scale", "custom_include_headers",
        "name", "show_external_models", "openai_model", "custom_model", "new_chat_prompt", "continue_nudge_prompt",
        "squash_system_messages", "wrap_in_quotes", "send_if_empty", "custom_include_body", "custom_exclude_body",
        "names_behavior", "n", "bias_preset_selected", "chat_completion_source"
    ]

    static func parse(_ data: Data, fallbackName: String) throws -> StoryPresetVersion {
        var reader = try StoryPresetJSONReader(data)
        guard let root = try reader.read().object,
              root["spec"]?.string?.hasPrefix("chara_card") != true,
              root["first_mes"] == nil, root["entries"] == nil,
              let prompts = root["prompts"]?.array, let groups = root["prompt_order"]?.array else {
            throw StoryPresetParseError.format
        }
        guard prompts.count <= 16_384, groups.count <= 4096 else { throw StoryPresetParseError.limit }
        // ST identifier lookup is exact; Swift String equality folds canonically equivalent spellings.
        var definitions = [Data: Object]()
        for prompt in prompts {
            guard let obj = prompt.object, let id = identifier(obj),
                  definitions.updateValue(obj, forKey: Data(id.utf8)) == nil else {
                throw StoryPresetParseError.definition
            }
        }
        let rows = try globalOrder(groups)
        var issues: [String] = [], parameters: [String: String] = [:], ignored: [String] = []
        inspectSettings(root, issues: &issues, parameters: &parameters, ignored: &ignored)
        var entries: [StoryPresetEntry] = [], seen: Set<Data> = []
        for (index, item) in rows.enumerated() {
            guard let row = item.object, let id = identifier(row),
                  let enabled = row["enabled"]?.bool, seen.insert(Data(id.utf8)).inserted else {
                throw StoryPresetParseError.order
            }
            let definition = definitions[Data(id.utf8)]
            let history = id == "chatHistory"
            let text = definition?["content"]?.string ?? ""
            let rawRole = definition?["role"]
            let role = blank(rawRole) ? "system" : (rawRole?.string ?? "")
            let knownRole = ["system", "assistant", "user"].contains(role)
            let slot = definition.flatMap { def in
                blank(def["content"]) && def["marker"]?.bool == true ? StoryPresetSlot(rawValue: id) : nil
            }
            if slot == nil, !history, let definition, isPlaceholder(definition, id: id, enabled: enabled) { continue }
            entries.append(.init(identifier: id, name: definition?["name"]?.string ?? "", role: history || !knownRole ? "" : role,
                                 enabled: enabled, content: slot?.template ?? (history ? "" : text), isHistory: history,
                                 injectionPosition: definition?["injection_position"]?.integer ?? 0,
                                 injectionDepth: definition?["injection_depth"]?.integer ?? 4,
                                 injectionOrder: definition?["injection_order"]?.integer ?? 100, isBuiltinSlot: slot != nil))
            guard enabled else { continue }
            let location = "所选排序第 \(index + 1) 项："
            guard let definition else {
                issues.append(location + "找不到启用项的定义。")
                continue
            }
            if let position = definition["injection_position"], !isNull(position), position.integer != 0 && position.integer != 1 {
                issues.append(location + "注入位置必须为 0 或 1。")
            }
            if let depth = definition["injection_depth"], !isNull(depth), (depth.integer ?? -1) < 0 {
                issues.append(location + "注入深度必须为非负整数。")
            }
            if let order = definition["injection_order"], !isNull(order), order.integer == nil {
                issues.append(location + "注入顺序必须为整数。")
            }
            if history {
                if definition["marker"]?.bool != true || !emptyHistoryBody(definition["content"]) {
                    issues.append(location + "chatHistory 必须是无正文的历史标记。")
                }
            } else {
                if let marker = definition["marker"], !isNull(marker), marker.bool == nil { issues.append(location + "marker 必须为布尔值。") }
                if !knownRole || (slot == nil && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                    issues.append(location + "角色不支持或缺少正文。")
                }
            }
        }
        if !entries.contains(where: { $0.isHistory && $0.enabled }) {
            issues.append("chatHistory 缺失或未启用。")
        }
        let id = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let name = displayName(root["name"]?.string) ?? displayName(fallbackName) ?? "未命名预设"
        return .init(summary: .init(id: id, name: name, canSelect: issues.isEmpty), entries: entries,
                     issues: issues, parameters: parameters, ignoredFields: ignored, regexRules: regexRules(root))
    }

    private static func blank(_ value: StoryPresetJSON?) -> Bool {
        emptyHistoryBody(value) || value?.string?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true
    }

    private static func isPlaceholder(_ definition: Object, id: String, enabled: Bool) -> Bool {
        // Known slot identifiers must not silently hide a malformed marker flag.
        if StoryPresetSlot(rawValue: id) != nil, let marker = definition["marker"], !isNull(marker), marker.bool == nil { return false }
        // Other empty markers have no local source. Keep disabled ordinary rows.
        if blank(definition["content"]) { return enabled || definition["marker"]?.bool == true }
        guard enabled else { return false }
        guard !builtins.contains(id), absentOrFalse(definition["system_prompt"]),
              definition["injection_position"] == nil || definition["injection_position"]?.integer == 0 else { return false }
        // Nonempty built-in/system prompts are literal, even if their body looks like a separator.
        guard let body = definition["content"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              let first = body.first, "-=_─━".contains(first), body.count >= 3 else { return false }
        return body.allSatisfy { $0 == first }
    }

    private static func regexRules(_ root: Object) -> [StoryRegexRule] {
        let scripts = root["extensions"]?.object?["regex_scripts"]?.array ?? []
        return scripts.compactMap { item in
            guard let rule = item.object, let pattern = rule["findRegex"]?.string, !pattern.isEmpty,
                  let replacement = rule["replaceString"]?.string else { return nil }
            for key in ["disabled", "promptOnly", "markdownOnly"] where rule[key] != nil && rule[key]?.bool == nil {
                return nil
            }
            var stages: [StoryRegexRule.Stage] = []
            if rule["promptOnly"]?.bool == true { stages.append(.promptHistory) }
            if rule["markdownOnly"]?.bool == true { stages.append(.display) }
            // Neither flag means a source edit in ST, not a display or history filter.
            if stages.isEmpty { stages.append(.source) }
            let placement = rule["placement"]?.array?.compactMap(\.integer) ?? []
            let minDepth = rule["minDepth"]?.integer
            let maxDepth = rule["maxDepth"]?.integer
            return .init(name: displayName(rule["scriptName"]?.string) ?? "未命名规则", pattern: pattern,
                         replacement: replacement, enabled: rule["disabled"]?.bool != true,
                         stages: stages, placement: placement, minDepth: minDepth, maxDepth: maxDepth)
        }
    }

    private static func identifier(_ obj: Object) -> String? {
        guard let id = obj["identifier"]?.string,
              !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return id
    }

    private static func displayName(_ value: String?) -> String? {
        guard let value else { return nil }
        let scalars = value.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let name = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    private static func globalOrder(_ groups: [StoryPresetJSON]) throws -> [StoryPresetJSON] {
        let parsed = try groups.map { group -> (id: Int, object: Object) in
            guard let obj = group.object, let id = obj["character_id"]?.integer else { throw StoryPresetParseError.group }
            return (id, obj)
        }
        let globals = parsed.filter { $0.id == 100001 }
        let order: [StoryPresetJSON]
        if let global = globals.first {
            guard globals.count == 1, let rows = global.object["order"]?.array else { throw StoryPresetParseError.group }
            order = rows // Never replace a malformed or explicitly empty canonical group.
        } else {
            let orders = try parsed.map { group -> [StoryPresetJSON] in
                guard let rows = group.object["order"]?.array else { throw StoryPresetParseError.group }
                return rows
            }.filter { !$0.isEmpty }
            guard orders.count == 1 else { throw StoryPresetParseError.fallbackGroup }
            order = orders[0]
        }
        guard order.count <= 16_384 else { throw StoryPresetParseError.limit }
        return order
    }

    private static func isNull(_ value: StoryPresetJSON) -> Bool {
        if case .null = value { return true }
        return false
    }

    private static func absentOrFalse(_ value: StoryPresetJSON?) -> Bool {
        guard let value else { return true }
        if case .null = value { return true }
        return value.bool == false
    }

    private static func emptyHistoryBody(_ value: StoryPresetJSON?) -> Bool {
        if case .null? = value { return true }
        return value == nil || value?.string == ""
    }

    private static func inspectSettings(_ root: Object, issues: inout [String], parameters: inout [String: String],
                                        ignored: inout [String]) {
        var hasUnknownFields = false
        for key in root.keys.sorted() where key != "prompts" && key != "prompt_order" {
            guard let value = root[key] else { continue }
            let wireKey = key == "openai_max_tokens" ? "max_tokens" : key
            if key != "max_tokens", StoryPresetSampling.supports(wireKey) {
                if isNull(value) { continue }
                if case let .number(raw) = value, StoryPresetSampling.value(for: wireKey, raw: raw) != nil {
                    parameters[wireKey] = raw
                } else { issues.append("\(key)：参数类型或范围无效。") }
            } else if ignoredKeys.contains(key) {
                ignored.append(key) // Never copy connection, header, or model values.
            } else if key != "extensions" {
                hasUnknownFields = true // Arbitrary field names can themselves contain private data.
            }
        }
        if hasUnknownFields { ignored.append("其他未知字段") }
    }
}

// One numeric allowlist for both import and the request boundary (including decoded snapshots).
enum StoryPresetSampling {
    private static let decimals: [String: ClosedRange<Double>] = [
        "temperature": 0...2, "top_p": 0...1, "presence_penalty": -2...2, "frequency_penalty": -2...2,
        "top_a": 0...1, "min_p": 0...1, "repetition_penalty": 0...Double.greatestFiniteMagnitude
    ]
    private static let integers: [String: ClosedRange<Int>] = [
        "max_tokens": 1...2_147_483_647, "top_k": 0...Int.max, "seed": Int.min...Int.max
    ]
    static func supports(_ key: String) -> Bool { decimals[key] != nil || integers[key] != nil }

    static func value(for key: String, raw: String) -> NSNumber? {
        if let range = integers[key], let n = Int(raw), range.contains(n) { return NSNumber(value: n) }
        if let range = decimals[key], let n = Double(raw), n.isFinite, range.contains(n) { return NSNumber(value: n) }
        return nil
    }
}
