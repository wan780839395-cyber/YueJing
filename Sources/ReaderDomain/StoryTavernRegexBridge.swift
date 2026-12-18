import CryptoKit
import Foundation

/// Project active rules only. Script writes may replace session or global lists
/// cleanly without mutating imported card or preset archives.
/// A separate StoryCharacterRegexEdit handles the selected cast member's copy.
public struct StoryTavernRegexBridge: Sendable {
    public enum Failure: Error { case stale, unsupported, invalid }
    public enum Scope: String, Sendable { case session, global }

    public let sessionID: UUID
    public let scope: Scope
    public let originals: [StoryRegexRecord]
    private let records: [StoryRegexRecord]

    public init(records: [StoryRegexRecord], sessionID: UUID, scope: Scope = .session) {
        self.sessionID = sessionID
        self.scope = scope
        self.records = records.filter { $0.sessionID == nil || $0.sessionID == sessionID.uuidString }
        self.originals = switch scope {
        case .session: records.filter { $0.sessionID == sessionID.uuidString }
        case .global: records.filter { $0.sessionID == nil }
        }
    }

    public var revision: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(originals) else { return "" }
        return Data(SHA256.hash(data: data)).base64EncodedString()
    }

    public var rows: [[String: Any]] {
        records.map { rule in
            [
                "id": rule.id, "scope": rule.sessionID == nil ? "global" : "session", "native": true,
                "script_name": rule.name, "enabled": rule.enabled, "find_regex": rule.pattern,
                "replace_string": rule.replacement, "stages": [rule.stage.rawValue], "placement": [Int](),
                "priority": rule.priority
            ]
        }
    }

    public static func imported(_ rules: [StoryRegexRule], scope: String) -> [[String: Any]] {
        rules.enumerated().map { index, rule in
            var row: [String: Any] = [
                "id": "\(scope):\(index)", "scope": scope, "script_name": rule.name,
                "enabled": rule.enabled, "find_regex": rule.pattern, "replace_string": rule.replacement,
                "stages": rule.stages.map(\.rawValue), "placement": rule.placement, "trimStrings": rule.trimStrings,
                "substituteRegex": rule.substituteRegex, "run_on_edit": rule.runOnEdit == true, "tavern": rule.isScript
            ]
            row["empty_placement"] = rule.explicitEmptyPlacement
            row["min_depth"] = rule.minDepth
            row["max_depth"] = rule.maxDepth
            return row
        }
    }

    /// Rule IDs refer to the snapshot used by the caller.
    /// Strict mode rejects nonrepresentable options; lenient mode preserves SillyTavern
    /// script compatibility (e.g. global regex writes with `run_on_edit` / `source` / `max_depth`).
    public func replacement(_ changes: [[String: Any]], revision expected: String, lenient: Bool = false) throws -> [StoryRegexRecord] {
        guard !expected.isEmpty, expected == revision else { throw Failure.stale }
        let old = Dictionary(uniqueKeysWithValues: originals.map { ($0.id, $0) })
        var seen = Set<String>()
        var result = [StoryRegexRecord]()
        for (index, item) in changes.enumerated() {
            let id = item["id"] as? String ?? ""
            guard item["id"] == nil || item["id"] is String || item["id"] is NSNull else { throw Failure.invalid }
            if !lenient {
                guard id.isEmpty || (old[id] != nil && seen.insert(id).inserted) else { throw Failure.stale }
            } else if !id.isEmpty, old[id] != nil {
                guard seen.insert(id).inserted else { throw Failure.stale }
            }
            let itemScope = item["scope"] as? String
            let validScope: Bool = switch scope {
            case .session: ["session", "chat"].contains(itemScope ?? "session")
            case .global: itemScope == nil || itemScope == "global" || itemScope == "all"
            }
            if !lenient {
                guard validScope,
                      (item["placement"] as? [Int] ?? []).isEmpty,
                      (item["trimStrings"] as? [String] ?? []).isEmpty,
                      item["run_on_edit"] as? Bool != true, item["runOnEdit"] as? Bool != true,
                      (item["substituteRegex"] as? Int ?? 0) == 0,
                      (item["min_depth"] as? Int ?? -1) < 0, (item["max_depth"] as? Int ?? -1) < 0,
                      (item["minDepth"] as? Int ?? -1) < 0, (item["maxDepth"] as? Int ?? -1) < 0 else {
                    throw Failure.unsupported
                }
                if let sources = item["source"] as? [String: Bool] {
                    guard sources["user_input"] == true, sources["ai_output"] == true,
                          sources["slash_command"] != true, sources["world_info"] != true,
                          sources["reasoning"] != true else { throw Failure.unsupported }
                }
            } else {
                guard validScope else { throw Failure.unsupported }
            }
            let previous = old[id]
            func field(_ keys: [String], previous: String?) -> String? {
                let candidates = keys.compactMap { item[$0] as? String }
                return candidates.first(where: { $0 != previous }) ?? candidates.first ?? previous
            }
            let name = field(["script_name", "scriptName", "name"], previous: previous?.name) ?? ""
            guard var pattern = field(["find_regex", "findRegex"], previous: previous?.pattern), !pattern.isEmpty,
                  var replacement = field(["replace_string", "replaceString"], previous: previous?.replacement) else {
                throw Failure.invalid
            }
            if pattern.hasPrefix("/"), previous?.pattern != pattern {
                guard let end = pattern.lastIndex(of: "/"), end > pattern.startIndex else { throw Failure.unsupported }
                let flags = String(pattern[pattern.index(after: end)...])
                if !lenient {
                    guard flags.contains("g"), Set(flags).count == flags.count, Set(flags).isSubset(of: Set("gims")) else {
                        throw Failure.unsupported
                    }
                }
                let supportedOptions = String(Set(flags).intersection(Set("ims")).sorted())
                let prefix = supportedOptions.isEmpty ? "" : "(?\(supportedOptions))"
                pattern = prefix + String(pattern[pattern.index(after: pattern.startIndex)..<end])
            }
            if previous?.replacement != replacement {
                replacement = replacement.replacingOccurrences(of: "{{match}}", with: "$0", options: .caseInsensitive)
            }
            var stage = previous?.stage
            if let targets = item["destination"] as? [String: Bool] {
                if !lenient && targets["display"] == true && targets["prompt"] == true {
                    throw Failure.unsupported
                }
                if targets["display"] == true && targets["prompt"] == true {
                    stage = .source
                } else {
                    stage = targets["display"] == true ? .display : targets["prompt"] == true ? .promptHistory : .source
                }
            } else if let stages = item["stages"] as? [String] {
                if !lenient && stages.count != 1 { throw Failure.unsupported }
                if let first = stages.first {
                    stage = StoryRegexPipeline.Stage(rawValue: first)
                }
            } else if let value = item["stage"] as? String {
                stage = StoryRegexPipeline.Stage(rawValue: value)
            } else if lenient {
                let mdOnly = item["markdownOnly"] as? Bool ?? false
                let promptOnly = item["promptOnly"] as? Bool ?? false
                stage = mdOnly && !promptOnly ? .display : (promptOnly && !mdOnly ? .promptHistory : .display)
            }
            guard let stage, !pattern.isEmpty, (try? NSRegularExpression(pattern: pattern)) != nil else { throw Failure.invalid }
            var enabled = item["enabled"] as? Bool ?? previous?.enabled ?? true
            if let disabled = item["disabled"] as? Bool, enabled == (previous?.enabled ?? true) { enabled = !disabled }
            let priority = item["priority"] as? Int ?? previous?.priority ?? index
            let resolvedID: String = {
                if let existing = previous?.id { return existing }
                if lenient, !id.isEmpty, UUID(uuidString: id) != nil { return id }
                return UUID().uuidString
            }()
            result.append(.init(
                id: resolvedID,
                sessionID: scope == .global ? nil : sessionID,
                name: name,
                pattern: pattern,
                replacement: replacement,
                stage: stage,
                priority: priority,
                enabled: enabled
            ))
        }
        return result
    }

    /// Parse standard SillyTavern regex JSON (single script object or array of script objects)
    /// into YueJing `StoryRegexRecord` rows for direct workshop import.
    public static func importSillyTavernRegexJSON(_ data: Data, sessionID: UUID?) throws -> [StoryRegexRecord] {
        guard data.count <= StoryBuffer.maxBytes else { throw Failure.unsupported }
        let json = try JSONSerialization.jsonObject(with: data)
        let rawItems: [[String: Any]]
        if let list = json as? [[String: Any]] {
            rawItems = list
        } else if let single = json as? [String: Any] {
            if let nested = single["regex_scripts"] as? [[String: Any]] {
                rawItems = nested
            } else {
                rawItems = [single]
            }
        } else {
            throw Failure.invalid
        }
        guard !rawItems.isEmpty else { throw Failure.invalid }
        var records: [StoryRegexRecord] = []
        records.reserveCapacity(rawItems.count)
        for (index, item) in rawItems.enumerated() {
            let name = (item["scriptName"] as? String)
                ?? (item["script_name"] as? String)
                ?? (item["name"] as? String)
                ?? "导入正则 \(index + 1)"
            guard var pattern = (item["findRegex"] as? String) ?? (item["find_regex"] as? String),
                  !pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            var replacement = (item["replaceString"] as? String) ?? (item["replace_string"] as? String) ?? ""
            if pattern.hasPrefix("/"), let end = pattern.lastIndex(of: "/"), end > pattern.startIndex {
                let flags = String(pattern[pattern.index(after: end)...])
                let options = String(Set(flags).intersection(Set("ims")).sorted())
                let prefix = options.isEmpty ? "" : "(?\(options))"
                pattern = prefix + String(pattern[pattern.index(after: pattern.startIndex)..<end])
            }
            replacement = replacement.replacingOccurrences(of: "{{match}}", with: "$0", options: .caseInsensitive)
            guard (try? NSRegularExpression(pattern: pattern)) != nil else { continue }
            let mdOnly = item["markdownOnly"] as? Bool ?? false
            let promptOnly = item["promptOnly"] as? Bool ?? false
            let stage: StoryRegexPipeline.Stage
            if let dest = item["destination"] as? [String: Bool] {
                if dest["display"] == true && dest["prompt"] != true { stage = .display }
                else if dest["prompt"] == true && dest["display"] != true { stage = .promptHistory }
                else { stage = .source }
            } else if mdOnly && !promptOnly {
                stage = .display
            } else if promptOnly && !mdOnly {
                stage = .promptHistory
            } else {
                stage = .display
            }
            let disabled = item["disabled"] as? Bool ?? false
            let enabled = (item["enabled"] as? Bool) ?? !disabled
            records.append(StoryRegexRecord(
                sessionID: sessionID,
                name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "导入正则 \(index + 1)" : name,
                pattern: pattern,
                replacement: replacement,
                stage: stage,
                priority: index,
                enabled: enabled
            ))
        }
        guard !records.isEmpty else { throw Failure.invalid }
        return records
    }
}
