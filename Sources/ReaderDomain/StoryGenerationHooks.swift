import Foundation

/// A projected player line has the future turn's identity but no database row.
/// It reaches the original extension before prompt assembly and is never part
/// of the saved transcript unless the generation commits successfully.
enum StoryPendingPlayer {
    static func make(action: String, previous: StoryTurn?, requestID: UUID, sequence: Int,
                     session: StorySession, view: StoryTavernHookView, globals: [String: String],
                     preset: StoryPresetVersion?) throws -> StoryTurn? {
        if let previous, previous.userText?.utf8.elementsEqual(action.utf8) == true {
            let heard = session.heardTurn(previous)
            guard let text = heard.userText, !text.isEmpty else { return nil }
            // Match the regular chat projection. Even if this line was heard
            // directly, the paired response can make the whole row read-only.
            let old = heard.isHearingProjection ? nil : heard.envelope
            let player = StoryMessageEnvelope(kind: .user, player: heard.playerName ?? session.playerName,
                originalUser: old?.originalUser, timestamp: old?.timestamp, userVariables: old?.userVariables)
            return .init(id: requestID, sequence: sequence, action: text, narration: "", envelope: player,
                         hearingDigest: heard.hearingDigest)
        }
        guard !action.isEmpty else { return nil }
        let pipeline = try StoryRegexPipeline().addingNativeRules(view.rules.map { try $0.rule() })
        let text = sourced(action, session: session, pipeline: pipeline, variables: view.variables, globals: globals, preset: preset)
        guard !text.isEmpty else { return nil }
        return .init(id: requestID, sequence: sequence, action: text, narration: "",
                     envelope: .init(kind: .user, player: session.playerName, timestamp: Date()))
    }

    /// Apply input rules once, before matching lore, memory, documents or plugins.
    /// A source rule can intentionally remove the line altogether.
    static func sourced(_ action: String, session: StorySession, pipeline: StoryRegexPipeline,
                        variables: [String: String], globals: [String: String], preset: StoryPresetVersion?) -> String {
        guard !action.isEmpty else { return "" }
        let values = StoryRegexPipeline.macroValues(user: session.playerName, character: session.characterName,
            variables: variables, globalVariables: globals, persona: session.personaText)
        let rules = pipeline.addingPresetRules(preset?.activePresetRegexRules ?? [], macros: values)
            .addingPresetRules(session.speakerCard?.regexRules ?? [], macros: values, origin: .card)
        let text = rules.sourceText(action, placement: .action, depth: 0)
        return text.contains(where: { !$0.isWhitespace }) ? text : ""
    }
}

/// A single activation draw supplies both the event payload and the actual
/// request. An event cannot recursively trigger a new scan or re-roll probability.
struct StoryFrozenWorldInfo: Sendable {
    let book: StoryWorldBook
    let hits: StoryWorldBook.References

    static func scan(session: StorySession, turns: [StoryTurn], action: String, preset: StoryPresetVersion?,
                     configuration: StoryModelConfiguration, tavern: StoryTavernConfiguration,
                     snippets: [StoryBookSnippet]) throws -> Self {
        var book = tavern.worldBook
        book.entries.removeAll { !$0.applies(to: session) }
        book.entries += tavern.storedWorldBookEntries.filter { $0.applies(to: session) }.map(\.entry)
        let triggered = preset?.entries.filter { $0.injectionTriggers.isEmpty || $0.injectionTriggers.contains(tavern.generationType.rawValue) } ?? []
        let controls = try StoryRequestParameters(runtime: configuration.runtime, preset: preset)
        let secrets = Set(snippets.filter(\.spoilerGuard).map(\.text))
        let hits = book.references(turns: turns, action: action,
            context: .init(session: session, generationType: tavern.generationType, presetEntries: triggered),
            tokenBudget: controls.promptBudget, excludingSecrets: secrets)
        return .init(book: book, hits: hits)
    }

    var automationIDs: Set<String> {
        Set(hits.activationOrder.compactMap { index -> String? in
            let entry = book.entries[index]
            guard !entry.spoilerGuard, let key = entry.triggers.automationID, !key.isEmpty else { return nil }
            return key
        })
    }

    func eventJSON(sessionID: UUID, entries: [StoryWorldBookRecord],
                   groups: [String: String]) throws -> String? {
        guard !hits.activationOrder.isEmpty else { return nil }
        let bridge = StoryTavernWorldbookBridge(records: entries, sessionID: sessionID, legacyGroups: groups)
        var byID: [String: [String: Any]] = [:]
        let ids = Set(hits.activationOrder.compactMap { book.entries[$0].recordID })
        for (name, group) in bridge.groups where group.contains(where: { ids.contains($0.id) }) {
            for row in bridge.entries(name) {
                if let id = row["id"] as? String { byID[id] = row }
            }
        }
        let rows = hits.activationOrder.compactMap { index -> [String: Any]? in
            let entry = book.entries[index]
            guard !entry.spoilerGuard else { return nil }
            if let id = entry.recordID, let row = byID[id] { return row }
            return ["content": entry.content, "key": entry.keywords, "order": entry.order, "constant": entry.constant,
                    "comment": entry.name ?? "", "world": entry.groupName ?? "default", "readonly": true,
                    "automationId": entry.triggers.automationID ?? ""]
        }
        guard !rows.isEmpty else { return nil }
        let bytes = try JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys])
        return String(decoding: bytes, as: UTF8.self)
    }
}
