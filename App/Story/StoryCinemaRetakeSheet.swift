import Foundation
import PhotosUI
import ReaderDomain
import SwiftUI
import UIKit

/// Keep character resolution and branch reads out of the scrolling view's body.
final class StoryCinemaPreview: Sendable {
    struct Key: Equatable, Sendable {
        let sessionID: UUID?
        let scene: StoryIllustrationScene
        let prompt: String
        let offset: Int
        let editing: Bool
        let genre: StoryWorldGenre
    }
    let key: Key
    let consistency: StoryVisualConsistencyResult
    let prompt: String
    let label: String?
    let artEnabled: Bool

    private init(key: Key, consistency: StoryVisualConsistencyResult, prompt: String, label: String?, artEnabled: Bool) {
        self.key = key
        self.consistency = consistency
        self.prompt = prompt
        self.label = label
        self.artEnabled = artEnabled
    }

    static func resolve(_ key: Key) async -> Self {
        let frame = await StoryCinemaFrame.preview(sessionID: key.sessionID, scene: key.scene, prompt: key.prompt, offset: key.offset)
        let settings = StoryCinemaSettings.load()
        let resolved = StoryCharacterVisualStore.applyConsistencyDetailed(to: key.prompt,
                                                                          sheets: settings[.identity].enabled ? frame.sheets : [])
        let anchored = StoryWorldVisualStore.applyWorldAnchor(to: resolved.prompt, genre: key.genre, profile: frame.world)
        return .init(key: key, consistency: resolved, prompt: settings[.scene].enabled ? anchored.prompt : resolved.prompt,
                     label: settings[.scene].enabled ? anchored.appliedLabel : nil, artEnabled: settings[.art].enabled)
    }
}

struct StoryCinemaRetakeRequest: Sendable {
    let prompt: String
    let style: StoryImageStylePreset
    let retake: StoryCinemaRetake
}

@MainActor
struct StoryCinemaRetakeMenu: View {
    let onSelect: (StoryCinemaAction) -> Void

    var body: some View {
        Section("导演，请再拍一条") {
            ForEach(StoryCinemaAction.allCases) { action in
                Button(action.title) { onSelect(action) }
            }
        }
    }
}

@MainActor
struct StoryCinemaReceiptLine: View {
    let take: StoryCinemaTake
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let notes = take.notes { Text(notes.joined(separator: "\n")) }
            Label(take.receipt.summary, systemImage: take.receipt.sent > 0 ? "photo.on.rectangle" : "text.alignleft")
            ForEach(Array(take.labels.enumerated()), id: \.offset) { index, label in
                Text("\(index + 1) · \(label)")
            }
            Text("请求画幅 \(take.size) · 实际尺寸由服务决定")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
        .font(.caption)
        .foregroundStyle(accent)
        .accessibilityIdentifier("story.illustration.receipt")
    }
}

@MainActor
private struct StoryCinemaReferenceRow: View {
    @Binding var reference: StoryCinemaReference
    let thumbnail: UIImage?
    let remove: @MainActor (UUID) -> Void

    var body: some View {
        HStack(alignment: .top) {
            if let thumbnail {
                Image(uiImage: thumbnail).resizable().scaledToFit().frame(width: 58, height: 72)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading) {
                Picker("参考用途", selection: $reference.purpose) {
                    ForEach(StoryCinemaReferencePurpose.allCases, id: \.self) { purpose in
                        Text(purpose.title).tag(purpose)
                    }
                }
                .pickerStyle(.menu)
                TextField(reference.purpose == .identity ? "人物姓名" : "人物、地点或物品（可选）", text: $reference.subject)
            }
            Button(role: .destructive) { remove(reference.id) } label: {
                Image(systemName: "trash").frame(width: 44, height: 44)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("移除此参考图")
        }
    }
}

/// Re-encode the selected photo with its display orientation, omitting EXIF, location,
/// file name and the rest of the photo library's metadata. Decode away from the UI.
private enum StoryCinemaPhoto {
    static func prepare(_ bytes: Data, previewPixels: Int) async throws -> (image: Data, thumbnail: Data) {
        let configured = StoryCinemaSettings.load().imageSize ?? (try? StoryImageModelVault.load())?.size
        let requested = configured?.lowercased().split(whereSeparator: { $0 == "x" || $0 == "×" }).compactMap { Int($0) }.max()
        let image = try StoryPortraitFiles.renderPhoto(bytes, requested: requested)
        try Task.checkCancellation()
        return (image, try StoryPortraitFiles.renderPhoto(image, requested: previewPixels))
    }
}

@MainActor
struct StoryCinemaRetakeSheet: View {
    let sessionID: UUID?
    let scene: StoryIllustrationScene
    let prompt: String
    let originalOffset: Int
    private var targetOffset: Int { action == .moment ? offset : originalOffset }
    let hasImage: Bool
    let onConfirm: (StoryCinemaRetakeRequest) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var displayScale
    @Environment(\.storyCinemaDisplay) private var cinemaDisplay
    @ObservedObject private var styles = StoryImageStyleObservableStore.shared
    @ObservedObject private var gallery = StoryGeneratedImageGalleryStore.shared
    @State private var action: StoryCinemaAction
    @State private var offset: Int
    @State private var selectedStyleID: String
    @State private var detail = ""
    @State private var moments: StoryCinemaMoments?
    @State private var checkedMoments = false
    @State private var references: [StoryCinemaReference] = []
    @State private var thumbnails: [UUID: UIImage] = [:]
    @State private var photo: PhotosPickerItem?
    @State private var loadingPhoto = false
    @State private var photoError: String?
    @State private var textOnly = false
    @State private var guideCheck: (id: UUID, current: Bool)?
    @State private var settings = StoryCinemaSettings.load()
    @AppStorage(StoryInlineImageGuidance.sendReferenceImagesKey) private var canSend = true

