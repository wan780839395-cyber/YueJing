import CryptoKit
import Foundation
import JavaScriptCore

/// Operates only on derived strings. Stored turns and canon never enter a write path here.
public struct StoryRegexPipeline: Sendable {
    public enum Stage: String, Codable, Sendable { case promptHistory, display }
    enum Placement: Int { case action = 1, narration = 2, worldInfo = 5, reasoning = 6 }
    public struct Rule: Sendable {
        public var enabled: Bool
        public let stage: Stage
        public let order: Int
        public let pattern: NSRegularExpression
        public let replacement: String

        public init(_ stage: Stage, pattern: String, replacement: String, order: Int = 0, enabled: Bool = true) throws {
            self.stage = stage; self.pattern = try NSRegularExpression(pattern: pattern)
            self.replacement = replacement; self.order = order; self.enabled = enabled
        }
    }

    /// The only evaluated source is this constant. Card patterns and templates are data arguments,
    /// never script source. Each call resets lastIndex, including for non-global sticky literals.
    final class Literal: @unchecked Sendable {
        private let run: JSValue
        private let lock = NSLock()
        init?(factory: JSValue, body: String, flags: String) {
            guard let fn = factory.call(withArguments: [body, flags]), fn.isObject else { return nil }
            run = fn
        }
        static let factorySource = """
        (function(body, flags) {
            let re;
            try { re = new RegExp(body, flags); } catch (_) { return null; }
            return function(text, template) {
                re.lastIndex = 0;
                if (template !== null) return text.replace(re, template);
                const match = re.exec(text);
                return match ? [match.index, match[0].length] : null;
            };
        })
        """
        func replace(_ text: String, _ template: String) -> String {
            lock.lock(); defer { lock.unlock() }
            guard let value = run.call(withArguments: [text, template]), value.isString else { return text }
            return value.toString()
        }
        func firstMatch(_ text: String) -> NSRange? {
            lock.lock(); defer { lock.unlock() }
            guard let value = run.call(withArguments: [text, NSNull()]), value.isArray,
                  let pair = value.toArray() as? [Int], pair.count == 2 else { return nil }
            return NSRange(location: pair[0], length: pair[1])
        }
    }

    enum Pattern: Sendable {
        case native(NSRegularExpression)
        case literal(Literal)

        func firstMatch(in text: String, range: NSRange) -> NSRange? {
            switch self {
            case .native(let re): return re.firstMatch(in: text, range: range)?.range
            case .literal(let re):
                guard let match = re.firstMatch((text as NSString).substring(with: range)) else { return nil }
                return NSRange(location: range.location + match.location, length: match.length)
            }
        }
        func replace(_ text: String, template: String) -> String {
            switch self {
            case .native(let re): return re.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
            case .literal(let re): return re.replace(text, template)
            }
        }
    }
    struct Compiled: Sendable {
        let pattern: Pattern, body: String, syntax: String, replacement: String, stage: Stage
        var order = 0, enabled = true, placement: [Int] = [], minDepth: Int?, maxDepth: Int?
        var explicit = false
    }
    private(set) var rules: [Compiled]
    public init(_ rules: [Rule] = []) {
        self.rules = rules.sorted { $0.order < $1.order }.map {
            .init(pattern: .native($0.pattern), body: $0.pattern.pattern, syntax: "native", replacement: $0.replacement,
                  stage: $0.stage, order: $0.order, enabled: $0.enabled, explicit: true)
        }
    }

    func addingNativeRules(_ additions: [Rule]) -> Self {
        var result = self
        result.rules = (rules + Self(additions).rules).sorted { $0.order < $1.order }
        return result
    }

    public func displayedThinking(_ split: StoryThinkingSplit, depth: Int) -> StoryThinkingSplit {
        .init(thinking: split.thinking.map { apply(.display, to: $0, placement: .reasoning, depth: depth) },
              prose: split.prose, isStreamingThinking: split.isStreamingThinking)
    }

