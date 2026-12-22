import Foundation

/// The book-facing part of a question preview: metadata and opening, never a reading session or file URL.
public struct StoryBookContextDigest: Sendable, Equatable {
    public let chapterTitles: [String]
    public let excerpt: String

    // Disclosure scope for this preview, not an admission limit on the local book.
    static let previewChapters = 5
    init(chapterTitles: [String], excerpt: String) {
        self.chapterTitles = Array(chapterTitles.lazy.filter { !$0.isEmpty }.prefix(Self.previewChapters))
        self.excerpt = StoryOpeningText.bounded(excerpt)
    }
}

/// Sources attached locally to the exact prose used by the immutable generation draft.
/// Book identifiers and branch UUIDs are NOT serialized into the model payload.
public struct StoryBriefEntry: Sendable, Equatable {
    public enum Layer: String, Sendable { case canonOpening, playerIdentity, branchState, characterKnowledge, unresolved, historicalQuote, reunionQuote, recentAction, recentNarration, playerAction }
    public let layer: Layer
    public let sequence: Int?
    public let holder: String?
    public let reason: String
    public let text: String
    /// Local evidence coordinates in this branch's immutable turn text; not serialized into the request.
    public let sourceTurnID: UUID?
    public let sourceUTF8Offset: Int?
    init(_ layer: Layer, _ text: String, _ reason: String, sequence: Int? = nil, holder: String? = nil,
         sourceTurnID: UUID? = nil, sourceUTF8Offset: Int? = nil) {
        self.sourceTurnID = sourceTurnID; self.sourceUTF8Offset = sourceUTF8Offset
        self.layer = layer; self.text = text; self.reason = reason; self.sequence = sequence; self.holder = holder
    }
}

struct StorySceneMemory: Sendable {
    let entries: [StoryBriefEntry]
    let revision: Int
    static let empty = Self(entries: [], revision: 0)
    func text(for player: String) -> String {
        guard !entries.isEmpty else { return "" }
        var result = "本局已整理的现状（只约束本分支，不改写原著）："
        func add(_ title: String, _ rows: [StoryBriefEntry]) {
            guard !rows.isEmpty else { return }
            result += "\n" + title + rows.map { "\n" + $0.text }.joined()
        }
        func playerHolds(_ row: StoryBriefEntry) -> Bool { row.holder == "我" || row.holder == player }
        let knowledge = entries.filter { $0.layer == .characterKnowledge }
        add("本局实际状态 / 承诺", entries.filter { $0.layer == .branchState })
        add("玩家本人的认知：听闻未证只代表收到说法，不能覆盖后来亲见的记录。", knowledge.filter(playerHolds))
        add("其他人物的执笔参考：只供写列名人物的反应，不替玩家或第三人补知情。", knowledge.filter { !playerHolds($0) })
        add("尚有记忆缺口；此前现状可能已改变，按幕次核对原文。", entries.filter { $0.layer == .unresolved })
        add("历史引文：只作回忆，不是现在的状态；具名认知仍受原知情范围限制。", entries.filter { $0.layer == .historicalQuote })
        add("重逢候选引文：仅为本路线旧正文的原句。称呼相同不证明是同一人；提到事情不代表亲见、当前仍如此或玩家知道。与当前状态不同时以较新的有据记录为准。", entries.filter { $0.layer == .reunionQuote })
        return result
    }
}

public enum StoryIllustrationBatchMode: String, CaseIterable, Sendable { case concurrent, sequential }

public enum StoryIllustrationPromptLanguage: String, CaseIterable, Identifiable, Sendable {
    case chinese, english
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .chinese: "中文（默认）"
        case .english: "英文"
        }
    }
    public var subtitle: String {
        switch self {
        case .chinese: "中文直接描述画面、人物原名与空间站位，更贴合中文原著与定妆照绑定"
        case .english: "使用英文生图描述，适合偏好纯英文提示词的生图模型"
        }
    }
}

public enum StoryIllustrationShotMix: String, CaseIterable, Identifiable, Sendable {
    case balanced, characterFocused, scenicMood
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .balanced: "电影混搭（默认）"
        case .characterFocused: "偏向人物"
        case .scenicMood: "多出意境空镜"
        }
    }
    public var subtitle: String {
        switch self {
        case .balanced: "人物对手戏与夕阳、孤峰、古亭等空镜意境自然穿插"
        case .characterFocused: "优先捕捉角色互动、神态与关键动作"
        case .scenicMood: "积极穿插无人的环境空镜、天色光影与器物特写"
        }
    }
}

