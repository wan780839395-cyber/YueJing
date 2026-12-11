import Foundation

public struct StoryWorldBook: Sendable {
    /// History references bracket the chatHistory block, including its depth injections;
    /// references themselves do not count toward a prompt's injection depth.
    public enum Position: String, Codable, Sendable { case beforePreset, afterPreset, beforeHistory, afterHistory }

    /// Stored as optional JSON on the existing record; nil rows keep pre-migration behavior.
    public struct Triggers: Codable, Equatable, Sendable {
        public var secondaryKeywords: [String] = []
        public var selective = false, selectiveLogic = 0
        public var probability = 100, preventRecursion = false
        public var sticky = 0, cooldown = 0, delay = 0
        /// Inclusion group, not the source book name used by the UI's enable/disable switch.
        public var scoringGroup: String?
        public var scoringGroups: [String]? = nil
        public var effectiveScoringGroups: [String] {
            if let scoringGroups, !scoringGroups.isEmpty {
                return scoringGroups
            }
            if let scoringGroup = scoringGroup?.trimmingCharacters(in: .whitespacesAndNewlines), !scoringGroup.isEmpty {
                return [scoringGroup]
            }
            return []
        }
        /// Non-nil only for at-depth placement. Old payloads and ordinary positions omit both.
        public var injectionDepth: Int?
        public var injectionRole: String?
        public var caseSensitive: Bool?, matchWholeWords: Bool?, recursive: Bool?
        public var delayUntilRecursion: Bool?, excludeRecursion: Bool?, useProbability: Bool?
        public var groupWeight: Int?, groupOverride: Bool?
    }

    public struct Entry: Sendable {
        public var sessionID: UUID? = nil
        public var name: String? = nil
        public var enabled: Bool
        public var constant: Bool
        public var keywords: [String]
        public var triggers = Triggers()
        var recordID: String?
        public var secondaryKeywords: [String] {
            get { triggers.secondaryKeywords } set { triggers.secondaryKeywords = newValue }
        }
        public var selective: Bool {
            get { triggers.selective } set { triggers.selective = newValue }
        }
        /// 0 = AND ANY, 1 = NOT ALL, 2 = NOT ANY, 3 = AND ALL.
        public var selectiveLogic: Int {
            get { triggers.selectiveLogic } set { triggers.selectiveLogic = newValue }
        }
        public var pattern: NSRegularExpression?
        public var position: Position
        public var order: Int
        public var content: String
        public var scanDepth: Int? = nil // nil inherits the request-local book default
        /// Source book name, retained when entries from multiple books share one pool.
        public var groupName: String?
        public var probability: Int {
            get { triggers.probability } set { triggers.probability = min(100, max(0, newValue)) }
        }
        public var preventRecursion: Bool {
            get { triggers.preventRecursion } set { triggers.preventRecursion = newValue }
        }
        public var spoilerGuard: Bool

        public init(_ content: String, enabled: Bool = true, constant: Bool = false, keywords: [String] = [],
                    pattern: NSRegularExpression? = nil, position: Position = .beforeHistory, order: Int = 0,
                    groupName: String? = nil, probability: Int = 100, preventRecursion: Bool = false,
                    spoilerGuard: Bool = false, secondaryKeywords: [String] = [], selective: Bool = false,
                    selectiveLogic: Int = 0) {
            self.spoilerGuard = spoilerGuard
            self.content = content; self.enabled = enabled; self.constant = constant; self.keywords = keywords
            self.pattern = pattern; self.position = position; self.order = order; self.groupName = groupName
            self.secondaryKeywords = secondaryKeywords; self.selective = selective; self.selectiveLogic = selectiveLogic
            self.probability = probability; self.preventRecursion = preventRecursion
        }

        private func keywordMatches(_ keyword: String, in text: String) -> Bool {
            let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return false }
            // SillyTavern regex keyword syntax: /pattern/flags
            if trimmed.first == "/", let lastSlash = trimmed.lastIndex(of: "/"), lastSlash != trimmed.startIndex {
                let flags = trimmed[trimmed.index(after: lastSlash)...]
                if flags.allSatisfy({ "gimsuvdy".contains($0) }) {
                    var options: NSRegularExpression.Options = []
                    if flags.contains("i") { options.insert(.caseInsensitive) }
                    if flags.contains("s") { options.insert(.dotMatchesLineSeparators) }
                    if flags.contains("m") { options.insert(.anchorsMatchLines) }
                    let body = String(trimmed[trimmed.index(after: trimmed.startIndex)..<lastSlash])
                    if let regex = try? NSRegularExpression(pattern: body, options: options) {
                        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
                    }
                }
            }
            var options: String.CompareOptions = triggers.caseSensitive == true ? [] : [.caseInsensitive]
            if triggers.matchWholeWords == true {
                options.insert(.regularExpression)
                let literal = NSRegularExpression.escapedPattern(for: trimmed)
                return text.range(of: #"(?<!\w)"# + literal + #"(?!\w)"#, options: options) != nil
            }
            return text.range(of: trimmed, options: options) != nil
        }