    init(sessionID: UUID?, scene: StoryIllustrationScene, prompt: String, style: StoryImageStylePreset,
         action: StoryCinemaAction, offset: Int, hasImage: Bool, onConfirm: @escaping (StoryCinemaRetakeRequest) -> Void) {
        self.sessionID = sessionID
        self.scene = scene
        self.prompt = prompt
        originalOffset = offset
        self.hasImage = hasImage
        self.onConfirm = onConfirm
        _action = State(initialValue: action)
        _selectedStyleID = State(initialValue: style.id)
        _offset = State(initialValue: offset)
    }

    private var allowsReferences: Bool { canSend && settings[.references].enabled && !textOnly }
    private var chosenStyle: StoryImageStylePreset { styles.preset(for: selectedStyleID) }
    private var candidateGuide: StoryGeneratedImageGalleryStore.Item? {
        guard let sessionID, allowsReferences, settings[.art].enabled, chosenStyle.id == "style-reference",
              !references.contains(where: { $0.purpose == .style }) else { return nil }
        return gallery.items.first {
            $0.sessionID == sessionID && $0.record.canSupplyStyle(to: scene, targetOffset: targetOffset) && $0.url != nil
        }
    }
    private var savedGuide: StoryGeneratedImageGalleryStore.Item? {
        guard let checked = guideCheck, checked.current, let guide = candidateGuide, guide.id == checked.id else { return nil }
        return guide
    }
    private var chosenPrompt: String {
        guard action == .moment else { return prompt }
        guard let moments, let index = moments.position(at: offset) else { return "" }
        return moments.paragraphs[index]
    }

