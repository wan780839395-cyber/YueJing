import CryptoKit
import Foundation

/// Project active rules only. Script writes may replace the complete local list
/// after native review. This path never edits an imported card, preset or global rule.
/// A separate StoryCharacterRegexEdit handles the selected cast member's copy.
public struct StoryTavernRegexBridge: Sendable {
    public enum Failure: Error { case stale, unsupported, invalid }

    public let sessionID: UUID
    public let originals: [StoryRegexRecord]
    private let records: [StoryRegexRecord]

    public init(records: [StoryRegexRecord], sessionID: UUID) {
        self.sessionID = sessionID
        self.records = records.filter { $0.sessionID == nil || $0.sessionID == sessionID.uuidString }
        self.originals = records.filter { $0.sessionID == sessionID.uuidString }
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

    /// Rule IDs can only refer to the session snapshot used by the caller.
    /// Reject nonrepresentable options instead of dropping them on write.
    public func replacement(_ changes: [[String: Any]], revision expected: String) throws -> [StoryRegexRecord] {
        guard !expected.isEmpty, expected == revision else { throw Failure.stale }
        let old = Dictionary(uniqueKeysWithValues: originals.map { ($0.id, $0) })
        var seen = Set<String>()
        var result = [StoryRegexRecord]()
        for (index, item) in changes.enumerated() {
            let id = item["id"] as? String ?? ""
            guard item["id"] == nil || item["id"] is String || item["id"] is NSNull else { throw Failure.invalid }
            guard id.isEmpty || (old[id] != nil && seen.insert(id).inserted) else { throw Failure.stale }
            guard ["session", "chat"].contains(item["scope"] as? String ?? "session"),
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
                guard flags.contains("g"), Set(flags).count == flags.count, Set(flags).isSubset(of: Set("gims")) else {
                    throw Failure.unsupported
                }
                let options = flags.filter { $0 != "g" }
                let prefix = options.isEmpty ? "" : "(?\(options))"
                pattern = prefix + String(pattern[pattern.index(after: pattern.startIndex)..<end])
            }
            if previous?.replacement != replacement {
                replacement = replacement.replacingOccurrences(of: "{{match}}", with: "$0", options: .caseInsensitive)
            }
            var stage = previous?.stage
            if let targets = item["destination"] as? [String: Bool] {
                guard !(targets["display"] == true && targets["prompt"] == true) else { throw Failure.unsupported }
                stage = targets["display"] == true ? .display : targets["prompt"] == true ? .promptHistory : .source
            } else if let stages = item["stages"] as? [String] {
                guard stages.count == 1 else { throw Failure.unsupported }
                stage = StoryRegexPipeline.Stage(rawValue: stages[0])
            } else if let value = item["stage"] as? String {
                stage = StoryRegexPipeline.Stage(rawValue: value)
            }
            guard let stage, !pattern.isEmpty, (try? NSRegularExpression(pattern: pattern)) != nil else { throw Failure.invalid }
            var enabled = item["enabled"] as? Bool ?? previous?.enabled ?? true
            if let disabled = item["disabled"] as? Bool, enabled == (previous?.enabled ?? true) { enabled = !disabled }
            let priority = item["priority"] as? Int ?? previous?.priority ?? index
            result.append(.init(
                id: previous?.id ?? UUID().uuidString, sessionID: sessionID, name: name,
                pattern: pattern, replacement: replacement, stage: stage, priority: priority, enabled: enabled
            ))
        }
        return result
    }
}