        /// Count matching keys, not occurrences. Negative selective predicates gate activation
        /// but do not give an entry extra points for matching an excluded key.
        fileprivate func score(_ text: String) -> Int? {
            let hitsPattern = { pattern?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil }
            let primary: Int
            if triggers.effectiveScoringGroups.isEmpty {
                primary = keywords.contains { self.keywordMatches($0, in: text) } || hitsPattern() ? 1 : 0
            } else {
                primary = keywords.lazy.filter { self.keywordMatches($0, in: text) }.count + (hitsPattern() ? 1 : 0)
            }
            guard primary > 0 else { return nil }
            let keys = secondaryKeywords.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            guard selective, !keys.isEmpty else { return primary }
            let hits = keys.filter { self.keywordMatches($0, in: text) }.count
            switch selectiveLogic {
            case 1: return hits < keys.count ? primary : nil
            case 2: return hits == 0 ? primary : nil
            case 3: return hits == keys.count ? primary + hits : nil
            default: return hits > 0 ? primary + hits : nil
            }
        }
    }

    public var entries: [Entry]
    public var scanDepth: Int
    public var characterBudget: Int
    /// Removing a group restores its original per-entry enabled flags.
    public var disabledGroups: Set<String> = []
    /// Snapshot scoped by the store to one session. Never mutated while preparing a request.
    var lastActivation: [String: Int] = [:]

    public init(entries: [Entry] = [], scanDepth: Int = 4, characterBudget: Int = Int.max) {
        self.entries = entries; self.scanDepth = scanDepth; self.characterBudget = characterBudget
    }

    func isEnabled(_ entry: Entry) -> Bool {
        entry.enabled && !(entry.groupName.map { disabledGroups.contains($0) } ?? false)
    }
    struct References {
        var ordinary: [Position: [StoryModelMessage]] = [:]
        var atDepth: [(depth: Int, order: Int, message: StoryModelMessage)] = []
        var guarded: [String] = []
        var newActivations: Set<String> = []
        subscript(position: Position) -> [StoryModelMessage]? { ordinary[position] }
    }

