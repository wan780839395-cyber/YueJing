import Foundation

/// A compact, public look at a point in the scene. No biography, hidden relationship,
/// prompt history, image bytes, private notes or directory preferences are copied here.
struct StoryShotLook: Equatable, Codable, Sendable {
    let id: UUID
    let paragraph: Int
    let sheet: StoryCharacterVisualSheet?

    init(_ person: StoryCharacterVisualSheet?, id: UUID, paragraph: Int) {
        self.id = id
        self.paragraph = paragraph
        guard var copy = person, copy.dossier.isKnown else { sheet = nil; return }
        var facts = StoryPersonDossier()
        for field in StorySceneCast.appearanceFields + [.mood, .action] where !copy.dossier[field].isEmpty {
            facts[field] = copy.dossier[field]
        }
        let path = copy.portraitDisplayPath
        copy.dossier = facts
        copy.portrait = StoryPortraitState()
        copy.portrait.acceptedBodyID = copy.bodyIdentity
        copy.referenceImagePath = path
        copy.lastPortraitFingerprint = nil
        copy.lastChangeNote = ""
        copy.lastBodyEvidence = nil
        copy.sceneIdentityKey = nil
        copy.notes = ""
        copy.roleTag = ""
        copy.favorabilityReason = ""
        copy.favorabilityImpression = ""
        sheet = copy
    }
}

enum StorySceneCast {
    static let appearanceFields: [StoryPersonField] = [
        .gender, .birthday, .age, .species, .apparentAge, .face, .body, .skin, .hairColor, .eyeColor, .marks,
        .hairstyle, .accessories, .injuries, .condition, .belongings
    ]

    struct Delta {
        var sheets: [StoryCharacterVisualSheet]
        var looks: [StoryShotLook] = []
        var ids = Set<UUID>()
        var portraitIDs = Set<UUID>()
    }

    static func firstMention(_ terms: [String], in prose: String) -> Int? {
        terms.compactMap { term -> Int? in
            guard !term.isEmpty, let match = prose.range(of: term, options: .literal) else { return nil }
            return prose.utf8.distance(from: prose.startIndex, to: match.lowerBound)
        }.min()
    }

