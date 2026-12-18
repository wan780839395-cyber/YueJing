import Foundation

public struct StoryImageStylePreset: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var name: String
    public var subtitle: String
    public var promptTokens: String
    public var chinesePromptTokens: String
    public let isBuiltIn: Bool

    public init(id: String, name: String, subtitle: String, promptTokens: String,
                chinesePromptTokens: String = "", isBuiltIn: Bool = false) {
        self.id = id; self.name = name; self.subtitle = subtitle
        self.promptTokens = promptTokens; self.chinesePromptTokens = chinesePromptTokens
        self.isBuiltIn = isBuiltIn
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, subtitle, promptTokens, chinesePromptTokens, isBuiltIn
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        subtitle = try c.decode(String.self, forKey: .subtitle)
        promptTokens = try c.decode(String.self, forKey: .promptTokens)
        chinesePromptTokens = try c.decodeIfPresent(String.self, forKey: .chinesePromptTokens) ?? ""
        isBuiltIn = try c.decodeIfPresent(Bool.self, forKey: .isBuiltIn) ?? false
    }

    private static func builtIn(_ id: String, _ name: String, _ subtitle: String,
                                _ tokens: String, _ zhTokens: String) -> Self {
        Self(id: id, name: name, subtitle: subtitle, promptTokens: tokens,
             chinesePromptTokens: zhTokens, isBuiltIn: true)
    }

    public static let builtInPresets: [Self] = [
        builtIn("default", "跟随剧情", "不附加画风关键词", "", ""),
        builtIn("anime-cel", "日系赛璐璐动漫", "清晰线稿与通透光影",
                "theatrical anime cel animation, crisp expressive linework, luminous colour fields, translucent hair highlights and clean-edged cinematic shadows",
                "日系剧场版赛璐璐动画质感，干净灵动的细线稿，通透明亮的色块、发丝透光与利落电影级光影层次"),
        builtIn("painterly-fantasy", "厚涂幻想插画", "丰富笔触与大气层次",
                "fine painterly fantasy illustration, rich sculptural brushwork, glowing atmospheric light, tactile silk and metal textures and poetic depth",
                "高质感厚涂幻想插画，饱满立体的笔触肌理，讲究空气透视、丝绸与金属材质反光及戏剧化氛围光影"),
        builtIn("guofeng-ink", "国风仙侠水墨", "东方水墨与留白意境",
                "Chinese guofeng ink painting, graceful dry-brush contours, diluted ink washes, flowing silk elegance, negative space and restrained gold accents",
                "东方新中式水墨丹青意境，枯笔勾勒与淡墨晕染相融，衣袂飘逸留白雅致，点缀克制的金箔与温润矿物色"),
        builtIn("cinematic-live", "真人电影质感", "真实质地与胶片色阶",
                "live-action cinema still, natural lifelike skin and draped fabric textures, expressive 35mm anamorphic lighting and authentic atmospheric depth",
                "实景院线电影剧照质感，真实自然的人物肤质与垂坠衣料纹理，35毫米电影光影层次与克制景深氛围"),
        builtIn("watercolor-ln", "水彩轻小说", "透明水色与柔和笔触",
                "delicate Japanese light-novel watercolor illustration, translucent glowing washes, graceful pencil linework, soft blooming light and poetic charm",
                "清透日系水彩轻小说插画，轻盈优雅的细铅笔线稿，透明水色晕染与细腻纸纹光晕，充满诗意灵动气息"),
        builtIn("gothic-oil", "哥特暗黑油画", "古典暗调与厚重肌理",
                "gothic classical oil painting, rich antique palette, velvet and lace textures, luminous chiaroscuro and alluring mysterious elegance",
                "哥特古典暗黑油画风格，沉郁华贵的古董色阶与丝绒蕾丝肌理，戏剧性明暗对照与神秘迷人的古典优雅气息"),
        builtIn("cyberpunk-neon", "赛博霓虹都市", "冷暖霓虹与雨夜反光",
                "cyberpunk cinematic artwork, alluring cyan-amber neon rim lighting, rain-slick reflections, sleek textures and deep nocturnal atmosphere",
                "赛博朋克电影美术风格，雨夜潮湿反光材质，冷青与暖琥珀霓虹轮廓光交错，深邃迷离的未来都市氛围"),
        builtIn("retro-film", "复古胶片纪实", "细腻颗粒与暖色光晕",
                "1990s analog film photography, subtle grain, warm golden halation, intimate cinematic framing and nostalgic natural colour response",
                "九十年代复古胶片摄影纪实感，自然胶片颗粒与柔和暖金光晕，细腻情绪构图与怀旧克制的真实色彩"),
        builtIn("nextgen-3d-cg", "次世代 3D 写实 CG", "精细材质与电影渲染",
                "photorealistic 3D cinematic render, physically based silk and metal shaders, delicate subsurface skin glow and dramatic volumetric studio lighting",
                "次世代电影级 3D 写实 CG 渲染，真实物理丝绸与金属材质反光，细腻柔和肤质次表面散射与体积光影氛围"),
        builtIn("guofeng-paint", "国风厚涂", "矿物色层与东方审美",
                "Chinese painterly illustration, layered mineral pigments, expressive brushwork, graceful silhouettes and luminous oriental romantic aesthetics",
                "东方国风厚涂插画，温润敦厚的矿物颜料色层，灵动写意笔触，兼具古典身段气韵与通透立体光影"),
        builtIn("anime-drawn", "日系二次元", "精致手绘与细腻氛围",
                "refined hand-drawn Japanese anime illustration, delicate expressive linework, luminous layered colour gradients, captivating gaze and poetic light",
                "精致日系手绘二次元插画，细腻柔和的线条与通透渐层设色，着重灵动眼神、发丝光晕与唯美空气光感"),
        builtIn("korean-illustration", "韩系唯美插画", "清冷精细与通透质感",
                "Korean digital webnovel illustration, refined contour lines, luminous translucent palette, graceful poise, glowing rim light and ornate couture details",
                "韩系唯美网文插画风格，精致利落的轮廓线与通透冷暖设色，优雅仪态、柔美轮廓光与高级精致服化细节"),
        builtIn("oil-classic", "古典油画", "层层罩染与大师光影",
                "traditional classical oil painting, luminous layered glazes, expressive painterly brushwork, graceful baroque lighting and woven canvas texture",
                "欧洲古典油画质感，多层半透明罩染与自然笔触肌理，典雅温润的大师级光影层次与古典肖像气韵"),
        builtIn("guofeng-cinema", "国风电影剧照", "东方实景与广角意境",
                "Eastern wuxia and xianxia cinema still, poetic natural lighting, misty atmospheric depth, flowing silk garments and authentic timber and stone textures",
                "东方武侠仙侠电影实景剧照，克制高级的自然天光与薄雾景深，飘逸素雅的丝绸衣袂、木石与山水质感"),
        builtIn("shinkai-light", "唯美光影动画", "晴空晚霞与细腻丁达尔光",
                "luminous Japanese theatrical anime art, radiant dusk sky, drifting light motes, crisp sunlight beams and poetic atmospheric reflections",
                "新海诚式唯美剧场版动画光影，通透壮阔的晴空晚霞与飘散光尘，细腻丁达尔光线与水面折射，极具抒情氛围"),
        builtIn("style-reference", "参考图片画风", "需为本镜头指定画风参考图",
                "Match only the visual medium, mark-making and palette of the style reference, retaining this scene's subjects and composition",
                "仅继承画风参考图的绘画媒介、笔触肌理与整体色调，画面中的人物、场景与构图严格服从本镜头描述")
    ]

    public func effectiveTokens(for language: StoryIllustrationPromptLanguage) -> String {
        switch language {
        case .chinese:
            let zh = chinesePromptTokens.trimmingCharacters(in: .whitespacesAndNewlines)
            return zh.isEmpty ? promptTokens.trimmingCharacters(in: .whitespacesAndNewlines) : zh
        case .english:
            return promptTokens.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    public static func composePrompt(base: String, style: Self?) -> String {
        composePrompt(base: base, style: style, language: .english)
    }

    public static func composePrompt(base: String, style: Self?, language: StoryIllustrationPromptLanguage) -> String {
        let text = base.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let tokens = style?.effectiveTokens(for: language), !tokens.isEmpty,
              text.range(of: tokens, options: .caseInsensitive) == nil else { return text }
        let separator = language == .chinese ? "。" : ", "
        return text.isEmpty ? tokens : "\(tokens)\(separator)\(text)"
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
