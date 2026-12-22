import Foundation

/// The portable part of the director. Requests, credentials, branch facts, and attached images
/// belong to the player and never travel with a preset.
public enum StoryCinemaModule: String, Codable, CaseIterable, Sendable, Identifiable {
    case storyboard, camera, art, lighting, identity, performance, scene, continuity, references
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .storyboard: "分镜导演"
        case .camera: "摄影指导"
        case .art: "美术画风"
        case .lighting: "灯光色彩"
        case .identity: "角色设计与定妆"
        case .performance: "人物表演"
        case .scene: "场景与世界美术"
        case .continuity: "视觉连续性"
        case .references: "参考图用途"
        }
    }

    public struct Option: Identifiable, Equatable, Sendable {
        public let id: String
        public let title: String
        public let instruction: String
        public let chineseInstruction: String
        init(_ id: String, _ title: String, _ instruction: String, _ chineseInstruction: String = "") {
            self.id = id
            self.title = title
            self.instruction = instruction
            self.chineseInstruction = chineseInstruction
        }
        public func instruction(for language: StoryIllustrationPromptLanguage) -> String {
            switch language {
            case .chinese:
                let zh = chineseInstruction.trimmingCharacters(in: .whitespacesAndNewlines)
                return zh.isEmpty ? instruction : zh
            case .english:
                return instruction
            }
        }
    }

    public var options: [Option] {
        switch self {
        case .storyboard:
            [
                .init("adaptive", "智能电影导演",
                      "Choose a decisive beat, anticipation, or its aftermath for what it reveals. Let relationships, scale or emotional silence determine the instant.",
                      "抓取最具叙事张力的决定瞬间、蓄势前夕或余韵时刻，以人物关系、空间尺度或静默情绪决定取景。"),
                .init("epic", "史诗叙事",
                      "Convey the weight of events through the relationship between the landscape, lived-in structures and the actions taking place.",
                      "通过宏阔地貌、真实建筑空间与人物动作的尺度对比传达事件的厚重感。"),
                .init("intimate", "细腻情感",
                      "Find the hesitation, change of distance, interrupted gesture or telling object that carries the emotion.",
                      "捕捉承载情绪的细微停顿、距离变化、半途而止的手势或关键器物。"),
                .init("pov", "沉浸式第一人称",
                      "Experience this beat through the viewpoint character's eyes. Render only what they could see.",
                      "以视角人物的双眼亲历这一瞬间，只描绘其视野所及之处。"),
                .init("documentary", "日常纪实",
                      "Capture the ordinary incident as it unfolds, with incidental details and imperfect timing.",
                      "以自然纪实感定格正在发生的寻常一幕，保留生活细节与松弛的真实瞬间。"),
                .init("comic", "漫画分镜",
                      "Use the timing and graphic clarity of a comic panel. One continuous image with no panel borders or text.",
                      "借鉴漫画单格的动态节奏与画面张力，呈现单一完整画面，无分格边框与文字。"),
                .init("custom", "自定义导演", "", "")
            ]
        case .camera:
            [
                .init("adaptive", "剧情自适应",
                      "Choose the vantage, scale, focus and depth the moment needs. Distance, negative space, reflections, a silhouette, an obscured figure or a completely empty setting can tell the story.",
                      "依瞬间需要选取最恰当的机位、景别、焦点与景深，善用距离、留白、倒影、剪影或空镜叙事。"),
                .init("wide", "远景与空间",
                      "A distant viewpoint reveals scale and geography. Figures may be tiny or outside the frame.",
                      "以远景视角展现空间尺度与环境地理，人物可置于远景或退居画外。"),
                .init("detail", "细节特写",
                      "Let a telling detail fill the frame. Crop naturally.",
                      "聚焦最具叙事意味的关键细节，构图自然克制。"),
                .init("shoulder", "过肩视角",
                      "Look over the observing character's shoulder toward the action.",
                      "采用过肩机位，越过观察者肩侧望向核心动作。"),
                .init("pov", "第一人称",
                      "Use the viewpoint character's eye line. Keep the observer behind the point of view.",
                      "沿用视角人物的平视视线，观察者自身不作为画内人物出现。"),
                .init("high", "俯视",
                      "Observe from above, preserving the spatial relationship of the subjects.",
                      "以高角度俯视展现人物与场景的空间站位关系。"),
                .init("low", "仰视",
                      "Look up toward the action from a low vantage.",
                      "以低角度仰视增强主体气势与画面压迫感。"),
                .init("custom", "自定义机位", "", "")
            ]
        case .lighting:
            [
                .init("adaptive", "剧情自适应",
                      "Let time, weather and existing light sources set exposure and colour. Preserve motivated darkness and the way unusual phenomena illuminate their surroundings.",
                      "由当前时间、天气与真实光源决定明暗和色温，保留合乎情境的阴影层次与特殊光效对周围的映照。"),
                .init("natural", "自然环境光",
                      "Use available light and believable reflected colour.",
                      "采用自然环境天光与真实可信的环境反射色。"),
                .init("poetic", "东方诗意",
                      "Subtle tonal washes and luminous negative space, with restrained local accents.",
                      "以温润淡雅的色调层次、通透留白与克制局部点色营造东方诗意光影。"),
                .init("cool", "冷峻肃杀",
                      "Cool restrained hues, deep tonal separation and sparse highlights.",
                      "冷峻克制的色阶、深邃明暗反差与稀疏冷冽的高光。"),
                .init("warm", "温暖治愈",
                      "Soften the contrasts with warm reflected colour and gentle transitions.",
                      "以柔和暖色反光与舒缓明暗过渡营造温润氛围。"),
                .init("dream", "梦境幻想",
                      "Dreamlike colour echoes and soft light falloff around the actual sources.",
                      "围绕真实光源铺展如梦似幻的色光呼应与柔和光晕衰减。"),
                .init("custom", "自定义光色", "", "")
            ]
        case .performance:
            [
                .init("natural", "自然抓拍",
                      "People attend to each other and their surroundings, unaware of the camera unless motivated by the story. Express personality with weight, distance, gaze, microexpressions and unfinished or awkward motion. Avoid posing, studio staging and promotional lineups.",
                      "人物专注于彼此与眼前环境，不刻意看镜头，通过重心、距离、视线、微表情与未尽动作自然传递性格，避免摆拍与棚拍站排。"),
                .init("quiet", "克制留白",
                      "Let a tiny change of gaze, weight, or physical distance carry restrained emotion.",
                      "以极细微的视线偏移、重心变化或身距拉扯承载克制深沉的情绪。"),
                .init("gesture", "习惯与动作",
                      "Catch a spontaneous gesture that follows from the person's habits, focus and physical situation.",
                      "捕捉源自人物个人习惯、专注点与当下处境的自然下意识动作。"),
                .init("custom", "自定义表演", "", "")
            ]
        case .art: [.init("style", "独立画风", "", "")]
        case .identity:
            [.init("current", "按镜头取人物",
                   "Describe only people actually visible, using their exact names or registered aliases. Keep distinct features separate. Anchor identity to facial structure and stable marks; the current instant determines age, form, hair, wardrobe, injuries, expression and pose.",
                   "仅描绘实际入画的人物，区分各人独特辨识特征；五官与稳定特征保持一致，年龄状态、发型、服饰、伤势、神情与体态严格按当前瞬间呈现。")]
        case .scene:
            [.init("setting", "沿用地点档案",
                   "Keep the place recognizable through its layout, materials, landmarks, local culture and recurring objects.",
                   "通过空间布局、材质纹理、地标建筑、地域风物与常驻器物保持场景辨识度。")]
        case .continuity:
            [.init("script", "按分支和时间衔接",
                   "Respect the state at this instant, including damage, weather, costume, props, movement direction and eye lines. Adjacent frames may reveal different aspects of the same event.",
                   "严格衔接此刻的伤损、天气、衣着、持物、动势方向与视线关系。")]
        case .references:
            [.init("labeled", "按用途分别参考",
                   "Use each attached image solely for its stated purpose. Current facts supersede incidental details in any reference.",
                   "每张参考图仅用于其标明的用途，当前镜头的画面描述优先于参考图中的次要细节。")]
        }
    }
}

