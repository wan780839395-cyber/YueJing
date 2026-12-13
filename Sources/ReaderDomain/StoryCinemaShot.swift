import Foundation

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
        let name = subject.trimmingCharacters(in: .whitespacesAndNewlines)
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

    public init(action: StoryCinemaAction, offset: Int, labels: [String], receipt: StoryImageReferenceReceipt, size: String,
                notes: [String]? = nil) {
        self.action = action
        self.offset = offset
        self.labels = labels
        self.receipt = receipt
        self.size = size
        self.notes = notes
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
                         includeLocations: Bool = true) -> Self {
        guard let sessionID, let source = scene.source else { return .init() }
        let shot = StorySceneContinuity.shot(sessionID: sessionID, source: source,
                                             imageIndex: scene.imageIndex, prompt: prompt, slot: scene.slot,
                                             original: scene.originalPrompt, offset: offset)
        return .init(sheets: shot.sheets, context: shot.context, world: StoryWorldVisualStore.load(sessionID: sessionID),
                     locations: includeLocations ? StoryCinemaLocationStore.load(sessionID: sessionID, through: source.sequence) : [])
    }

    public static func preview(sessionID: UUID?, scene: StoryIllustrationScene, prompt: String, offset: Int) async -> Self {
        snapshot(sessionID: sessionID, scene: scene, prompt: prompt, offset: offset, includeLocations: false)
    }

    public static func moments(sessionID: UUID?, scene: StoryIllustrationScene) async -> StoryCinemaMoments? {
        guard let sessionID, let source = scene.source,
              let values = StorySceneContinuity.moments(sessionID: sessionID, source: source,
                                                        imageIndex: scene.imageIndex, slot: scene.slot,
                                                        original: scene.originalPrompt) else { return nil }
        return .init(anchor: values.index, paragraphs: values.paragraphs)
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
    }

    static func plan(base: String, retake: StoryCinemaRetake, style: StoryImageStylePreset,
                     genre: StoryWorldGenre, frame: StoryCinemaFrame, cinema: StoryCinemaSettings,
                     size: String, priorSetting: String? = nil, editBase: String? = nil, styleReference: String? = nil,
                     defaults: UserDefaults = .standard) throws -> Plan {
        let text = base.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw StoryCinemaIssue.unavailable }
        let canReference = !retake.textOnly && cinema[.references].enabled && StoryInlineImageGuidance.sendReferenceImages(defaults: defaults)
        guard canReference || retake.references.isEmpty else { throw StoryCinemaIssue.disabledReferences }
        let usesArt = cinema[.art].enabled
        guard usesArt || retake.action != .style else { throw StoryCinemaIssue.disabledArt }

        let resolved = StoryCharacterVisualStore.resolveSceneVisualContext(for: text,
            sheets: cinema[.identity].enabled ? frame.sheets : [])
        let current = resolved.consistency.prompt
        let anchor = cinema[.scene].enabled ?
            StoryWorldVisualStore.applyWorldAnchor(to: current, genre: genre, profile: frame.world).prompt : current
        let styled = StoryImageStylePreset.composePrompt(base: anchor, style: usesArt ? style : nil)
        let facts = cinema[.continuity].enabled && StoryInlineImageGuidance.includeSceneFacts(defaults: defaults)
            ? StoryAppearance.correct(frame.context, matching: resolved.matchedSheets) : ""
        var lines = [styled]
        if !facts.isEmpty { lines.append("State at this instant\n" + facts) }
        if cinema[.scene].enabled {
            let scene = text + "\n" + facts
            for location in frame.locations where location.appears(in: scene) {
                lines.append("\(location.name) · \(location.features)")
            }
        }

        var notes: [String] = []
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
            labels.append(attachment.purpose.label(for: label))
        }
        if usesArt, style.id == "style-reference", !retake.references.contains(where: { $0.purpose == .style }) {
            guard canReference, let styleReference else { throw StoryCinemaIssue.missingStyle }
            paths.append(styleReference)
            labels.append(StoryCinemaReferencePurpose.style.label())
        }
        if retake.action == .edit {
            guard canReference, let editBase else { throw StoryCinemaIssue.missingBase }
            paths.append(editBase)
            labels.append("Base image for a local edit. Follow the requested change only.")
        }
        if canReference {
            // Preserve the exact first-mention ordering even when one face was overridden manually.
            for path in resolved.referenceImagePaths {
                guard let person = resolved.matchedSheets.first(where: { $0.portraitDisplayPath == path }),
                      !assigned.contains(person.id) else { continue }
                guard let valid = person.portraitReferencePath else {
                    notes.append("\(person.name)的定妆照文件无法读取，本镜头依照文字。")
                    continue
                }
                paths.append(valid)
                labels.append(StoryCinemaReferencePurpose.identity.label(for: person.name))
            }
            let changedBody = frame.sheets.contains { person in
                person.bodyIdentity != nil && ([person.name] + person.aliases).contains {
                    !StoryPeople.Names.ranges(of: StoryPeople.key($0), in: text).isEmpty
                }
            }
            if labels.isEmpty, notes.isEmpty, retake.action != .correctIdentity, retake.action != .edit,
               cinema[.continuity].enabled, cinema[.scene].enabled,
               StoryInlineImageGuidance.batchMode(defaults: defaults) == .sequential,
               StoryInlineImageGuidance.reuseSceneReference(defaults: defaults),
               !changedBody,
               let priorSetting {
                paths.append(priorSetting)
                labels.append(StoryCinemaReferencePurpose.setting.label())
            }
        }
        if StoryInlineImageGuidance.mode(defaults: defaults) != .off {
            var excluded: Set<StoryCinemaModule> = StoryInlineImageGuidance.mode(defaults: defaults) == .directImage ? [] : [.storyboard]
            if labels.isEmpty { excluded.insert(.references) }
            if retake.action.changesCamera {
                excluded.insert(.camera)
                if cinema[.storyboard].optionID == "pov" { excluded.insert(.storyboard) }
            }
            let direction = cinema.direction(excluding: excluded, singleFrame: true)
            if !direction.isEmpty { lines.append(direction) }
            lines.append("Render one concrete instant, without captions, watermarks or panel borders. Let visible action and the surrounding space carry the emotion.")
        }
        let requested = cinema.imageSize(for: text, action: retake.action, fallback: size)
        if cinema[.camera].enabled && cinema.ratio != .configured { lines.append("Compose for \(requested).") }
        let detail = retake.detail.trimmingCharacters(in: .whitespacesAndNewlines)
        if !retake.action.instruction.isEmpty { lines.append(retake.action.instruction) }
        if !detail.isEmpty { lines.append("For this take, apply the reader's correction\n" + detail) }
        return .init(prompt: lines.joined(separator: "\n"), paths: paths, labels: labels, size: requested, notes: notes)
    }

    /// Local selection is repeated after a queue wait to avoid sending a superseded body,
    /// a stale photo or an attachment after permission was revoked. No extra model request.
    public static func render(sessionID: UUID?, scene: StoryIllustrationScene, base: String, style: StoryImageStylePreset,
                              genre: StoryWorldGenre, retake: StoryCinemaRetake, configuration: StoryImageModelConfiguration,
                              automatic: Bool, priorSetting: String? = nil, editBase: String? = nil,
                              store: LibraryStore? = nil, priorSource: StoryIllustrationSource? = nil,
                              onQueueStateChange: (@Sendable (Bool) async -> Void)? = nil,
                              fetch: StoryImageGenerator.Fetch? = nil) async throws -> StoryCinemaRender {
        try Task.checkCancellation()
        @Sendable func prepare() throws -> Plan {
            let settings = StoryCinemaSettings.load()
            let frame = StoryCinemaFrame.snapshot(sessionID: sessionID, scene: scene, prompt: base, offset: retake.offset,
                                                  includeLocations: settings[.scene].enabled)
            var guide: (path: String, source: StoryIllustrationSource)?
            if let sessionID, style.id == "style-reference", settings[.art].enabled, settings[.references].enabled,
               StoryInlineImageGuidance.sendReferenceImages(), !retake.textOnly,
               !retake.references.contains(where: { $0.purpose == .style }) {
                guide = try StoryImageGalleryArchive.styleReferencePathAndSource(for: scene, sessionID: sessionID, targetOffset: retake.offset)
            }
            var candidate = try plan(base: base, retake: retake, style: style, genre: genre, frame: frame, cinema: settings,
                                     size: configuration.size, priorSetting: priorSetting, editBase: editBase, styleReference: guide?.path)
            candidate.styleSource = guide?.source
            return candidate
        }
        let prepared = try prepare()
        @Sendable func checkSavedSource() async throws {
            guard let store, let sessionID else {
                if prepared.styleSource != nil { throw StoryCinemaIssue.staleStyle }
                return
            }
            if let source = scene.source, try await store.isCurrentIllustrationSource(source, sessionID: sessionID) == false {
                throw StoryCinemaIssue.stale
            }
            if let guide = prepared.styleSource, guide != scene.source,
               try await store.isCurrentIllustrationSource(guide, sessionID: sessionID) == false {
                throw StoryCinemaIssue.staleStyle
            }
            if let priorSource, let priorSetting, prepared.paths.contains(priorSetting),
               try await store.isCurrentIllustrationSource(priorSource, sessionID: sessionID) == false {
                throw StoryCinemaIssue.stale
            }
        }
        let render = try await submit(prepared, base: base, retake: retake, configuration: configuration, automatic: automatic,
                                sessionID: sessionID, turn: scene.source?.sequence, onQueueStateChange: onQueueStateChange,
                                sourceCheck: checkSavedSource, preflight: {
                                    if let sessionID, StoryImageGalleryArchive.isDeleted(sessionID: sessionID) { throw CancellationError() }
                                    guard try prepare() == prepared else { throw StoryCinemaIssue.stale }
                                }, fetch: fetch)
        try await checkSavedSource()
        return render
    }

    static func submit(_ prepared: Plan, base: String, retake: StoryCinemaRetake, configuration: StoryImageModelConfiguration,
                       automatic: Bool, sessionID: UUID?, turn: Int?,
                       onQueueStateChange: (@Sendable (Bool) async -> Void)? = nil,
                       sourceCheck: (@Sendable () async throws -> Void)? = nil,
                       preflight: @escaping @Sendable () throws -> Void, fetch: StoryImageGenerator.Fetch?) async throws -> StoryCinemaRender {
        var config = configuration
        config.size = prepared.size
        // Admission runs synchronously on the shared task scheduler. Only check the
        // permission there. Rebuild the full historical shot off the actor before sending.
        let attachesImages = !prepared.labels.isEmpty
        let admission: @Sendable () throws -> Void = {
            if attachesImages, !StoryInlineImageGuidance.sendReferenceImages() || !StoryCinemaSettings.load()[.references].enabled {
                throw StoryCinemaIssue.disabledReferences
            }
        }
        let delivery = try await StoryImageGenerator.generateDetailed(
            prompt: prepared.prompt, referenceImagePaths: prepared.paths, referenceImageData: retake.references.map(\.data),
            configuration: config, onQueueStateChange: onQueueStateChange, referenceLabels: prepared.labels,
            automatic: automatic, sessionID: sessionID, turn: turn, admissionCheck: admission, sourceCheck: sourceCheck, preflight: preflight, fetch: fetch
        )
        try Task.checkCancellation()
        let take = StoryCinemaTake(action: retake.action, offset: retake.offset, labels: prepared.labels,
                                   receipt: delivery.referenceReceipt, size: prepared.size,
                                   notes: prepared.notes.isEmpty ? nil : prepared.notes)
        return .init(prompt: delivery.submittedPrompt, basePrompt: base, size: prepared.size, imageData: delivery.imageData, take: take)
    }
}
