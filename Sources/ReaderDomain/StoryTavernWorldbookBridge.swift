import CryptoKit
import Foundation

/// A JS UID is local to the selected book. Only native IDs can address a row in
/// storage. A save merges supplied entries, never implicit omissions/deletions.
public struct StoryTavernWorldbookBridge: Sendable {
    public enum Failure: Error { case invalid, globalReadOnly, stale }
    public struct Changes: Sendable {
        public var rows: [StoryWorldBookRecord] = []
        public var originals: [StoryWorldBookRecord] = []
    }
    /// Captured natively before showing the user a confirmation. A JS UID,
    /// even with a revision, is only a lookup key and never grants deletion.
    public struct Deletion: Equatable, Sendable {
        public let name: String
        public let uid: Int
        public let revision: String
        public let original: StoryWorldBookRecord
    }

    let sessionID: UUID
    let groups: [String: [StoryWorldBookRecord]]
    public let chatBinding: String?
    let localBooks: Set<String>
    let ambiguousNames: Set<String>
    let legacyGroups: [String: String]

    private struct BookScope: Hashable {
        let owner: StoryWorldBook.Owner
        let legacyCard: String?
        init(_ row: StoryWorldBookRecord) {
            owner = row.worldBookOwner
            legacyCard = row.worldBookOwner == .session ? row.triggers?.sourceCard : nil
        }
        var label: String {
            switch owner {
            case .global: "全局"
            case .session: legacyCard == nil ? "本局" : "角色"
            case .speaker, .card: "角色"
            case .sharedCard: "共享角色"
            case .persona: "玩家"
            case .invalid: "未知归属"
            }
        }
    }

    public init(records: [StoryWorldBookRecord], sessionID: UUID, legacyGroups: [String: String] = [:],
                chatBinding: String? = nil, localBooks: [String] = []) {
        self.sessionID = sessionID
        self.legacyGroups = legacyGroups
        let visible = records.filter { $0.sessionID == nil || $0.sessionID == sessionID.uuidString }
        var books = Dictionary(grouping: visible) { record in
            let raw = record.groupName ?? legacyGroups[record.id] ?? record.triggers?.sourceBook ?? ""
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return name.isEmpty ? "default" : name
        }
        let localNames = Set(localBooks.filter(Self.validBookName))
        self.localBooks = localNames
        for name in localNames where books[name] == nil { books[name] = [] }
        // ST addresses books only by name. Legacy imports can have the same
        // name and UID under unrelated owners. Keep those sets separate, and
        // never accept a display alias (or the ambiguous name) for a write.
        var reserved = Set(books.keys)
        if let chatBinding { reserved.insert(chatBinding) }
        var readOnly = Set<String>()
        for name in books.keys.sorted() {
            let rows = books[name] ?? []
            let sets = Dictionary(grouping: rows, by: BookScope.init)
            guard sets.count > 1 else { continue }
            readOnly.insert(name)
            books[name] = nil
            for (scope, entries) in sets.sorted(by: { ($0.value.first?.id ?? "") < ($1.value.first?.id ?? "") }) {
                let base = "\(name) [\(scope.label)]"
                var alias = base, next = 2
                while !reserved.insert(alias).inserted {
                    alias = "\(base) \(next)"
                    next += 1
                }
                readOnly.insert(alias)
                books[alias] = entries
            }
        }
        ambiguousNames = readOnly
        if let chatBinding, !readOnly.contains(chatBinding), !chatBinding.isEmpty,
           (books[chatBinding] ?? []).allSatisfy(Self.isChatEntry) {
            if books[chatBinding] == nil { books[chatBinding] = [] }
            self.chatBinding = chatBinding
        } else { self.chatBinding = nil }
        groups = books
    }

    private static func isChatEntry(_ row: StoryWorldBookRecord) -> Bool {
        row.worldBookOwner == .session && row.triggers?.sourceCard == nil
    }

    private static func validBookName(_ name: String) -> Bool {
        !name.isEmpty && name == name.trimmingCharacters(in: .whitespacesAndNewlines) &&
            name.rangeOfCharacter(from: .controlCharacters) == nil
    }

