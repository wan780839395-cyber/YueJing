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
    var onSessionCreated: ((StorySession) -> Void)? = nil

    @AppStorage("story.globalPresetID") private var globalPresetID = ""
    @AppStorage(StoryCustomScheduledTaskStore.masterEnabledKey) private var scheduledTasksEnabled = true
    @AppStorage(StoryImageRuntimeSettings.autoGenerateKey) private var autoGenerateImages = true
    @AppStorage(StoryReadingDensity.storageKey) private var readingDensityRaw = StoryReadingDensity.comfortable.rawValue
    @AppStorage("story.showThinkingChain") private var showThinkingChain = false
    @AppStorage(StoryFateDiceSettings.enabledKey) private var fateDiceEnabled = false
    @AppStorage(StoryFateDiceSettings.showRollBadgeKey) private var fateDiceShowBadge = true
    @AppStorage(StoryFateDiceSettings.modeKey) private var fateDiceModeRaw = StoryFateDiceMode.hybrid.rawValue
    @State private var textModelName: String?
    @State private var summaryModelName: String?
    @State private var imageModelName: String?
    @State private var activePresetName: String?
    @State private var installedPluginCount = 0
    @State private var enabledPluginCount = 0

    @State private var isPresentingModelConfig = false
    @ObservedObject private var imageStyleStore = StoryImageStyleObservableStore.shared
    @State private var isPresentingPresetWorkshop = false
    @State private var isPresentingTavernWorkshop = false
    @State private var isPresentingRequestLog = false
    @ObservedObject private var noticeCenter = StoryAuxiliaryModelNoticeCenter.shared
    @ObservedObject private var requestLogCenter = StoryRequestLogCenter.shared
    @State private var presetRefreshTask: Task<Void, Never>?
    @State private var localSummariesTask: Task<Void, Never>?
    @StateObject private var pickerHandoff = StoryDocumentPickerHandoff()
    @State private var isImportingTavernFile = false
    @State private var importFeedbackMessage: String?
    @State private var importErrorMessage: String?
    @State private var importTask: Task<Void, Never>?
    @State private var importedCard: StoryTavernCard?
    @State private var selectedGreetingIndex: Int = 0
    @State private var isStartingCardStory = false
    @State private var isPresentingCardBookPicker = false
    @State private var cardStartTask: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss

    private var modelSummaryText: String {
        var extraRoles: [String] = []
        if summaryModelName != nil { extraRoles.append("摘要") }
        if imageModelName != nil { extraRoles.append("生图") }
        if let textModelName {
            if extraRoles.isEmpty {
                return textModelName
            }
            return "\(textModelName) · +\(extraRoles.joined(separator: "/"))"
        }
        if !extraRoles.isEmpty {
            return "主对话未配 · \(extraRoles.joined(separator: "/"))"
        }
        return "未配置"
    }

    private var presetSummaryText: String {
        if let activePresetName, !activePresetName.isEmpty {
            return activePresetName
        }
        return "未启用"
    }

    private var extensionSummaryText: String {
        let taskPart = scheduledTasksEnabled ? "循环任务开" : "循环任务关"
        if installedPluginCount == 0 {
            return taskPart
        }
        return "扩展 \(enabledPluginCount)/\(installedPluginCount) · \(taskPart)"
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
                VStack(alignment: .leading, spacing: 16) {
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
                        model: model,
                        appearance: appearance,
                        sessionID: sessionID
                    )
                case .tavernImport:
                    tavernImportSubpage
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
        .sheet(isPresented: $isPresentingCardBookPicker) {
            if let card = importedCard {
                StoryConfigBookPickerSheet(
                    appearance: appearance,
                    books: model.books,
                    cardName: card.name,
                    onSelectBook: { book in
                        isPresentingCardBookPicker = false
                        startStory(from: card, book: book)
                    }
                )
            }
        }
        .sheet(isPresented: $isPresentingRequestLog) {
            StoryRequestLogSheet(appearance: appearance, sessionID: sessionID)
        }
        .onAppear {
            refreshLocalSummaries()
            refreshActivePresetSummary()
        }
        .onReceive(NotificationCenter.default.publisher(for: .storyModelConfigurationDidChange)) { _ in
            refreshLocalSummaries()
        }
        .onReceive(NotificationCenter.default.publisher(for: .storyTavernSettingsDidChange)) { _ in
            refreshLocalSummaries()
            refreshActivePresetSummary()
        }
        .onDisappear {
            presetRefreshTask?.cancel()
            presetRefreshTask = nil
            localSummariesTask?.cancel()
            localSummariesTask = nil
            importTask?.cancel()
            importTask = nil
            cardStartTask?.cancel()
            cardStartTask = nil
            pickerHandoff.reset()
        }
        .onChange(of: globalPresetID) { _ in
            refreshActivePresetSummary()
            onPresetChanged?()
        }
        .accessibilityIdentifier("story.config.center")
    }

    // MARK: - Sections
    private var readinessHeroSection: some View {
        StoryConfigReadinessHeroCard(
            appearance: appearance,
            textModelName: textModelName,
            summaryModelName: summaryModelName,
            imageModelName: imageModelName,
            activePresetName: activePresetName,
            extensionSummaryText: extensionSummaryText,
            isExtensionActive: enabledPluginCount > 0 || scheduledTasksEnabled
        )
    }


    private var modelGroupSection: some View {
        let activeStyle = imageStyleStore.selectedPreset
        let illustrationBadge = "\(autoGenerateImages ? "自动" : "手动") · \(activeStyle.name)"
        return StoryConfigGroupCard(
            title: "1. 模型与生图规则",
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
                        isHighlighted: textModelName != nil || summaryModelName != nil || imageModelName != nil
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
                        subtitle: "默认主画风 · 自动生图 · 锚点配图 · 并发/顺序 · 参考图",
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
            title: "2. 叙事预设与阅读表现",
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
                        subtitle: "导入或保存预设后自动默认启用，对所有故事生效",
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
                        subtitle: "默认留白行距 · 台词与旁白分层 · 思维链显示偏好",
                        badgeText: showThinkingChain ? "\(densityName) · CoT开" : densityName,
                        isHighlighted: showThinkingChain
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("story.config.readingDisplay")

                StoryConfigRowDivider(appearance: appearance)

                Toggle(isOn: $fateDiceEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("命运骰子判定")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(appearance.foreground)
                        Text("默认关闭；开启后发送前将当前行动、上一幕结尾（至多400字）与境界交给选定裁判或摘要模型判定，可能产生少量调用费用")
                            .font(.caption2)
                            .foregroundStyle(appearance.secondary)
                    }
                }
                .tint(appearance.accent)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .accessibilityIdentifier("story.config.fateDice.enabled")

                if fateDiceEnabled {
                    StoryConfigRowDivider(appearance: appearance)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("判定方式")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(appearance.foreground)
                        Picker("判定方式", selection: $fateDiceModeRaw) {
                            Text("AI 胜算 + 骰子微调").tag(StoryFateDiceMode.hybrid.rawValue)
                            Text("纯 AI 写实无骰").tag(StoryFateDiceMode.aiRealismOnly.rawValue)
                        }
                        .pickerStyle(.segmented)
                        .accessibilityIdentifier("story.config.fateDice.mode")
                        Text("只约束战果与真实代价，不覆盖预设文风、前端与选项格式")
                            .font(.caption2)
                            .foregroundStyle(appearance.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)

                    StoryConfigRowDivider(appearance: appearance)

                    Toggle(isOn: $fateDiceShowBadge) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("明骰战报徽章")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(appearance.foreground)
                            Text("关闭后改为暗骰纯剧情，不显示检定结果胶囊")
                                .font(.caption2)
                                .foregroundStyle(appearance.secondary)
                        }
                    }
                    .tint(appearance.accent)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .accessibilityIdentifier("story.config.fateDice.showBadge")
                }
            }
        }
    }

    private var tavernAndExtensionGroupSection: some View {
        StoryConfigGroupCard(
            title: "3. 扩展、工坊与导入",
            appearance: appearance
        ) {
            VStack(spacing: 0) {
                NavigationLink(value: ConfigCenterRoute.plugins) {
                    StoryConfigActionRow(
                        appearance: appearance,
                        icon: "puzzlepiece.extension",
                        title: "扩展与循环任务",
                        subtitle: "管理兼容扩展与后台循环任务总开关",
                        badgeText: extensionSummaryText,
                        isHighlighted: enabledPluginCount > 0 || scheduledTasksEnabled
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
                        subtitle: "一键导入 PNG / JSON 角色卡或独立世界书并快速开局",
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
            VStack(alignment: .leading, spacing: 16) {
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
                    if let card = importedCard {
                        Divider()
                            .overlay(appearance.edge.opacity(0.45))
                        let nonEmptyGreetings = ([card.firstMessage] + card.alternateGreetings)
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty }
                        if !card.alternateGreetings.isEmpty, nonEmptyGreetings.count > 1 {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 8) {
                                    Text("开场白选择")
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(appearance.foreground)
                                    Spacer(minLength: 8)
                                    Picker("开场白选择", selection: $selectedGreetingIndex) {
                                        ForEach(Array(nonEmptyGreetings.enumerated()), id: \.offset) { index, _ in
                                            Text(index == 0 ? "主开场白" : "备选开场白 \(index)")
                                                .tag(index)
                                        }
                                    }
                                    .pickerStyle(.menu)
                                    .tint(appearance.accent)
                                    .accessibilityIdentifier("story.config.card.greetingPicker")
                                }
                                let previewText = nonEmptyGreetings.indices.contains(selectedGreetingIndex)
                                    ? nonEmptyGreetings[selectedGreetingIndex]
                                    : (nonEmptyGreetings.first ?? "")
                                if !previewText.isEmpty {
                                    Text(previewText)
                                        .font(.caption2)
                                        .foregroundStyle(appearance.secondary)
                                        .lineLimit(2)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            Divider()
                                .overlay(appearance.edge.opacity(0.45))
                        }
                        StoryConfigCardQuickStartBar(
                            appearance: appearance,
                            cardName: card.name,
                            hasFirstMessage: !card.firstMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                            isStarting: isStartingCardStory,
                            onStart: {
                                handleQuickStartFromImportedCard(card)
                            }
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
        selectedGreetingIndex = 0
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
                    importedCard = card
                    selectedGreetingIndex = 0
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

    private func handleQuickStartFromImportedCard(_ card: StoryTavernCard) {
        guard !isStartingCardStory else { return }
        guard model.service != nil else {
            importErrorMessage = "故事服务尚未就绪，请稍后重试。"
            return
        }
        guard !model.books.isEmpty else {
            importErrorMessage = "书架暂无可用书籍，请先在书架导入一本书后再用角色卡开局。"
            return
        }
        if model.books.count == 1, let onlyBook = model.books.first {
            startStory(from: card, book: onlyBook)
        } else {
            isPresentingCardBookPicker = true
        }
    }

    private func startStory(from card: StoryTavernCard, book: LibraryBook) {
        guard let service = model.service else {
            importErrorMessage = "故事服务尚未就绪，请稍后重试。"
            return
        }
        let trimmedName = card.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let roleName = trimmedName.isEmpty ? "未命名角色" : trimmedName
        let premiseParts = [
            card.scenario.trimmingCharacters(in: .whitespacesAndNewlines),
            card.description.trimmingCharacters(in: .whitespacesAndNewlines),
            card.personality.trimmingCharacters(in: .whitespacesAndNewlines)
        ].filter { !$0.isEmpty }
        let premise = premiseParts.isEmpty ? "以角色卡「\(roleName)」展开故事" : premiseParts.joined(separator: "\n")
        let trimmedPreset = globalPresetID.trimmingCharacters(in: .whitespacesAndNewlines)
        let presetID: String? = trimmedPreset.isEmpty ? nil : trimmedPreset

        isStartingCardStory = true
        importErrorMessage = nil
        cardStartTask?.cancel()
        cardStartTask = Task { @MainActor in
            defer {
                isStartingCardStory = false
                cardStartTask = nil
            }
            do {
                let created = try await service.startStory(
                    book: book,
                    roleKind: .original,
                    roleName: roleName,
                    premise: premise,
                    presetID: presetID,
                    profile: card.sessionProfile,
                    customOpening: selectedCardOpening(for: card)
                )
                if let onSessionCreated {
                    dismiss()
                    onSessionCreated(created)
                } else {
                    importFeedbackMessage = "已用角色卡「\(roleName)」在《\(book.title)》开局，可在故事大厅进入。"
                }
            } catch is CancellationError {
                return
            } catch {
                importErrorMessage = "角色卡开局失败：\(error.localizedDescription)"
            }
        }
    }

    private func selectedCardOpening(for card: StoryTavernCard) -> String? {
        let all = ([card.firstMessage] + card.alternateGreetings)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !all.isEmpty else { return card.sessionOpening }
        if all.indices.contains(selectedGreetingIndex) {
            return all[selectedGreetingIndex]
        }
        return all.first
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
        localSummariesTask?.cancel()
        localSummariesTask = Task {
            let snapshot: (text: String?, summary: String?, image: String?, totalPlugins: Int, enabledPlugins: Int) = await Task.detached(priority: .userInitiated) {
                let textConfig = try? StoryModelVault.load()
                let summaryConfig = try? StoryModelVault.loadSummaryConfiguration()
                let imageConfig = try? StoryImageModelVault.load()
                let plugins = StoryDeclarativePluginSettings.loadAll()
                return (
                    text: Self.nonEmptyTrimmed(textConfig?.model),
                    summary: Self.nonEmptyTrimmed(summaryConfig?.model),
                    image: Self.nonEmptyTrimmed(imageConfig?.model),
                    totalPlugins: plugins.count,
                    enabledPlugins: plugins.filter(\.enabled).count
                )
            }.value
            await MainActor.run {
                guard !Task.isCancelled else { return }
                textModelName = snapshot.text
                summaryModelName = snapshot.summary
                imageModelName = snapshot.image
                installedPluginCount = snapshot.totalPlugins
                enabledPluginCount = snapshot.enabledPlugins
                imageStyleStore.reload()
                localSummariesTask = nil
            }
        }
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
    let extensionSummaryText: String
    let isExtensionActive: Bool

    private var configuredRoleCount: Int {
        [textModelName, summaryModelName, imageModelName]
            .compactMap { $0 }
            .count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("配置总览")
                        .font(.system(.headline, design: .serif).weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                    Text(textModelName != nil ? "主对话已就绪，可随时开局续写" : "请先配置主对话模型接口以启用 AI 续写")
                        .font(.caption)
                        .foregroundStyle(appearance.secondary)
                }
                Spacer(minLength: 6)
                Text("\(configuredRoleCount)/3 模型")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(textModelName != nil ? appearance.accent : appearance.sealAccent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(
                        (textModelName != nil ? appearance.accentSoft : appearance.sealSoft),
                        in: Capsule()
                    )
            }

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 8),
                    GridItem(.flexible(), spacing: 8)
                ],
                spacing: 8
            ) {
                readinessCell(
                    label: "主对话模型",
                    value: textModelName ?? "未配置",
                    isReady: textModelName != nil
                )
                readinessCell(
                    label: "摘要模型",
                    value: summaryModelName ?? "跟随主对话",
                    isReady: summaryModelName != nil
                )
                readinessCell(
                    label: "生图模型",
                    value: imageModelName ?? "未配置",
                    isReady: imageModelName != nil
                )
                readinessCell(
                    label: "全局预设",
                    value: activePresetName ?? "未启用",
                    isReady: activePresetName != nil
                )
                readinessCell(
                    label: "扩展与循环任务",
                    value: extensionSummaryText,
                    isReady: isExtensionActive
                )
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: [
                    appearance.surface,
                    appearance.accentSoft.opacity(appearance.isDarkSurface ? 0.22 : 0.3)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.8), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier("story.config.readinessHero")
    }

    private func readinessCell(label: String, value: String, isReady: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Circle()
                    .fill(isReady ? appearance.accent : appearance.secondary.opacity(0.4))
                    .frame(width: 5.5, height: 5.5)
                    .accessibilityHidden(true)
                Text(label)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(appearance.secondary)
                    .lineLimit(1)
            }
            Text(value)
                .font(.caption.weight(isReady ? .semibold : .regular))
                .foregroundStyle(isReady ? appearance.foreground : appearance.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            appearance.subtleSurface.opacity(appearance.isDarkSurface ? 0.65 : 0.78),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isReady ? appearance.accent.opacity(0.24) : appearance.edge.opacity(0.45),
                    lineWidth: 0.6
                )
                .allowsHitTesting(false)
        }
    }
}

@MainActor
private struct StoryConfigBookPickerSheet: View {
    let appearance: LibraryAppearance
    let books: [LibraryBook]
    let cardName: String
    let onSelectBook: (LibraryBook) -> Void
    @Environment(\.dismiss) private var dismiss

    private var displayName: String {
        let trimmed = cardName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "角色卡" : trimmed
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
        .accessibilityIdentifier("story.config.bookPickerSheet")
    }

    private var bookPickerScrollBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("选择一本书架书籍作为「\(displayName)」的世界基底：")
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
                    .padding(.horizontal, 4)

                VStack(spacing: 0) {
                    ForEach(Array(books.enumerated()), id: \.element.id) { index, book in
                        StoryConfigBookPickerRow(
                            book: book,
                            isRecommended: index == 0,
                            appearance: appearance,
                            onTap: { onSelectBook(book) }
                        )
                        if index + 1 < books.count {
                            Divider()
                                .overlay(appearance.edge.opacity(0.5))
                                .padding(.leading, 48)
                        }
                    }
                }
                .background(appearance.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(appearance.edge.opacity(0.72), lineWidth: 0.75)
                        .allowsHitTesting(false)
                }
            }
            .padding(.horizontal, LibraryAppearance.horizontalInset)
            .padding(.top, 16)
            .padding(.bottom, 28)
        }
    }
}

private struct StoryConfigBookPickerRow: View {
    let book: LibraryBook
    let isRecommended: Bool
    let appearance: LibraryAppearance
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                Image(systemName: "book.closed")
                    .font(.subheadline)
                    .foregroundStyle(appearance.accent)
                    .frame(width: 24)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(book.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(appearance.foreground)
                        .lineLimit(1)
                    Text(book.format == .epub ? "EPUB 书籍" : "TXT 书籍")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if isRecommended {
                    Text("推荐")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(appearance.accentSoft, in: Capsule())
                }
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.secondary.opacity(0.6))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: LibraryAppearance.minimumControlHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