public enum StoryCinemaRatio: String, Codable, CaseIterable, Sendable {
    case configured, adaptive, square, landscape, portrait
    public var title: String {
        switch self {
        case .configured: "跟随生图配置"
        case .adaptive: "按镜头自动选择"
        case .square: "方形 1 ∶ 1"
        case .landscape: "横向 3 ∶ 2"
        case .portrait: "纵向 2 ∶ 3"
        }
    }
    public var size: String? {
        switch self {
        case .configured, .adaptive: nil
        case .square: "1024x1024"
        case .landscape: "1536x1024"
        case .portrait: "1024x1536"
        }
    }
}

public enum StoryCinemaPace: String, Codable, CaseIterable, Sendable {
    case adaptive, highlights, sequence
    public var title: String {
        switch self {
        case .adaptive: "随剧情决定"
        case .highlights: "只拍重点"
        case .sequence: "连续分镜"
        }
    }
    var instruction: String {
        instruction(for: .english)
    }
    func instruction(for language: StoryIllustrationPromptLanguage) -> String {
        switch language {
        case .chinese:
            switch self {
            case .adaptive: "依据叙事节奏决定镜头张数与落点。"
            case .highlights: "只选取最富表现力的一个关键瞬间。"
            case .sequence: "若段落适合连续展开，依次串联前后承接的分镜，每帧各具独立焦点。"
            }
        case .english:
            switch self {
            case .adaptive: "Let narrative rhythm determine the number and placement of frames."
            case .highlights: "Choose the one most revealing instant."
            case .sequence: "When the passage supports it, trace connected beats across successive frames. Give each frame one distinct purpose."
            }
        }
    }
}

