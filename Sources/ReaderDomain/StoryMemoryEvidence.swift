import Foundation

/// Only contiguous bytes from visible prose are admissible. A string assembled
/// across a hidden block is not a quote even if the same bytes occur in a note.
struct StoryMemorySource: Sendable {
    private struct Piece: Sendable {
        let visible: NSRange
        let original: NSRange
    }

    let text: String
    private let pieces: [Piece]

    private static let controls = try! NSRegularExpression(pattern:
        #"(?is)<!--|\[img:|<(/?)([a-z][\w-]*)~?(?:\s+[^>]*)?/?>"#)
    private static let excluded: Set<String> = [
        "thinking", "think", "thought_process", "think_nya", "report_nya", "reasoning", "analysis", "scratchpad", "cot",
        "private", "secret", "hidden", "thought", "variables", "mvu", "tool_call", "tool_result",
        "options", "choices", "scene", "summary", "details", "small", "comment", "background",
        "updatevariable", "jsonpatch", "json_patch", "button", "form", "textarea", "select",
        "svg", "canvas", "iframe", "pre", "code", "script", "style"
    ]

    init(_ narration: String) {
        let raw = StoryMemoryProtocol.visiblePrefix(narration)
        let source = raw as NSString
        var parts: [Piece] = [], prose = "", offset = 0, hidden: [String] = []
        func append(_ start: Int, _ end: Int) {
            guard hidden.isEmpty, end > start else { return }
            let span = NSRange(location:start, length:end - start)
            let piece = source.substring(with:span)
            if !prose.isEmpty, !prose.hasSuffix("\n"), !piece.hasPrefix("\n") {
                prose.append("\n")
                offset += 1
            }
            parts.append(.init(visible:.init(location:offset, length:span.length), original:span))
            prose.append(piece)
            offset += span.length
        }
        // Panels and fenced code are not narration. Keep a thought open across
        // an intervening panel, including malformed or unfinished preset output.
        var hiddenUntil = 0
        for range in StoryFrontendBlockParser.literalRanges(in: raw) {
            var start = max(range.location, hiddenUntil)
            guard start < NSMaxRange(range) else { continue }
            let span = NSRange(location:start, length:NSMaxRange(range) - start)
            for match in Self.controls.matches(in:raw, range:span) {
                guard match.range.location >= start else { continue }
                append(start, match.range.location)
                start = NSMaxRange(match.range)
                let token = source.substring(with:match.range).lowercased()
                if match.range(at:2).location == NSNotFound {
                    // A panel can split a comment or image directive. Only
                    // literal prose may open one, but its end is in the full
                    // source, possibly inside or past an intervening panel.
                    if token != "<!--" {
                        let cursor = String.Index(utf16Offset: start, in: raw)
                        let tag = StoryImageTagParser.readPrompt(in: raw, from: cursor)
                        hiddenUntil = tag?.end.utf16Offset(in: raw) ?? source.length
                        start = hiddenUntil
                        continue
                    }
                    let end = source.range(of:"-->", options:.literal,
                                           range:NSRange(location:start,length:source.length - start))
                    hiddenUntil = end.location == NSNotFound ? source.length : NSMaxRange(end)
                    if end.location != NSNotFound,
                       let last = hidden.last, ["think", "think_nya", "report_nya"].contains(last),
                       source.substring(with:NSRange(location:start,length:end.location - start))
                        .filter({ !$0.isWhitespace }).lowercased() == "</think>" {
                        hidden.removeLast()
                    }
                    start = hiddenUntil
                    continue
                }
                let name = source.substring(with:match.range(at:2)).lowercased()
                if Self.excluded.contains(name) {
                    if match.range(at:1).length > 0 {
                        if hidden.last == name { hidden.removeLast() }
                    } else if !token.hasSuffix("/>") {
                        hidden.append(name)
                    }
                }
            }
            append(start, NSMaxRange(range))
        }
        text = prose
        pieces = parts
    }

    func containsOriginal(_ evidence: String, at found: NSRange, narration: String) -> Bool {
        guard let piece = pieces.first(where: {
            $0.visible.location <= found.location && NSMaxRange($0.visible) >= NSMaxRange(found)
        }) else { return false }
        let range = NSRange(location:piece.original.location + (found.location - piece.visible.location), length:found.length)
        guard let raw = Range(range, in:narration) else { return false }
        return narration[raw].utf8.elementsEqual(evidence.utf8)
    }
}

enum StoryMemoryRepairProblem: LocalizedError {
    case noProse, responseFormat, unsupportedField, noProof, noNewProof, uncertain, conflicting
    var errorDescription: String? {
        switch self {
        case .noProse: "本幕没有可用于补记的可见正文，未发送请求。"
        case .responseFormat: "模型没有返回完整的记忆数组。"
        case .unsupportedField: "部分候选的类型或字段无法核对。"
        case .noProof: "没有候选能用本幕可见原文逐字核实。"
        case .noNewProof: "返回内容没有补齐新证据，已核实的条目仍保留。"
        case .uncertain: "存在对白、传闻或尚未核实的变化。"
        case .conflicting: "同一项记忆存在冲突，未替换已有记录。"
        }
    }
}

extension StoryMemoryFact {
    /// SQLite uses bytewise keys. Swift String equality folds canonical forms.
    var repairSlot: Data { Data((kind + "\0" + subject).utf8) }
}

struct StoryMemoryEvidence: Sendable {
    let additions: [StoryMemoryFact]
    let unverified: Int
    let reason: StoryMemoryRepairProblem?

