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

    private static let numberPrefix = try? NSRegularExpression(pattern: #"\A(?:[0-9]{1,2}[.．、)）](?![0-9])|[（(][0-9]{1,2}[)）])\s*"#)

    /// Explicit blocks contain one draft per line. Without a marker, only a trailing
    /// numbered list counts, so a list followed by more narration is not a current choice.
    private static func replyOptions(_ narration: String) -> [String] {
        enum Format { case numbered, tagged, heading }
        var format = Format.numbered
        var block = narration[...]
        if let open = narration.range(of: "<options>", options: [.caseInsensitive, .backwards]) {
            let rest = narration[open.upperBound...]
            guard let close = rest.range(of: "</options>", options: .caseInsensitive) else { return [] }
            block = rest[..<close.lowerBound]; format = .tagged
        }
        var choices: [String] = []
        for raw in block.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if format != .tagged && line == "【选项】" { choices.removeAll(); format = .heading; continue }
            if format == .heading && line == "【/选项】" { break }
            if line.isEmpty {
                if format == .heading && !choices.isEmpty { break }
                continue
            }
            if let match = numberPrefix?.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
               let prefix = Range(match.range, in: line) {
                line.removeSubrange(prefix)
            } else if format == .numbered {
                choices.removeAll(keepingCapacity: true); continue
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") {
                line = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
            }
            guard choices.count < 4, !line.isEmpty, line.count <= 400,
                  !line.contains("<"), !line.contains(">"), !choices.contains(line) else { continue }
            choices.append(line)
        }
        return choices
    }

    public static func choices(for narration: String, player: String = "我") -> [String] {
        guard !player.isEmpty, narration.utf8.count <= 128 * 1024 else { return [] }
        let options = replyOptions(narration)
        if !options.isEmpty { return options }
        guard narration.utf8.count <= 8192 else { return [] }
        let text = narration.trimmingCharacters(in: .whitespacesAndNewlines)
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
