import Foundation

/// The story revision guards turn edits, but people and scene facts can
/// change independently while another part of the same request is saved.
struct StoryStageBaseline: Sendable {
    let sessionID: UUID
    let sequence: Int
    let facts: [StoryContinuityFact]
    let anchor: StoryStateAnchor
    let sheets: [StoryCharacterVisualSheet]
    private let player: UUID
    private let projected: [StoryCharacterVisualSheet]

    init(owner: StorySession, sequence: Int, defaults: UserDefaults) {
        sessionID = owner.id
        self.sequence = sequence
        facts = StoryContinuityLedgerStore.load(sessionID: owner.id, defaults: defaults)
        anchor = StoryContinuityLedgerStore.loadStateAnchor(sessionID: owner.id, defaults: defaults)
        let saved = StoryCharacterVisualStore.load(sessionID: owner.id, defaults: defaults)
        sheets = saved
        player = StoryPeople.playerID(in: owner, sheets: saved)
        projected = StoryPeople.project(session: owner, sheets: saved)
    }

    func relevant(to text: String) -> [StoryCharacterVisualSheet] {
        StoryPeople.relevant(projected, present: [], context: text).filter { $0.effectiveTurnIndex <= sequence }
    }

    func remaining(_ proposed: StoryContinuityLedgerDelta, defaults: UserDefaults) -> StoryContinuityLedgerDelta? {
        var delta = proposed
        if !delta.facts.isEmpty {
            let now = StoryContinuityLedgerStore.load(sessionID: sessionID, defaults: defaults)
            if now != facts {
                delta.facts.removeAll { item in
                    func matches(_ fact: StoryContinuityFact) -> Bool {
                        fact.kind == item.kind && fact.subject.caseInsensitiveCompare(item.subject) == .orderedSame
                    }
                    return facts.filter(matches) != now.filter(matches)
                }
            }
        }
        let latest = StoryContinuityLedgerStore.loadStateAnchor(sessionID: sessionID, defaults: defaults)
        if latest.currentTime != anchor.currentTime { delta.currentTime = nil }
        if latest.currentLocation != anchor.currentLocation { delta.currentLocation = nil }
        if latest.presentCharacters != anchor.presentCharacters { delta.presentCharacters = nil }
        if latest.keyItems != anchor.keyItems { delta.keyItems = nil }
        if delta.facts.isEmpty, delta.currentTime == nil, delta.currentLocation == nil,
           delta.presentCharacters == nil, delta.keyItems == nil { return nil }
        return delta
    }

    typealias Update = StoryCharacterVisualStore.PreparedUpdate

    func remaining(_ updates: [Update], defaults: UserDefaults) -> [Update] {
        let now = StoryCharacterVisualStore.load(sessionID: sessionID, defaults: defaults)
        // Index the requested names once per roster. Hidden and ambiguous
        // matches still occupy their spelling, so neither can be mistaken for
        // an unused name and inserted as an unrelated new character.
        let names = Set(updates.map { StoryPeople.key($0.value.name) })
        func index(_ roster: [StoryCharacterVisualSheet]) -> [String:[Int]] {
            var matches: [String:[Int]] = [:]
            for i in roster.indices {
                for raw in [roster[i].name] + roster[i].aliases {
                    let key = StoryPeople.key(raw)
                    if names.contains(key), matches[key]?.last != i { matches[key, default: []].append(i) }
                }
            }
            return matches
        }
        let roster = index(projected)
        let old = index(sheets)
        let live = now == sheets ? old : index(now)
        let ids = Set(now.map(\.id))
        return updates.compactMap { proposed in
            let key = StoryPeople.key(proposed.value.name)
            guard (roster[key]?.count ?? 0) <= 1, (old[key]?.count ?? 0) <= 1,
                  (live[key]?.count ?? 0) <= 1 else { return nil }
            let card = (roster[key]?.first).map { projected[$0] }
            let original = (old[key]?.first).map { sheets[$0] }
            let saved = (live[key]?.first).map { now[$0] }
            guard original?.dossier.isKnown != false, saved?.dossier.isKnown != false else { return nil }
            if let card, let original, card.id != original.id { return nil }
            guard let prior = original ?? card else {
                // New people can be suggested. The model cannot create a
                // second player or infer the identity of a late arrival.
                guard saved == nil, proposed.value.isProtagonist != true else { return nil }
                return proposed
            }
            let inserting = saved == nil
            if inserting {
                guard original == nil, !ids.contains(prior.id) else { return nil }
            }
            // A previously virtual card may have been saved by people
            // assistance. Match its original projected identity, never a
            // different new character who happens to use the same name.
            let current = saved ?? prior
            guard prior.id == current.id, prior.name == current.name,
                  prior.bodyIdentity == current.bodyIdentity, prior.isProtagonist == current.isProtagonist,
                  !current.isProtagonist || current.id == player,
                  current.effectiveTurnIndex <= sequence else { return nil }
            let value = proposed.value
            func unchanged(_ field: StoryPersonField) -> Bool {
                prior.dossier.fact(field) == current.dossier.fact(field)
                    && prior.dossier.isLocked(field) == current.dossier.isLocked(field)
            }
            let fields = value.fields.filter { key, _ in StoryPersonField(rawValue: key).map(unchanged) == true }
            let identity: [StoryPersonField] = [.gender, .age, .species, .apparentAge, .hairColor, .eyeColor, .face,
                                                .skin, .body, .marks, .hairstyle, .accessories]
            let sameFace = prior.appearanceTokens == current.appearanceTokens && identity.allSatisfy(unchanged)
            let sameOutfit = prior.outfitTokens == current.outfitTokens && prior.outfitConfirmedTurn == current.outfitConfirmedTurn
            let sameBond = prior.favorabilityTier == current.favorabilityTier &&
                prior.favorabilityImpression == current.favorabilityImpression &&
                prior.favorabilityReason == current.favorabilityReason &&
                prior.favorabilityUpdatedAtTurn == current.favorabilityUpdatedAtTurn
            let accepted = StoryCharacterVisualUpdate(
                name: current.name, aliases: prior.aliases == current.aliases ? value.aliases : [],
                isProtagonist: current.isProtagonist, appearance: sameFace ? value.appearance : nil,
                fields: fields, outfit: sameOutfit ? value.outfit : nil,
                weapon: prior.weaponAndPropsTokens == current.weaponAndPropsTokens ? value.weapon : nil,
                changeReason: value.changeReason, roleTag: prior.roleTag == current.roleTag ? value.roleTag : nil,
                notes: prior.notes == current.notes ? value.notes : nil, favorabilityTier: sameBond ? value.favorabilityTier : nil,
                favorabilityImpression: sameBond ? value.favorabilityImpression : nil,
                favorabilityReason: sameBond ? value.favorabilityReason : nil)
            guard Self.hasUpdate(accepted) else { return nil }
            // Only a projected person may materialize in a frame where its
            // sheet does not yet exist. Never recreate a deleted saved sheet.
            var pinned = inserting ? Update(accepted, insertionID: current.id) : Update(accepted)
            pinned.requiredID = current.id
            if inserting { pinned.personaOwnerID = current.personaOwnerID }
            return pinned
        }
    }

    static func hasUpdate(_ value: StoryCharacterVisualUpdate) -> Bool {
        let changed = [value.appearance, value.outfit, value.weapon].contains {
            !($0?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
        return changed || !value.fields.isEmpty || value.roleTag != nil || value.notes != nil
            || value.favorabilityTier != nil || value.favorabilityImpression != nil
    }
}
