import Foundation
import ReaderDomain
import SwiftUI
import UIKit

@MainActor
struct StoryImageBatchButton: View {
    let appearance: LibraryAppearance
    let start: (Int) -> Void
    @State private var showing = false
    @State private var input = "2"

    private var count: Int? {
        guard let value = Int(input.trimmingCharacters(in: .whitespacesAndNewlines)), value > 0 else { return nil }
        return value
    }

    var body: some View {
        Button { showing = true } label: {
            Label("连绘", systemImage: "photo.stack")
                .font(.caption.weight(.medium))
                .foregroundStyle(appearance.accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(appearance.accentSoft, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("story.inlineImage.batch")
        .alert("同场景连绘", isPresented: $showing) {
            TextField("绘制张数", text: $input).keyboardType(.numberPad)
            Button(count.map { "绘制 \($0) 张" } ?? "请输入正整数") {
                if let count { start(count) }
            }
            .disabled(count == nil)
            Button("取消", role: .cancel) {}
        } message: {
            Text("每张依次向所选生图模型发送一次请求，可能分别计费。可随时停止后续请求，已完成的画面会保留。")
        }
    }
}

@MainActor
struct StoryImageBatchProgressLine: View {
    let sessionID: UUID?
    let scene: StoryIllustrationScene
    let appearance: LibraryAppearance
    @ObservedObject private var gallery = StoryGeneratedImageGalleryStore.shared

    var body: some View {
        let key = StoryGeneratedImageGalleryStore.GenerationKey(sessionID: sessionID, sceneKey: scene.key)
        if let batch = gallery.batches[key] {
            HStack {
                ProgressView(value: Double(batch.completed), total: Double(batch.count)) {
                    Text("连绘已完成 \(batch.completed) / \(batch.count) 张").font(.caption)
                }
                .tint(appearance.accent)
                Button("停止连绘") {
                    gallery.cancelManagedGeneration(sessionID: sessionID, scene: scene)
                }
                .foregroundStyle(appearance.sealAccent)
                .accessibilityIdentifier("story.inlineImage.batch.cancel")
            }
        }
    }
}

extension StoryImageGalleryRecord {
    var sceneLabel: String {
        if isPluginImageCopy { return "插件图片 · 未关联消息" }
        guard let source = scene?.source else { return "未定位场景" }
        let location = source.sequence == 0 ? "开场" : "第 \(source.sequence) 幕"
        if let chapter = source.chapterTitle, !chapter.isEmpty { return "\(chapter) · \(location)" }
        return location
    }

    var sourceSceneLabel: String? {
        guard let sourceSequence, sourceSequence != scene?.source?.sequence else { return nil }
        return sourceSequence == 0 ? "来源开场" : "来源第 \(sourceSequence) 幕"
    }

    func containsSearchText(_ query: String) -> Bool {
        let key = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return true }
        let values: [String?] = [
            sceneLabel, sceneLabel.filter { !$0.isWhitespace }, scene?.originalPrompt, prompt, sourceSessionID?.uuidString, sourceImageID?.uuidString,
            sourceSceneLabel, sourceSceneLabel?.filter { !$0.isWhitespace },
            inheritedFrom?.uuidString, scene?.source?.turnID?.uuidString, id.uuidString, previousImageID?.uuidString
        ]
        return values.compactMap { $0 }.contains { $0.localizedCaseInsensitiveContains(key) }
    }
}

@MainActor
struct StoryGalleryThumbnail: View {
    let item: StoryGeneratedImageGalleryStore.Item
    @Environment(\.displayScale) private var scale

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            let height = geometry.size.height
            let pixels = Int(ceil(max(width, height) * scale))
            Group {
                if let image = item.preview {
                    Image(uiImage: image).resizable().scaledToFill()
                } else if let path = item.url?.path {
                    StoryCachedLocalImageView(path: path, maxPixelSize: pixels) { Image(systemName: "photo") }
                } else {
                    Image(systemName: "exclamationmark.triangle").accessibilityLabel("找不到图片文件")
                }
            }
            .frame(width: width, height: height)
            .clipped()
        }
    }
}

@MainActor
struct StoryImageVariantStrip: View {
    let sessionID: UUID?
    let scene: StoryIllustrationScene
    let appearance: LibraryAppearance
    let disabled: Bool
    var onBrowse: ((UUID) -> Void)? = nil

    @ObservedObject private var gallery = StoryGeneratedImageGalleryStore.shared
    @State private var saving = false
    @State private var failure: String?

    var body: some View {
        let versions = gallery.variants(sessionID: sessionID, scene: scene)
        if versions.count > 1 {
            VStack(alignment: .leading, spacing: 6) {
                let index = versions.firstIndex { $0.record.isSelected } ?? 0
                let action = onBrowse == nil ? "轻点切换，不消耗请求" : "轻点预览"
                Text("已选第 \(versions.count - index) / \(versions.count) 张 · \(action)")
                    .font(.caption).foregroundStyle(appearance.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 8) {
                        ForEach(versions) { item in
                            Button { choose(item) } label: {
                                StoryGalleryThumbnail(item: item)
                                    .frame(width: 70, height: 58)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 8)
                                            .strokeBorder(item.record.isSelected ? appearance.accent : appearance.edge,
                                                          lineWidth: item.record.isSelected ? 3 : 1)
                                    }
                                    .overlay(alignment: .topTrailing) {
                                        if item.record.isSelected {
                                            Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette)
                                                .foregroundStyle(.white, appearance.accent)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .disabled(disabled || saving || (item.record.isSelected && onBrowse == nil))
                            .accessibilityLabel(item.prompt)
                            .accessibilityValue(item.record.isSelected ? "当前画面" : "备选画面")
                            .accessibilityIdentifier("story.inlineImage.variant.\(item.id.uuidString)")
                        }
                    }
                }
                if let failure { Text(failure).font(.caption).foregroundStyle(appearance.sealAccent) }
            }
        }
    }

    private func choose(_ item: StoryGeneratedImageGalleryStore.Item) {
        if let onBrowse { onBrowse(item.id); return }
        guard !saving else { return }
        saving = true
        failure = nil
        Task { @MainActor in
            defer { saving = false }
            do { try await gallery.select(item) }
            catch { failure = "无法切换图片，已保留原先选择。" }
        }
    }
}

