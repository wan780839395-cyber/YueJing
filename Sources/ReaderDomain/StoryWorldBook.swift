import Foundation

public struct StoryWorldBook: Sendable {
    /// History references bracket the chatHistory block, including its depth injections;
    /// references themselves do not count toward a prompt's injection depth.
    public enum Position: String, Codable, Sendable { case beforePreset, afterPreset, beforeHistory, afterHistory }

    public struct Entry: Sendable {
        public var sessionID: UUID? = nil
        public var name: String? = nil
        public var enabled: Bool
        public var constant: Bool
        public var keywords: [String]
        public var pattern: NSRegularExpression?
        public var position: Position
        public var order: Int
        public var content: String
        public var scanDepth: Int? = nil // nil inherits the request-local book default
        /// Source book name, retained when entries from multiple books share one pool.
        public var groupName: String?
        public var probability: Int {
            didSet { probability = min(100, max(0, probability)) }
        }
        public var preventRecursion: Bool
        public var spoilerGuard: Bool

        public init(_ content: String, enabled: Bool = true, constant: Bool = false, keywords: [String] = [],
                    pattern: NSRegularExpression? = nil, position: Position = .beforeHistory, order: Int = 0,
                    groupName: String? = nil, probability: Int = 100, preventRecursion: Bool = false,
                    spoilerGuard: Bool = false) {
            self.spoilerGuard = spoilerGuard
            self.content = content; self.enabled = enabled; self.constant = constant; self.keywords = keywords
            self.pattern = pattern; self.position = position; self.order = order
            self.groupName = groupName; self.probability = min(100, max(0, probability))
            self.preventRecursion = preventRecursion
        }

        fileprivate func matches(_ text: String) -> Bool {
            if keywords.contains(where: { !$0.isEmpty && text.localizedCaseInsensitiveContains($0) }) { return true }
            return pattern?.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
    }

    public var entries: [Entry]
    public var scanDepth: Int
    public var characterBudget: Int
    /// Removing a group restores its original per-entry enabled flags.
    public var disabledGroups: Set<String> = []

    public init(entries: [Entry] = [], scanDepth: Int = 4, characterBudget: Int = 2048) {
        self.entries = entries; self.scanDepth = scanDepth; self.characterBudget = characterBudget
    }

    func isEnabled(_ entry: Entry) -> Bool {
        entry.enabled && !(entry.groupName.map { disabledGroups.contains($0) } ?? false)
    }
    struct References {
        var ordinary: [Position: [StoryModelMessage]] = [:]
        var guarded: [String] = []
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
        var previous: [String] = []
        for round in 0..<3 {
            var next: [String] = []
            for index in ordered where !attempted.contains(index) {
                let entry = entries[index]
                let size = entry.content.count
                guard size <= remaining else { continue }
                if round == 0 {
                    let recent = turns.suffix(max(0, entry.scanDepth ?? scanDepth))
                    guard entry.constant || entry.matches(action) || recent.contains(where: {
                        entry.matches($0.action) || entry.matches($0.narration)
                    }) else { continue }
                } else {
                    guard !entry.preventRecursion, previous.contains(where: entry.matches) else { continue }
                }
                attempted.insert(index)
                guard entry.probability > 0, entry.probability == 100 || rollPercent() < entry.probability else { continue }
                accepted.insert(index)
                remaining -= size
                next.append(entry.content)
            }
            if next.isEmpty || remaining == 0 { break }
            previous = next
        }
        var result = References()
        for index in ordered where accepted.contains(index) {
            let entry = entries[index]
            if entry.spoilerGuard { result.guarded.append(entry.content) }
            else { result.ordinary[entry.position, default: []].append(.init(role: "system", content: entry.content)) }
        }
        return result
    }
}

public typealias StoryWorldBookEntry = StoryWorldBook.Entry

public extension StoryWorldBookEntry {
    /// Imports World Info as data only; the caller decides whether to use or save these entries.
    static func importSillyTavernJSON(_ data: Data, sessionID: UUID? = nil, groupName: String? = nil) throws -> [StoryWorldBookEntry] {
        let root = try JSONSerialization.jsonObject(with: data) as? [String: Any]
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
            let ext = row["extensions"] as? [String: Any]
            var entry = Self(content, enabled: row["disable"] as? Bool != true && row["enabled"] as? Bool != false,
                             constant: row["constant"] as? Bool ?? false, keywords: keys,
                             order: row["order"] as? Int ?? row["insertion_order"] as? Int ?? 0, groupName: group,
                             probability: row["probability"] as? Int ?? ext?["probability"] as? Int ?? 100,
                             preventRecursion: row["preventRecursion"] as? Bool ?? ext?["prevent_recursion"] as? Bool ?? false)
            entry.sessionID = sessionID
            entry.name = row["comment"] as? String ?? row["name"] as? String
            entry.scanDepth = row["depth"] as? Int ?? row["scan_depth"] as? Int
            return entry
        }
    }
}
