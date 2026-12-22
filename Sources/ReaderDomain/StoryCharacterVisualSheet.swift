import CryptoKit
import Foundation

// MARK: - World Visual Anchor (世界观生图视觉锚点)

public struct StoryWorldVisualProfile: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var genreOverride: StoryWorldGenre?
    public var customWorldTokens: String

    public init(
        enabled: Bool = true,
        genreOverride: StoryWorldGenre? = nil,
        customWorldTokens: String = ""
    ) {
        self.enabled = enabled
        self.genreOverride = genreOverride
        self.customWorldTokens = customWorldTokens
    }
}

public enum StoryWorldVisualStore {
    private static let keyPrefix = "story.worldVisual.v1."
    private static let lock = NSLock()

    private static func storageKey(for sessionID: UUID) -> String {
        keyPrefix + sessionID.uuidString
    }

    public static func load(sessionID: UUID, defaults: UserDefaults = .standard) -> StoryWorldVisualProfile {
        guard let data = defaults.data(forKey: storageKey(for: sessionID)),
              let decoded = try? JSONDecoder().decode(StoryWorldVisualProfile.self, from: data) else {
            return StoryWorldVisualProfile()
        }
        return decoded
    }

    public static func save(_ profile: StoryWorldVisualProfile, sessionID: UUID, defaults: UserDefaults = .standard) {
        lock.withLock {
            if let data = try? JSONEncoder().encode(profile) {
                defaults.set(data, forKey: storageKey(for: sessionID))
            }
        }
    }

    public static func clear(sessionID: UUID, defaults: UserDefaults = .standard) {
        lock.withLock {
            defaults.removeObject(forKey: storageKey(for: sessionID))
        }
    }

    public static func effectiveGenre(
        sessionGenre: StoryWorldGenre,
        profile: StoryWorldVisualProfile?
    ) -> StoryWorldGenre {
        if let override = profile?.genreOverride {
            return override
        }
        return sessionGenre
    }

    public static func resolvedAnchorTokens(
        sessionGenre: StoryWorldGenre,
        profile: StoryWorldVisualProfile?,
        language: StoryIllustrationPromptLanguage = .english
    ) -> String {
        if profile?.enabled == false { return "" }
        let genre = effectiveGenre(sessionGenre: sessionGenre, profile: profile)
        let base = genre.imageWorldAnchorTokens(for: language).trimmingCharacters(in: .whitespacesAndNewlines)
        let custom = profile?.customWorldTokens.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let separator = language == .chinese ? "，" : ", "
        switch (base.isEmpty, custom.isEmpty) {
        case (true, true): return ""
        case (false, true): return base
        case (true, false): return custom
        case (false, false):
            if base.range(of: custom, options: .caseInsensitive) != nil { return base }
            return "\(base)\(separator)\(custom)"
        }
    }

    public static func applyWorldAnchor(
        to basePrompt: String,
        genre: StoryWorldGenre,
        profile: StoryWorldVisualProfile? = nil,
        language: StoryIllustrationPromptLanguage = .english
    ) -> (prompt: String, appliedLabel: String?) {
        let trimmed = basePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = resolvedAnchorTokens(sessionGenre: genre, profile: profile, language: language)
        guard !tokens.isEmpty else { return (trimmed, nil) }
        let effective = effectiveGenre(sessionGenre: genre, profile: profile)
        let label = effective != .general ? effective.rawValue : "自定义世界观"
        if trimmed.range(of: tokens, options: .caseInsensitive) != nil {
            return (trimmed, label)
        }
        let separator = language == .chinese ? "。" : ", "
        let finalPrompt = trimmed.isEmpty ? tokens : "\(trimmed)\(separator)\(tokens)"
        return (finalPrompt, label)
    }
}

// MARK: - Adaptive Layered Character Visual Sheet (辨识核锁定 + 剧情动态演化)

public enum StoryFavorabilityTier: String, Codable, CaseIterable, Sendable {
    case hostile, wary, stranger, friendly, trusted, intimate

    public var displayTitle: String {
        switch self {
        case .hostile: "敌对"
        case .wary: "戒备"
        case .stranger: "陌生"
        case .friendly: "友善"
        case .trusted: "信任"
        case .intimate: "亲密"
        }
    }
    public var promptDescription: String {
        switch self {
        case .hostile: "主动抵触对方"
        case .wary: "保持距离，谨慎回应"
        case .stranger: "尚未建立交情"
        case .friendly: "愿意交谈并提供小小的帮助"
        case .trusted: "愿意托付要事"
        case .intimate: "彼此亲近，关切对方安危"
        }
    }
}

public struct StoryFavorabilityShiftSignal: Codable, Equatable, Sendable {
    public let characterName: String
    public let previousTier: StoryFavorabilityTier, currentTier: StoryFavorabilityTier
    public let reason: String, impression: String, turnIndex: Int
}

public struct StoryCharacterVisualSheet: Identifiable, Codable, Equatable, Sendable {
    public enum WeaponCarryMode: String, Codable, CaseIterable, Equatable, Sendable {
        /// Automatically carries default weapon in combat/neutral scenes, yields in unarmed casual scenes or when holding another weapon.
        case contextual
        /// Always includes weapon/props (ideal for worn talismans, pendants, or inseparable gear).
        case always
        /// Only expands weapon visual details when the prompt explicitly mentions the weapon or prop.
        case manualOnly

        public var displayTitle: String {
            switch self {
            case .contextual: return "随剧情场景（推荐）"
            case .always: return "始终携带"
            case .manualOnly: return "仅画面明提时"
            }
        }
    }

    public let id: UUID
    public var name: String
    public var aliases: [String]
    public var isProtagonist: Bool
    /// A custom persona remains distinct even after it leaves the branch's roster.
    var personaOwnerID: UUID?
    public var dossier = StoryPersonDossier()
    public var portrait = StoryPortraitState()
    /// A new value is reserved for an explicit replacement of the whole body.
    /// An outfit, age, hair colour or other change never rotates this identity.
    public var bodyIdentity: UUID?
    var lastBodyEvidence: String?
    var sceneIdentityKey: String?
    /// Only the first public title of a story-discovered person. A verified
    /// name reveal keeps it as an alias. A manual rename clears the link.
    public internal(set) var firstPublicTitle: String?
    /// Byte position in the original public scene, independent of the card display order.
    public internal(set) var firstSeenOffset: Int?
    /// Core recognizable identity (ethnicity/face/hair/eyes/permanent marks). Always kept consistent across scenes.
    public var appearanceTokens: String
    /// Current standing outfit; yields automatically when the scene prompt explicitly describes a different outfit or damage.
    public var outfitTokens: String
    var outfitConfirmedTurn: Int?
    /// Current signature weapon/artifact/props; controlled by `weaponCarryMode`.
    public var weaponAndPropsTokens: String
    public var allowSceneOutfitOverride: Bool
    public var weaponCarryMode: WeaponCarryMode
    public var lastChangeNote: String
    public var locked: Bool
    public var appearanceAnchor: String {
        get { appearanceTokens }
        set { appearanceTokens = newValue }
    }
    public var lastPortraitFingerprint: String?
    public var referenceImagePath: String?
    public var roleTag: String, notes: String
    public var favorabilityTier: StoryFavorabilityTier
    public var favorabilityImpression: String, favorabilityReason: String
    public var favorabilityUpdatedAtTurn: Int, effectiveTurnIndex: Int
    var automaticTurn: Int?

    public init(
        id: UUID = UUID(),
        name: String,
        aliases: [String] = [],
        isProtagonist: Bool = false,
        appearanceTokens: String = "",
        outfitTokens: String = "",
        weaponAndPropsTokens: String = "",
        allowSceneOutfitOverride: Bool = true,
        weaponCarryMode: WeaponCarryMode = .contextual,
        lastChangeNote: String = "",
        locked: Bool = true, appearanceAnchor: String? = nil, referenceImagePath: String? = nil,
        roleTag: String = "", notes: String = "", favorabilityTier: StoryFavorabilityTier = .stranger,
        favorabilityImpression: String = "", favorabilityReason: String = "", favorabilityUpdatedAtTurn: Int = 0, effectiveTurnIndex: Int = 0
    ) {
        self.id = id
        self.name = name
        self.aliases = aliases
        self.isProtagonist = isProtagonist
        self.appearanceTokens = appearanceAnchor ?? appearanceTokens
        self.referenceImagePath = referenceImagePath
        self.roleTag = roleTag
        self.notes = notes
        self.favorabilityTier = favorabilityTier
        self.favorabilityImpression = favorabilityImpression
        self.favorabilityReason = favorabilityReason
        self.favorabilityUpdatedAtTurn = favorabilityUpdatedAtTurn
        self.effectiveTurnIndex = effectiveTurnIndex
        self.outfitTokens = outfitTokens
        self.weaponAndPropsTokens = weaponAndPropsTokens
        self.allowSceneOutfitOverride = allowSceneOutfitOverride
        self.weaponCarryMode = weaponCarryMode
        self.lastChangeNote = lastChangeNote
        self.locked = locked
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decode(String.self, forKey: .name)
        aliases = try c.decodeIfPresent([String].self, forKey: .aliases) ?? []
        isProtagonist = try c.decodeIfPresent(Bool.self, forKey: .isProtagonist) ?? false
        personaOwnerID = try c.decodeIfPresent(UUID.self, forKey: .personaOwnerID)
        appearanceTokens = try c.decodeIfPresent(String.self, forKey: .appearanceTokens) ?? ""
        outfitTokens = try c.decodeIfPresent(String.self, forKey: .outfitTokens) ?? ""
        outfitConfirmedTurn = try c.decodeIfPresent(Int.self, forKey: .outfitConfirmedTurn)
        weaponAndPropsTokens = try c.decodeIfPresent(String.self, forKey: .weaponAndPropsTokens) ?? ""
        allowSceneOutfitOverride = try c.decodeIfPresent(Bool.self, forKey: .allowSceneOutfitOverride) ?? true
        weaponCarryMode = try c.decodeIfPresent(WeaponCarryMode.self, forKey: .weaponCarryMode) ?? .contextual
        lastChangeNote = try c.decodeIfPresent(String.self, forKey: .lastChangeNote) ?? ""
        locked = try c.decodeIfPresent(Bool.self, forKey: .locked) ?? true
        lastPortraitFingerprint = try c.decodeIfPresent(String.self, forKey: .lastPortraitFingerprint)
        referenceImagePath = try c.decodeIfPresent(String.self, forKey: .referenceImagePath)
        roleTag = try c.decodeIfPresent(String.self, forKey: .roleTag) ?? ""
        notes = try c.decodeIfPresent(String.self, forKey: .notes) ?? ""
        favorabilityTier = try c.decodeIfPresent(StoryFavorabilityTier.self, forKey: .favorabilityTier) ?? .stranger
        favorabilityImpression = try c.decodeIfPresent(String.self, forKey: .favorabilityImpression) ?? ""
        favorabilityReason = try c.decodeIfPresent(String.self, forKey: .favorabilityReason) ?? ""
        favorabilityUpdatedAtTurn = try c.decodeIfPresent(Int.self, forKey: .favorabilityUpdatedAtTurn) ?? 0
        effectiveTurnIndex = try c.decodeIfPresent(Int.self, forKey: .effectiveTurnIndex) ?? 0
        automaticTurn = try c.decodeIfPresent(Int.self, forKey: .automaticTurn)
        dossier = try c.decodeIfPresent(StoryPersonDossier.self, forKey: .dossier) ?? StoryPersonDossier()
        portrait = try c.decodeIfPresent(StoryPortraitState.self, forKey: .portrait) ?? StoryPortraitState()
        bodyIdentity = try c.decodeIfPresent(UUID.self, forKey: .bodyIdentity)
        lastBodyEvidence = try c.decodeIfPresent(String.self, forKey: .lastBodyEvidence)
        sceneIdentityKey = try c.decodeIfPresent(String.self, forKey: .sceneIdentityKey)
        firstPublicTitle = try c.decodeIfPresent(String.self, forKey: .firstPublicTitle)
        firstSeenOffset = try c.decodeIfPresent(Int.self, forKey: .firstSeenOffset)
    }