@MainActor
struct StoryGalleryVersionImage: View {
    let item: StoryGeneratedImageGalleryStore.Item
    let appearance: LibraryAppearance
    let disabled: Bool
    let onBrowse: (UUID) -> Void
    let onRetake: (StoryCinemaAction) -> Void

    @State private var image: UIImage?
    @State private var loaded = false
    @State private var saving = false
    @State private var failure: String?
    @ObservedObject private var gallery = StoryGeneratedImageGalleryStore.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let image {
                StoryViewableIllustration(image: image, cornerRadius: 14,
                                          openAccessibilityID: "story.imageGallery.detail.open")
                    .contextMenu {
                        if !disabled, !item.record.isPluginImageCopy {
                            StoryCinemaRetakeMenu(onSelect: onRetake)
                        }
                    }
            } else if loaded {
                Text("图片文件无法读取，其他版本仍可查看。").foregroundStyle(appearance.sealAccent)
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
            Text(item.record.sceneLabel).font(.subheadline.weight(.medium))
            if let take = item.record.take, !item.record.isPluginImageCopy {
                StoryCinemaEvidenceView(take: take, submitted: item.prompt, appearance: appearance,
                                        disabled: disabled || saving) { onRetake(.custom) }
                    .id(item.id)
            }
            if let scene = item.scene {
                StoryImageVariantStrip(sessionID: item.sessionID, scene: scene, appearance: appearance,
                                       disabled: disabled || saving, onBrowse: onBrowse)
                if item.record.isSelected {
                    Label("当前选用", systemImage: "checkmark.circle").foregroundStyle(appearance.accent)
                } else {
                    Button(scene.source == nil ? "选用这张" : "在本幕使用这张") { choose() }
                        .buttonStyle(.bordered)
                        .disabled(image == nil || disabled || saving)
                        .accessibilityIdentifier("story.imageGallery.detail.select")
                }
            }
            if item.scene?.source != nil, !item.record.isPluginImageCopy {
                Button {
                    toggleGuide()
                } label: {
                    Label(item.record.styleReference == true ? "取消画风参考" : "设为本局画风参考", systemImage: "paintpalette")
                }
                .buttonStyle(.bordered)
                .disabled(disabled || saving || (image == nil && item.record.styleReference != true))
                .accessibilityIdentifier("story.imageGallery.styleReference")
                Text("仅选择「参考图片画风」并允许附图时，从本镜头起可发送这张图作为画风样例。继承本镜头的分支会保留标记。")
                    .foregroundStyle(appearance.secondary)
            }
            if let failure { Text(failure).font(.caption).foregroundStyle(appearance.sealAccent) }
            DisclosureGroup("画面来源") {
                VStack(alignment: .leading, spacing: 6) {
                    if item.record.isPluginImageCopy {
                        Text("插件在你确认后保存的独立副本。未提供生成提示词。")
                    } else {
                        if let scene = item.scene, !scene.originalPrompt.isEmpty {
                            Text("原始提示词").bold()
                            StoryCinemaSourceText(title: "原始提示词", value: scene.originalPrompt)
                        }
                        if item.record.take == nil {
                            Text("本图生成提示词").bold()
                            StoryCinemaSourceText(title: "本图生成提示词", value: item.prompt)
                        }
                    }
                    Text(item.updatedAt.formatted(date: .abbreviated, time: .standard))
                    if let sid = item.record.sourceSessionID { Text("来源会话 \(sid.uuidString)") }
                    if let label = item.record.sourceSceneLabel { Text(label) }
                    if let parent = item.record.inheritedFrom { Text("继承自 \(parent.uuidString)") }
                    if let turn = item.scene?.source?.turnID { Text("来源幕 \(turn.uuidString)") }
                    if let source = item.record.sourceImageID { Text("原图编号 \(source.uuidString)") }
                    if let previous = item.record.previousImageID { Text("上版编号 \(previous.uuidString)") }
                    Text("本图编号 \(item.id.uuidString)")
                }
                .foregroundStyle(appearance.secondary)
                .font(.caption)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.caption)
        .task(id: item.id) {
            let value = await item.image()
            guard !Task.isCancelled else { return }
            image = value
            loaded = true
        }
    }

    private func toggleGuide() {
        guard !saving else { return }
        saving = true
        failure = nil
        Task { @MainActor in
            defer { saving = false }
            do { try await gallery.toggleStyleReference(item) }
            catch { failure = "未能更换画风参考，已保留原先选择。" }
        }
    }

    private func choose() {
        guard !saving else { return }
        saving = true
        failure = nil
        Task { @MainActor in
            defer { saving = false }
            do { try await gallery.select(item) }
            catch { failure = "无法选用此版本，已保留原先选择。" }
        }
    }
}
