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
        // nil retains the turn-based, native contract used by existing hand-written entries.
        public var messageDepth: Bool?, includeNames: Bool?, useGroupScoring: Bool?
        public var recursionLevel: Int?, ignoreBudget: Bool?, bookTokenBudget: Int?
        public var outletName: String?, generationTypes: [String]?
        public var automationID: String?
        public var filterNames: [String]?, filterTags: [String]?, excludeFilter: Bool?
        public var matchPersona: Bool?, matchDescription: Bool?, matchPersonality: Bool?
        public var matchScenario: Bool?, matchNote: Bool?, matchCreatorNotes: Bool?
        public var label: String?
        /// Immutable import provenance is separate from the user-editable grouping.
        public var sourceCard: String?, sourceBook: String?, sourceEntryID: String?
        /// Local ownership is independent of import labels and ST's name/tag filters.
        /// Missing all three preserves the original global or branch-wide scope.
        public var speakerID: UUID?, personaID: UUID?, speakerCardID: String?
        /// Transport-only metadata. An imported marker never grants access to a local identity.
        public var wasIdentityBound: Bool?
        var originalPlacement: Int?
        var authorFields: Data?
        // Preserve editor values which are inactive in the native scan. A
        // later switch to at-depth placement can reactivate depth and role.
        var hostDepth: Int?, hostRole: Int?, hostNullTimers: [String]?, hostAddMemo: Bool?
        /// Branch-local preference among a speaker's already scoped books.
        /// Never taken from an import or written to a portable character card.
        var hostPrimaryBook: Bool?
        public init() {}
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
        /// Importers normally fall back to a filename for unnamed books. A portable
        /// selection may deliberately include ungrouped rows alongside named groups.
        public internal(set) var hasPortableGroup = false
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
    struct References: Sendable {
        var activationOrder: [Int] = []
        var ordinary: [Position: [StoryModelMessage]] = [:]
        var atDepth: [(depth: Int, order: Int, message: StoryModelMessage)] = []
        var guarded: [String] = []
        var newActivations: Set<String> = []
        var outlets: [String: String] = [:]
        var evidence: [MatchEvidence] = []
        subscript(position: Position) -> [StoryModelMessage]? { ordinary[position] }
    }

}

public typealias StoryWorldBookEntry = StoryWorldBook.Entry