    public func hasNameConflict(_ name: String) -> Bool {
        ambiguousNames.contains(name) && groups[name] == nil
    }

    public func creatingLocalBook(_ name: String) throws -> [String] {
        guard Self.validBookName(name), groups[name] == nil, !ambiguousNames.contains(name) else { throw Failure.invalid }
        return localBooks.union([name]).sorted()
    }

    public func deletion(name: String, id: String, uid: Int, revision expected: String) throws -> Deletion {
        guard !ambiguousNames.contains(name), let group = groups[name], !group.isEmpty, group.allSatisfy(Self.isChatEntry),
              let row = group.first(where: { $0.id == id }), row.sessionID == sessionID.uuidString,
              indices(name)[id] == uid, !expected.isEmpty, revision(of: row) == expected else {
            throw Failure.stale
        }
        return Deletion(name: name, uid: uid, revision: expected, original: row)
    }

    /// A saved binding can represent an empty chat book. It must never grab a
    /// global, character or persona book just because its name happens to match.
    public func canBindChatBook(_ name: String) -> Bool {
        guard Self.validBookName(name), !ambiguousNames.contains(name),
              (groups[name] ?? []).allSatisfy(Self.isChatEntry) else { return false }
        if let chatBinding { return name == chatBinding }
        let existing = groups.filter {
            !ambiguousNames.contains($0.key) && !localBooks.contains($0.key) &&
                !$0.value.isEmpty && $0.value.allSatisfy(Self.isChatEntry)
        }
        return existing.isEmpty || existing.keys.sorted().first == name
    }

    public func catalog(character: String) -> [String: [String]] {
        let names = groups.keys.sorted()
        func matching(_ test: (StoryWorldBookRecord) -> Bool) -> [String] {
            names.filter { groups[$0]?.contains(where: test) == true }
        }
        // Creating a separate local book must not change the active chat binding.
        var chats = names.filter {
            !ambiguousNames.contains($0) && !localBooks.contains($0) && groups[$0]?.allSatisfy(Self.isChatEntry) == true
        }
        if let chatBinding {
            chats.removeAll { $0 == chatBinding }
            chats.insert(chatBinding, at: 0)
        }
        var characterBooks = matching { row in
            switch row.worldBookOwner {
            case .speaker, .card, .sharedCard: return true
            case .session: return row.triggers?.sourceCard == character
            default: return false
            }
        }
        if let primary = characterBooks.first(where: { name in
            !ambiguousNames.contains(name) && groups[name]?.contains(where: {
                $0.triggers?.speakerID != nil && $0.triggers?.hostPrimaryBook == true
            }) == true
        }) {
            characterBooks.removeAll { $0 == primary }
            characterBooks.insert(primary, at: 0)
        }
        return [
            "names": names,
            "global": matching { $0.worldBookOwner == .global && $0.enabled },
            "character": characterBooks,
            "persona": matching { row in
                if case .persona = row.worldBookOwner { return row.enabled }
                return false
            },
            "chat": chats
        ]
    }

    private func indices(_ name: String) -> [String: Int] {
        var used = Set<Int>()
        var ids: [String: Int] = [:]
        let rows = (groups[name] ?? []).sorted { $0.id < $1.id }
        for row in rows {
            if let raw = row.triggers?.sourceEntryID, let uid = Int(raw), uid >= 0,
               uid <= 9_007_199_254_740_991, used.insert(uid).inserted { ids[row.id] = uid }
        }
        for row in rows where ids[row.id] == nil {
            // Native rows have no Tavern UID. A stable 48-bit candidate keeps
            // other rows' IDs intact when the user inserts a new native row.
            var next = SHA256.hash(data: Data(row.id.utf8)).prefix(6).reduce(0) { ($0 << 8) | Int($1) }
            while used.contains(next) { next += 1 }
            ids[row.id] = next
            used.insert(next)
        }
        return ids
    }

