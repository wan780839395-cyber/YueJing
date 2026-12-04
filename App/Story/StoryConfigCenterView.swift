import Foundation
import ReaderDomain
import SwiftUI

/// Unified configuration center for AI Story (models, global narrative preset, extensions & tavern workshop).
/// Follows the restrained "浑仪书阁" visual system and decomposes subviews for fast Swift 6 type-checking.
@MainActor
struct StoryConfigCenterView: View {
    @ObservedObject var model: LibraryViewModel
    let appearance: LibraryAppearance
    var sessionID: UUID? = nil
    var onModelConfigUpdated: ((StoryModelConfiguration?) -> Void)? = nil
    var onPresetChanged: (() -> Void)? = nil

    @AppStorage("story.globalPresetID") private var globalPresetID = ""
    @State private var textModelName: String?
    @State private var imageModelName: String?
    @State private var activePresetName: String?
    @State private var installedPluginCount = 0
    @State private var enabledPluginCount = 0

    @State private var isPresentingModelConfig = false
    @State private var isPresentingPresetWorkshop = false
    @State private var isPresentingTavernWorkshop = false
    @State private var presetRefreshTask: Task<Void, Never>?
    @StateObject private var pickerHandoff = StoryDocumentPickerHandoff()
    @State private var isImportingTavernFile = false
    @State private var importFeedbackMessage: String?
    @State private var importErrorMessage: String?
    @State private var importTask: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss

    private var modelSummaryText: String {
        switch (textModelName, imageModelName) {
        case let (text?, image?):
            return "\(text) · 生图 \(image)"
        case let (text?, nil):
            return text
        case let (nil, image?):
            return "文本未配置 · 生图 \(image)"
        case (nil, nil):
            return "未配置"
        }
    }

    private var presetSummaryText: String {
        if let activePresetName, !activePresetName.isEmpty {
            return activePresetName
        }
        return "未启用"
    }

