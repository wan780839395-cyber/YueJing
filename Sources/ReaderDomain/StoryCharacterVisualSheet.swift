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
        profile: StoryWorldVisualProfile?
    ) -> String {
        if profile?.enabled == false { return "" }
        let genre = effectiveGenre(sessionGenre: sessionGenre, profile: profile)
        let base = genre.imageWorldAnchorTokens.trimmingCharacters(in: .whitespacesAndNewlines)
        let custom = profile?.customWorldTokens.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch (base.isEmpty, custom.isEmpty) {
        case (true, true): return ""
        case (false, true): return base
        case (true, false): return custom
        case (false, false):
            if base.range(of: custom, options: .caseInsensitive) != nil { return base }
            return "\(base), \(custom)"
        }
    }

    public static func applyWorldAnchor(
        to basePrompt: String,
        genre: StoryWorldGenre,
        profile: StoryWorldVisualProfile? = nil
    ) -> (prompt: String, appliedLabel: String?) {
        let trimmed = basePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = resolvedAnchorTokens(sessionGenre: genre, profile: profile)
        guard !tokens.isEmpty else { return (trimmed, nil) }
        let effective = effectiveGenre(sessionGenre: genre, profile: profile)
        let label = effective != .general ? effective.rawValue : "自定义世界观"
        if trimmed.range(of: tokens, options: .caseInsensitive) != nil {
            return (trimmed, label)
        }
        let finalPrompt = trimmed.isEmpty ? tokens : "\(trimmed), \(tokens)"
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
    /// Core recognizable identity (ethnicity/face/hair/eyes/permanent marks). Always kept consistent across scenes.
    public var appearanceTokens: String
    /// Current standing outfit; yields automatically when the scene prompt explicitly describes a different outfit or damage.
    public var outfitTokens: String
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
        appearanceTokens = try c.decodeIfPresent(String.self, forKey: .appearanceTokens) ?? ""
        outfitTokens = try c.decodeIfPresent(String.self, forKey: .outfitTokens) ?? ""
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
    }

    public func hasPortraitBasics(profile: StoryCharacterProfile? = nil) -> Bool {
        func filled(_ text: String) -> Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard filled(name) else { return false }
        if isProtagonist {
            let fields = profile.map { [$0.gender, $0.age, $0.identity, $0.personality, $0.background] } ?? []
            return !combinedDescriptor.isEmpty || fields.filter(filled).count >= 2
        }
        return filled(appearanceTokens) || (filled(outfitTokens) && filled(roleTag))
    }

    public func majorPortraitFingerprint(profile: StoryCharacterProfile? = nil, stylePreset: StoryImageStylePreset? = nil) -> String {
        var fields = [name, appearanceTokens, outfitTokens, weaponAndPropsTokens, roleTag]
        if isProtagonist { fields += [profile?.gender ?? "", profile?.identity ?? "", profile?.personality ?? ""] }
        fields.append(stylePreset?.id ?? "default")
        // Appended only when declared so existing portrait baselines remain valid.
        if isProtagonist, let age = profile?.age.trimmingCharacters(in: .whitespacesAndNewlines), !age.isEmpty { fields.append(age) }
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
        outfit: String? = nil,
        weapon: String? = nil,
        changeReason: String? = nil, roleTag: String? = nil, notes: String? = nil, favorabilityTier: StoryFavorabilityTier? = nil,
        favorabilityImpression: String? = nil, favorabilityReason: String? = nil, effectiveTurnIndex: Int? = nil
    ) {
        self.name = name
        self.aliases = aliases
        self.isProtagonist = isProtagonist
        self.appearance = appearance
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

    public static func portraitCandidates(sessionID: UUID, profile: StoryCharacterProfile?, stylePreset: StoryImageStylePreset?, defaults: UserDefaults = .standard) -> [StoryCharacterVisualSheet] {
        lock.withLock {
            var list = load(sessionID: sessionID, defaults: defaults), candidates: [StoryCharacterVisualSheet] = []
            var adoptedLegacy = false
            for i in list.indices {
                let sheet = list[i]
                let fingerprint = sheet.majorPortraitFingerprint(profile: profile, stylePreset: stylePreset)
                let key = PortraitKey(session: sessionID, character: sheet.id)
                if reservations.active[key] != nil {
                    // A newer profile/style request invalidates the old image without admitting a duplicate request.
                    reservations.active[key] = fingerprint
                    continue
                }
                guard sheet.hasPortraitBasics(profile: profile) else { continue }
                if let path = sheet.referenceImagePath, !path.isEmpty {
                    // An existing user/legacy image is not evidence of a change. Establish its baseline once.
                    if sheet.lastPortraitFingerprint == nil { list[i].lastPortraitFingerprint = fingerprint; adoptedLegacy = true; continue }
                    if sheet.lastPortraitFingerprint == fingerprint { continue }
                }
                candidates.append(sheet)
            }
            if adoptedLegacy { StoryTurnHistory.save(list, key: storageKey(for: sessionID), turn: \.effectiveTurnIndex, defaults: defaults) }
            return candidates
        }
    }

    static func beginPortrait(_ sheet: StoryCharacterVisualSheet, sessionID: UUID, profile: StoryCharacterProfile?, stylePreset: StoryImageStylePreset?, automatic: Bool, defaults: UserDefaults) throws -> Bool {
        try lock.withLock {
            let existing = load(sessionID: sessionID, defaults: defaults).first { $0.id == sheet.id }
            if automatic {
                guard let existing, existing.hasPortraitBasics(profile: profile) else { throw CancellationError() }
                let fingerprint = existing.majorPortraitFingerprint(profile: profile, stylePreset: stylePreset)
                guard fingerprint == sheet.majorPortraitFingerprint(profile: profile, stylePreset: stylePreset),
                      existing.referenceImagePath?.isEmpty != false || (existing.lastPortraitFingerprint != nil && existing.lastPortraitFingerprint != fingerprint) else { throw CancellationError() }
            }
            let key = PortraitKey(session: sessionID, character: sheet.id)
            guard reservations.active[key] == nil else { throw CancellationError() }
            reservations.active[key] = sheet.majorPortraitFingerprint(profile: profile, stylePreset: stylePreset)
            return existing != nil
        }
    }

    static func endPortrait(_ sheet: StoryCharacterVisualSheet, sessionID: UUID) {
        _ = lock.withLock { reservations.active.removeValue(forKey: .init(session: sessionID, character: sheet.id)) }
    }

    static func finishPortrait(_ sheet: StoryCharacterVisualSheet, sessionID: UUID, profile: StoryCharacterProfile?, stylePreset: StoryImageStylePreset?, wasStored: Bool, path: String, turn: Int, defaults: UserDefaults) throws -> StoryCharacterVisualSheet {
        try lock.withLock {
            try Task.checkCancellation()
            var list = load(sessionID: sessionID, defaults: defaults)
            let index = list.firstIndex { $0.id == sheet.id }
            guard !wasStored || index != nil else { throw CancellationError() }
            var latest = index.map { list[$0] } ?? sheet
            let fingerprint = sheet.majorPortraitFingerprint(profile: profile, stylePreset: stylePreset)
            guard reservations.active[.init(session: sessionID, character: sheet.id)] == fingerprint,
                  latest.majorPortraitFingerprint(profile: profile, stylePreset: stylePreset) == fingerprint, latest.referenceImagePath == sheet.referenceImagePath else { throw CancellationError() }
            latest.referenceImagePath = path; latest.lastPortraitFingerprint = fingerprint
            latest.automaticTurn = nil
            latest.effectiveTurnIndex = max(latest.effectiveTurnIndex, turn)
            if let index { list[index] = latest } else { list.append(latest) }
            StoryTurnHistory.save(list, key: storageKey(for: sessionID), turn: \.effectiveTurnIndex, defaults: defaults)
            return latest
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
            StoryTurnHistory.save(sheets, key: storageKey(for: sessionID), turn: \.effectiveTurnIndex, defaults: defaults)
        }
    }

    static func restoreAfterStoryEdit(_ sheets: [StoryCharacterVisualSheet], sessionID: UUID, defaults: UserDefaults = .standard) {
        lock.withLock {
            let key = storageKey(for: sessionID)
            StoryTurnHistory.save(sheets, key: key, turn: \.effectiveTurnIndex, defaults: defaults)
            defaults.removeObject(forKey: key + ".shifts")
        }
    }

    static func snapshot(sessionID: UUID, through cutoff: Int, defaults: UserDefaults = .standard) -> [StoryCharacterVisualSheet] {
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
                list[index] = clean
            } else if let sameNameIndex = list.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                list[sameNameIndex] = clean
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
        let insertionID = UUID()
        var requiredID: UUID?
        init(_ value: StoryCharacterVisualUpdate) { self.value = value }
    }

    public static func mergeDetailed(sessionID: UUID, updates: [StoryCharacterVisualUpdate], effectiveTurnIndex: Int? = nil, defaults: UserDefaults = .standard) -> (sheets: [StoryCharacterVisualSheet], shifts: [StoryFavorabilityShiftSignal]) {
        mergePrepared(sessionID: sessionID, updates: updates.map(PreparedUpdate.init),
                      effectiveTurnIndex: effectiveTurnIndex, defaults: defaults)
    }

    @discardableResult
    static func mergePrepared(sessionID: UUID, updates: [PreparedUpdate], effectiveTurnIndex: Int?, defaults: UserDefaults)
        -> (sheets: [StoryCharacterVisualSheet], shifts: [StoryFavorabilityShiftSignal]) {
        lock.withLock {
            var list = load(sessionID: sessionID, defaults: defaults)
            var shifts: [StoryFavorabilityShiftSignal] = []
            for update in updates {
                if apply(update, to: &list, shifts: &shifts, effectiveTurnIndex: effectiveTurnIndex) != nil {
                    StoryTurnHistory.save(list, key: storageKey(for: sessionID), turn: \.effectiveTurnIndex, defaults: defaults)
                }
            }
            StoryTurnHistory.write(shifts, storageKey(for: sessionID) + ".shifts", defaults)
            return (list, shifts)
        }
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
        guard visualChange || update.roleTag != nil || update.notes != nil || update.favorabilityTier != nil || update.favorabilityImpression != nil else { return nil }
        let turnSequence = effectiveTurnIndex ?? update.effectiveTurnIndex
        let reason = update.changeReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let formattedNote: String = {
            if reason.isEmpty { return turnSequence.map { "第\($0)幕自动同步" } ?? "" }
            return turnSequence.map { "第\($0)幕：\(reason)" } ?? reason
        }()

        let index = list.firstIndex { existing in existing.matchTerms.contains { $0.caseInsensitiveCompare(name) == .orderedSame } }
        var current = index.map { list[$0] } ?? StoryCharacterVisualSheet(id: change.insertionID, name: name, isProtagonist: update.isProtagonist ?? false)
        if let required = change.requiredID, current.id != required { return nil }
        let turn = turnSequence ?? current.effectiveTurnIndex
        guard turn >= current.effectiveTurnIndex else { return nil }
        if !cleanAppearance.isEmpty {
            if current.appearanceTokens.isEmpty {
                current.appearanceTokens = cleanAppearance
            } else if current.appearanceTokens.range(of: cleanAppearance, options: .caseInsensitive) == nil {
                current.appearanceTokens += ", " + cleanAppearance
            }
        }
        if !cleanOutfit.isEmpty { current.outfitTokens = cleanOutfit }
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
        current.effectiveTurnIndex = turn
        current.automaticTurn = turn
        if let index { list[index] = current }
        else if current.isProtagonist { list.insert(current, at: 0) }
        else { list.append(current) }
        return current.id
    }

    public static func delete(id: UUID, sessionID: UUID, defaults: UserDefaults = .standard) {
        lock.withLock {
            var list = load(sessionID: sessionID, defaults: defaults)
            list.removeAll { $0.id == id }
            StoryTurnHistory.save(list, key: storageKey(for: sessionID), turn: \.effectiveTurnIndex, defaults: defaults)
        }
    }

    public static func clear(sessionID: UUID, defaults: UserDefaults = .standard) {
        lock.withLock {
            for suffix in ["", ".history", ".shifts"] { defaults.removeObject(forKey: storageKey(for: sessionID) + suffix) }
        }
    }

    public static func matchedSheets(for prompt: String, in sheets: [StoryCharacterVisualSheet]) -> [StoryCharacterVisualSheet] {
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty else { return [] }
        return sheets.filter { sheet in
            guard sheet.locked, !sheet.combinedDescriptor.isEmpty || sheet.referenceImagePath != nil else { return false }
            return sheet.matchTerms.contains { term in
                trimmedPrompt.range(of: term, options: .caseInsensitive) != nil
            }
        }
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
        explicitCharacterIDs: Set<UUID> = []
    ) -> StoryVisualConsistencyResult {
        let trimmedBase = basePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let matched = matchedSheets(for: trimmedBase, in: sheets)
        var ordered: [StoryCharacterVisualSheet] = []
        var seen = Set<UUID>()
        for sheet in sheets where explicitCharacterIDs.contains(sheet.id) && !sheet.combinedDescriptor.isEmpty {
            if seen.insert(sheet.id).inserted { ordered.append(sheet) }
        }
        for sheet in matched {
            if seen.insert(sheet.id).inserted { ordered.append(sheet) }
        }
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

            let appearance = sheet.appearanceTokens.trimmingCharacters(in: .whitespacesAndNewlines)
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
                let descriptor = parts.joined(separator: ", ")
                let suffix = yieldedToScene ? " (keep recognizable face; follow scene outfit/props)" : ""
                blocks.append("\(sheet.name) (\(descriptor))\(suffix)")
            }
        }

        guard !blocks.isEmpty else {
            return StoryVisualConsistencyResult(prompt: trimmedBase, appliedNames: names, sceneAdaptedNames: adaptedNames)
        }
        let constraintText = blocks.joined(separator: "; ")
        let finalPrompt = trimmedBase.isEmpty ? constraintText : "\(trimmedBase), \(constraintText)"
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

        let active = sheets.filter { $0.locked && !$0.combinedDescriptor.isEmpty }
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
                if !sheet.appearanceTokens.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    details.append("辨识核：\(sheet.appearanceTokens)")
                }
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
            let index = list.firstIndex { $0.id == sheet.id } ?? list.firstIndex { $0.name.caseInsensitiveCompare(sheet.name) == .orderedSame }
            var updated = index.map { list[$0] } ?? sheet
            updated.referenceImagePath = path
            updated.lastPortraitFingerprint = nil
            updated.effectiveTurnIndex = max(updated.effectiveTurnIndex, turn)
            if let index { list[index] = updated } else { list.append(updated) }
            StoryTurnHistory.save(list, key: storageKey(for: sessionID), turn: \.effectiveTurnIndex, defaults: defaults)
            return updated
        }
    }

    public static func resolveSceneVisualContext(for prompt: String, sheets: [StoryCharacterVisualSheet]) -> (consistency: StoryVisualConsistencyResult, referenceImagePaths: [String], matchedSheets: [StoryCharacterVisualSheet]) {
        let matched = matchedSheets(for: prompt, in: sheets)
        let ranked: [(index: Int, position: String.Index, path: String?)] = matched.enumerated().map { index, sheet in
            let hits: [String.Index] = sheet.matchTerms.compactMap { term in
                prompt.range(of: term, options: .caseInsensitive)?.lowerBound
            }
            let position = hits.min() ?? prompt.endIndex
            return (index, position, sheet.referenceImagePath)
        }
        let sorted = ranked.sorted { $0.position == $1.position ? $0.index < $1.index : $0.position < $1.position }
        var seen = Set<String>()
        let paths = Array(sorted.compactMap(\.path).filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(2))
        return (applyConsistencyDetailed(to: prompt, sheets: matched), paths, matched)
    }

    public static func buildFavorabilityPromptBlock(sheets: [StoryCharacterVisualSheet], presentCharacters: [String], tavernVariables: [String: String]) -> String? {
        let present = Set(presentCharacters.map { $0.lowercased() })
        let trackedKeys = tavernVariables.keys.map { $0.lowercased() }.filter { key in
            ["好感", "亲密度", "favor", "affection", "affinity", "relationship"].contains { key.contains($0) }
        }
        let lines: [String] = sheets.compactMap { sheet in
            let names = sheet.matchTerms.map { $0.lowercased() }
            guard !sheet.isProtagonist, names.contains(where: present.contains),
                  !trackedKeys.contains(where: { key in names.contains { key.contains($0) } }) else { return nil }
            return "- \(sheet.name)：\(sheet.favorabilityTier.displayTitle)（\(sheet.favorabilityTier.promptDescription)） \(sheet.favorabilityImpression)"
        }
        return lines.isEmpty ? nil : (["[在场角色好感与印象]"] + lines).joined(separator: "\n")
    }

    public static func clone(from source: UUID, to destination: UUID, maxTurnIndex: Int, defaults: UserDefaults = .standard) {
        lock.withLock {
            StoryTurnHistory.clone(from: storageKey(for: source), to: storageKey(for: destination), through: maxTurnIndex, turn: \StoryCharacterVisualSheet.effectiveTurnIndex, defaults: defaults)
            defaults.removeObject(forKey: storageKey(for: destination) + ".shifts")
        }
    }
}
