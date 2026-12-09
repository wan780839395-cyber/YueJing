import Foundation

public struct StoryThinkingSplit: Equatable, Sendable {
    public let thinking: String?
    public let prose: String
    public let isStreamingThinking: Bool
}

public enum StoryThinkingExtractor: Sendable {
    private static let tokens = try! NSRegularExpression(pattern: #"`{3,}|<!--\s*</think>\s*-->|</?game>|</?(?:thinking|think|thought_process|think_nya~?|report_nya~?)>"#, options: .caseInsensitive)
    private static let openings = ["<thinking>", "<think>", "<thought_process>", "<think_nya>", "<think_nya~>", "<report_nya>", "<report_nya~>"]

    public static func extract(from raw: String, allowUnclosed: Bool = false) -> StoryThinkingSplit {
        var cursor = raw.startIndex
        var prose = "", parts: [String] = []
        var opening: (name: String, range: Range<String.Index>)?
        var fence = 0
        func appendThought(_ slice: Substring) {
            let trimmed = slice.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { parts.append(trimmed) }
        }
        for token in tokens.matches(in: raw, range: NSRange(raw.startIndex..., in: raw)) {
            guard let range = Range(token.range, in: raw) else { continue }
            let tag = raw[range]
            if tag.first == "`" {
                if fence == 0 { fence = tag.count } else if tag.count >= fence { fence = 0 }
                continue
            }
            guard fence == 0 else { continue }
            let normalized = tag.lowercased()
            if normalized == "<game>" || normalized == "</game>" || normalized.hasPrefix("<!--") {
                if normalized.hasPrefix("<!--"), let active = opening {
                    prose += raw[cursor..<active.range.lowerBound]
                    appendThought(raw[active.range.upperBound..<range.lowerBound])
                    opening = nil
                    cursor = range.upperBound
                } else if opening == nil {
                    prose += raw[cursor..<range.lowerBound]
                    cursor = range.upperBound
                }
                continue
            }
            let closing = normalized.hasPrefix("</")
            let name = normalized.dropFirst(closing ? 2 : 1).dropLast().trimmingCharacters(in: CharacterSet(charactersIn: "~"))
            if closing {
                guard let active = opening, name == active.name else { continue }
                prose += raw[cursor..<active.range.lowerBound]
                appendThought(raw[active.range.upperBound..<range.lowerBound])
                opening = nil
                cursor = range.upperBound
            } else {
                opening = (name, range)
            }
        }
        if allowUnclosed, let active = opening {
            prose += raw[cursor..<active.range.lowerBound]
            appendThought(raw[active.range.upperBound...])
            return .init(thinking: parts.isEmpty ? nil : parts.joined(separator: "\n\n"), prose: prose, isStreamingThinking: true)
        }
        var tail = raw[cursor...]
        if allowUnclosed, fence == 0, let lt = tail.lastIndex(of: "<"),
           // Only inspect a possible short tag prefix, not an entire trailing chapter.
           tail[lt...].utf8.count < "<thought_process>".utf8.count,
           openings.contains(where: { $0.hasPrefix(tail[lt...].lowercased()) }) { tail = tail[..<lt] }
        prose += tail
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