    private init(additions: [StoryMemoryFact], unverified: Int, reason: StoryMemoryRepairProblem?) {
        self.additions = additions
        self.unverified = unverified
        self.reason = reason
    }

    static func local(_ narration: String) -> Self? {
        guard let facts = StoryMemoryProtocol.localProposal(narration), !facts.isEmpty,
              (try? StoryMemoryFact.validate(facts,narration:narration)) != nil,
              let bytes = try? JSONEncoder().encode(facts),
              let proof = try? verify(String(decoding:bytes,as:UTF8.self),narration:narration,previous:[]),
              proof.unverified == 0 else { return nil }
        return proof
    }

    /// Only the reply archived by prepareCommit can be a continuation's source.
    /// Recheck the full text, since the new ending can contradict an old slot.
    static func continued(_ previous: StoryReplyArchive, additions: [StoryMemoryFact]?,
                          narration: String) -> Self? {
        guard !previous.facts.isEmpty, narration.utf8.starts(with:previous.turn.narration.utf8),
              let bytes = try? JSONEncoder().encode(previous.facts + (additions ?? [])),
              let proof = try? verify(String(decoding:bytes,as:UTF8.self),narration:narration,previous:[]) else { return nil }
        if previous.job != "done" || additions == nil {
            return .init(additions:proof.additions,unverified:max(1,proof.unverified),reason:.uncertain)
        }
        return proof
    }