    static func apply(_ stage: StorySceneRecorder.Result, to original: [StoryCharacterVisualSheet],
                      turn: Int, settings: StoryWorldSettings, session: StorySession? = nil) -> Delta {
        var result = Delta(sheets: original)
        guard settings.enabled, settings.people || settings.visualContinuity else { return result }
        guard !stage.changes.isEmpty || stage.present != nil else { return result }
        var sheets = session.map { StoryPeople.project(session: $0, sheets: original) } ?? original
        let prose = stage.paragraphs.joined(separator: "\n")
        var changedBodies = [UUID: Int]()
        let hiddenNames = Set(original.filter { !$0.dossier.isKnown }.flatMap { [$0.name] + $0.aliases }.map(StoryPeople.key))
        if settings.people, let present = stage.present {
            let active = Set(present.map(StoryPeople.key))
            for i in sheets.indices where sheets[i].dossier.presence == .present && sheets[i].effectiveTurnIndex <= turn {
                if ([sheets[i].name] + sheets[i].aliases).contains(where: { active.contains(StoryPeople.key($0)) }) { continue }
                if sheets[i].dossier.assign("away", key: "presence", origin: .story, turn: turn) {
                    sheets[i].effectiveTurnIndex = turn
                    sheets[i].automaticTurn = turn
                    result.ids.insert(sheets[i].id)
                }
            }
        }
        for change in stage.changes {
            guard !hiddenNames.contains(StoryPeople.key(change.name)) else { continue }
            let identityKey = change.externalID.map { StoryIllustrationSource.digest(change.origin.rawValue + "|" + $0) }
            let linked = identityKey.flatMap { key in sheets.firstIndex { $0.sceneIdentityKey == key } }
            let targetID = linked.map { sheets[$0].id } ?? change.id
            let prior = StoryPeople.uniqueIndex(id: targetID, name: change.name, in: sheets)
            let newIdentity = change.newIdentity && change.create && targetID == nil
            if newIdentity && change.origin == .plugin && identityKey == nil { continue }
            let before = newIdentity ? nil : prior.map { sheets[$0] }
            if let previous = before?.sceneIdentityKey, let identityKey, previous != identityKey { continue }
            if let before, before.effectiveTurnIndex > turn { continue }
            if before == nil {
                guard settings.people, change.create,
                      newIdentity || !sheets.contains(where: { StoryPeople.matches(StoryPeople.key(change.name), $0) })
                else { continue }
            }
            let id = before?.id ?? UUID()
            var fields = change.fields
            if !settings.visualContinuity {
                fields = fields.filter { entry in
                    guard let field = StoryPersonField.resolve(entry.key) else { return true }
                    return !appearanceFields.contains(field)
                }
            } else {
                fields = StoryAppearance.facets(in: change.appearance).merging(fields) { _, current in current }
            }
            if !settings.people {
                fields = fields.filter { entry in StoryPersonField.resolve(entry.key).map(appearanceFields.contains) == true }
            }

            let bodyChanged = change.newBody && settings.visualContinuity && before != nil && changedBodies[id] != change.paragraph
                && (before?.bodyIdentity == nil || !change.reason.isEmpty && before?.lastBodyEvidence != change.reason)
            if bodyChanged, let prior {
                var person = sheets[prior]
                person.bodyIdentity = UUID()
                person.lastBodyEvidence = change.reason
                person.notes = ""
                person.appearanceTokens = ""
                person.outfitTokens = ""
                person.outfitConfirmedTurn = nil
                person.weaponAndPropsTokens = ""
                for field in appearanceFields {
                    person.dossier[field] = ""
                    person.dossier.setLocked(false, for: field)
                }
                person.dossier.remember(turn: turn, origin: change.origin, changes: ["更换了身体"],
                                        reason: change.reason)
                sheets[prior] = person
                changedBodies[id] = change.paragraph
            }
            let action = StoryPersonEvent(personID: id, name: change.name, turn: turn, fields: fields, origin: change.origin,
                                          evidence: change.reason, allowCreation: before == nil, newIdentity: newIdentity,
                                          relationTarget: change.relationTarget, relation: settings.people ? change.relation : [:])
            StoryPeople.apply(action, to: &sheets)
            guard let index = StoryPeople.uniqueIndex(id: id, name: change.name, in: sheets) else { continue }
            var current = sheets[index]
            if before == nil { current.firstSeenOffset = firstMention([current.name] + current.aliases, in: prose) }
            if let identityKey { current.sceneIdentityKey = identityKey }
            if settings.visualContinuity {
                current.appearanceTokens = StoryAppearance.updating(current.appearanceTokens, with: change.appearance, dossier: current.dossier)
                if !change.outfit.isEmpty {
                    current.outfitTokens = change.outfit
                    current.outfitConfirmedTurn = turn
                }
                if !change.props.isEmpty { current.weaponAndPropsTokens = change.props }
            }
            guard current != before else { continue }
            current.effectiveTurnIndex = turn
            current.automaticTurn = turn
            sheets[index] = current
            result.ids.insert(id)
            for other in current.dossier.relations.keys where !original.contains(where: { $0.id == other }) {
                if let relative = sheets.firstIndex(where: { $0.id == other && $0.dossier.isKnown }) {
                    sheets[relative].effectiveTurnIndex = turn
                    sheets[relative].automaticTurn = turn
                    result.ids.insert(other)
                }
            }
            let appearanceChanged = before?.appearanceTokens != current.appearanceTokens || appearanceFields.contains {
                before?.dossier[$0] != current.dossier[$0]
            }
            if appearanceChanged || before?.outfitTokens != current.outfitTokens ||
                before?.weaponAndPropsTokens != current.weaponAndPropsTokens || bodyChanged {
                if !result.looks.contains(where: { $0.id == id }) {
                    result.looks.append(StoryShotLook(before, id: id, paragraph: -1))
                }
                result.looks.append(StoryShotLook(current, id: id, paragraph: change.paragraph))
            }
            // A new encounter or genuine first completion can arm the first portrait. No periodic
            // reclassification, historic cast scan, status-only change or existing photo ever does.
            if current.canStartFirstPortrait, before == nil || (appearanceChanged
                && before?.hasPortraitBasics() == false && current.hasPortraitBasics()) {
                result.portraitIDs.insert(id)
            }
        }
        if !result.ids.isEmpty {
            let current = Dictionary(sheets.filter { result.ids.contains($0.id) }.map { ($0.id, $0) },
                                     uniquingKeysWith: { first, _ in first })
            let old = Set(original.map(\.id))
            result.sheets = original.map { current[$0.id] ?? $0 }
            result.sheets += sheets.filter { !old.contains($0.id) && result.ids.contains($0.id) }
        }
        return result
    }
}

/// Verify which saved prompt owns a moment. A legacy gallery item might only know a segment
/// and slot. Its prompt can be identical to a preceding frame on the other side of a body change.
struct StoryShotOrder: Codable, Equatable, Sendable {
    private var prompts: [String] = []
    private var slots: [String: Int] = [:]