    private var extensionSummaryText: String {
        if installedPluginCount == 0 {
            return "暂无扩展"
        }
        return "已装 \(installedPluginCount) 个 · 启用 \(enabledPluginCount) 个"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    modelGroupSection
                    presetGroupSection
                    tavernAndExtensionGroupSection
                    tavernImportGroupSection
                }
                .padding(.horizontal, LibraryAppearance.horizontalInset)
                .padding(.top, 14)
                .padding(.bottom, 28)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(appearance.page.ignoresSafeArea())
            .foregroundStyle(appearance.foreground)
            .tint(appearance.accent)
            .navigationTitle("故事配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(appearance.page, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                    .font(AppVisualStyle.actionFont)
                    .foregroundStyle(appearance.accent)
                    .accessibilityIdentifier("story.config.close")
                }
            }
        }
        .sheet(isPresented: $isPresentingModelConfig, onDismiss: {
            refreshLocalSummaries()
        }) {
            StoryModelConfigSheet(appearance: appearance) { updated in
                onModelConfigUpdated?(updated)
                refreshLocalSummaries()
            }
        }
        .sheet(isPresented: $isPresentingPresetWorkshop, onDismiss: {
            refreshActivePresetSummary()
            onPresetChanged?()
        }) {
            StoryPresetWorkshopView(
                model: model,
                appearance: appearance,
                mode: .manage
            )
        }
        .sheet(isPresented: $isPresentingTavernWorkshop, onDismiss: {
            refreshLocalSummaries()
        }) {
            StoryTavernWorkshopView(
                model: model,
                appearance: appearance,
                sessionID: sessionID
            )
        }
        .sheet(item: $pickerHandoff.pickerAttempt, onDismiss: {
            pickerHandoff.handleSheetDismissed()
        }) { attempt in
            StoryDocumentFilePicker(
                attempt: attempt,
                coordinator: pickerHandoff.coordinator(for: attempt)
            )
        }
        .onAppear {
            refreshLocalSummaries()
            refreshActivePresetSummary()
        }
        .onDisappear {
            presetRefreshTask?.cancel()
            presetRefreshTask = nil
            importTask?.cancel()
            importTask = nil
            pickerHandoff.reset()
        }
        .onChange(of: globalPresetID) { _ in
            refreshActivePresetSummary()
            onPresetChanged?()
        }
        .accessibilityIdentifier("story.config.center")
    }

    // MARK: - Sections

    private var modelGroupSection: some View {
        StoryConfigGroupCard(
            title: "1. 文本与生图模型",
            appearance: appearance
        ) {
            Button {
                isPresentingModelConfig = true
            } label: {
                StoryConfigActionRow(
                    appearance: appearance,
                    icon: "key",
                    title: "模型接口与生图配置",
                    subtitle: "管理对话模型、API 密钥与场景生图模型",
                    badgeText: modelSummaryText,
                    isHighlighted: textModelName != nil
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("story.config.model")
        }
    }

    private var presetGroupSection: some View {
        StoryConfigGroupCard(
            title: "2. 叙事预设（默认启用）",
            appearance: appearance
        ) {
            Button {
                isPresentingPresetWorkshop = true
            } label: {
                StoryConfigActionRow(
                    appearance: appearance,
                    icon: "slider.horizontal.3",
                    title: "全局叙事预设",
                    subtitle: "导入或保存预设后自动默认启用，对所有故事生效",
                    badgeText: presetSummaryText,
                    isHighlighted: activePresetName != nil
                )
            }
            .buttonStyle(.plain)
            .disabled(model.service == nil)
            .opacity(model.service == nil ? 0.55 : 1)
            .accessibilityIdentifier("story.config.presets")
        }
    }

    private var tavernAndExtensionGroupSection: some View {
        StoryConfigGroupCard(
            title: "3. 扩展与酒馆工坊",
            appearance: appearance
        ) {
            VStack(spacing: 0) {
                NavigationLink {
                    StoryPluginListView(
                        model: model,
                        appearance: appearance,
                        sessionID: sessionID
                    )
                } label: {
                    StoryConfigActionRow(
                        appearance: appearance,
                        icon: "puzzlepiece.extension",
                        title: "扩展管理",
                        subtitle: "通过 URL 或本地文件导入兼容扩展",
                        badgeText: extensionSummaryText,
                        isHighlighted: enabledPluginCount > 0
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("story.config.extensions")

                Divider()
                    .overlay(appearance.edge.opacity(0.55))
                    .padding(.leading, 56)

                Button {
                    isPresentingTavernWorkshop = true
                } label: {
                    StoryConfigActionRow(
                        appearance: appearance,
                        icon: "books.vertical",
                        title: "酒馆工坊",
                        subtitle: "世界书 · 正则规则 · 快捷动作",
                        badgeText: "进入",
                        isHighlighted: false
                    )
                }
                .buttonStyle(.plain)
                .disabled(model.service == nil)
                .opacity(model.service == nil ? 0.55 : 1)
                .accessibilityIdentifier("story.config.tavern")
            }
        }
    }

    private var tavernImportGroupSection: some View {
        StoryConfigGroupCard(
            title: "4. 角色卡与世界书一键导入",
            appearance: appearance
        ) {
            VStack(spacing: 0) {
                Button {
                    presentCharacterCardPicker()
                } label: {
                    StoryConfigActionRow(
                        appearance: appearance,
                        icon: "person.text.rectangle",
                        title: "导入角色卡（PNG / JSON）",
                        subtitle: "解析 V2 / V3 角色卡，自动导入内置世界书条目",
                        badgeText: isImportingTavernFile ? "导入中…" : "选择文件",
                        isHighlighted: false
                    )
                }
                .buttonStyle(.plain)
                .disabled(model.service == nil || isImportingTavernFile || pickerHandoff.isPresenting)
                .opacity((model.service == nil || isImportingTavernFile) ? 0.55 : 1)
                .accessibilityIdentifier("story.config.importCharacterCard")

                Divider()
                    .overlay(appearance.edge.opacity(0.55))
                    .padding(.leading, 56)

                Button {
                    presentStandaloneWorldBookPicker()
                } label: {
                    StoryConfigActionRow(
                        appearance: appearance,
                        icon: "book.closed",
                        title: "导入独立世界书（JSON）",
                        subtitle: "追加导入 SillyTavern 世界书条目，不覆盖已有设定",
                        badgeText: isImportingTavernFile ? "导入中…" : "选择文件",
                        isHighlighted: false
                    )
                }
                .buttonStyle(.plain)
                .disabled(model.service == nil || isImportingTavernFile || pickerHandoff.isPresenting)
                .opacity((model.service == nil || isImportingTavernFile) ? 0.55 : 1)
                .accessibilityIdentifier("story.config.importWorldBook")

                if let feedback = importFeedbackMessage {
                    Divider()
                        .overlay(appearance.edge.opacity(0.45))
                    StoryConfigImportBanner(
                        appearance: appearance,
                        message: feedback,
                        isError: false
                    )
                } else if let error = importErrorMessage {
                    Divider()
                        .overlay(appearance.edge.opacity(0.45))
                    StoryConfigImportBanner(
                        appearance: appearance,
                        message: error,
                        isError: true
                    )
                }
            }
        }
    }

    // MARK: - Character Card & WorldBook Import

    private func presentCharacterCardPicker() {
        importFeedbackMessage = nil
        importErrorMessage = nil
        pickerHandoff.present(
            kind: .characterCard,
            allowedExtensions: ["png", "json"]
        ) { _, outcome in
            handleCharacterCardPickerOutcome(outcome)
        }
    }

    private func presentStandaloneWorldBookPicker() {
        importFeedbackMessage = nil
        importErrorMessage = nil
        pickerHandoff.present(
            kind: .worldBookJSON,
            allowedExtensions: ["json"]
        ) { _, outcome in
            handleStandaloneWorldBookPickerOutcome(outcome)
        }
    }

    private func handleCharacterCardPickerOutcome(_ outcome: StoryDocumentFilePicker.Outcome) {
        switch outcome {
        case .cancelled:
            return
        case .unsupported:
            importErrorMessage = "仅支持 PNG 或 JSON 格式的 V2 / V3 角色卡文件。"
            return
        case .unavailable:
            importErrorMessage = "无法读取所选文件，请重试。"
            return
        case .selected(let url):
            guard let service = model.service else {
                importErrorMessage = "故事服务尚未就绪，请稍后重试。"
                return
            }
            isImportingTavernFile = true
            importErrorMessage = nil
            importFeedbackMessage = nil
            let targetSessionID = sessionID
            importTask?.cancel()
            importTask = Task { @MainActor in
                defer {
                    isImportingTavernFile = false
                    importTask = nil
                }
                do {
                    let data = try StoryDocumentFilePicker.readData(from: url)
                    let card = try StoryTavernCardParser.parse(data: data)
                    var importedCount = 0
                    if !card.worldBookEntries.isEmpty {
                        importedCount = try await service.importTavernWorldBook(
                            data: data,
                            sessionID: targetSessionID
                        )
                    }
                    let displayName = card.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    let nameLabel = displayName.isEmpty ? "未命名角色" : displayName
                    if importedCount > 0 {
                        importFeedbackMessage = "已导入角色卡「\(nameLabel)」，并写入 \(importedCount) 条内置世界书。"
                    } else {
                        importFeedbackMessage = "已解析角色卡「\(nameLabel)」（该卡不含内置世界书条目）。"
                    }
                } catch is CancellationError {
                    return
                } catch {
                    importErrorMessage = "角色卡解析或导入失败：\(error.localizedDescription)"
                }
            }
        }
    }

    private func handleStandaloneWorldBookPickerOutcome(_ outcome: StoryDocumentFilePicker.Outcome) {
        switch outcome {
        case .cancelled:
            return
        case .unsupported:
            importErrorMessage = "仅支持 JSON 格式的独立世界书文件。"
            return
        case .unavailable:
            importErrorMessage = "无法读取所选文件，请重试。"
            return
        case .selected(let url):
            guard let service = model.service else {
                importErrorMessage = "故事服务尚未就绪，请稍后重试。"
                return
            }
            isImportingTavernFile = true
            importErrorMessage = nil
            importFeedbackMessage = nil
            let targetSessionID = sessionID
            importTask?.cancel()
            importTask = Task { @MainActor in
                defer {
                    isImportingTavernFile = false
                    importTask = nil
                }
                do {
                    let data = try StoryDocumentFilePicker.readData(from: url)
                    let parsedEntries = try StoryTavernCardParser.parseStandaloneWorldBook(data: data)
                    guard !parsedEntries.isEmpty else {
                        importErrorMessage = "未在文件中找到可导入的世界书条目。"
                        return
                    }
                    let importedCount = try await service.importTavernWorldBook(
                        data: data,
                        sessionID: targetSessionID
                    )
                    importFeedbackMessage = "已导入独立世界书，共写入 \(importedCount) 条目。"
                } catch is CancellationError {
                    return
                } catch {
                    importErrorMessage = "独立世界书导入失败：\(error.localizedDescription)"
                }
            }
        }
    }
    // MARK: - Refresh Helpers

    private func refreshLocalSummaries() {
        let textConfig = try? StoryModelVault.load()
        textModelName = Self.nonEmptyTrimmed(textConfig?.model)

        let imageConfig = try? StoryImageModelVault.load()
        imageModelName = Self.nonEmptyTrimmed(imageConfig?.model)

        let plugins = StoryDeclarativePluginSettings.loadAll()
        installedPluginCount = plugins.count
        enabledPluginCount = plugins.filter(\.enabled).count
    }

    private func refreshActivePresetSummary() {
        presetRefreshTask?.cancel()
        let targetID = globalPresetID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetID.isEmpty, let store = model.service?.store else {
            activePresetName = nil
            return
        }
        presetRefreshTask = Task { @MainActor in
            let list = (try? await store.storyPresets()) ?? []
            guard !Task.isCancelled else { return }
            if let matched = list.first(where: { $0.id == targetID }) {
                activePresetName = matched.name
            } else {
                activePresetName = nil
            }
        }
    }

    private static func nonEmptyTrimmed(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

// MARK: - Extracted Subviews

private struct StoryConfigGroupCard<Content: View>: View {
    let title: String
    let appearance: LibraryAppearance
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(appearance.accent)
                    .frame(width: 3, height: 14)
                    .accessibilityHidden(true)
                Text(title)
                    .font(LibraryAppearance.sectionTitleFont)
                    .foregroundStyle(appearance.foreground)
                    .accessibilityAddTraits(.isHeader)
            }

            content()
                .background(
                    appearance.surface,
                    in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
                        .strokeBorder(appearance.edge.opacity(0.65), lineWidth: 0.75)
                        .allowsHitTesting(false)
                }
        }
    }
}

private struct StoryConfigActionRow: View {
    let appearance: LibraryAppearance
    let icon: String
    let title: String
    let subtitle: String
    let badgeText: String
    let isHighlighted: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: icon)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(appearance.accent)
                .frame(width: 32, height: 32)
                .background(
                    appearance.accentSoft,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            Text(badgeText)
                .font(.caption.weight(.medium))
                .foregroundStyle(isHighlighted ? appearance.accent : appearance.secondary)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    isHighlighted ? appearance.accentSoft : appearance.subtleSurface,
                    in: Capsule()
                )

            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(appearance.secondary.opacity(0.6))
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, minHeight: LibraryAppearance.minimumControlHeight, alignment: .leading)
        .contentShape(Rectangle())
    }
}

private struct StoryConfigImportBanner: View {
    let appearance: LibraryAppearance
    let message: String
    let isError: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle" : "checkmark.circle")
                .font(.caption.weight(.semibold))
                .foregroundStyle(isError ? appearance.sealAccent : appearance.accent)
                .padding(.top, 2)
                .accessibilityHidden(true)
            Text(message)
                .font(.caption)
                .foregroundStyle(isError ? appearance.sealAccent : appearance.foreground)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(isError ? appearance.sealSoft.opacity(0.55) : appearance.accentSoft.opacity(0.45))
    }
}