    /// The action/history pass has first claim on the shared budget. Only accepted bodies seed the
    /// next pass. Each matching entry rolls at most once; emitted messages retain priority order.
    func references(turns: [StoryTurn], action: String,
                    rollPercent: () -> Int = { Int.random(in: 0..<100) }) -> References {
        let ordered = entries.indices.filter { isEnabled(entries[$0]) && !entries[$0].content.isEmpty }
            .sorted { entries[$0].order < entries[$1].order }
        var remaining = max(0, characterBudget)
        var attempted = Set<Int>(), accepted = Set<Int>()
        var claimedGroups = Set<String>(), result = References()
        var previous: [String] = []
        for round in 0..<6 {
            var next: [String] = []
            var candidates: [(index: Int, sticky: Bool, overrideGroup: Bool, score: Int, weight: Int)] = []
            var winners: [String: (index: Int, sticky: Bool, overrideGroup: Bool, score: Int, weight: Int)] = [:]
            for index in ordered where !attempted.contains(index) {
                let entry = entries[index], trigger = entry.triggers
                guard entry.content.count <= remaining, turns.count >= trigger.delay else { continue }
                if trigger.effectiveScoringGroups.contains(where: { claimedGroups.contains($0) }) { continue }
                if round == 0, trigger.delayUntilRecursion == true { continue }
                var sticky = false
                if let id = entry.recordID, let start = lastActivation[id], turns.count >= start {
                    // Distances are measured in completed branch turns. A sticky of N covers
                    // N subsequent requests, then cooldown suppresses the following M requests.
                    let elapsed = turns.count - start, span = max(0, trigger.sticky)
                    sticky = elapsed < span
                    if !sticky, elapsed - span < trigger.cooldown { continue }
                }
                let score: Int
                if round == 0 {
                    if (sticky || entry.constant) && trigger.effectiveScoringGroups.isEmpty { score = 0 }
                    else {
                        let recent = turns.suffix(max(0, entry.scanDepth ?? scanDepth))
                        let combined = ([action] + recent.flatMap { [$0.action, $0.narration] }).joined(separator: "\n")
                        if let hits = entry.score(combined) { score = hits }
                        else if sticky || entry.constant { score = 0 } else { continue }
                    }
                } else {
                    guard trigger.recursive != false, !entry.preventRecursion else { continue }
                    let scores = previous.lazy.compactMap(entry.score)
                    if let hits = (trigger.effectiveScoringGroups.isEmpty ? scores.first : scores.max()) {
                        score = hits
                    } else if entry.constant && trigger.delayUntilRecursion == true {
                        score = 0
                    } else { continue }
                }
                let candidate = (
                    index: index,
                    sticky: sticky,
                    overrideGroup: trigger.groupOverride == true,
                    score: score,
                    weight: trigger.groupWeight ?? 100
                )
                candidates.append(candidate)
                for group in trigger.effectiveScoringGroups {
                    if let best = winners[group] {
                        if best.sticky != sticky {
                            if best.sticky { continue }
                        } else if best.overrideGroup != candidate.overrideGroup {
                            if best.overrideGroup { continue }
                        } else if best.score != score {
                            if best.score > score { continue }
                        } else if best.weight >= candidate.weight {
                            continue
                        }
                    }
                    winners[group] = candidate
                }
            }
            for (index, sticky, _, _, _) in candidates {
                let entry = entries[index], size = entry.content.count
                if !entry.triggers.effectiveScoringGroups.isEmpty {
                    guard entry.triggers.effectiveScoringGroups.allSatisfy({ winners[$0]?.index == index }) else { continue }
                }
                guard size <= remaining else { continue }
                attempted.insert(index)
                let rollEnabled = entry.triggers.useProbability != false
                guard sticky || !rollEnabled || (entry.probability > 0 && (entry.probability == 100 || rollPercent() < entry.probability)) else { continue }
                for group in entry.triggers.effectiveScoringGroups { claimedGroups.insert(group) }
                if !sticky, let id = entry.recordID, entry.triggers.sticky > 0 || entry.triggers.cooldown > 0 {
                    result.newActivations.insert(id)
                }
                accepted.insert(index)
                remaining -= size
                if entry.triggers.recursive != false && entry.triggers.excludeRecursion != true {
                    next.append(entry.content)
                }
            }
            if next.isEmpty || remaining == 0 { break }
            previous = next
        }
        for index in ordered where accepted.contains(index) {
            let entry = entries[index]
            if entry.spoilerGuard { result.guarded.append(entry.content) }
            else if let depth = entry.triggers.injectionDepth {
                let message = StoryModelMessage(role: entry.triggers.injectionRole ?? "system", content: entry.content)
                result.atDepth.append((depth, entry.order, message))
            } else { result.ordinary[entry.position, default: []].append(.init(role: "system", content: entry.content)) }
        }
        return result
    }
}

public typealias StoryWorldBookEntry = StoryWorldBook.Entry

