import Foundation

/// Filter only C0/C1 noise. Formatting whitespace (including NEL), emoji
/// joiners, combining marks, literal escape sequences and all visible text stay.
/// Run after protocol/HTML/image parsing. Never rewrite the stored model output.
public enum StoryProseControls {
    private static func noise(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0...8, 14...31, 127...132, 134...159: true
        default: false
        }
    }

    public static func containsNoise(_ raw: String) -> Bool {
        raw.unicodeScalars.contains(where: noise)
    }

    public static func cleaned(_ raw: String) -> String {
        let scalars = raw.unicodeScalars
        guard let first = scalars.firstIndex(where: noise) else { return raw }
        var result = String(scalars[..<first])
        for scalar in scalars[first...] where !noise(scalar) {
            result.unicodeScalars.append(scalar)
        }
        return result
    }
}

public struct StoryThinkingSplit: Equatable, Sendable {
    public let thinking: String?
    public let prose: String
    public let isStreamingThinking: Bool
}

public enum StoryThinkingExtractor: Sendable {
    // A literal tag in a variable value or JavaScript string is not a turn
    // delimiter. Preserve the entire value and its original source offsets.
    private static let tokens = try! NSRegularExpression(pattern:
        #"(?is)`{3,}|<!--\s*</think>\s*-->|</?game>|</?(?:thinking|think|thought_process|think_nya~?|report_nya~?)>"#
        + #"|(<!--.*?-->|<(script|style|code|pre|UpdateVariable|JSONPatch|json_patch)"#
        + StoryFrontendBlockParser.attributes + #".*?</\2\s*>|"# + StoryFrontendBlockParser.attributedTag + ")")
    private static let openings = ["<thinking>", "<think>", "<thought_process>", "<think_nya>", "<think_nya~>", "<report_nya>", "<report_nya~>"]

    public static func extract(from raw: String, allowUnclosed: Bool = false, stripGameTags: Bool = true) -> StoryThinkingSplit {
        extract(from: raw, allowUnclosed: allowUnclosed, stripGameTags: stripGameTags, onProse: { _ in })
    }

    static func extract(from raw: String, allowUnclosed: Bool, stripGameTags: Bool = true, onProse: (Range<String.Index>) -> Void) -> StoryThinkingSplit {
        var cursor = raw.startIndex
        var prose = "", parts: [String] = []
        var opening: (name: String, range: Range<String.Index>)?
        var nesting = 0
        var fence = 0
        func appendProse(_ range: Range<String.Index>) {
            guard !range.isEmpty else { return }
            prose += raw[range]; onProse(range)
        }
        func appendThought(_ slice: Substring) {
            let trimmed = slice.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { parts.append(trimmed) }
        }
        for token in tokens.matches(in: raw, range: NSRange(raw.startIndex..., in: raw)) {
            if token.range(at: 1).location != NSNotFound { continue }
            guard let range = Range(token.range, in: raw) else { continue }
            let tag = raw[range]
            if tag.first == "`" {
                if fence == 0 { fence = tag.count } else if tag.count >= fence { fence = 0 }
                continue
            }
            guard fence == 0 else { continue }
            let normalized = tag.lowercased()
            if normalized == "<game>" || normalized == "</game>" || normalized.hasPrefix("<!--") {
                if normalized.hasPrefix("<!--"), let active = opening, ["think", "think_nya", "report_nya"].contains(active.name), nesting == 1 {
                    appendProse(cursor..<active.range.lowerBound)
                    appendThought(raw[active.range.upperBound..<range.lowerBound])
                    opening = nil
                    cursor = range.upperBound
                } else if opening == nil, (stripGameTags || normalized.hasPrefix("<!--")) {
                    appendProse(cursor..<range.lowerBound)
                    cursor = range.upperBound
                }
                continue
            }
            let closing = normalized.hasPrefix("</")
            let name = normalized.dropFirst(closing ? 2 : 1).dropLast().trimmingCharacters(in: CharacterSet(charactersIn: "~"))
            if closing {
                guard let active = opening, name == active.name else { continue }
                nesting -= 1
                guard nesting == 0 else { continue }
                appendProse(cursor..<active.range.lowerBound)
                appendThought(raw[active.range.upperBound..<range.lowerBound])
                opening = nil
                cursor = range.upperBound
            } else if let active = opening {
                if name == active.name { nesting += 1 }
            } else {
                nesting = 1
                opening = (name, range)
            }
        }
        if allowUnclosed, let active = opening {
            appendProse(cursor..<active.range.lowerBound)
            appendThought(raw[active.range.upperBound...])
            return .init(thinking: parts.isEmpty ? nil : parts.joined(separator: "\n\n"), prose: prose, isStreamingThinking: true)
        }
        var tail = raw[cursor...]
        if allowUnclosed, fence == 0, let lt = tail.lastIndex(of: "<"),
           // Only inspect a possible short tag prefix, not an entire trailing chapter.
           tail[lt...].utf8.count < "<thought_process>".utf8.count,
           openings.contains(where: { $0.hasPrefix(tail[lt...].lowercased()) }) { tail = tail[..<lt] }
        appendProse(tail.startIndex..<tail.endIndex)
        return .init(thinking: parts.isEmpty ? nil : parts.joined(separator: "\n\n"), prose: prose, isStreamingThinking: false)
    }
}

public enum StoryProseInlineSpan: Equatable, Sendable {
    case plain(String), innerThought(String), italic(String), bold(String), boldItalic(String)
}

public enum StoryProseInlineParser: Sendable {
    public static func isSceneBreak(_ line: String) -> Bool {
        let marks = line.filter { !$0.isWhitespace }
        guard marks.count >= 3, let first = marks.first, first == "*" || first == "-" else { return false }
        return marks.allSatisfy { $0 == first }
    }

