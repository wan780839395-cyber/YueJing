import Foundation
import os

public enum StoryCinemaReferencePurpose: String, Codable, CaseIterable, Sendable {
    case identity, costume, style, setting, composition, action, prop
    public var title: String {
        switch self {
        case .identity: "身份"
        case .costume: "服装"
        case .style: "画风"
        case .setting: "场景"
        case .composition: "构图"
        case .action: "动作"
        case .prop: "道具"
        }
    }

    public func label(for subject: String = "") -> String {
        label(for: subject, language: .english)
    }

    public func label(for subject: String = "", language: StoryIllustrationPromptLanguage) -> String {
        let name = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        switch language {
        case .chinese:
            let restriction = switch self {
            case .identity: "仅参考身份容貌。保持面部五官结构与稳定辨识特征，发型、年龄状态、衣着、姿势、神情与机位严格服从本镜头画面描述。"
            case .costume: "仅参考服饰设计。沿用布料、剪裁、材质与配色，不借用图中人物的长相与身份。"
            case .style: "仅参考画风媒介。沿用绘画媒介、笔触肌理与整体色调，不借用图中人物与场景内容。"
            case .setting: "仅参考场景空间。保持建筑风貌与空间布局，不沿用图中人物、姿势或衣着。"
            case .composition: "仅参考构图视角。沿用机位、景别与画面平衡关系。"
            case .action: "仅参考动作动态。沿用肢体姿态、重心与空间关系，不借用图中人物长相。"
            case .prop: "仅参考器物外观。保持该物品的造型、材质与标志性细节。"
            }
            return name.isEmpty ? restriction : "「\(name)」——\(restriction)"
        case .english:
            let restriction = switch self {
            case .identity: "Identity only. Match facial structure and stable distinguishing features. This shot determines hair, age, clothing, pose, expression and viewpoint."
            case .costume: "Costume only. Use the fabric, cut, materials and colours, ignoring the wearer's identity."
            case .style: "Art style only. Use the medium, stroke texture and palette, ignoring the depicted subjects."
            case .setting: "Setting only. Maintain architecture and spatial layout. Do not transfer any people, poses or costumes."
            case .composition: "Composition only. Use the viewpoint, framing and visual balance."
            case .action: "Action only. Use the gesture, weight and spatial relationship without borrowing identity."
            case .prop: "Prop only. Match its shape, material and distinctive marks."
            }
            return name.isEmpty ? restriction : "\(name) — \(restriction)"
        }
    }
}

/// Explicit, single-shot attachments stay in memory. Neither the gallery index nor
/// a shareable director preset receives the user's source image data or local URL.
public struct StoryCinemaReference: Identifiable, Sendable {
    public let id = UUID()
    public var purpose: StoryCinemaReferencePurpose
    public var subject: String
    public let data: Data
    public init(purpose: StoryCinemaReferencePurpose, subject: String = "", data: Data) {
        self.purpose = purpose
        self.subject = subject
        self.data = data
    }
}

public enum StoryCinemaAction: String, Codable, CaseIterable, Sendable, Identifiable {
    public var id: String { rawValue }
    case redraw, viewpoint, moment, closer, wider, firstPerson, style, correctIdentity, edit, custom
    public var title: String {
        switch self {
        case .redraw: "重新生成"
        case .viewpoint: "换个机位"
        case .moment: "换个剧情瞬间"
        case .closer: "拉近镜头"
        case .wider: "拉远镜头"
        case .firstPerson: "切换第一人称"
        case .style: "更换画风"
        case .correctIdentity: "修正人物形象"
        case .edit: "局部修改"
        case .custom: "自由要求"
        }
    }

    var changesCamera: Bool { self == .viewpoint || self == .closer || self == .wider || self == .firstPerson }
    var instruction: String {
        instruction(for: .english)
    }
    func instruction(for language: StoryIllustrationPromptLanguage) -> String {
        switch language {
        case .chinese:
            switch self {
            case .redraw: ""
            case .viewpoint: "改换明显不同的摄影机位重拍同一瞬间，保持空间地理与动作不变。"
            case .moment: "将所选片段作为同一故事中的独立瞬间呈现。"
            case .closer: "拉近镜头聚焦此刻最具变化的细节，不改变正在发生的事件。"
            case .wider: "拉远镜头展现周围环境与空间尺度，同时保留核心事件。"
            case .firstPerson: "切换为视角人物亲眼所见的第一人称镜头，不把观察者画成外部人物。"
            case .style: "以当前选定的美术画风重新演绎本镜头，替换原先绘画风格。"
            case .correctIdentity: "依据当前人物档案与核准定妆照重新还原正确人物形象，忽略旧版偏差。"
            case .edit: "仅对所提供底图的指定局部进行修改，其余部分尽量保持原貌。"
            case .custom: "保留原有叙事事件，并按下列视觉修正要求调整画面。"
            }
        case .english:
            switch self {
            case .redraw: ""
            case .viewpoint: "Reshoot this same instant from a materially different viewpoint. Preserve the geography and the action."
            case .moment: "Show the selected beat as a separate instant in the same story."
            case .closer: "Move closer to what changes in this instant, without changing the event."
            case .wider: "Pull back to reveal the surrounding space and scale while preserving the event."
            case .firstPerson: "Reshoot from the viewpoint character's own eyes, without showing that observer as an external subject."
            case .style: "Replace the previous rendering style with the chosen art direction for this shot."
            case .correctIdentity: "Reconstruct the correct person from the current identity and approved reference. Ignore the previous rendition."
            case .edit: "Edit only the requested region of the supplied base image, preserving the rest as closely as possible."
            case .custom: "Retain the narrative event while applying the following visual changes."
            }
        }
    }
}