    public func hasPortraitBasics(profile: StoryCharacterProfile? = nil) -> Bool {
        dossier.isKnown && missingPortraitDetails(profile: profile).isEmpty
    }

    /// A race guard for work in progress, never an automatic redraw trigger.
    public func majorPortraitFingerprint(profile: StoryCharacterProfile? = nil, stylePreset: StoryImageStylePreset? = nil) -> String {
        let identity = portraitIdentity(profile: profile)
        let subject = firstPublicTitle.flatMap { $0 == name || aliases.contains($0) ? $0 : nil } ?? name
        var fields = [subject, identity.gender, identity.age, identity.species, dossier.apparentAge,
                      identity.appearance, outfitTokens, weaponAndPropsTokens, roleTag,
                      bodyIdentity?.uuidString ?? "original", stylePreset?.id ?? "default", stylePreset?.promptTokens ?? ""]
        if let profile = portraitProfile(profile) {
            fields += [profile.identity, profile.personality, profile.appearanceNote]
            fields += profile.traits.sorted { $0.key < $1.key }.map(\.value)
        }
        var hash = SHA256()
        for field in fields {
            let text = field.trimmingCharacters(in: .whitespacesAndNewlines)
            hash.update(data: Data("\(text.utf8.count):".utf8)); hash.update(data: Data(text.utf8))
        }
        return Data(hash.finalize()).base64EncodedString()
    }

    public var combinedDescriptor: String {
        [appearanceTokens, outfitTokens, weaponAndPropsTokens]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    fileprivate var matchTerms: [String] {
        ([name] + aliases)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }
}

public struct StoryCharacterVisualUpdate: Equatable, Sendable {
    public let name: String
    public let aliases: [String]
    public let isProtagonist: Bool?
    public let appearance: String?
    public let fields: [String: String]
    public let outfit: String?
    public let weapon: String?
    public let changeReason: String?
    public let roleTag: String?, notes: String?, favorabilityTier: StoryFavorabilityTier?
    public let favorabilityImpression: String?, favorabilityReason: String?, effectiveTurnIndex: Int?

    public init(
        name: String,
        aliases: [String] = [],
        isProtagonist: Bool? = nil,
        appearance: String? = nil,
        fields: [String: String] = [:],
        outfit: String? = nil,
        weapon: String? = nil,
        changeReason: String? = nil, roleTag: String? = nil, notes: String? = nil, favorabilityTier: StoryFavorabilityTier? = nil,
        favorabilityImpression: String? = nil, favorabilityReason: String? = nil, effectiveTurnIndex: Int? = nil
    ) {
        self.name = name
        self.aliases = aliases
        self.isProtagonist = isProtagonist
        self.appearance = appearance
        self.fields = fields
        self.outfit = outfit
        self.weapon = weapon
        self.changeReason = changeReason
        self.roleTag = roleTag
        self.notes = notes
        self.favorabilityTier = favorabilityTier
        self.favorabilityImpression = favorabilityImpression
        self.favorabilityReason = favorabilityReason
        self.effectiveTurnIndex = effectiveTurnIndex
    }
}

public struct StoryVisualConsistencyResult: Equatable, Sendable {
    public let prompt: String
    public let appliedNames: [String]
    /// Characters whose outfit and/or weapon dynamically yielded to plot-driven changes in the current scene prompt.
    public let sceneAdaptedNames: [String]

    public init(prompt: String, appliedNames: [String], sceneAdaptedNames: [String]) {
        self.prompt = prompt
        self.appliedNames = appliedNames
        self.sceneAdaptedNames = sceneAdaptedNames
    }
}

public enum StoryCharacterVisualStore {
    private static let keyPrefix = "story.characterVisuals.v1."
    private static let lock = NSLock()

    // All access to these reservations is confined to lock.withLock, including the eligibility check.
    private final class Reservations: @unchecked Sendable { var active: [PortraitKey: String] = [:] }
    struct PortraitKey: Hashable { let session: UUID, character: UUID }
    private static let reservations = Reservations()

    // Keep invalid reservations until their own defer releases them. A late finish
    // cannot recreate a cleared save or publish into a different timeline.
    static func invalidatePortraitsLocked(sessionID: UUID) {
        for key in reservations.active.keys where key.session == sessionID {
            reservations.active[key] = ""
        }
    }

    /// Turn history can restore the intent which preceded an HTTP submission. The fact
    /// of submission is branch-local and cannot be undone by moving the story clock.
    /// Persist only person IDs, never prompts, outcomes, or billing assumptions.
    private static func firstSubmissions(_ sessionID: UUID, _ defaults: UserDefaults) -> Set<String> {
        Set(defaults.stringArray(forKey: storageKey(for: sessionID) + ".firstSubmissions") ?? [])
    }

    private static func restoringPortraits(_ sheets: [StoryCharacterVisualSheet], sessionID: UUID,
                                          defaults: UserDefaults) -> [StoryCharacterVisualSheet] {
        let submissions = firstSubmissions(sessionID, defaults)
        var restored = sheets
        for i in restored.indices {
            let intent = restored[i].portrait.firstRequest
            guard intent == .pending || intent == nil else { continue }
            let inherited = intent == .pending && restored[i].portrait.pendingSessionID != sessionID
            if inherited || submissions.contains(restored[i].id.uuidString) {
                restored[i].portrait.firstRequest = .restored
                restored[i].portrait.pendingSessionID = nil
            }
        }
        return restored
    }

    /// Writes only explicitly introduced characters. Inspecting a library or upgrading an old
    /// save does not turn its entire cast into billable requests.
    @discardableResult
    public static func prepareFirstPortraits(sessionID: UUID, changedIDs: Set<UUID>, turn: Int,
                                            openingSession: StorySession? = nil, newProtagonistName: String? = nil,
                                            profile: StoryCharacterProfile? = nil, defaults: UserDefaults = .standard) throws -> Set<UUID> {
        guard !changedIDs.isEmpty || openingSession != nil, openingSession?.isPureTavern != true,
              profile?.pureTavernPreference != true,
              StoryImageRuntimeSettings.autoPortraitAllowed(sessionID: sessionID, defaults: defaults) else { return [] }
        guard openingSession == nil || openingSession?.id == sessionID else { throw StoryPortraitIssue.stale }
        return try lock.withLock {
            var list = try editableList(sessionID: sessionID, defaults: defaults)
            var targets = changedIDs
            var changed = false
            if let openingSession {
                let roster = StoryPeople.project(session: openingSession, sheets: list)
                var knownIDs = Set(list.map(\.id))
                for person in roster where person.isProtagonist || person.dossier.companionship == .travelling ||
                    person.dossier.presence == .present {
                    // Only the opening roster is seeded. No replacement of an existing player's
                    // draft, a hidden record, a changed body or an active portrait transaction.
                    targets.insert(person.id)
                    if knownIDs.insert(person.id).inserted {
                        if person.isProtagonist {
                            var player = StoryCharacterVisualSheet(id: person.id, name: person.name, isProtagonist: true, roleTag: "主角")
                            player.personaOwnerID = person.personaOwnerID
                            list.insert(player, at: 0)
                        } else { list.append(person) }
                        changed = true
                    } else if !person.isProtagonist, let index = list.firstIndex(where: { $0.id == person.id }),
                              list[index].bodyIdentity == nil, list[index].effectiveTurnIndex == 0,
                              list[index].portrait.firstRequest == nil, list[index].portraitDisplayPath == nil,
                              list[index].dossier != person.dossier {
                        list[index].dossier = person.dossier
                        changed = true
                    }
                }
            } else if targets.contains(sessionID), let name = newProtagonistName?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !name.isEmpty {
                let owner = StoryPeople.primaryOwnerID(sessionID: sessionID, name: name, profile: profile, sheets: list)
                if owner != sessionID {
                    targets.remove(sessionID)
                    targets.insert(owner)
                } else if !list.contains(where: { $0.id == owner }) {
                    list.insert(.init(id: owner, name: name, isProtagonist: true, roleTag: "主角"), at: 0)
                    changed = true
                }
            }
            let prior = firstSubmissions(sessionID, defaults)
            for i in list.indices where targets.contains(list[i].id) {
                if markFirstIntent(&list[i], sessionID: sessionID, turn: turn, prior: prior) { changed = true }
            }
            if changed {
                try Task.checkCancellation()
                StoryTurnHistory.save(list, key: storageKey(for: sessionID), turn: \.effectiveTurnIndex, defaults: defaults)
            }
            return targets
        }
    }

