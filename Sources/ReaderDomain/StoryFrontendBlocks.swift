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
    /// Prose interleaved with author markup. Its fallback must not
    /// expose the contents of a concealed control when web rendering is off.
    case inlineHTML(source: String, fallback: String)
}

/// Classification only: an HTML segment is untrusted content, not permission to execute it.
public enum StoryFrontendBlockParser {
    // These spans are opaque to native prose and choice extraction. The earliest opener owns its contents.
    private static let opener = try! NSRegularExpression(pattern: #"(?im)(?:^\h*|(?<=>)|(?=`{3,}html\b))(`{3,})([^`\r\n]*)\r?\n|(?:<!doctype\s+html[^>]*>\s*)?<html\b[^>]*>|<template\b[^>]*>|(<!--)"#)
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
            if m.range(at: 3).location != NSNotFound {
                cursor = commentEnd(in: source, after: NSMaxRange(m.range))
                continue
            }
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

    private static func commentEnd(in source: NSString, after start: Int) -> Int {
        let close = source.range(of: "-->", range: NSRange(location: start, length: source.length - start))
        return close.location == NSNotFound ? source.length : NSMaxRange(close)
    }

    public static func containsInteractiveOptions(_ renderedText: String) -> Bool {
        split(renderedText).contains { segment in
            guard case let .html(fragment) = segment else { return false }
            return interactiveOptionHint.firstMatch(in: fragment, range: NSRange(fragment.startIndex..., in: fragment)) != nil
        }
    }

    private static let hint = #"(?i)<(?:!doctype\b|html\b|script\b|div\b|style\b|svg\b|table\b|section\b|main\b|header\b|footer\b|details\b)"#
    private static let attributes = #"(?=[\s/>])(?:"[^"]*"|'[^']*'|[^"'>])*>"#
    private static let start = try! NSRegularExpression(pattern:
        #"(?i)(?:<!doctype\s+html[^>]*>\s*)?<(html|script|div|style|svg|table|section|main|header|footer|span)"#
        + attributes + #"|<(details|comment|summary|background)"# + attributes + #"|((\[img:)|<!--)"#
        + #"|<(UpdateVariable|JSONPatch|json_patch)"# + attributes)
    private static let pairs = Dictionary(uniqueKeysWithValues:
        ["html","script","div","style","svg","table","section","main","header","footer","span",
         "details","comment","summary","background","updatevariable","jsonpatch","json_patch"].map { tag in
            let comment = tag == "script" || tag == "style" ? "" : #"|<!--.*?(?:-->|\z)"#
            return (tag, try! NSRegularExpression(pattern: "(?is)<(/?)" + tag + attributes + comment))
        })
    // Most documents have a single mount. Only index a tag when it
    // recurs, so searching many spans never scans the whole suffix per tag.
    private struct TagCursor {
        var visited = false
        var consumed = Int.max
        var matches = ArraySlice<NSTextCheckingResult>()

        mutating func next(_ pattern: NSRegularExpression, in text: String, from start: Int,
                           to end: Int) -> NSTextCheckingResult? {
            guard start < end else { return nil }
            let range = NSRange(location: start, length: end - start)
            if !visited {
                visited = true
                return pattern.firstMatch(in: text, range: range)
            }
            while let head = matches.first, NSMaxRange(head.range) <= start { matches.removeFirst() }
            // An incomplete outer tag can rewind the search. An opaque region
            // can also end inside what looks like a quoted attribute. In both
            // cases re-scan from the actual boundary owned by the caller.
            if start < consumed || (matches.first?.range.location ?? end) < start {
                matches = pattern.matches(in: text, range: range)[...]
            }
            let result = matches.popFirst()
            consumed = result.map { NSMaxRange($0.range) } ?? end
            return result
        }
    }

    private static let styledDisclosure = try! NSRegularExpression(pattern:
        #"(?is)<summary\s+[^>]*\S\s*>|<summary\s*>[^<]*<[a-z]|<span(?=[\s/>])"#)
    // Match the CSS property, not e.g. background-color or a fractional opacity.
    private static let hiddenStyle =
        #"(?i)\s(?:(?:hidden|inert)\b|aria-hidden\s*=\s*['"]?true\b)"#
        + #"|[;'"=\s](?:display\s*:\s*none\b|visibility\s*:\s*(?:hidden|collapse)\b|opacity\s*:\s*(?:0+(?:\.0+)?|\.0+)%?(?![\d.])"#
        + #"|(?:color|-webkit-text-fill-color)\s*:\s*(?:transparent\b|#(?:[\da-f]{6}00|[\da-f]{3}0)\b|(?:rgba?|hsla?)\s*\((?:[^)/]*/|(?:[^,)/]+,){3})\s*(?:0+(?:\.0+)?|\.0+)%?\s*\)))"#
    private static let hiddenDisclosure = try! NSRegularExpression(pattern: hiddenStyle)
    private static let privateInline = try! NSRegularExpression(pattern: hiddenStyle
        + #"|\s(?:(?:aria-expanded|onclick)\b|role\s*=\s*['"]?button\b)"#)
    private static let inlineBoundary = try! NSRegularExpression(pattern: #"[\r\n<>]"#)
    private static let emphasis = try! NSRegularExpression(
        pattern: #"(?is)<(/?)(span|b|strong|i|em|u|s|mark)"# + attributes + #"|<!--.*?(?:-->|\z)"#)

    /// Only use on prose that has passed the visibility check. An attribute
    /// such as title="x > y" must not leave its suffix in speech or an option.
    static func removingEmphasis(_ text: String) -> String {
        guard text.contains("<") else { return text }
        return emphasis.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
    }

    /// A plain label can stay inside a surrounding option. When part of it
    /// is concealed, only expose the exact visible text ranges to readers of
    /// the original string. Never interpret a tag quoted inside an attribute.
    private static func inlineLabel(in s: String, source: NSString, opening: NSRange, content: NSRange,
                                    recording: Bool, textNodesOnly: Bool) -> (fallback: String, fragments: [NSRange]?) {
        func hasTagInAttribute(_ range: NSRange) -> Bool {
            source.range(of: "<", range: NSRange(location: range.location + 1, length: range.length - 1)).location != NSNotFound
        }
        if privateInline.firstMatch(in: s, range: opening) != nil { return ("…", []) }
        var separate = recording && (textNodesOnly || hasTagInAttribute(opening))
        if source.range(of: "<", range: content).location == NSNotFound {
            return (recording ? "" : source.substring(with: content), separate ? [content] : nil)
        }
        var fragments = [NSRange]()
        var label = "", cursor = content.location
        var hidden = [String]()
        func append(until end: Int) -> Bool {
            guard cursor < end, hidden.isEmpty else { return true }
            let range = NSRange(location: cursor, length: end - cursor)
            guard source.range(of: "<", range: range).location == NSNotFound else { return false }
            if recording { fragments.append(range) } else { label += source.substring(with: range) }
            return true
        }
        for token in emphasis.matches(in: s, range: content) {
            guard append(until: token.range.location) else { return ("…", []) }
            cursor = NSMaxRange(token.range)
            if token.range(at: 1).location == NSNotFound { separate = true; continue }
            if token.range(at: 1).length != 0 {
                if let tag = hidden.last, tag == source.substring(with: token.range(at: 2)).lowercased() { hidden.removeLast() }
            } else if !hidden.isEmpty || privateInline.firstMatch(in: s, range: token.range) != nil {
                if hidden.isEmpty { label += "…" }
                separate = true
                hidden.append(source.substring(with: token.range(at: 2)).lowercased())
            } else if recording && hasTagInAttribute(token.range) { separate = true }
        }
        guard append(until: NSMaxRange(content)) else { return ("…", []) }
        return (label, separate ? fragments : nil)
    }

    private static let summary = try! NSRegularExpression(pattern: #"(?is)^\s*(<summary"# + attributes + #")(.*?)</summary\s*>"#)
    private static let strayClose = try! NSRegularExpression(pattern: #"(?i)</(?:comment|details)\s*>|</?game\s*>"#)

    /// floor and latestFloor use the same numbering. nil/nonpositive depth renders all floors.
    public static func shouldRender(floor: Int, latestFloor: Int, recentFloors: Int?) -> Bool {
        guard floor >= 0, floor <= latestFloor else { return false }
        guard let recentFloors, recentFloors > 0 else { return true }
        return latestFloor - floor < recentFloors
    }

    public static func split(_ text: String) -> [StoryProseSegment] {
        classify(text)
    }

    // A top-level disclosure may need a web view to display its typography.
    // Keep its recap identity without searching inside a web page or example.
    static func recapSegments(in text: String) -> [StoryProseSegment] {
        classify(text, forRecap: true)
    }

    /// A style may wrap an illustration. Only strip prompts from visible
    /// text nodes, preserving the author's attributes and hidden controls.
    public static func inlineIllustrations(in html: String, fallback: String) -> (html: String, fallback: String, prompts: [String]) {
        guard fallback.range(of: "[img:", options: .caseInsensitive) != nil else { return (html, fallback, []) }
        let source = html as NSString
        var result = "", cursor = 0, images = [String]()
        _ = classify(html, textNodesOnly: true) { range in
            guard source.range(of: "[img:", options: .caseInsensitive, range: range).location != NSNotFound else { return }
            let text = source.substring(with: range)
            result += source.substring(with: NSRange(location: cursor, length: range.location - cursor))
            result += StoryImageTagParser.removingPrompts(from: text)
            for case .imagePrompt(let prompt) in StoryImageTagParser.split(text) { images.append(prompt) }
            cursor = NSMaxRange(range)
        }
        result += source.substring(from: cursor)
        return (result, StoryImageTagParser.removingPrompts(from: fallback), images)
    }

    /// Parse directives only in literal prose. A displayed code example or
    /// an unclosed HTML element must not supply a state change.
    public static func literalProse(in text: String) -> [String] {
        let source = text as NSString
        return literalRanges(in: text).map { source.substring(with: $0) }
    }

    /// Spoken narration and optional embedding services see the same prose.
    /// Remove panels before examining control tags so that an example inside
    /// a panel cannot open a control that consumes the following story text.
    public static func narrativeProse(in raw: String) -> String {
        let literal = removingEmphasis(literalProse(in: raw).joined(separator: "\n"))
        let visible = StoryThinkingExtractor.extract(from: StoryMemoryProtocol.visiblePrefix(literal), allowUnclosed: true).prose
        let prose = visible
            .replacingOccurrences(
                of: #"(?is)<(UpdateVariable|JSONPatch|json_patch|script|style|button|select|textarea|form|svg|iframe|canvas|options|choices|small|details|comment|background|summary|pre|code)\b[^>]*>.*?(?:</\1\s*>|\z)"#,
                with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?is)<!--.*?(?:-->|\z)|</?[a-z][^>]*>"#, with: "", options: .regularExpression)
        return StoryImageTagParser.removingPrompts(from: prose).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Keep original UTF-16 offsets when extracting inline directives. This lets
    /// callers remove a choice without touching a neighboring front-end widget.
    static func literalRanges(in text: String) -> [NSRange] {
        var ranges = [NSRange]()
        _ = classify(text) { ranges.append($0) }
        return ranges
    }

    // Range consumers (memory, transcription and choices) need offsets only.
    // Do not copy every excluded HTML page or decode its disclosure bodies.
    private static func classify(_ text: String, textNodesOnly: Bool = false, forRecap: Bool = false,
                                 record: ((NSRange) -> Void)? = nil) -> [StoryProseSegment] {
        var segments: [StoryProseSegment] = []
        func prose(_ s: String) {
            guard !s.isEmpty else { return }
            if case .prose(let previous)? = segments.last { segments[segments.count-1] = .prose(previous + s) }
            else { segments.append(.prose(s)) }
        }
        func standalone(_ s: String, offset: Int) {
            let source = s as NSString
            func textOnly(_ range: NSRange) {
                guard range.length > 0 else { return }
                if let record {
                    record(NSRange(location: offset + range.location, length: range.length))
                    return
                }
                let part = source.substring(with: range)
                prose(strayClose.stringByReplacingMatches(in: part, range: NSRange(part.startIndex..., in: part), withTemplate: ""))
            }
            var spans = [(range: NSRange, fallback: String)]()
            // Keep the line on both sides of an inline control in one layout.
            // Don't promote neighbouring blocks, image prompts or other tags
            // into the page. Literal consumers keep the original offsets.
            func plain(_ range: NSRange) {
                guard !spans.isEmpty else { textOnly(range); return }
                var lineStart = range.location
                var previous = range.location
                var fallback = ""
                for (index, item) in spans.enumerated() {
                    let (span, label) = item
                    let gap = NSRange(location: previous, length: span.location - previous)
                    let breaks = inlineBoundary.matches(in: s, range: gap)
                    if let head = breaks.first, let last = breaks.last {
                        let stop = head.range.location, end = NSMaxRange(last.range)
                        // Keep consecutive marked lines in one document. A plain
                        // paragraph between them must retain its native layout.
                        let between = NSRange(location: stop, length: end - stop)
                        if index > 0 && source.substring(with: between).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            fallback += source.substring(with: gap) + label
                            previous = NSMaxRange(span)
                            continue
                        }
                        if index > 0 {
                            fallback += source.substring(with: NSRange(location: previous, length: stop - previous))
                            segments.append(.inlineHTML(source: source.substring(with: NSRange(location: lineStart, length: stop-lineStart)),
                                                        fallback: fallback))
                            lineStart = stop
                            fallback = ""
                        }
                        textOnly(NSRange(location: lineStart, length: end - lineStart))
                        previous = end
                        lineStart = end
                    }
                    fallback += source.substring(with: NSRange(location: previous, length: span.location-previous)) + label
                    previous = NSMaxRange(span)
                }
                let tail = NSRange(location: previous, length: NSMaxRange(range)-previous)
                let end = inlineBoundary.firstMatch(in: s, range: tail)?.range.location ?? NSMaxRange(range)
                fallback += source.substring(with: NSRange(location: previous, length: end - previous))
                segments.append(.inlineHTML(source: source.substring(with: NSRange(location: lineStart, length: end-lineStart)),
                                            fallback: fallback))
                textOnly(NSRange(location: end, length: NSMaxRange(range)-end))
                spans.removeAll(keepingCapacity: true)
            }
            var cursor = 0, search = 0
            var panel: (start: Int, hasRoot: Bool)?
            func finishPanel() {
                if let panel {
                    segments.append(.html(source.substring(with: NSRange(location: panel.start, length: cursor-panel.start))))
                }
                panel = nil
            }
            var starts = TagCursor(), matches = [String: TagCursor]()
            while let open = starts.next(start, in: s, from: search, to: source.length) {
                if open.range(at: 3).location != NSNotFound {
                    let after = NSMaxRange(open.range)
                    if open.range(at: 4).location != NSNotFound {
                        let start = String.Index(utf16Offset: after, in: s)
                        search = StoryImageTagParser.readPrompt(in: s, from: start)?.end.utf16Offset(in: s) ?? source.length
                        if record == nil {
                            finishPanel()
                            plain(NSRange(location: cursor, length: open.range.location - cursor))
                            textOnly(NSRange(location: open.range.location, length: search - open.range.location))
                            cursor = search
                        }
                    } else {
                        // A commented control is neither a page nor a source of options.
                        finishPanel()
                        plain(NSRange(location: cursor, length: open.range.location - cursor))
                        search = commentEnd(in: source, after: after)
                        cursor = search
                    }
                    continue
                }
                let native = open.range(at: 2).location != NSNotFound
                let patch = open.range(at: 5).location != NSNotFound
                let tag = source.substring(with: open.range(at: patch ? 5 : (native ? 2 : 1))).lowercased()
                search = NSMaxRange(open.range)
                guard let ends = pairs[tag] else { continue }
                var depth = 1, end: Int?, bodyEnd = search
                var next = search
                if source.substring(with: open.range).hasSuffix("/>") { end = next }
                while end == nil, let token = matches[tag, default: TagCursor()].next(ends, in: s, from: next, to: source.length) {
                    next = NSMaxRange(token.range)
                    if token.range(at: 1).location == NSNotFound { continue }
                    if token.range(at: 1).length > 0 { depth -= 1 }
                    else if tag != "script" && tag != "style" && !source.substring(with: token.range).hasSuffix("/>") { depth += 1 }
                    if depth == 0 { bodyEnd = token.range.location; end = next }
                }
                guard let end else {
                    if record != nil {
                        plain(NSRange(location: cursor, length: open.range.location - cursor))
                        return
                    }
                    if tag == "span" {
                        finishPanel()
                        plain(NSRange(location: cursor, length: open.range.location - cursor))
                        // During streaming, do not mount the rest of an unfinished
                        // control (including a later script) as a complete page.
                        prose("…")
                        return
                    }
                    continue
                }
                // A top-level patch is literal input for state review. Tags
                // inside its JSON values are not additional front-end blocks.
                // A panel or control opened first still owns the whole example.
                if patch {
                    search = end
                    continue
                }
                let gap = NSRange(location: cursor, length: open.range.location-cursor)
                if tag == "span" {
                    let content = NSRange(location: search, length: bodyEnd-search)
                    let label = inlineLabel(in: s, source: source, opening: open.range, content: content,
                                            recording: record != nil, textNodesOnly: textNodesOnly)
                    if record == nil {
                        finishPanel()
                        spans.append((NSRange(location: open.range.location, length: end-open.range.location), label.fallback))
                    } else if let fragments = label.fragments {
                        plain(gap)
                        for piece in fragments { textOnly(piece) }
                        cursor = end
                    }
                    search = end
                    continue
                }
                if record != nil {
                    plain(gap)
                    cursor = end
                    search = end
                    continue
                }
                // Styles and scripts adjacent to their mount belong to the same
                // document. Never attach across prose, native cards or fences.
                let support = tag == "style" || tag == "script"
                if let pending = panel, !native, (!pending.hasRoot || support),
                   source.substring(with: gap).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    panel = (pending.start, pending.hasRoot || !support)
                    cursor = end
                    search = end
                    continue
                }
                finishPanel()
                plain(gap)
                if native {
                    if forRecap, hiddenDisclosure.firstMatch(in: s, range: open.range) != nil {
                        cursor = end
                        search = end
                        continue
                    }
                    let body = source.substring(with: NSRange(location: search, length: bodyEnd-search))
                    if tag == "background" { segments.append(.details(summary: "背景剧情", body: body)) }
                    else if tag == "summary" { segments.append(.details(summary: "剧情小总结", body: body)) }
                    else if tag == "details", body.range(of: hint, options: .regularExpression) != nil ||
                        (!forRecap && styledDisclosure.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)) != nil) {
                        panel = (open.range.location, true)
                    } else if tag == "comment" { segments.append(.comment(body)) }
                    else if let title = summary.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)) {
                        if !forRecap || hiddenDisclosure.firstMatch(in: body, range: title.range(at: 1)) == nil {
                            segments.append(.details(summary: (body as NSString).substring(with: title.range(at: 2)),
                                                     body: (body as NSString).substring(from: NSMaxRange(title.range))))
                        }
                    } else { segments.append(.details(summary: "", body: body)) }
                } else { panel = (open.range.location, !support) }
                cursor = end; search = end
            }
            finishPanel()
            plain(NSRange(location: cursor, length: source.length-cursor))
        }
        let source = text as NSString
        var cursor = 0
        for block in opaqueBlocks(in: text) {
            standalone(source.substring(with: NSRange(location: cursor, length: block.range.location-cursor)), offset: cursor)
            if record != nil {
                cursor = NSMaxRange(block.range)
                continue
            }
            let body = source.substring(with: block.body)
            if block.language == nil || block.language == "html" || body.range(of: hint, options: .regularExpression) != nil { segments.append(.html(body)) }
            else { prose(source.substring(with: block.range)) }
            cursor = NSMaxRange(block.range)
        }
        standalone(source.substring(from: cursor), offset: cursor)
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
    case deleteVariable(String), deleteGlobalVariable(String)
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
        segments(script).compactMap(parse)
    }

    public static func segments(_ script: String) -> [String] {
        var segments: [String] = []
        var current = ""
        var quote: Character? = nil
        var nesting: [Character] = []
        var escaped = false
        for ch in script {
            if escaped {
                if ch != "|" || quote != nil { current.append("\\") }
                current.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" {
                escaped = true
                continue
            }
            if let q = quote {
                current.append(ch)
                if ch == q { quote = nil }
                continue
            }
            if ch == "\"" || (ch == "'" && current.last?.isLetter != true) {
                quote = ch
                current.append(ch)
                continue
            }
            if ch == "{" { nesting.append("}") }
            if ch == "[" { nesting.append("]") }
            if nesting.last == ch { nesting.removeLast() }
            if ch == "|" && nesting.isEmpty {
                let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { segments.append(trimmed) }
                current = ""
            } else {
                current.append(ch)
            }
        }
        if escaped { current.append("\\") }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { segments.append(tail) }
        return segments
    }

    public static func parse(_ script: String) -> StorySTscriptCommand? {
        parseInternal(script, pipe: nil, unquote: false)
    }

    /// Interpolate data only after splitting the original pipeline. A command
    /// returned by a script or model is never reinterpreted as another stage.
    public static func parseSegment(_ script: String, pipe: String?) -> StorySTscriptCommand? {
        parseInternal(script, pipe: pipe, unquote: true)
    }

    private static func parseInternal(_ script: String, pipe: String?, unquote: Bool) -> StorySTscriptCommand? {
        let words = script.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        guard let verb = words.first?.lowercased() else { return nil }
        let args = words.dropFirst().first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        func value(_ text: String, implicit: Bool = false) -> String {
            if implicit && text.isEmpty { return pipe ?? "" }
            var literal = text
            if unquote, text.count >= 2, let q = text.first, text.last == q {
                if q == "\"", let decoded = try? JSONDecoder().decode(String.self, from: Data(text.utf8)) {
                    literal = decoded
                } else if q == "'" {
                    literal = String(text.dropFirst().dropLast()).replacingOccurrences(of: "\\'", with: "'")
                }
            }
            guard let pipe else { return literal }
            return literal.replacingOccurrences(of: "{{pipe}}", with: pipe, options: .caseInsensitive)
        }
        func pair(_ input: String, prefix: String = "") -> (String, String)? {
            let rest = !prefix.isEmpty && input.hasPrefix(prefix) ? input.dropFirst(prefix.count) : input[...]
            var escaped = false
            let end: String.Index
            if let q = rest.first, q == "\"" || q == "'" {
                guard let closing = rest.indices.dropFirst().first(where: { i in
                    if escaped { escaped = false; return false }
                    if rest[i] == "\\" { escaped = true; return false }
                    return rest[i] == q
                }) else { return nil }
                end = rest.index(after: closing)
            } else {
                end = rest.firstIndex(where: \.isWhitespace) ?? rest.endIndex
            }
            let token = String(rest[..<end])
            let key = unquote ? value(token) : token.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            let tail = rest[end...]
            guard !key.isEmpty, tail.first?.isWhitespace == true || (tail.isEmpty && pipe != nil) else { return nil }
            return (key, value(tail.trimmingCharacters(in: .whitespacesAndNewlines), implicit: true))
        }
        switch verb {
        case "/setinput", "/input": return .setInput(value(args, implicit: true))
        case "/appendinput": return .appendInput(value(args, implicit: true))
        case "/send": return .send(value(args, implicit: true))
        case "/echo", "/pass", "/return": return .echo(value(args, implicit: true))
        case "/trigger": return .trigger(value(args))
        case "/gen": return .gen(value(args, implicit: true))
        case "/genraw": return .genRaw(value(args, implicit: true))
        case "/flushinject": return .flushInject(args.isEmpty ? nil : value(args))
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
            let content = value(bodyParts.joined(separator: " "), implicit: true)
            return content.isEmpty ? nil : .inject(id: id, content: content, position: position, depth: depth)
        case "/setlore", "/setworldbook", "/upsertlore":
            guard let (title, content) = pair(args), !content.isEmpty else { return nil }
            return .setLorebook(title: title, content: content)
        case "/setpreset":
            guard let (identifier, flag) = pair(args) else { return nil }
            let rawFlag = flag.lowercased()
            guard ["true", "1", "on", "yes", "false", "0", "off", "no"].contains(rawFlag) else { return nil }
            let enabled = ["true", "1", "on", "yes"].contains(rawFlag)
            return .setPresetEntryEnabled(identifier: identifier, enabled: enabled)
        case "/getchatmessages": return .getChatMessages(args.isEmpty ? nil : value(args))
        case "/getlorebook", "/getworldbook": return .getLorebook(args.isEmpty ? nil : value(args))
        case "/getpreset": return .getPreset(args.isEmpty ? nil : value(args))
        case "/getvar", "/xbgetvar", "/getglobalvar", "/flushvar", "/flushglobalvar", "/incvar", "/decvar", "/incglobalvar", "/decglobalvar":
            let key = value(args.hasPrefix("key=") ? String(args.dropFirst(4)) : args)
            guard !key.isEmpty else { return nil }
            switch verb.lowercased() {
            case "/getglobalvar": return .getGlobalVariable(key)
            case "/flushvar": return .deleteVariable(key)
            case "/flushglobalvar": return .deleteGlobalVariable(key)
            case "/incvar": return .incVariable(key)
            case "/decvar": return .decVariable(key)
            case "/incglobalvar": return .incGlobalVariable(key)
            case "/decglobalvar": return .decGlobalVariable(key)
            default: return .getVariable(key)
            }
        case "/setvar", "/xbsetvar", "/sendas", "/setglobalvar", "/addvar", "/addglobalvar":
            let asName = verb == "/sendas"
            guard let (key, body) = pair(args, prefix: asName ? "name=" : "key=") else { return nil }
            if verb == "/setglobalvar" { return .setGlobalVariable(key: key, value: body) }
            if verb == "/addvar" { return .addVariable(key: key, delta: body) }
            if verb == "/addglobalvar" { return .addGlobalVariable(key: key, delta: body) }
            return asName ? .sendAs(name: key, text: body) : .setVariable(key: key, value: body)
        default: return nil
        }
    }
}