public struct StoryCinemaRetake: Sendable {
    public var action: StoryCinemaAction
    public var detail: String
    public var offset: Int
    public var references: [StoryCinemaReference]
    public var textOnly: Bool

    public init(action: StoryCinemaAction = .redraw, detail: String = "", offset: Int = 0,
                references: [StoryCinemaReference] = [], textOnly: Bool = false) {
        self.action = action
        self.detail = detail
        self.offset = offset
        self.references = references
        self.textOnly = textOnly
    }
}

public enum StoryCinemaIssue: LocalizedError, Equatable, Sendable {
    case missingStyle, staleStyle, disabledArt, missingSubject, ambiguousSubject, missingBase, noMoment, disabledReferences, stale, unavailable, missingModel
    public var errorDescription: String? {
        switch self {
        case .missingStyle: "本次没附画风参考图。请在「再拍一条」添加画风参考，或改选其他画风。"
        case .staleStyle: "无法在当前剧情中核对这张画风参考。请重新选图，或改选其他画风。"
        case .disabledArt: "美术画风已关闭。请先在电影导演里开启，再选择新画风。"
        case .missingSubject: "身份参考需要写明画面中的人物姓名。"
        case .ambiguousSubject: "有多名人物使用这个名字，请在身份参考处填写能区分他们的姓名或别名。"
        case .missingBase: "局部修改需要当前画面和参考图权限。请检查原图是否可读。"
        case .noMoment: "没有找到这个瞬间。可选择相邻段落，或自行描述想拍的瞬间。"
        case .disabledReferences: "参考图发送已关闭。请移除附件或开启参考图后再拍。"
        case .stale: "等待期间人物、场景或权限发生变化。这次未采用，请按当前状态重拍。"
        case .unavailable: "镜头内容已不可用。"
        case .missingModel: "尚未配置生图模型。请在「设置 → 模型配置」中选择生图模型。"
        }
    }
}

/// Only evidence about a rendered version, never the mutable input attachments.
public struct StoryCinemaTake: Codable, Equatable, Sendable {
    public let action: StoryCinemaAction
    public let offset: Int
    public let labels: [String]
    public let receipt: StoryImageReferenceReceipt
    public let size: String
    public let notes: [String]?
    public let evidence: StoryCinemaEvidence?
    public let film: StoryFilmReport?

    public init(action: StoryCinemaAction, offset: Int, labels: [String], receipt: StoryImageReferenceReceipt, size: String,
                notes: [String]? = nil, evidence: StoryCinemaEvidence? = nil, film: StoryFilmReport? = nil) {
        self.action = action
        self.offset = offset
        self.labels = labels
        self.receipt = receipt
        self.size = size
        self.notes = notes
        self.evidence = evidence
        self.film = film
    }
}

/// Immutable chooser for the saved turn. Retake offsets are relative to the original
/// illustration, including when selecting a new instant from an earlier retake.
public struct StoryCinemaMoments: Sendable {
    public let anchor: Int
    public let paragraphs: [String]

    public func position(at offset: Int) -> Int? {
        let value = anchor.addingReportingOverflow(offset)
        guard !value.overflow, paragraphs.indices.contains(value.partialValue) else { return nil }
        return value.partialValue
    }

    public func adjacent(to offset: Int) -> Int? {
        if anchor == -1, offset == 0, !paragraphs.isEmpty { return 1 }
        guard let start = position(at: offset), paragraphs.count > 1 else { return nil }
        let target = start == 0 ? 1 : start - 1
        return target - anchor
    }
}

/// Read the state at a specific beat on a background executor. A gallery redraw and its
/// inline counterpart call the same resolver. Detached images have no implied cast.
public struct StoryCinemaFrame: Sendable {
    public let sheets: [StoryCharacterVisualSheet]
    public let context: String
    public let world: StoryWorldVisualProfile
    public let locations: [StoryCinemaLocation]

