import Foundation

/// A preset can turn tagged reasoning into a web panel in several steps.
/// Match the complete message (including anchors and lookarounds), then follow
/// the affected UTF-16 spans through the same ordered replacements as display.
/// Never promote raw HTML from the reply, or a panel built from ordinary prose.
struct StoryRegexThoughtPanels {
    private enum Source: UInt8 { case spacing, prose, thought, panel }
    private var sources: [Source]
    private static let html = try! NSRegularExpression(
        pattern: #"(?i)<(?:!doctype|html|template|div|section|style|main|header|footer|table|svg|details)\b"#)

    static func isTemplate(_ replacement: String) -> Bool {
        guard replacement.contains("<") else { return false }
        return html.firstMatch(in: replacement, range: NSRange(location: 0, length: replacement.utf16.count)) != nil
    }

    init?(_ text: String) {
        var gaps = [Range<String.Index>]()
        var cursor = text.startIndex
        let split = StoryThinkingExtractor.extract(from: text, allowUnclosed: false) { prose in
            if cursor < prose.lowerBound { gaps.append(cursor..<prose.lowerBound) }
            cursor = prose.upperBound
        }
        guard split.thinking != nil else { return nil }
        if cursor < text.endIndex { gaps.append(cursor..<text.endIndex) }
        var labels: [Source] = text.utf16.map { unit in
            switch unit {
            case 9, 10, 13, 32: return .spacing
            default: return .prose
            }
        }
        // The extractor also removes game delimiters and stand-alone sentinels.
        // Allow an adjacent sentinel to be part of a match without making it a thought.
        for gap in gaps {
            let kind: Source = StoryThinkingExtractor.extract(from: String(text[gap])).thinking == nil ? .spacing : .thought
            let range = NSRange(gap, in: text)
            for index in range.location..<NSMaxRange(range) { labels[index] = kind }
        }
        sources = labels
    }

    mutating func update(_ rule: StoryRegexPipeline.Compiled, before: String, after: String) {
        guard !sources.isEmpty, !before.utf16.elementsEqual(after.utf16) else { return }
        var mapped = [Source]()
        mapped.reserveCapacity(after.utf16.count)
        var end = 0
        for change in rule.changes(from: before, to: after) {
            let a = change.before.location, b = NSMaxRange(change.before)
            guard end <= a, a <= b, b <= sources.count else { sources = []; return }
            mapped.append(contentsOf: sources[end..<a])
            guard mapped.count == change.after.location else { sources = []; return }
            let source = sources[a..<b]
            let next: Source
            if source.contains(.prose) {
                next = .prose
            } else if source.contains(.panel) {
                next = .panel
            } else if source.contains(.thought) {
                next = rule.providesHTML ? .panel : .thought
            } else if a > 0, b < sources.count, sources[a - 1] == sources[b] {
                next = sources[b]
            } else {
                next = .spacing
            }
            mapped.append(contentsOf: repeatElement(next, count: change.after.length))
            end = b
        }
        mapped.append(contentsOf: sources[end...])
        sources = mapped.count == after.utf16.count ? mapped : []
    }

    func panels(in output: String) -> [String] {
        let text = output as NSString
        guard text.length == sources.count else { return [] }
        var result = [String]()
        var index = 0
        while index < sources.count {
            guard sources[index] == .panel else { index += 1; continue }
            let start = index
            while index < sources.count, sources[index] == .panel { index += 1 }
            let fragment = text.substring(with: NSRange(location: start, length: index - start))
            for case .html(let html) in StoryFrontendBlockParser.split(fragment) {
                result.append(html)
            }
        }
        return result
    }
}
