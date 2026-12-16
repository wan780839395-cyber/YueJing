import Foundation

/// An affordance projected from the *current settled scene*, not an extraction of world facts.
/// Never receives memory rows, saved drafts, unconfirmed text or an entire book.
public enum StoryActionSuggestions {
    public enum Presentation: String, Sendable {
        case automatic, alongside, hidden

        public static let key = "story.actions.presentation"

        /// Only a live control can replace the fallback. Markup alone says
        /// nothing about loading, permissions or the current candidate.
        public func showsNative(hasUsablePanel: Bool, rendersWeb: Bool, allowsInteractions: Bool) -> Bool {
            switch self {
            case .hidden: return false
            case .alongside: return true
            case .automatic:
                return !(rendersWeb && allowsInteractions && hasUsablePanel)
            }
        }
    }

    public enum Source: Equatable, Sendable {
        case opening
        case reply(StoryTurn)
        case waiting
    }

    public struct Scope: Equatable, Sendable {
        public let sessionID: UUID
        public let turnID: UUID?
        public let turnSequence: Int
    }

    public static func scope(sessionID: UUID, turns: [StoryTurn]) -> Scope? {
        switch source(in: turns) {
        case .waiting: return nil
        case .opening: return Scope(sessionID: sessionID, turnID: nil, turnSequence: 0)
        case .reply(let turn): return Scope(sessionID: sessionID, turnID: turn.id, turnSequence: turn.sequence)
        }
    }

    /// A hidden note does not advance the scene. A new player line consumes
    /// the preceding options, even before an answer has been generated.
    public static func source(in turns: [StoryTurn]) -> Source {
        guard let tip = turns.last(where: { !$0.isSystem }) else { return .opening }
        return tip.canContinueReply ? .reply(tip) : .waiting
    }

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
                if format == .small, numberPrefix?.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) == nil {
                    continue
                }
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
            if format == .tagged, let prefix = line.range(of: #"^(?:[A-Za-z][.．、)）]|[（(][A-Za-z][)）])\s*"#, options: .regularExpression) {
                line.removeSubrange(prefix)
            }
            let plain = line.replacingOccurrences(of: #"(?i)<(?:user|char)>"#, with: "", options: .regularExpression)
            guard !plain.isEmpty, !plain.contains("<"), !plain.contains(">"), seen.insert(line).inserted else { continue }
            choices.append(line)
        }
        return (choices, tips)
    }

    private static let choiceBlock = try! NSRegularExpression(
        pattern: #"(?is)<(small|options|choices)"# + StoryFrontendBlockParser.attributes + #"(.*?)</\1\s*>"#)
    private static let choiceStart = try! NSRegularExpression(pattern: #"(?i)<(?:small|options|choices)(?=[\s/>])"#)

    // Examples, private markup and JSON values may contain well-formed option
    // tags. Only a literal top-level block can offer an action to the player.
    private static let ignored = try! NSRegularExpression(
        pattern: #"(?is)<!--.*?(?:-->|\z)|<(code|pre|UpdateVariable|JSONPatch|json_patch|think(?:ing|_nya~?)?|report_nya~?|thought_process)\b[^>]*>.*?(?:</\1\s*>|\z)|\x60[^\r\n\x60]+\x60"#)

    private static func actionRanges(in text: String) -> [NSRange] {
        let literal = StoryFrontendBlockParser.literalRanges(in: text, forActions: true)
        var result = [NSRange]()
        for range in literal {
            var cursor = range.location
            for hidden in ignored.matches(in: text, range: range) {
                if hidden.range.location > cursor {
                    result.append(NSRange(location: cursor, length: hidden.range.location - cursor))
                }
                cursor = NSMaxRange(hidden.range)
            }
            if cursor < NSMaxRange(range) { result.append(NSRange(location: cursor, length: NSMaxRange(range) - cursor)) }
        }
        return result
    }

    public static func personalized(_ options: [String], player: String, character: String) -> [String] {
        options.map { value in
            let tokens = placeholder.matches(in: value, range: NSRange(value.startIndex..., in: value))
            guard !tokens.isEmpty else { return value }
            let result = NSMutableString(string: value)
            for token in tokens.reversed() {
                let key = (value as NSString).substring(with: token.range).lowercased()
                result.replaceCharacters(in: token.range, with: key.contains("user") ? player : character)
            }
            return result as String
        }
    }

    private static let placeholder = try! NSRegularExpression(pattern: #"(?i)<(?:user|char)>|\{\{(?:user|char)\}\}"#)

    public static func extractSmallBlock(from narration: String) -> (prose: String, choices: [String], tips: String?) {
        // Most labeled lines do not carry choices. The render pass will
        // classify their visible text without a second full panel walk.
        guard choiceStart.firstMatch(in: narration, range: NSRange(narration.startIndex..., in: narration)) != nil else {
            return (narration, [], nil)
        }
        let source = narration as NSString
        var choices: [String] = [], tips: [String] = []
        let matches = actionRanges(in: narration).flatMap { choiceBlock.matches(in: narration, range: $0) }
        guard !matches.isEmpty else { return (narration, [], nil) }
        var prose = "", start = 0
        for match in matches {
            prose += source.substring(with: NSRange(location: start, length: match.range.location - start))
            start = NSMaxRange(match.range)
            let tag = source.substring(with: match.range(at: 1)).lowercased()
            guard let block = StoryFrontendBlockParser.optionText(source.substring(with: match.range(at: 2))) else {
                prose += source.substring(with: match.range)
                continue
            }
            let parsed = replyOptions(block.text, format: tag == "small" ? .small : .tagged)
            if parsed.choices.isEmpty || block.hasControls {
                prose += source.substring(with: match.range)
            }
            guard !parsed.choices.isEmpty else { continue }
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
        // Incomplete blocks never reach the trailing literal range. A tag
        // inside a page or a concealed list must not veto the real next row.
        guard let tail = actionRanges(in: block.prose).last, NSMaxRange(tail) == (block.prose as NSString).length else { return [] }
        let options = replyOptions((block.prose as NSString).substring(with: tail), format: .numbered).choices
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