    public init(sheets: [StoryCharacterVisualSheet] = [], context: String = "",
                world: StoryWorldVisualProfile = .init(), locations: [StoryCinemaLocation] = []) {
        self.sheets = sheets
        self.context = context
        self.world = world
        self.locations = locations
    }

    static func snapshot(sessionID: UUID?, scene: StoryIllustrationScene, prompt: String, offset: Int,
                         includeLocations: Bool = true, direct: StoryDirectCinema? = nil) -> Self {
        guard let sessionID, let source = scene.source else { return .init() }
        let shot = StorySceneContinuity.shot(sessionID: sessionID, source: source,
                                             imageIndex: scene.imageIndex, prompt: prompt, slot: scene.slot,
                                             original: scene.originalPrompt, offset: offset,
                                             directShot: direct != nil)
        let context = direct?.script.crossedScene == true ? "" : shot.context
        return .init(sheets: shot.sheets, context: context, world: StoryWorldVisualStore.load(sessionID: sessionID),
                     locations: includeLocations ? StoryCinemaLocationStore.load(sessionID: sessionID, through: source.sequence) : [])
    }

    public static func preview(sessionID: UUID?, scene: StoryIllustrationScene, prompt: String, offset: Int) async -> Self {
        snapshot(sessionID: sessionID, scene: scene, prompt: prompt, offset: offset, includeLocations: false)
    }

    public static func moments(sessionID: UUID?, scene: StoryIllustrationScene,
                               store: LibraryStore? = nil, display: StoryCinemaDisplay? = nil) async -> StoryCinemaMoments? {
        guard let sessionID, let source = scene.source else { return nil }
        let recorded = StorySceneContinuity.moments(sessionID: sessionID, source: source,
                                                   imageIndex: scene.imageIndex, slot: scene.slot,
                                                   original: scene.originalPrompt)
        if StoryInlineImageGuidance.mode() == .directImage, let store, let display {
            do {
                guard display.sessionID == sessionID, await display.isCurrent(),
                      let page = try await store.directCinemaPage(sessionID: sessionID, source: source) else { return nil }
                if let choices = try StoryDirectCinema.moments(page: page, display: display, scene: scene) {
                    if let recorded, recorded.index != choices.anchor || recorded.paragraphs.count != choices.paragraphs.count {
                        return nil
                    }
                    return choices
                }
            } catch { return nil }
        }
        return recorded.map { StoryCinemaMoments(anchor: $0.index, paragraphs: $0.paragraphs) }
    }
}

public struct StoryCinemaRender: Sendable {
    public let prompt: String
    public let basePrompt: String
    public let size: String
    public let imageData: Data
    public let take: StoryCinemaTake
}

public enum StoryCinemaShot {
    struct Plan: Equatable, Sendable {
        let prompt: String
        let paths: [String]
        let labels: [String]
        let size: String
        let notes: [String]
        var styleSource: StoryIllustrationSource?
        var direct: StoryDirectCinema?
        var people: [String] = []
        var film: StoryFilmReport?
        var bodyIdentities: [UUID: UUID?] = [:]
    }

    static func plan(base: String, retake: StoryCinemaRetake, style: StoryImageStylePreset,
                     genre: StoryWorldGenre, frame: StoryCinemaFrame, cinema: StoryCinemaSettings,
                     size: String, priorSetting: String? = nil, editBase: String? = nil, styleReference: String? = nil,
                     direct: StoryDirectCinema? = nil, prior: StoryFilmCarry? = nil,
                     position: Int = 0, turn: Int? = nil, filmEnabled: Bool = true,
                     defaults: UserDefaults = .standard) throws -> Plan {
        let text = base.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw StoryCinemaIssue.unavailable }
        let canReference = !retake.textOnly && cinema[.references].enabled && StoryInlineImageGuidance.sendReferenceImages(defaults: defaults)
        guard canReference || retake.references.isEmpty else { throw StoryCinemaIssue.disabledReferences }
        let usesArt = cinema[.art].enabled
        guard usesArt || retake.action != .style else { throw StoryCinemaIssue.disabledArt }