    private func revision(of row: StoryWorldBookRecord) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(row) else { return "" }
        return Data(SHA256.hash(data: data)).base64EncodedString()
    }

    public func entries(_ name: String) -> [[String: Any]] {
        let ids = indices(name)
        return (groups[name] ?? []).enumerated().map { index, row in
            var fields = projection(row, uid: ids[row.id] ?? 0, index: index)
            fields["world"] = name
            fields["_yjRevision"] = revision(of: row)
            if ambiguousNames.contains(name) { fields["readonly"] = true }
            return fields
        }
    }

    /// A script preview supplies its own newest-first message list. Do not
    /// fetch more history, advance timers, include private author fields, or
    /// replay a hidden opening. Reuse the same matcher as native generation.
    public func preview(session: StorySession, names: [String], newestFirst: [String],
                        tokenBudget: Int, scan: [String: String]) async throws -> Data {
        guard session.id == sessionID, tokenBudget >= 0,
              let trigger = StoryGenerationType(rawValue: scan["trigger"] ?? "normal") else { throw Failure.invalid }
        var context = StoryWorldBook.ScanContext(session: session, generationType: trigger)
        context.opening = ""
        context.persona = scan["personaDescription"] ?? ""
        context.description = scan["characterDescription"] ?? ""
        context.personality = scan["characterPersonality"] ?? ""
        context.scenario = scan["scenario"] ?? ""
        context.note = scan["characterDepthPrompt"] ?? ""
        context.creatorNotes = scan["creatorNotes"] ?? ""
        // ST hands checkWorldInfo already-formatted strings. Never prefix
        // the current character's name to every line, including user lines.
        let turns = newestFirst.reversed().enumerated().map { index, text in
            StoryTurn(id: UUID(), sequence: index + 1, action: "", narration: text,
                      envelope: StoryMessageEnvelope(kind: .assistant, speaker: ""))
        }
        var selected = Set<String>()
        var records: [StoryWorldBookRecord] = []
        for name in names where selected.insert(name).inserted {
            guard let rows = groups[name] else { throw Failure.invalid }
            records += rows.filter { $0.applies(to: session) }
        }
        try Task.checkCancellation()
        let book = StoryWorldBook(entries: records.map(\.entry))
        let result = book.references(turns: turns, action: "", context: context, tokenBudget: tokenBudget)
        let hits = Set(result.activationOrder.map { records[$0].id })
        var projected = [String: [String: Any]]()
        for name in selected where groups[name]?.contains(where: { hits.contains($0.id) }) == true {
            try Task.checkCancellation()
            for entry in entries(name) {
                if let id = entry["id"] as? String, hits.contains(id) { projected[id] = entry }
            }
        }
        let activated = result.activationOrder.compactMap { projected[records[$0].id] }
        return try JSONSerialization.data(withJSONObject: activated, options: [.sortedKeys])
    }

    private func projection(_ row: StoryWorldBookRecord, uid: Int, index: Int) -> [String: Any] {
        // Share only modeled ST fields. The portable export also carries local
        // provenance in extensions and optional author data; neither is for JS.
        var fields = (try? StoryWorldBookJSON.encode(row, uid: uid, displayIndex: index, extras: false)) ?? [:]
        fields.removeValue(forKey: "extensions")
        let t = row.triggers ?? .init()
        fields["id"] = row.id
        fields["name"] = t.label ?? ""
        fields["keys"] = row.keywords
        fields["enabled"] = row.enabled
        fields["priority"] = row.priority
        fields["automationId"] = t.automationID ?? ""
        fields["readonly"] = row.sessionID == nil
        fields["vectorized"] = false
        fields["addMemo"] = t.hostAddMemo == true
        fields["delayUntilRecursion"] = t.delayUntilRecursion == true ? max(1, t.recursionLevel ?? 1) : 0
        if t.injectionDepth == nil {
            fields["depth"] = t.hostDepth ?? 4
            fields["role"] = t.hostRole ?? 0
        }
        for key in t.hostNullTimers ?? [] where ["sticky", "cooldown", "delay"].contains(key) {
            if fields[key] as? Int == 0 { fields[key] = NSNull() }
        }
        return fields
    }

    public func changes(_ entries: [[String: Any]], name raw: String, deleting: [Deletion] = []) throws -> Changes {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.validBookName(name), !ambiguousNames.contains(name) else { throw Failure.invalid }
        let current = groups[name] ?? []
        let ids = indices(name)
        let indexed = Dictionary(uniqueKeysWithValues: current.compactMap { row in ids[row.id].map { ($0, row) } })
        let byID = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        var seen = Set<Int>(), result = Changes(), next = 0
        result.originals = current.filter { $0.sessionID == sessionID.uuidString }
        let owners = Set(result.originals.map(\.worldBookOwner))
        let removed = Set(deleting.map(\.uid))
        guard removed.count == deleting.count else { throw Failure.invalid }
        for item in deleting {
            guard item.name == name, indexed[item.uid] == item.original,
                  try deletion(name: name, id: item.original.id, uid: item.uid, revision: item.revision) == item else {
                throw Failure.stale
            }
        }
        for payload in entries {
            let rawID = payload["id"] as? String
            var rawUID = payload["uid"]
            if rawUID == nil, let legacyID = payload["id"] as? Int { rawUID = legacyID }
            var uid = (rawUID as? Int) ?? (rawUID as? String).flatMap(Int.init)
            // Older helpers may put the native record ID into uid instead of id.
            if uid == nil, let key = rawID ?? (rawUID as? String) {
                guard let old = ids[key] else { throw Failure.stale }
                uid = old
            }
            if uid == nil {
                guard rawUID == nil else { throw Failure.invalid }
                while indexed[next] != nil || seen.contains(next) { next += 1 }
                uid = next
            }
            guard let uid, uid >= 0, uid <= 9_007_199_254_740_991,
                  !removed.contains(uid), seen.insert(uid).inserted else { throw Failure.invalid }
            let old = indexed[uid]
            if !deleting.isEmpty, let old {
                guard rawID == old.id, payload["_yjRevision"] as? String != nil else { throw Failure.stale }
            }
            if payload["_yjNew"] as? Bool == true, old != nil { throw Failure.stale }
            if let rawID, byID[rawID] == nil || old?.id != rawID { throw Failure.stale }
            if let expected = payload["_yjRevision"] as? String {
                guard let old, !expected.isEmpty, revision(of: old) == expected else { throw Failure.stale }
            }
            // Never turn defaults displayed by the editor into a modification
            // of an unchanged global/legacy row. Compare all aliases to baseline.
            let base = old.map { projection($0, uid: uid, index: 0) } ?? [:]
            var item = payload.filter { key, value in
                guard let existing = base[key] as? NSObject else { return true }
                // Compare both JSON containers as Foundation objects. A Swift
                // dictionary read back from a page may carry different element types.
                return !existing.isEqual(value as AnyObject)
            }
            for (alias, key) in Self.aliases where item[key] == nil {
                guard let value = item[alias] else { continue }
                if let existing = base[key] as? NSObject, existing.isEqual(value as AnyObject) { continue }
                item[key] = value
            }
            guard let content = (item["content"] as? String) ?? old?.content else { throw Failure.invalid }
            var row = old ?? StoryWorldBookRecord(sessionID: sessionID, content: content, groupName: name)
            var t = row.triggers ?? .init()
            if old == nil {
                // A name by itself cannot disambiguate two different bound
                // books. Never widen a speaker's private group into a chat book.
                if !current.isEmpty && result.originals.isEmpty { throw Failure.globalReadOnly }
                guard owners.count <= 1, !owners.contains(.invalid) else { throw Failure.invalid }
                if let owner = owners.first { t.assignOwner(owner) }
                if t.speakerID != nil && result.originals.contains(where: { $0.triggers?.hostPrimaryBook == true }) {
                    t.hostPrimaryBook = true
                }
                let sources = Set(result.originals.map { $0.triggers?.sourceCard })
                guard sources.count <= 1 else { throw Failure.invalid }
                t.sourceCard = sources.first ?? nil
                t.sourceBook = name
                t.sourceEntryID = String(uid)
                t.messageDepth = true
            }
            row.content = content
            // Multiple APIs use different field names. Prefer the changed alias.
            for key in ["key", "keys", "keywords"] {
                if let words = StoryWorldBookEntry.tavernTerms(item[key]), words != row.keywords { row.keywords = words; break }
            }
            for key in ["comment", "name"] {
                if let label = item[key] as? String, label != (t.label ?? "") { t.label = label; break }
            }
            for key in ["order", "priority"] {
                if let value = item[key] as? Int, value != row.priority { row.priority = value; break }
            }
            if let enabled = item["enabled"] as? Bool, enabled != row.enabled { row.enabled = enabled }
            else if let disabled = item["disable"] as? Bool { row.enabled = !disabled }
            row.constant = item["constant"] as? Bool ?? row.constant
            if let depth = item["scanDepth"] as? Int { row.scanDepth = max(0, depth) }
            try Self.placement(item, base: base, row: &row, triggers: &t)
            t.secondaryKeywords = StoryWorldBookEntry.tavernTerms(item["keysecondary"]) ?? t.secondaryKeywords
            t.selective = item["selective"] as? Bool ?? t.selective
            t.selectiveLogic = item["selectiveLogic"] as? Int ?? t.selectiveLogic
            t.probability = item["probability"] as? Int ?? t.probability
            if let id = item["automationId"] as? String { t.automationID = id.isEmpty ? nil : id }
            try Self.updateTriggers(&t, edits: item)
            if t != (row.triggers ?? .init()) { row.triggers = t }
            guard row != old else { continue }
            guard row.sessionID != nil else { throw Failure.globalReadOnly }
            result.rows.append(row)
        }
        if !result.rows.isEmpty, current.contains(where: { $0.sessionID == nil }) { throw Failure.globalReadOnly }
        if !deleting.isEmpty && !Set(indexed.keys).subtracting(removed).isSubset(of: seen) { throw Failure.stale }
        return result
    }

    private static let aliases = [
        "secondary_keys": "keysecondary", "secondaryKeys": "keysecondary", "secondaryKeywords": "keysecondary",
        "insertion_order": "order", "insertionOrder": "order", "selective_logic": "selectiveLogic",
        "exclude_recursion": "excludeRecursion", "prevent_recursion": "preventRecursion",
        "delay_until_recursion": "delayUntilRecursion", "use_probability": "useProbability",
        "scan_depth": "scanDepth", "case_sensitive": "caseSensitive", "match_whole_words": "matchWholeWords",
        "include_names": "includeNames", "group_weight": "groupWeight", "group_override": "groupOverride",
        "use_group_scoring": "useGroupScoring", "ignore_budget": "ignoreBudget", "generation_types": "triggers",
        "character_filter": "characterFilter", "automation_id": "automationId", "outlet_name": "outletName",
        "match_persona_description": "matchPersonaDescription", "match_character_description": "matchCharacterDescription",
        "match_character_personality": "matchCharacterPersonality", "match_character_depth_prompt": "matchCharacterDepthPrompt",
        "match_scenario": "matchScenario", "match_creator_notes": "matchCreatorNotes"
    ].sorted { $0.key < $1.key }

    private static func placement(_ edits: [String: Any], base: [String: Any],
                                  row: inout StoryWorldBookRecord, triggers t: inout StoryWorldBook.Triggers) throws {
        guard ["position", "depth", "role", "outletName"].contains(where: { edits[$0] != nil }) else { return }
        let position = edits["position"] as? Int ?? base["position"] as? Int ?? 0
        let depth = edits["depth"] as? Int ?? base["depth"] as? Int ?? 4
        let role = edits["role"] as? Int ?? base["role"] as? Int ?? 0
        guard depth >= 0, (0...2).contains(role) else { throw Failure.invalid }
        if edits["position"] != nil {
            switch position {
            case 0, 5: row.position = .beforePreset
            case 1: row.position = .afterPreset
            case 2: row.position = .beforeHistory
            case 3, 4, 6, 7: row.position = .afterHistory
            default: throw Failure.invalid
            }
            t.originalPlacement = position == 5 || position == 6 ? position : nil
        }
        if position == 7 {
            let outlet = edits["outletName"] as? String ?? t.outletName ?? ""
            guard !outlet.isEmpty else { throw Failure.invalid }
            t.outletName = outlet
        } else { t.outletName = nil }
        if position == 4 {
            t.injectionDepth = depth
            t.injectionRole = role == 1 ? "user" : role == 2 ? "assistant" : "system"
            t.hostDepth = nil
            t.hostRole = nil
        } else {
            t.injectionDepth = nil
            t.injectionRole = nil
            t.hostDepth = depth == 4 ? nil : depth
            t.hostRole = role == 0 ? nil : role
        }
    }

    private static func updateTriggers(_ t: inout StoryWorldBook.Triggers, edits: [String: Any]) throws {
        if edits["vectorized"] as? Bool == true { throw Failure.invalid }
        if t.messageDepth == true {
            t.preventRecursion = edits["preventRecursion"] as? Bool ?? t.preventRecursion
            t.excludeRecursion = edits["excludeRecursion"] as? Bool ?? t.excludeRecursion
        } else {
            // The legacy turn scanner names these two directions in reverse.
            t.preventRecursion = edits["excludeRecursion"] as? Bool ?? t.preventRecursion
            t.excludeRecursion = edits["preventRecursion"] as? Bool ?? t.excludeRecursion
        }
        if let delay = edits["delayUntilRecursion"] {
            let level = delay as? Int ?? ((delay as? Bool == true) ? 1 : 0)
            t.recursionLevel = level > 0 ? level : nil
            t.delayUntilRecursion = level > 0
        }
        let flags: [String: WritableKeyPath<StoryWorldBook.Triggers, Bool?>] = [
            "caseSensitive": \.caseSensitive, "matchWholeWords": \.matchWholeWords,
            "includeNames": \.includeNames, "useProbability": \.useProbability, "recursive": \.recursive,
            "useGroupScoring": \.useGroupScoring, "groupOverride": \.groupOverride, "ignoreBudget": \.ignoreBudget,
            "matchPersonaDescription": \.matchPersona, "matchCharacterDescription": \.matchDescription,
            "matchCharacterPersonality": \.matchPersonality, "matchCharacterDepthPrompt": \.matchNote,
            "matchScenario": \.matchScenario, "matchCreatorNotes": \.matchCreatorNotes, "addMemo": \.hostAddMemo
        ]
        for (key, field) in flags {
            if let value = edits[key] { t[keyPath: field] = value as? Bool }
        }
        t.groupWeight = edits["groupWeight"] as? Int ?? t.groupWeight
        if let group = edits["group"] as? String {
            let groups = group.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            t.scoringGroups = groups.isEmpty ? nil : groups
            t.scoringGroup = groups.first
        }
        if let values = StoryWorldBookEntry.tavernTerms(edits["triggers"]) { t.generationTypes = values }
        if let filter = edits["characterFilter"] as? [String: Any] {
            t.filterNames = StoryWorldBookEntry.tavernTerms(filter["names"])
            t.filterTags = StoryWorldBookEntry.tavernTerms(filter["tags"])
            t.excludeFilter = filter["isExclude"] as? Bool ?? filter["is_exclude"] as? Bool
        } else if edits["characterFilter"] is NSNull {
            t.filterNames = nil
            t.filterTags = nil
            t.excludeFilter = nil
        }
        var nulls = Set(t.hostNullTimers ?? [])
        let timers: [String: WritableKeyPath<StoryWorldBook.Triggers, Int>] =
            ["sticky": \.sticky, "cooldown": \.cooldown, "delay": \.delay]
        for (key, field) in timers {
            guard let value = edits[key] else { continue }
            if value is NSNull {
                t[keyPath: field] = 0
                nulls.insert(key)
            } else if let count = value as? Int, count >= 0 {
                t[keyPath: field] = count
                nulls.remove(key)
            } else { throw Failure.invalid }
        }
        t.hostNullTimers = nulls.isEmpty ? nil : nulls.sorted()
    }
}