    /// Leave the generation sidecar's strict all-or-nothing contract intact.
    /// A repair can instead persist independent, verified rows in a pending job.
    static func verify(_ reply: String, narration: String, previous: [StoryMemoryFact]) throws -> Self {
        let body = StoryMemorySource(narration)
        guard !body.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { throw StoryMemoryRepairProblem.noProse }
        let rows = try candidates(reply)
        if rows.isEmpty, previous.isEmpty {
            guard (try? StoryMemoryFact.validate([], narration:body.text)) != nil else {
                throw StoryMemoryRepairProblem.uncertain
            }
        }

        let scan = statements(body.text)
        let prior = Dictionary(uniqueKeysWithValues:previous.map { ($0.repairSlot, $0) })
        var verified: [Data:StoryMemoryFact] = [:]
        var addressed = Set<Int>(), rejectedQuotes = Set<Int>()
        var conflicting = Set<Data>(), rejectedSlots = Set<Data>()
        var rejected = 0
        var problem: StoryMemoryRepairProblem?
        // Previously persisted rows are immutable. Only their actual clauses
        // count towards coverage when a retry supplies the remaining slots.
        for candidate in previous.map({ Optional($0) }) + rows {
            try Task.checkCancellation()
            guard let fact = candidate else {
                rejected += 1
                problem = .unsupportedField
                continue
            }
            let key = fact.repairSlot
            var supported = false
            var quoted = Set<Int>()
            for sentence in scan.sentences {
                guard let range = sentence.text.range(of:fact.evidence, options:.literal) else { continue }
                let relative = NSRange(range, in:sentence.text)
                let found = NSRange(location:sentence.offset + relative.location, length:relative.length)
                guard body.containsOriginal(fact.evidence, at:found, narration:narration) else { continue }
                for clause in sentence.clauses where found.location <= clause.offset && NSMaxRange(found) >= clause.end {
                    quoted.insert(clause.offset)
                    guard proves(fact, in:clause, named:scan.named) else { continue }
                    supported = true
                    addressed.insert(clause.offset)
                }
            }
            guard supported else {
                rejected += 1
                rejectedSlots.insert(key)
                rejectedQuotes.formUnion(quoted)
                if problem == nil { problem = body.text.contains(fact.evidence) ? .uncertain : .noProof }
                continue
            }
            if let old = prior[key] ?? verified[key] {
                if !old.value.utf8.elementsEqual(fact.value.utf8) { conflicting.insert(key) }
            } else { verified[key] = fact }
        }

        // Rank by narrative order, never by proposal order. Only the last
        // attested value of each slot can become the state at the end of a turn.
        var latest: [Data:Clause] = [:]
        var gaps = 0
        for sentence in scan.sentences {
            for clause in sentence.clauses {
                if let fact = clause.expected {
                    latest[fact.repairSlot] = clause
                } else if !addressed.contains(clause.offset), !rejectedQuotes.contains(clause.offset),
                          needsReview(clause.line) {
                    gaps += 1
                }
            }
        }
        for (key,clause) in latest {
            guard let expected = clause.expected else { continue }
            if let actual = prior[key] ?? verified[key] {
                if !actual.value.utf8.elementsEqual(expected.value.utf8) { conflicting.insert(key) }
            } else if !rejectedSlots.contains(key), !rejectedQuotes.contains(clause.offset) {
                gaps += 1
            }
        }
        for key in conflicting { verified[key] = nil }
        if scan.unresolved, rejected == 0 { gaps += 1 }
        if gaps > 0, problem == nil { problem = .uncertain }
        if !conflicting.isEmpty { problem = .conflicting }
        // A prior partial extraction may have included a fabricated extra
        // row. The next reply then correctly contains no new slot. Close
        // only after independently revalidating the persisted rows above.
        if verified.isEmpty, problem == nil, rows.isEmpty || !previous.isEmpty {
            if !previous.isEmpty {
                // For a zero-addition retry, the saved facts are the only
                // affirmative evidence available. An unbound extra clause
                // cannot be silently cleared by repeating an old answer.
                for sentence in scan.sentences where StoryMemoryProtocol.repairIntroduction(sentence.text) == nil {
                    guard sentence.clauses.allSatisfy({ $0.expected != nil || addressed.contains($0.offset) }) else {
                        throw StoryMemoryRepairProblem.noNewProof
                    }
                }
            }
            return .init(additions:[], unverified:0, reason:nil)
        }
        guard !verified.isEmpty else {
            throw problem ?? (previous.isEmpty ? StoryMemoryRepairProblem.noProof : .noNewProof)
        }
        let additions = verified.sorted { $0.key.lexicographicallyPrecedes($1.key) }.map(\.value)
        return .init(additions:additions, unverified:rejected + gaps + conflicting.count, reason:problem)
    }

    // Validate framing once. Parse each object with the strict sidecar reader
    // so an escaped duplicate key or a malformed field can't relabel another row.
    private static func candidates(_ raw: String) throws -> [StoryMemoryFact?] {
        guard raw.utf8.count <= StoryBuffer.maxBytes else { throw StoryGenerationError.budget }
        var answer = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        if answer.hasPrefix("<") {
            let visible = StoryThinkingExtractor.extract(from:answer, allowUnclosed:true)
            guard !visible.isStreamingThinking else { throw StoryMemoryRepairProblem.responseFormat }
            answer = visible.prose.trimmingCharacters(in:.whitespacesAndNewlines)
        }
        if answer.hasPrefix("```"), let fenced = StoryModelJSONSanitizer.fencedBody(in: answer) {
            answer = fenced
        }
        answer = StoryModelJSONSanitizer.escapeControlCharactersInStrings(answer)
        let bytes = Array(answer.utf8)
        guard bytes.first == 91, bytes.last == 93,
              let decoded = (try? JSONSerialization.jsonObject(with:Data(bytes))) as? [Any] else {
            throw StoryMemoryRepairProblem.responseFormat
        }
        if decoded.isEmpty { return [] }
        var items = [StoryMemoryFact?]()
        var inside = false, escaped = false, depth = 0, start = 1
        for i in 1..<bytes.count {
            let b = bytes[i]
            if inside {
                if escaped { escaped = false }
                else if b == 92 { escaped = true }
                else if b == 34 { inside = false }
            } else if b == 34 { inside = true }
            else if b == 123 || b == 91 { depth += 1 }
            else if depth == 0, b == 44 || b == 93 {
                var reader = ManifestReader(bytes:[91] + Array(bytes[start..<i]) + [93])
                let row = try? reader.array(keys:["kind","subject","value","evidence"], limit:1).first
                items.append(row.flatMap(candidate))
                start = i + 1
            } else if b == 125 || b == 93 { depth -= 1 }
        }
        guard items.count == decoded.count else { throw StoryMemoryRepairProblem.responseFormat }
        return items
    }