public extension StoryWorldBookEntry {
    private static func token(_ raw: Any?) -> String? {
        if let number = raw as? Int { return String(number) }
        return (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func mapSillyTavernPosition(_ token: String?) -> StoryWorldBook.Position {
        switch token {
        case "before_char", "before_preset", "em_top", "0", "5": return .beforePreset
        case "after_char", "after_preset", "1": return .afterPreset
        case "an_bottom", "after_history", "at_depth", "em_bottom", "3", "4", "6": return .afterHistory
        default: return .beforeHistory
        }
    }

    /// Imports World Info as data only; the caller decides whether to use or save these entries.
    static func importSillyTavernJSON(_ data: Data, sessionID: UUID? = nil, groupName: String? = nil) throws -> [StoryWorldBookEntry] {
        let cleaned = data.starts(with: [0xEF, 0xBB, 0xBF]) ? Data(data.dropFirst(3)) : data
        let root = try JSONSerialization.jsonObject(with: cleaned) as? [String: Any]
        let cardData = root?["data"] as? [String: Any]
        let embedded = root?["character_book"] as? [String: Any] ?? cardData?["character_book"] as? [String: Any]
        let book = root?["entries"] == nil ? embedded : root
        let group = groupName ?? book?["name"] as? String
        let rows: [[String: Any]]
        if let array = book?["entries"] as? [[String: Any]] {
            rows = array
        } else if let dictionary = book?["entries"] as? [String: [String: Any]] {
            // JSON objects have no declaration order. Use a stable tie-break for equal priorities.
            rows = dictionary.sorted { $0.key < $1.key }.map(\.value)
        } else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Expected World Info entries as an object or array of entries."))
        }

        return rows.compactMap { row in
            guard let content = row["content"] as? String,
                  !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let keys = row["key"] as? [String] ?? row["keys"] as? [String] ?? []
            let secondary = row["keysecondary"] as? [String] ?? row["secondary_keys"] as? [String] ?? []
            let ext = row["extensions"] as? [String: Any]
            let base = token(row["position"]), extended = token(ext?["position"])
            // A character_book can have a generic card position alongside the precise ST one.
            let placement = (base == nil || base == "before_char" || base == "after_char") ? extended ?? base : base
            let atDepth = placement == "4" || placement == "at_depth"
            let position = mapSillyTavernPosition(placement)
            let selective = row["selective"] as? Bool ?? !secondary.isEmpty
            let selectiveLogic = row["selectiveLogic"] as? Int ?? ext?["selective_logic"] as? Int ?? ext?["selectiveLogic"] as? Int ?? 0
            var entry = Self(content, enabled: row["disable"] as? Bool != true && row["enabled"] as? Bool != false,
                             constant: row["constant"] as? Bool ?? false, keywords: keys,
                             position: position,
                             order: row["order"] as? Int ?? row["insertion_order"] as? Int ?? 0, groupName: group,
                             probability: row["probability"] as? Int ?? ext?["probability"] as? Int ?? 100,
                             preventRecursion: row["preventRecursion"] as? Bool ?? ext?["prevent_recursion"] as? Bool ?? false,
                             secondaryKeywords: secondary, selective: selective, selectiveLogic: selectiveLogic)
            entry.triggers.caseSensitive = row["caseSensitive"] as? Bool ?? row["case_sensitive"] as? Bool ?? ext?["case_sensitive"] as? Bool ?? book?["case_sensitive"] as? Bool
            entry.triggers.matchWholeWords = row["matchWholeWords"] as? Bool ?? row["match_whole_words"] as? Bool ?? ext?["match_whole_words"] as? Bool ?? book?["match_whole_words"] as? Bool
            entry.triggers.recursive = row["recursive"] as? Bool ?? book?["recursive_scanning"] as? Bool ?? book?["recursive"] as? Bool
            entry.triggers.delayUntilRecursion = row["delayUntilRecursion"] as? Bool ?? row["delay_until_recursion"] as? Bool ?? ext?["delay_until_recursion"] as? Bool
            entry.triggers.excludeRecursion = row["excludeRecursion"] as? Bool ?? row["exclude_recursion"] as? Bool ?? ext?["exclude_recursion"] as? Bool
            entry.triggers.useProbability = row["useProbability"] as? Bool ?? row["use_probability"] as? Bool ?? ext?["use_probability"] as? Bool
            entry.triggers.groupWeight = row["groupWeight"] as? Int ?? row["group_weight"] as? Int ?? ext?["group_weight"] as? Int
            entry.triggers.groupOverride = row["groupOverride"] as? Bool ?? row["group_override"] as? Bool ?? ext?["group_override"] as? Bool
            entry.triggers.sticky = max(0, row["sticky"] as? Int ?? ext?["sticky"] as? Int ?? 0)
            entry.triggers.cooldown = max(0, row["cooldown"] as? Int ?? ext?["cooldown"] as? Int ?? 0)
            entry.triggers.delay = max(0, row["delay"] as? Int ?? ext?["delay"] as? Int ?? 0)
            if row["useGroupScoring"] as? Bool ?? ext?["use_group_scoring"] as? Bool ?? false,
               let rawGroup = (row["group"] as? String ?? ext?["group"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rawGroup.isEmpty {
                let groups = rawGroup.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                entry.triggers.scoringGroup = groups.first
                entry.triggers.scoringGroups = groups.isEmpty ? nil : groups
            }
            entry.sessionID = sessionID
            entry.name = row["comment"] as? String ?? row["name"] as? String
            entry.scanDepth = row["scanDepth"] as? Int ?? row["scan_depth"] as? Int ?? ext?["scan_depth"] as? Int ?? book?["scan_depth"] as? Int
            if atDepth {
                entry.triggers.injectionDepth = max(0, row["depth"] as? Int ?? ext?["depth"] as? Int ?? 4)
                switch token(row["role"] ?? ext?["role"]) {
                case "1", "user": entry.triggers.injectionRole = "user"
                case "2", "assistant": entry.triggers.injectionRole = "assistant"
                default: entry.triggers.injectionRole = "system"
                }
            } else if entry.scanDepth == nil {
                // Legacy books used bare depth as scan depth; never use it for both purposes.
                entry.scanDepth = row["depth"] as? Int
            }
            return entry
        }
    }
}