        let people = cinema[.identity].enabled ? frame.sheets.filter { $0.dossier.isKnown } : []
        let language = StoryInlineImageGuidance.promptLanguage(defaults: defaults)
        let mode = StoryInlineImageGuidance.mode(defaults: defaults)
        let isDirectorManaged = (mode == .directorAPI && direct == nil)
        var cues = direct?.script.cues ?? text
        var viewpoint: StoryCharacterVisualSheet?
        if let player = direct?.viewpoint, let index = StoryPeople.uniqueIndex(name: player, in: people),
           people[index].isProtagonist, people[index].locked {
            viewpoint = people[index]
            cues += "\n" + player
        }
        // In AI director mode, trust the director's scene-faithful prompt instead of mechanically
        // appending static outfit/weapon keyword overrides from local heuristics, while still
        // binding all matching character portraits cleanly.
        let resolved = StoryCharacterVisualStore.resolveSceneVisualContext(for: cues, sheets: people,
                                                                            preserveText: direct != nil || isDirectorManaged,
                                                                            language: language)
        let current = direct == nil ? resolved.consistency.prompt : ""
        let anchor: String
        if cinema[.scene].enabled && frame.world.enabled {
            anchor = StoryWorldVisualStore.applyWorldAnchor(to: current, genre: genre, profile: frame.world, language: language).prompt
        } else {
            anchor = current
        }
        let styled = StoryImageStylePreset.composePrompt(base: anchor, style: usesArt ? style : nil, language: language)
        let useFacts = cinema[.continuity].enabled && StoryInlineImageGuidance.includeSceneFacts(defaults: defaults)
        let facts = !useFacts ? "" : (direct == nil ? StoryAppearance.correct(frame.context, matching: resolved.matchedSheets) : frame.context)
        var lines = styled.isEmpty ? [] : [styled]
        if let direct {
            if direct.descriptionOrigin != nil {
                lines.append("【原镜头描述，保留构图与意图，事实服从当时原文】\n" + text)
            }
            lines.append(direct.script.excerpt)
            let identities = StoryAppearance.directIdentities(in: direct.script.cues, matching: resolved.matchedSheets,
                                                               viewpoint: viewpoint?.id)
            if !identities.isEmpty {
                lines.append("【已知人物，仅供辨认，服饰、外貌变化与动作按此刻原文】\n" + identities.joined(separator: "\n"))
            }
            lines.append(direct.script.guidance)
        }
        if !facts.isEmpty {
            lines.append((language == .chinese ? "【此刻剧情衔接】\n" : "State at this instant\n") + facts)
        }
        if cinema[.scene].enabled {
            let scene = cues + "\n" + facts
            for location in frame.locations where location.appears(in: scene) {
                lines.append("\(location.name) · \(location.features)")
            }
        }

