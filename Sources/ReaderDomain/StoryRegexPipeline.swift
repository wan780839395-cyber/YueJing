import CryptoKit
import Foundation
import JavaScriptCore

/// Operates only on derived strings. Stored turns and canon never enter a write path here.
public struct StoryRegexPipeline: Sendable {
    public enum Stage: String, Codable, Sendable { case source, promptHistory, display }
    public enum Placement: Int, Sendable { case action = 1, narration = 2, worldInfo = 5, reasoning = 6 }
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
            return function(text, template, trims) {
                re.lastIndex = 0;
                if (template !== null && trims.length) {
                    return text.replace(re, (...args) => {
                        const groups = typeof args[args.length - 1] === 'object' ? args.pop() : null;
                        const input = args.pop(), offset = args.pop();
                        const clean = value => trims.reduce((s, t) => s.split(t).join(''), value || '');
                        return template.replace(/\\$(\\$|&|`|'|[0-9]{1,2}|<[^>]*>)/g, (token, key) => {
                            if (key === '$') return '$';
                            if (key === '&') return clean(args[0]);
                            if (key === '`') return input.slice(0, offset);
                            if (key === "'") return input.slice(offset + args[0].length);
                            if (key[0] === '<') return groups ? clean(groups[key.slice(1, -1)]) : token;
                            if (+key > 0 && +key < args.length) return clean(args[+key]);
                            if (key.length === 2 && +key[0] > 0 && +key[0] < args.length) return clean(args[+key[0]]) + key[1];
                            return token;
                        });
                    });
                }
                if (template !== null) return text.replace(re, template);
                const match = re.exec(text);
                return match ? [match.index, match[0].length] : null;
            };
        })
        """
        func replace(_ text: String, _ template: String, trims: [String]) -> String {
            lock.lock(); defer { lock.unlock() }
            guard let value = run.call(withArguments: [text, template, trims]), value.isString else { return text }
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
        func replace(_ text: String, template: String, trims: [String]) -> String {
            switch self {
            case .native(let re):
                let range = NSRange(text.startIndex..., in: text)
                guard !trims.isEmpty else { return re.stringByReplacingMatches(in: text, range: range, withTemplate: template) }
                let result = NSMutableString(string: text)
                for match in re.matches(in: text, range: range).reversed() {
                    var replacement = "", i = template.startIndex
                    while i < template.endIndex {
                        let char = template[i]; i = template.index(after: i)
                        if char == "\\", i < template.endIndex {
                            replacement.append(template[i]); i = template.index(after: i)
                        } else if char == "$", i < template.endIndex, template[i].isASCII, template[i].isNumber {
                            let start = i
                            repeat { i = template.index(after: i) }
                            while i < template.endIndex && template[i].isASCII && template[i].isNumber && template.distance(from: start, to: i) < String(re.numberOfCaptureGroups).count
                            let token = "$" + template[start..<i]
                            let group = re.replacementString(for: match, in: text, offset: 0, template: token)
                            replacement += trims.reduce(group) { $0.replacingOccurrences(of: $1, with: "", options: .literal) }
                        } else { replacement.append(char) }
                    }
                    result.replaceCharacters(in: match.range, with: replacement)
                }
                return result as String
            case .literal(let re): return re.replace(text, template, trims: trims)
            }
        }
    }
    struct Compiled: Sendable {
        let pattern: Pattern, body: String, syntax: String, replacement: String, stage: Stage
        var order = 0, enabled = true, placement: [Int] = [], minDepth: Int?, maxDepth: Int?
        var trimStrings: [String] = []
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
            field(String(rule.trimStrings.count)); rule.trimStrings.forEach(field)
            field(rule.placement.map(String.init).joined(separator: ","))
            field(rule.minDepth.map(String.init) ?? ""); field(rule.maxDepth.map(String.init) ?? "")
        }
        return Data(hash.finalize()).base64EncodedString()
    }

    /// Only explicit, read-only macro values are substituted. Unknown tokens remain literal.
    public static func macroValues(user: String, character: String, variables: [String: String], globalVariables: [String: String] = [:], persona: String = "") -> [String: String] {
        var result = ["user": user, "char": character, "persona": persona]
        for (name, value) in globalVariables {
            for prefix in ["getglobalvar::"] { result[prefix + name] = value }
        }
        for (name, value) in variables {
            for prefix in ["getvar::", "xbgetvar::", "var::"] { result[prefix + name] = value }
        }
        return result
    }
    private static let macroToken = try! NSRegularExpression(pattern: #"\{\{([^{}]+)\}\}"#)
    private static func substituted(_ pattern: String, mode: Int, macros: [String: String], expandRegardlessOfMode: Bool = false) -> String? {
        guard expandRegardlessOfMode || mode == 1 || mode == 2, !macros.isEmpty else { return pattern }
        let source = pattern as NSString
        var result = "", cursor = 0, remaining = StoryBuffer.maxBytes
        func append(_ text: String) -> Bool {
            let count = text.utf8.count
            guard count <= remaining else { return false }
            remaining -= count; result += text
            return true
        }
        for match in macroToken.matches(in: pattern, range: NSRange(location: 0, length: source.length)) {
            let token = source.substring(with: match.range(at: 1))
            let lower = token.lowercased()
            let direct = macros[token] ?? macros[lower]
            let resolved: String? = direct ?? {
                if lower.hasPrefix("getvar::") || lower.hasPrefix("xbgetvar::") || lower.hasPrefix("var::"),
                   let sep = token.range(of: "::") {
                    let key = String(token[sep.upperBound...])
                    if let hit = macros["getvar::" + key] { return hit }
                    let rootKeys = key.components(separatedBy: ".")
                    if let first = rootKeys.first, let raw = macros["getvar::" + first] {
                        return StoryVariablePath.read(key, in: [first: raw])
                    }
                } else if lower.hasPrefix("getglobalvar::"), let sep = token.range(of: "::") {
                    let key = String(token[sep.upperBound...])
                    if let hit = macros["getglobalvar::" + key] { return hit }
                    let rootKeys = key.components(separatedBy: ".")
                    if let first = rootKeys.first, let raw = macros["getglobalvar::" + first] {
                        return StoryVariablePath.read(key, in: [first: raw])
                    }
                }
                return nil
            }()
            guard let value = resolved else { continue }
            guard value.utf8.count <= remaining,
                  append(source.substring(with: NSRange(location: cursor, length: match.range.location-cursor))),
                  append(mode == 2 && !expandRegardlessOfMode ? NSRegularExpression.escapedPattern(for: value) : value) else { return nil }
            cursor = NSMaxRange(match.range)
        }
        return append(source.substring(from: cursor)) ? result : nil
    }

    /// Native explicit overrides shadow imported rules. Imported rules compose in source order.
    public func addingPresetRules(_ imported: [StoryRegexRule], macros: [String: String] = [:]) -> Self {
        var result = self
        var factory: JSValue?
        for source in imported where source.enabled && !source.stages.isEmpty {
            var body = source.pattern, syntax = "native"
            let rawReplacement = Self.substituted(source.replacement, mode: source.substituteRegex, macros: macros, expandRegardlessOfMode: true) ?? source.replacement
            let pattern: Pattern, replacement: String
            if body.hasPrefix("/") {
                guard let end = body.lastIndex(of: "/"), end != body.startIndex else { continue }
                let flags = String(body[body.index(after: end)...])
                body = String(body[body.index(after: body.startIndex)..<end])
                guard let expanded = Self.substituted(body, mode: source.substituteRegex, macros: macros) else { continue }; body = expanded
                if factory == nil { factory = JSContext()?.evaluateScript(Literal.factorySource) }
                guard let factory, let re = Literal(factory: factory, body: body, flags: flags) else { continue }
                pattern = .literal(re); syntax = "js:" + flags.sorted().map(String.init).joined()
                replacement = rawReplacement.replacingOccurrences(of: "{{match}}", with: "$&", options: .caseInsensitive)
            } else {
                guard let expanded = Self.substituted(body, mode: source.substituteRegex, macros: macros) else { continue }; body = expanded
                // Legacy non-literal rules may contain ICU-only syntax such as (?s).
                guard let re = try? NSRegularExpression(pattern: body) else { continue }
                pattern = .native(re); replacement = Self.nativeTemplate(rawReplacement)
            }
            for importedStage in source.stages {
                guard let stage = Stage(rawValue: importedStage.rawValue),
                      !rules.contains(where: { $0.explicit && $0.stage == stage && $0.body == body }) else { continue }
                result.rules.append(.init(pattern: pattern, body: body, syntax: syntax, replacement: replacement,
                                          stage: stage, placement: source.placement, minDepth: source.minDepth, maxDepth: source.maxDepth, trimStrings: source.trimStrings.filter { !$0.isEmpty }))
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
            return rule.pattern.replace(value, template: rule.replacement, trims: rule.trimStrings)
        }
    }

    public func displayText(_ narration: String, depth: Int? = nil) -> String {
        apply(.display, to: narration, placement: .narration, depth: depth)
    }

    public func sourceText(_ text: String, placement: Placement = .narration, depth: Int? = nil) -> String {
        apply(.source, to: text, placement: placement, depth: depth)
    }
}
