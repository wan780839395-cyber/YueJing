import CryptoKit
import Foundation

/// Native, precompiled rules. Each stage works on a string value, never a mutable turn.
public struct StoryRegexPipeline: Sendable {
    public enum Stage: String, Codable, Sendable { case promptHistory, display }
    enum Placement: Int { case action = 1, narration = 2 }
    public struct Rule: Sendable {
        public var enabled: Bool
        public let stage: Stage
        public let order: Int
        public let pattern: NSRegularExpression
        public let replacement: String
        fileprivate var placement: [Int] = []
        fileprivate var global = true

        public init(_ stage: Stage, pattern: String, replacement: String, order: Int = 0, enabled: Bool = true) throws {
            self.stage = stage; self.pattern = try NSRegularExpression(pattern: pattern)
            self.replacement = replacement; self.order = order; self.enabled = enabled
        }

        fileprivate init(stage: Stage, imported: StoryRegexRule, pattern: NSRegularExpression, global: Bool) {
            self.stage = stage; self.pattern = pattern; replacement = imported.replacement
            placement = imported.placement; self.global = global; enabled = true; order = 0
        }
    }

    private(set) var rules: [Rule]
    public init(_ rules: [Rule] = []) {
        self.rules = rules.sorted { $0.order < $1.order }
    }

    /// Length-prefixed UTF-8 fields keep delimiters in patterns/templates unambiguous.
    public var cacheFingerprint: String {
        var hash = SHA256()
        func field(_ value: String) {
            hash.update(data: Data("\(value.utf8.count):".utf8))
            hash.update(data: Data(value.utf8))
        }
        for rule in rules where rule.enabled {
            field(rule.stage.rawValue); field(String(rule.order)); field(rule.pattern.pattern)
            field(String(rule.pattern.options.rawValue)); field(rule.replacement)
            field(rule.global ? "global" : "first"); field(rule.placement.map(String.init).joined(separator: ","))
        }
        return Data(hash.finalize()).base64EncodedString()
    }

    /// Explicit rules run first and shadow matching stage/pattern pairs, even when disabled.
    /// Preset order is stable. Source edits and unsupported regex literals are never executed.
    func addingPresetRules(_ imported: [StoryRegexRule]) -> Self {
        var result = self
        for source in imported where source.enabled {
            var body = source.pattern, options: NSRegularExpression.Options = [], global = true
            if body.first == "/" {
                guard let end = body.lastIndex(of: "/"), end != body.startIndex else { continue }
                let flags = body.suffix(from: body.index(after: end))
                guard flags.allSatisfy({ "gimsu".contains($0) }) else { continue }
                if flags.contains("i") { options.insert(.caseInsensitive) }
                if flags.contains("s") { options.insert(.dotMatchesLineSeparators) }
                if flags.contains("m") { options.insert(.anchorsMatchLines) }
                global = flags.contains("g")
                body = String(body[body.index(after: body.startIndex)..<end])
            }
            guard let pattern = try? NSRegularExpression(pattern: body, options: options) else { continue }
            for importedStage in source.stages {
                let stage: Stage
                switch importedStage {
                case .source: continue
                case .promptHistory: stage = .promptHistory
                case .display: stage = .display
                }
                guard !rules.contains(where: { $0.stage == stage && $0.pattern.pattern == body }) else { continue }
                result.rules.append(Rule(stage: stage, imported: source, pattern: pattern, global: global))
            }
        }
        return result
    }

    func apply(_ stage: Stage, to text: String, placement: Placement) -> String {
        rules.reduce(text) { value, rule in
            guard rule.enabled, rule.stage == stage,
                  rule.placement.isEmpty || rule.placement.contains(placement.rawValue) else { return value }
            let range = NSRange(value.startIndex..., in: value)
            if !rule.global {
                guard let match = rule.pattern.firstMatch(in: value, range: range) else { return value }
                let replacement = rule.pattern.replacementString(for: match, in: value, offset: 0, template: rule.replacement)
                return (value as NSString).replacingCharacters(in: match.range, with: replacement)
            }
            return rule.pattern.stringByReplacingMatches(in: value, range: range, withTemplate: rule.replacement)
        }
    }

    /// Works both on a cumulative preview and on immutable narration read back from storage.
    public func displayText(_ narration: String) -> String { apply(.display, to: narration, placement: .narration) }
}
