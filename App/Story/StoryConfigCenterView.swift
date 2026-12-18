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
    var onSessionCreated: ((StorySession) -> Void)? = nil

    @AppStorage("story.globalPresetID") private var globalPresetID = ""
    @AppStorage("story.globalPresetDisabled") private var globalPresetDisabled = false
    @AppStorage(StoryCustomScheduledTaskStore.masterEnabledKey) private var scheduledTasksEnabled = true
    @AppStorage(StoryImageRuntimeSettings.autoGenerateKey) private var autoGenerateImages = true
    @AppStorage(StoryReadingDensity.storageKey) private var readingDensityRaw = StoryReadingDensity.comfortable.rawValue
    @AppStorage("story.showThinkingChain") private var showThinkingChain = false
    private struct ModelSummary: Equatable, Sendable {
        var text: String?
        var summary: String?
        var image: String?
    }

    private struct PluginSummary: Equatable, Sendable {
        var installed = 0
        var enabled = 0
    }

    @State private var modelSummary = ModelSummary()
    @State private var pluginSummary = PluginSummary()
    @State private var modelRevision = UUID()
    @State private var pluginRevision = UUID()
    @State private var activePresetName: String?

    @State private var isPresentingModelConfig = false
    @ObservedObject private var imageStyleStore = StoryImageStyleObservableStore.shared
    @State private var isPresentingPresetWorkshop = false
    @State private var isPresentingTavernWorkshop = false
    @State private var isPresentingRequestLog = false
    @ObservedObject private var noticeCenter = StoryAuxiliaryModelNoticeCenter.shared
    @ObservedObject private var requestLogCenter = StoryRequestLogCenter.shared
    @State private var presetRefreshTask: Task<Void, Never>?
    @StateObject private var pickerHandoff = StoryDocumentPickerHandoff()
    @State private var isImportingTavernFile = false
    @State private var importFeedbackMessage: String?
    @State private var importErrorMessage: String?
    @State private var importTask: Task<Void, Never>?
    @State private var privateWorldBookImport: StoryWorldBookPrivateImport?
    @State private var importedCard: StoryTavernCard?
    @State private var isPresentingCardSetup = false
    @Environment(\.dismiss) private var dismiss

    private var modelSummaryText: String {
        let configured = [modelSummary.text, modelSummary.summary, modelSummary.image].compactMap { $0 }.count
        if configured == 0 { return "未配置" }
        return modelSummary.text == nil ? "缺主对话" : "已配 \(configured)/3"
    }

    private var presetSummaryText: String {
        if let activePresetName, !activePresetName.isEmpty {
            return activePresetName
        }
        return "未启用"
    }

    private var extensionSummaryText: String {
        let taskPart = scheduledTasksEnabled ? "循环任务开" : "循环任务关"
        if pluginSummary.installed == 0 {
            return taskPart
        }
        return "扩展 \(pluginSummary.enabled)/\(pluginSummary.installed) · \(taskPart)"
    }

    private enum ConfigCenterRoute: Hashable {
        case illustration
        case readingDisplay
        case plugins
        case tavernImport
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    readinessHeroSection
                    modelGroupSection
                    presetGroupSection
                    tavernAndExtensionGroupSection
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
            .navigationDestination(for: ConfigCenterRoute.self) { destination in
                switch destination {
                case .illustration:
                    StoryIllustrationSettingsSubpage(appearance: appearance)
                case .readingDisplay:
                    StoryReadingDisplaySubpage(appearance: appearance)
                case .plugins:
                    StoryPluginListView(
                        service: model.service,
                        appearance: appearance,
                        sessionID: sessionID
                    )
                case .tavernImport:
                    tavernImportSubpage
                }
            }
        }
        .sheet(isPresented: $isPresentingModelConfig, onDismiss: {
            modelRevision = UUID()
        }) {
            StoryModelConfigSheet(appearance: appearance) { updated in
                onModelConfigUpdated?(updated)
            }
        }
        .sheet(isPresented: $isPresentingPresetWorkshop, onDismiss: {
            refreshActivePresetSummary()
        }) {
            StoryPresetWorkshopView(
                model: model,
                appearance: appearance,
                mode: .manage
            )
        }
        .sheet(isPresented: $isPresentingTavernWorkshop, onDismiss: {
            pluginRevision = UUID()
        }) {
            StoryTavernWorkshopView(
                model: model,
                appearance: appearance,
                sessionID: sessionID, activePresetName: activePresetName
            )
            .preferredColorScheme(appearance.controlColorScheme)
        }
        .sheet(item: $pickerHandoff.pickerAttempt, onDismiss: {
            pickerHandoff.handleSheetDismissed()
        }) { attempt in
            StoryDocumentFilePicker(
                attempt: attempt,
                coordinator: pickerHandoff.coordinator(for: attempt)
            )
        }
        .sheet(isPresented: $isPresentingCardSetup) {
            if let service = model.service, let card = importedCard {
                StoryTavernLaunchView(service: service, books: model.books, card: card) { created in
                    isPresentingCardSetup = false
                    if let onSessionCreated {
                        dismiss()
                        onSessionCreated(created)
                    } else {
                        importFeedbackMessage = "已创建「\(created.bookTitle)」，可在故事大厅进入。"
                    }
                }
                .tint(appearance.accent)
            }
        }
        .sheet(isPresented: $isPresentingRequestLog) {
            StoryRequestLogSheet(appearance: appearance, sessionID: sessionID)
        }
        .onAppear { refreshActivePresetSummary() }
        .task(id: modelRevision) {
            let revision = modelRevision
            let next = await Self.readModelSummary()
            guard !Task.isCancelled, revision == modelRevision, modelSummary != next else { return }
            modelSummary = next
        }
        .task(id: pluginRevision) {
            let revision = pluginRevision
            let next = await Self.readPluginSummary()
            guard !Task.isCancelled, revision == pluginRevision, pluginSummary != next else { return }
            pluginSummary = next
        }
        .onReceive(NotificationCenter.default.publisher(for: .storyModelConfigurationDidChange)) { _ in
            if !isPresentingModelConfig { modelRevision = UUID() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .storyTavernSettingsDidChange)) { _ in
            if !isPresentingTavernWorkshop { pluginRevision = UUID() }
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
        }
        .onChange(of: globalPresetDisabled) { _ in refreshActivePresetSummary() }
        .preferredColorScheme(appearance.appAppearance == .ink ? .dark : nil)
        .accessibilityIdentifier("story.config.center")
    }

    // MARK: - Sections
    private var readinessHeroSection: some View {
        StoryConfigReadinessHeroCard(
            appearance: appearance,
            textModelName: modelSummary.text,
            summaryModelName: modelSummary.summary,
            imageModelName: modelSummary.image,
            activePresetName: activePresetName,
            configureModel: { isPresentingModelConfig = true }
        )
    }


    private var modelGroupSection: some View {
        let activeStyle = imageStyleStore.selectedPreset
        let illustrationBadge = "\(autoGenerateImages ? "自动" : "手动") · \(activeStyle.name)"
        return StoryConfigGroupCard(
            title: "模型与生图",
            appearance: appearance
        ) {
            VStack(spacing: 0) {
                Button {
                    isPresentingModelConfig = true
                } label: {
                    StoryConfigActionRow(
                        appearance: appearance,
                        icon: "key",
                        title: "模型接口与多角色配置",
                        subtitle: "分别配置主对话、摘要/任务与生图接口及密钥",
                        badgeText: modelSummaryText,
                        isHighlighted: modelSummary.text != nil || modelSummary.summary != nil || modelSummary.image != nil
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("story.config.model")

                StoryConfigRowDivider(appearance: appearance)

                NavigationLink(value: ConfigCenterRoute.illustration) {
                    StoryConfigActionRow(
                        appearance: appearance,
                        icon: "sparkles.rectangle.stack",
                        title: "正文生图与导演规则",
                        subtitle: "主画风 · 自动配图 · 参考图与并发策略",
                        badgeText: illustrationBadge,
                        isHighlighted: autoGenerateImages || activeStyle.id != "default"
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("story.config.imageStyle")
            }
        }
    }

    private var presetGroupSection: some View {
        let densityName = StoryReadingDensity.resolved(from: readingDensityRaw).displayName
        return StoryConfigGroupCard(
            title: "叙事与阅读",
            appearance: appearance
        ) {
            VStack(spacing: 0) {
                Button {
                    isPresentingPresetWorkshop = true
                } label: {
                    StoryConfigActionRow(
                        appearance: appearance,
                        icon: "slider.horizontal.3",
                        title: "全局叙事预设",
                        subtitle: "导入或切换后默认对所有故事生效",
                        badgeText: presetSummaryText,
                        isHighlighted: activePresetName != nil
                    )
                }
                .buttonStyle(.plain)
                .disabled(model.service == nil)
                .opacity(model.service == nil ? 0.55 : 1)
                .accessibilityIdentifier("story.config.presets")

                StoryConfigRowDivider(appearance: appearance)

                NavigationLink(value: ConfigCenterRoute.readingDisplay) {
                    StoryConfigActionRow(
                        appearance: appearance,
                        icon: "textformat.size",
                        title: "阅读表现与排版",
                        subtitle: "行距留白 · 台词分层 · 思维链折叠",
                        badgeText: showThinkingChain ? "\(densityName) · CoT开" : densityName,
                        isHighlighted: showThinkingChain
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("story.config.readingDisplay")

                StoryConfigRowDivider(appearance: appearance)

                StoryFateDiceSettingsRows(
                    appearance: appearance,
                    accessibilityPrefix: "story.config.fateDice"
                )
                StoryConfigRowDivider(appearance: appearance)
                StoryHapticSettingsRow(appearance: appearance)
            }
        }
    }

    private var tavernAndExtensionGroupSection: some View {
        StoryConfigGroupCard(
            title: "扩展与酒馆工坊",
            appearance: appearance
        ) {
            VStack(spacing: 0) {
                NavigationLink(value: ConfigCenterRoute.plugins) {
                    StoryConfigActionRow(
                        appearance: appearance,
                        icon: "puzzlepiece.extension",
                        title: "扩展与循环任务",
                        subtitle: "插件设置、原版面板与后台循环任务",
                        badgeText: extensionSummaryText,
                        isHighlighted: pluginSummary.enabled > 0 || scheduledTasksEnabled
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("story.config.extensions")

                StoryConfigRowDivider(appearance: appearance)

                Button {
                    isPresentingTavernWorkshop = true
                } label: {
                    StoryConfigActionRow(
                        appearance: appearance,
                        icon: "books.vertical",
                        title: "酒馆工坊（世界书 · 正则 · 快捷动作）",
                        subtitle: "统一管理世界书条目、正则替换规则与快捷动作",
                        badgeText: "进入",
                        isHighlighted: false
                    )
                }
                .buttonStyle(.plain)
                .disabled(model.service == nil)
                .opacity(model.service == nil ? 0.55 : 1)
                .accessibilityIdentifier("story.config.tavern")

                StoryConfigRowDivider(appearance: appearance)

                NavigationLink(value: ConfigCenterRoute.tavernImport) {
                    StoryConfigActionRow(
                        appearance: appearance,
                        icon: "person.text.rectangle",
                        title: "角色卡与世界书导入",
                        subtitle: "保存角色卡原件、自由开局或追加独立世界书",
                        badgeText: importedCard != nil ? "已导入" : "进入",
                        isHighlighted: importedCard != nil
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("story.config.importSubpage")

                StoryConfigRowDivider(appearance: appearance)

                let pendingFailures = sessionID.map { noticeCenter.queuedFailures(for: $0).count }
                    ?? noticeCenter.queuedFailuresBySession.values.reduce(0) { $0 + $1.count }
                Button {
                    isPresentingRequestLog = true
                } label: {
                    StoryConfigActionRow(
                        appearance: appearance,
                        icon: pendingFailures > 0 ? "exclamationmark.triangle" : "list.bullet.rectangle",
                        title: "请求与脚本日志",
                        subtitle: "查看未覆盖的失败队列及近期脱敏请求与脚本耗时",
                        badgeText: pendingFailures > 0
                            ? "\(pendingFailures) 条待处理"
                            : (requestLogCenter.entries.isEmpty ? "暂无" : "\(requestLogCenter.entries.count) 条"),
                        isHighlighted: pendingFailures > 0
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("story.config.requestLog")
            }
        }
    }

    private var tavernImportSubpage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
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
        .navigationTitle("角色卡与世界书导入")
        .sheet(item: $privateWorldBookImport) { pending in
            if let service = model.service {
                StoryWorldBookImportReview(pending: pending, store: service.store) { count in
                    importErrorMessage = nil
                    importFeedbackMessage = "已按所选归属导入 \(count) 条世界书设定。"
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(appearance.page, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
    }

    private var tavernImportGroupSection: some View {
        StoryConfigGroupCard(
            title: "选择导入文件",
            appearance: appearance
        ) {
            VStack(spacing: 0) {
                Button {
                    presentCharacterCardPicker()
                } label: {
                    StoryConfigActionRow(
                        appearance: appearance,
                        icon: "person.text.rectangle",
                        title: "导入角色卡",
                        subtitle: "PNG、APNG、JSON 或 CHARX。内置世界书仅在新局创建时按选择写入",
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
                        subtitle: sessionID == nil ? "追加到全局世界书，供各局使用" : "只追加到当前故事的世界书",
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
                    if let card = importedCard {
                        Divider()
                            .overlay(appearance.edge.opacity(0.45))
                        StoryConfigCardQuickStartBar(
                            appearance: appearance,
                            cardName: card.name,
                            hasFirstMessage: card.sessionOpening != nil,
                            isStarting: false,
                            onStart: { isPresentingCardSetup = true }
                        )
                    }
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
        importedCard = nil
        pickerHandoff.present(
            kind: .characterCard,
            allowedExtensions: ["png", "apng", "json", "charx"]
        ) { _, outcome in
            handleCharacterCardPickerOutcome(outcome)
        }
    }

    private func presentStandaloneWorldBookPicker() {
        importFeedbackMessage = nil
        importErrorMessage = nil
        importedCard = nil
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
            importErrorMessage = "请选择 PNG、APNG、JSON 或 CHARX 角色卡文件。"
            return
        case .unavailable:
            importErrorMessage = "无法读取所选文件，请重试。"
            return
        case .selected(let url):
            guard model.service != nil else {
                importErrorMessage = "故事服务尚未就绪，请稍后重试。"
                return
            }
            isImportingTavernFile = true
            importErrorMessage = nil
            importFeedbackMessage = nil
            importTask?.cancel()
            importTask = Task { @MainActor in
                defer {
                    isImportingTavernFile = false
                    importTask = nil
                }
                do {
                    let card = try await StoryCharacterCardArchive.shared.importCard(at: url)
                    try Task.checkCancellation()
                    importedCard = card
                    let name = card.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    let label = name.isEmpty ? "未命名角色" : name
                    importFeedbackMessage = "「\(label)」已存入本机卡库。内置世界书 \(card.worldBookEntries.count) 条，可在创建新局时选择带入。"
                } catch is CancellationError {
                    return
                } catch {
                    importErrorMessage = "角色卡未导入，请核对文件内容、卡片元数据与可用存储空间。"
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
                    let importedCount: Int
                    do {
                        importedCount = try await service.importTavernWorldBook(data: data, sessionID: targetSessionID)
                    } catch StoryWorldBookExportError.requiresScopeConfirmation {
                        try Task.checkCancellation()
                        let entries = try StoryTavernCardParser.parseStandaloneWorldBook(data: data)
                        privateWorldBookImport = .init(entries: entries, sessionID: targetSessionID)
                        return
                    }
                    guard importedCount > 0 else {
                        importErrorMessage = "未在文件中找到可导入的世界书条目。"
                        return
                    }
                    importFeedbackMessage = "已导入独立世界书，共写入 \(importedCount) 条目。"
                } catch is CancellationError {
                    return
                } catch is DecodingError {
                    importErrorMessage = "请选择独立世界书 JSON。若文件是角色卡，请使用「导入角色卡」。"
                } catch {
                    importErrorMessage = "独立世界书未导入。请检查文件内容与可用存储空间。"
                }
            }
        }
    }
    // MARK: - Refresh Helpers

    nonisolated private static func readModelSummary() async -> ModelSummary {
        let text = (try? StoryModelVault.load())?.model
        let summary = (try? StoryModelVault.loadSummaryConfiguration())?.model
        let image = (try? StoryImageModelVault.load())?.model
        return ModelSummary(text: nonEmptyTrimmed(text), summary: nonEmptyTrimmed(summary),
                            image: nonEmptyTrimmed(image))
    }

    nonisolated private static func readPluginSummary() async -> PluginSummary {
        let plugins = StoryDeclarativePluginSettings.loadLight()
        return PluginSummary(installed: plugins.count, enabled: plugins.lazy.filter(\.enabled).count)
    }

    private func refreshActivePresetSummary() {
        presetRefreshTask?.cancel()
        let targetID = globalPresetID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !globalPresetDisabled, !targetID.isEmpty, let store = model.service?.store else {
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

    nonisolated private static func nonEmptyTrimmed(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

// MARK: - Extracted Subviews
private struct StoryConfigReadinessHeroCard: View {
    let appearance: LibraryAppearance
    let textModelName: String?
    let summaryModelName: String?
    let imageModelName: String?
    let activePresetName: String?
    let configureModel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("故事 · 扉页").font(.system(.title2, design: .serif).weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Label("新故事 · 随世界自动配色", systemImage: "book.closed")
                .font(.footnote.weight(.medium)).foregroundStyle(appearance.accent)
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(appearance.accentSoft, in: RoundedRectangle(cornerRadius: 14))
            StoryFittingRow(stackedSpacing: 2) {
                Text("主对话")
                Text(textModelName ?? "未配置").fontWeight(.medium)
            }
            .font(.subheadline)
            StoryFittingRow(stackedSpacing: 2) {
                Text("叙事预设")
                Text(activePresetName ?? "原生默认").fontWeight(.medium)
            }
            .font(.subheadline)
            StoryFittingRow(spacing: 14, stackedSpacing: 4) {
                Text("摘要  \(summaryModelName ?? "未配置")")
                Text("绘图  \(imageModelName ?? "未配置")")
            }
            .font(.footnote)
            .foregroundStyle(appearance.secondary)
            if textModelName == nil {
                Button(action: configureModel) {
                    Label("配置主对话模型", systemImage: "exclamationmark.circle")
                        .font(.footnote.weight(.semibold)).frame(minHeight: 44)
                        .padding(.horizontal, 12).background(Color.orange.opacity(0.13), in: Capsule())
                }
                .foregroundStyle(appearance.isDarkSurface ? Color.orange : Color(red: 0.53, green: 0.28, blue: 0.02))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityIdentifier("story.config.readinessHero")
    }
}

@MainActor
struct StoryBookPickerSheet: View {
    let appearance: LibraryAppearance
    @ObservedObject var model: LibraryViewModel
    let prompt: String
    let selectedBookID: String?
    let onSelectBook: (LibraryBook) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""

    private var matchingBooks: [LibraryBook] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return model.books }
        return model.books.filter { $0.title.localizedStandardContains(query) }
    }

    var body: some View {
        NavigationStack {
            bookPickerScrollBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(appearance.page.ignoresSafeArea())
                .foregroundStyle(appearance.foreground)
                .tint(appearance.accent)
                .navigationTitle("选择开局书籍")
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(appearance.page, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
                .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("取消") { dismiss() }
                            .font(AppVisualStyle.actionFont)
                            .foregroundStyle(appearance.accent)
                    }
                }
        }
        .searchable(text: $searchText, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索书名")
    }

    private var bookPickerScrollBody: some View {
        let books = matchingBooks
        let counts = Dictionary(grouping: model.books, by: \.title).mapValues(\.count)
        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(prompt)
                    .font(.footnote)
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if books.isEmpty {
                    Text(model.books.isEmpty ? "书架暂无可用书籍。" : "没有匹配的小说，请换个书名试试。")
                        .font(.subheadline)
                        .foregroundStyle(appearance.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 18)
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(books) { book in
                            Button {
                                onSelectBook(book)
                            } label: {
                                HStack(spacing: 10) {
                                    StoryBookChoiceLabel(
                                        book: book, appearance: appearance, coverLoader: model.coverLoader,
                                        showsEditionDetails: (counts[book.title] ?? 0) > 1
                                    )
                                    Image(systemName: selectedBookID == book.id ? "checkmark.circle.fill" : "chevron.right")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(selectedBookID == book.id ? appearance.accent : appearance.secondary)
                                        .accessibilityHidden(true)
                                }
                                .padding(12)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selectedBookID == book.id ? .isSelected : [])
                            .accessibilityIdentifier("story.bookPicker.book.\(book.id)")
                            if book.id != books.last?.id {
                                Divider().padding(.leading, 64)
                            }
                        }
                    }
                    .background(appearance.surface, in: RoundedRectangle(cornerRadius: 16))
                }
            }
            .padding(.horizontal, LibraryAppearance.horizontalInset)
            .padding(.top, 16)
            .padding(.bottom, 28)
        }
    }
}

@MainActor
struct StoryBookChoiceLabel: View {
    let book: LibraryBook
    let appearance: LibraryAppearance
    let coverLoader: (@Sendable (String) async -> Data?)?
    let showsEditionDetails: Bool

    var body: some View {
        HStack(spacing: 12) {
            LibraryBookCoverView(
                book: book, appearance: appearance,
                size: CGSize(width: 40, height: 56), coverLoader: coverLoader
            )
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(book.title)
                    .font(LibraryAppearance.bookTitleFont)
                    .foregroundStyle(appearance.foreground)
                StoryFittingRow(spacing: 6, stackedSpacing: 3) {
                    Text(book.format == .epub ? "EPUB" : "TXT")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(appearance.accentSoft, in: Capsule())
                    if let volume = LibraryBookMetrics.volumeLabel(for: book) {
                        Text(volume).font(.caption.monospacedDigit()).foregroundStyle(appearance.secondary)
                    }
                }
                if showsEditionDetails {
                    Text("同名副本 · \(LibraryBookMetrics.editionSummary(for: book))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(appearance.secondary)
                }
            }
            .lineLimit(nil)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Shared Fate-Dice configuration rows for both the pre-launch Config Center and the live Theater settings sheet.
@MainActor
struct StoryFateDiceSettingsRows: View {
    let appearance: LibraryAppearance
    let accessibilityPrefix: String

    @AppStorage(StoryFateDiceSettings.enabledKey) private var fateDiceEnabled = false
    @AppStorage(StoryFateDiceSettings.executionModeKey) private var fateDiceExecutionModeRaw = StoryFateDiceExecutionMode.inlineSingleRequest.rawValue
    @AppStorage(StoryFateDiceSettings.modeKey) private var fateDiceModeRaw = StoryFateDiceMode.hybrid.rawValue
    @AppStorage(StoryFateDiceSettings.intensityKey) private var fateIntensityRaw = StoryFateIntensity.balanced.rawValue
    @AppStorage(StoryFateDiceSettings.displayModeKey) private var diceDisplayRaw = StoryFateDiceSettings.displayMode().rawValue
    @State private var showFineTuning = false

    private var isSeparatePrecheck: Bool {
        fateDiceExecutionModeRaw == StoryFateDiceExecutionMode.separatePrecheck.rawValue
    }

    private var activeSummaryText: String {
        let timing = isSeparatePrecheck ? "独立裁判" : "合并暗流"
        let mode = fateDiceModeRaw == StoryFateDiceMode.aiRealismOnly.rawValue ? "纯 AI 写实" : "因果变数"
        let intensity = (StoryFateIntensity(rawValue: fateIntensityRaw) ?? .balanced).title
        if !isSeparatePrecheck {
            return "\(timing) · \(mode) · \(intensity)"
        }
        let badge = diceDisplayRaw == "hidden" ? "关闭显示" : (diceDisplayRaw == "badgeOnly" ? "仅微标" : "浮层动画")
        return "\(timing) · \(mode) · \(intensity) · \(badge)"
    }

    var body: some View {
        Toggle(isOn: $fateDiceEnabled) {
            HStack(spacing: 12) {
                StorySettingIcon(name: "die.face.5", appearance: appearance)
                VStack(alignment: .leading, spacing: 3) {
                    Text("命运骰子判定")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(appearance.foreground)
                    Text(fateDiceEnabled ? activeSummaryText : "可选 · 让局势与代价影响行动结果")
                        .font(.footnote)
                        .foregroundStyle(fateDiceEnabled ? appearance.accent : appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .tint(appearance.accent)
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(minHeight: 56)
        .accessibilityIdentifier("\(accessibilityPrefix).enabled")

        if fateDiceEnabled {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    showFineTuning.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Text(showFineTuning ? "收起骰子细调" : "展开骰子细调")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(appearance.secondary)
                    Spacer(minLength: 4)
                    Image(systemName: showFineTuning ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(appearance.secondary.opacity(0.75))
                }
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(showFineTuning ? "已展开" : "已收起")

            if showFineTuning {
                StoryFateDiceFineTuning(
                    appearance: appearance,
                    accessibilityPrefix: accessibilityPrefix,
                    fateDiceExecutionModeRaw: $fateDiceExecutionModeRaw,
                    fateDiceModeRaw: $fateDiceModeRaw,
                    fateIntensityRaw: $fateIntensityRaw,
                    diceDisplayRaw: diceDisplayRaw,
                    isSeparatePrecheck: isSeparatePrecheck
                )
            }
        }
    }
}

@MainActor
private struct StoryFateDiceFineTuning: View {
    let appearance: LibraryAppearance
    let accessibilityPrefix: String
    @Binding var fateDiceExecutionModeRaw: String
    @Binding var fateDiceModeRaw: String
    @Binding var fateIntensityRaw: String
    let diceDisplayRaw: String
    let isSeparatePrecheck: Bool

    var body: some View {
        StoryConfigRowDivider(appearance: appearance)

        VStack(alignment: .leading, spacing: 8) {
            Text("执行时机")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(appearance.foreground)
            StoryFittingRow(spacing: 6) {
                ForEach(StoryFateDiceExecutionMode.allCases, id: \.rawValue) { timing in
                    StorySettingChoice(
                        title: timing == .inlineSingleRequest ? "合并暗流" : "独立裁判",
                        selected: fateDiceExecutionModeRaw == timing.rawValue,
                        appearance: appearance
                    ) { fateDiceExecutionModeRaw = timing.rawValue }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("执行时机")
            .accessibilityIdentifier("\(accessibilityPrefix).executionMode")
            Text(isSeparatePrecheck
                 ? "发送前先由独立裁判对照场景、六维、特质与随身物做合理性判定，再展示签象。"
                 : "推荐：0 额外请求。由主模型在思考阶段结合场景、六维、特质与随身物自然演绎，暗流无痕不打断阅读。")
                .font(.caption2)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)

        StoryConfigRowDivider(appearance: appearance)

        VStack(alignment: .leading, spacing: 8) {
            Text("判定方式")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(appearance.foreground)
            StoryFittingRow(spacing: 6) {
                ForEach(StoryFateDiceMode.allCases, id: \.rawValue) { mode in
                    StorySettingChoice(
                        title: mode == .hybrid ? "因果变数" : "纯 AI 写实",
                        selected: fateDiceModeRaw == mode.rawValue,
                        appearance: appearance
                    ) { fateDiceModeRaw = mode.rawValue }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("判定方式")
            .accessibilityIdentifier("\(accessibilityPrefix).mode")
            Text(fateDiceModeRaw == StoryFateDiceMode.aiRealismOnly.rawValue
                 ? "完全按客观实力与常理推进，不叠加随机因果偏折。"
                 : "严守场景与角色合理性，有悬念时在顺遂、得中有患、失中得机与受阻间弹性波动，偶有稀缺机缘。")
                .font(.caption).foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)

        if fateDiceModeRaw == StoryFateDiceMode.hybrid.rawValue {
            StoryConfigRowDivider(appearance: appearance)

            VStack(alignment: .leading, spacing: 8) {
                Text("波澜烈度")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(appearance.foreground)
                StoryFittingRow(spacing: 6) {
                    ForEach(StoryFateIntensity.allCases, id: \.rawValue) { level in
                        StorySettingChoice(
                            title: level.title,
                            selected: fateIntensityRaw == level.rawValue,
                            appearance: appearance
                        ) { StoryFateDiceSettings.setIntensity(level) }
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("波澜烈度")
                .accessibilityIdentifier("\(accessibilityPrefix).intensity")
                Text((StoryFateIntensity(rawValue: fateIntensityRaw) ?? .balanced).detail)
                    .font(.caption).foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }

        StoryConfigRowDivider(appearance: appearance)

        VStack(alignment: .leading, spacing: 8) {
            Text("签象显示（独立裁判模式生效）")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(appearance.foreground)
            StoryFittingRow(spacing: 6) {
                ForEach(StoryFateDiceSettings.DisplayMode.allCases, id: \.rawValue) { display in
                    StorySettingChoice(
                        title: display == .overlay ? "浮层动画" : (display == .badgeOnly ? "仅微标" : "关闭显示"),
                        selected: diceDisplayRaw == display.rawValue,
                        appearance: appearance
                    ) { StoryFateDiceSettings.setDisplayMode(display) }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("掷骰显示方式")
            .accessibilityIdentifier("\(accessibilityPrefix).showBadge")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}
