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
        locked: Bool = true
    ) {
        self.id = id
        self.name = name
        self.aliases = aliases
        self.isProtagonist = isProtagonist
        self.appearanceTokens = appearanceTokens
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

    public init(
        name: String,
        aliases: [String] = [],
        isProtagonist: Bool? = nil,
        appearance: String? = nil,
        outfit: String? = nil,
        weapon: String? = nil,
        changeReason: String? = nil
    ) {
        self.name = name
        self.aliases = aliases
        self.isProtagonist = isProtagonist
        self.appearance = appearance
        self.outfit = outfit
        self.weapon = weapon
        self.changeReason = changeReason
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

    private static func storageKey(for sessionID: UUID) -> String {
        keyPrefix + sessionID.uuidString
    }

    public static func load(sessionID: UUID, defaults: UserDefaults = .standard) -> [StoryCharacterVisualSheet] {
        guard let data = defaults.data(forKey: storageKey(for: sessionID)),
              let list = try? JSONDecoder().decode([StoryCharacterVisualSheet].self, from: data) else {
            return []
        }
        return list
    }

    public static func save(_ sheets: [StoryCharacterVisualSheet], sessionID: UUID, defaults: UserDefaults = .standard) {
        lock.withLock {
            if let data = try? JSONEncoder().encode(sheets) {
                defaults.set(data, forKey: storageKey(for: sessionID))
            }
        }
    }

    @discardableResult
    public static func upsert(_ sheet: StoryCharacterVisualSheet, sessionID: UUID, defaults: UserDefaults = .standard) -> [StoryCharacterVisualSheet] {
        lock.withLock {
            var list = load(sessionID: sessionID, defaults: defaults)
            let name = sheet.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return list }
            var clean = sheet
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
            if let data = try? JSONEncoder().encode(list) {
                defaults.set(data, forKey: storageKey(for: sessionID))
            }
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
        guard !updates.isEmpty else { return load(sessionID: sessionID, defaults: defaults) }
        return lock.withLock {
            var list = load(sessionID: sessionID, defaults: defaults)
            var mutated = false
            for update in updates {
                let name = update.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty else { continue }
                let cleanAppearance = update.appearance?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let cleanOutfit = update.outfit?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let cleanWeapon = update.weapon?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !cleanAppearance.isEmpty || !cleanOutfit.isEmpty || !cleanWeapon.isEmpty else { continue }
                let reason = update.changeReason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let formattedNote: String = {
                    if reason.isEmpty { return turnSequence.map { "第\($0)幕自动同步" } ?? "" }
                    return turnSequence.map { "第\($0)幕：\(reason)" } ?? reason
                }()

                if let index = list.firstIndex(where: { existing in
                    existing.name.caseInsensitiveCompare(name) == .orderedSame
                        || existing.aliases.contains(where: { $0.caseInsensitiveCompare(name) == .orderedSame })
                }) {
                    var current = list[index]
                    if !cleanAppearance.isEmpty {
                        if current.appearanceTokens.isEmpty {
                            current.appearanceTokens = cleanAppearance
                        } else if current.appearanceTokens.range(of: cleanAppearance, options: .caseInsensitive) == nil {
                            current.appearanceTokens = "\(current.appearanceTokens), \(cleanAppearance)"
                        }
                    }
                    if !cleanOutfit.isEmpty {
                        current.outfitTokens = cleanOutfit
                    }
                    if !cleanWeapon.isEmpty {
                        current.weaponAndPropsTokens = cleanWeapon
                    }
                    for alias in update.aliases {
                        let a = alias.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !a.isEmpty,
                           a.caseInsensitiveCompare(current.name) != .orderedSame,
                           !current.aliases.contains(where: { $0.caseInsensitiveCompare(a) == .orderedSame }) {
                            current.aliases.append(a)
                        }
                    }
                    if !formattedNote.isEmpty {
                        current.lastChangeNote = formattedNote
                    }
                    list[index] = current
                    mutated = true
                } else {
                    let cleanAliases = update.aliases
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty && $0.caseInsensitiveCompare(name) != .orderedSame }
                    let created = StoryCharacterVisualSheet(
                        name: name,
                        aliases: cleanAliases,
                        isProtagonist: update.isProtagonist ?? false,
                        appearanceTokens: cleanAppearance,
                        outfitTokens: cleanOutfit,
                        weaponAndPropsTokens: cleanWeapon,
                        allowSceneOutfitOverride: true,
                        weaponCarryMode: .contextual,
                        lastChangeNote: formattedNote,
                        locked: true
                    )
                    if created.isProtagonist {
                        list.insert(created, at: 0)
                    } else {
                        list.append(created)
                    }
                    mutated = true
                }
            }
            if mutated, let data = try? JSONEncoder().encode(list) {
                defaults.set(data, forKey: storageKey(for: sessionID))
            }
            return list
        }
    }

    public static func delete(id: UUID, sessionID: UUID, defaults: UserDefaults = .standard) {
        lock.withLock {
            var list = load(sessionID: sessionID, defaults: defaults)
            list.removeAll { $0.id == id }
            if let data = try? JSONEncoder().encode(list) {
                defaults.set(data, forKey: storageKey(for: sessionID))
            }
        }
    }

    public static func clear(sessionID: UUID, defaults: UserDefaults = .standard) {
        lock.withLock {
            defaults.removeObject(forKey: storageKey(for: sessionID))
        }
    }

    public static func matchedSheets(for prompt: String, in sheets: [StoryCharacterVisualSheet]) -> [StoryCharacterVisualSheet] {
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty else { return [] }
        return sheets.filter { sheet in
            guard sheet.locked, !sheet.combinedDescriptor.isEmpty else { return false }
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
                blocks.append("\(sheet.name) consistent design (\(descriptor))\(suffix)")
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
