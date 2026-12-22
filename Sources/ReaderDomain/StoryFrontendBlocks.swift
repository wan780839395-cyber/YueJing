import Foundation

/// Turn positions are zero-based display indices; sequence IDs need not be contiguous.
public enum StoryTurnFoldPolicy {
    public static let storageKey = "story.theater.foldRecentTurns", defaultLimit = 5
    public static let options = [1, 2, 3, 5, 10, 0]
    public static func normalizedLimit(_ value: Int) -> Int { value >= 0 ? value : defaultLimit }
    public static func shouldFold(turnPosition: Int, totalCount: Int, keepRecentCount: Int, isManuallyExpanded: Bool) -> Bool {
        let recent = normalizedLimit(keepRecentCount)
        return !isManuallyExpanded && recent > 0 && turnPosition >= 0 && turnPosition < totalCount && totalCount - turnPosition > recent
    }
    public static func shouldFoldPrologue(totalTurnsCount: Int, keepRecentCount: Int, isManuallyExpanded: Bool) -> Bool {
        let recent = normalizedLimit(keepRecentCount)
        return !isManuallyExpanded && recent > 0 && totalTurnsCount > recent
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
    private static let fenceOpening = #"(?m:(?:^\h*|(?<=>)|(?=`{3,}html\b))(`{3,})([^`\r\n]*)\r?\n)"#
    private static let htmlDocument = try! NSRegularExpression(pattern:
        #"(?is)\s*(?:<!doctype\s+html[^>]*>\s*)?<html"# + attributes)
    private static let interactiveOptionHint = try! NSRegularExpression(pattern: #"(?i)<(?:options|choices)\b|oracle-panel|option-region"#)

    private static func matchingEnd(of tagRegex: NSRegularExpression, in text: String, from start: Int) -> Int {
        let length = (text as NSString).length
        var cursor = start, depth = 1
        while depth > 0 {
            guard let token = tagRegex.firstMatch(in: text, range: NSRange(location: cursor, length: length - cursor)) else { return length }
            if token.range(at: 1).location != NSNotFound {
                depth += token.range(at: 1).length == 0 ? 1 : -1
            }
            cursor = NSMaxRange(token.range)
        }
        return cursor
    }

    // A fence is a document only when it is the outermost opener. A template
    // or HTML example inside a mask, a script or a patch belongs to its owner.
    private static func fenceBody(in text: String, after open: NSTextCheckingResult) -> (end: Int, value: NSRange, html: Bool) {
        let source = text as NSString
        let fence = NSRegularExpression.escapedPattern(for: source.substring(with: open.range(at: 7)))
        let lang = source.substring(with: open.range(at: 8)).trimmingCharacters(in: .whitespaces).lowercased()
        let bodyStart = NSMaxRange(open.range)
        var search = bodyStart
        if let tag = htmlDocument.firstMatch(in: text, options: .anchored,
                                            range: NSRange(location: bodyStart, length: source.length - bodyStart)),
           let ends = pairs["html"] {
            search = matchingEnd(of: ends, in: text, from: NSMaxRange(tag.range))
        }
        let close = try! NSRegularExpression(pattern: "(?m)^\\h*\(fence)\\h*(?=\\r?$)")
        let end = close.firstMatch(in: text, options: [.withoutAnchoringBounds, .withTransparentBounds],
                                   range: NSRange(location: search, length: source.length - search))?.range
        return (end.map(NSMaxRange) ?? source.length,
                NSRange(location: bodyStart, length: (end?.location ?? source.length) - bodyStart), lang == "html")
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
    static let attributes = #"(?=[\s/>])(?:"[^"]*"|'[^']*'|[^"'>])*>"#
    // A closing tag inside another element's quoted attribute or a script
    // string is not the end of its parent. Keep such text in the document.
    static let attributedTag = #"<[a-z][\w:.-]*\s(?:"[^"]*"|'[^']*'|[^"'<>])*>"#
    private static let rawText = ["script", "style", "textarea"].map {
        "<" + $0 + attributes + #".*?(?:</"# + $0 + #"\s*>|\z)"#
    }.joined(separator: "|")
    private static let start = try! NSRegularExpression(pattern:
        #"(?i)(?:<!doctype\s+html[^>]*>\s*)?<(html|template|script|div|style|svg|table|section|main|header|footer|span|b|strong|i|em|u|s|mark)"#
        + attributes + #"|<(details|comment|summary|background)"# + attributes + #"|((\[img:)|<!--)"#
        + #"|<(UpdateVariable|JSONPatch|json_patch)"# + attributes
        + #"|<(small|choices|options|option|li|ul|ol|p)"# + attributes + "|" + fenceOpening
        + #"|<(pre|code|textarea)"# + attributes + "|(" + attributedTag + ")")
    private static let pairs = Dictionary(uniqueKeysWithValues:
        ["html","template","script","div","style","svg","table","section","main","header","footer","span",
         "b","strong","i","em","u","s","mark","small","choices","options","option","li","ul","ol","p",
         "details","comment","summary","background","updatevariable","jsonpatch","json_patch",
         "pre","code","textarea"].map { tag in
            if ["script", "style", "textarea", "updatevariable", "jsonpatch", "json_patch"].contains(tag) {
                return (tag, try! NSRegularExpression(pattern: "(?i)</(" + tag + #")\s*>"#))
            }
            let ignored = #"|<!--.*?(?:-->|\z)|"# + rawText + "|" + attributedTag
            return (tag, try! NSRegularExpression(pattern: "(?is)<(/?)" + tag + attributes + ignored))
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
                return pattern.firstMatch(in: text, options: [.withoutAnchoringBounds, .withTransparentBounds], range: range)
            }
            while let head = matches.first, NSMaxRange(head.range) <= start { matches.removeFirst() }
            // An incomplete outer tag can rewind the search. An opaque region
            // can also end inside what looks like a quoted attribute. In both
            // cases re-scan from the actual boundary owned by the caller.
            if start < consumed || (matches.first?.range.location ?? end) < start {
                matches = pattern.matches(in: text, options: [.withoutAnchoringBounds, .withTransparentBounds], range: range)[...]
            }
            let result = matches.popFirst()
            consumed = result.map { NSMaxRange($0.range) } ?? end
            return result
        }
    }

    private static let styledDisclosure = try! NSRegularExpression(pattern:
        #"(?is)<summary\s+[^>]*\S\s*>|<summary\s*>[^<]*<[a-z]|<(?:span|b|strong|i|em|u|s|mark)(?=[\s/>])"#)
    // Match the CSS property, not e.g. background-color or a fractional opacity.
    private static let hiddenStyle = try! NSRegularExpression(pattern:
        #"(?i)(?:^|;)\s*(?:display\s*:\s*none\b|visibility\s*:\s*(?:hidden|collapse)\b|opacity\s*:\s*(?:0+(?:\.0+)?|\.0+)%?(?![\d.])"#
        + #"|(?:color|-webkit-text-fill-color)\s*:\s*(?:transparent\b|#(?:[\da-f]{6}00|[\da-f]{3}0)\b|(?:rgba?|hsla?)\s*\((?:[^)/]*/|(?:[^,)/]+,){3})\s*(?:0+(?:\.0+)?|\.0+)%?\s*\)))"#)
    private static let attribute = try! NSRegularExpression(
        pattern: #"\s+([^\s"'<>/=]+)(?:\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+)))?"#)

    // Match actual attributes. A title, class or data property can contain
    // the words "hidden" and "onclick" without concealing its label.
    private enum Label { case text, concealed, control }

    private static func labelKind(_ source: NSString, _ opening: NSRange, option: Bool = false) -> Label {
        guard source.rangeOfCharacter(from: .whitespacesAndNewlines, options: [], range: opening).location != NSNotFound else {
            return .text
        }
        let tag = source.substring(with: opening)
        let text = tag as NSString
        var kind = Label.text
        for match in attribute.matches(in: tag, range: NSRange(location: 0, length: text.length)) {
            func value() -> String {
                for i in 2...4 where match.range(at: i).location != NSNotFound {
                    return text.substring(with: match.range(at: i))
                }
                return ""
            }
            switch text.substring(with: match.range(at: 1)).lowercased() {
            case "hidden", "inert": return .concealed
            case "aria-hidden": if value().lowercased() == "true" { return .concealed }
            case "style":
                let css = value()
                if hiddenStyle.firstMatch(in: css, range: NSRange(css.startIndex..., in: css)) != nil { return .concealed }
            case "aria-expanded", "onclick": kind = .control
            case "role": if ["button", "option", "radio"].contains(value().lowercased()) { kind = .control }
            case "disabled": if option { return .concealed }
            case "aria-disabled": if option && value().lowercased() == "true" { return .concealed }
            default: continue
            }
        }
        return kind
    }

    private static func isConcealed(_ source: NSString, _ opening: NSRange, control: Bool = false,
                                    option: Bool = false) -> Bool {
        let kind = labelKind(source, opening, option: option)
        return kind == .concealed || (control && kind == .control)
    }
    private static let inlineBoundary = try! NSRegularExpression(pattern: #"[\r\n<>]"#)
    private static let emphasis = try! NSRegularExpression(
        pattern: #"(?is)<(/?)(span|b|strong|i|em|u|s|mark)"# + attributes + #"|<!--.*?(?:-->|\z)"#)

    private static let markup = try! NSRegularExpression(
        pattern: #"(?is)<!--.*?(?:-->|\z)|<(/?)([a-z][\w:.-]*)"# + attributes)
    private static let inlineTags: Set<String> = ["span","b","strong","i","em","u","s","mark"]

    /// Follow the same marker boundaries when displaying a panel, counting
    /// repeated image slots and restoring the original reply. Script text
    /// and attribute values are author data and must remain byte-for-byte.
    struct ImageMarkerCursor {
        private static let marker = try! NSRegularExpression(pattern:
            #"(?is)(\[img:)|<!--.*?(?:-->|\z)|<(script|style|textarea)"# + attributes
            + #".*?(?:</\2\s*>|\z)|<(/?)([a-z][\w:.-]*)"# + attributes)
        private static let void = Set(["area","base","br","col","embed","hr","img","input","link","meta","source","track","wbr"])
        private static let opaque = Set(["head","template","pre","code","choices","options","jsonpatch","json_patch","updatevariable"])
        private var tags = TagCursor()
        private var mask: String?
        private var depth = 0

        mutating func next(in text: String, from index: String.Index) -> Range<String.Index>? {
            let source = text as NSString
            var search = index.utf16Offset(in: text)
            while let token = tags.next(Self.marker, in: text, from: search, to: source.length) {
                search = NSMaxRange(token.range)
                if token.range(at: 1).location != NSNotFound {
                    if mask == nil { return Range(token.range, in: text) }
                    continue
                }
                guard token.range(at: 4).location != NSNotFound else { continue }
                let tag = source.substring(with: token.range(at: 4)).lowercased()
                if token.range(at: 3).length > 0 {
                    if mask == tag {
                        depth -= 1
                        if depth == 0 { mask = nil }
                    }
                } else if !Self.void.contains(tag) && !source.substring(with: token.range).hasSuffix("/>") {
                    if mask == tag { depth += 1 }
                    else if mask == nil && (Self.opaque.contains(tag) || isConcealed(source, token.range, control: inlineTags.contains(tag))) {
                        mask = tag
                        depth = 1
                    }
                }
            }
            return nil
        }
    }

    /// Keep the surrounding source untouched. Only convert the text of a
    /// supported choice list; never strip arbitrary widgets down to commands.
    static func optionText(_ body: String) -> (text: String, hasControls: Bool)? {
        guard body.contains("<") else { return (body, false) }
        let source = body as NSString
        var cursor = 0, result = "", concealed = [String]()
        var hasControls = false
        for token in markup.matches(in: body, range: NSRange(location: 0, length: source.length)) {
            if concealed.isEmpty {
                result += source.substring(with: NSRange(location: cursor, length: token.range.location - cursor))
            }
            cursor = NSMaxRange(token.range)
            guard token.range(at: 1).location != NSNotFound else { continue }
            let tag = source.substring(with: token.range(at: 2)).lowercased()
            let row = tag == "option" || tag == "li" || tag == "p" || tag == "br"
            if tag == "user" || tag == "char" {
                if concealed.isEmpty { result += source.substring(with: token.range) }
                continue
            }
            guard row || inlineTags.contains(tag) || tag == "ol" || tag == "ul" || tag == "button" else { return nil }
            if token.range(at: 1).length > 0 {
                if concealed.last == tag { concealed.removeLast() }
            } else if tag != "br", !source.substring(with: token.range).hasSuffix("/>") {
                let kind = labelKind(source, token.range, option: true)
                let control = tag == "button" || kind == .control
                hasControls = hasControls || control
                if !concealed.isEmpty || control || kind == .concealed {
                    if (row || control) && concealed.isEmpty { result += "\n" }
                    concealed.append(tag)
                }
            }
            if row && concealed.isEmpty { result += "\n" }
        }
        guard concealed.isEmpty else { return nil }
        result += source.substring(from: cursor)
        return (result, hasControls)
    }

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
        if isConcealed(source, opening, control: true) { return ("…", []) }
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
            } else if !hidden.isEmpty || isConcealed(source, token.range, control: true) {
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
    static func literalRanges(in text: String, forActions: Bool = false) -> [NSRange] {
        var ranges = [NSRange]()
        _ = classify(text, forActions: forActions) { ranges.append($0) }
        return ranges
    }

    // Range consumers (memory, transcription and choices) need offsets only.
    // Do not copy every excluded HTML page or decode its disclosure bodies.
    private static func classify(_ text: String, textNodesOnly: Bool = false, forRecap: Bool = false, forActions: Bool = false,
                                 record: ((NSRange) -> Void)? = nil) -> [StoryProseSegment] {
        var segments: [StoryProseSegment] = []
        func prose(_ s: String) {
            guard !s.isEmpty else { return }
            if case .prose(let previous)? = segments.last { segments[segments.count-1] = .prose(previous + s) }
            else { segments.append(.prose(s)) }
        }
        func standalone(_ s: String) {
            let source = s as NSString
            func textOnly(_ range: NSRange) {
                guard range.length > 0 else { return }
                if let record {
                    record(range)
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
                if open.range(at: 7).location != NSNotFound {
                    finishPanel()
                    plain(NSRange(location: cursor, length: open.range.location - cursor))
                    let fence = fenceBody(in: s, after: open)
                    if record == nil {
                        let body = source.substring(with: fence.value)
                        if fence.html || body.range(of: hint, options: .regularExpression) != nil {
                            segments.append(.html(body))
                        } else {
                            prose(source.substring(with: NSRange(location: open.range.location, length: fence.end - open.range.location)))
                        }
                    }
                    cursor = fence.end
                    search = cursor
                    continue
                }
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
                search = NSMaxRange(open.range)
                // The remaining alternatives in start capture a tag name,
                // except the last one which consumes an unrelated attribute.
                let group = [1, 2, 5, 6, 9].first { open.range(at: $0).location != NSNotFound } ?? 10
                let tag = group == 10 ? "" : source.substring(with: open.range(at: group)).lowercased()
                let native = group == 2, patch = group == 5, list = group == 6, example = group == 9
                let inline = inlineTags.contains(tag)
                let choices = list && (tag == "choices" || tag == "options" || tag == "small")
                let concealed = (native || list || example) && isConcealed(source, open.range, option: choices)
                // Ordinary list items remain part of their surrounding prose.
                // The action extractor owns the whole explicit list and can
                // preserve a visible row next to a concealed one.
                if group == 10 || (list && !concealed && (!choices || (tag == "small" && record == nil))) {
                    if record != nil, source.range(of: "<", range: NSRange(location: open.range.location + 1,
                                                                            length: open.range.length - 1)).location != NSNotFound {
                        plain(NSRange(location: cursor, length: open.range.location - cursor))
                        cursor = search
                    }
                    continue
                }
                guard let ends = pairs[tag] else { continue }
                var depth = 1, end: Int?, bodyEnd = search
                var next = search
                if source.substring(with: open.range).hasSuffix("/>") { end = next }
                while end == nil, let token = matches[tag, default: TagCursor()].next(ends, in: s, from: next, to: source.length) {
                    next = NSMaxRange(token.range)
                    if token.range(at: 1).location == NSNotFound { continue }
                    if token.range(at: 1).length > 0 { depth -= 1 }
                    else if !source.substring(with: token.range).hasSuffix("/>") { depth += 1 }
                    if depth == 0 { bodyEnd = token.range.location; end = next }
                }
                if example {
                    // A literal example stays intact even if it contains a
                    // styled label, a complete panel or a state directive.
                    search = end ?? source.length
                    if record != nil || concealed {
                        finishPanel()
                        plain(NSRange(location: cursor, length: open.range.location - cursor))
                        cursor = search
                    }
                    continue
                }
                if tag == "html" || tag == "template" {
                    finishPanel()
                    plain(NSRange(location: cursor, length: open.range.location - cursor))
                    cursor = end ?? source.length
                    if record == nil {
                        segments.append(.html(source.substring(with: NSRange(location: open.range.location, length: cursor - open.range.location))))
                    }
                    search = cursor
                    continue
                }
                guard let end else {
                    if inline, !isConcealed(source, open.range, control: true),
                       source.range(of: "<", range: NSRange(location: search, length: source.length - search)).location == NSNotFound {
                        // A partial plain label is still readable. Do not
                        // promote an unclosed control into an executable page.
                        finishPanel()
                        plain(NSRange(location: cursor, length: open.range.location - cursor))
                        cursor = search
                        continue
                    }
                    if record != nil {
                        plain(NSRange(location: cursor, length: open.range.location - cursor))
                        return
                    }
                    if inline || concealed {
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
                if concealed {
                    finishPanel()
                    plain(gap)
                    cursor = end
                    search = end
                    continue
                }
                if choices && forActions {
                    search = end
                    continue
                }
                if choices && record == nil {
                    // A structured list that survived text extraction belongs
                    // to the page. Keep the region, its controls and scripts
                    // together, without printing the wrapper as native prose.
                    let body = NSRange(location: search, length: bodyEnd - search)
                    if source.range(of: "<", range: body).location == NSNotFound {
                        search = end
                        continue
                    }
                }
                if inline {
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
                    let body = source.substring(with: NSRange(location: search, length: bodyEnd-search))
                    // Native notes cannot implement CSS or disclosure handlers.
                    // Project their visible label without interpreting scripts.
                    func noteText() -> String {
                        guard !forRecap, body.contains("<") else { return body }
                        return removingEmphasis(literalProse(in: body).joined())
                    }
                    if tag == "background" { segments.append(.details(summary: "背景剧情", body: noteText())) }
                    else if tag == "summary" { segments.append(.details(summary: "剧情小总结", body: noteText())) }
                    else if tag == "details", body.range(of: hint, options: .regularExpression) != nil ||
                        (!forRecap && styledDisclosure.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)) != nil) {
                        panel = (open.range.location, true)
                    } else if tag == "comment" { segments.append(.comment(noteText())) }
                    else if let title = summary.firstMatch(in: body, range: NSRange(body.startIndex..., in: body)) {
                        if !forRecap || !isConcealed(body as NSString, title.range(at: 1)) {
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
        standalone(text)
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
