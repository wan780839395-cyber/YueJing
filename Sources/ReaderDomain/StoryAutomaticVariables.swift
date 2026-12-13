import Foundation

/// Private on-disk representation of the existing variable snapshot. Earlier
/// rows only have sessionID and values. Public exports keep exactly that shape.
struct StoryStoredVariables: Codable, Equatable, Sendable {
    let sessionID: UUID
    let values: [String: String]
    /// Only assigned keys, never duplicate values or fragments of the reply.
    /// A stable order keeps timeline snapshot digests reproducible.
    let scheduledKeys: [String]?

    init(sessionID: UUID, values: [String: String], scheduledKeys: [String]? = nil) {
        self.sessionID = sessionID
        self.values = values
        let owned = scheduledKeys?.filter { values[$0] != nil }.sorted()
        self.scheduledKeys = owned?.isEmpty == false ? owned : nil
    }

    var exported: StoryVariableSnapshot { .init(sessionID: sessionID, values: values) }

    /// An unrelated macro or script saving a new snapshot cannot promote an
    /// old task result into a live scene. An overwrite or removal retires it.
    func replacing(_ next: [String: String], scheduled: Set<String> = []) -> Self {
        var retained = scheduled
        for key in scheduledKeys ?? [] where values[key] == next[key] { retained.insert(key) }
        return .init(sessionID: sessionID, values: next, scheduledKeys: Array(retained))
    }

    /// An explicit current-turn write can repeat a value once. Other mappings,
    /// including static plugin data, remain available every turn.
    func sceneValues(native: [String: String] = [:], written: Set<String> = [],
                     removed: Set<String> = []) -> [String: String] {
        var available = native.merging(values) { _, branch in branch }
        for key in scheduledKeys ?? [] where !written.contains(key) { available.removeValue(forKey: key) }
        for key in removed { available.removeValue(forKey: key) }
        return available
    }
}

extension LibraryStore {
    /// Called on the store actor after the scheduled task committed its variables.
    /// A reminder, a replay or unrelated variables are never input to this pass.
    func applyAutomaticVariables(_ changes: [String: String], session: StorySession, turn: StoryTurn,
                                 defaultsSuiteName: String? = nil) throws {
        guard !changes.isEmpty, !session.isPureTavern else { return }
        let defaults: UserDefaults
        if let defaultsSuiteName {
            guard let suite = UserDefaults(suiteName: defaultsSuiteName) else { throw StoryTaskProblem.changed }
            defaults = suite
        } else {
            defaults = .standard
        }
        let id = session.id
        guard session.isSameCast(as: try storyCastSnapshot(id)),
              try worldTip(sessionID: id, asReader: session).turn == turn else { throw StoryTaskProblem.changed }
        let saved = try storedStoryVariables(sessionID: id)
        let owned = Set(saved.scheduledKeys ?? [])
        let committed = changes.filter { owned.contains($0.key) && saved.values[$0.key] == $0.value }
        try StoryAutomaticVariables.apply(committed, session: session, turn: turn, defaults: defaults)
    }
}

enum StoryAutomaticVariables {
    /// Use only public traits and current activity. A later task cannot create
    /// a new identity, change a portrait, decide a death or reveal a private bond.
    private static let traits: Set<StoryPersonField> = [
        .personality, .likes, .dislikes, .habits, .speech, .strengths, .flaws, .values, .skills,
        .goal, .ambition, .location, .mood, .action
    ]

    private static func disclosed(_ text: String) -> Bool {
        !StoryPersonDossier.unknownValues.contains(StoryPeople.key(text)) &&
            !StoryStagePrivacy.hasPrivateMaterial(text) && StoryStagePrivacy.prose(text) == text
    }

    static func apply(_ changes: [String: String], session: StorySession, turn: StoryTurn,
                      defaults: UserDefaults, root: URL? = nil) throws {
        let settings = StoryWorldSettings.load(defaults: defaults)
        guard !changes.isEmpty, settings.enabled, settings.extraction.pluginVariables,
              settings.people || settings.world, !session.isPureTavern, !turn.isSystem,
              turn.messageKind != .ooc, turn.assistantText != nil, !turn.isHearingProjection,
              !session.heardTurn(turn).isHearingProjection else { return }
        try Task.checkCancellation()
        let id = session.id
        guard let cursor = StoryWorldJournal.head(id, defaults: defaults), cursor.turn == turn.sequence,
              var frame = StoryWorldJournal.read(cursor, sessionID: id, root: root),
              frame.source == StoryIllustrationSource(turn: turn) else { return }
        let original = StoryCharacterVisualStore.load(sessionID: id, defaults: defaults)
        let projected = StoryPeople.project(session: session, sheets: original)
        let updates = try StorySceneRecorder.parseChangedVariables(changes, sheets: projected, settings: settings)
        guard !updates.managed.isEmpty else { return }
        let anchor = StoryContinuityLedgerStore.loadStateAnchor(sessionID: id, defaults: defaults)
        guard anchor.effectiveTurnIndex <= turn.sequence else { return }
        var context = StoryContinuityLedgerDelta()
        var used = Set<String>()
        if settings.world {
            // A date or elapsed interval in these variables is never a second clock tick.
            if frame.state.weather.isEmpty, frame.stage.weather.isEmpty, disclosed(updates.weather) {
                frame.stage.weather = updates.weather
                frame.state.weather = updates.weather
                used.insert("weather")
            }
            if frame.state.location.isEmpty, frame.stage.location.isEmpty, anchor.currentLocation.isEmpty,
               !anchor.manuallyEditedFields.contains("currentLocation"), disclosed(updates.location) {
                frame.stage.location = updates.location
                frame.state.location = updates.location
                context.currentLocation = updates.location
                used.insert("location")
            }
            if frame.state.props.isEmpty, frame.stage.items == nil, anchor.keyItems.isEmpty,
               !anchor.manuallyEditedFields.contains("keyItems"), let items = updates.items {
                let publicItems = items.filter(disclosed)
                if !publicItems.isEmpty {
                    frame.stage.items = publicItems
                    frame.state.props = publicItems
                    context.keyItems = publicItems
                    used.insert("items")
                }
            }
        }
        let delta = supplement(updates.changes, saved: original, projected: projected, frame: &frame, settings: settings)
        if !delta.people.ids.isEmpty || delta.recordedAction { used.insert("people") }
        guard !used.isEmpty else { return }
        frame.stage.managed = Set(frame.stage.managed).union(used).sorted()
        frame.cursor = .init(turn: turn.sequence)
        try Task.checkCancellation()
        guard StoryWorldSettings.load(defaults: defaults) == settings,
              StoryContinuityLedgerStore.loadStateAnchor(sessionID: id, defaults: defaults) == anchor else {
            throw StoryTaskProblem.changed
        }
        try StoryWorldJournal.stage(frame, sessionID: id, expected: cursor, defaults: defaults, root: root)
        try StoryCharacterVisualStore.commitScene(delta.people, replacing: original, sessionID: id, defaults: defaults)
        if context.currentLocation != nil || context.keyItems != nil {
            StoryContinuityLedgerStore.applyScene(context, sessionID: id, turn: turn.sequence, defaults: defaults)
        }
        StoryWorldJournal.publish(frame.cursor, sessionID: id, defaults: defaults)
        StoryCharacterVisualStore.notifyChanges(sessionID: id, ids: delta.people.ids, portraitIDs: [], defaults: defaults)
    }