public enum StoryInlineImageGuidance {
    public static let enabledKey = "story.inlineImageGuidance.enabled"
    public enum Mode: String, CaseIterable, Sendable {
        case off, inline, directImage, directorAPI
        public var usesPostProcessing: Bool { self == .directImage || self == .directorAPI }
    }
    public static let directorFollowChatKey = "story.illustration.directorFollowChat"
    public static let modeKey = "story.illustration.mode", promptKey = "story.illustration.prompt", countKey = "story.illustration.count"
    public static func mode(defaults: UserDefaults = .standard) -> Mode {
        if let raw = defaults.string(forKey: modeKey) { return Mode(rawValue: raw) ?? .off }
        return defaults.object(forKey: enabledKey) as? Bool == false ? .off : .inline
    }
    public static func prompt(defaults: UserDefaults = .standard) -> String {
        let custom = defaults.string(forKey: promptKey)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return custom.isEmpty ? instruction : custom
    }
    public static func count(defaults: UserDefaults = .standard) -> Int { min(4, max(1, defaults.integer(forKey: countKey))) }

    public static let reuseSceneReferenceKey = "story.illustration.reuseSceneReference"
    public static func reuseSceneReference(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: reuseSceneReferenceKey)
    }
    public static let batchModeKey = "story.illustration.batchMode", sendReferenceImagesKey = "story.illustration.sendReferences"
    public static let includeSceneFactsKey = "story.illustration.includeSceneFacts", autoIllustrateKey = "story.illustration.auto"
    public static let promptLanguageKey = "story.illustration.promptLanguage"
    public static let shotMixKey = "story.illustration.shotMix"
    public static func promptLanguage(defaults: UserDefaults = .standard) -> StoryIllustrationPromptLanguage {
        defaults.string(forKey: promptLanguageKey).flatMap(StoryIllustrationPromptLanguage.init) ?? .chinese
    }
    public static func setPromptLanguage(_ language: StoryIllustrationPromptLanguage, defaults: UserDefaults = .standard) {
        defaults.set(language.rawValue, forKey: promptLanguageKey)
    }
    public static func shotMix(defaults: UserDefaults = .standard) -> StoryIllustrationShotMix {
        defaults.string(forKey: shotMixKey).flatMap(StoryIllustrationShotMix.init) ?? .balanced
    }
    public static func setShotMix(_ mix: StoryIllustrationShotMix, defaults: UserDefaults = .standard) {
        defaults.set(mix.rawValue, forKey: shotMixKey)
    }
    public static func batchMode(defaults: UserDefaults = .standard) -> StoryIllustrationBatchMode {
        defaults.string(forKey: batchModeKey).flatMap(StoryIllustrationBatchMode.init) ?? .concurrent
    }
    public static func setBatchMode(_ mode: StoryIllustrationBatchMode, defaults: UserDefaults = .standard) { defaults.set(mode.rawValue, forKey: batchModeKey) }
    private static func flag(_ key: String, _ defaults: UserDefaults) -> Bool { defaults.object(forKey: key) as? Bool ?? true }
    public static func sendReferenceImages(defaults: UserDefaults = .standard) -> Bool { flag(sendReferenceImagesKey, defaults) }
    public static func setSendReferenceImages(_ value: Bool, defaults: UserDefaults = .standard) { defaults.set(value, forKey: sendReferenceImagesKey) }
    public static func includeSceneFacts(defaults: UserDefaults = .standard) -> Bool { flag(includeSceneFactsKey, defaults) }
    public static func setIncludeSceneFacts(_ value: Bool, defaults: UserDefaults = .standard) { defaults.set(value, forKey: includeSceneFactsKey) }
    public static func autoIllustrate(defaults: UserDefaults = .standard) -> Bool { flag(autoIllustrateKey, defaults) }
    public static func setAutoIllustrate(_ value: Bool, defaults: UserDefaults = .standard) { defaults.set(value, forKey: autoIllustrateKey) }
    public static let allowInPureTavernKey = "story.illustration.allowInPureTavern"
    public static func allowInPureTavern(defaults: UserDefaults = .standard) -> Bool { flag(allowInPureTavernKey, defaults) }
    public static func setAllowInPureTavern(_ value: Bool, defaults: UserDefaults = .standard) { defaults.set(value, forKey: allowInPureTavernKey) }
    public static let instruction = "在选定的剧情段落后另起一行写入 [img: 中文画面描述]。严格忠实原著世界观与角色外貌穿搭（绝不擅自改动造型），以电影分镜剧照或概念美术原画的构图语言定格单一瞬间：写清中全景/广角空间站位、神态动作与氛围光影并写出入画人物原名；冲突戏以对峙蓄势与动作编排表现张力，服饰与魅力以剪裁材质和光影质感自然呈现；遇景物转场或情绪留白时可绘空无一人的意境空镜或器物特写。"
    public static let englishInstruction = "After each chosen passage, add a single [img: English scene description] line. Stay 100% faithful to the story's worldview and each character's canonical appearance and outfit. Frame one instant like a theatrical film still or literary concept illustration with clear staging, atmospheric lighting, poised action choreography, and tactile tailoring/material details; use uninhabited scenery or object close-ups for atmosphere."
    public static func formatGuidance(defaults: UserDefaults = .standard) -> String {
        let cinema = StoryCinemaSettings.load(defaults: defaults)
        let limit = cinema.imageLimit(count(defaults: defaults))
        let language = promptLanguage(defaults: defaults)
        let tagSample = language == .chinese ? "[img: 中文画面描述]" : "[img: 英文画面描述]"
        let format = "选定本幕最有画面感的节点。本回合写入 1 到 \(limit) 张。无论预设是否使用 <content>、<game_content>、<game> 等正文标签或工具回复字段，都请在对应正文段落后另起一行直接写入 \(tagSample)，不要放在正文容器之外或集中堆在末尾。"
        let mixHint = "不必每张图都出现人物；遇黄昏海面、远山孤亭、雨夜街巷或情绪留白处，可自然切换为无人的意境空镜或器物特写。"
        let preferences = cinema.direction(forStory: true, excluding: [.art, .identity, .scene, .continuity, .references])
        let rhythm = limit > 1 && cinema[.storyboard].enabled ? "相邻镜头各自表现行动、反应或余韵，按当时的站位、视线和持物衔接。" : ""
        return [format, mixHint, rhythm, preferences].filter { !$0.isEmpty }.joined(separator: "\n")
    }
    // Direct selection can choose a whole paragraph. Authenticate the copy by exact
    // content digest and adjacency before eliding it from the next text request.
    // Keep every authored image tag and all source/evidence coordinates intact.
    private static let localPrefix = "阅境直绘·"
    static func directTag(for passage: String) -> String {
        StoryImageTagParser.tag(for: localPrefix + StoryIllustrationSource.digest(passage) + " " + passage)
    }

    static func visiblePrompt(_ prompt: String) -> String {
        guard prompt.hasPrefix(localPrefix), let boundary = prompt.firstIndex(of: " ") else { return prompt }
        let body = String(prompt[prompt.index(after: boundary)...])
        guard !body.isEmpty, String(prompt[..<boundary]) == localPrefix + StoryIllustrationSource.digest(body) else { return prompt }
        return body
    }

    static func historyText(_ source: String) -> String {
        guard source.contains("\n[img: " + localPrefix) else { return source }
        var restored = source
        for case let .imagePrompt(passage) in StoryImageTagParser.split(source) {
            let annotation = "\n" + directTag(for: passage) + "\n"
            guard let span = restored.range(of: annotation, options: .literal),
                  restored[..<span.lowerBound].trimmingCharacters(in: .whitespaces).hasSuffix(passage) else { continue }
            restored.removeSubrange(span)
        }
        return restored
    }

    static func shouldInject(enabled: Bool, definitions: [String]) -> Bool {
        enabled && !definitions.contains { text in
            text.range(of: #"(?i)\[\s*img\s*:|<\s*image_prompt\b|\b(?:\w+_)?generate[_ -]?images?\b|\bimage[_ -]?(?:generation|prompt)\b|\btext[_ -]to[_ -]image\b|\btxt2img\b|生图提示词|插图提示词"#, options: .regularExpression) != nil
        }
    }
}