    private static func candidate(_ item: [String:String]) -> StoryMemoryFact? {
        guard let supplied = item["kind"], let subject = item["subject"], let value = item["value"],
              let evidence = item["evidence"], ![subject,value,evidence].contains(where:{
                $0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || $0.contains("\0")
              }) else { return nil }
        let kind: String
        switch supplied.lowercased() {
        case "location", "position", "place", "位置", "地点": kind = "location"
        case "state", "status", "状态": kind = "state"
        case "event", "事件": kind = "event"
        case "possession", "持有", "物品归属": kind = "possession"
        case "knowledge", "认知", "知情": kind = "knowledge"
        case "promise", "约定", "承诺": kind = "promise"
        default: return nil
        }
        return .init(kind:kind, subject:subject, value:value, evidence:evidence)
    }

    private struct Clause {
        let line: String
        let offset: Int
        let expected: StoryMemoryFact?
        var end: Int { offset + line.utf16.count }
    }

    private struct Statement {
        let text: String
        let offset: Int
        let clauses: [Clause]
    }

    private struct Scan {
        var sentences: [Statement] = []
        var named: [String:Int] = [:]
        var unresolved = false
    }

    private static let retraction = ["是梦","场梦","个梦","梦醒","其实不","不是真的","不作数","作废","收回","撤回","记错","看错","弄错","编造","虚构",
                                     "并不属实","并非事实","都是假的","并未发生","只是想象","只是幻想","只是假设"]
    private static let frame = ["假设","假如","如果","想象","设想","幻想","原稿写道","台词","剧本","传言","传闻","谣言","故事如下","转述","转告"]
    private static let doubt = ["据说","听说","听闻","有人说","声称","写道","猜测","或许","可能","打算","计划","准备","想要","试图","尝试","并非","没有","未曾","并未","不曾","假装","好像","仿佛","似乎","以为","要是","倘若"]
    private static func needsReview(_ line: String) -> Bool {
        StoryMemoryProtocol.requiresReview(line) ||
        ["前往","离开","受伤","状态","拿着","接过","交给","归还"].contains { line.contains($0) }
    }