    private static let fences = try! NSRegularExpression(pattern: #"`{3,}"#)
    // Exact delimiter runs: an unmatched double/triple star is not two italic delimiters.
    private static let spans = try! NSRegularExpression(pattern:
        #"(?<!`)`([^`]+)`(?!`)|<(thought|inner)>([\s\S]*?)</\2>|(?<!\*)(\*{1,3})(?![\s*])([^*]*?\S)(?<!\*)\4(?!\*)"#, options: .caseInsensitive)

    public static func parse(_ paragraph: String) -> [StoryProseInlineSpan] {
        var result: [StoryProseInlineSpan] = [], plain = ""
        func flush() {
            if !plain.isEmpty { result.append(.plain(plain)); plain = "" }
        }
        func parseOutsideFence(_ bounds: Range<String.Index>) {
            var cursor = bounds.lowerBound
            for match in spans.matches(in: paragraph, range: NSRange(bounds, in: paragraph)) {
                guard let range = Range(match.range, in: paragraph) else { continue }
                func capture(_ i: Int) -> String? {
                    Range(match.range(at: i), in: paragraph).map { String(paragraph[$0]) }
                }
                let span: StoryProseInlineSpan
                if let thought = capture(1) ?? capture(3) { span = .innerThought(thought) }
                else if let delimiter = capture(4), let text = capture(5) {
                    switch delimiter.count {
                    case 3: span = .boldItalic(text)
                    case 2: span = .bold(text)
                    default: span = .italic(text)
                    }
                } else { continue }
                plain += paragraph[cursor..<range.lowerBound]
                flush(); result.append(span)
                cursor = range.upperBound
            }
            plain += paragraph[cursor..<bounds.upperBound]
        }
        var cursor = paragraph.startIndex, fence = 0
        for match in fences.matches(in: paragraph, range: NSRange(paragraph.startIndex..., in: paragraph)) {
            guard let range = Range(match.range, in: paragraph) else { continue }
            if fence == 0 {
                parseOutsideFence(cursor..<range.lowerBound)
                cursor = range.lowerBound; fence = match.range.length
            } else if match.range.length >= fence {
                plain += paragraph[cursor..<range.upperBound]
                cursor = range.upperBound; fence = 0
            }
        }
        if fence == 0 { parseOutsideFence(cursor..<paragraph.endIndex) } else { plain += paragraph[cursor...] }
        flush()
        return result
    }
}

/// Display-only segmentation; does not modify the stored narration.
public enum StoryProseLayers {
    public struct Run: Equatable, Sendable { public let text: String, isDialogue: Bool }
    private static let dialogue = try! NSRegularExpression(pattern: #"“[^”\r\n]+”|「[^」\r\n]+」"#)
    private static let list = try! NSRegularExpression(pattern: #"^\h*([-*+•]|\d+[.、)）])\h+(.+)$"#)
    public static func dialogueRuns(_ text: String) -> [Run] {
        let source = text as NSString
        var result: [Run] = [], cursor = 0
        for match in dialogue.matches(in: text, range: NSRange(location: 0, length: source.length)) {
            if cursor < match.range.location {
                result.append(.init(text: source.substring(with: NSRange(location: cursor, length: match.range.location - cursor)), isDialogue: false))
            }
            result.append(.init(text: source.substring(with: match.range), isDialogue: true))
            cursor = NSMaxRange(match.range)
        }
        if cursor < source.length { result.append(.init(text: source.substring(from: cursor), isDialogue: false)) }
        return result
    }
    public static func listItem(_ text: String) -> (marker: String, body: String)? {
        guard let match = list.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return ((text as NSString).substring(with: match.range(at: 1)), (text as NSString).substring(with: match.range(at: 2)))
    }
}

public enum StoryTurnSummaryRecap {
    public struct Entry: Identifiable, Equatable, Sendable { public let id: UUID, sequence: Int, text: String }
    public static func entries(from turns: [StoryTurn]) -> [Entry] {
        turns.compactMap { turn in
            guard !turn.isSystem, let narration = turn.assistantText,
                  let text = summary(in: narration) else { return nil }
            return .init(id: turn.id, sequence: turn.sequence, text: text)
        }
    }

    /// The visible text may already contain per-speaker display replacements.
    /// Never follow a details tag into a model note, web page or memory record.
    public static func summary(in narration: String) -> String? {
        let visible = StoryMemoryProtocol.visiblePrefix(narration)
        let prose = StoryThinkingExtractor.extract(from: visible, allowUnclosed: true).prose
        let parts = StoryFrontendBlockParser.recapSegments(in: prose).compactMap { segment -> String? in
            guard case let .details(summary, body) = segment,
                  ["剧情小总结", "剧情总结", "本幕总结"].contains(summary.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
            let text = StoryFrontendBlockParser.narrativeProse(in: body)
            return text.isEmpty ? nil : text
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }
}
