import Foundation

/// An affordance projected from the *current settled scene*, not an extraction of world facts.
/// Never receives memory rows, saved drafts, unconfirmed text or an entire book.
public enum StoryActionSuggestions {
    private static let report = try? NSRegularExpression(pattern: #"\A([\p{Han}]{1,12})听(阿[\p{Han}]|[甲乙丙丁])(?:说|转述)，([\p{Han}《》、，]{1,120})。\z"#)
    // Only clearly non-agentive closing beats may leave a social action available. Any other
    // later event consumes the cue; don't guess whether a speaker is still there or a lead obsolete.
    private static let atmosphere = try? NSRegularExpression(pattern: #"\A(?:钟|铃|雨|风|雷)(?:声)?(?:又)?(?:响|停|歇|起)(?:了)?(?:一声|两声|一阵)?。\z"#)
    private static let frame = try? NSRegularExpression(pattern: #"[：:“”‘’「」『』\"'`«»〈〉【】()（）\[\]{}<>]|如果|假如|要是|假设|设想|想象|梦(?:见|境|里|中)|幻想|台词|传闻|据说|传言|谣言|并非事实|并不属实|剧本|复述|编造"#)
    private static let selfName = try? NSRegularExpression(pattern: #"\A我叫([\p{Han}]{1,12})。\z"#)

    private static func capture(_ re: NSRegularExpression?, in text: String) -> [String]? {
        guard let match = re?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        let s = text as NSString
        return (1..<match.numberOfRanges).map { s.substring(with: match.range(at: $0)) }
    }

    private static let numberPrefix = try? NSRegularExpression(pattern: #"\A(?:[0-9]+[.．、)）](?![0-9])|[（(][0-9]+[)）])\s*"#)

    private enum OptionFormat { case numbered, tagged, heading, small }

    /// Explicit blocks contain one draft per line. Without a marker, only a trailing
    /// numbered list counts, so a list followed by more narration is not a current choice.
    private static func replyOptions(_ block: String, format initialFormat: OptionFormat) -> (choices: [String], tips: [String]) {
        var format = initialFormat
        var tips: [String] = []
        var choices: [String] = []
        var seen = Set<String>()
        for raw in block.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if format == .small || format == .tagged {
                if let prefix = line.range(of: "^[1-9]\u{FE0F}?\u{20E3}\\s*", options: .regularExpression) {
                    let text = String(line[prefix.upperBound...]); if !text.isEmpty { choices.append(text) }
                    continue
                } else if let prefix = line.range(of: #"(?i)^tips\s*[:：]\s*"#, options: .regularExpression) {
                    let text = String(line[prefix.upperBound...]); if !text.isEmpty { tips.append(text) }
                    continue
                }
                if format == .small { continue }
            } else if line == "【选项】" { choices.removeAll(); seen.removeAll(); format = .heading; continue }
            if format == .heading && line == "【/选项】" { break }
            if line.isEmpty {
                if format == .heading && !choices.isEmpty { break }
                continue
            }
            if let match = numberPrefix?.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
               let prefix = Range(match.range, in: line) {
                line.removeSubrange(prefix)
            } else if format == .numbered {
                choices.removeAll(keepingCapacity: true); seen.removeAll(keepingCapacity: true); continue
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                line = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
            }
            guard !line.isEmpty, !line.contains("<"), !line.contains(">"), seen.insert(line).inserted else { continue }
            choices.append(line)
        }
        return (choices, tips)
    }

    private static let choiceBlock = try! NSRegularExpression(pattern: #"(?is)<(small|options|choices)(?:\s+[^>]*)?>(.*?)</\1\s*>"#)

    public static func extractSmallBlock(from narration: String) -> (prose: String, choices: [String], tips: String?) {
        let range = NSRange(narration.startIndex..., in: narration)
        let source = narration as NSString
        var choices: [String] = [], tips: [String] = []
        var matches: [NSTextCheckingResult] = [], cursor = 0
        for block in StoryFrontendBlockParser.opaqueBlocks(in: narration) {
            matches += choiceBlock.matches(in: narration, range: NSRange(location: cursor, length: block.range.location-cursor))
            cursor = NSMaxRange(block.range)
        }
        matches += choiceBlock.matches(in: narration, range: NSRange(location: cursor, length: NSMaxRange(range)-cursor))
        guard !matches.isEmpty else { return (narration, [], nil) }
        var prose = "", start = 0
        for match in matches {
            prose += source.substring(with: NSRange(location: start, length: match.range.location - start))
            start = NSMaxRange(match.range)
            let tag = source.substring(with: match.range(at: 1)).lowercased()
            let block = source.substring(with: match.range(at: 2))
                .replacingOccurrences(of: #"(?i)</?(?:option|li|p)\b[^>]*>|<br\s*/?>"#, with: "\n", options: .regularExpression)
                .replacingOccurrences(of: #"(?i)</?(?:b|strong|i|em|span|ul|ol)\b[^>]*>"#, with: "", options: .regularExpression)
            let parsed = replyOptions(block, format: tag == "small" ? .small : .tagged)
            if tag != "small", parsed.choices.isEmpty {
                prose += source.substring(with: match.range)
                continue
            }
            choices.append(contentsOf: parsed.choices)
            tips.append(contentsOf: parsed.tips)
        }
        prose += source.substring(from: start)
        return (prose.trimmingCharacters(in: .whitespacesAndNewlines), choices, tips.isEmpty ? nil : tips.joined(separator: "\n"))
    }

    public static func choices(for narration: String, player: String = "我") -> [String] {
        guard !player.isEmpty else { return [] }
        let block = extractSmallBlock(from: narration)
        if !block.choices.isEmpty { return block.choices }
        // An unfinished explicit block is not a trailing list of choices.
        guard block.prose.range(of: #"(?i)<(?:options|choices)(?:\s+[^>]*)?>"#, options: .regularExpression) == nil else { return [] }
        let options = replyOptions(block.prose, format: .numbered).choices
        if !options.isEmpty { return options }
        let text = block.prose.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasSuffix("。"),
              let frame, frame.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) == nil else { return [] }
        var cue: [String] = [], trailingBeats = 0, mayUseFirstPerson = true
        // Split only at top level; a quoted title cannot introduce a sentence, even if malformed.
        var inTitle = false, start = text.startIndex
        for pos in text.indices {
            let c = text[pos]
            if c == "《" { guard !inTitle else { return [] }; inTitle = true; continue }
            if c == "》" { guard inTitle else { return [] }; inTitle = false; continue }
            guard !inTitle, "。！？!?".contains(c) else { continue }
            let sentence = text[start...pos].trimmingCharacters(in: .whitespacesAndNewlines)
            start = text.index(after: pos)
            if sentence.hasPrefix("我叫") { mayUseFirstPerson = capture(selfName, in: sentence)?.first == player }
            if let parts = capture(report, in: sentence), parts[1] != player,
               ((parts[0] == "我" && mayUseFirstPerson) || (parts[0] != "我" && parts[0] == player)) {
                let source = parts[1]
                cue = ["问\(source)：你是亲眼看见的，还是听别人说的？"]
                // Richer affordance only when the actual item is unambiguous. Otherwise the
                // question never copies the claim, much less treats it as true.
                let firstPerson = "我听" + source + "说，" + parts[2] + "。"
                if let item = StorySourcedClause.parse(firstPerson)?.item {
                    cue.append("暂时不找\(item)，听\(source)把话说完。")
                }
                trailingBeats = 0
            } else if !cue.isEmpty, trailingBeats < 2, capture(atmosphere, in: sentence) != nil {
                trailingBeats += 1
            } else { cue.removeAll(keepingCapacity: true) }
        }
        return !inTitle && start == text.endIndex ? cue : []
    }
}