    private static func markFirstIntent(_ person: inout StoryCharacterVisualSheet, sessionID: UUID, turn: Int,
                                        prior: Set<String>) -> Bool {
        guard person.canStartFirstPortrait, person.portrait.firstRequest == nil else { return false }
        if prior.contains(person.id.uuidString) {
            person.portrait.firstRequest = .restored
        } else {
            person.portrait.firstRequest = .pending
            person.portrait.pendingSessionID = sessionID
        }
        person.effectiveTurnIndex = max(person.effectiveTurnIndex, turn)
        return true
    }

    /// Persist a projected opening character only after a deliberate action in the studio.
    /// The edit itself must never race a second, automatic generation.
    public static func prepareManualPortrait(_ sheet: StoryCharacterVisualSheet, sessionID: UUID, turn: Int,
                                             defaults: UserDefaults = .standard) throws -> StoryCharacterVisualSheet {
        try lock.withLock {
            try Task.checkCancellation()
            var list = try editableList(sessionID: sessionID, defaults: defaults)
            guard sheet.dossier.isKnown else { throw StoryPortraitIssue.notKnown }
            if let existing = list.first(where: { $0.id == sheet.id }) {
                guard existing.dossier.isKnown, sheet.bodyIdentity == existing.bodyIdentity,
                      sheet.portrait == existing.portrait, sheet.referenceImagePath == existing.referenceImagePath,
                      sheet.majorPortraitFingerprint() == existing.majorPortraitFingerprint() else { throw StoryPortraitIssue.stale }
                return existing
            }
            guard sheet.effectiveTurnIndex == 0, sheet.bodyIdentity == nil, sheet.portrait == StoryPortraitState(),
                  sheet.referenceImagePath == nil else { throw StoryPortraitIssue.stale }
            var person = sheet
            person.portrait.firstRequest = .manualOnly
            person.effectiveTurnIndex = max(0, turn)
            list.append(person)
            StoryTurnHistory.save(list, key: storageKey(for: sessionID), turn: \.effectiveTurnIndex, defaults: defaults)
            return person
        }
    }

    public static func portraitCandidates(sessionID: UUID, profile: StoryCharacterProfile?,
                                          stylePreset: StoryImageStylePreset?, pendingOnly: Bool = true,
                                          targetIDs: Set<UUID>? = nil,
                                          defaults: UserDefaults = .standard) -> [StoryCharacterVisualSheet] {
        lock.withLock {
            load(sessionID: sessionID, defaults: defaults).filter { sheet in
                if let targetIDs, !targetIDs.contains(sheet.id) { return false }
                let key = PortraitKey(session: sessionID, character: sheet.id)
                if let active = reservations.active[key] {
                    if !sheet.isActivePortraitOwner(profile: profile) ||
                        active != sheet.majorPortraitFingerprint(profile: profile, stylePreset: stylePreset) {
                        reservations.active[key] = ""
                    }
                    return false
                }
                return (!pendingOnly || (sheet.portrait.firstRequest == .pending && sheet.portrait.pendingSessionID == sessionID)) &&
                    sheet.canStartFirstPortrait && sheet.isActivePortraitOwner(profile: profile) && sheet.hasPortraitBasics(profile: profile)
            }
        }
    }

    /// Recheck under the same lock that starts the reservation or records submission.
    /// An edit can land just after the asynchronous owner check. Only a revised,
    /// still unsubmitted intent should tell the coordinator to pick up the new data.
    private static func validateFirstPortrait(_ queued: StoryCharacterVisualSheet, current: StoryCharacterVisualSheet?,
                                              sessionID: UUID, profile: StoryCharacterProfile?, defaults: UserDefaults) throws {
        guard let current, current.portrait.firstRequest == .pending, current.portrait.pendingSessionID == sessionID,
              !firstSubmissions(sessionID, defaults).contains(current.id.uuidString), current.canStartFirstPortrait,
              current.isActivePortraitOwner(profile: profile), current.hasPortraitBasics(profile: profile) else {
            throw CancellationError()
        }
        if current.replacesQueuedPortrait(queued, sessionID: sessionID, priorProfile: profile, profile: profile) {
            throw StoryPortraitIssue.stale
        }
    }

    static func beginPortrait(_ sheet: StoryCharacterVisualSheet, sessionID: UUID, profile: StoryCharacterProfile?,
                              stylePreset: StoryImageStylePreset?, automatic: Bool, defaults: UserDefaults) throws -> Bool {
        try lock.withLock {
            let existing = try editableList(sessionID: sessionID, defaults: defaults).first { $0.id == sheet.id }
            let key = PortraitKey(session: sessionID, character: sheet.id)
            let fingerprint = sheet.majorPortraitFingerprint(profile: profile, stylePreset: stylePreset)
            guard reservations.active[key] == nil else { throw CancellationError() }
            if automatic {
                try validateFirstPortrait(sheet, current: existing, sessionID: sessionID, profile: profile, defaults: defaults)
            }
            let current = existing ?? sheet
            guard current.dossier.isKnown else { throw StoryPortraitIssue.notKnown }
            guard !current.portraitLocked else { throw StoryPortraitIssue.locked }
            guard !current.portraitRequiresApproval else { throw StoryPortraitIssue.differentBody }
            guard current.majorPortraitFingerprint(profile: profile, stylePreset: stylePreset) == fingerprint,
                  current.referenceImagePath == sheet.referenceImagePath, current.portrait == sheet.portrait else {
                throw CancellationError()
            }
            reservations.active[key] = fingerprint
            return existing != nil
        }
    }

    static func endPortrait(_ sheet: StoryCharacterVisualSheet, sessionID: UUID) {
        _ = lock.withLock { reservations.active.removeValue(forKey: .init(session: sessionID, character: sheet.id)) }
    }

    private static func validatePortrait(_ sheet: StoryCharacterVisualSheet, sessionID: UUID,
                                         profile: StoryCharacterProfile?, stylePreset: StoryImageStylePreset?,
                                         current: StoryCharacterVisualSheet?, wasStored: Bool) throws {
        let fingerprint = sheet.majorPortraitFingerprint(profile: profile, stylePreset: stylePreset)
        guard reservations.active[.init(session: sessionID, character: sheet.id)] == fingerprint,
              wasStored == (current != nil) else { throw CancellationError() }
        guard let current else { return }
        var expected = sheet.portrait
        // The only state transition made by the request itself before the result.
        if current.portrait.firstRequest == .attempted {
            expected.firstRequest = .attempted
            expected.pendingSessionID = nil
        }
        guard current.dossier.isKnown, current.portrait == expected, current.referenceImagePath == sheet.referenceImagePath,
              current.majorPortraitFingerprint(profile: profile, stylePreset: stylePreset) == fingerprint else {
            throw CancellationError()
        }
    }

    /// Read-only admission check before spending a slot in the user's request budget.
    static func checkPortraitAdmission(_ sheet: StoryCharacterVisualSheet, sessionID: UUID, profile: StoryCharacterProfile?,
                                       stylePreset: StoryImageStylePreset?, wasStored: Bool, automatic: Bool,
                                       allowAttemptedFallback: Bool = false,
                                       defaults: UserDefaults) throws {
        guard !automatic || StoryImageRuntimeSettings.autoPortraitAllowed(sessionID: sessionID, defaults: defaults) else {
            throw CancellationError()
        }
        try lock.withLock {
            let current = try editableList(sessionID: sessionID, defaults: defaults).first { $0.id == sheet.id }
            if automatic && !allowAttemptedFallback {
                try validateFirstPortrait(sheet, current: current, sessionID: sessionID, profile: profile, defaults: defaults)
            }
            try validatePortrait(sheet, sessionID: sessionID, profile: profile, stylePreset: stylePreset,
                                 current: current, wasStored: wasStored)
        }
    }

    /// Called after all queue waits, immediately before each network submission. Once dispatched,
    /// a crash or ambiguous network failure may not silently replay that billable request.
    static func willSendPortrait(_ sheet: StoryCharacterVisualSheet, sessionID: UUID, profile: StoryCharacterProfile?,
                                 stylePreset: StoryImageStylePreset?, wasStored: Bool, automatic: Bool, turn: Int,
                                 allowAttemptedFallback: Bool = false,
                                 defaults: UserDefaults) throws {
        guard !automatic || StoryImageRuntimeSettings.autoPortraitAllowed(sessionID: sessionID, defaults: defaults) else {
            throw CancellationError()
        }
        try lock.withLock {
            try Task.checkCancellation()
            var list = try editableList(sessionID: sessionID, defaults: defaults)
            let index = list.firstIndex { $0.id == sheet.id }
            let current = index.map { list[$0] }
            if automatic && !allowAttemptedFallback {
                try validateFirstPortrait(sheet, current: current, sessionID: sessionID, profile: profile, defaults: defaults)
            }
            try validatePortrait(sheet, sessionID: sessionID, profile: profile, stylePreset: stylePreset,
                                 current: current, wasStored: wasStored)
            guard let index, list[index].portrait.firstRequest != .attempted,
                  list[index].portraitDisplayPath == nil, list[index].bodyIdentity == nil else { return }
            var submissions = firstSubmissions(sessionID, defaults)
            if submissions.insert(sheet.id.uuidString).inserted {
                defaults.set(Array(submissions), forKey: storageKey(for: sessionID) + ".firstSubmissions")
            }
            list[index].portrait.firstRequest = .attempted
            list[index].portrait.pendingSessionID = nil
            list[index].effectiveTurnIndex = max(list[index].effectiveTurnIndex, turn)
            StoryTurnHistory.save(list, key: storageKey(for: sessionID), turn: \.effectiveTurnIndex, defaults: defaults)
        }
    }