    private static func supplement(_ changes: [StorySceneRecorder.Person], saved: [StoryCharacterVisualSheet],
                                   projected: [StoryCharacterVisualSheet], frame: inout StoryWorldFrame,
                                   settings: StoryWorldSettings) -> (people: StorySceneCast.Delta, recordedAction: Bool) {
        var people = StorySceneCast.Delta(sheets: saved)
        let turn = frame.cursor.turn
        var recordedAction = false
        let targets = Set(changes.compactMap(\.id))
        guard !targets.isEmpty else { return (people, false) }
        // A mapped value may be a whole roster. Index touched identities once,
        // keeping duplicate IDs ambiguous instead of scanning the roster per row.
        let indices = Dictionary(grouping: saved.indices.filter { targets.contains(saved[$0].id) }, by: { saved[$0].id })
        let cards = Dictionary(grouping: projected.indices.filter { targets.contains(projected[$0].id) }, by: { projected[$0].id })
        var actions = Set(frame.stage.changes.compactMap { entry -> UUID? in
            guard entry.origin == .plugin, !(entry.fields["action"] ?? "").isEmpty else { return nil }
            return entry.id
        })
        let hidden = Set(saved.filter { !$0.dossier.isKnown }.flatMap { [$0.name] + $0.aliases }.map(StoryPeople.key))
        for change in changes where change.origin == .plugin && !change.newIdentity && !change.newBody {
            let name = StoryPeople.key(change.name)
            guard !hidden.contains(name), let id = change.id,
                  indices[id]?.count == 1, let index = indices[id]?.first, saved[index].dossier.isKnown,
                  cards[id]?.count == 1, let position = cards[id]?.first else { continue }
            let card = projected[position]
            guard StoryPeople.matches(name, card), !card.isProtagonist, !card.dossier.isArchived,
                  card.dossier.life == .unknown || card.dossier.life == .alive else { continue }
            let prior = people.sheets[index]
            guard prior.effectiveTurnIndex <= turn else { continue }
            if let external = change.externalID {
                guard prior.sceneIdentityKey == StoryIllustrationSource.digest("plugin|" + external) else { continue }
            }
            var fields = [String: String]()
            for (raw, value) in change.fields {
                guard let key = StoryPersonField.resolve(raw), traits.contains(key), disclosed(value),
                      !card.dossier.isLocked(key), !prior.dossier.isLocked(key) else { continue }
                // A recorded deletion also has a fact slot. Do not refill it.
                let missing = !prior.dossier.hasStatus(key.rawValue) && !card.dossier.hasStatus(key.rawValue)
                if missing, settings.people, prior.effectiveTurnIndex < turn || prior.automaticTurn != nil {
                    fields[key.rawValue] = value
                }
                if key == .action, settings.world, card.dossier.presence != .present,
                   card.dossier.companionship != .travelling,
                   missing || (prior.dossier.fact(.action)?.origin == .plugin && prior.dossier.action == value),
                   actions.insert(id).inserted {
                    // An identical action does not advance its dossier fact's
                    // timestamp. Keep the current scene's proof for the planner.
                    frame.stage.changes.append(.init(id: id, name: card.name, fields: ["action": value],
                        paragraph: max(0, frame.stage.paragraphs.count - 1), origin: .plugin))
                    recordedAction = true
                }
            }
            guard !fields.isEmpty else { continue }
            let event = StoryPersonEvent(personID: id, name: prior.name, turn: turn, fields: fields, origin: .plugin)
            // No creation, relations or aliases cross this boundary.
            var single = [prior]
            if StoryPeople.apply(event, to: &single) {
                people.sheets[index] = single[0]
                people.ids.insert(id)
            }
        }
        return (people, recordedAction)
    }
}
