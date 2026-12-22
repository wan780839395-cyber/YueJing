import Foundation

/// A textual mention, not a claim about the world, its speaker, or anyone's knowledge.
struct StoryRecallClip: Codable, Equatable, Sendable {
    let entity: String
    let quote: String
    let byteStart: Int
}

enum StoryRecallClips {
    static let marker = "\n<YJ_RECALL_V1>\n"
    static let instruction = """
        记忆数组之后，可另选本幕今后值得回引的片段。只在同一回复的记忆 JSON 数组结束之后原样另起分隔行（前后各一个 LF），接严格 JSON 数组。例如：\(marker)[{"entity":"阿瓷","quote":"阿瓷把蓝绳系在窗上。"}]
        不必凑数。最多六条，只用 entity、quote 两个字符串字段；每条逐字摘录正文里只出现一次的独立整句（保留标点、说者、传闻或否定语境），entity 是句内照抄的实际名字或专名词，不是代词、别名或推测。引文仅索引文字提及，不证明对白或传闻属实，不推断任何人知道。没有可选片段就省略本节。不改写正文来匹配示例。
        """

    // Also executed verbatim by the migration and offline SQLite checks. Forks insert
    // against the clone's own narration; there is no origin-row ordering dependency.
    static let schemaSQL = #"""
        CREATE TABLE storyRecallClips (
            turnID TEXT NOT NULL REFERENCES storyTurns(id) ON DELETE CASCADE,
            entity TEXT NOT NULL CHECK(typeof(entity)='text' AND length(CAST(entity AS BLOB)) BETWEEN 2 AND 48),
            quote TEXT NOT NULL CHECK(typeof(quote)='text' AND length(CAST(quote AS BLOB)) BETWEEN 3 AND 384
                AND instr(CAST(quote AS BLOB),CAST(entity AS BLOB))>0),
            byteStart INTEGER NOT NULL CHECK(typeof(byteStart)='integer' AND byteStart BETWEEN 0 AND 131071),
            PRIMARY KEY(turnID,byteStart)
        ) WITHOUT ROWID;
        CREATE INDEX storyRecallClips_entity ON storyRecallClips(entity,turnID);
        CREATE TRIGGER storyRecallClips_insert BEFORE INSERT ON storyRecallClips
        WHEN (SELECT count(*) FROM storyRecallClips WHERE turnID=NEW.turnID)>=6
          OR EXISTS(SELECT 1 FROM storyRecallClips WHERE turnID=NEW.turnID AND byteStart=NEW.byteStart)
          OR NOT EXISTS(SELECT 1 FROM storyTurns WHERE id=NEW.turnID
                AND instr(CAST(narration AS BLOB),CAST(NEW.quote AS BLOB))=NEW.byteStart+1
                AND instr(substr(CAST(narration AS BLOB),NEW.byteStart+2),CAST(NEW.quote AS BLOB))=0)
        BEGIN SELECT RAISE(ABORT,'invalid recall clip'); END;
        CREATE TRIGGER storyRecallClips_update BEFORE UPDATE ON storyRecallClips
        BEGIN SELECT RAISE(ABORT,'immutable recall clip'); END;
        CREATE TRIGGER storyRecallClips_delete BEFORE DELETE ON storyRecallClips
        WHEN EXISTS(SELECT 1 FROM storyTurns WHERE id=OLD.turnID)
        BEGIN SELECT RAISE(ABORT,'immutable recall clip'); END;
        CREATE TRIGGER storyRecallClips_source BEFORE UPDATE OF narration ON storyTurns
        WHEN NEW.narration IS NOT OLD.narration AND EXISTS(SELECT 1 FROM storyRecallClips WHERE turnID=OLD.id)
        BEGIN SELECT RAISE(ABORT,'immutable recall source'); END;
        """#

    static func validated(_ raw: String?, narration: String) -> [StoryRecallClip] {
        guard let raw, raw.utf8.count <= 8192, narration.utf8.count <= 128 * 1024 else { return [] }
        var reader = ManifestReader(bytes: Array(raw.utf8))
        guard let proposals = try? reader.array(keys: ["entity", "quote"], limit: 6), !proposals.isEmpty else { return [] }
        let bytes = Data(narration.utf8)
        var result: [StoryRecallClip] = [], spans = Set<Range<Int>>()
        for row in proposals {
            guard let entity = row["entity"], let quote = row["quote"], (3...384).contains(quote.utf8.count),
                  !quote.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
                  hasToken(entity, in: quote) else { return [] }
            let needle = Data(quote.utf8)
            guard let span = bytes.range(of: needle),
                  bytes.range(of: needle, in: (span.lowerBound + 1)..<bytes.endIndex) == nil,
                  spans.insert(span).inserted else { return [] }
            result.append(.init(entity: entity, quote: quote, byteStart: span.lowerBound))
        }
        return independentSpans(spans, in: narration) ? result : []
    }

    /// A continuation preserves verified sentences at their original UTF-8 offsets.
    /// A newly repeated quotation is no longer a unique citation. The existing
    /// table accepts six clips per turn, so previously valid citations get priority.
    static func carryingForward(_ prior: [StoryRecallClip], adding additions: [StoryRecallClip],
                                narration: String) -> [StoryRecallClip] {
        guard !prior.isEmpty else { return additions }
        let bytes = Data(narration.utf8)
        var result: [StoryRecallClip] = []
        var used = Set<Int>()
        for clip in prior + additions {
            let needle = Data(clip.quote.utf8)
            guard let span = bytes.range(of: needle), span.lowerBound == clip.byteStart,
                  bytes.range(of: needle, in: (span.lowerBound + 1)..<bytes.endIndex) == nil,
                  independentSpans([span], in: narration), used.insert(clip.byteStart).inserted else { continue }
            result.append(clip)
            if result.count == 6 { break }
        }
        return result
    }

    private static let generic: Set<String> = [
        "大家", "别人", "旁人", "来人", "有人", "某人", "对方", "那人", "此人", "众人", "自己", "人家", "人们", "旁人们", "大家伙",
        "我们", "咱们", "你们", "他们", "她们", "它们", "他们俩", "她们俩", "那位", "这位", "那个", "这个", "有人家", "所有人",
        "me", "he", "she", "him", "her", "it", "we", "us", "you", "they", "them", "someone", "anyone", "everyone", "nobody",
        "his", "hers", "their", "theirs", "your", "yours", "our", "ours", "myself", "himself", "herself", "themselves", "that", "this"
    ]

    private static func hasToken(_ entity: String, in quote: String) -> Bool {
        guard (2...16).contains(entity.count), entity.utf8.count <= 48, !generic.contains(entity.lowercased()),
              entity.unicodeScalars.allSatisfy(CharacterSet.letters.contains),
              let range = quote.range(of: entity, options: .literal) else { return false }
        if quote[..<range.lowerBound].last == "【", quote[range.upperBound...].first == "】" { return true }
        if quote[..<range.lowerBound].last == "《", quote[range.upperBound...].first == "》" { return true }
        // Names like 阿瓷 need not be dictionary words. Accept the two-character form
        // in a bounded name slot, not prefix fragments like 阿瓷 in 阿瓷儿.
        if entity.count == 2, let first = entity.first, "阿小老".contains(first),
           let scalar = entity.unicodeScalars.last, (0x4E00...0x9FFF).contains(scalar.value) {
            let left = quote[..<range.lowerBound].last, right = quote[range.upperBound...].first
            func boundary(_ c: Character?, or characters: String) -> Bool {
                guard let c else { return true }
                return c.isPunctuation || c.isWhitespace || characters.contains(c)
            }
            return boundary(left, or: "听向对与问叫喊见给是说闻和着随看找从") &&
                boundary(right, or: "把在说从的将正仍又去回来向对与和已曾未没有走拿推看系站坐问答")
        }
        // Require a whole delimited lexical token, not an arbitrary model-chosen substring.
        var found = false
        quote.enumerateSubstrings(in: quote.startIndex..<quote.endIndex, options: [.byWords, .substringNotRequired]) { _, word, _, stop in
            if quote[word].utf8.elementsEqual(entity.utf8) { found = true; stop = true }
        }
        return found
    }

    // Top-level terminal punctuation only. A comma, line wrap, colon, or quote opener
    // cannot license dropping a reporting/conditional prefix. Carry that prefix through
    // balanced dialogue and titles rather than indexing a speech fragment as narration.
    private static func independentSpans(_ proposed: Set<Range<Int>>, in text: String) -> Bool {
        let pairs: [Character: Character] = ["“":"”", "‘":"’", "「":"」", "『":"』", "《":"》", "【":"】", "（":"）", "(":")", "[":"]", "\"":"\"", "«":"»"]
        let closers = Set(pairs.values)
        var remaining = proposed, stack: [Character] = [], start: Int?, offset = 0
        var previous: Character?
        for i in text.indices {
            let c = text[i], end = text.index(after: i), next = end < text.endIndex ? text[end] : nil
            if start == nil && !c.isWhitespace { start = offset }
            offset += String(c).utf8.count
            var terminal = false
            if c == stack.last {
                stack.removeLast()
                terminal = stack.isEmpty && previous.map { "。！？!?".contains($0) } == true && (next == nil || next!.isNewline)
            } else if let close = pairs[c] {
                guard stack.count < 32 else { return false }
                stack.append(close)
            } else if closers.contains(c) { return false }
            else if stack.isEmpty {
                terminal = "。；;！？!?".contains(c) || (c == "." && (next == nil || next!.isWhitespace))
            }
            if terminal, let s = start {
                remaining.remove(s..<offset)
                if remaining.isEmpty { return true }
                start = nil
            }
            previous = c
        }
        return false
    }
}