public extension StoryWorldBookEntry {
    // A missing list and a list containing a non-matching slot differ in ST.
    // Keep offsets for evidence, AND ALL, and explicit character/type filters.
    internal static func tavernTerms(_ raw: Any?) -> [String]? {
        (raw as? [Any])?.map { $0 as? String ?? "" }
    }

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
        if let array = book?["entries"] as? [Any] {
            rows = array.compactMap { $0 as? [String: Any] }
        } else if let values = book?["entries"] as? [String: Any] {
            let dictionary = values.compactMapValues { $0 as? [String: Any] }
            // JSON objects have no declaration order. Use a stable tie-break for equal priorities.
            let indexed = dictionary.values.allSatisfy { $0["displayIndex"] is Int }
            rows = dictionary.sorted {
                if indexed, let a = $0.value["displayIndex"] as? Int, let b = $1.value["displayIndex"] as? Int, a != b { return a < b }
                return $0.key < $1.key
            }.map { pair in
                var row = pair.value
                if row["uid"] == nil && row["id"] == nil { row["uid"] = pair.key }
                return row
            }
        } else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Expected World Info entries as an object or array of entries."))
        }

        return rows.compactMap { row -> StoryWorldBookEntry? in
            guard let content = row["content"] as? String,
                  !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let keys = tavernTerms(row["key"]) ?? tavernTerms(row["keys"]) ?? []
            let secondary = tavernTerms(row["keysecondary"]) ?? tavernTerms(row["secondary_keys"]) ?? []
            let ext = row["extensions"] as? [String: Any]
            let local = ext?[StoryWorldBookJSON.extensionKey] as? [String: Any]
            func value(_ camel: String, _ snake: String) -> Any? {
                for field in [row[camel], row[snake], ext?[camel], ext?[snake]] {
                    if let field, !(field is NSNull) { return field }
                }
                return nil
            }
            let base = token(row["position"]), extended = token(ext?["position"])
            // A character_book can have a generic card position alongside the precise ST one.
            let placement = (base == nil || base == "before_char" || base == "after_char") ? extended ?? base : base
            let atDepth = placement == "4" || placement == "at_depth"
            let position = mapSillyTavernPosition(placement)
            let selective = row["selective"] as? Bool ?? !secondary.isEmpty
            let selectiveLogic = value("selectiveLogic", "selective_logic") as? Int ?? 0
            var entry = Self(content, enabled: row["disable"] as? Bool != true && row["enabled"] as? Bool != false,
                             constant: row["constant"] as? Bool ?? false, keywords: keys,
                             position: position,
                             order: row["order"] as? Int ?? row["insertion_order"] as? Int ?? 0, groupName: group,
                             probability: row["probability"] as? Int ?? ext?["probability"] as? Int ?? 100,
                             preventRecursion: value("preventRecursion", "prevent_recursion") as? Bool ?? false,
                             secondaryKeywords: secondary, selective: selective, selectiveLogic: selectiveLogic)
            var triggers = entry.triggers
            triggers.caseSensitive = value("caseSensitive", "case_sensitive") as? Bool ?? book?["case_sensitive"] as? Bool
            triggers.matchWholeWords = value("matchWholeWords", "match_whole_words") as? Bool ?? book?["match_whole_words"] as? Bool
            triggers.recursive = value("recursive", "recursive_scanning") as? Bool ?? book?["recursive_scanning"] as? Bool ?? book?["recursive"] as? Bool
            triggers.delayUntilRecursion = value("delayUntilRecursion", "delay_until_recursion") as? Bool
            triggers.excludeRecursion = value("excludeRecursion", "exclude_recursion") as? Bool
            triggers.useProbability = value("useProbability", "use_probability") as? Bool
            triggers.groupWeight = value("groupWeight", "group_weight") as? Int
            triggers.groupOverride = value("groupOverride", "group_override") as? Bool
            if let id = value("automationId", "automation_id") as? String, !id.isEmpty {
                triggers.automationID = id
            }
            triggers.sticky = max(0, value("sticky", "sticky") as? Int ?? 0)
            triggers.cooldown = max(0, value("cooldown", "cooldown") as? Int ?? 0)
            triggers.delay = max(0, value("delay", "delay") as? Int ?? 0)
            triggers.messageDepth = local?["scanByTurn"] as? Bool != true
            triggers.includeNames = value("includeNames", "include_names") as? Bool ?? book?["include_names"] as? Bool
            triggers.useGroupScoring = value("useGroupScoring", "use_group_scoring") as? Bool ?? false
            triggers.ignoreBudget = value("ignoreBudget", "ignore_budget") as? Bool
            triggers.bookTokenBudget = local?["tokenBudget"] as? Int ?? book?["token_budget"] as? Int ?? book?["tokenBudget"] as? Int
            triggers.generationTypes = tavernTerms(value("triggers", "generation_types"))
            triggers.label = row["comment"] as? String ?? row["name"] as? String
            triggers.sourceBook = book?["name"] as? String ?? groupName
            let sourceID = row["uid"] ?? row["id"]
            triggers.sourceEntryID = sourceID as? String ?? (sourceID as? Int).map(String.init)
            if placement == "5" || placement == "em_top" { triggers.originalPlacement = 5 }
            if placement == "6" || placement == "em_bottom" { triggers.originalPlacement = 6 }
            if local?["privateOrigin"] as? Bool == true { triggers.wasIdentityBound = true }
            triggers.authorFields = StoryWorldBookJSON.authorFields(in: row)
            entry.spoilerGuard = local?["spoilerGuard"] as? Bool == true
            if groupName == nil, let origin = local?["group"] as? String {
                entry.hasPortableGroup = true
                entry.groupName = origin.isEmpty ? nil : origin
            }
            if atDepth || placement == "7" || placement == "outlet",
               let fallback = local?["relativePosition"] as? String, let position = StoryWorldBook.Position(rawValue: fallback) {
                entry.position = position
            }
            // The native engine uses turn-based recursion flags in the opposite
            // direction. The external fields always have Tavern's meaning.
            if triggers.messageDepth == false {
                let stop = triggers.preventRecursion
                triggers.preventRecursion = triggers.excludeRecursion == true
                triggers.excludeRecursion = stop
            }
            if root?["entries"] == nil, embedded != nil {
                triggers.sourceCard = cardData?["name"] as? String ?? root?["name"] as? String
            }
            let characterFilter = value("characterFilter", "character_filter") as? [String: Any]
            triggers.filterNames = tavernTerms(characterFilter?["names"])
            triggers.filterTags = tavernTerms(characterFilter?["tags"])
            triggers.excludeFilter = characterFilter?["isExclude"] as? Bool ?? characterFilter?["is_exclude"] as? Bool
            triggers.matchPersona = value("matchPersonaDescription", "match_persona_description") as? Bool
            triggers.matchDescription = value("matchCharacterDescription", "match_character_description") as? Bool
            triggers.matchPersonality = value("matchCharacterPersonality", "match_character_personality") as? Bool
            triggers.matchScenario = value("matchScenario", "match_scenario") as? Bool
            triggers.matchNote = value("matchCharacterDepthPrompt", "match_character_depth_prompt") as? Bool
            triggers.matchCreatorNotes = value("matchCreatorNotes", "match_creator_notes") as? Bool
            if let level = value("delayUntilRecursion", "delay_until_recursion") as? Int, level > 0 {
                triggers.recursionLevel = level
                triggers.delayUntilRecursion = true
            }
            if placement == "7" || placement == "outlet" {
                triggers.outletName = value("outletName", "outlet_name") as? String ?? ""
            }
            entry.triggers = triggers
            if let rawGroup = (row["group"] as? String ?? ext?["group"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !rawGroup.isEmpty {
                let groups = rawGroup.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                entry.triggers.scoringGroup = groups.first
                entry.triggers.scoringGroups = groups.isEmpty ? nil : groups
            }
            entry.sessionID = sessionID
            entry.name = entry.triggers.label
            entry.scanDepth = value("scanDepth", "scan_depth") as? Int ?? book?["scan_depth"] as? Int
            if atDepth {
                entry.triggers.injectionDepth = max(0, row["depth"] as? Int ?? ext?["depth"] as? Int ?? 4)
                switch token(row["role"] ?? ext?["role"]) {
                case "1", "user": entry.triggers.injectionRole = "user"
                case "2", "assistant": entry.triggers.injectionRole = "assistant"
                default: entry.triggers.injectionRole = "system"
                }
            } else if entry.scanDepth == nil && placement == nil {
                // Legacy books used bare depth as scan depth; never use it for both purposes.
                entry.scanDepth = row["depth"] as? Int
            }
            return entry
        }
    }
}