public struct StorySceneBrief: Sendable {
    public let sessionID: UUID
    public let bookID: String
    public let bookVersion: String
    public let entries: [StoryBriefEntry]
    let actionIndex: Int
    /// The end of in-chat messages before any trailing card instruction.
    /// Depths still use the original complete history, including that instruction.
    let chatEndIndex: Int
    let history: [StoryModelMessage]
    let continuationPrefill: StoryModelMessage?
    let regex: StoryRegexPipeline
    init(session: StorySession, turns: ArraySlice<StoryTurn>, memory: StorySceneMemory, action: String,
         regex baseRegex: StoryRegexPipeline = .init(), includeCardExamples: Bool = true, regexMacros: [String: String] = [:],
         includeCardSystem: Bool = true, includeCardPostHistory: Bool = true,
         namesInContent: Bool = false, actionAlreadyStored: Bool = false, storedPlayerName: String? = nil,
         reservingReply: Int? = nil, tavernPreset: Bool = false, expandTemplate: (String) -> String = { $0 }) {
        let card = session.speakerCard
        let activeRegex = baseRegex.addingSpeakerRules(for: session, macros: regexMacros)
        regex = activeRegex
        sessionID = session.id; bookID = session.bookID; bookVersion = session.versionID
        var identityText = "我扮演\(session.roleKind == .canon ? "原著角色" : "原创角色")：\(session.playerName)。身份说明：\(session.activePremise)"
        if session.interactionMode == .observe { identityText = "场外旁观者：\(session.playerName)。场景说明：\(session.activePremise)" }
        if session.profile?.cast != nil {
            if !session.personaText.isEmpty { identityText += "\n" + session.personaText }
        } else if let anchor = session.profile?.formattedAnchorText, !anchor.isEmpty { identityText += "\n" + anchor }
        let identity = StoryBriefEntry(.playerIdentity, identityText, "本局开局时由玩家指定，不是原著证据")
        let canon = StoryBriefEntry(.canonOpening, session.opening, "本书版本冻结的开篇节选；没有读取后文")
        var rows = [identity] + (session.opening.isEmpty ? [] : [canon])
        var messages: [StoryModelMessage] = []
        if session.isPureTavern {
            // Only material explicitly chosen at launch. A card-only chat has no
            // implicit narrator, original-novel contract or invented first user line.
            let setting = [session.activePremise, session.opening].filter { !$0.isEmpty }.joined(separator: "\n")
            if !setting.isEmpty { messages.append(StoryModelMessage(role: "system", content: setting).attributed(.opening)) }
        } else {
            rows += memory.entries
            let excerpt = session.opening.isEmpty ? "" : "\n原著依据（仅限开局节选，不代表所有人物知情）：\n" + canon.text
            messages.append(StoryModelMessage(role: "user", content: identity.text + excerpt).attributed(.character))
        }
        let group = session.activeCharacterNames.count > 1
        func named(_ text: String, name: String?, current: String) -> String {
            let label = name ?? current
            guard namesInContent || group || label != current, !label.isEmpty,
                  !text.hasPrefix(label + ":") else { return text }
            return label + ": " + text
        }
        // Keep identity and frozen canon at history[0]; card instructions and examples are not events.
        if includeCardSystem, let rawText = card?.systemPrompt, !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let text = expandTemplate(rawText)
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                messages.append(StoryModelMessage(role: "system", content: text).attributed(.character))
            }
        }
        if includeCardExamples, let rawText = card?.mesExample, !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let text = expandTemplate(rawText)
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if session.isPureTavern {
                    messages += StoryPresetSlot.examples(text, user: session.playerName, character: session.characterName,
                                                         fallbackRole: "system").map { $0.attributed(.character) }
                } else {
                    let row = StoryModelMessage(role: tavernPreset ? "system" : "user",
                                                content: "角色卡对白示例（非已发生事件）：\n" + text).attributed(.character)
                    messages.append(tavernPreset ? row.browserExtension(depth: 4) : row)
                }
            }
        }
        let depths = StoryRegexPipeline.visibleMessageDepths(in: turns, includingInput: !action.isEmpty)
        if let opening = session.displayOpening, !opening.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let regex = activeRegex.forOpening
            let source = "本局序幕（分支开场白，非原著引文）"
            let promptSource = session.isPureTavern ? opening : StoryInlineImageGuidance.historyText(opening)
            // Keep author-defined container tags such as <game> intact so preset
            // processors and history extractors see the same opening structure as turns.
            let cleanOpening = StoryThinkingExtractor.extract(from: promptSource, stripGameTags: false).prose.trimmingCharacters(in: .whitespacesAndNewlines)
            let expandedOpening = expandTemplate(cleanOpening.isEmpty ? promptSource : cleanOpening)
            let sourcedOpening = regex.apply(.source, to: expandedOpening, placement: .narration, depth: turns.count, visibleMessageDepth: depths.opening)
            let promptOpening = regex.apply(.promptHistory, to: sourcedOpening, placement: .narration, depth: turns.count, visibleMessageDepth: depths.opening)
            rows.append(.init(.branchState, opening, source))
            let useTavernOpening = session.isPureTavern || tavernPreset
            let text = useTavernOpening ? named(promptOpening, name: session.openingSpeakerName, current: session.characterName) : source + "：\n" + promptOpening
            messages.append(StoryModelMessage(role: "assistant", content: text).attributed(.opening))
        }
        if !session.isPureTavern, !memory.entries.isEmpty {
            let row = StoryModelMessage(role: tavernPreset ? "system" : "user",
                                        content: memory.text(for: session.playerName)).attributed(.continuity)
            messages.append(tavernPreset ? row.browserExtension(depth: 0) : row)
        }
        let turnCount = turns.count
        for (offset, turn) in turns.enumerated() where !turn.isSystem {
            let regex = activeRegex.forHistory(turn)
            let depth = max(0, turnCount - 1 - offset)
            if let action = turn.userText {
                let isOOC = turn.messageKind == .ooc
                rows.append(.init(.recentAction, action, isOOC ? "场外说明" : "最近回合内的玩家意图，不证明成功",
                                  sequence: turn.sequence, sourceTurnID: turn.id))
                let prompt = regex.apply(.promptHistory, to: action, placement: .action, depth: depth, visibleMessageDepth: depths[turn.sequence].action)
                let text = isOOC ? "[OOC: \(prompt)]" : named(prompt, name: turn.playerName, current: session.playerName)
                messages.append(StoryModelMessage(role: "user", content: text).attributed(.turn(turn.sequence)))
            }
            if let narration = turn.assistantText {
                rows.append(.init(.recentNarration, narration, "最近回合已保存的分支正文", sequence: turn.sequence, sourceTurnID: turn.id))
                let promptSource = session.isPureTavern ? narration : StoryInlineImageGuidance.historyText(narration)
                let prompt = regex.apply(.promptHistory, to: promptSource, placement: .narration, depth: depth, visibleMessageDepth: depths[turn.sequence].narration)
                let narrator = turn.messageKind == .narrator
                let text = narrator ? prompt : named(prompt, name: turn.speakerName, current: session.characterName)
                messages.append(StoryModelMessage(role: narrator ? "system" : "assistant", content: text).attributed(.turn(turn.sequence)))
            }
        }
        // Keep the full history for regex depths and evidence. An assistant
        // prefill is reserved before any card, preset or extension injection.
        if let reservingReply, let last = messages.last,
           last.role == "assistant", last.turnSequence == reservingReply {
            continuationPrefill = messages.removeLast()
        } else {
            continuationPrefill = nil
        }
        var actionSlot = messages.count
        if !action.isEmpty || actionAlreadyStored {
            let sourcedCurrentAction = actionAlreadyStored ? action : regex.apply(.source, to: action, placement: .action, depth: 0)
            let promptCurrentAction = regex.promptForCurrentInput(sourcedCurrentAction)
            rows.append(.init(.playerAction, sourcedCurrentAction, "本轮行动，结果尚未发生"))
            let text = named(promptCurrentAction, name: storedPlayerName, current: session.playerName)
            messages.append(StoryModelMessage(role: "user", content: text).attributed(.currentInput))
        }
        var chatEnd = messages.count
        if includeCardPostHistory, let rawText = card?.postHistoryInstructions, !rawText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let text = expandTemplate(rawText)
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                messages.append(.init(role: "system", content: text))
            }
        }
        if let depth = card?.depthPrompt {
            let expandedPrompt = expandTemplate(depth.prompt)
            // Keep identity/canon first: depth counts visible messages, never moves the frozen context.
            let protected = session.isPureTavern ? 0 : 1
            let slot = messages.count - min(max(0, depth.depth), max(0, messages.count - protected))
            messages.insert(.init(role: depth.role, content: expandedPrompt), at: slot)
            chatEnd = max(chatEnd, slot) + 1
            if slot <= actionSlot { actionSlot += 1 }
        }
        chatEndIndex = chatEnd
        actionIndex = actionSlot; entries = rows; history = messages
    }
    static let writerInstruction = "你负责执笔本局小说，不是与玩家聊天。让行动的后果发生在场景中，不替玩家做重大决定。仅引用已提供的原著依据；分支事件不改写原著。分别核对每个人当时能知道什么，听闻不等于证实，在场不等于认出。承诺、履行和失约是不同事件，证据不足时不替人物下结论。"
}