    static func finishPortrait(_ sheet: StoryCharacterVisualSheet, sessionID: UUID, profile: StoryCharacterProfile?,
                               stylePreset: StoryImageStylePreset?, wasStored: Bool, path: String, turn: Int,
                               method: StoryPortraitMethod = .redesign, prompt: String? = nil,
                               receipt: StoryImageReferenceReceipt? = nil, asCandidate: Bool = false, automatic: Bool = false,
                               defaults: UserDefaults) throws -> StoryCharacterVisualSheet {
        try lock.withLock {
            try Task.checkCancellation()
            var list = try editableList(sessionID: sessionID, defaults: defaults)
            let index = list.firstIndex { $0.id == sheet.id }
            try validatePortrait(sheet, sessionID: sessionID, profile: profile, stylePreset: stylePreset,
                                 current: index.map { list[$0] }, wasStored: wasStored)
            var latest = index.map { list[$0] } ?? sheet
            let version = StoryPortraitVersion(path: path, bodyID: sheet.bodyIdentity, turn: max(turn, latest.effectiveTurnIndex),
                                               method: method, prompt: prompt, referenceReceipt: receipt,
                                               fingerprint: sheet.majorPortraitFingerprint(profile: profile, stylePreset: stylePreset),
                                               automatic: automatic ? true : nil)
            if asCandidate {
                latest.portrait.candidate = version
                latest.portrait.firstRequest = .manualOnly
                latest.portrait.pendingSessionID = nil
                latest.clearPortraitFailure()
            } else {
                latest.activatePortrait(version)
            }
            // A photo does not turn the underlying plot into a player edit.
            // Removing the event that changed this body must restore the earlier one.
            latest.effectiveTurnIndex = version.turn
            if let index { list[index] = latest } else { list.append(latest) }
            StoryTurnHistory.save(list, key: storageKey(for: sessionID), turn: \.effectiveTurnIndex, defaults: defaults)
            return latest
        }
    }

    static func failPortrait(_ sheet: StoryCharacterVisualSheet, sessionID: UUID, profile: StoryCharacterProfile?,
                             stylePreset: StoryImageStylePreset?, turn: Int, method: StoryPortraitMethod,
                             prompt: String, styling: String, error: Error, defaults: UserDefaults) {
        guard !Task.isCancelled, !(error is CancellationError), error as? StoryPortraitIssue != .stale else { return }
        let message = (error as? StoryPortraitIssue)?.errorDescription ?? (error as? StoryTaskProblem)?.errorDescription
            ?? StoryAuxiliaryModelFailure.safeMessage(for: error)
        _ = try? atomicPortraitChange(sessionID: sessionID, characterID: sheet.id, turn: turn, defaults: defaults) { latest in
            try validatePortrait(sheet, sessionID: sessionID, profile: profile, stylePreset: stylePreset,
                                 current: latest, wasStored: true)
            latest.portrait.failureBodyID = sheet.bodyIdentity
            latest.portrait.failureID = UUID()
            latest.portrait.failureMessage = message
            latest.portrait.failedMethod = method
            latest.portrait.failedPrompt = prompt
            latest.portrait.failedStyling = styling
        }
    }

    /// Compare-and-set against the current person. Callers must finish file checks before taking this lock.
    @discardableResult
    public static func atomicPortraitChange(sessionID: UUID, characterID: UUID, turn: Int,
                                            defaults: UserDefaults = .standard,
                                            _ change: (inout StoryCharacterVisualSheet) throws -> Void) throws -> StoryCharacterVisualSheet {
        try lock.withLock {
            try Task.checkCancellation()
            var list = try editableList(sessionID: sessionID, defaults: defaults)
            guard let i = list.firstIndex(where: { $0.id == characterID }), list[i].dossier.isKnown else {
                throw StoryPortraitIssue.notKnown
            }
            try change(&list[i])
            list[i].effectiveTurnIndex = max(list[i].effectiveTurnIndex, turn)
            StoryTurnHistory.save(list, key: storageKey(for: sessionID), turn: \.effectiveTurnIndex, defaults: defaults)
            return list[i]
        }
    }

    private final class DecodeCache: @unchecked Sendable {
        struct Key: Hashable { let defaultsID: ObjectIdentifier, sessionID: UUID }
        struct Entry { let rawData: Data, sheets: [StoryCharacterVisualSheet] }
        var entries: [Key: Entry] = [:]
    }
    private static let cacheLock = NSLock()
    private static let decodeCache = DecodeCache()

    private static func storageKey(for sessionID: UUID) -> String {
        keyPrefix + sessionID.uuidString
    }

    public static func load(sessionID: UUID, defaults: UserDefaults = .standard) -> [StoryCharacterVisualSheet] {
        let key = DecodeCache.Key(defaultsID: ObjectIdentifier(defaults), sessionID: sessionID)
        guard let data = defaults.data(forKey: storageKey(for: sessionID)) else {
            cacheLock.withLock { _ = decodeCache.entries.removeValue(forKey: key) }
            return []
        }
        if let cached = cacheLock.withLock({ decodeCache.entries[key] }), cached.rawData == data {
            return cached.sheets
        }
        guard let list = try? JSONDecoder().decode([StoryCharacterVisualSheet].self, from: data) else {
            return []
        }
        cacheLock.withLock { decodeCache.entries[key] = .init(rawData: data, sheets: list) }
        return list
    }

    public static func save(_ sheets: [StoryCharacterVisualSheet], sessionID: UUID, defaults: UserDefaults = .standard) {
        lock.withLock {
            invalidatePortraitsLocked(sessionID: sessionID)
            let restored = restoringPortraits(sheets, sessionID: sessionID, defaults: defaults)
            StoryTurnHistory.save(restored, key: storageKey(for: sessionID), turn: \.effectiveTurnIndex, defaults: defaults)
        }
    }

    static func restoreAfterStoryEdit(_ sheets: [StoryCharacterVisualSheet], sessionID: UUID, defaults: UserDefaults = .standard) {
        lock.withLock {
            invalidatePortraitsLocked(sessionID: sessionID)
            let key = storageKey(for: sessionID)
            let restored = restoringPortraits(sheets, sessionID: sessionID, defaults: defaults)
            StoryTurnHistory.save(restored, key: key, turn: \.effectiveTurnIndex, defaults: defaults)
            defaults.removeObject(forKey: key + ".shifts")
        }
    }

    public static func snapshot(sessionID: UUID, through cutoff: Int, defaults: UserDefaults = .standard) -> [StoryCharacterVisualSheet] {
        lock.withLock {
            StoryTurnHistory.values(key: storageKey(for: sessionID), through: cutoff,
                                    turn: \StoryCharacterVisualSheet.effectiveTurnIndex, defaults: defaults)
        }
    }

    @discardableResult
    public static func upsert(_ sheet: StoryCharacterVisualSheet, sessionID: UUID, defaults: UserDefaults = .standard) -> [StoryCharacterVisualSheet] {
        lock.withLock {
            var list = load(sessionID: sessionID, defaults: defaults)
            let name = sheet.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return list }
            var clean = sheet
            clean.automaticTurn = nil
            clean.name = name
            clean.aliases = sheet.aliases.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            if let index = list.firstIndex(where: { $0.id == clean.id }) {
                if name != list[index].name { clean.firstPublicTitle = nil }
                list[index] = clean
            } else {
                if clean.isProtagonist {
                    list.insert(clean, at: 0)
                } else {
                    list.append(clean)
                }
            }
            StoryTurnHistory.save(list, key: storageKey(for: sessionID), turn: \.effectiveTurnIndex, defaults: defaults)
            return list
        }
    }

    public enum EditFailure: Error, Equatable, Sendable { case changed, invalidName, unreadable }

