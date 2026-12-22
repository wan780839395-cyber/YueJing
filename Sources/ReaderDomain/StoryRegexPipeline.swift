import CryptoKit
import Foundation
import JavaScriptCore

/// Operates only on derived strings. Stored turns and canon never enter a write path here.
public struct StoryRegexPipeline: Sendable {
    public enum Stage: String, Codable, Sendable { case source, promptHistory, display }
    public enum Placement: Int, Sendable { case action = 1, narration = 2, worldInfo = 5, reasoning = 6 }
    public enum Origin: String, Sendable { case native, preset, card }

    public struct MessageDepth: Hashable, Sendable {
        public let action: Int?
        public let narration: Int?
    }
    public struct MessageDepths: Sendable {
        public let opening: Int
        fileprivate let messages: [Int: MessageDepth]

        public subscript(sequence: Int) -> MessageDepth {
            messages[sequence] ?? MessageDepth(action: nil, narration: nil)
        }
    }

    /// Compute all offsets in one reverse pass. The newest visible message has depth
    /// zero. A hidden message has no position and cannot age an earlier message.
    public static func visibleMessageDepths<T: BidirectionalCollection>(in turns: T, includingInput: Bool = false) -> MessageDepths
    where T.Element == StoryTurn {
        var depth = includingInput ? 1 : 0
        var messages = [Int: MessageDepth]()
        messages.reserveCapacity(turns.count)
        for turn in turns.reversed() where !turn.isSystem {
            let reply: Int? = turn.assistantText == nil ? nil : depth
            if reply != nil { depth += 1 }
            let user: Int? = turn.userText == nil ? nil : depth
            if user != nil { depth += 1 }
            messages[turn.sequence] = .init(action: user, narration: reply)
        }
        return .init(opening: depth, messages: messages)
    }
    public struct Rule: Sendable {
        public var enabled: Bool
        public let stage: Stage
        public let order: Int
        public let pattern: NSRegularExpression
        public let replacement: String
        public let name: String

        public init(_ stage: Stage, pattern: String, replacement: String, order: Int = 0, enabled: Bool = true,
                    name: String = "") throws {
            self.name = name
            self.stage = stage; self.pattern = try NSRegularExpression(pattern: pattern)
            self.replacement = replacement; self.order = order; self.enabled = enabled
        }
    }