    init(text: String, segments: [StoryImageSegment]) {
        for case .imagePrompt(let value) in segments { prompts.append(StoryIllustrationSource.digest(value)) }
        // A unique prompt needs no segment table and permits a display regex to move its card.
        guard Set(prompts).count != prompts.count else { return }
        var raw = [String]()
        var candidates = [String: Int]()
        for (index, segment) in StoryFrontendBlockParser.split(text).enumerated() {
            let prose: String
            let html: Bool
            switch segment {
            case .prose(let value), .comment(let value), .details(_, let value):
                prose = value
                html = false
            case .inlineHTML(_, let fallback):
                prose = fallback
                html = true
            case .html(let value):
                prose = value
                html = true
            }
            var localIndex = 0
            let pieces = StoryImageTagParser.split(prose.trimmingCharacters(in: .whitespacesAndNewlines))
            for (position, part) in pieces.enumerated() {
                guard case .imagePrompt(let value) = part else { continue }
                let slot = html ? "\(index)-html-\(index)-\(localIndex)" : "\(index)-text-\(position)"
                candidates[slot] = raw.count
                // Earlier HTML cards inherited the default segment (zero).
                // Their inner segment and local ordinal were already unique.
                if html { candidates["0-html-\(index)-\(localIndex)"] = raw.count }
                raw.append(StoryIllustrationSource.digest(value))
                localIndex += 1
            }
        }
        if raw == prompts { slots = candidates }
    }

    func ordinal(proposed: Int?, slot: String?, original: String?) -> Int? {
        guard let original else { return proposed }
        let digest = StoryIllustrationSource.digest(original)
        if let slot, let index = slots[slot], prompts.indices.contains(index), prompts[index] == digest { return index }
        if let proposed, prompts.indices.contains(proposed), prompts[proposed] == digest { return proposed }
        guard let only = prompts.firstIndex(of: digest), only == prompts.lastIndex(of: digest) else { return nil }
        return only
    }
}

public enum StorySceneContinuity {
    private struct Shot {
        let frame: StoryWorldFrame
        let paragraph: Int
    }

    private static func resolve(sessionID: UUID, source: StoryIllustrationSource, imageIndex: Int?, offset: Int,
                                slot: String? = nil, original: String? = nil, defaults: UserDefaults, root: URL?) -> Shot? {
        guard let frame = StoryWorldJournal.latest(sessionID, through: source.sequence, defaults: defaults, root: root),
              let index = StoryWorldJournal.index(source, frame: frame, sessionID: sessionID, root: root)
        else { return nil }
        let ordinal: Int?
        if let order = index.order {
            ordinal = order.ordinal(proposed: imageIndex, slot: slot, original: original)
        } else {
            ordinal = imageIndex ?? (index.positions.count == 1 ? 0 : nil)
        }
        guard let ordinal, index.positions.indices.contains(ordinal) else { return nil }
        let position = index.positions[ordinal]
        guard position >= 0 || position == -2 else { return nil }
        let base = position == -2 ? -1 : position
        let shifted = base.addingReportingOverflow(offset)
        guard !shifted.overflow, shifted.partialValue < frame.stage.paragraphs.count,
              shifted.partialValue >= 0 || (base == -1 && offset == 0) else { return nil }
        return Shot(frame: frame, paragraph: shifted.partialValue)
    }

    /// Resolve the entire chooser once. Switching between adjacent beats then needs no further disk reads.
    public static func moments(sessionID: UUID, source: StoryIllustrationSource, imageIndex: Int?,
                               slot: String? = nil, original: String? = nil, defaults: UserDefaults = .standard, root: URL? = nil) -> (index: Int, paragraphs: [String])? {
        guard let shot = resolve(sessionID: sessionID, source: source, imageIndex: imageIndex, offset: 0,
                                 slot: slot, original: original, defaults: defaults, root: root),
              !shot.frame.stage.paragraphs.isEmpty else { return nil }
        return (shot.paragraph, shot.frame.stage.paragraphs)
    }

    public static func moment(sessionID: UUID, source: StoryIllustrationSource, imageIndex: Int, offset: Int,
                              defaults: UserDefaults = .standard, root: URL? = nil) -> String? {
        guard let shot = resolve(sessionID: sessionID, source: source, imageIndex: imageIndex, offset: offset,
                                 defaults: defaults, root: root),
              shot.frame.stage.paragraphs.indices.contains(shot.paragraph) else { return nil }
        return shot.frame.stage.paragraphs[shot.paragraph]
    }

