import Foundation

/// Keep one shared pipeline and a compiled variant for each author who has
/// card rules. Variants never reference this index or another actor's rules.
final class StoryRegexSpeakerRules: Sendable {
    let shared: StoryRegexPipeline
    let members: [UUID: StoryRegexPipeline]
    let aliases: [String: UUID]
    let opening: UUID?
    private let legacyPairOwner: UUID?
    let hasDisplayDepthFilter: Bool

    private static func key(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).folding(options: .caseInsensitive, locale: nil)
    }

    init(shared: StoryRegexPipeline, session: StorySession, macros: [String: String]) {
        self.shared = shared
        var names = [String: Set<UUID>]()
        var variants = [UUID: StoryRegexPipeline]()
        func register(_ id: UUID, _ card: StoryCardFields) {
            // Include actors without rules when detecting ambiguous names.
            for name in [card.name, card.promptName] {
                let key = Self.key(name)
                if !key.isEmpty { names[key, default: []].insert(id) }
            }
            guard card.regexRules.contains(where: \.enabled) else { return }
            var values = macros
            values["char"] = card.promptName
            var variant = shared.addingPresetRules(card.regexRules, macros: values, origin: .card)
            variant.historicalSpeakerID = id
            variants[id] = variant
        }
        if let cast = session.profile?.cast {
            for member in cast.members { register(member.id, member.card) }
        } else if let card = session.speakerCard {
            // Pre-cast sessions have one named card and no member UUID.
            register(session.id, card)
        }
        let unique: [String: UUID] = names.compactMapValues { $0.count == 1 ? $0.first : nil }
        aliases = unique
        members = variants
        legacyPairOwner = session.profile?.cast == nil ? session.id : nil
        if let cast = session.profile?.cast, cast.members.count > 1 {
            // Older group saves can lack an opening identity. The session's
            // fallback display name would be today's speaker in that case.
            opening = cast.openingSpeakerID
        } else {
            opening = session.profile?.cast?.openingSpeakerID ?? unique[Self.key(session.openingSpeakerName)]
        }
        hasDisplayDepthFilter = variants.values.contains(where: \.hasDisplayDepthFilter)
    }

    func resolve(_ turn: StoryTurn) -> StoryRegexPipeline {
        guard !turn.isSystem, turn.messageKind == .pair || turn.messageKind == .assistant else { return shared }
        if turn.sequence == 0 { return opening.flatMap { members[$0] } ?? shared }
        // A removed actor may have a namesake. Never resolve a stale UUID as
        // that other actor. A report's placeholder is not an author either.
        if let id = turn.speakerID { return members[id] ?? shared }
        guard !turn.isHearingProjection else { return shared }
        // Before message envelopes, native generations in a single-card
        // story had a model origin but no author fields. An explicit envelope
        // with an unknown author must still use only shared rules.
        if turn.envelope == nil, turn.modelName != nil, let legacyPairOwner {
            return members[legacyPairOwner] ?? shared
        }
        guard let name = turn.speakerName, let id = aliases[Self.key(name)] else { return shared }
        return members[id] ?? shared
    }
}

public extension StoryRegexPipeline {
    /// Recompile templates from the current snapshots. Call on the native base
    /// so no replacement compiled with earlier variables is carried forward.
    func addingDisplayRules(for session: StorySession, preset: [StoryRegexRule],
                            variables: [String: String], globalVariables: [String: String]) -> Self {
        let macros = Self.macroValues(user: session.playerName, character: session.characterName,
                                      variables: variables, globalVariables: globalVariables, persona: session.personaText)
        return addingPresetRules(preset, macros: macros).addingSpeakerRules(for: session, macros: macros)
    }

    /// Apply after shared native and preset rules. New input and the generated
    /// reply use the current speaker. Saved messages select their own author.
    func addingSpeakerRules(for session: StorySession, macros: [String: String]) -> Self {
        let shared = speakerRules?.shared ?? self
        let index = StoryRegexSpeakerRules(shared: shared, session: session, macros: macros)
        guard !index.members.isEmpty else { return shared }
        let current: UUID? = session.profile?.cast == nil ? session.id : session.speakerID
        var pipeline = current.flatMap { index.members[$0] } ?? shared
        pipeline.speakerRules = index
        return pipeline
    }

    func forHistory(_ turn: StoryTurn) -> Self {
        speakerRules?.resolve(turn) ?? self
    }

    /// The collapsed row must not reveal source text removed from the expanded
    /// bubble. It never needs to render the reply or instantiate a web view.
    func foldedPlayerText(_ turn: StoryTurn, depth: Int, visibleMessageDepth: Int?) -> String? {
        guard !turn.isSystem, let raw = turn.userText else { return nil }
        let display = forHistory(turn).displayAction(raw, depth: depth, visibleMessageDepth: visibleMessageDepth)
        let prose = StoryFrontendBlockParser.narrativeProse(in: display)
        return prose.isEmpty ? nil : prose
    }

    var forOpening: Self {
        guard let index = speakerRules else { return self }
        return index.opening.flatMap { index.members[$0] } ?? index.shared
    }
}