    /// Establish the enclosing narrative frame before splitting any positive
    /// assertion. A comma cannot end a condition, quotation or reported claim.
    private static func statements(_ text: String) -> Scan {
        let pairs = StoryMemoryProtocol.narrativePairs
        let closers = Set(pairs.values)
        var result = Scan(), stack: [Character] = []
        var start = text.startIndex, framed = false, embeddedName = false
        func flush(_ end: String.Index) {
            guard start < end else { return }
            let part = text[start..<end]
            guard let begin = part.firstIndex(where:{ !$0.isWhitespace }) else { return }
            let s = String(text[begin..<end])
            if retraction.contains(where:{ s.contains($0) }) {
                result = Scan()
                framed = true
            }
            guard !framed else { result.unresolved = true; return }
            let offset = begin.utf16Offset(in:text)
            if let sourced = StorySourcedClause.parse(s) {
                let single = Clause(line:s, offset:offset, expected:sourced.fact)
                result.sentences.append(.init(text:s, offset:offset, clauses:[single]))
                // An unquoted relay has no known closing delimiter. The
                // listener's knowledge is valid, subsequent content may still
                // be part of the report. First-hand sight has no such scope.
                framed = sourced.speaker != nil
                return
            }
            if StoryMemoryProtocol.repairFrame(s) || frame.contains(where:{ s.contains($0) }) {
                framed = true
                result.unresolved = true
                return
            }
            if doubt.contains(where:{ s.contains($0) }) { result.unresolved = true; return }
            guard let last = s.last, "。！!.".contains(last) || end == text.endIndex && !"？?".contains(last) else { return }
            if let name = StoryMemoryProtocol.repairIntroduction(s), result.named[name] == nil {
                result.named[name] = offset
            }
            result.sentences.append(.init(text:s, offset:offset, clauses:clauses(in:s, offset:offset)))
        }
        for i in text.indices {
            let c = text[i], next = text.index(after:i)
            if stack.last == c {
                stack.removeLast()
                if stack.isEmpty && !embeddedName { start = next }
            } else if let close = pairs[c] {
                if stack.isEmpty {
                    // Preserve the grammar's explicit 【person】 and 《title》
                    // tokens, never a sequence of assertions wrapped as one.
                    embeddedName = c == "《" || c == "【"
                    let prefix = text[start..<i]
                    if frame.contains(where:{ prefix.contains($0) }) || prefix.contains("梦见") {
                        framed = true
                        result.unresolved = true
                    }
                } else { embeddedName = false }
                stack.append(close)
            } else if stack.isEmpty {
                if closers.contains(c) { start = next; result.unresolved = true; continue }
                if "。！？!?".contains(c) { flush(next); start = next }
            } else if "，,；;。！？!?".contains(c) { embeddedName = false }
        }
        if stack.isEmpty { flush(text.endIndex) }
        else { result.unresolved = true }
        return result
    }

    private static func clauses(in text: String, offset: Int) -> [Clause] {
        let titles = ["地点","位置","状态","场景","经过","正文","旁白","此时","这时","眼前","画面"]
        return text.split { "，,；;。！？!?".contains($0) }.compactMap { part in
            var line = part.trimmingCharacters(in:.whitespacesAndNewlines)
            if let colon = line.firstIndex(where:{ "：:".contains($0) }), titles.contains(String(line[..<colon])) {
                line = line[line.index(after:colon)...].trimmingCharacters(in:.whitespacesAndNewlines)
            }
            guard !line.isEmpty, let r = part.range(of:line,options:[.literal,.backwards]) else { return nil }
            let start = offset + r.lowerBound.utf16Offset(in:text)
            let expected = StoryMemoryProtocol.localProposal(line + "。")?.first ?? binding(line)
            return Clause(line:line,offset:start,expected:expected)
        }
    }