    public var hasDisplayDepthFilter: Bool {
        rules.contains { $0.enabled && $0.stage == .display && (($0.minDepth ?? -1) >= 0 || ($0.maxDepth ?? -1) >= 0) }
    }

    public var cacheFingerprint: String {
        var hash = SHA256()
        func field(_ value: String) {
            hash.update(data: Data("\(value.utf8.count):".utf8)); hash.update(data: Data(value.utf8))
        }
        for rule in rules where rule.enabled {
            field(rule.stage.rawValue); field(String(rule.order)); field(rule.body); field(rule.syntax); field(rule.replacement)
            field(rule.placement.map(String.init).joined(separator: ","))
            field(rule.minDepth.map(String.init) ?? ""); field(rule.maxDepth.map(String.init) ?? "")
        }
        return Data(hash.finalize()).base64EncodedString()
    }

    /// Native explicit overrides shadow imported rules. Imported rules compose in source order.
    public func addingPresetRules(_ imported: [StoryRegexRule]) -> Self {
        var result = self
        var factory: JSValue?
        for source in imported where source.enabled && source.stages.contains(where: { $0 != .source }) {
            var body = source.pattern, syntax = "native"
            let pattern: Pattern, replacement: String
            if body.hasPrefix("/") {
                guard let end = body.lastIndex(of: "/"), end != body.startIndex else { continue }
                let flags = String(body[body.index(after: end)...])
                body = String(body[body.index(after: body.startIndex)..<end])
                if factory == nil { factory = JSContext()?.evaluateScript(Literal.factorySource) }
                guard let factory, let re = Literal(factory: factory, body: body, flags: flags) else { continue }
                pattern = .literal(re); syntax = "js:" + flags.sorted().map(String.init).joined()
                replacement = source.replacement.replacingOccurrences(of: "{{match}}", with: "$&", options: .caseInsensitive)
            } else {
                // Legacy non-literal rules may contain ICU-only syntax such as (?s).
                guard let re = try? NSRegularExpression(pattern: body) else { continue }
                pattern = .native(re); replacement = Self.nativeTemplate(source.replacement)
            }
            for importedStage in source.stages {
                guard let stage = Stage(rawValue: importedStage.rawValue),
                      !rules.contains(where: { $0.explicit && $0.stage == stage && $0.body == body }) else { continue }
                result.rules.append(.init(pattern: pattern, body: body, syntax: syntax, replacement: replacement,
                                          stage: stage, placement: source.placement, minDepth: source.minDepth, maxDepth: source.maxDepth))
            }
        }
        return result
    }

    private static func nativeTemplate(_ raw: String) -> String {
        let text = raw.replacingOccurrences(of: "{{match}}", with: "$&", options: .caseInsensitive)
        var result = "", i = text.startIndex
        while i < text.endIndex {
            let c = text[i]; i = text.index(after: i)
            if c == "\\", i < text.endIndex { result.append(c); result.append(text[i]); i = text.index(after: i) }
            else if c == "$", i < text.endIndex, text[i] == "$" { result += "\\$"; i = text.index(after: i) }
            else if c == "$", i < text.endIndex, text[i] == "&" { result += "$0"; i = text.index(after: i) }
            else { result.append(c) }
        }
        return result
    }

    func apply(_ stage: Stage, to text: String, placement: Placement, depth: Int? = nil) -> String {
        rules.reduce(text) { value, rule in
            guard rule.enabled, rule.stage == stage,
                  (rule.placement.isEmpty ? (placement == .action || placement == .narration) : rule.placement.contains(placement.rawValue)) else { return value }
            if let min = rule.minDepth, min >= 0, depth.map({ $0 >= min }) != true { return value }
            if let max = rule.maxDepth, max >= 0, depth.map({ $0 <= max }) != true { return value }
            return rule.pattern.replace(value, template: rule.replacement)
        }
    }

    public func displayText(_ narration: String, depth: Int? = nil) -> String {
        apply(.display, to: narration, placement: .narration, depth: depth)
    }
}