    private var issue: String? {
        if loadingPhoto || photo != nil { return "正在准备参考图…" }
        if action == .moment {
            if !checkedMoments { return "正在寻找这一段…" }
            if moments?.adjacent(to: originalOffset) == nil { return StoryCinemaIssue.noMoment.errorDescription }
            if offset == originalOffset { return "请选择与原镜头不同的段落。" }
        }
        if action == .edit && (!hasImage || !allowsReferences) { return StoryCinemaIssue.missingBase.errorDescription }
        if action == .style && !settings[.art].enabled { return StoryCinemaIssue.disabledArt.errorDescription }
        if settings[.art].enabled, chosenStyle.id == "style-reference",
           !allowsReferences || !references.contains(where: { $0.purpose == .style }) {
            guard let guide = candidateGuide else { return StoryCinemaIssue.missingStyle.errorDescription }
            guard let checked = guideCheck, checked.id == guide.id else { return "正在核对画风参考…" }
            if !checked.current { return StoryCinemaIssue.staleStyle.errorDescription }
        }
        if allowsReferences && references.contains(where: {
            $0.purpose == .identity && $0.subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }) { return StoryCinemaIssue.missingSubject.errorDescription }
        if [.edit, .custom].contains(action), detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "请写下这次要调整的内容。"
        }
        if chosenPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "没有可用的画面描述。" }
        return nil
    }

    var body: some View {
        NavigationStack {
            Form {
                shotSection
                if action == .moment { momentSection }
                referenceSection
                Section {
                    TextField("想让这一镜发生什么变化？", text: $detail, axis: .vertical)
                        .lineLimit(2...8)
                        .accessibilityIdentifier("story.cinema.retake.note")
                    if let issue { Text(issue).foregroundStyle(.secondary) }
                } header: {
                    Text("导演补充")
                } footer: {
                    Text("本次只请求一张图片，使用当前生图模型。原图保留在版本列表，正文和进度不变。")
                }
            }
            .storyAutoToolSurface()
            .navigationTitle("导演，请再拍一条")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("开拍") { submit() }
                        .disabled(issue != nil)
                        .accessibilityIdentifier("story.cinema.retake.confirm")
                }
            }
        }
        .storyAutoSheetChrome()
        .task(id: photo) { await prepareReference() }
        .task(id: candidateGuide?.id) {
            guideCheck = nil
            guard let guide = candidateGuide, let sessionID, let source = guide.record.styleScene?.source else { return }
            let current = try? await gallery.library?.isCurrentIllustrationSource(source, sessionID: sessionID)
            guard !Task.isCancelled, guide.id == candidateGuide?.id else { return }
            guideCheck = (guide.id, current == true)
        }
        .task(id: action == .moment) {
            guard action == .moment, !checkedMoments else { return }
            let choices = await StoryCinemaFrame.moments(sessionID: sessionID, scene: scene,
                                                         store: gallery.library, display: cinemaDisplay?.snapshot())
            guard !Task.isCancelled else { return }
            moments = choices
            if let adjacent = choices?.adjacent(to: originalOffset) { offset = adjacent }
            checkedMoments = true
        }
    }

    private var shotSection: some View {
        Section {
            Picker("重拍方式", selection: $action) {
                ForEach(StoryCinemaAction.allCases) { choice in
                    Text(choice.title).tag(choice)
                }
            }
            .accessibilityIdentifier("story.cinema.retake.action")
            if settings[.art].enabled {
                Picker("本次画风", selection: $selectedStyleID) {
                    ForEach(styles.presets) { item in
                        Text(item.name).tag(item.id)
                    }
                }
            }
            if action != .moment {
                DisclosureGroup("本镜头描述") { StoryCinemaSourceText(title: "本镜头描述", value: prompt) }
            }
        } footer: {
            if action == .edit {
                Text("本次会发送当前画面作为底图。请在下方写明部位和改动，局部保留程度取决于模型。")
            } else if action == .correctIdentity {
                Text("按当时的人物档案与确认过的定妆照重绘，不发送上版插画。要纠正定妆照本身，请在人物档案中操作。")
            } else if action == .firstPerson {
                Text("多人场景可在下方填入观察者姓名。")
            }
        }
    }

    private var momentSection: some View {
        Section("按本幕正文选择") {
            if !checkedMoments {
                ProgressView("正在读取本幕…")
            } else if let moments, let index = moments.position(at: offset), moments.paragraphs.count > 1 {
                Stepper(value: Binding(get: { moments.position(at: offset) ?? index }, set: { offset = $0 - moments.anchor }),
                        in: 0...(moments.paragraphs.count - 1)) {
                    Text("第 \(index + 1) 段，共 \(moments.paragraphs.count) 段")
                }
                .accessibilityIdentifier("story.cinema.retake.beat")
                Text(moments.paragraphs[index]).textSelection(.enabled)
                Button("回到原镜头") { offset = originalOffset }.disabled(offset == originalOffset)
            } else {
                Button("改用自由要求描述想拍的瞬间") { action = .custom }
            }
        }
    }

    private var referenceSection: some View {
        Section {
            if canSend, settings[.references].enabled {
                Toggle("这次仅用文字", isOn: $textOnly)
                    .disabled(action == .edit && !textOnly)
                if allowsReferences {
                    if let savedGuide {
                        HStack(spacing: 12) {
                            StoryGalleryThumbnail(item: savedGuide).frame(width: 58, height: 72)
                            VStack(alignment: .leading) {
                                Text("本局画风参考").font(.subheadline)
                                Text(savedGuide.record.sceneLabel).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    ForEach($references) { $reference in
                        StoryCinemaReferenceRow(reference: $reference, thumbnail: thumbnails[reference.id],
                                                remove: removeReference)
                    }
                    PhotosPicker(selection: $photo, matching: .images) {
                        Label("添加本次参考图", systemImage: "photo.on.rectangle")
                    }
                    .disabled(loadingPhoto)
                    if let photoError { Text(photoError).foregroundStyle(.secondary) }
                }
            } else {
                Text("已关闭参考图发送。可在电影导演设置中开启。")
            }
        } header: {
            Text("参考图管理")
        } footer: {
            Text("按用途发送给生图服务。每张附图只用于这次，不会换掉人物定妆照。手动指定同名身份图时，优先采用这一张。")
        }
    }

    private func removeReference(_ id: UUID) {
        references.removeAll { $0.id == id }
        thumbnails.removeValue(forKey: id)
    }

    private func prepareReference() async {
        guard let picked = photo else { return }
        loadingPhoto = true
        photoError = nil
        defer {
            if photo == picked { loadingPhoto = false; photo = nil }
        }
        do {
            guard let value = try await picked.loadTransferable(type: Data.self) else { throw StoryPortraitIssue.missing }
            let pair = try await StoryCinemaPhoto.prepare(value, previewPixels: Int(ceil(72 * displayScale)))
            guard !Task.isCancelled, photo == picked else { return }
            let ref = StoryCinemaReference(purpose: .style, data: pair.image)
            thumbnails[ref.id] = UIImage(data: pair.thumbnail)
            references.append(ref)
        } catch {
            if !Task.isCancelled { photoError = "无法读取这张参考图。未发送，可重新选择。" }
        }
    }

    private func submit() {
        guard issue == nil else { return }
        let retake = StoryCinemaRetake(action: action, detail: detail, offset: targetOffset,
                                       references: allowsReferences ? references : [], textOnly: textOnly)
        onConfirm(.init(prompt: chosenPrompt, style: chosenStyle, retake: retake))
        dismiss()
    }
}
