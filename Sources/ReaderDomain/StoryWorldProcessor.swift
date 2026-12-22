import Foundation

enum StoryWorldProcessor {
    /// Invoked on LibraryStore's serialized writer *after* the body transaction. No network, keychain,
    /// third-party JavaScript, plugin re-execution, or task scheduling occurs inside that transaction.
    @discardableResult
    static func record(session: StorySession, turn: StoryTurn, raw: String?, variables: [String: String],
                       excludedTags: Set<String>, settings: StoryWorldSettings,
                       armPortraits: Bool = true, defaults: UserDefaults = .standard, root: URL? = nil) throws -> StoryWorldFrame? {
        guard settings.enabled, !session.isPureTavern, !turn.isSystem, turn.messageKind != .ooc,
              turn.assistantText != nil, !turn.isHearingProjection, !session.heardTurn(turn).isHearingProjection else { return nil }
        let id = session.id
        let source = StoryIllustrationSource(turn: turn)
        let cursor = StoryWorldJournal.head(id, defaults: defaults)
        let latest = StoryWorldJournal.read(cursor, sessionID: id, root: root)
        guard cursor == nil || latest != nil else { throw StoryTaskProblem.changed }
        if let latest, latest.cursor.turn == turn.sequence, latest.source?.contentDigest == source.contentDigest {
            return latest
        }
        let placeholder = latest?.cursor.turn == turn.sequence && latest?.source == nil
        guard cursor == nil || (cursor?.turn ?? 0) < turn.sequence || placeholder else { throw StoryTaskProblem.changed }
        let sheets = StoryCharacterVisualStore.load(sessionID: id, defaults: defaults)
        let cast = StoryPeople.project(session: session, sheets: sheets)
        let anchor = StoryContinuityLedgerStore.loadStateAnchor(sessionID: id, defaults: defaults)
        let manual = anchor.manuallyEditedFields
        let clock = manual.contains("currentTime") ? "" : latest?.state.time ?? ""
        var stage = try StorySceneRecorder.parse(text: turn.narration, raw: raw, sheets: cast, variables: variables,
                                                  excluding: excludedTags, settings: settings, previousTime: clock)
        if manual.contains("currentTime") { stage.time = anchor.currentTime }
        if manual.contains("currentLocation") { stage.location = anchor.currentLocation }
        if manual.contains("keyItems") { stage.items = anchor.keyItems }
        if manual.contains("presentCharacters") {
            stage.present = anchor.presentCharacters
            stage.castHints = nil
            stage.castWithheld = true
            stage.changes = stage.changes.compactMap { entry in
                var update = entry
                guard update.fields.removeValue(forKey: "presence") != nil else { return update }
                if update.fields.isEmpty && update.appearance.isEmpty && update.outfit.isEmpty &&
                    update.props.isEmpty && !update.newBody && update.relation.isEmpty { return nil }
                return update
            }
            for name in anchor.presentCharacters {
                stage.changes.append(.init(name: name, fields: ["presence":"present"], paragraph: max(0,stage.paragraphs.count-1),
                                           origin: .player, create: true))
            }
        }
        let delta = StorySceneCast.apply(stage, to: sheets, turn: turn.sequence, settings: settings, session: session)
        var frame = StoryWorldFrame(turn: turn.sequence, prior: latest, stage: stage, source: source, settings: settings)
        if placeholder, let latest {
            frame.news.insert(contentsOf: latest.news, at: 0)
            frame.assists = latest.assists
        }
        frame.playerID = cast.first(where: \.isProtagonist)?.id
        frame.looks = delta.looks
        if settings.world, frame.state.dispatches != nil {
            let participants = delta.ids.isEmpty ? cast : StoryPeople.project(session: session, sheets: delta.sheets)
            let arrived = frame.state.deliver(stage, cast: participants, turn: turn.sequence)
            frame.news.append(contentsOf: arrived)
        }
        try StoryWorldJournal.stage(frame, sessionID: id, expected: cursor, defaults: defaults, root: root)
        try StoryCharacterVisualStore.commitScene(delta, replacing: sheets, sessionID: id, defaults: defaults)
        if settings.world || settings.people {
            let time: String? = !stage.time.isEmpty ? stage.time : stage.elapsed > 0 ? "" : nil
            let update = StoryContinuityLedgerDelta(currentTime: settings.world ? time : nil,
                                                    currentLocation: settings.world && !stage.location.isEmpty ? stage.location : nil,
                                                    presentCharacters: settings.people ? stage.present : nil,
                                                    keyItems: settings.world ? stage.items : nil)
            StoryContinuityLedgerStore.applyScene(update, sessionID: id, turn: turn.sequence, defaults: defaults)
        }
        StoryWorldJournal.publish(frame.cursor, sessionID: id, defaults: defaults)
        StoryCharacterVisualStore.notifyChanges(sessionID: id, ids: delta.ids, portraitIDs: armPortraits ? delta.portraitIDs : [],
                                               defaults: defaults)
        return frame
    }