    /// The screen edits a specific snapshot, never the first matching name.
    /// A late save must not overwrite a portrait, revelation or branch switch.
    @discardableResult
    public static func editPerson(sessionID: UUID, expected: StoryCharacterVisualSheet?,
                                  replacement: StoryCharacterVisualSheet, turn: Int,
                                  referenced: [StoryCharacterVisualSheet] = [],
                                  initialProjection: StoryCharacterVisualSheet? = nil,
                                  defaults: UserDefaults = .standard) throws -> StoryCharacterVisualSheet {
        let (saved, appearanceChanged) = try lock.withLock {
            let key = storageKey(for: sessionID)
            var list = try editableList(sessionID: sessionID, defaults: defaults)
            var clean = replacement
            if clean.name != expected?.name { clean.firstPublicTitle = nil }
            clean.name = clean.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.name.isEmpty else { throw EditFailure.invalidName }
            let index = list.firstIndex { $0.id == clean.id }
            guard index.map({ list[$0] }) == expected, isCurrentTurn(expected, turn),
                  initialProjection == nil || initialProjection?.id == clean.id else { throw EditFailure.changed }
            clean.effectiveTurnIndex = max(0, turn)
            clean.automaticTurn = nil
            // A link to a virtual player must keep its identity when the story forks.
            // Materialize only the referenced projections, never the entire cast.
            let targets = Dictionary(referenced.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for id in clean.dossier.relations.keys where expected?.dossier.relations[id] == nil {
                guard id != clean.id else { throw EditFailure.changed }
                if let present = list.first(where: { $0.id == id }) {
                    guard present.dossier.isKnown, isCurrentTurn(present, turn) else { throw EditFailure.changed }
                    continue
                }
                guard var target = targets[id], target.dossier.isKnown, isCurrentTurn(target, turn) else {
                    throw EditFailure.changed
                }
                target.effectiveTurnIndex = clean.effectiveTurnIndex
                target.automaticTurn = nil
                list.append(target)
            }
            let baseline = initialProjection ?? expected
            let changed = baseline?.dossier.identityDescription != clean.dossier.identityDescription
                || baseline?.dossier.appearanceDescription != clean.dossier.appearanceDescription
                || baseline?.appearanceTokens != clean.appearanceTokens || baseline?.bodyIdentity != clean.bodyIdentity
            // The editor can immediately save again using this snapshot. Persist its pending
            // request in the same revision so it cannot conflict with its own notification.
            if changed, StoryImageRuntimeSettings.autoPortraitAllowed(sessionID: sessionID, defaults: defaults) {
                _ = markFirstIntent(&clean, sessionID: sessionID, turn: turn, prior: firstSubmissions(sessionID, defaults))
            }
            if let index { list[index] = clean } else { list.append(clean) }
            try Task.checkCancellation()
            StoryTurnHistory.save(list, key: key, turn: \.effectiveTurnIndex, defaults: defaults)
            return (clean, changed)
        }
        postChanges(sessionID: sessionID, ids: [saved.id], candidates: appearanceChanged ? [saved.id] : [], defaults: defaults)
        return saved
    }

    private static func isCurrentTurn(_ old: StoryCharacterVisualSheet?, _ turn: Int) -> Bool {
        old.map { $0.effectiveTurnIndex <= turn } ?? true
    }

    private static func editableList(sessionID: UUID, defaults: UserDefaults) throws -> [StoryCharacterVisualSheet] {
        let list = load(sessionID: sessionID, defaults: defaults)
        if list.isEmpty, let raw = defaults.data(forKey: storageKey(for: sessionID)),
           (try? JSONDecoder().decode([StoryCharacterVisualSheet].self, from: raw)) == nil {
            throw EditFailure.unreadable
        }
        return list
    }

    public static let peopleDidChange = Notification.Name("YueJing.story.peopleDidChange")
    static func notifyChanges(sessionID: UUID, ids: Set<UUID>, portraitIDs: Set<UUID> = [], defaults: UserDefaults) {
        guard !ids.isEmpty else { return }
        let candidates = portraitIDs.intersection(ids)
        if !candidates.isEmpty {
            // A completed background analysis may outlive its screen. Save intent before notifying the UI.
            _ = try? prepareFirstPortraits(sessionID: sessionID, changedIDs: candidates, turn: 0, defaults: defaults)
        }
        postChanges(sessionID: sessionID, ids: ids, candidates: candidates, defaults: defaults)
    }

    private static func postChanges(sessionID: UUID, ids: Set<UUID>, candidates: Set<UUID>, defaults: UserDefaults) {
        guard defaults === UserDefaults.standard else { return }
        NotificationCenter.default.post(name: peopleDidChange, object: sessionID,
                                        userInfo: ["ids": ids, "portraitIDs": candidates])
    }

    /// Computation and file staging occur off the visual-store lock. Check only touched people here,
    /// so an unrelated card edit never gets clobbered by a late result.
    /// Concurrent portrait lifecycle updates (`willSendPortrait` / `finishPortrait` / `failPortrait`)
    /// do not invalidate a completed cast/world scene commit; live portrait state is preserved.
    static func commitScene(_ delta: StorySceneCast.Delta, replacing baseline: [StoryCharacterVisualSheet],
                            sessionID: UUID, defaults: UserDefaults) throws {
        guard !delta.ids.isEmpty else { return }
        try lock.withLock {
            var list = try editableList(sessionID: sessionID, defaults: defaults)
            let oldByID = Dictionary(baseline.filter { delta.ids.contains($0.id) }.map { ($0.id, $0) },
                                     uniquingKeysWith: { first, _ in first })
            let currentTouched = list.filter { delta.ids.contains($0.id) }
            guard currentTouched.count == oldByID.count else { throw EditFailure.changed }
            for live in currentTouched {
                guard let expected = oldByID[live.id] else { throw EditFailure.changed }
                if live == expected { continue }
                var normalizedLive = live
                normalizedLive.portrait = expected.portrait
                normalizedLive.referenceImagePath = expected.referenceImagePath
                normalizedLive.lastPortraitFingerprint = expected.lastPortraitFingerprint
                normalizedLive.effectiveTurnIndex = expected.effectiveTurnIndex
                guard normalizedLive == expected else { throw EditFailure.changed }
            }
            let edits = Dictionary(delta.sheets.filter { delta.ids.contains($0.id) }.map { ($0.id, $0) },
                                   uniquingKeysWith: { first, _ in first })
            let existing = Set(list.map(\.id))
            for index in list.indices {
                let id = list[index].id
                guard var update = edits[id] else { continue }
                let live = list[index]
                if let expected = oldByID[id],
                   live.portrait != expected.portrait ||
                   live.referenceImagePath != expected.referenceImagePath ||
                   live.lastPortraitFingerprint != expected.lastPortraitFingerprint {
                    var preservedPortrait = live.portrait
                    if preservedPortrait.firstRequest == nil && preservedPortrait.accepted == nil &&
                        preservedPortrait.candidate == nil && preservedPortrait.history.isEmpty,
                       let plannedFirst = update.portrait.firstRequest {
                        preservedPortrait.firstRequest = plannedFirst
                        if preservedPortrait.pendingSessionID == nil {
                            preservedPortrait.pendingSessionID = update.portrait.pendingSessionID
                        }
                    }
                    update.portrait = preservedPortrait
                    update.referenceImagePath = live.referenceImagePath
                    update.lastPortraitFingerprint = live.lastPortraitFingerprint
                    update.effectiveTurnIndex = max(update.effectiveTurnIndex, live.effectiveTurnIndex)
                }
                list[index] = update
            }
            list += delta.sheets.filter { !existing.contains($0.id) && delta.ids.contains($0.id) }
            StoryTurnHistory.save(list, key: storageKey(for: sessionID), turn: \.effectiveTurnIndex, defaults: defaults)
        }
    }

    /// Incrementally applies plot-driven appearance, outfit, or weapon changes from stage analysis.
    /// Preserves each character's core recognizable identity unless a persistent appearance shift is reported.
    @discardableResult
    public static func applyPlotVisualUpdates(
        _ updates: [StoryCharacterVisualUpdate],
        turnSequence: Int? = nil,
        sessionID: UUID,
        defaults: UserDefaults = .standard
    ) -> [StoryCharacterVisualSheet] {
        mergeDetailed(sessionID: sessionID, updates: updates, effectiveTurnIndex: turnSequence, defaults: defaults).sheets
    }

    @discardableResult public static func merge(sessionID: UUID, updates: [StoryCharacterVisualUpdate], effectiveTurnIndex: Int, defaults: UserDefaults = .standard) -> [StoryCharacterVisualSheet] {
        mergeDetailed(sessionID: sessionID, updates: updates, effectiveTurnIndex: effectiveTurnIndex, defaults: defaults).sheets
    }

    /// One stage analysis can also update historical frames. Reuse the same ID for
    /// each new character in every frame and in the eventual live publication.
    struct PreparedUpdate: Sendable {
        let value: StoryCharacterVisualUpdate
        let insertionID: UUID
        var requiredID: UUID?
        var personaOwnerID: UUID?
        // Only an accepted analysis may carry its original intent into a
        // historical frame. Replaying that frame never creates a new intent.
        var firstPortraitOwner: UUID?
        init(_ value: StoryCharacterVisualUpdate) { self.init(value, insertionID: UUID()) }
        init(_ value: StoryCharacterVisualUpdate, insertionID: UUID) {
            self.value = value
            self.insertionID = insertionID
        }
    }

    public static func mergeDetailed(sessionID: UUID, updates: [StoryCharacterVisualUpdate], effectiveTurnIndex: Int? = nil, defaults: UserDefaults = .standard) -> (sheets: [StoryCharacterVisualSheet], shifts: [StoryFavorabilityShiftSignal]) {
        mergePrepared(sessionID: sessionID, updates: updates.map(PreparedUpdate.init),
                      effectiveTurnIndex: effectiveTurnIndex, defaults: defaults)
    }

    @discardableResult
    static func mergePrepared(sessionID: UUID, updates: [PreparedUpdate], effectiveTurnIndex: Int?, defaults: UserDefaults)
        -> (sheets: [StoryCharacterVisualSheet], shifts: [StoryFavorabilityShiftSignal]) {
        var changed = Set<UUID>(), candidates = Set<UUID>()
        let result = lock.withLock {
            var list = load(sessionID: sessionID, defaults: defaults)
            var shifts: [StoryFavorabilityShiftSignal] = []
            for var update in updates {
                if let result = applyForPublication(&update, to: &list, shifts: &shifts, effectiveTurnIndex: effectiveTurnIndex,
                                                    sessionID: sessionID, defaults: defaults) {
                    changed.insert(result.id)
                    if result.pending { candidates.insert(result.id) }
                    StoryTurnHistory.save(list, key: storageKey(for: sessionID), turn: \.effectiveTurnIndex, defaults: defaults)
                }
            }
            StoryTurnHistory.write(shifts, storageKey(for: sessionID) + ".shifts", defaults)
            return (list, shifts)
        }
        if !changed.isEmpty { postChanges(sessionID: sessionID, ids: changed, candidates: candidates, defaults: defaults) }
        return result
    }

    private static func resolvedIndex(for change: PreparedUpdate, in list: [StoryCharacterVisualSheet]) -> Int? {
        let name = change.value.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if let direct = StoryPeople.uniqueIndex(id: change.requiredID, name: name, in: list) {
            return direct
        }
        guard change.requiredID == nil, !change.value.aliases.isEmpty else { return nil }
        let nameKey = StoryPeople.key(name)
        let aliasKeys = Set(change.value.aliases.map { StoryPeople.key($0) }.filter { !$0.isEmpty })
        guard !aliasKeys.isEmpty else { return nil }
        let matches = list.indices.filter { idx in
            let sheet = list[idx]
            guard sheet.dossier.isKnown, !sheet.dossier.isArchived || sheet.dossier.isMinorTransient else { return false }
            if sheet.isProtagonist && change.value.isProtagonist != true { return false }
            return aliasKeys.contains { StoryPeople.matches($0, sheet) }
        }
        guard matches.count == 1, let matchedIndex = matches.first else { return nil }
        let matchedID = list[matchedIndex].id
        let nameOwnedByOther = !nameKey.isEmpty && list.contains {
            $0.id != matchedID && StoryPeople.matches(nameKey, $0)
        }
        return nameOwnedByOther ? nil : matchedIndex
    }

    /// Compute the same branch-local intent for the live write and for accepted
    /// analysis snapshots. Notification must not be the step that changes storage.
    static func applyForPublication(_ change: inout PreparedUpdate, to list: inout [StoryCharacterVisualSheet],
                                    shifts: inout [StoryFavorabilityShiftSignal], effectiveTurnIndex: Int?,
                                    sessionID: UUID, defaults: UserDefaults) -> (id: UUID, pending: Bool)? {
        let previous = resolvedIndex(for: change, in: list).map { list[$0] }
        guard let id = apply(change, to: &list, shifts: &shifts, effectiveTurnIndex: effectiveTurnIndex) else { return nil }
        guard let index = list.firstIndex(where: { $0.id == id }), list[index].canStartFirstPortrait,
              previous == nil || (previous?.hasPortraitBasics() == false && list[index].hasPortraitBasics()),
              StoryImageRuntimeSettings.autoPortraitAllowed(sessionID: sessionID, defaults: defaults) else { return (id, false) }
        let turn = list[index].effectiveTurnIndex
        let created = markFirstIntent(&list[index], sessionID: sessionID, turn: turn, prior: firstSubmissions(sessionID, defaults))
        let pending = list[index].portrait.firstRequest == .pending && list[index].portrait.pendingSessionID == sessionID
        // Existing intent can resume when missing details arrive, but must not
        // be retroactively inserted in a frame which never authorized it.
        if created && pending { change.firstPortraitOwner = sessionID }
        return (id, pending)
    }

    @discardableResult
    static func apply(_ change: PreparedUpdate, to list: inout [StoryCharacterVisualSheet],
                      shifts: inout [StoryFavorabilityShiftSignal], effectiveTurnIndex: Int?) -> UUID? {
        let update = change.value
        let name = update.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        let cleanAppearance = update.appearance?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanOutfit = update.outfit?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanWeapon = update.weapon?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let visualChange = !cleanAppearance.isEmpty || !cleanOutfit.isEmpty || !cleanWeapon.isEmpty
        guard visualChange || !update.fields.isEmpty || update.roleTag != nil || update.notes != nil || update.favorabilityTier != nil || update.favorabilityImpression != nil else { return nil }
        let turnSequence = effectiveTurnIndex ?? update.effectiveTurnIndex
        let reason = update.changeReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let formattedNote: String = {
            if reason.isEmpty { return turnSequence.map { "第\($0)幕自动同步" } ?? "" }
            return turnSequence.map { "第\($0)幕：\(reason)" } ?? reason
        }()

        let index = resolvedIndex(for: change, in: list)
        if index == nil, list.contains(where: { $0.matchTerms.contains { $0.caseInsensitiveCompare(name) == .orderedSame } }) { return nil }
        var current = index.map { list[$0] } ?? StoryCharacterVisualSheet(id: change.insertionID, name: name, isProtagonist: update.isProtagonist ?? false)
        if let required = change.requiredID, current.id != required { return nil }
        if index == nil { current.personaOwnerID = change.personaOwnerID }
        let turn = turnSequence ?? current.effectiveTurnIndex
        guard current.dossier.isKnown, turn >= current.effectiveTurnIndex else { return nil }
        if index != nil, !current.isProtagonist, !current.dossier.isLocked(.identity),
           current.sceneIdentityKey == nil, current.firstPublicTitle != nil,
           StoryPeople.key(current.name) != StoryPeople.key(name) {
            let priorName = current.name
            current.aliases.removeAll { StoryPeople.key($0) == StoryPeople.key(name) }
            if !priorName.isEmpty && !current.aliases.contains(where: { StoryPeople.key($0) == StoryPeople.key(priorName) }) {
                current.aliases.append(priorName)
            }
            current.name = name
            current.firstPublicTitle = nil
            current.dossier.remember(turn: turn, origin: .story, changes: ["姓名揭示 · " + name], reason: formattedNote)
        }
        let details = StoryAppearance.facets(in: cleanAppearance).merging(update.fields) { _, explicit in explicit }
        for (key, value) in details {
            guard let field = StoryPersonField(rawValue: key) else { continue }
            current.dossier.assign(value, key: field.rawValue, origin: .story, turn: turn)
        }
        current.appearanceTokens = StoryAppearance.updating(current.appearanceTokens, with: cleanAppearance, dossier: current.dossier)
        if !cleanOutfit.isEmpty { current.outfitTokens = cleanOutfit; current.outfitConfirmedTurn = turn }
        if !cleanWeapon.isEmpty { current.weaponAndPropsTokens = cleanWeapon }
        for alias in update.aliases {
            let a = alias.trimmingCharacters(in: .whitespacesAndNewlines)
            if !a.isEmpty && !current.matchTerms.contains(where: { $0.caseInsensitiveCompare(a) == .orderedSame }) {
                current.aliases.append(a)
            }
        }
        if visualChange && !formattedNote.isEmpty { current.lastChangeNote = formattedNote }
        if let role = update.roleTag { current.roleTag = role }
        if let notes = update.notes { current.notes = notes }
        if let signal = applyFavorabilityUpdate(to: &current, proposedTier: update.favorabilityTier, impression: update.favorabilityImpression, reason: update.favorabilityReason, turnIndex: turn) { shifts.append(signal) }
        if let index, current == list[index] { return nil }
        if let owner = change.firstPortraitOwner, current.canStartFirstPortrait, current.portrait.firstRequest == nil {
            current.portrait.firstRequest = .pending
            current.portrait.pendingSessionID = owner
        }
        current.effectiveTurnIndex = turn
        current.automaticTurn = turn
        if let index { list[index] = current }
        else if current.isProtagonist { list.insert(current, at: 0) }
        else { list.append(current) }
        return current.id
    }

    public static func delete(id: UUID, sessionID: UUID, defaults: UserDefaults = .standard) {
        lock.withLock {
            let key = PortraitKey(session: sessionID, character: id)
            if reservations.active[key] != nil { reservations.active[key] = "" }
            var list = load(sessionID: sessionID, defaults: defaults)
            list.removeAll { $0.id == id }
            StoryTurnHistory.save(list, key: storageKey(for: sessionID), turn: \.effectiveTurnIndex, defaults: defaults)
        }
    }

    @discardableResult
    public static func mergePerson(sessionID: UUID, sourceID: UUID, into targetID: UUID,
                                   preferredName: String? = nil,
                                   turn: Int, defaults: UserDefaults = .standard) throws -> StoryCharacterVisualSheet {
        let (merged, oldNames): (StoryCharacterVisualSheet, [String]) = try lock.withLock {
            let key = storageKey(for: sessionID)
            var list = try editableList(sessionID: sessionID, defaults: defaults)
            let capturedNames = [
                list.first(where: { $0.id == sourceID })?.name,
                list.first(where: { $0.id == targetID })?.name
            ].compactMap { $0 }
            guard let result = StoryPeople.merge(sourceID: sourceID, into: targetID, preferredName: preferredName, turn: turn, in: &list) else {
                throw EditFailure.changed
            }
            let portraitKey = PortraitKey(session: sessionID, character: sourceID)
            if reservations.active[portraitKey] != nil { reservations.active[portraitKey] = "" }
            StoryTurnHistory.save(list, key: key, turn: \.effectiveTurnIndex, defaults: defaults)
            return (result, capturedNames)
        }
        StoryContinuityLedgerStore.renameCharacter(from: oldNames, to: merged.name, sessionID: sessionID, defaults: defaults)
        postChanges(sessionID: sessionID, ids: [sourceID, targetID], candidates: [], defaults: defaults)
        return merged
    }

    public static func clear(sessionID: UUID, defaults: UserDefaults = .standard) {
        lock.withLock {
            invalidatePortraitsLocked(sessionID: sessionID)
            for suffix in ["", ".history", ".shifts", ".firstSubmissions"] {
                defaults.removeObject(forKey: storageKey(for: sessionID) + suffix)
            }
        }
    }

    public static func matchedSheets(for prompt: String, in sheets: [StoryCharacterVisualSheet]) -> [StoryCharacterVisualSheet] {
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty else { return [] }
        let visible = sheets.filter { $0.dossier.isKnown }
        var claimed = StoryPeople.mentionedIDs(in: visible, context: trimmedPrompt)
        // Pinyin/romanized fallback so English image prompts still bind Chinese-named characters uniquely.
        if !visible.isEmpty {
            let lowerPrompt = trimmedPrompt.lowercased()
            let hasLatin = lowerPrompt.unicodeScalars.contains { ($0.value >= 97 && $0.value <= 122) }
            if hasLatin {
                var romanizedOwners: [String: Set<UUID>] = [:]
                for sheet in visible {
                    for term in sheet.matchTerms {
                        for roman in romanizedVariants(for: term) {
                            romanizedOwners[roman, default: []].insert(sheet.id)
                        }
                    }
                }
                for (roman, owners) in romanizedOwners where owners.count == 1 {
                    guard let owner = owners.first, !claimed.contains(owner) else { continue }
                    let escaped = NSRegularExpression.escapedPattern(for: roman)
                    if lowerPrompt.range(of: "(?<![a-z0-9])\(escaped)(?![a-z0-9])", options: .regularExpression) != nil {
                        claimed.insert(owner)
                    }
                }
            }
        }
        return visible.filter { sheet in
            guard sheet.locked, !sheet.combinedDescriptor.isEmpty || sheet.portraitDisplayPath != nil
                    || !sheet.dossier.appearanceDescription.isEmpty || !sheet.dossier.identityDescription.isEmpty else { return false }
            return claimed.contains(sheet.id)
        }
    }

    private static func romanizedVariants(for term: String) -> [String] {
        let clean = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.unicodeScalars.contains(where: { $0.value >= 0x4E00 && $0.value <= 0x9FFF }) else { return [] }
        guard let latin = clean.applyingTransform(.toLatin, reverse: false)?
            .applyingTransform(.stripDiacritics, reverse: false)?
            .lowercased() else { return [] }
        let parts = latin.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        guard !parts.isEmpty else { return [] }
        let spaced = parts.joined(separator: " ")
        let compact = parts.joined()
        var variants: [String] = []
        if spaced.count >= 3 { variants.append(spaced) }
        if compact.count >= 3 && compact != spaced { variants.append(compact) }
        return variants
    }

    public static func applyConsistency(
        to basePrompt: String,
        sheets: [StoryCharacterVisualSheet],
        explicitCharacterIDs: Set<UUID> = []
    ) -> (prompt: String, appliedNames: [String]) {
        let detailed = applyConsistencyDetailed(
            to: basePrompt,
            sheets: sheets,
            explicitCharacterIDs: explicitCharacterIDs
        )
        return (detailed.prompt, detailed.appliedNames)
    }

    /// Scene-aware layered consistency:
    /// 1. Core facial/hair identity (`appearanceTokens`) is always preserved for recognizable continuity.
    /// 2. Standing outfit yields automatically when the scene prompt already specifies a plot costume change/damage/disguise.
    /// 3. Standing weapon yields in unarmed/casual scenes or when the character wields a different weapon in the scene.
    public static func applyConsistencyDetailed(
        to basePrompt: String,
        sheets: [StoryCharacterVisualSheet],
        explicitCharacterIDs: Set<UUID> = [],
        language: StoryIllustrationPromptLanguage = .english
    ) -> StoryVisualConsistencyResult {
        let original = basePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let matched = matchedSheets(for: original, in: sheets)
        var ordered: [StoryCharacterVisualSheet] = []
        var seen = Set<UUID>()
        for sheet in sheets where sheet.dossier.isKnown && explicitCharacterIDs.contains(sheet.id) && !sheet.combinedDescriptor.isEmpty {
            if seen.insert(sheet.id).inserted { ordered.append(sheet) }
        }
        for sheet in matched {
            if seen.insert(sheet.id).inserted { ordered.append(sheet) }
        }
        let trimmedBase = StoryAppearance.correct(original, matching: ordered)
        guard !ordered.isEmpty else {
            return StoryVisualConsistencyResult(prompt: trimmedBase, appliedNames: [], sceneAdaptedNames: [])
        }

        let sceneHasOutfitCue = promptSpecifiesOutfitChange(trimmedBase)
        let sceneIsUnarmed = promptIsUnarmedCasualScene(trimmedBase)

        var blocks: [String] = []
        var names: [String] = []
        var adaptedNames: [String] = []

        for sheet in ordered {
            var parts: [String] = []
            var yieldedToScene = false

            let appearance = StoryAppearance.description(of: sheet, sceneCostume: sheet.allowSceneOutfitOverride && sceneHasOutfitCue)
            if !appearance.isEmpty, trimmedBase.range(of: appearance, options: .caseInsensitive) == nil {
                parts.append(appearance)
            }

            let outfit = sheet.outfitTokens.trimmingCharacters(in: .whitespacesAndNewlines)
            if !outfit.isEmpty {
                if sheet.allowSceneOutfitOverride && sceneHasOutfitCue {
                    yieldedToScene = true
                } else if trimmedBase.range(of: outfit, options: .caseInsensitive) == nil {
                    parts.append(outfit)
                }
            }

            let weapon = sheet.weaponAndPropsTokens.trimmingCharacters(in: .whitespacesAndNewlines)
            if !weapon.isEmpty {
                let includeWeapon: Bool
                switch sheet.weaponCarryMode {
                case .always:
                    includeWeapon = true
                case .manualOnly:
                    includeWeapon = promptMentionsRegisteredWeapon(trimmedBase, weaponTokens: weapon)
                        && !promptSpecifiesDifferentWeapon(trimmedBase, weaponTokens: weapon)
                case .contextual:
                    if sceneIsUnarmed || promptSpecifiesDifferentWeapon(trimmedBase, weaponTokens: weapon) {
                        includeWeapon = false
                        yieldedToScene = true
                    } else {
                        includeWeapon = true
                    }
                }
                if includeWeapon, trimmedBase.range(of: weapon, options: .caseInsensitive) == nil {
                    parts.append(weapon)
                }
            }

            names.append(sheet.name)
            if yieldedToScene {
                adaptedNames.append(sheet.name)
            }
            if !parts.isEmpty {
                let descriptor = parts.joined(separator: language == .chinese ? "，" : ", ")
                let suffix: String
                if yieldedToScene {
                    suffix = language == .chinese
                        ? "（保持五官容貌一致，服饰与器物服从本镜头描述）"
                        : " (keep recognizable face; follow scene outfit/props)"
                } else {
                    suffix = ""
                }
                blocks.append(language == .chinese ? "\(sheet.name)（\(descriptor)）\(suffix)" : "\(sheet.name) (\(descriptor))\(suffix)")
            }
        }

        guard !blocks.isEmpty else {
            return StoryVisualConsistencyResult(prompt: trimmedBase, appliedNames: names, sceneAdaptedNames: adaptedNames)
        }
        let constraintText = blocks.joined(separator: language == .chinese ? "；" : "; ")
        let finalPrompt = trimmedBase.isEmpty ? constraintText : (language == .chinese ? "\(trimmedBase)。\(constraintText)" : "\(trimmedBase), \(constraintText)")
        return StoryVisualConsistencyResult(prompt: finalPrompt, appliedNames: names, sceneAdaptedNames: adaptedNames)
    }

    public static func buildPromptGuidance(for sheets: [StoryCharacterVisualSheet]) -> String {
        buildPromptGuidance(for: sheets, worldGenre: .general, worldProfile: nil)
    }

    public static func buildPromptGuidance(
        for sheets: [StoryCharacterVisualSheet],
        worldGenre: StoryWorldGenre,
        worldProfile: StoryWorldVisualProfile?
    ) -> String {
        var sections: [String] = []

        let worldEnabled = worldProfile?.enabled ?? true
        let resolvedGenre = StoryWorldVisualStore.effectiveGenre(sessionGenre: worldGenre, profile: worldProfile)
        let customWorld = worldProfile?.customWorldTokens.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if worldEnabled && (resolvedGenre != .general || !customWorld.isEmpty) {
            var worldLines = ["【插画世界观与文化审美锚点（仅用于生成 [img: ...] 画面描述，不影响正文风格）】"]
            let writingGuide = resolvedGenre.imageWritingGuidance
            if !writingGuide.isEmpty {
                worldLines.append(writingGuide)
            }
            if !customWorld.isEmpty {
                worldLines.append("本局补充世界观视觉词：\(customWorld)")
            }
            sections.append(worldLines.joined(separator: "\n"))
        }

        let active = sheets.filter { $0.dossier.isKnown && $0.locked && (!$0.combinedDescriptor.isEmpty || !StoryAppearance.description(of: $0).isEmpty) }
        if !active.isEmpty {
            var lines = [
                "【角色形象与动态演变视觉约束（用于生成 [img: ...] 画面描述）】",
                "描绘下列出场角色时，请在 [img: ...] 中写明角色名，并遵守“辨识核稳定、装束随剧情”原则：",
                "1) 不变辨识核（五官/发色/瞳色/标志印记）保持跨幕可辨识一致，除非剧情发生明确持久容貌变化；",
                "2) 服饰与武器以本幕最新剧情为准：若剧情未换装/未换器则沿用下述常驻装束与武器；若本幕已换装、战损、乔装、换用新武器或处于饮茶/就寝等日常无械状态，必须如实按最新剧情描绘，不要生硬画回旧衣或强行亮出未持有的武器；",
                "3) 未在本幕出场的角色不要写入画面。"
            ]
            for sheet in active {
                let roleTag = sheet.isProtagonist ? "主角" : "配角"
                let aliasPart = sheet.aliases.isEmpty ? "" : "（别名：\(sheet.aliases.joined(separator: "/"))）"
                var details: [String] = []
                let appearance = StoryAppearance.description(of: sheet)
                if !appearance.isEmpty { details.append("当时形象 · \(appearance)") }
                if !sheet.outfitTokens.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let outfitHint = sheet.allowSceneOutfitOverride ? "当前常驻服饰（换装按剧情优先）" : "固定服饰"
                    details.append("\(outfitHint)：\(sheet.outfitTokens)")
                }
                if !sheet.weaponAndPropsTokens.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let weaponHint: String
                    switch sheet.weaponCarryMode {
                    case .contextual: weaponHint = "常用武器/配饰（按场景持用）"
                    case .always: weaponHint = "常随身武器/配饰"
                    case .manualOnly: weaponHint = "武器/配饰外观参考"
                    }
                    details.append("\(weaponHint)：\(sheet.weaponAndPropsTokens)")
                }
                lines.append("- \(roleTag) \(sheet.name)\(aliasPart)：\(details.joined(separator: "；"))")
            }
            sections.append(lines.joined(separator: "\n"))
        }