    private static let positionVerbs = [
        "在","位于","身在","身处","留在","停在","坐在","站在","躺在","住在","待在","藏在","放在","来到","走到","走进","回到","抵达","到达","进入","返回","赶到","落在"
    ]
    private static let stateVerbs = ["变得","显得","处于","状态为","状态是"]
    private static let progression = ["","已","已经","正","正在","仍","仍然","还","终于","随即","随后","缓缓","此时","现在","目前","此刻"]
    private static let rolePattern = try! NSRegularExpression(pattern:#"\A[\p{L}\p{N}·_ -]+\z"#)

    private static func role(_ name: String) -> Bool {
        guard !name.isEmpty, !name.contains(where:{ "否没未若疑说问听猜让或和与却不".contains($0) }) else { return false }
        return rolePattern.firstMatch(in:name, range:NSRange(name.startIndex...,in:name)) != nil
    }

    private static func actor(_ name: String) -> Bool {
        role(name) && !["想","将","要","拒绝","怀疑","相信","知道","告诉","听到"].contains { name.hasSuffix($0) }
    }

    // Coverage and proof use the same affirmative predicate. These patterns
    // bind whole clauses and never treat a place name on its own as a change.
    private static func predicatePattern(_ verbs: [String], particle: String) -> NSRegularExpression {
        let adverbs = progression.filter { !$0.isEmpty }.sorted { $0.count > $1.count }.joined(separator:"|")
        let alternatives = verbs.joined(separator:"|")
        return try! NSRegularExpression(pattern:"\\A([\\p{L}\\p{N}·_ -]+?)(?:\(adverbs))?(?:\(alternatives))\(particle)([\\p{L}\\p{N}·_ -]+)\\z")
    }
    private static let locationPattern = predicatePattern(positionVerbs,particle:"了?")
    private static let statePattern = predicatePattern(stateVerbs,particle:"")
    private static let holderPattern = try! NSRegularExpression(pattern:
        #"\A([\p{L}\p{N}·_ -]+?)(?:拿着|接过了?|持有|握着|手持)([\p{L}\p{N}·_ -]+)\z"#)
    private static let transferPattern = try! NSRegularExpression(pattern:
        #"\A([\p{L}\p{N}·_ -]+?)把([\p{L}\p{N}·_ -]+?)(?:还给|交给)了?([\p{L}\p{N}·_ -]+)\z"#)

    private static func binding(_ line: String) -> StoryMemoryFact? {
        let range = NSRange(line.startIndex...,in:line)
        guard rolePattern.firstMatch(in:line,range:range) != nil else { return nil }
        func components(_ regex: NSRegularExpression) -> [String]? {
            guard let m = regex.firstMatch(in:line,range:range) else { return nil }
            let fields = (1..<m.numberOfRanges).map {
                (line as NSString).substring(with:m.range(at:$0)).trimmingCharacters(in:.whitespaces)
            }
            guard let person = fields.first, actor(person), !StoryMemoryProtocol.requiresReview(person) else { return nil }
            return fields
        }
        if line.contains("还给") || line.contains("交给"),
           let parts = components(transferPattern), role(parts[1]), actor(parts[2]), parts[0] != parts[2] {
            return .init(kind:"possession",subject:parts[1],value:parts[2],evidence:line)
        }
        if let parts = components(holderPattern), role(parts[1]) {
            return .init(kind:"possession",subject:parts[1],value:parts[0],evidence:line)
        }
        if let parts = components(statePattern), !parts[1].isEmpty {
            return .init(kind:"state",subject:parts[0],value:parts[1],evidence:line)
        }
        if let parts = components(locationPattern), !parts[1].isEmpty {
            return .init(kind:"location",subject:parts[0],value:parts[1],evidence:line)
        }
        return nil
    }

    private static func proves(_ fact: StoryMemoryFact, in clause: Clause, named: [String:Int]) -> Bool {
        let line = clause.line
        if let expected = clause.expected {
            return expected.repairSlot == fact.repairSlot && expected.value.utf8.elementsEqual(fact.value.utf8)
        }
        let parts = fact.subject.components(separatedBy:"｜")
        if fact.kind == "knowledge" || fact.kind == "promise" {
            let introduced = Set(parts.filter { (named[$0] ?? Int.max) < clause.offset })
            return StoryMemoryProtocol.provesRepair(fact,clause:line,introduced:introduced)
        }
        // A fragment must still bind the actor AND predicate in its complete
        // clause. "甲拒绝接过钥匙" cannot prove "甲接过钥匙".
        guard let actor = parts.first, role(actor), parts.count == 1 else { return false }
        let object = fact.value.trimmingCharacters(in:.init(charactersIn:"。！？!"))
        guard !object.isEmpty else { return false }
        if fact.kind == "possession" {
            guard Self.actor(fact.value) else { return false }
            return ["拿着","接过","接过了","持有","握着","手持"].contains { line == fact.value + $0 + actor }
        }
        guard Self.actor(actor), line.hasPrefix(actor) else { return false }
        let verb = String(line.dropFirst(actor.count)).trimmingCharacters(in:.whitespacesAndNewlines)
        guard !verb.isEmpty, !verb.hasPrefix("不"), !verb.hasPrefix("没"), !verb.hasPrefix("未"),
              !verb.hasPrefix("想"), !verb.hasPrefix("将"), !verb.hasPrefix("要"),
              !verb.contains("拒绝"), !verb.contains("怀疑"), !verb.contains("相信"),
              !verb.contains("知道"), !verb.contains("告诉"), !verb.contains("听到") else { return false }
        for adverb in progression where verb.hasPrefix(adverb) {
            let predicate = String(verb.dropFirst(adverb.count))
            switch fact.kind {
            case "location":
                if positionVerbs.contains(where:{ predicate == $0 + object || predicate == $0 + "了" + object }) { return true }
            case "state":
                if (["","：",":"] + stateVerbs).contains(where:{ predicate == $0 + object }) { return true }
            case "event":
                if predicate == object { return true }
            default: break
            }
        }
        return false
    }
}
