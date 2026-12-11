import Foundation

/// Turn positions are zero-based display indices; sequence IDs need not be contiguous.
public enum StoryTurnFoldPolicy {
    public static let storageKey = "story.theater.foldRecentTurns", defaultLimit = 5
    public static let options = [3, 5, 10, 0]
    public static func normalizedLimit(_ value: Int) -> Int { options.contains(value) ? value : defaultLimit }
    public static func shouldFold(turnPosition: Int, totalCount: Int, keepRecentCount: Int, isManuallyExpanded: Bool) -> Bool {
        let recent = normalizedLimit(keepRecentCount)
        return !isManuallyExpanded && recent > 0 && turnPosition >= 0 && turnPosition < totalCount && totalCount - turnPosition > recent
    }
}

public enum StoryProseSegment: Equatable, Sendable {
    case prose(String), html(String), details(summary: String, body: String), comment(String)
}

/// Classification only: an HTML segment is untrusted content, not permission to execute it.
public enum StoryFrontendBlockParser {
    // These spans are opaque to native prose and choice extraction. The earliest opener owns its contents.
    private static let opener = try! NSRegularExpression(pattern: #"(?im)(?:^\h*|(?<=>)|(?=`{3,}html\b))(`{3,})([^`\r\n]*)\r?\n|(?:<!doctype\s+html[^>]*>\s*)?<html\b[^>]*>|<template\b[^>]*>"#)
    private static let htmlTag = try! NSRegularExpression(pattern: #"(?i)<(/?)html\b[^>]*>"#)
    private static let templateTag = try! NSRegularExpression(pattern: #"(?i)<(/?)template\b[^>]*>"#)
    private static let interactiveOptionHint = try! NSRegularExpression(pattern: #"(?i)<(?:options|choices)\b|oracle-panel|option-region"#)

    private static func matchingEnd(of tagRegex: NSRegularExpression, in text: String, from start: Int) -> Int {
        let length = (text as NSString).length
        var cursor = start, depth = 1
        while depth > 0 {
            guard let token = tagRegex.firstMatch(in: text, range: NSRange(location: cursor, length: length - cursor)) else { return length }
            depth += token.range(at: 1).length == 0 ? 1 : -1
            cursor = NSMaxRange(token.range)
        }
        return cursor
    }

    static func opaqueBlocks(in text: String) -> [(range: NSRange, body: NSRange, language: String?)] {
        let source = text as NSString
        var blocks: [(NSRange, NSRange, String?)] = [], cursor = 0
        while let m = opener.firstMatch(in: text, options: [.withoutAnchoringBounds, .withTransparentBounds], range: NSRange(location: cursor, length: source.length - cursor)) {
            if m.range(at: 1).location != NSNotFound {
                let fence = NSRegularExpression.escapedPattern(for: source.substring(with: m.range(at: 1)))
                let lang = source.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces).lowercased()
                let bodyStart = NSMaxRange(m.range)
                var fenceSearchStart = bodyStart
                if lang == "html" || source.substring(from: bodyStart).range(of: #"(?is)\A\s*(?:<!doctype\b|<html\b)"#, options: .regularExpression) != nil,
                   let closeHTML = htmlTag.firstMatch(in: text, range: NSRange(location: bodyStart, length: source.length - bodyStart)) {
                    let afterTag = NSMaxRange(closeHTML.range)
                    fenceSearchStart = closeHTML.range(at: 1).length == 0
                        ? matchingEnd(of: htmlTag, in: text, from: afterTag)
                        : afterTag
                }
                let closeFence = try! NSRegularExpression(pattern: "(?m)^\\h*\(fence)\\h*(?=\\r?$)")
                if let endMatch = closeFence.firstMatch(in: text, options: [.withoutAnchoringBounds, .withTransparentBounds], range: NSRange(location: fenceSearchStart, length: source.length - fenceSearchStart)) {
                    cursor = NSMaxRange(endMatch.range)
                    blocks.append((NSRange(location: m.range.location, length: cursor - m.range.location),
                                   NSRange(location: bodyStart, length: endMatch.range.location - bodyStart), lang))
                } else {
                    cursor = source.length
                    blocks.append((NSRange(location: m.range.location, length: cursor - m.range.location),
                                   NSRange(location: bodyStart, length: cursor - bodyStart), lang))
                }
            } else {
                let tokenText = source.substring(with: m.range).lowercased()
                let regex = tokenText.hasPrefix("<template") ? templateTag : htmlTag
                cursor = matchingEnd(of: regex, in: text, from: NSMaxRange(m.range))
                let range = NSRange(location: m.range.location, length: cursor - m.range.location)
                blocks.append((range, range, nil))
            }
        }
        return blocks
    }

    public static func containsInteractiveOptions(_ renderedText: String) -> Bool {
        split(renderedText).contains { segment in
            guard case let .html(fragment) = segment else { return false }
            return interactiveOptionHint.firstMatch(in: fragment, range: NSRange(fragment.startIndex..., in: fragment)) != nil
        }
    }

    private static let hint = #"(?i)<(?:!doctype\b|html\b|script\b|div\b|style\b|svg\b|table\b|section\b|main\b|header\b|footer\b|details\b)"#
    private static let start = try! NSRegularExpression(pattern: #"(?i)(?:<!doctype\s+html[^>]*>\s*)?<(html|script|div|style|svg|table|section|main|header|footer)\b[^>]*>|<(details|comment|summary|background)\b[^>]*>"#)

    private static let summary = try! NSRegularExpression(pattern: #"(?is)^\s*<summary\b[^>]*>(.*?)</summary\s*>"#)
    private static let strayClose = try! NSRegularExpression(pattern: #"(?i)</(?:comment|details)\s*>|</?game\s*>"#)

    /// floor and latestFloor use the same numbering. nil/nonpositive depth renders all floors.
    public static func shouldRender(floor: Int, latestFloor: Int, recentFloors: Int?) -> Bool {
        guard floor >= 0, floor <= latestFloor else { return false }
        guard let recentFloors, recentFloors > 0 else { return true }
        return latestFloor - floor < recentFloors
    }

    public static func split(_ text: String) -> [StoryProseSegment] {
        var segments: [StoryProseSegment] = []
        func prose(_ s: String) {
            guard !s.isEmpty else { return }
            if case .prose(let previous)? = segments.last { segments[segments.count-1] = .prose(previous + s) }
            else { segments.append(.prose(s)) }
        }
        func standalone(_ s: String) {
            let source = s as NSString
            func plain(_ range: NSRange) {
                let part = source.substring(with: range)
                prose(strayClose.stringByReplacingMatches(in: part, range: NSRange(part.startIndex..., in: part), withTemplate: ""))
            }
            var cursor = 0, search = 0
            while let open = start.firstMatch(in: s, range: NSRange(location: search, length: source.length-search)) {
                let native = open.range(at: 2).location != NSNotFound
                let tag = source.substring(with: open.range(at: native ? 2 : 1)).lowercased()
                let ends = try! NSRegularExpression(pattern: "(?i)<(/?)\(tag)\\b[^>]*>")
                search = NSMaxRange(open.range)
                var depth = 1, end: Int?, bodyEnd = search
                var next = search
                if source.substring(with: open.range).hasSuffix("/>") { end = next }
                while end == nil, let token = ends.firstMatch(in: s, range: NSRange(location: next, length: source.length-next)) {
                    next = NSMaxRange(token.range)
                    if token.range(at: 1).length > 0 { depth -= 1 }
                    else if !source.substring(with: token.range).hasSuffix("/>") { depth += 1 }
                    if depth == 0 { bodyEnd = token.range.location; end = next }
                }
                guard let end else { continue }
                plain(NSRange(location: cursor, length: open.range.location-cursor))
                if native {
                    let body = source.substring(with: NSRange(location: search, length: bodyEnd-search))
                    if tag == "background" { segments.append(.details(summary: "背景剧情", body: body)) }
                    else if tag == "summary" { segments.append(.details(summary: "剧情小总结", body: body)) }
                    else if tag == "details", body.range(of: hint, options: .regularExpression) != nil {
                        segments.append(.html(source.substring(with: NSRange(location: open.range.location, length: end-open.range.location))))
                    } else if tag == "comment" { segments.append(.comment(body)) }
                    else if let title = summary.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)) {
                        segments.append(.details(summary: (body as NSString).substring(with: title.range(at: 1)),
                                                 body: (body as NSString).substring(from: NSMaxRange(title.range))))
                    } else { segments.append(.details(summary: "", body: body)) }
                } else { segments.append(.html(source.substring(with: NSRange(location: open.range.location, length: end-open.range.location)))) }
                cursor = end; search = end
            }
            plain(NSRange(location: cursor, length: source.length-cursor))
        }
        let source = text as NSString
        var cursor = 0
        for block in opaqueBlocks(in: text) {
            standalone(source.substring(with: NSRange(location: cursor, length: block.range.location-cursor)))
            let body = source.substring(with: block.body)
            if block.language == nil || block.language == "html" || body.range(of: hint, options: .regularExpression) != nil { segments.append(.html(body)) }
            else { prose(source.substring(with: block.range)) }
            cursor = NSMaxRange(block.range)
        }
        standalone(source.substring(from: cursor))
        return segments
    }
}

public enum StoryImmersiveTemplateRenderer {
    /// Flat YAML scalars, fenced/XML JSON objects, [name]...[/name], then caller-supplied
    /// field patterns (first capture). Later formats override earlier ones.
    public static func extract(_ text: String, patterns: [String: String] = [:]) -> [String: String] {
        let source = text as NSString
        var fields: [String: String] = [:]
        func matches(_ pattern: String, _ visit: (NSTextCheckingResult) -> Void) {
            guard let re = try? NSRegularExpression(pattern: pattern) else { return }
            for m in re.matches(in: text, range: NSRange(location: 0, length: source.length)) { visit(m) }
        }
        matches(#"(?m)^\h*([^:\s<>\[\]{}]+):\h+([^\r\n]+)$"#) { m in
            let value = source.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
            fields[source.substring(with: m.range(at: 1))] = (StoryVariablePath.json(value) as? String) ?? value
        }
        func mergeJSON(_ range: NSRange) {
            guard let object = StoryVariablePath.json(source.substring(with: range)) as? [String: Any] else { return }
            for (key, value) in object { fields[key] = StoryVariablePath.text(value) }
        }
        matches(#"(?is)```(?:json)?\h*\r?\n(.*?)```"#) { mergeJSON($0.range(at: 1)) }
        matches(#"(?s)<([\w:.-]+)(?:\s+[^>]*)?>\s*(\{.*?\})\s*</\1>"#) { mergeJSON($0.range(at: 2)) }
        matches(#"(?s)\[([^\[\]/]+)\](.*?)\[/\1\]"#) { fields[source.substring(with: $0.range(at: 1))] = source.substring(with: $0.range(at: 2)) }
        for (key, pattern) in patterns {
            matches(pattern) { m in
                let range = m.numberOfRanges > 1 ? m.range(at: 1) : m.range
                if range.location != NSNotFound { fields[key] = source.substring(with: range) }
            }
        }
        return fields
    }

    /// Literal, nonrecursive substitution. The result retains the trust level of the inputs.
    public static func render(_ template: String, variables: [String: String]) -> String {
        let re = try! NSRegularExpression(pattern: #"\[\[([^\[\]]+)\]\]"#)
        let source = template as NSString
        var end = 0, result = ""
        for m in re.matches(in: template, range: NSRange(location: 0, length: source.length)) {
            result += source.substring(with: NSRange(location: end, length: m.range.location-end))
            result += StoryVariablePath.read(source.substring(with: m.range(at: 1)), in: variables) ?? ""
            end = NSMaxRange(m.range)
        }
        return result + source.substring(from: end)
    }
}

public enum StorySTscriptCommand: Equatable, Sendable {
    case getGlobalVariable(String), setGlobalVariable(key: String, value: String), addVariable(key: String, delta: String), incVariable(String), decVariable(String)
    case addGlobalVariable(key: String, delta: String), incGlobalVariable(String), decGlobalVariable(String)
    case getChatMessages(String?), getLorebook(String?), getPreset(String?)
    case setInput(String), appendInput(String), send(String), sendAs(name: String, text: String), setVariable(key: String, value: String), getVariable(String), echo(String), trigger(String)
    case setLorebook(title: String, content: String), setPresetEntryEnabled(identifier: String, enabled: Bool)
    case inject(id: String, content: String, position: String, depth: Int), flushInject(String?)
    case gen(String), genRaw(String)
}

/// Parse one bridge message into data; no evaluation, network, submission or DB access.
public enum StorySTscriptCommandParser {
    /// Splits unquoted `|` pipeline segments while respecting single/double quotes and `{{...}}`.
    public static func splitCommands(_ script: String) -> [StorySTscriptCommand] {
        var segments: [String] = []
        var current = ""
        var quote: Character? = nil
        var escaped = false
        for ch in script {
            if escaped {
                current.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" {
                current.append(ch)
                escaped = true
                continue
            }
            if let q = quote {
                current.append(ch)
                if ch == q { quote = nil }
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
                current.append(ch)
                continue
            }
            if ch == "|" {
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { segments.append(trimmed) }
                current = ""
            } else {
                current.append(ch)
            }
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { segments.append(tail) }
        return segments.compactMap(parse)
    }

    public static func parse(_ script: String) -> StorySTscriptCommand? {
        let words = script.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard let verb = words.first else { return nil }
        let args = words.dropFirst().first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch verb.lowercased() {
        case "/setinput": return .setInput(args)
        case "/appendinput": return .appendInput(args)
        case "/send": return .send(args)
        case "/echo": return .echo(args)
        case "/trigger": return .trigger(args)
        case "/gen": return .gen(args)
        case "/genraw": return .genRaw(args)
        case "/flushinject": return .flushInject(args.isEmpty ? nil : args)
        case "/inject":
            var position = "after_prompt"
            var depth = 4
            var id = "stscript_inject"
            var bodyParts: [String] = []
            for part in args.split(whereSeparator: \.isWhitespace) {
                let tok = String(part)
                if tok.hasPrefix("id=") { id = String(tok.dropFirst(3)) }
                else if tok.hasPrefix("position=") || tok.hasPrefix("pos=") {
                    let val = tok.hasPrefix("position=") ? String(tok.dropFirst(9)) : String(tok.dropFirst(4))
                    position = val == "chat" ? "in_chat" : (val == "before" ? "before_prompt" : val)
                } else if tok.hasPrefix("depth="), let d = Int(tok.dropFirst(6)) {
                    depth = max(0, d)
                } else {
                    bodyParts.append(tok)
                }
            }
            let content = bodyParts.joined(separator: " ")
            return content.isEmpty ? nil : .inject(id: id, content: content, position: position, depth: depth)
        case "/setlore", "/setworldbook", "/upsertlore":
            let parts = args.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard parts.count == 2 else { return nil }
            let title = String(parts[0]).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            let content = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            return (!title.isEmpty && !content.isEmpty) ? .setLorebook(title: title, content: content) : nil
        case "/setpreset":
            let parts = args.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard parts.count == 2 else { return nil }
            let identifier = String(parts[0]).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            let rawFlag = String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let enabled = ["true", "1", "on", "yes"].contains(rawFlag)
            return identifier.isEmpty ? nil : .setPresetEntryEnabled(identifier: identifier, enabled: enabled)
        case "/getchatmessages": return .getChatMessages(args.isEmpty ? nil : args)
        case "/getlorebook", "/getworldbook": return .getLorebook(args.isEmpty ? nil : args)
        case "/getpreset": return .getPreset(args.isEmpty ? nil : args)
        case "/getvar", "/xbgetvar", "/getglobalvar", "/incvar", "/decvar", "/incglobalvar", "/decglobalvar":
            let key = args.hasPrefix("key=") ? String(args.dropFirst(4)) : args
            guard !key.isEmpty else { return nil }
            switch verb.lowercased() {
            case "/getglobalvar": return .getGlobalVariable(key)
            case "/incvar": return .incVariable(key)
            case "/decvar": return .decVariable(key)
            case "/incglobalvar": return .incGlobalVariable(key)
            case "/decglobalvar": return .decGlobalVariable(key)
            default: return .getVariable(key)
            }
        case "/setvar", "/xbsetvar", "/sendas", "/setglobalvar", "/addvar", "/addglobalvar":
            let asName = verb.lowercased() == "/sendas"
            let prefix = asName ? "name=" : "key="
            let rest = args.hasPrefix(prefix) ? args.dropFirst(prefix.count) : args[...]
            let key: Substring, tail: Substring
            if let q = rest.first, q == "\"" || q == "'" {
                guard let close = rest.dropFirst().firstIndex(of: q) else { return nil }
                key = rest[rest.index(after: rest.startIndex)..<close]; tail = rest[rest.index(after: close)...]
            } else {
                key = rest.prefix { !$0.isWhitespace }; tail = rest.dropFirst(key.count)
            }
            guard !key.isEmpty, tail.first?.isWhitespace == true else { return nil }
            let value = tail.trimmingCharacters(in: .whitespacesAndNewlines)
            if verb.lowercased() == "/setglobalvar" { return .setGlobalVariable(key: String(key), value: value) }
            if verb.lowercased() == "/addvar" { return .addVariable(key: String(key), delta: value) }
            if verb.lowercased() == "/addglobalvar" { return .addGlobalVariable(key: String(key), delta: value) }
            return asName ? .sendAs(name: String(key), text: value) : .setVariable(key: String(key), value: value)
        default: return nil
        }
    }
}