/// A module override is independent of its neighbours. A custom note augments a selected
/// standard rule, or supplies the entire creative direction for a custom option.
public struct StoryCinemaRule: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var optionID: String
    public var note: String
    public init(_ module: StoryCinemaModule, enabled: Bool = true, optionID: String? = nil, note: String = "") {
        self.enabled = enabled
        self.optionID = optionID ?? module.options[0].id
        self.note = note
    }
}

public struct StoryCinemaSettings: Codable, Equatable, Sendable {
    public var ratio: StoryCinemaRatio = .configured
    public var pace: StoryCinemaPace = .adaptive
    private var overrides: [String: StoryCinemaRule] = [:]
    private var savedArt: StoryCinemaArt?

    public var design: StoryCinemaArt {
        get { savedArt ?? .init() }
        set { savedArt = newValue.isEmpty ? nil : newValue }
    }
    public init() {}

    public subscript(_ module: StoryCinemaModule) -> StoryCinemaRule {
        get { overrides[module.rawValue] ?? StoryCinemaRule(module) }
        set {
            // Importing a default rule clears an earlier override, just as
            // returning the controls to their defaults does in the editor.
            overrides[module.rawValue] = newValue == StoryCinemaRule(module) ? nil : newValue
        }
    }

    public func option(_ module: StoryCinemaModule) -> StoryCinemaModule.Option {
        let options = module.options
        let id = self[module].optionID
        return options.first { $0.id == id } ?? options[0]
    }

    public func imageLimit(_ requested: Int) -> Int {
        self[.storyboard].enabled && pace == .highlights ? 1 : requested
    }

    public var imageSize: String? { self[.camera].enabled ? ratio.size : nil }