        return sections.joined(separator: "\n\n")
    }

    // MARK: - Scene Change Detection Helpers

    private static let outfitChangeCues: [String] = [
        // English explicit outfit / disguise / battle-damage cues
        "wearing ", "dressed in ", "clad in ", "disguise", "disguised", "cloak", "hooded cloak",
        "night attire", "nightwear", "sleepwear", "wedding dress", "wedding robe", "ceremonial robe",
        "armor", "armour", "tattered", "torn robe", "torn clothes", "bloodstained", "ragged",
        "formal robe", "plain robe", "casual clothes", "coat", "jacket", "suit", "uniform", "gown",
        "hanfu", "daoist robe", "black robe", "white robe", "red robe", "silk robe", "traveling cloak",
        // Chinese explicit outfit / disguise / battle-damage cues
        "身着", "身穿", "穿着", "换上", "换穿", "改穿", "披着", "一袭", "夜行衣", "斗篷", "蓑衣",
        "战损", "衣衫破损", "破损", "染血", "血衣", "素衣", "丧服", "嫁衣", "喜服", "礼服", "官服",
        "伪装", "乔装", "易容", "铠甲", "甲胄", "便服", "常服", "睡衣", "浴袍", "青衫", "白衣", "黑衣",
        "红衣", "紫袍", "道袍", "长衫", "锦衣", "衣衫褴褛"
    ]

    private static let unarmedCasualCues: [String] = [
        "unarmed", "empty-handed", "without weapon", "no weapon", "weaponless",
        "drinking tea", "tea house", "teahouse", "sipping tea", "banquet", "dining",
        "sleeping", "asleep", "in bed", "bathing", "hot spring", "meditating", "resting quietly",
        "赤手空拳", "未佩剑", "未持武器", "收起武器", "放下武器", "解下佩剑",
        "饮茶", "品茶", "茶楼", "用膳", "宴席", "沐浴", "温泉", "就寝", "入睡", "打坐", "疗伤", "静坐"
    ]

    private static let weaponCategoryKeywords: [(category: String, terms: [String])] = [
        ("sword", ["sword", "blade", "saber", "sabre", "katana", "剑", "飞剑", "长剑", "短剑", "佩剑", "刀", "长刀", "弯刀"]),
        ("spear", ["spear", "halberd", "lance", "pike", "枪", "长枪", "戟", "长戟", "矛"]),
        ("dagger", ["dagger", "knife", "dirk", "匕首", "短匕", "短刀", "飞刀"]),
        ("staff", ["staff", "rod", "cane", "stick", "杖", "法杖", "长杖", "禅杖", "棍", "长棍"]),
        ("bow", ["bow", "crossbow", "arrow", "弓", "长弓", "弩", "箭"]),
        ("flute", ["flute", "xiao", "guqin", "zither", "lute", "笛", "玉笛", "箫", "古琴", "琵琶"]),
        ("fan", ["fan", "folding fan", "折扇", "羽扇", "铁扇"]),
        ("whip", ["whip", "chain", "鞭", "长鞭", "锁链"]),
        ("hammer", ["hammer", "axe", "mace", "锤", "战斧", "斧", "锏"]),
        ("talisman", ["talisman", "scroll", "censer", "gourd", "umbrella", "符箓", "灵符", "画卷", "香炉", "葫芦", "油纸伞", "铜镜", "宝塔", "阵盘"])
    ]

    static func promptSpecifiesOutfitChange(_ prompt: String) -> Bool {
        let lower = prompt.lowercased()
        return outfitChangeCues.contains { lower.contains($0) }
    }

    static func promptIsUnarmedCasualScene(_ prompt: String) -> Bool {
        let lower = prompt.lowercased()
        return unarmedCasualCues.contains { lower.contains($0) }
    }

    static func promptMentionsRegisteredWeapon(_ prompt: String, weaponTokens: String) -> Bool {
        let lowerPrompt = prompt.lowercased()
        let lowerWeapon = weaponTokens.lowercased()
        let tokens = lowerWeapon
            .replacingOccurrences(of: "，", with: ",")
            .replacingOccurrences(of: "、", with: ",")
            .components(separatedBy: CharacterSet(charactersIn: ",;/()（）"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { $0.count >= 2 }
        if tokens.contains(where: { lowerPrompt.contains($0) }) {
            return true
        }
        for (_, terms) in weaponCategoryKeywords {
            let inWeapon = terms.contains { lowerWeapon.contains($0) }
            if inWeapon && terms.contains(where: { lowerPrompt.contains($0) }) {
                return true
            }
        }
        return false
    }

    static func promptSpecifiesDifferentWeapon(_ prompt: String, weaponTokens: String) -> Bool {
        let lowerPrompt = prompt.lowercased()
        let lowerWeapon = weaponTokens.lowercased()
        let mentionedCategories = weaponCategoryKeywords.filter { pair in
            pair.terms.contains { lowerPrompt.contains($0) }
        }.map(\.category)
        guard !mentionedCategories.isEmpty else { return false }
        let registeredCategories = Set(weaponCategoryKeywords.filter { pair in
            pair.terms.contains { lowerWeapon.contains($0) }
        }.map(\.category))
        // If prompt explicitly names a weapon category and none of the prompt's weapon categories match
        // the character's registered weapon categories, the character is using a different weapon in this scene.
        return mentionedCategories.allSatisfy { !registeredCategories.contains($0) }
    }
}

extension StoryCharacterVisualStore {
    public static func lastFavorabilityShifts(sessionID: UUID, defaults: UserDefaults = .standard) -> [StoryFavorabilityShiftSignal] {
        StoryTurnHistory.read(storageKey(for: sessionID) + ".shifts", defaults)
    }

    @discardableResult public static func applyFavorabilityUpdate(to sheet: inout StoryCharacterVisualSheet, proposedTier: StoryFavorabilityTier?, impression: String?, reason: String?, turnIndex: Int) -> StoryFavorabilityShiftSignal? {
        if let text = impression?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty { sheet.favorabilityImpression = text }
        guard let tier = proposedTier, tier != sheet.favorabilityTier,
              let event = reason?.trimmingCharacters(in: .whitespacesAndNewlines),
              event.filter({ $0.isLetter || $0.isNumber }).count >= 4,
              !["好感上升", "好感下降", "感觉不错", "关系变化", "没有原因", "unknown", "none"].contains(event.lowercased()),
              sheet.favorabilityReason.isEmpty || (turnIndex > sheet.favorabilityUpdatedAtTurn && event != sheet.favorabilityReason) else { return nil }
        let previous = sheet.favorabilityTier
        sheet.favorabilityTier = tier
        sheet.favorabilityReason = event
        sheet.favorabilityUpdatedAtTurn = turnIndex
        return .init(characterName: sheet.name, previousTier: previous, currentTier: tier, reason: event, impression: sheet.favorabilityImpression, turnIndex: turnIndex)
    }

    @discardableResult public static func bindReferenceImage(sessionID: UUID, characterID: UUID, name: String, referenceImagePath: String?, effectiveTurnIndex: Int, defaults: UserDefaults = .standard) -> StoryCharacterVisualSheet {
        bindReferenceImage(to: .init(id: characterID, name: name), sessionID: sessionID, path: referenceImagePath, turn: effectiveTurnIndex, defaults: defaults)
    }

    static func bindReferenceImage(to sheet: StoryCharacterVisualSheet, sessionID: UUID, path: String?, turn: Int, defaults: UserDefaults) -> StoryCharacterVisualSheet {
        lock.withLock {
            var list = load(sessionID: sessionID, defaults: defaults)
            let index = list.firstIndex { $0.id == sheet.id }
            var updated = index.map { list[$0] } ?? sheet
            guard updated.dossier.isKnown, !updated.portraitLocked, !updated.portraitRequiresApproval else { return updated }
            if let path, !path.isEmpty {
                updated.activatePortrait(.init(path: path, bodyID: updated.bodyIdentity, turn: turn, method: .upload))
            } else {
                updated.detachPortrait()
            }
            updated.effectiveTurnIndex = max(updated.effectiveTurnIndex, turn)
            if let index { list[index] = updated } else { list.append(updated) }
            StoryTurnHistory.save(list, key: storageKey(for: sessionID), turn: \.effectiveTurnIndex, defaults: defaults)
            return updated
        }
    }

    public static func resolveSceneVisualContext(for prompt: String, sheets: [StoryCharacterVisualSheet],
                                                 preserveText: Bool = false,
                                                 language: StoryIllustrationPromptLanguage = .english)
        -> (consistency: StoryVisualConsistencyResult, referenceImagePaths: [String], matchedSheets: [StoryCharacterVisualSheet]) {
        let matched = matchedSheets(for: prompt, in: sheets)
        let ranked: [(index: Int, position: String.Index, path: String?)] = matched.enumerated().map { index, sheet in
            var hits: [String.Index] = sheet.matchTerms.compactMap { term in
                prompt.range(of: term, options: .caseInsensitive)?.lowerBound
            }
            if hits.isEmpty {
                let lowerPrompt = prompt.lowercased()
                for term in sheet.matchTerms {
                    for roman in romanizedVariants(for: term) {
                        if let range = lowerPrompt.range(of: roman) {
                            let offset = lowerPrompt.distance(from: lowerPrompt.startIndex, to: range.lowerBound)
                            if let pos = prompt.index(prompt.startIndex, offsetBy: offset, limitedBy: prompt.endIndex) {
                                hits.append(pos)
                            }
                        }
                    }
                }
            }
            let position = hits.min() ?? prompt.endIndex
            return (index, position, sheet.portraitDisplayPath)
        }
        let sorted = ranked.sorted { $0.position == $1.position ? $0.index < $1.index : $0.position < $1.position }
        var seen = Set<String>()
        let paths = sorted.compactMap(\.path).filter { !$0.isEmpty && seen.insert($0).inserted }
        // Direct cinema uses this text only to look up people. Never run the
        // prompt rewriter over a potentially long passage containing dialogue.
        if preserveText {
            let ordered = sorted.map { matched[$0.index] }
            return (.init(prompt: prompt, appliedNames: ordered.map(\.name), sceneAdaptedNames: []), paths, ordered)
        }
        return (applyConsistencyDetailed(to: prompt, sheets: sheets, language: language), paths, matched)
    }

    public static func buildFavorabilityPromptBlock(sheets: [StoryCharacterVisualSheet], presentCharacters: [String], tavernVariables: [String: String]) -> String? {
        let present = Set(presentCharacters.map { $0.lowercased() })
        let trackedKeys = tavernVariables.keys.map { $0.lowercased() }.filter { key in
            ["好感", "亲密度", "favor", "affection", "affinity", "relationship"].contains { key.contains($0) }
        }
        let lines: [String] = sheets.compactMap { sheet in
            let names = sheet.matchTerms.map { $0.lowercased() }
            guard sheet.dossier.isKnown, !sheet.isProtagonist, names.contains(where: present.contains),
                  !trackedKeys.contains(where: { key in names.contains { key.contains($0) } }) else { return nil }
            return "- \(sheet.name)：\(sheet.favorabilityTier.displayTitle)（\(sheet.favorabilityTier.promptDescription)） \(sheet.favorabilityImpression)"
        }
        return lines.isEmpty ? nil : (["[在场角色好感与印象]"] + lines).joined(separator: "\n")
    }

    public static func clone(from source: UUID, to destination: UUID, maxTurnIndex: Int, defaults: UserDefaults = .standard) {
        lock.withLock {
            invalidatePortraitsLocked(sessionID: destination)
            StoryTurnHistory.clone(from: storageKey(for: source), to: storageKey(for: destination), through: maxTurnIndex, turn: \StoryCharacterVisualSheet.effectiveTurnIndex, defaults: defaults)
            let copied = load(sessionID: destination, defaults: defaults)
            let guarded = restoringPortraits(copied, sessionID: destination, defaults: defaults)
            if copied != guarded { StoryTurnHistory.write(guarded, storageKey(for: destination), defaults) }
            defaults.removeObject(forKey: storageKey(for: destination) + ".shifts")
        }
    }
}