    /// The only evaluated source is this constant. Card patterns and templates are data arguments,
    /// never script source. Each call resets lastIndex, including for non-global sticky literals.
    final class Literal: @unchecked Sendable {
        private let run: JSValue
        private let lock = NSLock()
        init?(factory: JSValue, body: String, flags: String, templateValues: [[String]]? = nil) {
            var arguments: [Any] = [body, flags]
            if let templateValues { arguments.append(templateValues) }
            guard let fn = factory.call(withArguments: arguments), fn.isObject else { return nil }
            run = fn
        }
        static let factorySource = """
        (function(body, flags, templateValues) {
            let re;
            try { re = new RegExp(body, flags); } catch (_) { return null; }
            const tavern = templateValues ? new Map(templateValues) : null;
            return function(text, template, trims, inspect) {
                re.lastIndex = 0;
                if (tavern && !text) return template === null ? null : inspect ? [text, []] : text;
                if (template !== null && (tavern || trims.length || inspect)) {
                    let delta = 0;
                    const changes = [];
                    const result = text.replace(re, (...args) => {
                        const groups = typeof args[args.length - 1] === 'object' ? args.pop() : null;
                        const input = args.pop(), offset = args.pop();
                        const clean = value => trims.reduce((s, t) => s.split(t).join(''), value || '');
                        // ST resolves captures in a callback. JS prefix/suffix substitutions
                        // can otherwise splice an entire chat message into embedded HTML.
                        const replacement = tavern ? template.replace(/\\$(\\d+)|\\$<([^>]+)>|\\{\\{([^{}]+)\\}\\}/g, (token, number, name, macro) => {
                            if (macro !== undefined) {
                                if (macro.toLowerCase() === 'match') return clean(args[0]);
                                return tavern.has(token) ? tavern.get(token) : token;
                            }
                            if (name !== undefined) return clean(groups && groups[name]);
                            return clean(args[Number(number)]);
                        }) : template.replace(/\\$(\\$|&|`|'|[0-9]{1,2}|<[^>]*>)/g, (token, key) => {
                            if (key === '$') return '$';
                            if (key === '&') return clean(args[0]);
                            if (key === '`') return input.slice(0, offset);
                            if (key === "'") return input.slice(offset + args[0].length);
                            if (key[0] === '<') return groups ? clean(groups[key.slice(1, -1)]) : token;
                            if (+key > 0 && +key < args.length) return clean(args[+key]);
                            if (key.length === 2 && +key[0] > 0 && +key[0] < args.length) return clean(args[+key[0]]) + key[1];
                            return token;
                        });
                        if (inspect && args[0] !== replacement) {
                            changes.push([offset, args[0].length, offset + delta, replacement.length]);
                            delta += replacement.length - args[0].length;
                        }
                        return replacement;
                    });
                    return inspect ? [result, changes] : result;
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
        func changes(_ text: String, template: String, trims: [String], result: String) -> [Change]? {
            lock.lock(); defer { lock.unlock() }
            guard let value = run.call(withArguments: [text, template, trims, true]), value.isArray,
                  let values = value.toArray(), values.count == 2, let output = values[0] as? String,
                  output.utf16.elementsEqual(result.utf16), let rows = values[1] as? [[Int]] else { return nil }
            return rows.compactMap { row in
                guard row.count == 4 else { return nil }
                return Change(before: NSRange(location: row[0], length: row[1]),
                              after: NSRange(location: row[2], length: row[3]))
            }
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
        func nativeReplacement(_ re: NSRegularExpression, match: NSTextCheckingResult, text: String,
                               template: String, trims: [String]) -> String {
            if trims.isEmpty { return re.replacementString(for: match, in: text, offset: 0, template: template) }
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
            return replacement
        }

        func replace(_ text: String, template: String, trims: [String]) -> String {
            switch self {
            case .native(let re):
                let range = NSRange(text.startIndex..., in: text)
                guard !trims.isEmpty else { return re.stringByReplacingMatches(in: text, range: range, withTemplate: template) }
                let result = NSMutableString(string: text)
                for match in re.matches(in: text, range: range).reversed() {
                    let replacement = nativeReplacement(re, match: match, text: text, template: template, trims: trims)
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
        var runOnEdit = false
        var countsMessages = false
        var templateValues: [[String]]?
        var permitsSourceWrite = true
        var name = ""
        var sourceIndex: Int?
        var origin: Origin = .native
        var providesHTML = false
    }
    private(set) var rules: [Compiled]
    var speakerRules: StoryRegexSpeakerRules?
    /// Used by the theatre cache when an imported message acquires a new author.
    public internal(set) var historicalSpeakerID: UUID?
    public init(_ rules: [Rule] = []) {
        self.rules = rules.sorted { $0.order < $1.order }.map {
            .init(pattern: .native($0.pattern), body: $0.pattern.pattern, syntax: "native", replacement: $0.replacement,
                  stage: $0.stage, order: $0.order, enabled: $0.enabled, explicit: true, name: $0.name)
        }
    }

    func addingNativeRules(_ additions: [Rule]) -> Self {
        var result = self
        result.rules = (rules + Self(additions).rules).sorted { $0.order < $1.order }
        return result
    }

    public func displayedThinking(_ split: StoryThinkingSplit, depth: Int, visibleMessageDepth: Int? = nil) -> StoryThinkingSplit {
        .init(thinking: split.thinking.map { apply(.display, to: $0, placement: .reasoning, depth: depth,
                                                 visibleMessageDepth: visibleMessageDepth) },
              prose: split.prose, isStreamingThinking: split.isStreamingThinking)
    }

    public var hasDisplayDepthFilter: Bool {
        speakerRules?.hasDisplayDepthFilter == true ||
            rules.contains { $0.enabled && $0.stage == .display && (($0.minDepth ?? -1) >= 0 || ($0.maxDepth ?? -1) >= 0) }
    }

    public var cacheFingerprint: String {
        var hash = SHA256()
        func field(_ value: String) {
            hash.update(data: Data("\(value.utf8.count):".utf8)); hash.update(data: Data(value.utf8))
        }
        for rule in rules where rule.enabled {
            field(rule.stage.rawValue); field(String(rule.order)); field(rule.body); field(rule.syntax); field(rule.replacement)
            field(rule.runOnEdit ? "edit" : "normal")
            field(rule.countsMessages ? "message" : "turn")
            field(rule.providesHTML ? "panel" : "text")
            if let values = rule.templateValues {
                field("st-captures"); field(String(values.count))
                for pair in values { pair.forEach(field) }
            }
            field(rule.permitsSourceWrite ? "write" : "inspect")
            field(String(rule.trimStrings.count)); rule.trimStrings.forEach(field)
            field(rule.placement.map(String.init).joined(separator: ","))
            field(rule.minDepth.map(String.init) ?? ""); field(rule.maxDepth.map(String.init) ?? "")
        }
        if let speakerRules {
            field(speakerRules.shared.cacheFingerprint)
            field(speakerRules.opening?.uuidString ?? "")
            for alias in speakerRules.aliases.keys.sorted() {
                field(alias)
                field(speakerRules.aliases[alias]?.uuidString ?? "")
            }
            for id in speakerRules.members.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
                field(id.uuidString)
                field(speakerRules.members[id]?.cacheFingerprint ?? "")
            }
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
    private static func substituted(_ pattern: String, mode: Int, macros: [String: String], expandRegardlessOfMode: Bool = false,
                                    onValue: ((String, String) -> Void)? = nil) -> String? {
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
            let token = source.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            let resolved: String? = macros[token] ?? {
                guard let sep = token.range(of: "::") else { return macros[token.lowercased()] }
                // Macro names are case insensitive. Local/global variable names are not.
                let name = token[..<sep.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let key = token[sep.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                guard ["getvar", "xbgetvar", "var", "getglobalvar"].contains(name) else { return nil }
                let prefix = name == "getglobalvar" ? "getglobalvar::" : "getvar::"
                if let hit = macros[prefix + key] { return hit }
                guard let first = key.components(separatedBy: ".").first, let raw = macros[prefix + first] else { return nil }
                return StoryVariablePath.read(key, in: [first: raw])
            }()
            guard let value = resolved else { continue }
            guard value.utf8.count <= remaining,
                  append(source.substring(with: NSRange(location: cursor, length: match.range.location-cursor))),
                  append(mode == 2 && !expandRegardlessOfMode ? NSRegularExpression.escapedPattern(for: value) : value) else { return nil }
            onValue?(source.substring(with: match.range), value)
            cursor = NSMaxRange(match.range)
        }
        return append(source.substring(from: cursor)) ? result : nil
    }

    /// Native explicit overrides shadow imported rules. Imported rules compose in source order.
    public func addingPresetRules(_ imported: [StoryRegexRule], macros: [String: String] = [:], origin: Origin = .preset) -> Self {
        var result = self
        var factory: JSValue?
        for (sourceIndex, source) in imported.enumerated() where source.enabled && !source.stages.isEmpty {
            guard source.explicitEmptyPlacement != true else { continue }
            var body = source.pattern, syntax = "native"
            // Pass only referenced macro values. They remain literal even if they
            // contain a dollar capture or another macro. Never parse captured data.
            let tavern = source.isScript && origin != .native
            var referenced = [[String]]()
            let expandedTemplate = Self.substituted(source.replacement, mode: source.substituteRegex, macros: macros,
                                                    expandRegardlessOfMode: true) { token, value in
                if tavern { referenced.append([token, value]) }
            }
            let templateValues: [[String]]? = tavern ? (expandedTemplate == nil ? [] : referenced) : nil
            let rawReplacement = expandedTemplate ?? source.replacement
            let trims = source.trimStrings.compactMap { raw -> String? in
                let value = tavern ? (Self.substituted(raw, mode: 1, macros: macros) ?? raw) : raw
                return value.isEmpty ? nil : value
            }
            let pattern: Pattern, replacement: String
            // A complete ST script uses JS RegExp(string), including first-match semantics
            // when a bare expression has no g flag. Older local snippets have no script ID
            // or edit field and historically use ICU's replace-all semantics.
            if body.hasPrefix("/") || source.isScript {
                var flags = ""
                if body.hasPrefix("/"), let end = body.lastIndex(of: "/"), end != body.startIndex {
                    flags = String(body[body.index(after: end)...])
                    body = String(body[body.index(after: body.startIndex)..<end])
                } else if body.hasPrefix("/") && !source.isScript { continue }
                guard let expanded = Self.substituted(body, mode: source.substituteRegex, macros: macros) else { continue }; body = expanded
                if factory == nil { factory = JSContext()?.evaluateScript(Literal.factorySource) }
                guard let factory, let re = Literal(factory: factory, body: body, flags: flags, templateValues: templateValues) else { continue }
                pattern = .literal(re); syntax = "js:" + flags.sorted().map(String.init).joined()
                replacement = tavern ? source.replacement : Self.javascriptTemplate(rawReplacement)
            } else {
                guard let expanded = Self.substituted(body, mode: source.substituteRegex, macros: macros) else { continue }; body = expanded
                // Legacy non-literal rules may contain ICU-only syntax such as (?s).
                guard let re = try? NSRegularExpression(pattern: body) else { continue }
                pattern = .native(re); replacement = Self.nativeTemplate(rawReplacement)
            }
            for importedStage in source.stages {
                guard let stage = Stage(rawValue: importedStage.rawValue),
                      !rules.contains(where: { $0.explicit && $0.stage == stage && $0.body == body }) else { continue }
                // Do not promote an unscoped preset fragment or a legacy card preview
                // into a permanent edit. Keep its metadata for inspection and export.
                let canWrite = stage != .source || origin == .native ||
                    (!source.placement.isEmpty && (origin != .card || source.isScript))
                result.rules.append(.init(pattern: pattern, body: body, syntax: syntax, replacement: replacement,
                                          stage: stage, placement: source.placement, minDepth: source.minDepth, maxDepth: source.maxDepth, trimStrings: trims,
                                          runOnEdit: source.runOnEdit == true, countsMessages: source.isScript,
                                          templateValues: templateValues,
                                          permitsSourceWrite: canWrite, name: source.name, sourceIndex: sourceIndex, origin: origin,
                                          providesHTML: stage == .display && origin != .native &&
                                            (source.placement.isEmpty || source.placement.contains(Placement.narration.rawValue)) &&
                                            StoryRegexThoughtPanels.isTemplate(source.replacement)))
            }
        }
        return result
    }

    private static func javascriptTemplate(_ raw: String) -> String {
        let text = raw.replacingOccurrences(of: "{{match}}", with: "$&", options: .caseInsensitive)
        guard text.contains("$0") else { return text }
        var result = "", index = text.startIndex
        while index < text.endIndex {
            let current = text[index]
            index = text.index(after: index)
            guard current == "$", index < text.endIndex else { result.append(current); continue }
            let next = text.index(after: index)
            if text[index] == "$" {
                result += "$$"
                index = next
            } else if text[index] == "0", next == text.endIndex || !text[next].isASCII || !text[next].isNumber {
                result += "$&"
                index = next
            } else { result.append(current) }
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

    public struct Trace: Sendable, Equatable {
        public enum Outcome: String, Sendable { case disabled, invalidPattern, placement, depth, noMatch, unchanged, replaced }
        public let name: String
        public let outcome: Outcome
        public let firstMatch: NSRange?
        public let origin: Origin
        /// Transient, opt-in inspector values. Never saved with the turn.
        public let before: String
        public let after: String
        public let changes: [Change]

        init(name: String, outcome: Outcome, firstMatch: NSRange?, origin: Origin = .preset,
             before: String = "", after: String = "", changes: [Change] = []) {
            self.name = name
            self.outcome = outcome
            self.firstMatch = firstMatch
            self.origin = origin
            self.before = before
            self.after = after
            self.changes = changes
        }
    }

    /// The preset-only view can also account for disabled or uncompiled source rows.
    /// Match source ordinals, since rule names and pattern bodies need not be unique.
    public static func inspectPreset(_ imported: [StoryRegexRule], stage: Stage, text: String,
                                     placement: Placement, depth: Int?) -> (text: String, trace: [Trace]) {
        let pipeline = Self().addingPresetRules(imported)
        let result = pipeline.inspect(stage, to: text, placement: placement, depth: depth)
        var ran: [Int: Trace] = [:]
        let selected = pipeline.rules.filter { $0.stage == stage }
        for (rule, trace) in zip(selected, result.trace) {
            if let index = rule.sourceIndex { ran[index] = trace }
        }
        var report = [Trace]()
        for (index, row) in imported.enumerated() where row.stages.contains(where: { $0.rawValue == stage.rawValue }) {
            report.append(ran[index] ?? Trace(name: row.name, outcome: row.enabled ? .invalidPattern : .disabled, firstMatch: nil))
        }
        return (result.text, report)
    }

    /// Inspection and generation use the same rule traversal. No excerpt or captured group
    /// enters a persistent log, and normal generation does not run a second regex search.
    public func inspect(_ stage: Stage, to text: String, placement: Placement, depth: Int? = nil,
                        visibleMessageDepth: Int? = nil) -> (text: String, trace: [Trace]) {
        var trace: [Trace] = []
        let result = evaluate(stage, text: text, placement: placement, depth: depth,
                              visibleMessageDepth: visibleMessageDepth, report: { trace.append($0) })
        return (result, trace)
    }

    func apply(_ stage: Stage, to text: String, placement: Placement, depth: Int? = nil,
               visibleMessageDepth: Int? = nil) -> String {
        evaluate(stage, text: text, placement: placement, depth: depth, visibleMessageDepth: visibleMessageDepth, report: nil)
    }

    /// Tavern promptOnly scripts can format the pending user message. The
    /// native history stage is restricted to material already in the history.
    func promptForCurrentInput(_ text: String) -> String {
        evaluate(.promptHistory, text: text, placement: .action, depth: 0, currentInput: true, report: nil)
    }

    private func evaluate(_ stage: Stage, text: String, placement: Placement, depth: Int?,
                          visibleMessageDepth: Int? = nil, isEdit: Bool = false, currentInput: Bool = false,
                          project: ((Compiled, String, String) -> Void)? = nil,
                          report: ((Trace) -> Void)?) -> String {
        var value = text
        for rule in rules where rule.stage == stage && (!isEdit || rule.runOnEdit) {
            if currentInput && rule.origin == .native { continue }
            guard rule.enabled else { report?(.init(name: rule.name, outcome: .disabled, firstMatch: nil, origin: rule.origin)); continue }
            guard rule.permitsSourceWrite,
                  (rule.placement.isEmpty ? (placement == .action || placement == .narration) : rule.placement.contains(placement.rawValue)) else {
                report?(.init(name: rule.name, outcome: .placement, firstMatch: nil, origin: rule.origin))
                continue
            }
            let effective = rule.countsMessages ? (visibleMessageDepth ?? depth) : depth
            let below = rule.minDepth.map { minimum in minimum >= 0 && effective.map { $0 >= minimum } != true } ?? false
            let above = rule.maxDepth.map { maximum in maximum >= 0 && effective.map { $0 <= maximum } != true } ?? false
            if (effective != nil || rule.templateValues == nil) && (below || above) {
                report?(.init(name: rule.name, outcome: .depth, firstMatch: nil, origin: rule.origin))
                continue
            }
            let shouldShieldImageTags = stage == .display && placement == .narration && rule.origin != .native
                && value.range(of: "[img:", options: .caseInsensitive) != nil
                && rule.body.range(of: "img", options: .caseInsensitive) == nil
            let next = shouldShieldImageTags
                ? StoryImageTagParser.preservingTags(in: value) { shielded in
                    rule.pattern.replace(shielded, template: rule.replacement, trims: rule.trimStrings)
                }
                : rule.pattern.replace(value, template: rule.replacement, trims: rule.trimStrings)
            project?(rule, value, next)
            if let report {
                let match = rule.pattern.firstMatch(in: value, range: NSRange(value.startIndex..., in: value))
                let outcome: Trace.Outcome = match == nil ? .noMatch : (next.utf16.elementsEqual(value.utf16) ? .unchanged : .replaced)
                let changes = outcome == .replaced ? rule.changes(from: value, to: next) : []
                report(.init(name: rule.name, outcome: outcome, firstMatch: match, origin: rule.origin,
                             before: value, after: next, changes: changes))
            }
            value = next
        }
        return value
    }

    public func displayText(_ narration: String, depth: Int? = nil, visibleMessageDepth: Int? = nil) -> String {
        apply(.display, to: narration, placement: .narration, depth: depth, visibleMessageDepth: visibleMessageDepth)
    }

    public var hasDisplayPanelTemplates: Bool { rules.contains { $0.enabled && $0.providesHTML } }

    /// Only for the separate, expanded reasoning card. The prose renderer, action
    /// buttons and speech queue continue to receive the text without reasoning.
    public func thoughtPanels(in original: String, depth: Int, visibleMessageDepth: Int? = nil) -> [String] {
        guard hasDisplayPanelTemplates, var spans = StoryRegexThoughtPanels(original) else { return [] }
        let rendered = evaluate(.display, text: original, placement: .narration, depth: depth,
                                visibleMessageDepth: visibleMessageDepth, project: { rule, before, after in
            spans.update(rule, before: before, after: after)
        }, report: nil)
        return spans.panels(in: rendered)
    }

    /// A paired player's line is one message older than the reply. Keep this
    /// presentation copy independent of the source used for edits and swipes.
    public func displayAction(_ text: String, depth: Int? = nil, visibleMessageDepth: Int? = nil) -> String {
        apply(.display, to: text, placement: .action, depth: depth, visibleMessageDepth: visibleMessageDepth)
    }

    public func sourceText(_ text: String, placement: Placement = .narration, depth: Int? = nil) -> String {
        apply(.source, to: text, placement: placement, depth: depth)
    }

    /// Manual edits only. Existing turns are never re-processed on load or on a swipe.
    public func editedSource(_ text: String, placement: Placement = .narration, depth: Int? = nil,
                             visibleMessageDepth: Int? = nil) -> String {
        evaluate(.source, text: text, placement: placement, depth: depth,
                 visibleMessageDepth: visibleMessageDepth, isEdit: true, report: nil)
    }
}