    /// A deliberate wide or vertical composition takes precedence. When there is
    /// no such evidence, preserve the model's configured size.
    public func imageSize(for text: String, action: StoryCinemaAction, fallback: String) -> String {
        guard self[.camera].enabled, ratio == .adaptive else { return imageSize ?? fallback }
        let landscape = ["远景", "全景", "横向", "天际线", "横跨", "wide shot", "landscape", "panoram", "horizon"]
        let portrait = ["纵向", "竖构图", "仰望高塔", "直入云霄", "vertical", "portrait orientation", "towering"]
        if action == .wider || (!action.changesCamera && self[.camera].optionID == "wide") { return "1536x1024" }
        let horizontal = landscape.contains(where: { text.localizedCaseInsensitiveContains($0) })
        let vertical = portrait.contains(where: { text.localizedCaseInsensitiveContains($0) })
        guard horizontal != vertical else { return fallback }
        return horizontal ? "1536x1024" : "1024x1536"
    }

    /// Detailed direction is for the standalone director or the image request only.
    /// Inline story generation gets a concise preference and the existing tag grammar.
    public func direction(forStory: Bool = false, excluding: Set<StoryCinemaModule> = [], singleFrame: Bool = false,
                          language: StoryIllustrationPromptLanguage = .english) -> String {
        var lines: [String] = []
        for module in StoryCinemaModule.allCases where !excluding.contains(module) && self[module].enabled {
            let choice = option(module)
            if !forStory || choice.id != module.options[0].id {
                let text = choice.instruction(for: language)
                if !text.isEmpty { lines.append(text) }
            }
            if !singleFrame && module == .storyboard && (!forStory || pace != .adaptive) {
                lines.append(pace.instruction(for: language))
            }
            if module == .camera, let imageSize, !forStory, !singleFrame {
                lines.append(language == .chinese ? "构图画幅：\(imageSize)。" : "Compose for \(imageSize).")
            }
            let note = self[module].note.trimmingCharacters(in: .whitespacesAndNewlines)
            if !note.isEmpty { lines.append(note) }
        }
        return lines.joined(separator: "\n")
    }

    private static let key = "story.illustration.cinema.v1"
    public static func load(defaults: UserDefaults = .standard) -> Self {
        guard let data = defaults.data(forKey: key), let value = try? JSONDecoder().decode(Self.self, from: data)
        else { return .init() }
        return value
    }

    public func save(defaults: UserDefaults = .standard) throws {
        defaults.set(try JSONEncoder().encode(self), forKey: Self.key)
    }
}

/// An explicit module list prevents an imported camera or lighting preset from resetting
/// another setting. Imported styles never overwrite an unrelated local style with the same id.
public struct StoryCinemaPreset: Codable, Sendable {
    public enum Failure: LocalizedError {
        case invalid
        public var errorDescription: String? { "导演预设格式或版本不兼容，原设置已保留。" }
    }
    private let version: Int
    private let rules: [String: StoryCinemaRule]
    private let pace: StoryCinemaPace?
    private let ratio: StoryCinemaRatio?
    private let style: StoryImageStylePreset?
    private let design: StoryCinemaArt?

    // A built-in ID always resolves to the local definition. Never preview an imported
    // label or prompt while actually using a different built-in style at request time.
    private var effectiveStyle: StoryImageStylePreset? {
        guard let style, style.isBuiltIn else { return self.style }
        return StoryImageStylePreset.builtInPresets.first { $0.id == style.id }
    }

    public var modules: [StoryCinemaModule] {
        StoryCinemaModule.allCases.filter { rules[$0.rawValue] != nil }
    }