    public static func shot(sessionID: UUID, source: StoryIllustrationSource, imageIndex: Int?, prompt: String,
                            slot: String? = nil, original: String? = nil,
                            offset: Int = 0, directShot: Bool = false, defaults: UserDefaults = .standard, root: URL? = nil)
        -> (sheets: [StoryCharacterVisualSheet], context: String) {
        var sheets = StoryCharacterVisualStore.snapshot(sessionID: sessionID, through: source.sequence, defaults: defaults)
            .filter { $0.dossier.isKnown }
        let liveByID = Dictionary(
            StoryCharacterVisualStore.load(sessionID: sessionID, defaults: defaults)
                .filter { $0.dossier.isKnown }
                .map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        // Backfill a later-generated portrait onto an earlier turn's sheet only when
        // the earlier snapshot had no portrait yet and the body identity still matches.
        for index in sheets.indices where sheets[index].portraitDisplayPath == nil {
            if let live = liveByID[sheets[index].id],
               live.bodyIdentity == sheets[index].bodyIdentity,
               live.portraitDisplayPath != nil {
                sheets[index].portrait = live.portrait
                sheets[index].referenceImagePath = live.referenceImagePath
                sheets[index].lastPortraitFingerprint = live.lastPortraitFingerprint
            }
        }
        // End-of-turn automation may have seen a transformation after this image.
        // Without a matching beat, keep the preceding appearance and never borrow
        // a face from the wrong body. Player-authored profiles remain available.
        func beforeAutomaticChanges(_ items: [StoryCharacterVisualSheet]) -> [StoryCharacterVisualSheet] {
            guard directShot, source.sequence > 0, items.contains(where: { $0.automaticTurn == source.sequence }) else { return items }
            let earlier = StoryCharacterVisualStore.snapshot(sessionID: sessionID, through: source.sequence - 1, defaults: defaults)
            let previous = Dictionary(earlier.filter { $0.dossier.isKnown }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            return items.compactMap { person in
                guard person.automaticTurn == source.sequence else { return person }
                guard let old = previous[person.id], old.bodyIdentity == person.bodyIdentity else { return nil }
                return old
            }
        }
        let settings = StoryWorldSettings.load(defaults: defaults)
        guard settings.enabled, settings.visualContinuity else { return (beforeAutomaticChanges(sheets), "") }
        guard let shot = resolve(sessionID: sessionID, source: source, imageIndex: imageIndex, offset: offset,
                                 slot: slot, original: original, defaults: defaults, root: root) else {
            if let frame = StoryWorldJournal.latest(sessionID, through: source.sequence, defaults: defaults, root: root),
               frame.cursor.turn == source.sequence, frame.source != nil {
                return ([], "")
            }
            return (beforeAutomaticChanges(sheets), "")
        }
        let frame = shot.frame
        if let playerID = frame.playerID { sheets.removeAll { $0.isProtagonist && $0.id != playerID } }
        let final = shot.paragraph == max(0,frame.stage.paragraphs.count - 1)
        let current = Dictionary(sheets.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let changes = Dictionary(grouping: frame.looks, by: \.id)
        sheets.removeAll { changes[$0.id] != nil }
        if !final { sheets = beforeAutomaticChanges(sheets) }
        for (id, versions) in changes {
            guard current[id] != nil, let look = versions.last(where: { $0.paragraph <= shot.paragraph }), var actor = look.sheet else { continue }
            // Allow a photo accepted after the prose was saved, only on the matching body.
            if let live = current[id], live.bodyIdentity == actor.bodyIdentity {
                actor.referenceImagePath = live.portraitDisplayPath
                actor.portrait.acceptedBodyID = actor.bodyIdentity
                if final { actor = live }
            }
            sheets.append(actor)
        }
        for i in sheets.indices where sheets[i].outfitConfirmedTurn != source.sequence { sheets[i].outfitConfirmedTurn = nil }
        let afterJump = frame.stage.jumps.first.map { shot.paragraph >= $0 } ?? false
        // A jump is not proof that a later summary already applied at this beat.
        if directShot, afterJump, !final { return (sheets, "") }
        let established = final || afterJump
        let time = established ? frame.state.time : frame.priorTime
        let location = established ? frame.state.location : frame.priorLocation
        let weather = established ? frame.state.weather : frame.priorWeather
        let items = established ? frame.state.props : frame.priorProps
        var cues = [time, location, weather, items.joined(separator: "、")].filter { !$0.isEmpty }
        if directShot { return (sheets, cues.joined(separator: "\n")) }
        if final, !frame.stage.closing.isEmpty { cues.append(frame.stage.closing) }
        let matched = StoryCharacterVisualStore.matchedSheets(for: prompt, in: sheets)
        let cinema = StoryCinemaSettings.load(defaults: defaults)
        for person in matched where cinema[.performance].enabled && cinema[.identity].enabled {
            let performance = person.dossier.describe([.mood, .action])
            if !performance.isEmpty { cues.append(person.name + " · " + performance) }
        }
        return (sheets, cues.joined(separator: "\n"))
    }
}