        var notes: [String] = []
        if let direct {
            if !direct.script.hasContext && direct.scope != .fragment {
                notes.append("此刻之前没有可核对的同场前文，仅使用当前片段。")
            }
            if direct.script.hasDialogue {
                notes.append("引语保留原话与语气。仅在引语中出现的称呼不用于匹配定妆照。")
            }
            if cinema[.identity].enabled {
                let names = StoryPeople.Names(people)
                if names.hasAmbiguousMention(in: cues) {
                    notes.append("同名或共用别名无法单独确认身份，未按该称呼指定定妆照。")
                } else if resolved.matchedSheets.isEmpty {
                    notes.append("没有可唯一匹配的已知形象，未自动指定人物。")
                }
            } else {
                notes.append("已关闭人物档案，未自动匹配定妆照。")
            }
        }
        var paths: [String] = []
        var labels: [String] = []
        var assigned = Set<UUID>()
        for attachment in retake.references {
            var label = attachment.subject
            if attachment.purpose == .identity {
                let name = StoryPeople.key(attachment.subject)
                guard !name.isEmpty else { throw StoryCinemaIssue.missingSubject }
                if let index = StoryPeople.uniqueIndex(name: name, in: resolved.matchedSheets) {
                    let person = resolved.matchedSheets[index]
                    assigned.insert(person.id)
                    label = person.name
                } else if resolved.matchedSheets.contains(where: { StoryPeople.matches(name, $0) }) {
                    throw StoryCinemaIssue.ambiguousSubject
                }
            }
            labels.append(attachment.purpose.label(for: label, language: language))
        }
        if usesArt, style.id == "style-reference", !retake.references.contains(where: { $0.purpose == .style }) {
            guard canReference, let styleReference else { throw StoryCinemaIssue.missingStyle }
            paths.append(styleReference)
            labels.append(StoryCinemaReferencePurpose.style.label(language: language))
        }
        if retake.action == .edit {
            guard canReference, let editBase else { throw StoryCinemaIssue.missingBase }
            paths.append(editBase)
            labels.append(language == .chinese
                ? "局部修改底图，仅按要求调整指定局部，其余尽量保持原貌。"
                : "Base image for a local edit. Follow the requested change only.")
        }
        var portraitBoundIDs = assigned
        if canReference {
            var missingPortrait = false
            var boundPortraits: [String] = []
            // Preserve the exact first-mention ordering even when one face was overridden manually.
            for path in resolved.referenceImagePaths {
                guard let person = resolved.matchedSheets.first(where: { $0.portraitDisplayPath == path }),
                      !assigned.contains(person.id) else { continue }
                guard let valid = person.portraitReferencePath else {
                    missingPortrait = true
                    notes.append("\(person.name)的定妆照文件无法读取，本镜头依照文字。")
                    continue
                }
                paths.append(valid)
                labels.append(StoryCinemaReferencePurpose.identity.label(for: person.name, language: language))
                boundPortraits.append(person.name)
                portraitBoundIDs.insert(person.id)
            }
            if !boundPortraits.isEmpty {
                let offset = retake.references.count + (retake.action == .edit ? 1 : 0) + (usesArt && style.id == "style-reference" && !retake.references.contains(where: { $0.purpose == .style }) ? 1 : 0)
                let mapping = boundPortraits.enumerated().map { idx, name in
                    language == .chinese
                        ? "第\(offset + idx + 1)张参考图对应「\(name)」的容貌"
                        : "Reference image #\(offset + idx + 1) is \(name)'s facial identity"
                }.joined(separator: language == .chinese ? "；" : "; ")
                lines.append(language == .chinese
                    ? "【参考图人物绑定】\(mapping)。仅继承各人五官与稳定辨识特征，站位、动作、表情与衣着严格服从本镜头画面描述，切勿张冠李戴。"
                    : "Reference portrait mapping: \(mapping). Match facial identity only; follow this shot's staging, poses, expressions and clothing without swapping characters.")
            }
            let changedBody = frame.sheets.contains { person in
                person.bodyIdentity != nil && ([person.name] + person.aliases).contains {
                    !StoryPeople.Names.ranges(of: StoryPeople.key($0), in: cues).isEmpty
                }
            }
            if labels.isEmpty, !missingPortrait, retake.action != .correctIdentity, retake.action != .edit,
               cinema[.continuity].enabled, cinema[.scene].enabled,
               StoryInlineImageGuidance.batchMode(defaults: defaults) == .sequential,
               StoryInlineImageGuidance.reuseSceneReference(defaults: defaults),
               !changedBody, direct?.script.crossedScene != true,
               let priorSetting {
                paths.append(priorSetting)
                labels.append(StoryCinemaReferencePurpose.setting.label(language: language))
            }
        }
        // When a matched character has a saved dossier/profile but no portrait photo yet,
        // supply their canonical appearance dossier so the main illustration stays on-model
        // without blocking on portrait rendering.
        if direct == nil, cinema[.identity].enabled {
            let unportraited = resolved.matchedSheets.filter { !portraitBoundIDs.contains($0.id) }
            if !unportraited.isEmpty {
                let profiles = StoryAppearance.directIdentities(in: cues, matching: unportraited, viewpoint: nil)
                if !profiles.isEmpty {
                    lines.append((language == .chinese
                        ? "【入画人物档案参考（尚未定妆，仅参考五官体貌与辨识特征，衣着动作严格服从本镜头描述）】\n"
                        : "Character appearance dossiers (no portrait yet; match facial and physical identity only, follow this shot for clothes and staging):\n")
                        + profiles.joined(separator: "\n"))
                }
            }
        }
        var film: StoryFilmReport?
        if mode != .off {
            var excluded: Set<StoryCinemaModule> = mode == .directImage ? [] : [.storyboard]
            if filmEnabled {
                let focus = direct?.script.excerpt.split(separator: "\n").last.map(String.init) ?? text
                let fromScript = direct != nil && direct?.descriptionOrigin == nil
                let carry = direct?.script.crossedScene == false && direct?.scope != .fragment ? prior : nil
                var report = StoryFilmDirection.build(
                    focus: focus, cues: cues, facts: facts, prior: carry, position: position, turn: turn,
                    people: resolved.matchedSheets, settings: cinema, action: retake.action, defaults: defaults,
                    source: direct?.descriptionOrigin?.kind.title ?? (fromScript ? "直绘 · 取景原文" : "本镜已有描述"),
                    places: frame.locations, leadIn: direct?.script.leadIn ?? "", viewpoint: viewpoint?.name)
                // Inline, preset and director descriptions keep their own staging.
                // A retake's explicit instructions supersede any suggested camera.
                if !fromScript || retake.action == .edit {
                    report.beat = ""
                    report.camera = ""
                    report.light = ""
                }
                // In AI director mode, strip local dictionary-based acting/continuity boilerplate
                // so the image model follows the director's exact prose staging instead of generic cues.
                if isDirectorManaged {
                    report.acting = []
                    report.continuity = []
                }
                // Direct scope omits the long default template. Keep a brief
                // natural-performance cue even before a new actor has a dossier.
                if fromScript, retake.action != .edit, report.acting.isEmpty,
                   cinema[.performance].enabled, cinema[.performance].optionID == "natural",
                   cinema[.performance].note.isEmpty,
                   !resolved.matchedSheets.isEmpty || direct?.script.hasDialogue == true {
                    report.acting = ["若有人入画，让视线和重心跟着现场动作走，剧情需要时才看镜头。"]
                }
                if !report.camera.isEmpty && cinema[.camera].note.isEmpty { excluded.insert(.camera) }
                if !report.light.isEmpty && cinema[.lighting].note.isEmpty { excluded.insert(.lighting) }
                if !report.beat.isEmpty, cinema[.storyboard].optionID == "adaptive",
                   cinema[.storyboard].note.isEmpty { excluded.insert(.storyboard) }
                lines += report.directions
                report.origin = direct?.descriptionOrigin
                film = report
            }
            if labels.isEmpty { excluded.insert(.references) }
            if retake.action.changesCamera {
                excluded.insert(.camera)
                if cinema[.storyboard].optionID == "pov" { excluded.insert(.storyboard) }
            }
            if isDirectorManaged {
                let customNotes = StoryCinemaModule.allCases
                    .filter { !excluded.contains($0) && cinema[$0].enabled }
                    .compactMap { module -> String? in
                        let note = cinema[module].note.trimmingCharacters(in: .whitespacesAndNewlines)
                        return note.isEmpty ? nil : "\(module.title)：\(note)"
                    }
                if !customNotes.isEmpty { lines.append(customNotes.joined(separator: "\n")) }
            } else {
                let direction = cinema.direction(forStory: direct != nil, excluding: excluded, singleFrame: true, language: language)
                if !direction.isEmpty { lines.append(direction) }
            }
            lines.append(language == .chinese
                ? "呈现这一个具体瞬间，画面干净，无字幕、无水印、无漫画分格边框，让动作、空间与光影传递情绪。"
                : "Render one concrete instant, without captions, watermarks or panel borders. Let visible action and the surrounding space carry the emotion.")
        }
        let requested = cinema.imageSize(for: text, action: retake.action, fallback: size)
        if cinema[.camera].enabled && cinema.ratio != .configured {
            lines.append(language == .chinese ? "构图画幅：\(requested)。" : "Compose for \(requested).")
        }
        let detail = retake.detail.trimmingCharacters(in: .whitespacesAndNewlines)
        let actionInstruction = retake.action.instruction(for: language)
        if !actionInstruction.isEmpty { lines.append(actionInstruction) }
        if !detail.isEmpty {
            lines.append((language == .chinese ? "本条重拍修正要求：\n" : "For this take, apply the reader's correction\n") + detail)
        }
        let bodies = Dictionary(uniqueKeysWithValues: resolved.matchedSheets.map { ($0.id, $0.bodyIdentity) })
        return .init(prompt: lines.joined(separator: "\n"), paths: paths, labels: labels, size: requested,
                     notes: notes, direct: direct, people: resolved.matchedSheets.map(\.name), film: film,
                     bodyIdentities: bodies)
    }

    /// Local selection is repeated after a queue wait to avoid sending a superseded body,
    /// a stale photo or an attachment after permission was revoked. No extra model request.
    public static func render(sessionID: UUID?, scene: StoryIllustrationScene, base: String, style: StoryImageStylePreset,
                              genre: StoryWorldGenre, retake: StoryCinemaRetake, configuration: StoryImageModelConfiguration,
                              automatic: Bool, priorSetting: String? = nil, editBase: String? = nil,
                              store: LibraryStore? = nil, priorSource: StoryIllustrationSource? = nil,
                              display: StoryCinemaDisplay? = nil, origin: StoryFilmOrigin? = nil,
                              onQueueStateChange: (@Sendable (Bool) async -> Void)? = nil,
                              fetch: StoryImageGenerator.Fetch? = nil) async throws -> StoryCinemaRender {
        try Task.checkCancellation()
        // A local edit can fail after a shot is queued. Check again at the
        // network boundary so a delayed notification cannot cause a redraw.
        @Sendable func checkLinks() throws {
            if automatic, let sessionID,
               !StoryImageGalleryArchive.allowsAutomaticRender(sessionID: sessionID, sequence: scene.source?.sequence) {
                throw CancellationError()
            }
        }
        try checkLinks()
        let direct: StoryDirectCinema?
        let mode = StoryInlineImageGuidance.mode()
        let verifiedOrigin: StoryFilmOrigin?
        if let origin, let sessionID, let source = scene.source, origin.matches(sessionID: sessionID, source: source) {
            verifiedOrigin = origin
        } else {
            verifiedOrigin = nil
        }
        if let display, mode != display.mode { throw StoryCinemaIssue.stale }
        let expanded = verifiedOrigin?.permits(mode) == true && display?.modelContext == true && retake.offset == 0
        if mode == .directImage || expanded,
           retake.offset != 0 || base.utf8.elementsEqual(scene.originalPrompt.utf8), let sessionID, let store,
           let display, let source = scene.source {
            // A now-hidden answer may still be in a queued image card. Do not
            // fall through to sending that old card's prompt without projection.
            guard display.sessionID == sessionID,
                  let page = try await store.directCinemaPage(sessionID: sessionID, source: source)
            else { throw StoryCinemaIssue.stale }
            direct = try StoryDirectCinema.resolve(page: page, display: display, scene: scene, base: base,
                                                   scope: display.scope, offset: retake.offset, origin: expanded ? verifiedOrigin : nil)
        } else {
            direct = nil
        }
        try Task.checkCancellation()
        let carry: StoryFilmCarry?
        if let direct, !direct.script.crossedScene, direct.scope != .fragment, let source = scene.source,
           let display, let store, StoryFilmCarry.allowed(.load()) {
            carry = await display.previous(before: source, store: store)
        } else {
            carry = nil
        }
        try Task.checkCancellation()
        if let sessionID, let sequence = scene.source?.sequence {
            await StoryCastIndexingBarrier.shared.waitIfRunning(sessionID: sessionID, turn: sequence)
            try Task.checkCancellation()
        }
        @Sendable func prepare() throws -> Plan {
            let settings = StoryCinemaSettings.load()
            if let direct {
                if StoryInlineImageGuidance.mode() != mode || StoryCinemaScope.load() != direct.scope {
                    throw StoryCinemaIssue.stale
                }
                if let origin = direct.descriptionOrigin, !origin.permits(mode) { throw StoryCinemaIssue.stale }
            }
            let frame = StoryCinemaFrame.snapshot(sessionID: sessionID, scene: scene, prompt: direct?.script.cues ?? base,
                                                  offset: retake.offset, includeLocations: settings[.scene].enabled, direct: direct)
            var guide: (path: String, source: StoryIllustrationSource)?
            if let sessionID, style.id == "style-reference", settings[.art].enabled, settings[.references].enabled,
               StoryInlineImageGuidance.sendReferenceImages(), !retake.textOnly,
               !retake.references.contains(where: { $0.purpose == .style }) {
                guide = try StoryImageGalleryArchive.styleReferencePathAndSource(for: scene, sessionID: sessionID, targetOffset: retake.offset)
            }
            var candidate = try plan(base: base, retake: retake, style: style, genre: genre, frame: frame, cinema: settings,
                                     size: configuration.size, priorSetting: priorSetting, editBase: editBase,
                                     styleReference: guide?.path, direct: direct, prior: carry,
                                     position: scene.imageIndex ?? 0, turn: scene.source?.sequence,
                                     filmEnabled: display != nil && (direct != nil || verifiedOrigin != nil))
            if let verifiedOrigin {
                candidate.film?.origin = verifiedOrigin
                if direct == nil { candidate.film?.source = verifiedOrigin.kind.title + " · 镜头描述" }
            }
            candidate.styleSource = guide?.source
            return candidate
        }
        let prepared = try prepare()
        let latestPlan = OSAllocatedUnfairLock(initialState: prepared)
        @Sendable func checkSavedSource() async throws {
            let active = latestPlan.withLock { $0 }
            guard let store, let sessionID else {
                if active.styleSource != nil { throw StoryCinemaIssue.staleStyle }
                return
            }
            if let guide = active.styleSource, guide != scene.source,
               try await store.isCurrentIllustrationSource(guide, sessionID: sessionID) == false {
                throw StoryCinemaIssue.staleStyle
            }
            if let priorSource, let priorSetting, active.paths.contains(priorSetting),
               try await store.isCurrentIllustrationSource(priorSource, sessionID: sessionID) == false {
                throw StoryCinemaIssue.stale
            }
            if let carry, active.film?.previousTurn != nil {
                guard let display, let source = scene.source,
                      StoryFilmCarry.allowed(.load()), display.scope != .fragment else { throw StoryCinemaIssue.stale }
                let previous = await display.previous(before: source, store: store)
                guard previous == carry else { throw StoryCinemaIssue.stale }
            }
            guard let source = scene.source else { return }
            // Only direct-prose cinema shots rely on live display regex projection.
            // Director/inline shots already froze their scene prose in the turn and only need
            // the saved turn/candidate source to remain current, so advancing to a new turn
            // never invalidates a queued earlier illustration.
            if direct != nil {
                guard let display, display.sessionID == sessionID,
                      let page = try await store.directCinemaPage(sessionID: sessionID, source: source),
                      direct?.viewpoint == nil || page.player == direct?.viewpoint,
                      await display.isCurrent() else { throw StoryCinemaIssue.stale }
            } else if try await store.isCurrentIllustrationSource(source, sessionID: sessionID) == false {
                throw StoryCinemaIssue.stale
            }
        }
        // Rebuild the shot dynamically after queue waits so newly completed cast dossiers,
        // same-body portraits, or scene journals enrich the outgoing request instead of
        // aborting it as stale. Still reject deleted sessions, revoked permissions, stale
        // style guides, or a full bodyIdentity swap on an already-bound character.
        let resolveLive: @Sendable () throws -> Plan = {
            if let sessionID, StoryImageGalleryArchive.isDeleted(sessionID: sessionID) { throw CancellationError() }
            try checkLinks()
            let live = try prepare()
            for (personID, priorBody) in prepared.bodyIdentities {
                if let currentBody = live.bodyIdentities[personID], currentBody != priorBody {
                    throw StoryCinemaIssue.stale
                }
            }
            latestPlan.withLock { $0 = live }
            return live
        }
        return try await submit(prepared, base: base, retake: retake, configuration: configuration, automatic: automatic,
                                sessionID: sessionID, turn: scene.source?.sequence, onQueueStateChange: onQueueStateChange,
                                sourceCheck: checkSavedSource, preflight: {
                                    if let sessionID, StoryImageGalleryArchive.isDeleted(sessionID: sessionID) { throw CancellationError() }
                                    try checkLinks()
                                }, resolvePlan: resolveLive, fetch: fetch)
    }

    static func submit(_ prepared: Plan, base: String, retake: StoryCinemaRetake, configuration: StoryImageModelConfiguration,
                       automatic: Bool, sessionID: UUID?, turn: Int?,
                       onQueueStateChange: (@Sendable (Bool) async -> Void)? = nil,
                       sourceCheck: (@Sendable () async throws -> Void)? = nil,
                       preflight: @escaping @Sendable () throws -> Void,
                       resolvePlan: (@Sendable () throws -> Plan)? = nil,
                       fetch: StoryImageGenerator.Fetch?) async throws -> StoryCinemaRender {
        var config = configuration
        config.size = prepared.size
        let finalPlan = OSAllocatedUnfairLock(initialState: prepared)
        // Admission runs synchronously on the shared task scheduler. Only check the
        // permission there. Rebuild the full historical shot off the actor before sending.
        let attachesImages = !prepared.labels.isEmpty
        let admission: @Sendable () throws -> Void = {
            if attachesImages, !StoryInlineImageGuidance.sendReferenceImages() || !StoryCinemaSettings.load()[.references].enabled {
                throw StoryCinemaIssue.disabledReferences
            }
        }
        let dynamicPayload: (@Sendable () throws -> StoryImageGenerator.DynamicPayload)?
        if let resolver = resolvePlan {
            dynamicPayload = {
                let live = try resolver()
                if !live.labels.isEmpty,
                   !StoryInlineImageGuidance.sendReferenceImages() || !StoryCinemaSettings.load()[.references].enabled {
                    throw StoryCinemaIssue.disabledReferences
                }
                finalPlan.withLock { $0 = live }
                return StoryImageGenerator.DynamicPayload(
                    prompt: live.prompt,
                    referenceImagePaths: live.paths,
                    labels: live.labels,
                    size: live.size
                )
            }
        } else {
            dynamicPayload = nil
        }
        let delivery = try await StoryImageGenerator.generateDetailed(
            prompt: prepared.prompt, referenceImagePaths: prepared.paths, referenceImageData: retake.references.map(\.data),
            configuration: config, onQueueStateChange: onQueueStateChange, referenceLabels: prepared.labels,
            automatic: automatic, sessionID: sessionID, turn: turn, admissionCheck: admission, sourceCheck: sourceCheck,
            preflight: preflight, resolvePayload: dynamicPayload, fetch: fetch
        )
        try Task.checkCancellation()
        let active = finalPlan.withLock { $0 }
        let evidence = active.direct.flatMap {
            StoryCinemaEvidence(scope: $0.scope, people: active.people, excerpt: $0.script.excerpt, submitted: delivery.submittedPrompt)
        }
        let take = StoryCinemaTake(action: retake.action, offset: retake.offset, labels: active.labels,
                                   receipt: delivery.referenceReceipt, size: active.size,
                                   notes: active.notes.isEmpty ? nil : active.notes, evidence: evidence, film: active.film)
        return .init(prompt: delivery.submittedPrompt, basePrompt: base, size: active.size, imageData: delivery.imageData, take: take)
    }
}
