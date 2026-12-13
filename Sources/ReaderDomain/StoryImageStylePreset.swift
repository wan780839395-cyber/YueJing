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
        builtIn("anime-cel", "日系赛璐璐动漫", "清晰线稿与鲜明色块", "anime cel animation, crisp linework, flat colour fields and clean-edged shadow shapes"),
        builtIn("painterly-fantasy", "厚涂幻想插画", "丰富笔触与色块层次", "painterly fantasy illustration, rich brushwork, broad blocks of paint and atmospheric perspective"),
        builtIn("guofeng-ink", "国风仙侠水墨", "东方水墨与金色点染", "Chinese ink painting, dry-brush contours, diluted washes, negative space and restrained gold accents"),
        builtIn("cinematic-live", "真人电影质感", "真实质地与胶片色阶", "live-action cinema, lifelike surfaces, filmic tonal response and natural texture"),
        builtIn("watercolor-ln", "水彩轻小说", "透明水色与轻柔笔触", "soft watercolor illustration, translucent washes, gentle expressive linework and pigment edges"),
        builtIn("gothic-oil", "哥特暗黑油画", "暗色调与画布肌理", "gothic oil painting, antique muted palette, textured canvas impasto and haunting elegance"),
        builtIn("cyberpunk-neon", "赛博霓虹都市", "青品红配色与数码质感", "cyberpunk artwork, cyan-magenta palette, holographic colour separation and reflective textures"),
        builtIn("retro-film", "复古胶片纪实", "胶片颗粒与暖色光晕", "1990s analog film photography, subtle grain, warm halation and nostalgic colour response"),
        builtIn("nextgen-3d-cg", "次世代 3D 写实 CG", "真实材质与细腻渲染", "photorealistic 3D cinematic render, physically based materials, fine surface texture, subtle subsurface scattering"),
        builtIn("guofeng-paint", "国风厚涂", "矿物色层与厚实笔触", "Chinese painterly illustration, layered mineral pigments, expressive brush textures and controlled edges"),
        builtIn("anime-drawn", "日系二次元", "手绘线条与柔和渐层", "hand-drawn Japanese illustration, delicate linework, layered colour gradients and tactile painted surfaces"),
        builtIn("korean-illustration", "韩系插画", "细腻线描与通透设色", "Korean digital illustration, fine contour lines, translucent colours and polished texture"),
        builtIn("oil-classic", "古典油画", "层层罩染与画布纹理", "traditional oil painting, layered glazes, bristle marks and a woven canvas ground"),
        builtIn("style-reference", "参考图片画风", "需为本镜头指定画风参考图", "Match only the visual medium, mark-making and palette of the style reference, retaining this scene's subjects and composition")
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
