import Foundation

public struct StoryImageStylePreset: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var name: String
    public var subtitle: String
    public var promptTokens: String
    public let isBuiltIn: Bool

    public init(id: String, name: String, subtitle: String, promptTokens: String, isBuiltIn: Bool = false) {
        self.id = id; self.name = name; self.subtitle = subtitle
        self.promptTokens = promptTokens; self.isBuiltIn = isBuiltIn
    }

    private static func builtIn(_ id: String, _ name: String, _ subtitle: String, _ tokens: String) -> Self {
        Self(id: id, name: name, subtitle: subtitle, promptTokens: tokens, isBuiltIn: true)
    }

    public static let builtInPresets: [Self] = [
        builtIn("default", "跟随剧情", "不附加画风关键词", ""),
        builtIn("anime-cel", "日系赛璐璐动漫", "清晰线稿与鲜明色块", "anime style, cel shading, crisp lineart, vibrant colors, luminous rim lighting, detailed eyes, studio anime key visual, dynamic camera angle, clean gradient shading, expressive hand gestures, flat shadow shapes follow fabric folds"),
        builtIn("painterly-fantasy", "厚涂幻想插画", "丰富笔触与戏剧明暗", "painterly concept art illustration, rich brushwork, volumetric lighting, atmospheric depth, intricate costume details, dramatic light and shadow, broad blocks of paint preserve a readable facial contour"),
        builtIn("guofeng-ink", "国风仙侠水墨", "水墨、云雾与金色点染", "Chinese guofeng xianxia illustration, East Asian aesthetic, flowing ink wash accents, silk Hanfu and jade textures, ethereal mist, gilded highlights, classical Chinese architectural motifs, poetic composition, dry-brush contours dissolve into diluted washes behind the subject"),
        builtIn("cinematic-live", "电影实拍质感", "浅景深与自然光影", "cinematic film still, 35mm anamorphic lens, shallow depth of field, natural skin texture, moody filmic color grading, realistic lighting, practical light sources, candid mid-action framing, focus falls from the near eye into a soft background"),
        builtIn("watercolor-ln", "水彩轻小说", "透明水色与柔和日光", "soft watercolor illustration, delicate translucent washes, warm sunlight bloom, airy luminous palette, gentle expressive linework, quiet pigment edges gather at the shadow folds"),
        builtIn("gothic-oil", "哥特暗黑油画", "烛光、暗影与画布肌理", "dark gothic oil painting, baroque shadows, candlelit glow, antique muted palette, textured canvas impasto, haunting elegance, a single candle edge separates the cheek from the dark"),
        builtIn("cyberpunk-neon", "赛博霓虹都市", "雨夜反光与全息霓虹", "cyberpunk neon cityscape, rain-slicked reflections, cyan and magenta holographic glow, high-contrast night lighting, futuristic techwear details, restrained spill light picks out smooth technical fabric"),
        builtIn("retro-film", "复古胶片纪实", "胶片颗粒与暖色光晕", "1990s analog 35mm film photography, subtle film grain, warm halation, nostalgic candid framing, soft natural shadows, soft grain remains consistent across skin and surroundings"),
        builtIn("nextgen-3d-cg", "次世代 3D 电影抓拍", "物理光影材质、浅景深与动态抓拍", "next-generation 3D cinematic render, physically based materials, subsurface skin scattering, fine fabric weave, shallow depth of field, close focal detail, crisp rim light and bounce light, candid mid-motion capture, filmic color grading, high dynamic range, physically draped layers catch one restrained specular highlight")
    ]

    public static func composePrompt(base: String, style: Self?) -> String {
        let text = base.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let tokens = style?.promptTokens.trimmingCharacters(in: .whitespacesAndNewlines), !tokens.isEmpty,
              text.range(of: tokens, options: .caseInsensitive) == nil else { return text }
        return text.isEmpty ? tokens : "\(tokens), \(text)"
    }
}

public enum StoryImageStyleStore {
    public static let selectedStyleIDKey = "story.imageStyle.selectedID"
    public static let customPresetsKey = "story.imageStyle.customPresets.v1"
    private static let lock = NSLock()

    public static func allPresets(defaults: UserDefaults = .standard) -> [StoryImageStylePreset] {
        StoryImageStylePreset.builtInPresets + customPresets(defaults: defaults)
    }

    public static func customPresets(defaults: UserDefaults = .standard) -> [StoryImageStylePreset] {
        guard let data = defaults.data(forKey: customPresetsKey),
              let list = try? JSONDecoder().decode([StoryImageStylePreset].self, from: data) else { return [] }
        return list
    }

    public static func selectedStyleID(defaults: UserDefaults = .standard) -> String {
        selectedPreset(defaults: defaults).id
    }

    public static func selectedPreset(defaults: UserDefaults = .standard) -> StoryImageStylePreset {
        let id = defaults.string(forKey: selectedStyleIDKey)
        return allPresets(defaults: defaults).first { $0.id == id } ?? StoryImageStylePreset.builtInPresets[0]
    }

    public static func selectStyle(id: String, defaults: UserDefaults = .standard) {
        lock.withLock {
            let exists = allPresets(defaults: defaults).contains { $0.id == id }
            defaults.set(exists ? id : "default", forKey: selectedStyleIDKey)
        }
    }

    public static func saveCustomPreset(_ preset: StoryImageStylePreset, defaults: UserDefaults = .standard) {
        guard !preset.isBuiltIn, !StoryImageStylePreset.builtInPresets.contains(where: { $0.id == preset.id }) else { return }
        lock.withLock {
            var list = customPresets(defaults: defaults)
            if let i = list.firstIndex(where: { $0.id == preset.id }) { list[i] = preset } else { list.append(preset) }
            if let bytes = try? JSONEncoder().encode(list) { defaults.set(bytes, forKey: customPresetsKey) }
        }
    }

    public static func deleteCustomPreset(id: String, defaults: UserDefaults = .standard) {
        lock.withLock {
            var list = customPresets(defaults: defaults)
            guard let index = list.firstIndex(where: { $0.id == id }) else { return }
            list.remove(at: index)
            guard let bytes = try? JSONEncoder().encode(list) else { return }
            defaults.set(bytes, forKey: customPresetsKey)
            if defaults.string(forKey: selectedStyleIDKey) == id { defaults.set("default", forKey: selectedStyleIDKey) }
        }
    }
}