    public static func export(_ modules: Set<StoryCinemaModule> = Set(StoryCinemaModule.allCases),
                              defaults: UserDefaults = .standard) throws -> Data {
        guard !modules.isEmpty else { throw Failure.invalid }
        let settings = StoryCinemaSettings.load(defaults: defaults)
        let rules = Dictionary(uniqueKeysWithValues: modules.map { ($0.rawValue, settings[$0]) })
        let preset = Self(version: 1, rules: rules,
                          pace: modules.contains(.storyboard) ? settings.pace : nil,
                          ratio: modules.contains(.camera) ? settings.ratio : nil,
                          style: modules.contains(.art) ? StoryImageStyleStore.selectedPreset(defaults: defaults) : nil,
                          design: modules.contains(.art) && !settings.design.isEmpty ? settings.design : nil)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(preset)
    }

    public func summary(for module: StoryCinemaModule) -> String {
        guard let rule = rules[module.rawValue] else { return "" }
        var pieces: [String] = []
        if !rule.enabled { pieces.append("已关闭") }
        if module == .art, let style = effectiveStyle {
            pieces.append(style.name)
            if let design { pieces += design.summary }
            if !style.isBuiltIn { pieces.append(style.promptTokens) }
        } else if let option = module.options.first(where: { $0.id == rule.optionID }) {
            pieces.append(option.title)
        }
        if module == .camera, let ratio { pieces.append(ratio.title) }
        if module == .storyboard, let pace { pieces.append(pace.title) }
        if !rule.note.isEmpty { pieces.append(rule.note) }
        return pieces.joined(separator: " · ")
    }

    public static func decode(_ data: Data) throws -> Self {
        guard let preset = try? JSONDecoder().decode(Self.self, from: data) else { throw Failure.invalid }
        try preset.validate()
        return preset
    }

    private func validate() throws {
        let included = modules
        guard version == 1, !included.isEmpty, included.count == rules.count,
              included.contains(.camera) == (ratio != nil),
              included.contains(.storyboard) == (pace != nil),
              included.contains(.art) == (style != nil)
        else { throw Failure.invalid }
        for module in included {
            guard let rule = rules[module.rawValue],
                  module.options.contains(where: { $0.id == rule.optionID }) else { throw Failure.invalid }
        }
        if let design, !included.contains(.art) || !design.valid { throw Failure.invalid }
        if let style {
            guard effectiveStyle != nil,
                  !style.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !style.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Failure.invalid }
        }
    }

    public static func apply(_ data: Data, defaults: UserDefaults = .standard) throws {
        try apply(data, including: Set(StoryCinemaModule.allCases), defaults: defaults)
    }

    public static func apply(_ data: Data, including selection: Set<StoryCinemaModule>, defaults: UserDefaults = .standard) throws {
        try decode(data).apply(including: selection, defaults: defaults)
    }

    public func apply(including selection: Set<StoryCinemaModule>, defaults: UserDefaults = .standard) throws {
        try validate()
        let included = selection.intersection(modules)
        guard !included.isEmpty else { throw Failure.invalid }
        var settings = StoryCinemaSettings.load(defaults: defaults)
        for module in included {
            if let rule = rules[module.rawValue] { settings[module] = rule }
        }
        if included.contains(.camera), let ratio { settings.ratio = ratio }
        if included.contains(.art), let design { settings.design = design }
        if included.contains(.storyboard), let pace { settings.pace = pace }
        try settings.save(defaults: defaults)
        if included.contains(.art), let style = effectiveStyle {
            let existing = StoryImageStyleStore.allPresets(defaults: defaults)
            var selected = style
            if !style.isBuiltIn {
                if let match = existing.first(where: {
                    !$0.isBuiltIn && $0.name == style.name && $0.promptTokens == style.promptTokens && $0.subtitle == style.subtitle
                }) {
                    selected = match
                } else {
                    if existing.contains(where: { $0.id == style.id }) {
                        selected = .init(id: UUID().uuidString, name: style.name, subtitle: style.subtitle, promptTokens: style.promptTokens)
                    }
                    StoryImageStyleStore.saveCustomPreset(selected, defaults: defaults)
                }
            }
            StoryImageStyleStore.selectStyle(id: selected.id, defaults: defaults)
        }
    }
}