    /// Records the prologue (turn 0) into the world journal idempotently so opening characters,
    /// initial setting cues, and protagonist/companion dossiers can be indexed before turn 1.
    @discardableResult
    static func recordOpening(session: StorySession, openingText: String, settings: StoryWorldSettings,
                              armPortraits: Bool = true, defaults: UserDefaults = .standard,
                              root: URL? = nil) throws -> StoryWorldFrame? {
        let trimmed = openingText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard settings.enabled, !session.isPureTavern, !trimmed.isEmpty else { return nil }
        let id = session.id
        let source = StoryIllustrationSource(opening: openingText, chapterTitle: session.profile?.cast?.openingChapter?.title)
        let cursor = StoryWorldJournal.head(id, defaults: defaults)
        let latest = StoryWorldJournal.read(cursor, sessionID: id, root: root)
        guard cursor == nil || latest != nil else { throw StoryTaskProblem.changed }
        if let latest {
            if latest.cursor.turn > 0 { return nil }
            if latest.cursor.turn == 0 &&
                (latest.source?.contentDigest == source.contentDigest ||
                 StoryWorldJournal.positions(source, frame: latest, sessionID: id, root: root) != nil) {
                return latest
            }
        }
        let sheets = StoryCharacterVisualStore.load(sessionID: id, defaults: defaults)
        let cast = StoryPeople.project(session: session, sheets: sheets)
        let anchor = StoryContinuityLedgerStore.loadStateAnchor(sessionID: id, defaults: defaults)
        let manual = anchor.manuallyEditedFields
        var stage = try StorySceneRecorder.parse(text: openingText, raw: nil, sheets: cast, variables: [:],
                                                 excluding: [], settings: settings, previousTime: "")
        if manual.contains("currentTime") { stage.time = anchor.currentTime }
        if manual.contains("currentLocation") { stage.location = anchor.currentLocation }
        if manual.contains("keyItems") { stage.items = anchor.keyItems }
        if manual.contains("presentCharacters") {
            stage.present = anchor.presentCharacters
            stage.castHints = nil
            stage.castWithheld = true
        }
        let delta = StorySceneCast.apply(stage, to: sheets, turn: 0, settings: settings, session: session)
        var frame = StoryWorldFrame(turn: 0, prior: latest, stage: stage, source: source, settings: settings)
        frame.playerID = cast.first(where: \.isProtagonist)?.id
        frame.looks = delta.looks
        try StoryWorldJournal.stage(frame, sessionID: id, expected: cursor, defaults: defaults, root: root)
        try StoryCharacterVisualStore.commitScene(delta, replacing: sheets, sessionID: id, defaults: defaults)
        if settings.world || settings.people {
            let time: String? = !stage.time.isEmpty ? stage.time : nil
            let update = StoryContinuityLedgerDelta(currentTime: settings.world ? time : nil,
                                                    currentLocation: settings.world && !stage.location.isEmpty ? stage.location : nil,
                                                    presentCharacters: settings.people ? stage.present : nil,
                                                    keyItems: settings.world ? stage.items : nil)
            StoryContinuityLedgerStore.applyScene(update, sessionID: id, turn: 0, defaults: defaults)
        }
        StoryWorldJournal.publish(frame.cursor, sessionID: id, defaults: defaults)
        StoryCharacterVisualStore.notifyChanges(sessionID: id, ids: delta.ids, portraitIDs: armPortraits ? delta.portraitIDs : [],
                                               defaults: defaults)
        return frame
    }

    /// Scope the prompt to what this speaker may know. Do not narrate a background character's
    /// private plan or turn a rumor into a fact. Local scene anchors already carry place/time/props.
    static func guidance(sessionID: UUID, cursor: StoryWorldCursor?, sheets: [StoryCharacterVisualSheet],
                         anchor: StoryStateAnchor?, context: String, turn: Int, settings: StoryWorldSettings,
                         root: URL? = nil) -> String? {
        guard settings.enabled, settings.storytelling else { return nil }
        let frame = settings.world ? StoryWorldJournal.read(cursor, sessionID: sessionID, root: root) : nil
        let present = anchor?.presentCharacters ?? frame?.state.present ?? []
        var parts = [String]()
        if settings.people, let cues = StoryPeople.guidance(sheets: sheets, present: present, context: context, turn: turn) {
            parts.append(cues)
        }
        if let frame {
            let state = frame.state
            let active = Set(present.map(StoryPeople.key))
            var fields = [String: [String]]()
            if !state.weather.isEmpty { fields["天气"] = [state.weather] }
            if frame.stage.elapsed > 0 { fields["上幕实际经过"] = [StoryWorldState.interval(frame.stage.elapsed, settings: settings)] }
            // Only delivered rumors enter the story, through the news projection below.
            let plans = state.plans.filter { plan in
                plan.known && !plan.isRumor && (plan.dueMinute <= state.minute || context.localizedCaseInsensitiveContains(plan.title)
                    || plan.subjects.contains { active.contains(StoryPeople.key($0)) })
            }
            if !plans.isEmpty { fields["待处理的约定，不预设结果"] = plans.map(\.title) }
            for event in frame.news where event.known && event.channel != "本幕" {
                let label = event.knowledge == .rumor ? "传闻，未经证实" : "已知见闻"
                fields[label, default: []].append(event.text)
            }
            if !fields.isEmpty {
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys,.withoutEscapingSlashes]
                if let data = try? encoder.encode(fields) {
                    parts.append("世界近况（只作事实与传闻背景，保留知情范围和玩家决定）\n" + String(decoding: data, as: UTF8.self))
                }
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }
}
