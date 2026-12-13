import Foundation

/// A fork restores identities and story knowledge at its chosen point. Script
/// execution, model selection and book visibility are current player choices.
enum StoryBranchAccess {
    static func restoring(_ recorded: String?, current: String?, standalone: Bool) throws -> String? {
        if let current, let recorded, current.utf8.elementsEqual(recorded.utf8) { return recorded }
        let decoder = JSONDecoder()
        let live = try current.map { try decoder.decode(StoryCharacterProfile.self, from: Data($0.utf8)) }
        let pure = live?.pureTavernPreference ?? standalone
        guard recorded != nil || pure != standalone else { return nil }
        let saved = try recorded.map { try decoder.decode(StoryCharacterProfile.self, from: Data($0.utf8)) }
        let result = restoring(saved ?? .init(), current: live, defaultPureTavern: standalone)
        if result == saved { return recorded }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: try encoder.encode(result), as: UTF8.self)
    }

    static func restoring(_ recorded: StoryCharacterProfile, current: StoryCharacterProfile?,
                          defaultPureTavern: Bool? = nil) -> StoryCharacterProfile {
        var result = recorded
        let preference = current?.pureTavernPreference ?? defaultPureTavern
        if result.cast == nil, let preference {
            result.legacyPureTavern = preference == defaultPureTavern ? nil : preference
        }
        if var cast = recorded.cast {
            if let preference { cast.isPureTavern = preference }
            for index in cast.members.indices {
                let saved = cast.members[index]
                let member = current?.cast?.members.first {
                    $0.id == saved.id && $0.card.sourceID == saved.card.sourceID
                }
                var restored = saved
                restored.card = reconcile(saved.card, live: member?.card)
                restored.modelProfileID = member?.modelProfileID
                restored.speechVoiceID = member?.speechVoiceID
                restored.includeWorldBook = member?.includeWorldBook ?? false
                cast.members[index] = restored
            }
            result.cast = cast
        } else if let saved = recorded.tavernCard {
            let active = current?.cast == nil ? current?.tavernCard : nil
            let sameCard = saved.sourceID == active?.sourceID && (saved.sourceID != nil || saved.name == active?.name)
            result.tavernCard = reconcile(saved, live: sameCard ? active : nil)
        }
        return result
    }

    private static func reconcile(_ saved: StoryCardFields, live: StoryCardFields?) -> StoryCardFields {
        var result = saved
        guard let live, StoryCardFields.sameHelperScripts(saved.helperScripts, live.helperScripts) else {
            result.helperScriptsAllowed = nil
            return result
        }
        result.helperScriptsAllowed = live.helperScriptsAllowed
        result.mutedScriptIDs = live.mutedScriptIDs
        return result
    }
}
