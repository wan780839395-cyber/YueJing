import Foundation
import ReaderDomain
import SwiftUI
import UIKit

/// Persisted user preference for story Function Calling (`StoryTavernConfiguration.toolModeEnabled`).
/// Defaults to enabled so SillyTavern SPreset ToolBindings and function-calling presets work out of the box.
enum StoryTavernToolModeSettings {
    static let enabledKey = "story.tavern.toolModeEnabled"

    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: enabledKey) != nil else { return true }
        return defaults.bool(forKey: enabledKey)
    }
}

/// Persisted user preference for SillyTavern-aligned open script permissions.
/// Defaults to enabled so enabled presets and scripts can run model requests, worldbook edits,
/// and console actions without per-call blocking popups (Keychain API keys and LogUpload stripping
/// remain strictly protected regardless of this setting).
enum StoryTavernOpenPermissions {
    static let enabledKey = "story.tavern.openPermissions"

    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: enabledKey) != nil else { return true }
        return defaults.bool(forKey: enabledKey)
    }
}

/// Centralized runtime settings for the XiaoBaiX compatibility suite.
/// Read directly by `StorySessionTheaterView` and persisted via `UserDefaults` / `@AppStorage`.
/// Preserves legacy keys `story.recurringAnalysis.enabled`, `story.recurringAnalysis.interval`,
/// and `story.tavern.toolModeEnabled`.
enum StoryXiaoBaiXRuntimeSettings {
    static let suiteDisplayName = "前端卡片与变量套件"

    // MARK: Rendering & Interaction Keys
    static let blockRenderEnabledKey = "story.xiaobaix.blockRender.enabled"
    static let renderFloorLimitKey = "story.xiaobaix.blockRender.floors"
    static let interactiveBridgeEnabledKey = "story.xiaobaix.interactiveBridge.enabled"
    static let immersiveTemplateEnabledKey = "story.xiaobaix.template.enabled"
    static let immersiveTemplateHTMLKey = "story.xiaobaix.template.html"
    static let immersiveTemplatePatternKey = "story.xiaobaix.template.pattern"

    // MARK: Variable System Keys
    static let variableSystemEnabledKey = "story.xiaobaix.variables.enabled"
    static let variableModeKey = "story.xiaobaix.variables.mode"
    static let variablePanelEnabledKey = "story.xiaobaix.variables.panel"

    // MARK: Recurring Analysis & Tool Keys (Preserved Legacy Keys)
    static let recurringAnalysisEnabledKey = StoryRecurringAnalysisSettings.enabledKey
    static let recurringAnalysisIntervalKey = StoryRecurringAnalysisSettings.intervalKey
    static let customAnalysisPromptKey = StoryRecurringAnalysisSettings.customPromptKey
    static let scheduledTasksEnabledKey = StoryCustomScheduledTaskStore.masterEnabledKey

    // MARK: Options & Defaults
    static let renderFloorLimitOptions = [2, 3, 5, 10, 0]
    static let defaultRenderFloorLimit = 2
    static let variableModeOptions = ["1.0", "2.0", "3.0"]
    static let defaultVariableMode = "3.0"

    static func normalizedRenderFloorLimit(_ value: Int) -> Int {
        if value == 20 { return 10 }
        return renderFloorLimitOptions.contains(value) ? value : defaultRenderFloorLimit
    }

    static func normalizedVariableMode(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return variableModeOptions.contains(trimmed) ? trimmed : defaultVariableMode
    }

    private static func boolValue(forKey key: String, default defaultValue: Bool, defaults: UserDefaults) -> Bool {
        guard defaults.object(forKey: key) != nil else { return defaultValue }
        return defaults.bool(forKey: key)
    }

    // MARK: Static Readers (Consumed by StorySessionTheaterView)

    static func blockRenderEnabled(defaults: UserDefaults = .standard) -> Bool {
        boolValue(forKey: blockRenderEnabledKey, default: true, defaults: defaults)
    }

    static func renderFloorLimit(defaults: UserDefaults = .standard) -> Int {
        guard defaults.object(forKey: renderFloorLimitKey) != nil else { return defaultRenderFloorLimit }
        return normalizedRenderFloorLimit(defaults.integer(forKey: renderFloorLimitKey))
    }

    static func interactiveBridgeEnabled(defaults: UserDefaults = .standard) -> Bool {
        boolValue(forKey: interactiveBridgeEnabledKey, default: true, defaults: defaults)
    }

    static func immersiveTemplateEnabled(defaults: UserDefaults = .standard) -> Bool {
        boolValue(forKey: immersiveTemplateEnabledKey, default: false, defaults: defaults)
    }

    static func immersiveTemplateHTML(defaults: UserDefaults = .standard) -> String {
        defaults.string(forKey: immersiveTemplateHTMLKey) ?? ""
    }

    static func immersiveTemplatePattern(defaults: UserDefaults = .standard) -> String {
        defaults.string(forKey: immersiveTemplatePatternKey) ?? ""
    }

    static func variableSystemEnabled(defaults: UserDefaults = .standard) -> Bool {
        boolValue(forKey: variableSystemEnabledKey, default: true, defaults: defaults)
    }

    static func variableMode(defaults: UserDefaults = .standard) -> String {
        normalizedVariableMode(defaults.string(forKey: variableModeKey) ?? defaultVariableMode)
    }

    static func variablePanelEnabled(defaults: UserDefaults = .standard) -> Bool {
        boolValue(forKey: variablePanelEnabledKey, default: true, defaults: defaults)
    }

    static func recurringAnalysisEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: recurringAnalysisEnabledKey)
    }

    static func recurringAnalysisInterval(defaults: UserDefaults = .standard) -> Int {
        StoryRecurringAnalysisSettings.normalizedInterval(defaults.integer(forKey: recurringAnalysisIntervalKey))
    }

    static func customAnalysisPrompt(defaults: UserDefaults = .standard) -> String {
        defaults.string(forKey: customAnalysisPromptKey) ?? ""
    }

    static func toolModeEnabled(defaults: UserDefaults = .standard) -> Bool {
        StoryTavernToolModeSettings.isEnabled(defaults: defaults)
    }

    static func scheduledTasksEnabled(defaults: UserDefaults = .standard) -> Bool {
        StoryCustomScheduledTaskStore.isMasterEnabled(defaults: defaults)
    }

}

/// Persisted user preference for story vector memory recall (`StoryTavernConfiguration.vectorMemory`).
/// Defaults to disabled; when enabled, recalls semantically similar prior turns within the current branch only.
enum StoryVectorMemorySettings {
    static let enabledKey = StoryEmbeddingModelVault.enabledKey
    static let topKKey = "story.tavern.vectorMemory.topK"
    static let topKOptions = [3, 5, 8]
    static let windowKey = "story.tavern.vectorMemory.localWindow"
    static let defaultWindow = 240
    static let defaultTopK = 3

    static func normalizedTopK(_ value: Int) -> Int {
        value > 0 ? value : defaultTopK
    }

    static func makeConfig(defaults: UserDefaults = .standard) -> StoryVectorMemoryConfig {
        let enabled = defaults.bool(forKey: enabledKey)
        let storedTopK = defaults.integer(forKey: topKKey)
        let topK = normalizedTopK(storedTopK)
        let size = defaults.integer(forKey: windowKey)
        return StoryVectorMemoryConfig(enabled: enabled, topK: topK, localWindow: size > 0 ? size : defaultWindow)
    }

    /// Opening a preview, requesting a retry or building a background task never implicitly
    /// authorizes an embedding request. Only an eligible foreground send may select a grant.
    static func makeConfig(for chat: StoryModelConfiguration, allowRemote: Bool) async throws -> StoryVectorMemoryConfig {
        var config = makeConfig()
        guard config.enabled, allowRemote, chat.directStorySend else { return config }
        if let approved = try await StoryEmbeddingModelVault.active(for: chat) {
            config.remote = .approved(approved)
        }
        return config
    }
}

/// Persisted user-imported declarative plugins (`StoryDeclarativePluginSpec`).
/// Keep large script bodies on disk and lightweight plugin metadata in settings.
enum StoryDeclarativePluginSettings {
    @MainActor static var installationIDs: [String: UUID] = [:]
    static let enableNewKey = "story.tavern.enableNewPlugins"
    static let storageKey = StoryDeclarativePluginStorage.defaultsKey
    static let suiteMapKey = "story.tavern.declarativePluginSuites"
    static let metadataMapKey = "story.tavern.declarativePluginMetadata"

    struct PluginImportMetadata: Codable, Equatable, Sendable {
        let format: StoryTavernPluginFormat
        let unmappedFeatures: [String]
        let scriptButtons: [String]
        let info: String?
        var compatibilityTier: StoryPluginCompatibilityTier? = nil
        var supportsScriptExecution: Bool? = nil
        var unsupportedHighlights: [String]? = nil
        var helperSummary: StoryTavernHelperSummary? = nil

        init(
            format: StoryTavernPluginFormat,
            unmappedFeatures: [String],
            scriptButtons: [String],
            info: String?,
            compatibilityTier: StoryPluginCompatibilityTier? = nil,
            supportsScriptExecution: Bool? = nil,
            unsupportedHighlights: [String]? = nil
        ) {
            self.format = format
            self.unmappedFeatures = unmappedFeatures
            self.scriptButtons = scriptButtons
            self.info = info
            self.compatibilityTier = compatibilityTier
            self.supportsScriptExecution = supportsScriptExecution
            self.unsupportedHighlights = unsupportedHighlights
        }
    }

    static func loadLight(defaults: UserDefaults = .standard) -> [StoryDeclarativePluginSpec] {
        StoryDeclarativePluginStorage.loadLight(defaults: defaults)
    }

    static func hasExternalScript(forPluginID id: String, defaults: UserDefaults = .standard) -> Bool {
        StoryDeclarativePluginStorage.hasExternalScript(forPluginID: id, defaults: defaults)
    }

    static func loadAll(defaults: UserDefaults = .standard) -> [StoryDeclarativePluginSpec] {
        StoryDeclarativePluginStorage.loadAll(defaults: defaults)
    }

    static func enabledPlugins(defaults: UserDefaults = .standard) -> [StoryDeclarativePluginSpec] {
        StoryDeclarativePluginStorage.loadEnabled(defaults: defaults)
    }

    @MainActor static func change(_ plugin: StoryDeclarativePluginSpec, enabled: Bool?,
                                  reviewedInstallation: UUID?) throws -> [StoryDeclarativePluginSpec] {
        // The entry script can be identical while the extension's module graph changed.
        guard reviewedInstallation == installationIDs[plugin.id] else { throw StoryPluginRemoteFetchError.incompleteBundle }
        let list = try StoryDeclarativePluginStorage.change(plugin, enabled: enabled)
        // A grant withdrawn and then reissued must not revive an old panel or draft.
        if enabled != plugin.enabled { installationIDs[plugin.id] = UUID() }
        if enabled != true && plugin.enabled {
            StoryPersistentWebHostPool.shared.revokeLoadedScripts()
        }
        NotificationCenter.default.post(name: .storyTavernSettingsDidChange, object: nil)
        return list
    }

    static var scriptNotice: String {
        scriptNotice(external: StoryPluginBridgeSettings.allowsExternalNetwork())
    }

    static func scriptNotice(external: Bool) -> String {
        let network = external
            ? "当前脚本可将这些内容发到外部地址。在「兼容运行策略」选「仅本地脚本」可关闭所有脚本的外部联网。"
            : "当前已关闭脚本的外部联网。"
        return "仅启用可信脚本。进入剧场、发送消息或打开面板时，脚本可读写本局聊天、提示词和变量。" + network
    }

    static func mayOpen(_ plugin: StoryDeclarativePluginSpec) -> Bool {
        guard plugin.enabled, let source = plugin.scriptSource, !source.isEmpty else { return false }
        return StoryDeclarativePluginStorage.loadEnabled(matching: plugin.id).contains {
            $0.scriptSource?.utf8.elementsEqual(source.utf8) == true
        }
    }

    // Called from SwiftUI actions. Hydrating a script can involve file IO.
    nonisolated static func canOpenInstalledScript(_ plugin: StoryDeclarativePluginSpec) async -> Bool {
        !Task.isCancelled && mayOpen(plugin)
    }

    static func loadSuiteMap(defaults: UserDefaults = .standard) -> [String: String] {
        guard let data = defaults.data(forKey: suiteMapKey),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return decoded
    }

    static func saveSuiteMap(_ map: [String: String], defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(map) else { return }
        defaults.set(data, forKey: suiteMapKey)
    }

    static func loadMetadataMap(defaults: UserDefaults = .standard) -> [String: PluginImportMetadata] {
        guard let data = defaults.data(forKey: metadataMapKey),
              let decoded = try? JSONDecoder().decode([String: PluginImportMetadata].self, from: data) else {
            return [:]
        }
        return decoded
    }

    static func saveMetadataMap(_ map: [String: PluginImportMetadata], defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(map) else { return }
        defaults.set(data, forKey: metadataMapKey)
    }

}

/// Persisted user quick actions (`[StoryQuickAction]`) displayed above the theater composer.
/// Tapping a quick action only populates the editable draft or updates branch variables;
/// it never sends a model request automatically.
enum StoryQuickActionSettings {
    static let storageKey = "story.tavern.quickActions"
    static let didChangeNotification = Notification.Name("dev.yuejing.story.quickActionsDidChange")

    static func loadAll(defaults: UserDefaults = .standard) -> [StoryQuickAction] {
        guard let data = defaults.data(forKey: storageKey) else { return [] }
        return (try? JSONDecoder().decode([StoryQuickAction].self, from: data)) ?? []
    }

    static func saveAll(_ actions: [StoryQuickAction], defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(actions) else { return }
        defaults.set(data, forKey: storageKey)
        notifyChange()
    }

    static func notifyChange() {
        DispatchQueue.main.async {
            StoryPersistentWebHostPool.shared.quickRepliesDidChange()
            NotificationCenter.default.post(name: didChangeNotification, object: nil)
            NotificationCenter.default.post(name: .storyTavernSettingsDidChange, object: nil)
        }
    }
}

/// Persisted mapping from `StoryWorldBookRecord.id` to its optional `groupName`
/// (e.g. source SillyTavern lorebook name or user-assigned group).
/// Stored locally so WorldBook group toggling stays compatible with `StoryWorldBookRecord`
/// without altering `ReaderDomain` persistence schema.
enum StoryWorldBookGroupSettings {
    static let storageKey = "story.tavern.worldBookGroupMap"

    static func loadMap(defaults: UserDefaults = .standard) -> [String: String] {
        guard let data = defaults.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return decoded
    }

    static func saveMap(_ map: [String: String], defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(map) else { return }
        defaults.set(data, forKey: storageKey)
    }

    static func normalizedGroupName(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    static func removeEntries(ids: [String], defaults: UserDefaults = .standard) {
        guard !ids.isEmpty else { return }
        var map = loadMap(defaults: defaults)
        var changed = false
        for id in ids where map.removeValue(forKey: id) != nil {
            changed = true
        }
        if changed { saveMap(map, defaults: defaults) }
    }
}

/// Native iOS 16.6 SwiftUI workshop for managing built-in Tavern WorldBook entries
/// and Regex rules persisted in `LibraryService`.
@MainActor
struct StoryTavernWorkshopView: View {
    enum SectionTab: String, CaseIterable, Identifiable {
        case worldBook
        case regex
        case quickActions

        var id: String { rawValue }

        var title: String {
            switch self {
            case .worldBook: return "世界书"
            case .regex: return "正则规则"
            case .quickActions: return "快捷动作"
            }
        }
    }

    @ObservedObject var model: LibraryViewModel
    let appearance: LibraryAppearance
    var sessionID: UUID? = nil
    var sessionTitle: String? = nil
    var activePresetName: String? = nil

    @State private var activeTab: SectionTab = .worldBook
    @State private var worldBookEntries: [StoryWorldBookRecord] = []
    @State private var worldBookGroupMap: [String: String] = [:]
    @State private var regexRules: [StoryRegexRecord] = []
    @State private var quickActions: [StoryQuickAction] = []
    @State private var exportQuickReplies = false
    @State private var installedPluginCount: Int = 0
    @State private var enabledPluginCount: Int = 0
    @State private var localDefaultsTask: Task<Void, Never>?

    private enum WorkshopRoute: Hashable {
        case plugins
    }
    @State private var isLoading = false
    @State private var isImportingWorldBook = false
    @State private var togglingWorldBookGroup: String?
    @State private var isBatchMutatingWorldBook = false
    @State private var isSelectingWorldBooks = false
    @State private var selectedWorldBookIDs: Set<String> = []
    @State private var pendingWorldBookDeletion: PendingWorldBookDeletion?
    @State private var exportingWorldBookGroup: String?
    @State private var errorMessage: String?
    @State private var feedbackMessage: String?

    private struct PendingWorldBookDeletion {
        let title: String
        let buttonTitle: String
        let entries: [StoryWorldBookRecord]

        var message: String {
            let globalCount = entries.filter { $0.sessionID == nil }.count
            let sessionCount = entries.count - globalCount
            var parts: [String] = []
            if globalCount > 0 { parts.append("全局 \(globalCount) 条") }
            if sessionCount > 0 { parts.append("本局 \(sessionCount) 条") }
            let scope = parts.isEmpty ? "共 \(entries.count) 条" : parts.joined(separator: "、")
            return "将永久删除 \(scope)，删除后不再参与后续回合触发。原始角色卡文件与其他分支不受影响。"
        }
    }

    @State private var isPresentingWorldBookEditor = false
    @State private var editingWorldBook: StoryWorldBookRecord?
    @State private var isPresentingRegexEditor = false
    @State private var editingRegex: StoryRegexRecord?
    @State private var isPresentingQuickActionEditor = false
    @StateObject private var pickerHandoff = StoryDocumentPickerHandoff()
    @State private var loadTask: Task<Void, Never>?
    @State private var worldBookImportTask: Task<Void, Never>?
    @State private var privateWorldBookImport: StoryWorldBookPrivateImport?
    @State private var groupToggleTask: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var primaryButtonForeground: Color {
        appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white
    }

    // On iOS 16 keep tab layouts out of the navigation and sheet metadata.
    // Each tab keeps its own concrete lazy stack and row identities.
    private var workshopNavigation: some View {
        NavigationStack {
            VStack(spacing: 0) {
                tabSwitcher
                    .padding(.horizontal, LibraryAppearance.horizontalInset)
                    .padding(.top, 10)
                    .padding(.bottom, 10)

                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if let sessionID {
                            StoryWorkshopRunSummary(sessionID: sessionID, presetName: activePresetName,
                                                    enabledCount: enabledPluginCount, appearance: appearance)
                        }
                        Label("资源管理", systemImage: "tray.full")
                            .font(.headline).foregroundStyle(appearance.foreground)
                        pluginsEntryCard

                        if let errorMessage {
                            statusBanner(isError: true, message: errorMessage)
                        } else if let feedbackMessage {
                            statusBanner(isError: false, message: feedbackMessage)
                        }

                        switch activeTab {
                        case .worldBook:
                            if model.service == nil {
                                emptyOrStatusCard(
                                    title: "本地存储尚未就绪",
                                    detail: "请等待书架服务初始化完成。"
                                )
                            } else if isLoading && worldBookEntries.isEmpty {
                                loadingCard
                            } else {
                                AnyView(worldBookContent)
                            }
                        case .regex:
                            if model.service == nil {
                                emptyOrStatusCard(
                                    title: "本地存储尚未就绪",
                                    detail: "请等待书架服务初始化完成。"
                                )
                            } else if isLoading && regexRules.isEmpty {
                                loadingCard
                            } else {
                                AnyView(regexContent)
                            }
                        case .quickActions:
                            AnyView(quickActionsContent)
                        }
                    }
                    .padding(.horizontal, LibraryAppearance.horizontalInset)
                    .padding(.top, 4)
                    .padding(.bottom, 28)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(appearance.page.ignoresSafeArea())
            .foregroundStyle(appearance.foreground)
            .tint(appearance.accent)
            .storyKeyboardDismissible()
            .navigationTitle("内置酒馆")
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
                    .accessibilityIdentifier("story.tavern.close")
                }
            }
            .navigationDestination(for: WorkshopRoute.self) { destination in
                switch destination {
                case .plugins:
                    StoryPluginListView(
                        service: model.service,
                        appearance: appearance,
                        sessionID: sessionID
                    )
                }
            }
        }
    }

    var body: some View {
        AnyView(workshopNavigation)
        .sheet(item: $privateWorldBookImport) { pending in
            if let service = model.service {
                StoryWorldBookImportReview(pending: pending, store: service.store) { count in
                    feedbackMessage = "已按所选归属导入 \(count) 条世界书设定。"
                    errorMessage = nil
                    Task {
                        do { worldBookEntries = try await service.storyWorldBookEntries(sessionID: sessionID) }
                        catch { errorMessage = "已导入。请重新打开工坊查看最新设定。" }
                    }
                }
            }
        }
        .sheet(isPresented: $isPresentingWorldBookEditor) {
            StoryWorldBookEditorSheet(
                appearance: appearance,
                sessionID: sessionID,
                existing: nil,
                existingGroupName: nil
            ) { record, groupName in
                try await saveWorldBook(record, groupName: groupName)
            }
        }
        .sheet(item: $editingWorldBook) { existing in
            StoryWorldBookEditorSheet(
                appearance: appearance,
                sessionID: sessionID,
                existing: existing,
                existingGroupName: groupName(for: existing)
            ) { record, groupName in
                try await saveWorldBook(record, groupName: groupName)
            }
        }
        .sheet(isPresented: $isPresentingRegexEditor) {
            StoryRegexEditorSheet(
                appearance: appearance,
                sessionID: sessionID
            ) { record in
                try await saveRegex(record)
            }
        }
        .sheet(item: $editingRegex) { existing in
            StoryRegexEditorSheet(
                appearance: appearance,
                sessionID: sessionID,
                existing: existing
            ) { record in
                try await saveRegex(record)
            }
        }
        .sheet(isPresented: $exportQuickReplies) {
            StoryQuickReplyExportView(library: quickActions)
        }
        .sheet(isPresented: $isPresentingQuickActionEditor) {
            StoryQuickActionEditorSheet(appearance: appearance) { action in
                addQuickAction(action)
            }
        }
        .sheet(item: $pickerHandoff.pickerAttempt, onDismiss: {
            pickerHandoff.handleSheetDismissed()
        }) { attempt in
            StoryDocumentFilePicker(
                attempt: attempt,
                coordinator: pickerHandoff.coordinator(for: attempt)
            )
        }
        .confirmationDialog(
            pendingWorldBookDeletion?.title ?? "确认删除世界书条目？",
            isPresented: Binding(
                get: { pendingWorldBookDeletion != nil },
                set: { if !$0 { pendingWorldBookDeletion = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let pending = pendingWorldBookDeletion {
                Button(pending.buttonTitle, role: .destructive) {
                    pendingWorldBookDeletion = nil
                    Task { await deleteWorldBookEntries(pending.entries, description: pending.title) }
                }
            }
            Button("取消", role: .cancel) {
                pendingWorldBookDeletion = nil
            }
        } message: {
            Text(pendingWorldBookDeletion?.message ?? "删除后无法撤销。")
        }
        .sheet(isPresented: Binding(
            get: { exportingWorldBookGroup != nil },
            set: { if !$0 { exportingWorldBookGroup = nil } }
        )) {
            if let service = model.service {
                StoryWorldBookExportSheet(
                    store: service.store,
                    sessionID: sessionID,
                    initialGroup: exportingWorldBookGroup
                )
            }
        }
        .onAppear {
            localDefaultsTask?.cancel()
            localDefaultsTask = Task {
                let loaded: (groups: [String: String], actions: [StoryQuickAction], totalPlugins: Int, enabledPlugins: Int) = await Task.detached(priority: .userInitiated) {
                    let plugins = StoryDeclarativePluginSettings.loadLight()
                    return (
                        StoryWorldBookGroupSettings.loadMap(),
                        StoryQuickActionSettings.loadAll(),
                        plugins.count,
                        plugins.filter(\.enabled).count
                    )
                }.value
                await MainActor.run {
                    guard !Task.isCancelled else { return }
                    worldBookGroupMap = loaded.groups
                    quickActions = loaded.actions
                    installedPluginCount = loaded.totalPlugins
                    enabledPluginCount = loaded.enabledPlugins
                    localDefaultsTask = nil
                }
            }
            triggerReload()
        }
        .onDisappear {
            localDefaultsTask?.cancel()
            localDefaultsTask = nil
            guard !pickerHandoff.isPresenting else { return }
            loadTask?.cancel()
            loadTask = nil
            worldBookImportTask?.cancel()
            worldBookImportTask = nil
            groupToggleTask?.cancel()
            groupToggleTask = nil
        }
        .storySheetChrome(appearance)
        .accessibilityIdentifier("story.tavern.workshop")
    }

    // MARK: - Top Controls

    private var tabSwitcher: some View {
        HStack(spacing: 6) {
            ForEach(SectionTab.allCases) { tab in
                tabButton(tab)
            }
        }
        .padding(4)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.55), lineWidth: 0.5)
        }
    }

    private func tabCount(_ tab: SectionTab) -> Int {
        switch tab {
        case .worldBook: return worldBookEntries.count
        case .regex: return regexRules.count
        case .quickActions: return quickActions.count
        }
    }

    private func tabButton(_ tab: SectionTab) -> some View {
        let isSelected = activeTab == tab
        let count = tabCount(tab)
        return Button {
            if tab != .worldBook {
                isSelectingWorldBooks = false
                selectedWorldBookIDs.removeAll()
            }
            if reduceMotion {
                activeTab = tab
            } else {
                withAnimation(.easeOut(duration: 0.16)) {
                    activeTab = tab
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(tab.title)
                    .font(.footnote.weight(isSelected ? .semibold : .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Text("\(count)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(
                        isSelected
                            ? primaryButtonForeground.opacity(0.18)
                            : appearance.subtleSurface,
                        in: Capsule()
                    )
            }
            .foregroundStyle(isSelected ? primaryButtonForeground : appearance.secondary)
            .frame(maxWidth: .infinity, minHeight: 34)
            .background(
                isSelected ? appearance.accent : Color.clear,
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("story.tavern.tab.\(tab.rawValue)")
    }

    private var activePluginCount: Int {
        enabledPluginCount
    }

    private var pluginsActiveSummary: String? {
        guard installedPluginCount > 0 else {
            return "通过 URL 或文件导入兼容扩展"
        }
        return "已装 \(installedPluginCount) 个 · 启用 \(enabledPluginCount) 个"
    }

    private var pluginsEntryCard: some View {
        NavigationLink(value: WorkshopRoute.plugins) {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: StorySafeSymbol.resolved("puzzlepiece.extension", fallback: "square.grid.2x2"))
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(appearance.accent)
                    .frame(width: 32, height: 32)
                    .background(
                        appearance.accentSoft,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )

                StoryFittingRow {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("插件与扩展")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(appearance.foreground)

                        if let summary = pluginsActiveSummary {
                            Text(summary)
                                .font(.caption)
                                .foregroundStyle(appearance.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    badge(
                        activePluginCount > 0 ? "已开 \(activePluginCount) 项" : "未开启",
                        foreground: activePluginCount > 0 ? appearance.accent : appearance.secondary,
                        background: activePluginCount > 0 ? appearance.accentSoft : appearance.subtleSurface
                    )
                }
                .multilineTextAlignment(.leading)

                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.secondary.opacity(0.65))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
            .overlay { cardBorder(appearance.edge.opacity(0.55)) }
            .contentShape(RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("story.tavern.plugins.entry")
    }

    // MARK: - WorldBook Tab

    private struct WorldBookGroupSummary: Identifiable, Equatable {
        let name: String
        let entries: [StoryWorldBookRecord]

        var id: String { name }
        var totalCount: Int { entries.count }
        var enabledCount: Int { entries.filter(\.enabled).count }
        var isAllEnabled: Bool { !entries.isEmpty && enabledCount == totalCount }
        var isPartiallyEnabled: Bool { enabledCount > 0 && enabledCount < totalCount }
        var hasAnyEnabled: Bool { enabledCount > 0 }
    }

    private func groupName(for record: StoryWorldBookRecord) -> String? {
        StoryWorldBookGroupSettings.normalizedGroupName(worldBookGroupMap[record.id])
            ?? StoryWorldBookGroupSettings.normalizedGroupName(record.groupName)
    }

    private var worldBookGroups: [WorldBookGroupSummary] {
        var orderedNames: [String] = []
        var grouped: [String: [StoryWorldBookRecord]] = [:]
        for entry in worldBookEntries {
            guard let name = groupName(for: entry) else { continue }
            if grouped[name] == nil {
                orderedNames.append(name)
            }
            grouped[name, default: []].append(entry)
        }
        return orderedNames.compactMap { name in
            guard let entries = grouped[name], !entries.isEmpty else { return nil }
            return WorldBookGroupSummary(name: name, entries: entries)
        }
    }

    private var worldBookContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    addWorldBookButton
                    importWorldBookButton
                }
                VStack(spacing: 8) {
                    addWorldBookButton
                    importWorldBookButton
                }
            }

            if let service = model.service, !worldBookEntries.isEmpty {
                StoryWorldBookExportButton(store: service.store, sessionID: sessionID)
                    .disabled(isImportingWorldBook || togglingWorldBookGroup != nil || isBatchMutatingWorldBook)
            }
            if !worldBookGroups.isEmpty {
                worldBookGroupBar
            }
            if !worldBookEntries.isEmpty {
                worldBookBatchBar
            }

            if worldBookEntries.isEmpty {
                emptyOrStatusCard(
                    title: "暂无世界书条目",
                    detail: "可手动添加常驻/关键词设定，或导入 SillyTavern 世界书 .json 文件。"
                )
            } else {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(worldBookEntries) { entry in
                        worldBookRow(entry)
                    }
                }
            }
        }
    }

    private var worldBookBatchBar: some View {
        let validIDs = Set(worldBookEntries.map(\.id))
        let selected = worldBookEntries.filter { selectedWorldBookIDs.contains($0.id) }
        let allSelected = !validIDs.isEmpty && selected.count == validIDs.count
        let busy = isImportingWorldBook || togglingWorldBookGroup != nil || isBatchMutatingWorldBook || model.service == nil

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    isSelectingWorldBooks.toggle()
                    if !isSelectingWorldBooks { selectedWorldBookIDs.removeAll() }
                } label: {
                    Label(isSelectingWorldBooks ? "完成多选" : "批量管理", systemImage: isSelectingWorldBooks ? "checkmark.circle" : "checklist")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isSelectingWorldBooks ? primaryButtonForeground : appearance.accent)
                        .padding(.horizontal, 11)
                        .frame(minHeight: 34)
                        .background(
                            isSelectingWorldBooks ? appearance.accent : appearance.accentSoft,
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
                .disabled(busy)
                .accessibilityIdentifier("story.tavern.worldbook.batchToggle")

                if isSelectingWorldBooks {
                    Button {
                        if allSelected {
                            selectedWorldBookIDs.removeAll()
                        } else {
                            selectedWorldBookIDs = validIDs
                        }
                    } label: {
                        Text(allSelected ? "取消全选" : "全选 (\(worldBookEntries.count))")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.foreground)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 34)
                            .background(appearance.subtleSurface, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(busy)
                    .accessibilityIdentifier("story.tavern.worldbook.selectAll")

                    Spacer(minLength: 4)

                    Text("已选 \(selected.count) 条")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(appearance.secondary)
                } else {
                    Spacer(minLength: 4)
                    Text("共 \(worldBookEntries.count) 条 · 支持多选或整本删除")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                        .lineLimit(1)
                }
            }

            if isSelectingWorldBooks {
                HStack(spacing: 8) {
                    Button {
                        Task { await setSelectedWorldBooksEnabled(selected, enabled: true) }
                    } label: {
                        Label("批量启用", systemImage: "checkmark.circle")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(AppControlButtonStyle(
                        foreground: appearance.accent,
                        surface: appearance.accentSoft,
                        cornerRadius: 10
                    ))
                    .disabled(busy || selected.isEmpty)

                    Button {
                        Task { await setSelectedWorldBooksEnabled(selected, enabled: false) }
                    } label: {
                        Label("批量停用", systemImage: "pause.circle")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(AppControlButtonStyle(
                        foreground: appearance.foreground,
                        surface: appearance.subtleSurface,
                        cornerRadius: 10
                    ))
                    .disabled(busy || selected.isEmpty)

                    Button(role: .destructive) {
                        pendingWorldBookDeletion = PendingWorldBookDeletion(
                            title: "确认删除已选的 \(selected.count) 条世界书？",
                            buttonTitle: "删除这 \(selected.count) 条",
                            entries: selected
                        )
                    } label: {
                        Label("删除 (\(selected.count))", systemImage: "trash")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 36)
                    }
                    .buttonStyle(AppControlButtonStyle(
                        foreground: appearance.sealAccent,
                        surface: appearance.sealSoft,
                        cornerRadius: 10
                    ))
                    .disabled(busy || selected.isEmpty)
                    .accessibilityIdentifier("story.tavern.worldbook.batchDelete")
                }

                if let activeSession = sessionID {
                    let movableToGlobal = selected.filter { !$0.isIdentityBound && $0.sessionID != nil }
                    let movableToSession = selected.filter { !$0.isIdentityBound && $0.sessionID == nil }
                    HStack(spacing: 8) {
                        Button {
                            Task { await moveSelectedWorldBooksScope(movableToGlobal, targetSessionID: nil) }
                        } label: {
                            Label("移至全局 (\(movableToGlobal.count))", systemImage: "globe")
                                .font(.caption.weight(.medium))
                                .frame(maxWidth: .infinity, minHeight: 34)
                        }
                        .buttonStyle(AppControlButtonStyle(
                            foreground: appearance.foreground,
                            surface: appearance.subtleSurface,
                            cornerRadius: 10
                        ))
                        .disabled(busy || movableToGlobal.isEmpty)

                        Button {
                            Task { await moveSelectedWorldBooksScope(movableToSession, targetSessionID: activeSession) }
                        } label: {
                            Label("移至本局 (\(movableToSession.count))", systemImage: "bookmark")
                                .font(.caption.weight(.medium))
                                .frame(maxWidth: .infinity, minHeight: 34)
                        }
                        .buttonStyle(AppControlButtonStyle(
                            foreground: appearance.foreground,
                            surface: appearance.subtleSurface,
                            cornerRadius: 10
                        ))
                        .disabled(busy || movableToSession.isEmpty)
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay { cardBorder(appearance.edge.opacity(0.55)) }
    }

    private var worldBookGroupBar: some View {
        let isBusy = togglingWorldBookGroup != nil || isImportingWorldBook || isBatchMutatingWorldBook || model.service == nil
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 6) {
                Text("世界书分组")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.secondary)

                Text("轻点启停 · 长按或右侧删整本")
                    .font(.caption2)
                    .foregroundStyle(appearance.secondary.opacity(0.75))
                    .lineLimit(1)

                Spacer(minLength: 8)

                Menu {
                    ForEach(worldBookGroups) { group in
                        Button(role: .destructive) {
                            pendingWorldBookDeletion = PendingWorldBookDeletion(
                                title: "删除整本世界书「\(group.name)」？",
                                buttonTitle: "删除全部 \(group.totalCount) 条",
                                entries: group.entries
                            )
                        } label: {
                            Label("删除「\(group.name)」（\(group.totalCount) 条）", systemImage: "trash")
                        }
                    }
                } label: {
                    Label("删除整本", systemImage: "trash")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(appearance.sealAccent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(appearance.sealSoft, in: Capsule())
                }
                .disabled(isBusy)
                .accessibilityIdentifier("story.tavern.worldbook.deleteGroupMenu")
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(worldBookGroups) { group in
                        worldBookGroupPill(group)
                    }
                }
                .padding(.vertical, 1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay { cardBorder(appearance.edge.opacity(0.55)) }
        .accessibilityIdentifier("story.tavern.worldbook.groupBar")
    }

    private func worldBookGroupPill(_ group: WorldBookGroupSummary) -> some View {
        let isBusy = togglingWorldBookGroup == group.name
        let isDisabled = togglingWorldBookGroup != nil || isImportingWorldBook || model.service == nil
        let pillForeground: Color = {
            if group.isAllEnabled { return appearance.accent }
            if group.isPartiallyEnabled { return appearance.foreground }
            return appearance.secondary
        }()
        let pillBackground: Color = {
            if group.isAllEnabled { return appearance.accentSoft }
            if group.isPartiallyEnabled { return appearance.accentSoft.opacity(0.45) }
            return appearance.subtleSurface.opacity(0.6)
        }()
        let pillBorder: Color = {
            if group.hasAnyEnabled { return appearance.accent.opacity(0.32) }
            return appearance.edge.opacity(0.65)
        }()
        let iconName: String = {
            if group.isAllEnabled { return "checkmark.circle.fill" }
            if group.isPartiallyEnabled { return "circle.lefthalf.filled" }
            return "circle"
        }()

        return Button {
            toggleWorldBookGroup(group)
        } label: {
            HStack(spacing: 5) {
                if isBusy {
                    ProgressView()
                        .tint(appearance.accent)
                        .scaleEffect(0.72)
                        .frame(width: 12, height: 12)
                } else {
                    Image(systemName: StorySafeSymbol.resolved(iconName, fallback: "circle"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(group.hasAnyEnabled ? appearance.accent : appearance.secondary.opacity(0.75))
                }

                Text(group.name)
                    .font(.caption.weight(group.hasAnyEnabled ? .semibold : .medium))
                    .foregroundStyle(pillForeground)
                    .lineLimit(1)

                Text("\(group.enabledCount)/\(group.totalCount)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(group.hasAnyEnabled ? appearance.accent : appearance.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(
                        group.hasAnyEnabled
                            ? appearance.accent.opacity(0.14)
                            : appearance.subtleSurface,
                        in: Capsule()
                    )
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .frame(minHeight: 34)
            .background(pillBackground, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(pillBorder, lineWidth: 0.6)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled && !isBusy ? 0.55 : 1.0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: group.enabledCount)
        .contextMenu {
            Button {
                if !group.isAllEnabled { toggleWorldBookGroup(group) }
            } label: {
                Label("开启整本（\(group.totalCount) 条）", systemImage: "checkmark.circle")
            }
            .disabled(group.isAllEnabled)
            Button {
                if group.hasAnyEnabled { toggleWorldBookGroup(group) }
            } label: {
                Label("停用整本（\(group.totalCount) 条）", systemImage: "pause.circle")
            }
            .disabled(!group.hasAnyEnabled)
            Button {
                exportingWorldBookGroup = group.name
            } label: {
                Label("导出此本世界书", systemImage: "square.and.arrow.up")
            }
            .disabled(model.service == nil)
            Button(role: .destructive) {
                pendingWorldBookDeletion = PendingWorldBookDeletion(
                    title: "删除整本世界书「\(group.name)」？",
                    buttonTitle: "删除全部 \(group.totalCount) 条",
                    entries: group.entries
                )
            } label: {
                Label("删除整本世界书（\(group.totalCount) 条）", systemImage: "trash")
            }
        }
        .accessibilityIdentifier("story.tavern.worldbook.group.\(group.name)")
        .accessibilityLabel("世界书分组 \(group.name)，已启用 \(group.enabledCount) 共 \(group.totalCount) 条")
        .accessibilityHint(group.isAllEnabled ? "轻点停用该组全部条目" : "轻点开启该组全部条目")
    }

    private var addWorldBookButton: some View {
        Button {
            feedbackMessage = nil
            errorMessage = nil
            isPresentingWorldBookEditor = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "plus")
                    .font(.footnote.weight(.bold))
                Text("添加世界书条目")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 42)
        }
        .buttonStyle(AppControlButtonStyle(
            foreground: primaryButtonForeground,
            surface: appearance.accent,
            cornerRadius: 12
        ))
        .disabled(isImportingWorldBook || togglingWorldBookGroup != nil)
        .accessibilityIdentifier("story.tavern.worldbook.add")
    }

    private var importWorldBookButton: some View {
        Button {
            feedbackMessage = nil
            errorMessage = nil
            pickerHandoff.present(kind: .worldBookJSON, allowedExtensions: ["json"]) { _, outcome in
                handleWorldBookPickerOutcome(outcome)
            }
        } label: {
            HStack(spacing: 6) {
                if isImportingWorldBook {
                    ProgressView()
                        .tint(appearance.accent)
                        .scaleEffect(0.8)
                } else {
                    Image(systemName: "square.and.arrow.down")
                        .font(.footnote.weight(.semibold))
                }
                Text(isImportingWorldBook ? "正在导入…" : "导入世界书 (.json)")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 42)
        }
        .buttonStyle(AppControlButtonStyle(
            foreground: appearance.accent,
            surface: appearance.accentSoft,
            border: appearance.accent.opacity(0.28),
            cornerRadius: 12
        ))
        .disabled(isImportingWorldBook || togglingWorldBookGroup != nil || model.service == nil || pickerHandoff.isPresenting)
        .accessibilityIdentifier("story.tavern.worldbook.importJson")
    }

    private func worldBookRow(_ entry: StoryWorldBookRecord) -> some View {
        let isSelected = selectedWorldBookIDs.contains(entry.id)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 6) {
                if isSelectingWorldBooks {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(isSelected ? appearance.accent : appearance.secondary)
                        .accessibilityHidden(true)
                }
                if entry.constant {
                    badge("常驻", foreground: appearance.accent, background: appearance.accentSoft)
                        .fixedSize()
                } else {
                    badge("关键词", foreground: appearance.sealAccent, background: appearance.sealSoft)
                        .fixedSize()
                }

                badge(positionLabel(entry.position), foreground: appearance.secondary, background: appearance.subtleSurface)
                    .fixedSize()

                if let group = groupName(for: entry) {
                    badge(group, foreground: appearance.foreground.opacity(0.82), background: appearance.subtleSurface)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 8)

                Toggle("", isOn: Binding(
                    get: { entry.enabled },
                    set: { newValue in
                        var updated = entry
                        updated.enabled = newValue
                        Task { await toggleWorldBook(updated) }
                    }
                ))
                .labelsHidden()
                .tint(appearance.accent)
                .fixedSize()
                .disabled(togglingWorldBookGroup != nil)
                .accessibilityLabel("启停世界书条目")
            }

            if !entry.keywords.isEmpty {
                Text(entry.keywords.joined(separator: " · "))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(appearance.foreground)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Text(verbatim: StoryLongTextDisclosure.excerpt(entry.content))
                .font(.footnote)
                .foregroundStyle(entry.enabled ? appearance.foreground.opacity(0.9) : appearance.secondary)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)

            hairlineDivider

            HStack(alignment: .center) {
                Text("优先级 \(entry.priority)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(appearance.secondary)

                Spacer(minLength: 8)

                Button {
                    editingWorldBook = entry
                } label: {
                    Label("编辑", systemImage: "pencil")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(appearance.accent)
                        .frame(minHeight: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.trailing, 8)

                Button(role: .destructive) {
                    Task { await deleteWorldBook(id: entry.id) }
                } label: {
                    Label("删除", systemImage: "trash")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(appearance.sealAccent)
                        .frame(minHeight: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay {
            cardBorder(
                isSelectingWorldBooks && isSelected
                    ? appearance.accent.opacity(0.85)
                    : appearance.edge.opacity(entry.enabled ? 0.55 : 0.3)
            )
        }
        .opacity(entry.enabled || isSelectingWorldBooks ? 1.0 : 0.68)
        .contentShape(RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .onTapGesture {
            guard isSelectingWorldBooks else { return }
            if isSelected {
                selectedWorldBookIDs.remove(entry.id)
            } else {
                selectedWorldBookIDs.insert(entry.id)
            }
            StoryHaptics.selection()
        }
    }

    // MARK: - Regex Tab

    private var regexContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Button {
                    feedbackMessage = nil
                    errorMessage = nil
                    isPresentingRegexEditor = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus")
                            .font(.footnote.weight(.bold))
                        Text("添加正则规则")
                            .font(.subheadline.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 42)
                }
                .buttonStyle(AppControlButtonStyle(
                    foreground: primaryButtonForeground,
                    surface: appearance.accent,
                    cornerRadius: 12
                ))
                .accessibilityIdentifier("story.tavern.regex.add")

                Button {
                    feedbackMessage = nil
                    errorMessage = nil
                    pickerHandoff.present(kind: .pluginRuleJSON, allowedExtensions: ["json"]) { _, outcome in
                        handleRegexJSONPickerOutcome(outcome)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "square.and.arrow.down")
                            .font(.footnote.weight(.semibold))
                        Text("导入酒馆正则")
                            .font(.subheadline.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity, minHeight: 42)
                }
                .buttonStyle(AppControlButtonStyle(
                    foreground: appearance.foreground,
                    surface: appearance.surface,
                    border: appearance.edge.opacity(0.75),
                    cornerRadius: 12
                ))
                .accessibilityIdentifier("story.tavern.regex.import")
            }

            if regexRules.isEmpty {
                emptyOrStatusCard(
                    title: "暂无正则规则",
                    detail: "支持全局与本局正则，也可直接导入 SillyTavern 正则 .json，用于清洗历史提示词或改写展示文本。"
                )
            } else {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(regexRules) { rule in
                        regexRow(rule)
                    }
                }
            }

            StoryRegexAndMacroDebuggerCard(
                appearance: appearance,
                rules: regexRules,
                sessionTitle: sessionTitle
            )
        }
    }

    private func regexRow(_ rule: StoryRegexRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Text(rule.name.isEmpty ? "未命名规则" : rule.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                    .lineLimit(1)

                badge(
                    rule.sessionID == nil ? "全局" : "本局",
                    foreground: rule.sessionID == nil ? appearance.accent : appearance.secondary,
                    background: rule.sessionID == nil ? appearance.accentSoft : appearance.subtleSurface
                )

                badge(
                    stageLabel(rule.stage),
                    foreground: rule.stage == .display ? appearance.accent : appearance.sealAccent,
                    background: rule.stage == .display ? appearance.accentSoft : appearance.sealSoft
                )

                Spacer(minLength: 8)

                Toggle("", isOn: Binding(
                    get: { rule.enabled },
                    set: { newValue in
                        var updated = rule
                        updated.enabled = newValue
                        Task { await toggleRegex(updated) }
                    }
                ))
                .labelsHidden()
                .tint(appearance.accent)
                .accessibilityLabel("启停正则规则 \(rule.name)")
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(rule.pattern)
                    .font(.caption.monospaced())
                    .foregroundStyle(appearance.foreground)
                    .fixedSize(horizontal: false, vertical: true)

                Text("→ \(rule.replacement.isEmpty ? "清空" : rule.replacement)")
                    .font(.caption.monospaced())
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            hairlineDivider

            HStack(alignment: .center) {
                Text("优先级 \(rule.priority)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(appearance.secondary)

                Spacer(minLength: 8)

                Button {
                    feedbackMessage = nil
                    errorMessage = nil
                    editingRegex = rule
                } label: {
                    Label("编辑", systemImage: "pencil")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(appearance.accent)
                        .frame(minHeight: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button(role: .destructive) {
                    Task { await deleteRegex(id: rule.id) }
                } label: {
                    Label("删除", systemImage: "trash")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(appearance.sealAccent)
                        .frame(minHeight: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay { cardBorder(appearance.edge.opacity(rule.enabled ? 0.55 : 0.3)) }
        .opacity(rule.enabled ? 1.0 : 0.68)
    }

    // MARK: - Quick Actions Tab

    private var quickActionsContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    addQuickActionButton
                    importQuickRepliesButton
                }
                VStack(spacing: 8) {
                    addQuickActionButton
                    importQuickRepliesButton
                }
            }

            if quickActions.contains(where: { $0.quickReply != nil }) {
                Button { exportQuickReplies = true } label: {
                    Label("导出快捷回复集合", systemImage: "square.and.arrow.up")
                }.accessibilityIdentifier("story.tavern.quickActions.export")
            }
            StoryQuickReplySetsView(appearance: appearance, library: quickActions, sessionID: sessionID,
                                    store: model.service?.store)

            if quickActions.isEmpty {
                emptyOrStatusCard(
                    title: "暂无快捷动作",
                    detail: "配置常用行动草稿或分支变量预设，或导入 SillyTavern Quick Replies .json 文件，在剧场输入栏上方一键填入（绝不自动发送）。"
                )
            } else {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(quickActions) { action in
                        quickActionRow(action)
                    }
                }
            }
        }
    }

    private var addQuickActionButton: some View {
        Button {
            feedbackMessage = nil
            errorMessage = nil
            isPresentingQuickActionEditor = true
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "plus")
                    .font(.footnote.weight(.bold))
                Text("添加快捷动作")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 42)
        }
        .buttonStyle(AppControlButtonStyle(
            foreground: primaryButtonForeground,
            surface: appearance.accent,
            cornerRadius: 12
        ))
        .accessibilityIdentifier("story.tavern.quickActions.add")
    }

    private var importQuickRepliesButton: some View {
        Button {
            feedbackMessage = nil
            errorMessage = nil
            pickerHandoff.present(kind: .quickRepliesJSON, allowedExtensions: ["json"]) { _, outcome in
                handleQuickRepliesPickerOutcome(outcome)
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "square.and.arrow.down")
                    .font(.footnote.weight(.semibold))
                Text("导入 Quick Replies (.json)")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.88)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 42)
        }
        .buttonStyle(AppControlButtonStyle(
            foreground: appearance.accent,
            surface: appearance.accentSoft,
            border: appearance.accent.opacity(0.28),
            cornerRadius: 12
        ))
        .disabled(pickerHandoff.isPresenting)
        .accessibilityIdentifier("story.tavern.quickActions.importJson")
    }

    private func quickActionRow(_ action: StoryQuickAction) -> some View {
        let draftText = action.draftText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 6) {
                Text(action.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                    .lineLimit(1)

                if !draftText.isEmpty {
                    badge("填草稿", foreground: appearance.accent, background: appearance.accentSoft)
                }
                if !action.variableUpdates.isEmpty {
                    badge("\(action.variableUpdates.count) 变量", foreground: appearance.sealAccent, background: appearance.sealSoft)
                }

                Spacer(minLength: 8)
            }

            if !draftText.isEmpty {
                Text(draftText)
                    .font(.footnote)
                    .foregroundStyle(appearance.foreground.opacity(0.9))
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if !action.variableUpdates.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(action.variableUpdates.keys.sorted(), id: \.self) { key in
                        HStack(spacing: 6) {
                            Text(key)
                                .font(.caption.monospaced().weight(.medium))
                                .foregroundStyle(appearance.secondary)
                            Text("=")
                                .font(.caption.monospaced())
                                .foregroundStyle(appearance.secondary.opacity(0.7))
                            Text(action.variableUpdates[key] ?? "")
                                .font(.caption.monospaced())
                                .foregroundStyle(appearance.foreground)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(appearance.subtleSurface.opacity(0.5), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            if let source = action.quickReply {
                DisclosureGroup(source.setName.isEmpty ? "原始动作与触发条件" : "来自 \(source.setName)") {
                    VStack(alignment: .leading, spacing: 8) {
                        StorySelectablePassage(title: "原始快捷动作", text: source.message, monospaced: true)
                        Toggle("在输入框上方显示", isOn: Binding(
                            get: { action.isVisible },
                            set: { changeQuickReply(action.id, visible: $0) }
                        ))
                        if !source.events.isEmpty || source.automationID != nil || source.beforeGeneration {
                            Toggle("触发时弹出执行预览", isOn: Binding(
                                get: { action.offersEventPreviews == true },
                                set: { changeQuickReply(action.id, events: $0) }
                            ))
                            let list = source.events.filter { $0 != .beforeGeneration }.map(\.title)
                            if !list.isEmpty {
                                Text(list.joined(separator: "、")).foregroundStyle(appearance.secondary).font(.caption)
                            }
                            if source.beforeGeneration { Text("生成前 · 随本轮发送预览") }
                            if let id = source.automationID { Text("世界书激活 · " + id).textSelection(.enabled) }
                        }
                        Toggle(action.offersEventPreviews == true ? "仅改本局变量时直接执行" : "被其他按钮调用时允许自动修改本局变量",
                               isOn: Binding(
                            get: { action.autoApplyLocalVariables == true },
                            set: { changeQuickReply(action.id, local: $0) }
                        ))
                        if action.autoApplyLocalVariables == true {
                            Text("一组调用中的所有动作都允许时才会自动改变量。涉及全局、消息或输入改写时仍会预览。")
                                .font(.caption).foregroundStyle(appearance.secondary)
                        }
                    }.font(.footnote)
                }
            }
            hairlineDivider

            HStack(alignment: .center) {
                Text("可先查看执行结果，输入框、变量和消息按你的选择更新。")
                    .font(.caption2)
                    .foregroundStyle(appearance.secondary)

                Spacer(minLength: 8)

                Button(role: .destructive) {
                    deleteQuickAction(id: action.id)
                } label: {
                    Label("删除", systemImage: "trash")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(appearance.sealAccent)
                        .frame(minHeight: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("删除快捷动作 \(action.title)")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay { cardBorder(appearance.edge.opacity(0.55)) }
    }

    // MARK: - Shared Components

    private var hairlineDivider: some View {
        Rectangle()
            .fill(appearance.edge.opacity(0.4))
            .frame(height: 0.5)
    }

    private func badge(_ text: String, foreground: Color, background: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold).monospacedDigit())
            .foregroundStyle(foreground)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(background, in: Capsule())
    }

    private func statusBanner(isError: Bool, message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(isError ? appearance.sealAccent : appearance.accent)
            Text(message)
                .font(.footnote)
                .foregroundStyle(appearance.foreground)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(isError ? appearance.sealSoft : appearance.accentSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder((isError ? appearance.sealAccent : appearance.accent).opacity(0.35), lineWidth: 0.5)
        }
    }

    private var loadingCard: some View {
        HStack(spacing: 10) {
            ProgressView()
                .tint(appearance.accent)
            Text("正在读取配置…")
                .font(.footnote)
                .foregroundStyle(appearance.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay { cardBorder(appearance.edge.opacity(0.5)) }
    }

    private func emptyOrStatusCard(title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(appearance.foreground)
            Text(detail)
                .font(.caption)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay { cardBorder(appearance.edge.opacity(0.5)) }
    }

    private func cardBorder(_ color: Color) -> some View {
        RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
            .strokeBorder(color, lineWidth: 0.5)
    }

    private func positionLabel(_ position: StoryWorldBook.Position) -> String {
        switch position {
        case .beforePreset: return "预设前"
        case .afterPreset: return "预设后"
        case .beforeHistory: return "历史前"
        case .afterHistory: return "历史后"
        }
    }

    private func stageLabel(_ stage: StoryRegexPipeline.Stage) -> String {
        switch stage {
        case .source: return "永久源码改写"
        case .promptHistory: return "历史提示词"
        case .display: return "仅展示"
        }
    }

    // MARK: - Persistence Actions

    private func triggerReload() {
        guard let service = model.service else { return }
        loadTask?.cancel()
        isLoading = true
        errorMessage = nil

        loadTask = Task { @MainActor in
            defer { isLoading = false }
            do {
                let entries = try await service.storyWorldBookEntries(sessionID: sessionID)
                let rules = try await service.storyRegexRules(sessionID: sessionID)
                guard !Task.isCancelled else { return }
                worldBookEntries = entries
                regexRules = rules
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = "读取酒馆配置失败：\(error.localizedDescription)"
            }
        }
    }

    private func saveWorldBook(_ record: StoryWorldBookRecord, groupName: String?) async throws {
        guard let service = model.service else { return }
        try await service.saveStoryWorldBookEntry(record)
        worldBookGroupMap = StoryWorldBookGroupSettings.loadMap()
        worldBookGroupMap[record.id] = StoryWorldBookGroupSettings.normalizedGroupName(groupName)
        StoryWorldBookGroupSettings.saveMap(worldBookGroupMap)
        worldBookEntries = try await service.storyWorldBookEntries(sessionID: sessionID)
        feedbackMessage = "已保存世界书条目。"
        errorMessage = nil
    }

    private func toggleWorldBook(_ record: StoryWorldBookRecord) async {
        guard let service = model.service else { return }
        do {
            try await service.saveStoryWorldBookEntry(record)
            worldBookEntries = try await service.storyWorldBookEntries(sessionID: sessionID)
            NotificationCenter.default.post(name: .storyTavernSettingsDidChange, object: nil)
            errorMessage = nil
        } catch {
            errorMessage = "更新条目状态失败：\(error.localizedDescription)"
        }
    }

    private func toggleWorldBookGroup(_ group: WorldBookGroupSummary) {
        guard let service = model.service else {
            feedbackMessage = nil
            errorMessage = "本地存储尚未就绪，请稍后再试。"
            return
        }
        guard togglingWorldBookGroup == nil else { return }

        let targetEnabled = !group.isAllEnabled
        let targetEntries = group.entries
        let targetGroupName = group.name
        let targetSessionID = sessionID

        groupToggleTask?.cancel()
        togglingWorldBookGroup = targetGroupName
        feedbackMessage = nil
        errorMessage = nil

        groupToggleTask = Task { @MainActor in
            defer {
                togglingWorldBookGroup = nil
                groupToggleTask = nil
            }
            do {
                let ids = targetEntries.filter { $0.enabled != targetEnabled }.map(\.id)
                if !ids.isEmpty {
                    _ = try await service.setStoryWorldBookEntriesEnabled(ids: ids, enabled: targetEnabled)
                }
                let refreshed = try await service.storyWorldBookEntries(sessionID: targetSessionID)
                guard !Task.isCancelled else { return }
                worldBookEntries = refreshed
                errorMessage = nil
                feedbackMessage = targetEnabled
                    ? "已开启分组「\(targetGroupName)」全部 \(targetEntries.count) 条条目。"
                    : "已停用分组「\(targetGroupName)」全部 \(targetEntries.count) 条条目。"
                StoryHaptics.selection()
            } catch is CancellationError {
                return
            } catch {
                if let refreshed = try? await service.storyWorldBookEntries(sessionID: targetSessionID) {
                    worldBookEntries = refreshed
                }
                feedbackMessage = nil
                errorMessage = "更新分组「\(targetGroupName)」状态失败：\(error.localizedDescription)"
            }
        }
    }

    private func setSelectedWorldBooksEnabled(_ targets: [StoryWorldBookRecord], enabled: Bool) async {
        guard let service = model.service, !targets.isEmpty, !isBatchMutatingWorldBook else { return }
        isBatchMutatingWorldBook = true
        defer { isBatchMutatingWorldBook = false }
        do {
            let ids = targets.map(\.id)
            _ = try await service.setStoryWorldBookEntriesEnabled(ids: ids, enabled: enabled)
            worldBookEntries = try await service.storyWorldBookEntries(sessionID: sessionID)
            feedbackMessage = enabled ? "已批量启用 \(ids.count) 条世界书条目。" : "已批量停用 \(ids.count) 条世界书条目。"
            errorMessage = nil
            StoryHaptics.selection()
        } catch {
            errorMessage = "批量更新世界书失败：\(error.localizedDescription)"
        }
    }

    private func moveSelectedWorldBooksScope(_ targets: [StoryWorldBookRecord], targetSessionID: UUID?) async {
        guard let service = model.service, !targets.isEmpty, !isBatchMutatingWorldBook else { return }
        isBatchMutatingWorldBook = true
        defer { isBatchMutatingWorldBook = false }
        do {
            let ids = targets.map(\.id)
            let moved = try await service.moveStoryWorldBookEntriesScope(ids: ids, sessionID: targetSessionID)
            selectedWorldBookIDs.subtract(ids)
            worldBookEntries = try await service.storyWorldBookEntries(sessionID: sessionID)
            feedbackMessage = targetSessionID == nil
                ? "已将 \(moved) 条世界书移至全局。"
                : "已将 \(moved) 条世界书移至本局。"
            errorMessage = nil
            StoryHaptics.selection()
        } catch {
            errorMessage = "批量调整世界书归属失败：\(error.localizedDescription)"
        }
    }

    private func deleteWorldBookEntries(_ targets: [StoryWorldBookRecord], description: String) async {
        guard let service = model.service, !targets.isEmpty, !isBatchMutatingWorldBook else { return }
        isBatchMutatingWorldBook = true
        defer { isBatchMutatingWorldBook = false }
        let ids = targets.map(\.id)
        do {
            let removed = try await service.deleteStoryWorldBookEntries(ids: ids)
            StoryWorldBookGroupSettings.removeEntries(ids: ids)
            for id in ids {
                worldBookGroupMap.removeValue(forKey: id)
                selectedWorldBookIDs.remove(id)
            }
            worldBookEntries = try await service.storyWorldBookEntries(sessionID: sessionID)
            if worldBookEntries.isEmpty { isSelectingWorldBooks = false }
            feedbackMessage = "已删除 \(removed) 条世界书条目。"
            errorMessage = nil
            StoryHaptics.selection()
        } catch {
            errorMessage = "批量删除失败：\(error.localizedDescription)"
        }
    }

    private func deleteWorldBook(id: String) async {
        guard let service = model.service else { return }
        do {
            try await service.deleteStoryWorldBookEntry(id: id)
            if worldBookGroupMap.removeValue(forKey: id) != nil {
                StoryWorldBookGroupSettings.saveMap(worldBookGroupMap)
            }
            selectedWorldBookIDs.remove(id)
            worldBookEntries = try await service.storyWorldBookEntries(sessionID: sessionID)
            feedbackMessage = "已删除世界书条目。"
            errorMessage = nil
        } catch {
            errorMessage = "删除条目失败：\(error.localizedDescription)"
        }
    }

    private func saveRegex(_ record: StoryRegexRecord) async throws {
        guard let service = model.service else { return }
        try await service.saveStoryRegexRule(record)
        regexRules = try await service.storyRegexRules(sessionID: sessionID)
        NotificationCenter.default.post(name: .storyTavernSettingsDidChange, object: nil)
        feedbackMessage = "已保存正则规则。"
        errorMessage = nil
    }

    private func handleRegexJSONPickerOutcome(_ outcome: StoryDocumentFilePicker.Outcome) {
        switch outcome {
        case .cancelled:
            return
        case .unsupported:
            feedbackMessage = nil
            errorMessage = "请选择 .json 格式的酒馆正则文件。"
        case .unavailable:
            feedbackMessage = nil
            errorMessage = "未能取得可读取的正则文件，请先在“文件”中下载到本地后重试。"
        case .selected(let url):
            guard let service = model.service else {
                feedbackMessage = nil
                errorMessage = "本地存储尚未就绪，请稍后再试。"
                return
            }
            Task { @MainActor in
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                do {
                    let data = try Data(contentsOf: url)
                    let imported = try StoryTavernRegexBridge.importSillyTavernRegexJSON(data, sessionID: nil)
                    for record in imported {
                        try await service.saveStoryRegexRule(record)
                    }
                    regexRules = try await service.storyRegexRules(sessionID: sessionID)
                    NotificationCenter.default.post(name: .storyTavernSettingsDidChange, object: nil)
                    feedbackMessage = "已导入 \(imported.count) 条全局正则规则。"
                    errorMessage = nil
                    StoryHaptics.success()
                } catch {
                    feedbackMessage = nil
                    errorMessage = "导入酒馆正则失败：请确认文件是标准 SillyTavern 正则 JSON。"
                }
            }
        }
    }

    private func toggleRegex(_ record: StoryRegexRecord) async {
        guard let service = model.service else { return }
        do {
            try await service.saveStoryRegexRule(record)
            regexRules = try await service.storyRegexRules(sessionID: sessionID)
            NotificationCenter.default.post(name: .storyTavernSettingsDidChange, object: nil)
            errorMessage = nil
        } catch {
            errorMessage = "更新正则状态失败：\(error.localizedDescription)"
        }
    }

    private func deleteRegex(id: String) async {
        guard let service = model.service else { return }
        do {
            try await service.deleteStoryRegexRule(id: id)
            regexRules = try await service.storyRegexRules(sessionID: sessionID)
            NotificationCenter.default.post(name: .storyTavernSettingsDidChange, object: nil)
            feedbackMessage = "已删除正则规则。"
            errorMessage = nil
        } catch {
            errorMessage = "删除正则失败：\(error.localizedDescription)"
        }
    }

    private func handleWorldBookPickerOutcome(_ outcome: StoryDocumentFilePicker.Outcome) {
        switch outcome {
        case .cancelled:
            return
        case .unsupported:
            feedbackMessage = nil
            errorMessage = "请选择 .json 格式的世界书文件。"
        case .unavailable:
            feedbackMessage = nil
            errorMessage = "未能取得可读取的世界书文件，请先在“文件”中下载到本地后重试。"
        case .selected(let url):
            guard let service = model.service else {
                feedbackMessage = nil
                errorMessage = "本地存储尚未就绪，请稍后再试。"
                return
            }

            let data: Data
            do {
                data = try StoryDocumentFilePicker.readData(from: url)
            } catch {
                feedbackMessage = nil
                errorMessage = "读取世界书文件失败：\(error.localizedDescription)"
                return
            }

            let importedEntries: [StoryWorldBookEntry]
            do {
                importedEntries = try StoryTavernCardParser.parseStandaloneWorldBook(data: data)
            } catch is DecodingError {
                feedbackMessage = nil
                errorMessage = "世界书 JSON 格式不符，请确认文件包含有效的 entries 字段。"
                return
            } catch {
                feedbackMessage = nil
                errorMessage = "请选独立世界书 JSON。角色卡内的世界书请随角色卡开局导入。"
                return
            }

            guard !importedEntries.isEmpty else {
                feedbackMessage = nil
                errorMessage = "未在文件中找到可导入的有效世界书条目。"
                return
            }

            let targetSessionID = sessionID
            if importedEntries.contains(where: { $0.triggers.wasIdentityBound == true }) {
                privateWorldBookImport = .init(entries: importedEntries, sessionID: targetSessionID)
                return
            }
            let fallbackGroupName = StoryWorldBookGroupSettings.normalizedGroupName(
                url.deletingPathExtension().lastPathComponent
            )
            worldBookImportTask?.cancel()
            isImportingWorldBook = true
            feedbackMessage = nil
            errorMessage = nil

            worldBookImportTask = Task { @MainActor in
                defer {
                    isImportingWorldBook = false
                    worldBookImportTask = nil
                }
                var savedCount = 0
                var importedGroups: [String: String] = [:]
                do {
                    for entry in importedEntries {
                        try Task.checkCancellation()
                        var record = StoryWorldBookRecord(entry: entry, sessionID: targetSessionID)
                        // A portable, explicitly ungrouped row should not acquire the filename.
                        if entry.groupName == nil && !entry.hasPortableGroup { record.groupName = fallbackGroupName }
                        else { record.groupName = StoryWorldBookGroupSettings.normalizedGroupName(entry.groupName) }
                        try await service.saveStoryWorldBookEntry(record)
                        if let resolvedGroup = record.groupName {
                            importedGroups[record.id] = resolvedGroup
                        }
                        savedCount += 1
                    }
                    if !importedGroups.isEmpty {
                        for (recordID, group) in importedGroups {
                            worldBookGroupMap[recordID] = group
                        }
                        StoryWorldBookGroupSettings.saveMap(worldBookGroupMap)
                    }
                    let refreshed = try await service.storyWorldBookEntries(sessionID: targetSessionID)
                    guard !Task.isCancelled else { return }
                    worldBookEntries = refreshed
                    errorMessage = nil
                    let uniqueGroups = Set(importedGroups.values)
                    if uniqueGroups.count == 1, let group = uniqueGroups.first {
                        feedbackMessage = "已成功导入 \(savedCount) 条世界书条目（分组「\(group)」）。"
                    } else {
                        feedbackMessage = "已成功导入 \(savedCount) 条世界书条目。"
                    }
                    StoryHaptics.success()
                } catch is CancellationError {
                    return
                } catch {
                    if !importedGroups.isEmpty {
                        for (recordID, group) in importedGroups {
                            worldBookGroupMap[recordID] = group
                        }
                        StoryWorldBookGroupSettings.saveMap(worldBookGroupMap)
                    }
                    if savedCount > 0,
                       let refreshed = try? await service.storyWorldBookEntries(sessionID: targetSessionID) {
                        worldBookEntries = refreshed
                    }
                    feedbackMessage = nil
                    if savedCount > 0 {
                        errorMessage = "已导入 \(savedCount) 条，其余条目保存失败：\(error.localizedDescription)"
                    } else {
                        errorMessage = "保存世界书条目失败：\(error.localizedDescription)"
                    }
                }
            }
        }
    }

    private func handleQuickRepliesPickerOutcome(_ outcome: StoryDocumentFilePicker.Outcome) {
        switch outcome {
        case .cancelled:
            return
        case .unsupported:
            feedbackMessage = nil
            errorMessage = "请选择 .json 格式的 Quick Replies 文件。"
        case .unavailable:
            feedbackMessage = nil
            errorMessage = "未能取得可读取的 Quick Replies 文件，请先在“文件”中下载到本地后重试。"
        case .selected(let url):
            let data: Data
            do {
                data = try StoryDocumentFilePicker.readData(from: url)
            } catch {
                feedbackMessage = nil
                errorMessage = "读取 Quick Replies 文件失败：\(error.localizedDescription)"
                return
            }

            let importedActions: [StoryQuickAction]
            do {
                importedActions = try StoryQuickAction.importSillyTavernQuickRepliesJSON(data)
            } catch is DecodingError {
                feedbackMessage = nil
                errorMessage = "Quick Replies JSON 格式不符，请确认文件包含有效的 qrList 字段。"
                return
            } catch {
                feedbackMessage = nil
                errorMessage = "解析 Quick Replies JSON 失败：\(error.localizedDescription)"
                return
            }

            guard !importedActions.isEmpty else {
                feedbackMessage = nil
                errorMessage = "未在文件中找到快捷回复按钮。"
                return
            }

            let installed = StoryQuickActionSettings.loadAll()
            let merged = StoryQuickAction.mergingQuickReplies(importedActions, into: installed)
            let addedCount = merged.count - installed.count
            let skippedCount = importedActions.count - addedCount
            if addedCount == 0 {
                quickActions = merged
                errorMessage = nil
                feedbackMessage = "所选文件中的 \(importedActions.count) 条快捷动作均已存在，未重复导入。"
                return
            }

            quickActions = merged
            StoryQuickActionSettings.saveAll(merged)
            errorMessage = nil
            if skippedCount > 0 {
                feedbackMessage = "已成功导入 \(addedCount) 条快捷动作（跳过 \(skippedCount) 条重复项）。"
            } else {
                feedbackMessage = "已成功导入 \(addedCount) 条快捷动作。"
            }
            StoryHaptics.success()
        }
    }

    private func changeQuickReply(_ id: UUID, visible: Bool? = nil, events: Bool? = nil, local: Bool? = nil) {
        guard let index = quickActions.firstIndex(where: { $0.id == id }) else { return }
        if let visible { quickActions[index].showInComposer = visible }
        if let events {
            quickActions[index].offersEventPreviews = events
            if !events { quickActions[index].autoApplyLocalVariables = false }
        }
        if let local { quickActions[index].autoApplyLocalVariables = local }
        StoryQuickActionSettings.saveAll(quickActions)
    }

    private func addQuickAction(_ action: StoryQuickAction) {
        quickActions.append(action)
        StoryQuickActionSettings.saveAll(quickActions)
        errorMessage = nil
        feedbackMessage = "已添加快捷动作「\(action.title)」。"
        StoryHaptics.success()
    }

    private func deleteQuickAction(id: UUID) {
        quickActions.removeAll { $0.id == id }
        StoryQuickActionSettings.saveAll(quickActions)
        errorMessage = nil
        feedbackMessage = "已删除快捷动作。"
    }
}

// MARK: - Plugin List (Level 2)

struct StoryNewPluginChoice: View {
    @Binding var enableNew: Bool
    @AppStorage(StoryPluginBridgeSettings.allowExternalNetworkKey) private var external = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("安装时启用新插件", isOn: $enableNew)
                .font(.subheadline.weight(.medium))
                .frame(minHeight: 44)
                .accessibilityIdentifier("story.tavern.plugins.enableNew")
            Text(enableNew ? StoryDeclarativePluginSettings.scriptNotice(external: external) : "新增插件只保存，以后可在列表中启用。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Second-level plugin directory pushed from `StoryTavernWorkshopView`.
/// Structured so additional native plugins can be mounted with dedicated settings views.
@MainActor
struct StoryPluginListView: View {
    let service: LibraryService?
    let appearance: LibraryAppearance
    var sessionID: UUID? = nil
    var workshopOffer: StoryPluginWorkshopOffer? = nil
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @AppStorage(StoryDeclarativePluginSettings.enableNewKey) private var enableNew = true
    @AppStorage(StoryTavernToolModeSettings.enabledKey) private var toolModeEnabled = true
    private enum FeedbackTone {
        case success
        case notice
        case error
    }

    @State private var importedPlugins: [StoryDeclarativePluginSpec] = []
    @State private var reviewedInstallations: [String: UUID] = [:]
    @State private var pluginSuiteMap: [String: String] = [:]
    @State private var pluginMetadataMap: [String: StoryDeclarativePluginSettings.PluginImportMetadata] = [:]
    @State private var pluginLoadTask: Task<Void, Never>?
    private struct ScriptImport: Identifiable {
        let id = UUID()
        let url: URL
        let enableNew: Bool
        let installations: [String: UUID]
    }
    @State private var scriptImport: ScriptImport?

    private enum PluginListRoute: Hashable {
        case xiaoBaiXSettings
    }
    @StateObject private var pluginLogCenter = StoryPluginExecutionLogCenter.shared
    @StateObject private var pickerHandoff = StoryDocumentPickerHandoff()
    @State private var isPresentingRemoteInstallSheet = false
    @State private var localPackage: StoryTavernPackageFile?
    @State private var localLibrary: StoryTavernPackageFile?
    @State private var localPluginJSON: StoryTavernPackageFile?
    @State private var rollbackIDs = Set<String>()
    @State private var rollbackPlugin: StoryDeclarativePluginSpec?
    @State private var deletingPlugin: StoryDeclarativePluginSpec?
    @State private var isPresentingUniversalHost = false
    @State private var activeScriptWebViewPlugin: StoryDeclarativePluginSpec?
    @State private var importErrorMessage: String?
    @State private var importFeedbackMessage: String?
    @State private var importFeedbackIsNotice = false

    private var pluginPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let importErrorMessage {
                    importStatusBanner(tone: .error, message: importErrorMessage)
                } else if let importFeedbackMessage {
                    importStatusBanner(
                        tone: importFeedbackIsNotice ? .notice : .success,
                        message: importFeedbackMessage
                    )
                }

                AnyView(declarativePluginsSection)

                StoryPluginBridgeControlsCard(appearance: appearance)

                VStack(alignment: .leading, spacing: 8) {
                    Toggle("允许模型使用工具", isOn: $toolModeEnabled)
                        .font(.subheadline.weight(.semibold))
                        .onChange(of: toolModeEnabled) { _ in
                            NotificationCenter.default.post(name: .storyTavernSettingsDidChange, object: nil)
                        }
                    Text("同时控制本地工具与已启用脚本注册的工具。开启后，模型请求可包含工具说明，原生工具续调可能产生额外用量。")
                        .font(.footnote)
                        .foregroundStyle(appearance.secondary)
                }
                .padding(14)
                .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 16))

                StoryTavernServerCard(appearance: appearance)
                StoryTavernServiceCard(appearance: appearance)

                if !pluginLogCenter.entries.isEmpty {
                    StoryPluginExecutionLogSection(
                        entries: pluginLogCenter.entries,
                        plugins: importedPlugins,
                        sessionID: sessionID,
                        appearance: appearance,
                        onClear: {
                            pluginLogCenter.clear(sessionID: sessionID)
                        }
                    )
                }

            }
            .padding(.horizontal, LibraryAppearance.horizontalInset)
            .padding(.top, 12)
            .padding(.bottom, 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(appearance.page.ignoresSafeArea())
        .foregroundStyle(appearance.foreground)
        .tint(appearance.accent)
        .storyKeyboardDismissible()
        .navigationTitle("插件与扩展")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(appearance.page, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
        .accessibilityIdentifier("story.tavern.plugins.list")
        .onAppear {
            pluginLoadTask?.cancel()
            pluginLoadTask = Task {
                let reviews = StoryDeclarativePluginSettings.installationIDs
                let loaded: (
                    plugins: [StoryDeclarativePluginSpec],
                    suites: [String: String],
                    meta: [String: StoryDeclarativePluginSettings.PluginImportMetadata],
                    rollbacks: Set<String>
                ) = await Task.detached(priority: .userInitiated) {
                    let plugins = StoryDeclarativePluginSettings.loadAll()
                    return (
                        plugins,
                        StoryDeclarativePluginSettings.loadSuiteMap(),
                        StoryDeclarativePluginSettings.loadMetadataMap(),
                        Set(plugins.compactMap { StoryDeclarativePluginStorage.hasRollback(forPluginID: $0.id) ? $0.id : nil })
                    )
                }.value
                await MainActor.run {
                    guard !Task.isCancelled else { return }
                    importedPlugins = loaded.plugins
                    rollbackIDs = loaded.rollbacks
                    reviewedInstallations = reviews
                    pluginSuiteMap = loaded.suites
                    pluginMetadataMap = loaded.meta
                    pluginLoadTask = nil
                }
            }
        }
        .task(id: scriptImport?.id) {
            if let scriptImport { await finishScriptImport(scriptImport) }
        }
        .onDisappear {
            scriptImport = nil
            pluginLoadTask?.cancel()
            pluginLoadTask = nil
        }
        .navigationDestination(for: PluginListRoute.self) { destination in
            switch destination {
            case .xiaoBaiXSettings:
                StoryXiaoBaiXSettingsView(
                    service: service,
                    appearance: appearance,
                    sessionID: sessionID
                )
            }
        }
    }

    var body: some View {
        if let workshopOffer {
            // Present just the existing URL form. The plugin cannot open a
            // second host, enable itself, or skip the storage/rollback path.
            remoteForm(offer: workshopOffer)
        } else {
            AnyView(pluginSheets)
        }
    }

    private func remoteForm(offer: StoryPluginWorkshopOffer? = nil) -> some View {
        StoryRemotePluginInstallSheet(appearance: appearance, offer: offer) { results, enable in
            try handleRemoteInstallResults(results, enableNew: enable)
            if let receipt = results.first?.repositoryReceipt, let summary = importFeedbackMessage {
                importFeedbackMessage = summary + receipt
            }
        }
    }

    private var pluginSheets: some View {
        AnyView(pluginPage)
        .sheet(item: $pickerHandoff.pickerAttempt, onDismiss: {
            pickerHandoff.handleSheetDismissed()
        }) { attempt in
            StoryDocumentFilePicker(
                attempt: attempt,
                coordinator: pickerHandoff.coordinator(for: attempt)
            )
        }
        .sheet(item: $activeScriptWebViewPlugin) { plugin in
            StoryInstalledPluginPanel(
                sessionID: sessionID, plugin: plugin, service: service, appearance: appearance,
                buttons: pluginMetadataMap[plugin.id]?.scriptButtons ?? [],
                reviewed: reviewedInstallations[plugin.id]
            )
        }
        .sheet(item: $rollbackPlugin) { current in
            StoryPluginRollbackReview(current: current, restore: restorePlugin)
        }
        .confirmationDialog("卸载这个扩展？", isPresented: Binding(
            get: { deletingPlugin != nil },
            set: { if !$0 { deletingPlugin = nil } }
        ), titleVisibility: .visible, presenting: deletingPlugin) { value in
            Button("卸载「\(value.name)」", role: .destructive) { deleteImportedPlugin(id: value.id) }
            Button("取消", role: .cancel) {}
        } message: { value in
            Text(rollbackIDs.contains(value.id) ? "本机上一版的脚本和资源也会一起删除。" : "将删除本机安装的脚本和资源。")
        }
        .sheet(item: $localLibrary) { file in
            StoryTavernLibraryReview(file: file, install: installLibrary)
        }
        .sheet(item: $localPluginJSON) { file in
            StoryTavernJSONReview(file: file, enableNew: $enableNew, install: installJSONPlugins)
        }
        .sheet(item: $localPackage) { file in
            StoryTavernPackageReview(file: file, enableNew: $enableNew) { result in
                try handleSingleRemoteInstallResult(result, local: true, enableNew: enableNew)
            }
        }
        .sheet(isPresented: $isPresentingRemoteInstallSheet) {
            remoteForm()
        }
        .sheet(isPresented: $isPresentingUniversalHost) {
            if let sessionID {
                StoryUniversalExtensionsHostSheet(
                    sessionID: sessionID, service: service, appearance: appearance
                )
            } else {
                Text("请进入剧场，再打开当前会话的扩展宿主。").padding()
            }
        }
    }

    private var declarativePluginsSection: some View {
        let enabled = importedPlugins.lazy.filter(\.enabled).count
        let columns = dynamicTypeSize.isAccessibilitySize ? [GridItem(.flexible(minimum: 0))] :
            [GridItem(.adaptive(minimum: 142), spacing: 10, alignment: .top)]
        return VStack(alignment: .leading, spacing: 12) {
            YueSectionTitle(title: "添加扩展", detail: "原样重导保留开关。替换版本和共享库需单独启用。", appearance: appearance)
            StoryNewPluginChoice(enableNew: $enableNew)
            LazyVGrid(columns: columns, spacing: 10) {
                importPluginJsonButton
                importPackageButton
                installFromURLButton
                mapPluginScriptButton
            }
            if scriptImport != nil {
                StoryFittingRow {
                    ProgressView("正在检查脚本…")
                    Button("取消导入") { scriptImport = nil }
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("story.tavern.plugins.cancelScript")
                }
            }
            importLibraryButton
            universalExtensionsHostButton

            YueSectionTitle(title: "已安装 · \(importedPlugins.count)", detail: "已启用 \(enabled) 项。运行情况可在详情中查看。",
                            appearance: appearance)
                .padding(.top, 6)
            if importedPlugins.isEmpty && pluginLoadTask != nil {
                ProgressView("正在读取已安装扩展…")
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .yuePaper(appearance)
            } else if importedPlugins.isEmpty {
                StoryWorldEmptyState(motif: .plain, tint: appearance.accent, title: "尚未导入扩展",
                                     subtitle: "保存后可在这里启用、检查和管理版本。")
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .yuePaper(appearance)
            } else {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(importedPlugins, id: \.id) { plugin in
                        importedPluginRow(plugin).yuePaper(appearance, selected: plugin.enabled)
                    }
                }
            }
        }
    }

    private var installFromURLButton: some View {
        Button {
            importErrorMessage = nil
            importFeedbackMessage = nil
            importFeedbackIsNotice = false
            isPresentingRemoteInstallSheet = true
        } label: {
            StoryWorkshopInstallLabel(title: "通过 URL 安装", detail: "仓库或文件链接", symbol: "link", appearance: appearance)
        }
        .buttonStyle(YuePressStyle())
        .disabled(pickerHandoff.isPresenting)
        .accessibilityIdentifier("story.tavern.plugins.installUrl")
    }

    private var universalExtensionsHostButton: some View {
        Button {
            isPresentingUniversalHost = true
        } label: {
            StoryWorkshopInstallLabel(title: "打开扩展宿主面板", detail: "查看扩展设置与按钮 · #extensions_settings",
                                      symbol: StorySafeSymbol.resolved("puzzlepiece.extension.fill", fallback: "square.grid.2x2"),
                                      appearance: appearance, fullWidth: true, accented: true)
        }
        .buttonStyle(YuePressStyle())
        .accessibilityIdentifier("story.tavern.plugins.universalHost")
    }

    private var importPackageButton: some View {
        Button {
            importErrorMessage = nil
            importFeedbackMessage = nil
            importFeedbackIsNotice = false
            pickerHandoff.present(kind: .pluginPackage, allowedExtensions: ["zip"]) { _, outcome in
                switch outcome {
                case .selected(let url): localPackage = .init(url: url)
                case .unsupported: importErrorMessage = "请选择带 manifest.json 的 ZIP 扩展包。"
                case .unavailable: importErrorMessage = "读取失败，请先在「文件」里将压缩包下载到本机。"
                case .cancelled: break
                }
            }
        } label: {
            StoryWorkshopInstallLabel(title: "本地 ZIP", detail: "含清单的扩展包", symbol: "doc.zipper", appearance: appearance)
        }
        .buttonStyle(YuePressStyle())
        .disabled(pickerHandoff.isPresenting)
        .accessibilityIdentifier("story.tavern.plugins.localPackage")
    }

    private var importPluginJsonButton: some View {
        Button {
            importErrorMessage = nil
            importFeedbackMessage = nil
            importFeedbackIsNotice = false
            pickerHandoff.present(kind: .pluginRuleJSON, allowedExtensions: ["json"]) { _, outcome in
                handlePluginRulePickerOutcome(outcome)
            }
        } label: {
            StoryWorkshopInstallLabel(title: "导入插件 JSON", detail: "酒馆助手或规则", symbol: "square.and.arrow.down",
                                      appearance: appearance)
        }
        .buttonStyle(YuePressStyle())
        .disabled(pickerHandoff.isPresenting)
        .accessibilityIdentifier("story.tavern.plugins.importJson")
    }

    private var importLibraryButton: some View {
        Button {
            importErrorMessage = nil
            importFeedbackMessage = nil
            pickerHandoff.present(kind: .pluginScript, allowedExtensions: ["js", "mjs"]) { _, outcome in
                switch outcome {
                case .selected(let url): localLibrary = .init(url: url)
                case .unsupported: importErrorMessage = "请选择单文件浏览器库（.js 或 .mjs）。"
                case .unavailable: importErrorMessage = "文件不可读，请检查是否已下载。"
                case .cancelled: break
                }
            }
        } label: {
            StoryWorkshopInstallLabel(title: "导入共享库", detail: "已内置 Lodash 等酒馆基础库 · 可用 JS 或 MJS 补充或替换", symbol: "shippingbox",
                                      appearance: appearance, fullWidth: true)
        }
        .buttonStyle(YuePressStyle())
        .disabled(pickerHandoff.isPresenting)
        .accessibilityIdentifier("story.tavern.plugins.library")
    }

    private func installLibrary(_ file: StoryTavernLibrary.File, _ library: StoryTavernLibrary) throws {
        let item = file.package(library)
        let saved = try upsertImportedPlugin(item.spec, bundle: item.bundle, version: file.digest)
        pluginMetadataMap[saved.id] = nil
        StoryDeclarativePluginSettings.saveMetadataMap(pluginMetadataMap)
        pluginSuiteMap[saved.id] = nil
        StoryDeclarativePluginSettings.saveSuiteMap(pluginSuiteMap)
        importErrorMessage = nil
        importFeedbackIsNotice = true
        importFeedbackMessage = saved.enabled ? "已保留完全相同且已启用的「\(saved.name)」。"
            : "已保存「\(saved.name)」。在列表启用后，下一次剧场加载时将核对导出。"
    }

    private var mapPluginScriptButton: some View {
        Button {
            importErrorMessage = nil
            importFeedbackMessage = nil
            importFeedbackIsNotice = false
            let requested = enableNew
            pickerHandoff.present(kind: .pluginScript, allowedExtensions: ["js", "mjs", "txt", "json"]) { _, outcome in
                handlePluginScriptPickerOutcome(outcome, enableNew: requested && enableNew)
            }
        } label: {
            StoryWorkshopInstallLabel(title: enableNew ? "导入并启用新脚本" : "导入脚本", detail: enableNew ? "JS 等脚本 · 仅选择可信来源" : "仅保存 JS 等脚本",
                                      symbol: "curlybraces", appearance: appearance)
        }
        .buttonStyle(YuePressStyle())
        .disabled(pickerHandoff.isPresenting || scriptImport != nil)
        .accessibilityIdentifier("story.tavern.plugins.mapScript")
    }

    private func importedPluginRow(_ plugin: StoryDeclarativePluginSpec) -> some View {
        let matchedSuite = pluginSuiteMap[plugin.id]
        let metadata = pluginMetadataMap[plugin.id]
        let isXiaoBaiXSuite = matchedSuite == StoryXiaoBaiXRuntimeSettings.suiteDisplayName
        return VStack(alignment: .leading, spacing: 6) {
            importedPluginRowIdentity(
                plugin: plugin,
                matchedSuite: matchedSuite,
                metadata: metadata,
                showsSettingsHint: isXiaoBaiXSuite
            )

            StoryFittingRow(spacing: 12) {
                NavigationLink {
                    StoryPluginRunDetail(plugin: plugin, sessionID: sessionID, appearance: appearance)
                } label: {
                    Label("详情", systemImage: StorySafeSymbol.resolved("list.bullet.rectangle", fallback: "list.bullet"))
                        .font(.subheadline.weight(.medium))
                        .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("\(plugin.name) 执行详情")
                .buttonStyle(YuePressStyle())

                HStack(spacing: 16) {
                    Text("启用").font(.footnote).foregroundStyle(appearance.secondary)
                    Toggle(
                        "",
                        isOn: Binding(
                            get: { plugin.enabled },
                            set: { newValue in
                                toggleImportedPlugin(id: plugin.id, enabled: newValue)
                            }
                        )
                    )
                    .labelsHidden()
                    .tint(appearance.accent)
                    .fixedSize()
                    .accessibilityLabel("启用 \(plugin.name)")

                    Button(role: .destructive) {
                        deletingPlugin = plugin
                    } label: {
                        Image(systemName: "trash")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(appearance.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(YuePressStyle())
                    .accessibilityLabel("删除 \(plugin.name)")
                }
            }
            if rollbackIDs.contains(plugin.id) {
                Button { rollbackPlugin = plugin } label: {
                    Label("核对并恢复上一版", systemImage: "clock.arrow.circlepath")
                        .font(.callout).frame(minHeight: 44)
                }
                .buttonStyle(YuePressStyle())
                .foregroundStyle(appearance.accent)
                .accessibilityLabel("核对并恢复 \(plugin.name) 的上一版")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func importedPluginRowIdentity(
        plugin: StoryDeclarativePluginSpec,
        matchedSuite: String?,
        metadata: StoryDeclarativePluginSettings.PluginImportMetadata?,
        showsSettingsHint: Bool
    ) -> some View {
        let hasScriptSource = plugin.scriptSource?.contains(where: { !$0.isWhitespace }) == true
            || StoryDeclarativePluginSettings.hasExternalScript(forPluginID: plugin.id)
        let resolvedTier: StoryPluginCompatibilityTier? = {
            if let tier = metadata?.compatibilityTier { return tier }
            guard let metadata else { return nil }
            return StoryTavernPluginMapper.compatibilityTier(
                for: plugin,
                unmappedFeatures: metadata.unmappedFeatures,
                format: metadata.format
            )
        }()
        let latestLog = pluginLogCenter.entries.first {
            $0.pluginID == plugin.id && $0.phase != .importCheck && (sessionID == nil || $0.sessionID == sessionID)
        }

        let heading = HStack(spacing: 10) {
            YueSeal(systemImage: StorySafeSymbol.resolved(
                matchedSuite != nil ? "sparkles.rectangle.stack" : "curlybraces.square",
                fallback: matchedSuite != nil ? "sparkles" : "curlybraces"
            ), appearance: appearance, selected: plugin.enabled)

            Text(plugin.name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(appearance.foreground)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }

        return VStack(alignment: .leading, spacing: 6) {
            if showsSettingsHint {
                NavigationLink(value: PluginListRoute.xiaoBaiXSettings) {
                    StoryFittingRow {
                        heading
                        Label("配置", systemImage: "chevron.right")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(YuePressStyle())
                .accessibilityHint("轻点进入前端卡片与变量套件配置")
                .accessibilityIdentifier("story.tavern.plugins.imported.configure.\(plugin.id)")
            } else {
                heading
            }

            VStack(alignment: .leading, spacing: 5) {
                StoryFittingRow(spacing: 5, stackedSpacing: 4) {
                    if let matchedSuite, !matchedSuite.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "link")
                                .font(.system(size: 9, weight: .semibold))
                                .accessibilityHidden(true)
                            Text(matchedSuite)
                                .font(.caption2.weight(.semibold))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .foregroundStyle(appearance.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(appearance.accentSoft, in: RoundedRectangle(cornerRadius: 9))
                        .accessibilityIdentifier("story.tavern.plugins.suiteBadge.\(plugin.id)")
                    } else if let metadata, metadata.format != .declarativeSpec {
                        Text(metadata.format.displayTitle)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(appearance.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 9))
                    }

                    if let resolvedTier {
                        StoryPluginCompatibilityBadgePill(tier: resolvedTier, appearance: appearance)
                    }
                }

                if let externalKind = StoryTavernEcosystem.detectExternalHost(
                    id: plugin.id,
                    name: plugin.name,
                    hasScriptOrBundle: hasScriptSource
                ) {
                    Text(externalKind.coexistenceNote)
                        .font(.caption2)
                        .foregroundStyle(appearance.accent)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text(StoryTavernLibrary.isLibrary(plugin.id) ? "常驻网页共享库 · 先于普通扩展加载" :
                    "\(plugin.tools.count) 个工具 · \(plugin.rules.count) 条规则")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let latestLog {
                    StoryPluginLatestRunReceiptLine(entry: latestLog, appearance: appearance)
                }

                if let summary = metadata?.helperSummary {
                    Text(summary.controlDetails).font(.caption).foregroundStyle(appearance.secondary)
                    if let hints = summary.apiHints {
                        Text("静态检查 · " + hints).font(.caption2).foregroundStyle(appearance.secondary)
                    }
                }

                let scriptButtons = metadata?.scriptButtons ?? []
                if hasScriptSource && StoryTavernLibrary.isLibrary(plugin.id) {
                    Text("自选库启用后可读写常驻网页，并优先于同名内置库。手动的独立脚本面板只加载内置库。")
                        .font(.caption2).foregroundStyle(appearance.secondary)
                } else if hasScriptSource {
                    if workshopOffer == nil {
                        StoryPluginSettingsLink(plugin: plugin, reviewed: reviewedInstallations[plugin.id],
                                                sessionID: sessionID, service: service, appearance: appearance)
                    }
                    Text(StoryDeclarativePluginSettings.scriptNotice)
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(scriptButtons, id: \.self) { btnName in
                                Button {
                                    Task { @MainActor in
                                        await runPluginScriptButton(btnName, plugin: plugin)
                                    }
                                } label: {
                                    Text(btnName)
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(appearance.accent)
                                        .lineLimit(1)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(appearance.accent.opacity(0.12), in: Capsule())
                                        .frame(minWidth: 44, minHeight: 44)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(YuePressStyle())
                                .accessibilityIdentifier("story.tavern.plugins.imported.button.\(plugin.id).\(btnName)")
                            }
                            Button {
                                guard workshopOffer == nil else { return }
                                activeScriptWebViewPlugin = plugin
                            } label: {
                                Label("原版面板", systemImage: StorySafeSymbol.resolved("terminal.fill", fallback: "curlybraces"))
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(appearance.accent)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(appearance.accentSoft, in: Capsule())
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(YuePressStyle())
                            .disabled(workshopOffer != nil)
                            .accessibilityIdentifier("story.tavern.plugins.imported.panel.\(plugin.id)")
                        }
                    }
                    .disabled(!plugin.enabled)
                } else if !scriptButtons.isEmpty {
                    Text("脚本按钮：\(formattedDiagnosticList(scriptButtons, limit: 4))")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                let highlights = metadata?.unsupportedHighlights ?? []
                if matchedSuite == nil, !highlights.isEmpty || metadata?.unmappedFeatures.isEmpty == false {
                    DisclosureGroup("高级详情") {
                        Text(formattedDiagnosticList(highlights.isEmpty ? (metadata?.unmappedFeatures ?? []) : highlights, limit: 6))
                            .font(.caption2).foregroundStyle(appearance.secondary)
                    }
                    .font(.caption)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @MainActor
    private func runPluginScriptButton(_ buttonName: String, plugin: StoryDeclarativePluginSpec) async {
        let reviewed = reviewedInstallations[plugin.id]
        guard await StoryDeclarativePluginSettings.canOpenInstalledScript(plugin), !Task.isCancelled,
              reviewed == StoryDeclarativePluginSettings.installationIDs[plugin.id] else { return }
        if let sessionID {
            guard let host = StoryPersistentWebHostPool.shared.existingHost(for: sessionID),
                  host.triggerScriptButton(name: buttonName) else {
                importFeedbackIsNotice = true
                importFeedbackMessage = "宿主尚未就绪，请在打开的扩展面板中点击按钮。"
                isPresentingUniversalHost = true
                return
            }
            pluginLogCenter.record(StoryPluginExecutionEntry(
                sessionID: sessionID,
                pluginID: plugin.id,
                pluginName: plugin.name,
                phase: .scriptButton,
                engine: .wkWebViewHost,
                status: .noOp,
                detailSummary: "已派发按钮事件，回调结果见宿主事件记录。"
            ))
            importErrorMessage = nil
            importFeedbackIsNotice = false
            importFeedbackMessage = "已发送「\(buttonName)」按钮事件。"
            return
        }
        if StoryPluginBundleStorage.load(forPluginID: plugin.id)?.files.isEmpty == false {
            importFeedbackIsNotice = true
            importFeedbackMessage = "请进入剧场，在扩展面板中加载本插件的模块和资源。"
            return
        }
        let scriptSource = plugin.scriptSource ?? ""
        let currentVariables: [String: String] = [:]
        let existingLocalStorage = StoryPluginWebStorageStore.shared.loadLocalStorage()
        let startedAt = Date()
        let result = StoryTavernScriptRuntime.run(
            scriptSource: scriptSource,
            sessionID: sessionID,
            eventName: "button:\(buttonName)",
            variables: currentVariables,
            localStorage: existingLocalStorage
        )
        let durationMs = max(0, Int(Date().timeIntervalSince(startedAt) * 1000))

        var settingsSaved = true
        if result.errorMessage == nil, !result.localStorageUpdates.isEmpty || !result.removedLocalStorageKeys.isEmpty {
            var nextLS = existingLocalStorage
            for (k, v) in result.localStorageUpdates { nextLS[k] = v }
            for k in result.removedLocalStorageKeys { nextLS.removeValue(forKey: k) }
            settingsSaved = StoryPluginWebStorageStore.shared.replaceLocalStorage(nextLS, matching: existingLocalStorage)
        }

        let varChanges = result.variableUpdates.count + result.removedVariables.count
        let promptCount = result.injectedPrompts.count
        let hasEffect = varChanges > 0 || promptCount > 0 || !result.localStorageUpdates.isEmpty

        if !settingsSaved || result.errorMessage?.isEmpty == false {
            pluginLogCenter.record(StoryPluginExecutionEntry(
                sessionID: sessionID,
                pluginID: plugin.id,
                pluginName: plugin.name,
                phase: .scriptButton,
                engine: .jsCore,
                status: .failed,
                durationMs: durationMs,
                promptInjectionsCount: promptCount,
                variableUpdatesCount: varChanges,
                detailSummary: settingsSaved ? "脚本按钮执行失败" : StoryTavernBrowserRuntime.issue("storage")
            ))
            importFeedbackMessage = nil
            importErrorMessage = settingsSaved ? "脚本按钮执行失败，请检查兼容设置。" : StoryTavernBrowserRuntime.issue("storage")
            return
        }
        if let sessionID,
           let service,
           (!result.variableUpdates.isEmpty || !result.removedVariables.isEmpty) {
            do {
                var merged = currentVariables
                for (key, value) in result.variableUpdates {
                    merged[key] = value
                }
                for key in result.removedVariables {
                    merged.removeValue(forKey: key)
                }
                try await service.importStoryVariables(
                    StoryVariableSnapshot(sessionID: sessionID, values: merged)
                )
            } catch {
                pluginLogCenter.record(StoryPluginExecutionEntry(
                    sessionID: sessionID,
                    pluginID: plugin.id,
                    pluginName: plugin.name,
                    phase: .scriptButton,
                    engine: .jsCore,
                    status: .failed,
                    durationMs: durationMs,
                    detailSummary: "脚本变量写入失败"
                ))
                importFeedbackMessage = nil
                importErrorMessage = "未能保存脚本变量，请稍后重试。"
                return
            }
        }
        pluginLogCenter.record(StoryPluginExecutionEntry(
            sessionID: sessionID,
            pluginID: plugin.id,
            pluginName: plugin.name,
            phase: .scriptButton,
            engine: .jsCore,
            status: hasEffect ? .effective : .noOp,
            durationMs: durationMs,
            promptInjectionsCount: promptCount,
            variableUpdatesCount: varChanges,
            detailSummary: hasEffect
                ? "按钮「\(buttonName)」已触发"
                : "按钮「\(buttonName)」已运行但未产出状态改动（若依赖 DOM UI 请用「打开脚本面板」）"
        ))
        importErrorMessage = nil
        importFeedbackIsNotice = !hasEffect
        importFeedbackMessage = hasEffect
            ? "已触发「\(buttonName)」"
            : "已运行「\(buttonName)」但未检测到状态变更；若该按钮用于界面弹窗，请点「打开脚本面板」"
    }

    private func importStatusBanner(tone: FeedbackTone, message: String) -> some View {
        let iconName: String
        let iconColor: Color
        let background: Color
        let borderColor: Color

        switch tone {
        case .success:
            iconName = "checkmark.circle.fill"
            iconColor = appearance.accent
            background = appearance.accentSoft
            borderColor = appearance.accent.opacity(0.28)
        case .notice:
            iconName = "info.circle.fill"
            iconColor = appearance.secondary
            background = appearance.subtleSurface
            borderColor = appearance.edge.opacity(0.65)
        case .error:
            iconName = "exclamationmark.triangle.fill"
            iconColor = appearance.sealAccent
            background = appearance.sealSoft
            borderColor = appearance.sealAccent.opacity(0.35)
        }

        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: StorySafeSymbol.resolved(iconName, fallback: "circle"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(iconColor)
                .padding(.top, 1)
                .accessibilityHidden(true)
            Text(message)
                .font(.caption)
                .foregroundStyle(appearance.foreground)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                importErrorMessage = nil
                importFeedbackMessage = nil
                importFeedbackIsNotice = false
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.secondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭提示")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(borderColor, lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier("story.tavern.plugins.feedback")
    }

    private func makePluginImportMetadata(
        for spec: StoryDeclarativePluginSpec,
        format: StoryTavernPluginFormat,
        unmappedFeatures: [String],
        scriptButtons: [String],
        info: String?,
        highlights: [String]? = nil,
        preparedTier: StoryPluginCompatibilityTier? = nil
    ) -> StoryDeclarativePluginSettings.PluginImportMetadata {
        let tier = preparedTier ?? StoryTavernPluginMapper.compatibilityTier(
            for: spec,
            unmappedFeatures: unmappedFeatures,
            format: format
        )
        let hasScript = spec.scriptSource?.contains { !$0.isWhitespace } == true
        return StoryDeclarativePluginSettings.PluginImportMetadata(
            format: format,
            unmappedFeatures: unmappedFeatures,
            scriptButtons: scriptButtons,
            info: info,
            compatibilityTier: tier,
            supportsScriptExecution: hasScript,
            unsupportedHighlights: highlights
        )
    }

    private func recordImportCheckLog(
        spec: StoryDeclarativePluginSpec,
        tier: StoryPluginCompatibilityTier,
        summary: String
    ) {
        let virtualBridgeActive = StoryPluginBridgeSettings.isVirtualFetchBridgeActive()
        let status: StoryPluginExecutionEntry.Status = {
            switch tier {
            case .nativeDeclarative, .scriptHostCompatible:
                return .effective
            case .partialWithBrowserNetworkHook:
                return virtualBridgeActive ? .effective : .partialNetworkOnly
            case .browserHostOnly:
                return .noOp
            }
        }()
        pluginLogCenter.record(StoryPluginExecutionEntry(
            sessionID: sessionID,
            pluginID: spec.id,
            pluginName: spec.name,
            phase: .importCheck,
            engine: tier == .nativeDeclarative ? .nativeDeclarative : .wkWebViewHost,
            status: spec.enabled ? status : .noOp,
            detailSummary: spec.enabled ? summary : "已安装，尚未启用。"
        ))
    }

    private func handlePluginRulePickerOutcome(_ outcome: StoryDocumentFilePicker.Outcome) {
        switch outcome {
        case .cancelled:
            return
        case .unsupported:
            importFeedbackMessage = nil
            importFeedbackIsNotice = false
            importErrorMessage = "请选择 .json 格式的插件文件。"
        case .unavailable:
            importFeedbackMessage = nil
            importFeedbackIsNotice = false
            importErrorMessage = "未能取得可读取的插件文件，请先在“文件”中下载到本地后重试。"
        case .selected(let url):
            localPluginJSON = .init(url: url)
        }
    }

    private func installJSONPlugins(_ items: [StoryTavernJSONImport.Item]) {
        var installedCount = 0
        var pendingCount = 0
        do {
            for item in items {
                let mapping = item.mapping
                let installed = try upsertImportedPlugin(mapping.spec, bundle: mapping.helperBundle,
                    enableNew: enableNew && mapping.format.allowsInitialActivation(of: mapping.spec))
                var metadata = StoryDeclarativePluginSettings.PluginImportMetadata(
                    format: mapping.format, unmappedFeatures: mapping.unmappedFeatures,
                    scriptButtons: mapping.scriptButtons, info: mapping.info,
                    compatibilityTier: item.tier, supportsScriptExecution: installed.scriptSource != nil,
                    unsupportedHighlights: item.highlights
                )
                metadata.helperSummary = mapping.helperSummary
                pluginMetadataMap[installed.id] = metadata
                StoryDeclarativePluginSettings.saveMetadataMap(pluginMetadataMap)
                if pluginSuiteMap.removeValue(forKey: installed.id) != nil {
                    StoryDeclarativePluginSettings.saveSuiteMap(pluginSuiteMap)
                }
                installedCount += 1
                if !installed.enabled { pendingCount += 1 }
            }
            // Importing is not execution. Only the host can provide a runtime receipt.
            importErrorMessage = nil
            importFeedbackIsNotice = pendingCount > 0
            let status = pendingCount > 0
                ? "\(pendingCount) 个尚未启用，请核对来源后在列表中开启。"
                : "均已启用。"
            importFeedbackMessage = "已保存 \(installedCount) 个插件。\(status)实际运行结果请在详情中核对。"
            StoryHaptics.success()
        } catch {
            importFeedbackMessage = nil
            importFeedbackIsNotice = false
            let progress = installedCount > 0 ? "前 \(installedCount) 个插件已保存，后续导入停止。" : ""
            importErrorMessage = progress + "无法保存插件，请检查可用空间或已有安装是否完整。"
        }
    }

    private func handlePluginScriptPickerOutcome(_ outcome: StoryDocumentFilePicker.Outcome, enableNew: Bool) {
        switch outcome {
        case .cancelled:
            return
        case .unsupported:
            importFeedbackMessage = nil
            importFeedbackIsNotice = false
            importErrorMessage = "请选择 .js、.mjs、.txt 或 .json 格式的插件脚本文件。"
        case .unavailable:
            importFeedbackMessage = nil
            importFeedbackIsNotice = false
            importErrorMessage = "未能取得可读取的插件脚本文件，请先在“文件”中下载到本地后重试。"
        case .selected(let url):
            if url.pathExtension.lowercased() == "json" {
                localPluginJSON = .init(url: url)
                return
            }
            scriptImport = ScriptImport(url: url, enableNew: enableNew, installations: StoryDeclarativePluginSettings.installationIDs)
        }
    }

    private func finishScriptImport(_ request: ScriptImport) async {
        defer { if scriptImport?.id == request.id { scriptImport = nil } }
        do {
            let file = try await StoryTavernJSONImport.inspectScript(request.url)
            guard !Task.isCancelled, scriptImport?.id == request.id else { return }
            guard case .script(let item) = file else {
                localPluginJSON = .init(url: request.url)
                return
            }
            guard request.installations[item.id] == StoryDeclarativePluginSettings.installationIDs[item.id] else {
                importErrorMessage = "检查期间已安装的脚本有变化，未覆盖当前版本。请重新选择文件。"
                return
            }
            let mapping = item.mapping
            let spec = try upsertImportedPlugin(mapping.spec, bundle: mapping.helperBundle,
                enableNew: request.enableNew && enableNew && mapping.format.allowsInitialActivation(of: mapping.spec))
            let meta = makePluginImportMetadata(
                for: spec,
                format: mapping.format,
                unmappedFeatures: mapping.unmappedFeatures,
                scriptButtons: mapping.scriptButtons,
                info: mapping.info,
                highlights: item.highlights, preparedTier: item.tier
            )
            pluginMetadataMap[spec.id] = meta
            StoryDeclarativePluginSettings.saveMetadataMap(pluginMetadataMap)
            if pluginSuiteMap.removeValue(forKey: spec.id) != nil {
                StoryDeclarativePluginSettings.saveSuiteMap(pluginSuiteMap)
            }
            let tier = item.tier
            let bridgeActive = StoryPluginBridgeSettings.isVirtualFetchBridgeActive()
            recordImportCheckLog(
                spec: spec,
                tier: tier,
                summary: "\(tier.resolvedBadgeTitle(virtualBridgeActive: bridgeActive))：\(tier.resolvedDetailNote(virtualBridgeActive: bridgeActive))"
            )
            importErrorMessage = nil
            if !spec.enabled {
                importFeedbackIsNotice = true
                let otherCopy = mapping.format == .rawScript && importedPlugins.contains {
                    $0.id != spec.id && $0.name == spec.name && $0.id.hasPrefix("tavern-local:")
                }
                importFeedbackMessage = otherCopy
                    ? "同名脚本内容不同，已另存并停用新副本。旧版开关不变，请核对后选择要启用的版本。"
                    : "「\(spec.name)」尚未启用。请核对来源后在列表中启用。"
            } else if tier == .partialWithBrowserNetworkHook {
                importFeedbackIsNotice = !bridgeActive
                importFeedbackMessage = bridgeActive
                    ? "已保存「\(spec.name)」（\(tier.resolvedBadgeTitle(virtualBridgeActive: true))）。请回到本局查看加载记录，核对请求是否经过该脚本。"
                    : "已保存「\(spec.name)」（\(tier.badgeTitle)）。虚拟网络桥已关闭。请在本局查看脚本加载记录。"
            } else if spec.rules.isEmpty && spec.tools.isEmpty {
                importFeedbackIsNotice = true
                if !mapping.unmappedFeatures.isEmpty {
                    let hostList = formattedDiagnosticList(mapping.unmappedFeatures, limit: 6)
                    importFeedbackMessage = "已保存「\(spec.name)」（\(mapping.format.displayTitle)）。检测到依赖的宿主接口（\(hostList)）。请在本局查看实际加载结果。"
                } else {
                    importFeedbackMessage = "已保存「\(spec.name)」。暂未识别到可静态映射的规则或工具，你可在列表中自主决定启停。"
                }
            } else {
                importFeedbackIsNotice = false
                importFeedbackMessage = "已静态映射「\(spec.name)」（\(spec.tools.count) 个工具 · \(spec.rules.count) 条规则）"
                StoryHaptics.success()
            }
        } catch {
            guard !Task.isCancelled, scriptImport?.id == request.id else { return }
            importFeedbackMessage = nil
            importFeedbackIsNotice = false
            importErrorMessage = (error as? StoryTavernJSONImport.Failure)?.errorDescription
                ?? "未能安装脚本，请检查可用空间和已有安装。"
        }
    }

    private func handleRemoteInstallResults(_ results: [StoryRemotePluginInstallResult], enableNew: Bool) throws {
        guard !results.isEmpty else { return }
        if results.count == 1, let first = results.first {
            try handleSingleRemoteInstallResult(first, enableNew: enableNew)
            return
        }

        var enabledCount = 0
        for result in results {
            let spec = try upsertImportedPlugin(result.spec, bundle: result.bundle, version: result.version,
                enableNew: enableNew && result.format.allowsInitialActivation(of: result.spec))
            if spec.enabled { enabledCount += 1 }
            let tier = StoryTavernPluginMapper.compatibilityTier(
                for: spec,
                unmappedFeatures: result.unmappedFeatures,
                format: result.format
            )
            pluginMetadataMap[spec.id] = makePluginImportMetadata(
                for: spec,
                format: result.format,
                unmappedFeatures: result.unmappedFeatures,
                scriptButtons: result.scriptButtons,
                info: result.info
            )
            StoryDeclarativePluginSettings.saveMetadataMap(pluginMetadataMap)
            pluginSuiteMap[spec.id] = result.matchedBuiltinSuite
            StoryDeclarativePluginSettings.saveSuiteMap(pluginSuiteMap)
            let bridgeActive = StoryPluginBridgeSettings.isVirtualFetchBridgeActive()
            recordImportCheckLog(spec: spec, tier: tier, summary: "URL 多项导入 · \(tier.resolvedBadgeTitle(virtualBridgeActive: bridgeActive))")
        }
        StoryDeclarativePluginSettings.saveMetadataMap(pluginMetadataMap)
        importErrorMessage = nil
        importFeedbackIsNotice = enabledCount != results.count
        importFeedbackMessage = "已通过 URL 导入 \(results.count) 项，启用 \(enabledCount) 项。可在列表中查看或更改开关。"
        StoryHaptics.success()
    }

    private func handleSingleRemoteInstallResult(_ result: StoryRemotePluginInstallResult, local: Bool = false,
                                                 enableNew: Bool) throws {
        let spec = try upsertImportedPlugin(result.spec, bundle: result.bundle, version: result.version,
            enableNew: enableNew && result.format.allowsInitialActivation(of: result.spec))
        let meta = makePluginImportMetadata(
            for: spec,
            format: result.format,
            unmappedFeatures: result.unmappedFeatures,
            scriptButtons: result.scriptButtons,
            info: result.info
        )
        pluginMetadataMap[spec.id] = meta
        StoryDeclarativePluginSettings.saveMetadataMap(pluginMetadataMap)
        let tier = meta.compatibilityTier ?? .browserHostOnly
        let bridgeActive = StoryPluginBridgeSettings.isVirtualFetchBridgeActive()
        recordImportCheckLog(
            spec: spec,
            tier: tier,
            summary: (local ? "ZIP 导入" : "URL 导入") + " · \(tier.resolvedBadgeTitle(virtualBridgeActive: bridgeActive))：\(tier.resolvedDetailNote(virtualBridgeActive: bridgeActive))"
        )
        importErrorMessage = nil

        let normalizedVersion: String? = {
            guard let raw = result.version?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else {
                return nil
            }
            return raw
        }()
        let normalizedSuite: String? = {
            guard let raw = result.matchedBuiltinSuite?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else {
                return nil
            }
            return raw
        }()

        // A source reference can be optional or bundled. Offer guidance only,
        // without changing library order, enabling plugins or fetching code.
        defer {
            let missing = result.referencedLibraries.filter { name in
                guard !StoryTavernLibrary.bundled.contains(name),
                      let library = try? StoryTavernLibrary(name: name, style: .classic) else { return false }
                return !importedPlugins.contains(where: { $0.id == library.id && $0.enabled })
            }
            if !missing.isEmpty, let message = importFeedbackMessage {
                let names = missing.joined(separator: "、")
                importFeedbackIsNotice = true
                importFeedbackMessage = message + " 入口引用了 \(names)。若扩展没有自带，请用「导入共享库」添加并在本局先启用这些库。"
            }
        }

        if let suite = normalizedSuite {
            pluginSuiteMap[spec.id] = suite
            StoryDeclarativePluginSettings.saveSuiteMap(pluginSuiteMap)
            importFeedbackIsNotice = !spec.enabled
            importFeedbackMessage = "已安装「\(spec.name)」并关联「\(suite)」。" +
                (spec.enabled ? "已启用。" : "请核对来源后手动启用。") + "未更改交互和模型权限。"
            StoryHaptics.success()
            return
        }

        if pluginSuiteMap.removeValue(forKey: spec.id) != nil {
            StoryDeclarativePluginSettings.saveSuiteMap(pluginSuiteMap)
        }

        if !spec.enabled {
            importFeedbackIsNotice = true
            importFeedbackMessage = "已安装「\(spec.name)」，尚未启用。请先核对来源和兼容等级。"
            return
        }
        if tier == .partialWithBrowserNetworkHook {
            let bridgeActive = StoryPluginBridgeSettings.isVirtualFetchBridgeActive()
            let versionTag = normalizedVersion.map { " v\($0)" } ?? ""
            importFeedbackIsNotice = !bridgeActive
            importFeedbackMessage = bridgeActive
                ? "已安装「\(spec.name)」\(versionTag)（\(tier.resolvedBadgeTitle(virtualBridgeActive: true))）。请回到本局核对依赖加载和实际请求记录。"
                : "已安装「\(spec.name)」\(versionTag)（\(tier.badgeTitle)）。虚拟网络桥已关闭。请在本局查看脚本加载记录。"
            StoryHaptics.success()
            return
        }

        if spec.rules.isEmpty && spec.tools.isEmpty {
            let versionTag = normalizedVersion.map { " v\($0)" } ?? ""
            importFeedbackIsNotice = true
            if !result.unmappedFeatures.isEmpty {
                let hostList = formattedDiagnosticList(result.unmappedFeatures, limit: 6)
                importFeedbackMessage = "已保存「\(spec.name)」\(versionTag)。检测到依赖的宿主接口（\(hostList)）。请在本局查看实际加载结果。"
            } else {
                importFeedbackMessage = "已保存「\(spec.name)」\(versionTag)。暂未识别到可静态映射的规则或工具，你可在列表中自主决定启停。"
            }
            return
        }

        let sourceHost = local ? "本地 ZIP" : URL(string: result.sourceURL)?.host
        var metaText: [String] = []
        if let normalizedVersion {
            metaText.append("版本 \(normalizedVersion)")
        }
        metaText.append(result.format.displayTitle)
        if let sourceHost, !sourceHost.isEmpty {
            metaText.append("来源 \(sourceHost)")
        }
        metaText.append("\(spec.tools.count) 个工具 · \(spec.rules.count) 条规则")
        importFeedbackIsNotice = false
        importFeedbackMessage = "已安装「\(spec.name)」（\(metaText.joined(separator: " · "))）"
        StoryHaptics.success()
    }

    private func formattedDiagnosticList(_ items: [String], limit: Int) -> String {
        let trimmed = items
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard trimmed.count > limit else {
            return trimmed.joined(separator: "、")
        }
        let prefix = trimmed.prefix(limit).joined(separator: "、")
        return "\(prefix) 等 \(trimmed.count) 项"
    }

    private func restorePlugin(_ previous: StoryDeclarativePluginStorage.Rollback) throws {
        let key = previous.spec.id
        let old = try previous.metadata.map { try JSONDecoder().decode(StoryPluginDisplayBackup.self, from: $0) }
        let spec = try upsertImportedPlugin(previous.spec, bundle: previous.bundle, version: previous.version,
                                             restoring: previous.revision)
        pluginMetadataMap[key] = old?.metadata
        pluginSuiteMap[key] = old?.suite
        StoryDeclarativePluginSettings.saveMetadataMap(pluginMetadataMap)
        StoryDeclarativePluginSettings.saveSuiteMap(pluginSuiteMap)
        importErrorMessage = nil
        importFeedbackIsNotice = true
        importFeedbackMessage = "已恢复「\(spec.name)」的上一版，暂未启用。也可以在这里换回刚才的版本。"
        StoryHaptics.success()
    }

    private func upsertImportedPlugin(
        _ incoming: StoryDeclarativePluginSpec, bundle: StoryPluginBundleStorage.Bundle? = nil, version: String? = nil,
        restoring revision: UUID? = nil, enableNew: Bool = false
    ) throws -> StoryDeclarativePluginSpec {
        // Another workshop can replace a build while this sheet is open. Use
        // the current display data and grants when backing up the outgoing copy.
        let light = StoryDeclarativePluginSettings.loadLight()
        let wasEnabled = light.first { $0.id == incoming.id }?.enabled == true
        // The panel's compact URL form never displays or edits the plugin
        // list. Do not read every installed script or inspect every rollback.
        if workshopOffer == nil && (pluginLoadTask != nil ||
            reviewedInstallations != StoryDeclarativePluginSettings.installationIDs ||
            Set(light.map(\.id)) != Set(importedPlugins.map(\.id))) {
            importedPlugins = StoryDeclarativePluginSettings.loadAll()
            reviewedInstallations = StoryDeclarativePluginSettings.installationIDs
            rollbackIDs = Set(importedPlugins.compactMap {
                StoryDeclarativePluginStorage.hasRollback(forPluginID: $0.id) ? $0.id : nil
            })
        }
        pluginMetadataMap = StoryDeclarativePluginSettings.loadMetadataMap()
        pluginSuiteMap = StoryDeclarativePluginSettings.loadSuiteMap()
        let old = StoryPluginDisplayBackup(metadata: pluginMetadataMap[incoming.id], suite: pluginSuiteMap[incoming.id])
        let spec = try StoryDeclarativePluginStorage.install(incoming, bundle: bundle, version: version,
            previousMetadata: try JSONEncoder().encode(old), restoring: revision,
            enableNew: enableNew && workshopOffer == nil)
        pluginLoadTask?.cancel()
        pluginLoadTask = nil
        if StoryDeclarativePluginStorage.hasRollback(forPluginID: spec.id) { rollbackIDs.insert(spec.id) }
        else { rollbackIDs.remove(spec.id) }
        let keepLivePage = (wasEnabled || spec.id != incoming.id) && spec.enabled
        if !keepLivePage { StoryDeclarativePluginSettings.installationIDs[spec.id] = UUID() }
        reviewedInstallations[spec.id] = StoryDeclarativePluginSettings.installationIDs[spec.id]
        workshopOffer?.recordSave()
        if wasEnabled && !spec.enabled { StoryPersistentWebHostPool.shared.revokeLoadedScripts() }
        if let existingIndex = importedPlugins.firstIndex(where: { $0.id == spec.id }) {
            importedPlugins[existingIndex] = spec
        } else {
            importedPlugins.append(spec)
        }
        // Publish after the metadata, once per batch even for a multi-script
        // export. Identical enabled installs keep the page and its listeners.
        if !keepLivePage {
            NotificationQueue.default.enqueue(Notification(name: .storyTavernSettingsDidChange),
                postingStyle: .asap, coalesceMask: .onName, forModes: nil)
        }
        return spec
    }

    private func toggleImportedPlugin(id: String, enabled: Bool) {
        guard let index = importedPlugins.firstIndex(where: { $0.id == id }) else { return }
        do {
            importedPlugins = try StoryDeclarativePluginSettings.change(
                importedPlugins[index], enabled: enabled, reviewedInstallation: reviewedInstallations[id]
            )
            reviewedInstallations = StoryDeclarativePluginSettings.installationIDs
            importFeedbackMessage = nil
            importErrorMessage = nil
        } catch {
            importedPlugins = StoryDeclarativePluginSettings.loadAll()
            reviewedInstallations = StoryDeclarativePluginSettings.installationIDs
            importErrorMessage = "插件已变更或文件不可用，已刷新列表。"
        }
    }

    private func deleteImportedPlugin(id: String) {
        guard let plugin = importedPlugins.first(where: { $0.id == id }) else { return }
        do {
            importedPlugins = try StoryDeclarativePluginSettings.change(
                plugin, enabled: nil, reviewedInstallation: reviewedInstallations[id]
            )
        } catch {
            importedPlugins = StoryDeclarativePluginSettings.loadAll()
            reviewedInstallations = StoryDeclarativePluginSettings.installationIDs
            importErrorMessage = "插件已变更，删除未完成。"
            return
        }
        rollbackIDs.remove(id)
        pluginMetadataMap = StoryDeclarativePluginSettings.loadMetadataMap()
        pluginSuiteMap = StoryDeclarativePluginSettings.loadSuiteMap()
        reviewedInstallations = StoryDeclarativePluginSettings.installationIDs
        if pluginSuiteMap.removeValue(forKey: id) != nil {
            StoryDeclarativePluginSettings.saveSuiteMap(pluginSuiteMap)
        }
        if pluginMetadataMap.removeValue(forKey: id) != nil {
            StoryDeclarativePluginSettings.saveMetadataMap(pluginMetadataMap)
        }
        importErrorMessage = nil
        importFeedbackMessage = nil
        importFeedbackIsNotice = false
    }
}

// MARK: - XiaoBaiX Plugin Settings (Level 3)

/// Third-level settings page for the XiaoBaiX compatibility suite.
/// Preserves all `@AppStorage` keys consumed by `StorySessionTheaterView`.
@MainActor
struct StoryXiaoBaiXSettingsView: View {
    enum XiaoBaiXTab: String, CaseIterable, Identifiable {
        case render = "渲染交互"
        case recurring = "循环任务"
        case data = "数据互动"
        case tools = "辅助工具"

        var id: String { rawValue }
    }

    let service: LibraryService?
    let appearance: LibraryAppearance
    var sessionID: UUID? = nil

    // Rendering & Interaction
    @AppStorage(StoryXiaoBaiXRuntimeSettings.blockRenderEnabledKey) private var blockRenderEnabled = true
    @AppStorage(StoryXiaoBaiXRuntimeSettings.renderFloorLimitKey) private var renderFloorLimit = StoryXiaoBaiXRuntimeSettings.defaultRenderFloorLimit
    @AppStorage(StoryXiaoBaiXRuntimeSettings.interactiveBridgeEnabledKey) private var interactiveBridgeEnabled = true
    @AppStorage(StoryXiaoBaiXRuntimeSettings.immersiveTemplateEnabledKey) private var immersiveTemplateEnabled = false
    @AppStorage(StoryXiaoBaiXRuntimeSettings.immersiveTemplateHTMLKey) private var immersiveTemplateHTML = ""
    @AppStorage(StoryXiaoBaiXRuntimeSettings.immersiveTemplatePatternKey) private var immersiveTemplatePattern = ""

    // Variable System
    @AppStorage(StoryXiaoBaiXRuntimeSettings.variableSystemEnabledKey) private var variableSystemEnabled = true
    @AppStorage(StoryXiaoBaiXRuntimeSettings.variableModeKey) private var variableMode = StoryXiaoBaiXRuntimeSettings.defaultVariableMode
    @AppStorage(StoryXiaoBaiXRuntimeSettings.variablePanelEnabledKey) private var variablePanelEnabled = true

    // Recurring Analysis & Tool Calling (Preserved Legacy Keys)
    @AppStorage(StoryXiaoBaiXRuntimeSettings.scheduledTasksEnabledKey) private var scheduledTasksEnabled = true
    @AppStorage(StoryRecurringAnalysisSettings.enabledKey) private var recurringAnalysisEnabled = false
    @AppStorage(StoryRecurringAnalysisSettings.intervalKey) private var recurringAnalysisInterval = StoryRecurringAnalysisSettings.defaultInterval
    @AppStorage(StoryRecurringAnalysisSettings.customPromptKey) private var customAnalysisPrompt = ""
    @AppStorage(StoryTavernToolModeSettings.enabledKey) private var toolModeEnabled = true

    // Vector Memory
    @AppStorage(StoryVectorMemorySettings.enabledKey) private var vectorMemoryEnabled = false
    @AppStorage(StoryVectorMemorySettings.topKKey) private var vectorMemoryTopK = StoryVectorMemorySettings.defaultTopK
    @AppStorage(StoryVectorMemorySettings.windowKey) private var vectorMemoryWindow = StoryVectorMemorySettings.defaultWindow

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedTab: XiaoBaiXTab = .render
    @State private var effectiveGlobalPresetID: String? = StoryPresetSelection.active(sessionPresetID: nil)
    @State private var activeSummaryModelName: String?
    @State private var savedTextProfileCount: Int = 0
    @State private var importedPlugins: [StoryDeclarativePluginSpec] = []
    @State private var pluginMetadataMap: [String: StoryDeclarativePluginSettings.PluginImportMetadata] = [:]
    @State private var activeScriptPlugin: StoryDeclarativePluginSpec?
    @State private var reviewedInstallations: [String: UUID] = [:]
    @State private var regexRules: [StoryRegexRecord] = []
    @State private var sessionTitle: String?

    var body: some View {
        VStack(spacing: 0) {
            Picker("前端与变量功能分区", selection: $selectedTab) {
                ForEach(XiaoBaiXTab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, LibraryAppearance.horizontalInset)
            .padding(.top, 10)
            .padding(.bottom, 10)
            .background(appearance.page)
            .accessibilityIdentifier("story.tavern.plugins.xiaobaix.tabPicker")

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch selectedTab {
                    case .render:
                        StoryXiaoBaiXRenderSectionCard(
                            appearance: appearance,
                            reduceMotion: reduceMotion,
                            blockRenderEnabled: $blockRenderEnabled,
                            renderFloorLimit: $renderFloorLimit,
                            interactiveBridgeEnabled: $interactiveBridgeEnabled,
                            immersiveTemplateEnabled: $immersiveTemplateEnabled,
                            immersiveTemplateHTML: $immersiveTemplateHTML,
                            immersiveTemplatePattern: $immersiveTemplatePattern
                        )

                    case .recurring:
                        StoryXiaoBaiXRecurringSectionCard(
                            appearance: appearance,
                            reduceMotion: reduceMotion,
                            scheduledTasksEnabled: $scheduledTasksEnabled,
                            recurringAnalysisEnabled: $recurringAnalysisEnabled,
                            recurringAnalysisInterval: $recurringAnalysisInterval,
                            customAnalysisPrompt: $customAnalysisPrompt
                        )

                        StoryPresetScheduledTasksSheet(
                            sessionID: sessionID ?? UUID(),
                            presetID: effectiveGlobalPresetID,
                            service: service,
                            appearance: appearance,
                            embedded: true,
                            hasActiveSession: sessionID != nil
                        )

                    case .data:
                        StoryXiaoBaiXVariablesSectionCard(
                            appearance: appearance,
                            reduceMotion: reduceMotion,
                            variableSystemEnabled: $variableSystemEnabled,
                            variableMode: $variableMode,
                            variablePanelEnabled: $variablePanelEnabled
                        )

                        StoryXiaoBaiXToolModeSectionCard(
                            appearance: appearance,
                            toolModeEnabled: $toolModeEnabled
                        )

                        importedScriptsHostCard

                    case .tools:
                        summaryModelStatusCard
                        vectorMemoryCard
                        StoryRegexAndMacroDebuggerCard(
                            appearance: appearance,
                            rules: regexRules,
                            sessionTitle: sessionTitle
                        )
                    }
                }
                .padding(.horizontal, LibraryAppearance.horizontalInset)
                .padding(.top, 12)
                .padding(.bottom, 28)
            }
            .scrollDismissesKeyboard(.interactively)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(appearance.page.ignoresSafeArea())
        .foregroundStyle(appearance.foreground)
        .tint(appearance.accent)
        .storyKeyboardDismissible()
        .navigationTitle(StoryXiaoBaiXRuntimeSettings.suiteDisplayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(appearance.page, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
        .accessibilityIdentifier("story.tavern.plugins.xiaobaix.settings")
        .sheet(item: $activeScriptPlugin) { plugin in
            StoryInstalledPluginPanel(
                sessionID: sessionID, plugin: plugin, service: service, appearance: appearance,
                buttons: pluginMetadataMap[plugin.id]?.scriptButtons ?? [],
                reviewed: reviewedInstallations[plugin.id]
            )
        }
        .task {
            let revisions = StoryDeclarativePluginSettings.installationIDs
            let localSnapshot = await Task.detached(priority: .userInitiated) {
                let plugins = StoryDeclarativePluginSettings.loadAll()
                let metadata = StoryDeclarativePluginSettings.loadMetadataMap()
                let summaryModel = (try? StoryModelVault.loadSummaryConfiguration())?.model
                let textProfiles = ((try? StoryModelVault.listProfiles()) ?? []).filter {
                    $0.role == .chat || $0.role == .summary
                }.count
                return (plugins, metadata, summaryModel, textProfiles)
            }.value
            guard !Task.isCancelled else { return }
            guard revisions == StoryDeclarativePluginSettings.installationIDs else { return }
            reviewedInstallations = revisions
            importedPlugins = localSnapshot.0
            pluginMetadataMap = localSnapshot.1
            activeSummaryModelName = localSnapshot.2
            savedTextProfileCount = localSnapshot.3
            if let service {
                regexRules = (try? await service.storyRegexRules(sessionID: sessionID)) ?? []
                if let sessionID,
                   let sessions = try? await service.store.storySessions(),
                   let activeSession = sessions.first(where: { $0.id == sessionID }) {
                    sessionTitle = activeSession.bookTitle
                    effectiveGlobalPresetID = StoryPresetSelection.active(sessionPresetID: activeSession.presetID)
                } else {
                    effectiveGlobalPresetID = StoryPresetSelection.active(sessionPresetID: nil)
                }
            } else {
                effectiveGlobalPresetID = StoryPresetSelection.active(sessionPresetID: nil)
            }
        }
    }

    private var importedScriptsHostCard: some View {
        let scriptPlugins = importedPlugins.filter {
            $0.enabled && !($0.scriptSource?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
        return VStack(alignment: .leading, spacing: 10) {
            StoryFittingRow(spacing: 6) {
                Label("已导入脚本（ST-Host WebView）", systemImage: StorySafeSymbol.resolved("terminal.fill", fallback: "curlybraces"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("\(scriptPlugins.count) 项")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.secondary)
            }

            if scriptPlugins.isEmpty {
                Text("暂无已导入的可执行脚本插件，可在「酒馆工坊」导入第三方脚本后在此打开面板。")
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
            } else {
                ForEach(scriptPlugins) { plugin in
                    if !StoryTavernLibrary.isLibrary(plugin.id) {
                        StoryPluginSettingsLink(plugin: plugin, reviewed: reviewedInstallations[plugin.id],
                                                sessionID: sessionID, service: service, appearance: appearance)
                    }
                    StoryFittingRow(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(plugin.name)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(appearance.foreground)
                            if let buttons = pluginMetadataMap[plugin.id]?.scriptButtons, !buttons.isEmpty {
                                Text("按钮：\(buttons.joined(separator: "、"))")
                                    .font(.caption2)
                                    .foregroundStyle(appearance.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            guard reviewedInstallations[plugin.id] == StoryDeclarativePluginSettings.installationIDs[plugin.id],
                                  StoryDeclarativePluginSettings.mayOpen(plugin) else { return }
                            activeScriptPlugin = plugin
                        } label: {
                            Text("打开脚本面板")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(appearance.accent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(appearance.accentSoft.opacity(0.8), in: Capsule())
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(10)
                    .background(appearance.subtleSurface.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
        .padding(14)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    private var summaryModelStatusCard: some View {
        HStack(spacing: 8) {
            Image(systemName: "cpu")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(appearance.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text("摘要 / 辅助任务模型")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                Text(
                    activeSummaryModelName.map { "当前默认摘要模型：\($0)（已保存 \(savedTextProfileCount) 个可选文本模型）" }
                        ?? "未单独配置默认摘要模型（已保存 \(savedTextProfileCount) 个可选文本模型，可在「循环任务」各卡片独立指定）"
                )
                .font(.caption2)
                .foregroundStyle(appearance.secondary)
            }
            Spacer(minLength: 4)
        }
        .padding(14)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    private var vectorMemoryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: StorySafeSymbol.resolved("brain.head.profile", fallback: "person.crop.circle"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("向量记忆增强")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                    Text("检索历史剧情片段并按 Top-K 注入当前上下文")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                }
                Spacer(minLength: 4)
                Toggle("启用向量记忆", isOn: Binding(
                    get: { vectorMemoryEnabled },
                    set: { value in
                        vectorMemoryEnabled = value
                        if !value { StoryEmbeddingModelVault.useLocal() }
                    }
                ))
                    .labelsHidden()
                    .tint(appearance.accent)
            }

            if vectorMemoryEnabled {
                VStack(alignment: .leading, spacing: 6) {
                    Text("检索条数 (Top-K)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(appearance.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        ForEach(StoryVectorMemorySettings.topKOptions, id: \.self) { count in
                            Button(String(count)) { vectorMemoryTopK = count }
                                .buttonStyle(.bordered)
                                .tint(vectorMemoryTopK == count ? appearance.accent : appearance.secondary)
                        }
                        Spacer()
                        TextField("自定条数", value: $vectorMemoryTopK, format: .number)
                            .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                            .textFieldStyle(.roundedBorder)
                            .accessibilityLabel("召回条数")
                    }
                    LabeledContent("本机每段字数") {
                        TextField("字数", value: $vectorMemoryWindow, format: .number)
                            .keyboardType(.numberPad).multilineTextAlignment(.trailing)
                            .textFieldStyle(.roundedBorder)
                    }
                    .font(.subheadline)
                    if vectorMemoryTopK <= 0 || vectorMemoryWindow <= 0 {
                        Text("请填写正整数。未填或小于 1 的值会沿用默认条数 3 或默认字数 240。")
                            .font(.caption).foregroundStyle(appearance.sealAccent)
                    }
                    Text("本机按段搜索整幕正文、玩家发言和已存摘要，每幕取一处。远程嵌入只取获准的回复开头，不随本机字数改变。")
                        .font(.caption).foregroundStyle(appearance.secondary)
                }
            }
            StoryEmbeddingModelCard(appearance: appearance)
        }
        .padding(14)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }
}

@MainActor
private struct StoryXiaoBaiXRenderSectionCard: View {
    @AppStorage(StoryActionSuggestions.Presentation.key) private var actionPresentation = StoryActionSuggestions.Presentation.automatic
    let appearance: LibraryAppearance
    let reduceMotion: Bool
    @Binding var blockRenderEnabled: Bool
    @Binding var renderFloorLimit: Int
    @Binding var interactiveBridgeEnabled: Bool
    @Binding var immersiveTemplateEnabled: Bool
    @Binding var immersiveTemplateHTML: String
    @Binding var immersiveTemplatePattern: String

    private var primaryButtonForeground: Color {
        appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white
    }

    private var selectedFloorLimit: Int {
        StoryXiaoBaiXRuntimeSettings.normalizedRenderFloorLimit(renderFloorLimit)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("渲染交互")
                .font(.caption.weight(.semibold))
                .foregroundStyle(appearance.secondary)
                .padding(.horizontal, 4)

            VStack(alignment: .leading, spacing: 12) {
                toggleRow(
                    title: "前端代码块渲染",
                    subtitle: "按原布局显示正文中的网页和交互内容。长按可查看或复制源码。",
                    isOn: $blockRenderEnabled,
                    identifier: "story.tavern.xiaobaix.blockRender.toggle"
                )

                hairline

                floorLimitRow

                hairline

                toggleRow(
                    title: "交互脚本桥接",
                    subtitle: "允许网页内按钮调用 STscript('/sendas ...')、/setvar 与 /getvar",
                    isOn: $interactiveBridgeEnabled,
                    identifier: "story.tavern.xiaobaix.interactiveBridge.toggle",
                    disabled: !blockRenderEnabled
                )

                hairline

                VStack(alignment: .leading, spacing: 6) {
                    Text("原生行动选项").font(.subheadline.weight(.medium))
                    Picker("原生行动选项", selection: $actionPresentation) {
                        Text("自动").tag(StoryActionSuggestions.Presentation.automatic)
                        Text("与面板并列").tag(StoryActionSuggestions.Presentation.alongside)
                        Text("隐藏").tag(StoryActionSuggestions.Presentation.hidden)
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("story.tavern.actions.presentation")
                    Text("自动模式下，可交互网页已提供选项时收起原生栏。选择并列可从原文找回选项，点选后先填入草稿。")
                        .font(.caption).foregroundStyle(appearance.secondary)
                }

                hairline

                toggleRow(
                    title: "沉浸式模板渲染",
                    subtitle: "用自定义 HTML 模板和提取规则包裹正文中的结构化字段",
                    isOn: $immersiveTemplateEnabled,
                    identifier: "story.tavern.xiaobaix.template.toggle"
                )

                if immersiveTemplateEnabled {
                    templateEditors
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
                    .strokeBorder(appearance.edge.opacity(0.55), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityIdentifier("story.tavern.xiaobaix.render.card")
    }

    private var floorLimitRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                Text("渲染楼层上限")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(appearance.secondary)
                Spacer(minLength: 8)
                Text(selectedFloorLimit == 0 ? "全部楼层" : "最近 \(selectedFloorLimit) 层")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(appearance.secondary)
            }

            HStack(spacing: 6) {
                ForEach(StoryXiaoBaiXRuntimeSettings.renderFloorLimitOptions, id: \.self) { option in
                    floorOptionButton(option)
                }
            }
        }
        .opacity(blockRenderEnabled ? 1 : 0.5)
    }

    private func floorOptionButton(_ option: Int) -> some View {
        let isSelected = selectedFloorLimit == option
        let label = option == 0 ? "全部" : "\(option) 层"
        return Button {
            if reduceMotion {
                renderFloorLimit = option
            } else {
                withAnimation(.easeOut(duration: 0.16)) {
                    renderFloorLimit = option
                }
            }
        } label: {
            Text(label)
                .font(.caption.weight(isSelected ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(
                    isSelected
                        ? (blockRenderEnabled ? primaryButtonForeground : appearance.foreground)
                        : appearance.secondary
                )
                .frame(maxWidth: .infinity, minHeight: 30)
                .background(
                    isSelected
                        ? (blockRenderEnabled ? appearance.accent : appearance.subtleSurface)
                        : appearance.subtleSurface.opacity(0.6),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            isSelected && !blockRenderEnabled
                                ? appearance.edge.opacity(0.8)
                                : Color.clear,
                            lineWidth: 0.5
                        )
                }
        }
        .buttonStyle(.plain)
        .disabled(!blockRenderEnabled)
        .accessibilityIdentifier("story.tavern.xiaobaix.blockRender.floors.\(option)")
    }

    private var templateEditors: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("模板 HTML")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(appearance.secondary)
                    Spacer(minLength: 8)
                    if !immersiveTemplateHTML.isEmpty {
                        Button("清空") {
                            immersiveTemplateHTML = ""
                        }
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(appearance.secondary)
                        .buttonStyle(.plain)
                    }
                }

                TextField(
                    "例如：<div class=\"card\">[[状态]]</div>",
                    text: $immersiveTemplateHTML,
                    axis: .vertical
                )
                .font(.caption.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .lineLimit(3...6)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(minHeight: 72, alignment: .topLeading)
                .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(appearance.edge.opacity(0.6), lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
                .accessibilityIdentifier("story.tavern.xiaobaix.template.html")
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("数据提取正则（可选）")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(appearance.secondary)
                    Spacer(minLength: 8)
                    if !immersiveTemplatePattern.isEmpty {
                        Button("清空") {
                            immersiveTemplatePattern = ""
                        }
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(appearance.secondary)
                        .buttonStyle(.plain)
                    }
                }

                TextField(
                    "每行一条「字段=正则」，留空则自动识别 [标签]/JSON/键值",
                    text: $immersiveTemplatePattern,
                    axis: .vertical
                )
                .font(.caption.monospaced())
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .lineLimit(2...4)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(minHeight: 54, alignment: .topLeading)
                .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(appearance.edge.opacity(0.6), lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
                .accessibilityIdentifier("story.tavern.xiaobaix.template.pattern")
            }
        }
        .padding(.top, 2)
    }

    private func toggleRow(
        title: String,
        subtitle: String,
        isOn: Binding<Bool>,
        identifier: String,
        disabled: Bool = false
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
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

            Toggle("", isOn: isOn)
                .labelsHidden()
                .tint(appearance.accent)
                .disabled(disabled)
                .accessibilityLabel(title)
                .accessibilityIdentifier(identifier)
        }
        .opacity(disabled ? 0.5 : 1)
    }

    private var hairline: some View {
        Rectangle()
            .fill(appearance.edge.opacity(0.4))
            .frame(height: 0.5)
    }
}

@MainActor
private struct StoryXiaoBaiXVariablesSectionCard: View {
    let appearance: LibraryAppearance
    let reduceMotion: Bool
    @Binding var variableSystemEnabled: Bool
    @Binding var variableMode: String
    @Binding var variablePanelEnabled: Bool

    private var primaryButtonForeground: Color {
        appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white
    }

    private var selectedMode: String {
        StoryXiaoBaiXRuntimeSettings.normalizedVariableMode(variableMode)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("变量系统")
                .font(.caption.weight(.semibold))
                .foregroundStyle(appearance.secondary)
                .padding(.horizontal, 4)

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("启用变量系统")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(appearance.foreground)
                        Text("解析正文变量标签与宏（{{xbgetvar::...}} / /setvar），同步写入当前分支")
                            .font(.caption)
                            .foregroundStyle(appearance.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 8)

                    Toggle("", isOn: $variableSystemEnabled)
                        .labelsHidden()
                        .tint(appearance.accent)
                        .accessibilityLabel("启用变量系统")
                        .accessibilityIdentifier("story.tavern.xiaobaix.variables.toggle")
                }

                hairline

                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .center, spacing: 8) {
                        Text("变量引擎版本")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.secondary)
                        Spacer(minLength: 8)
                        Text(modeDescription(selectedMode))
                            .font(.caption2)
                            .foregroundStyle(appearance.secondary)
                    }

                    HStack(spacing: 6) {
                        ForEach(StoryXiaoBaiXRuntimeSettings.variableModeOptions, id: \.self) { mode in
                            variableModeButton(mode)
                        }
                    }
                }
                .opacity(variableSystemEnabled ? 1 : 0.5)

                hairline

                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("剧场变量状态卡片")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(appearance.foreground)
                        Text("在剧场中展示当前分支的变量快照卡片")
                            .font(.caption)
                            .foregroundStyle(appearance.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 8)

                    Toggle("", isOn: $variablePanelEnabled)
                        .labelsHidden()
                        .tint(appearance.accent)
                        .disabled(!variableSystemEnabled)
                        .accessibilityLabel("剧场变量状态卡片")
                        .accessibilityIdentifier("story.tavern.xiaobaix.variables.panel.toggle")
                }
                .opacity(variableSystemEnabled ? 1 : 0.5)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
                    .strokeBorder(appearance.edge.opacity(0.55), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityIdentifier("story.tavern.xiaobaix.variables.card")
    }

    private func variableModeButton(_ mode: String) -> some View {
        let isSelected = selectedMode == mode
        return Button {
            if reduceMotion {
                variableMode = mode
            } else {
                withAnimation(.easeOut(duration: 0.16)) {
                    variableMode = mode
                }
            }
        } label: {
            Text("v\(mode)")
                .font(.caption.weight(isSelected ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(
                    isSelected
                        ? (variableSystemEnabled ? primaryButtonForeground : appearance.foreground)
                        : appearance.secondary
                )
                .frame(maxWidth: .infinity, minHeight: 30)
                .background(
                    isSelected
                        ? (variableSystemEnabled ? appearance.accent : appearance.subtleSurface)
                        : appearance.subtleSurface.opacity(0.6),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            isSelected && !variableSystemEnabled
                                ? appearance.edge.opacity(0.8)
                                : Color.clear,
                            lineWidth: 0.5
                        )
                }
        }
        .buttonStyle(.plain)
        .disabled(!variableSystemEnabled)
        .accessibilityIdentifier("story.tavern.xiaobaix.variables.mode.\(mode)")
    }

    private func modeDescription(_ mode: String) -> String {
        switch mode {
        case "1.0": return "基础键值"
        case "2.0": return "嵌套对象"
        default: return "增量补丁与宏（推荐）"
        }
    }

    private var hairline: some View {
        Rectangle()
            .fill(appearance.edge.opacity(0.4))
            .frame(height: 0.5)
    }
}

@MainActor
private struct StoryXiaoBaiXRecurringSectionCard: View {
    let appearance: LibraryAppearance
    let reduceMotion: Bool
    @Binding var scheduledTasksEnabled: Bool
    @Binding var recurringAnalysisEnabled: Bool
    @Binding var recurringAnalysisInterval: Int
    @Binding var customAnalysisPrompt: String

    private var primaryButtonForeground: Color {
        appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white
    }

    private var selectedInterval: Int {
        StoryRecurringAnalysisSettings.normalizedInterval(recurringAnalysisInterval)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("循环任务")
                .font(.caption.weight(.semibold))
                .foregroundStyle(appearance.secondary)
                .padding(.horizontal, 4)

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("启用循环任务")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(appearance.foreground)
                        Text("总开关：控制预设与自定义周期任务，以及随预设附带的 `<<taskjs>>` 后台脚本（如动态切换破限/防标记节点、聊天切换同步与变量更新）。关闭后仅保留手动面板运行。")
                            .font(.caption)
                            .foregroundStyle(appearance.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: 8)

                    Toggle("启用循环任务", isOn: $scheduledTasksEnabled)
                        .labelsHidden()
                        .tint(appearance.accent)
                        .accessibilityLabel("启用循环任务")
                        .accessibilityIdentifier("story.tavern.xiaobaix.scheduledTasks.toggle")
                }

                hairline

                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("后台剧情分析")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(appearance.foreground)
                        Text("按幕数间隔自动整理摘要与世界书")
                            .font(.caption)
                            .foregroundStyle(appearance.secondary)
                    }

                    Spacer(minLength: 8)

                    Toggle("", isOn: $recurringAnalysisEnabled)
                        .labelsHidden()
                        .tint(appearance.accent)
                        .accessibilityLabel("后台剧情分析")
                        .accessibilityIdentifier("story.tavern.recurringAnalysis.toggle")
                }

                hairline

                HStack(alignment: .center, spacing: 8) {
                    Text("触发间隔")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(appearance.secondary)

                    Spacer(minLength: 8)

                    HStack(spacing: 6) {
                        ForEach(StoryRecurringAnalysisSettings.intervalOptions, id: \.self) { interval in
                            intervalButton(interval)
                        }
                    }
                }

                hairline

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("自定义分析任务提示词（可选）")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.secondary)
                        Spacer(minLength: 8)
                        if !customAnalysisPrompt.isEmpty {
                            Button("恢复默认") {
                                customAnalysisPrompt = ""
                            }
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(appearance.secondary)
                            .buttonStyle(.plain)
                        }
                    }

                    TextField(
                        "留空则使用通用摘要与世界书整理指令",
                        text: $customAnalysisPrompt,
                        axis: .vertical
                    )
                    .font(.caption)
                    .lineLimit(2...5)
                    .disabled(!recurringAnalysisEnabled)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(minHeight: 62, alignment: .topLeading)
                    .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(appearance.edge.opacity(0.6), lineWidth: 0.5)
                            .allowsHitTesting(false)
                    }
                    .accessibilityIdentifier("story.tavern.recurringAnalysis.customPrompt")
                }
                .opacity(recurringAnalysisEnabled ? 1 : 0.5)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
                    .strokeBorder(appearance.edge.opacity(0.55), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityIdentifier("story.tavern.recurringAnalysis.card")
    }

    private func intervalButton(_ interval: Int) -> some View {
        let isSelected = selectedInterval == interval
        return Button {
            if reduceMotion {
                recurringAnalysisInterval = interval
            } else {
                withAnimation(.easeOut(duration: 0.16)) {
                    recurringAnalysisInterval = interval
                }
            }
        } label: {
            Text("每 \(interval) 幕")
                .font(.caption.weight(isSelected ? .semibold : .medium).monospacedDigit())
                .foregroundStyle(
                    isSelected
                        ? (recurringAnalysisEnabled ? primaryButtonForeground : appearance.foreground)
                        : appearance.secondary
                )
                .padding(.horizontal, 10)
                .frame(minHeight: 30)
                .background(
                    isSelected
                        ? (recurringAnalysisEnabled ? appearance.accent : appearance.subtleSurface)
                        : appearance.subtleSurface.opacity(0.6),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            isSelected && !recurringAnalysisEnabled
                                ? appearance.edge.opacity(0.8)
                                : Color.clear,
                            lineWidth: 0.5
                        )
                }
        }
        .buttonStyle(.plain)
        .disabled(!recurringAnalysisEnabled)
        .opacity(recurringAnalysisEnabled ? 1 : 0.5)
        .accessibilityIdentifier("story.tavern.recurringAnalysis.interval.\(interval)")
    }

    private var hairline: some View {
        Rectangle()
            .fill(appearance.edge.opacity(0.4))
            .frame(height: 0.5)
    }
}

@MainActor
private struct StoryXiaoBaiXToolModeSectionCard: View {
    let appearance: LibraryAppearance
    @Binding var toolModeEnabled: Bool
    @AppStorage(StoryModelTransport.toolRoundBudgetKey) private var toolBudget = StoryModelTransport.initialToolRoundBudget

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("工具调用")
                .font(.caption.weight(.semibold))
                .foregroundStyle(appearance.secondary)
                .padding(.horizontal, 4)

            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("工具调用模式")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                    Text("允许 OpenAI 聊天补全和 Gemini 原生模型读写当前分支的变量与世界书。工具续调可能产生额外费用。使用文本补全时请关闭此项。")
                        .font(.caption)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                Toggle("", isOn: $toolModeEnabled)
                    .labelsHidden()
                    .tint(appearance.accent)
                    .accessibilityLabel("工具调用模式")
                    .accessibilityIdentifier("story.tavern.toolMode.toggle")
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
                    .strokeBorder(appearance.edge.opacity(0.55), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
            VStack(alignment: .leading, spacing: 6) {
                StoryFittingRow {
                    Text("工具续调轮数")
                    TextField("轮数", value: Binding(
                        get: { toolBudget },
                        set: { if $0 >= 0 { toolBudget = $0 } }
                    ), format: .number)
                        .keyboardType(.numberPad)
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel("每次生成可追加的模型请求轮数")
                        .accessibilityIdentifier("story.tavern.toolMode.budget")
                }
                Text("每轮可能额外计费。默认追加 4 轮，可自定轮数。填 0 时持续至模型结束、手动停止或达到模型总超时。")
                    .font(.caption).foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius))
        }
        .accessibilityIdentifier("story.tavern.toolMode.card")
    }
}

// MARK: - WorldBook Editor Sheet

@MainActor
private struct StoryWorldBookEditorSheet: View {
    let appearance: LibraryAppearance
    let sessionID: UUID?
    let existing: StoryWorldBookRecord?
    let onSave: (StoryWorldBookRecord, String?) async throws -> Void

    @State private var groupNameText: String
    @State private var keywordsText: String
    @State private var constant: Bool
    @State private var priority: Int
    @State private var position: StoryWorldBook.Position
    @State private var content: String
    @State private var enabled: Bool
    @State private var isSaving = false
    @State private var errorMessage: String?

    @Environment(\.dismiss) private var dismiss

    init(
        appearance: LibraryAppearance,
        sessionID: UUID?,
        existing: StoryWorldBookRecord? = nil,
        existingGroupName: String? = nil,
        onSave: @escaping (StoryWorldBookRecord, String?) async throws -> Void
    ) {
        self.appearance = appearance
        self.sessionID = sessionID
        self.existing = existing
        self.onSave = onSave
        self._groupNameText = State(initialValue: existingGroupName ?? existing?.groupName ?? "")
        self._keywordsText = State(initialValue: existing?.keywords.joined(separator: ", ") ?? "")
        self._constant = State(initialValue: existing?.constant ?? false)
        self._priority = State(initialValue: existing?.priority ?? 0)
        self._position = State(initialValue: existing?.position ?? .beforeHistory)
        self._content = State(initialValue: existing?.content ?? "")
        self._enabled = State(initialValue: existing?.enabled ?? true)
    }

    private var canSave: Bool {
        !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSaving
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("分组名称（可选）", text: $groupNameText)
                        .foregroundStyle(appearance.foreground)
                        .accessibilityIdentifier("story.tavern.worldbook.editor.groupName")

                    Toggle("常驻注入", isOn: $constant)
                        .tint(appearance.accent)

                    if !constant {
                        TextField("关键词（逗号或换行分隔）", text: $keywordsText)
                            .foregroundStyle(appearance.foreground)
                    }

                    Stepper("优先级：\(priority)", value: $priority, in: -100...999)

                    Picker("注入位置", selection: $position) {
                        Text("预设前").tag(StoryWorldBook.Position.beforePreset)
                        Text("预设后").tag(StoryWorldBook.Position.afterPreset)
                        Text("历史前").tag(StoryWorldBook.Position.beforeHistory)
                        Text("历史后").tag(StoryWorldBook.Position.afterHistory)
                    }

                    Toggle("启用", isOn: $enabled)
                        .tint(appearance.accent)
                } header: {
                    Text("触发条件").foregroundStyle(appearance.secondary)
                }
                .listRowBackground(appearance.surface)

                Section {
                    TextEditor(text: $content)
                        .frame(minHeight: 140)
                        .foregroundStyle(appearance.foreground)
                        .scrollContentBackground(.hidden)
                } header: {
                    Text("条目内容").foregroundStyle(appearance.secondary)
                }
                .listRowBackground(appearance.surface)

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(appearance.sealAccent)
                    }
                    .listRowBackground(appearance.surface)
                }
            }
            .scrollContentBackground(.hidden)
            .background(appearance.page.ignoresSafeArea())
            .tint(appearance.accent)
            .storyKeyboardDismissible()
            .navigationTitle(existing == nil ? "新增世界书条目" : "编辑世界书条目")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .foregroundStyle(appearance.secondary)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        submit()
                    }
                    .foregroundStyle(appearance.accent)
                    .disabled(!canSave)
                }
            }
        }
    }

    private func submit() {
        let trimmedContent = content == existing?.content ? content : content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSave else { return }

        let parsedKeywords: [String]
        if let existing, keywordsText == existing.keywords.joined(separator: ", ") {
            parsedKeywords = existing.keywords
        } else { parsedKeywords = StoryWorldBook.splitKeywords(keywordsText) }

        let normalizedGroupName = StoryWorldBookGroupSettings.normalizedGroupName(groupNameText)

        let record = StoryWorldBookRecord(
            id: existing?.id ?? UUID().uuidString,
            sessionID: existing == nil ? sessionID : existing?.sessionID.flatMap(UUID.init(uuidString:)),
            keywords: parsedKeywords,
            content: trimmedContent,
            constant: constant,
            priority: priority,
            scanDepth: existing?.scanDepth ?? 4,
            position: position,
            enabled: enabled,
            groupName: normalizedGroupName,
            spoilerGuard: existing?.spoilerGuard ?? false
        )

        isSaving = true
        errorMessage = nil
        Task { @MainActor in
            defer { isSaving = false }
            do {
                try await onSave(record, normalizedGroupName)
                dismiss()
            } catch {
                errorMessage = "保存失败：\(error.localizedDescription)"
            }
        }
    }
}

// MARK: - Regex Editor Sheet

@MainActor
private struct StoryRegexEditorSheet: View {
    let appearance: LibraryAppearance
    let sessionID: UUID?
    var existing: StoryRegexRecord? = nil
    let onSave: (StoryRegexRecord) async throws -> Void

    @State private var name: String
    @State private var pattern: String
    @State private var replacement: String
    @State private var stage: StoryRegexPipeline.Stage
    @State private var priority: Int
    @State private var enabled: Bool
    @State private var isGlobalScope: Bool
    @State private var isSaving = false
    @State private var errorMessage: String?

    @Environment(\.dismiss) private var dismiss

    init(
        appearance: LibraryAppearance,
        sessionID: UUID?,
        existing: StoryRegexRecord? = nil,
        onSave: @escaping (StoryRegexRecord) async throws -> Void
    ) {
        self.appearance = appearance
        self.sessionID = sessionID
        self.existing = existing
        self.onSave = onSave
        _name = State(initialValue: existing?.name ?? "")
        _pattern = State(initialValue: existing?.pattern ?? "")
        _replacement = State(initialValue: existing?.replacement ?? "")
        _stage = State(initialValue: existing?.stage ?? .display)
        _priority = State(initialValue: existing?.priority ?? 0)
        _enabled = State(initialValue: existing?.enabled ?? true)
        _isGlobalScope = State(initialValue: existing != nil ? (existing?.sessionID == nil) : (sessionID == nil))
    }

    private var canSave: Bool {
        !pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSaving
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("规则名称", text: $name)
                        .foregroundStyle(appearance.foreground)

                    if sessionID != nil, existing == nil {
                        Picker("作用范围", selection: $isGlobalScope) {
                            Text("全局（所有故事）").tag(true)
                            Text("仅当前故事").tag(false)
                        }
                        .pickerStyle(.segmented)
                    }

                    Picker("作用阶段", selection: $stage) {
                        Text("仅展示").tag(StoryRegexPipeline.Stage.display)
                        Text("历史提示词").tag(StoryRegexPipeline.Stage.promptHistory)
                        Text("永久源码改写").tag(StoryRegexPipeline.Stage.source)
                    }

                    Stepper("优先级：\(priority)", value: $priority, in: -100...999)

                    Toggle("启用", isOn: $enabled)
                        .tint(appearance.accent)
                } header: {
                    Text("规则信息").foregroundStyle(appearance.secondary)
                }
                .listRowBackground(appearance.surface)

                Section {
                    TextField("正则表达式", text: $pattern)
                        .font(.footnote.monospaced())
                        .foregroundStyle(appearance.foreground)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)

                    TextField("替换串（留空即删除）", text: $replacement)
                        .font(.footnote.monospaced())
                        .foregroundStyle(appearance.foreground)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                } header: {
                    Text("表达式与替换").foregroundStyle(appearance.secondary)
                }
                .listRowBackground(appearance.surface)

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(appearance.sealAccent)
                    }
                    .listRowBackground(appearance.surface)
                }
            }
            .scrollContentBackground(.hidden)
            .background(appearance.page.ignoresSafeArea())
            .tint(appearance.accent)
            .storyKeyboardDismissible()
            .navigationTitle(existing == nil ? "新增正则规则" : "编辑正则规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .foregroundStyle(appearance.secondary)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        submit()
                    }
                    .disabled(!canSave)
                }
            }
        }
    }

    private func submit() {
        let trimmedPattern = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPattern.isEmpty else { return }

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedSessionID: UUID? = {
            if let existing { return existing.sessionID.flatMap(UUID.init(uuidString:)) }
            return isGlobalScope ? nil : sessionID
        }()
        let record = StoryRegexRecord(
            id: existing?.id ?? UUID().uuidString,
            sessionID: resolvedSessionID,
            name: trimmedName.isEmpty ? "未命名规则" : trimmedName,
            pattern: trimmedPattern,
            replacement: replacement,
            stage: stage,
            priority: priority,
            enabled: enabled
        )

        isSaving = true
        errorMessage = nil
        Task { @MainActor in
            defer { isSaving = false }
            do {
                try await onSave(record)
                dismiss()
            } catch {
                errorMessage = "正则表达式无效或保存失败：\(error.localizedDescription)"
            }
        }
    }
}

// MARK: - Quick Action Editor Sheet

@MainActor
private struct StoryQuickActionEditorSheet: View {
    let appearance: LibraryAppearance
    let onSave: (StoryQuickAction) -> Void

    @State private var title = ""
    @State private var draftText = ""
    @State private var variableUpdates: [String: String] = [:]
    @State private var pendingVarKey = ""
    @State private var pendingVarValue = ""

    @Environment(\.dismiss) private var dismiss

    private var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedDraftText: String {
        draftText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedPendingKey: String {
        pendingVarKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasAnyPayload: Bool {
        !trimmedDraftText.isEmpty || !variableUpdates.isEmpty || !trimmedPendingKey.isEmpty
    }

    private var canSave: Bool {
        !trimmedTitle.isEmpty && hasAnyPayload
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("例如：环顾四周 / 查探线索", text: $title)
                        .foregroundStyle(appearance.foreground)
                        .accessibilityIdentifier("story.tavern.quickAction.editor.title")
                } header: {
                    Text("动作名称").foregroundStyle(appearance.secondary)
                }
                .listRowBackground(appearance.surface)

                Section {
                    TextEditor(text: $draftText)
                        .frame(minHeight: 96)
                        .foregroundStyle(appearance.foreground)
                        .scrollContentBackground(.hidden)
                        .accessibilityIdentifier("story.tavern.quickAction.editor.draft")
                } header: {
                    Text("填入草稿文本（可选）").foregroundStyle(appearance.secondary)
                } footer: {
                    Text("在剧场点击该快捷动作时，仅将文本填入可编辑输入框，绝不自动发送请求。")
                        .foregroundStyle(appearance.secondary)
                }
                .listRowBackground(appearance.surface)

                Section {
                    ForEach(variableUpdates.keys.sorted(), id: \.self) { key in
                        HStack(spacing: 8) {
                            Text(key)
                                .font(.footnote.monospaced().weight(.medium))
                                .foregroundStyle(appearance.secondary)
                            Text("=")
                                .font(.footnote.monospaced())
                                .foregroundStyle(appearance.secondary)
                            Text(variableUpdates[key] ?? "")
                                .font(.footnote.monospaced())
                                .foregroundStyle(appearance.foreground)
                            Spacer(minLength: 4)
                            Button(role: .destructive) {
                                variableUpdates.removeValue(forKey: key)
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(appearance.sealAccent)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("移除变量 \(key)")
                        }
                    }

                    HStack(spacing: 8) {
                        TextField("变量名", text: $pendingVarKey)
                            .font(.footnote.monospaced())
                            .foregroundStyle(appearance.foreground)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                        TextField("变量值", text: $pendingVarValue)
                            .font(.footnote.monospaced())
                            .foregroundStyle(appearance.foreground)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                        Button("添加") {
                            commitPendingVariable()
                        }
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                        .disabled(trimmedPendingKey.isEmpty)
                    }
                } header: {
                    Text("同步更新分支变量（可选）").foregroundStyle(appearance.secondary)
                } footer: {
                    Text("留空只填草稿。设置后可先预览变量变化，确认后写入当前分支。")
                        .foregroundStyle(appearance.secondary)
                }
                .listRowBackground(appearance.surface)
            }
            .scrollContentBackground(.hidden)
            .background(appearance.page.ignoresSafeArea())
            .tint(appearance.accent)
            .storyKeyboardDismissible()
            .navigationTitle("新增快捷动作")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .foregroundStyle(appearance.secondary)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        submit()
                    }
                    .foregroundStyle(appearance.accent)
                    .disabled(!canSave)
                    .accessibilityIdentifier("story.tavern.quickAction.editor.save")
                }
            }
        }
    }

    private func commitPendingVariable() {
        let key = trimmedPendingKey
        guard !key.isEmpty else { return }
        variableUpdates[key] = pendingVarValue.trimmingCharacters(in: .whitespacesAndNewlines)
        pendingVarKey = ""
        pendingVarValue = ""
    }

    private func submit() {
        guard !trimmedTitle.isEmpty else { return }
        if !trimmedPendingKey.isEmpty {
            commitPendingVariable()
        }
        let finalDraft: String? = trimmedDraftText.isEmpty ? nil : trimmedDraftText
        guard finalDraft != nil || !variableUpdates.isEmpty else { return }
        let action = StoryQuickAction(
            title: trimmedTitle,
            draftText: finalDraft,
            variableUpdates: variableUpdates
        )
        onSave(action)
        dismiss()
    }
}

// MARK: - Remote Plugin Install Sheet

@MainActor
private struct StoryRemotePluginInstallSheet: View {
    let appearance: LibraryAppearance
    let offer: StoryPluginWorkshopOffer?
    let onInstalled: ([StoryRemotePluginInstallResult], Bool) throws -> Void
    @AppStorage(StoryDeclarativePluginSettings.enableNewKey) private var enableNew = true
    @State private var urlText: String

    init(appearance: LibraryAppearance, offer: StoryPluginWorkshopOffer? = nil,
         onInstalled: @escaping ([StoryRemotePluginInstallResult], Bool) throws -> Void) {
        self.appearance = appearance
        self.offer = offer
        self.onInstalled = onInstalled
        _urlText = State(initialValue: offer?.suggestion ?? "")
    }

    @FocusState private var editingAddress: Bool
    @State private var isInstalling = false
    @State private var errorMessage: String?
    @State private var installGeneration = UUID()
    @State private var installTask: Task<Void, Never>?

    @Environment(\.dismiss) private var dismiss

    private var primaryButtonForeground: Color {
        appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white
    }

    private var trimmedURL: String {
        urlText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canInstall: Bool {
        !trimmedURL.isEmpty && !isInstalling
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if offer != nil {
                        Label(StoryTavernOpenPermissions.isEnabled()
                              ? "链接由当前扩展建议。点安装后将自动下载并启用。"
                              : "链接由当前扩展建议。请核对来源，点安装后才会下载。新插件需在工坊手动启用。",
                              systemImage: "link")
                            .font(.callout)
                            .foregroundStyle(appearance.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        StoryNewPluginChoice(enableNew: $enableNew)
                            .disabled(isInstalling)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        StoryFittingRow {
                            HStack(spacing: 10) {
                                YueSeal(systemImage: "link", appearance: appearance, selected: editingAddress, size: 34)
                                Text("扩展地址")
                                    .font(.headline)
                                    .foregroundStyle(appearance.foreground)
                            }

                            HStack(spacing: 12) {
                                if !urlText.isEmpty && !isInstalling {
                                    Button {
                                        urlText = ""
                                        errorMessage = nil
                                    } label: {
                                        Text("清空").frame(minWidth: 44, minHeight: 44)
                                    }
                                    .foregroundStyle(appearance.secondary)
                                    .yueRevealTransition()
                                }

                                Button(action: pasteFromClipboard) {
                                    Label("粘贴", systemImage: StorySafeSymbol.resolved("doc.on.clipboard", fallback: "doc.on.doc"))
                                        .foregroundStyle(appearance.accent)
                                        .frame(minHeight: 44)
                                }
                                .disabled(isInstalling)
                                .accessibilityIdentifier("story.tavern.plugins.remoteInstall.paste")
                            }
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .font(.subheadline.weight(.semibold))
                            .buttonStyle(YuePressStyle())
                            .yueMotion(value: urlText.isEmpty)
                        }

                        TextField("https://example.com/plugin.json", text: $urlText)
                            .font(.footnote.monospaced())
                            .focused($editingAddress)
                            .foregroundStyle(appearance.foreground)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .submitLabel(.go)
                            .disabled(isInstalling)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(appearance.subtleSurface.opacity(0.7), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(appearance.edge.opacity(0.6), lineWidth: 0.5)
                                    .allowsHitTesting(false)
                            }
                            .onSubmit {
                                if canInstall {
                                    startInstall()
                                }
                            }
                            .accessibilityIdentifier("story.tavern.plugins.remoteInstall.urlField")

                        Text("支持直接粘贴 GitHub 公开仓库（如兼容酒馆脚本扩展）、分支/提交及 .json / .js 直链。GitHub 仓库会自动走归档包单次极速拉取，并与阅境内置宿主自动去重协同，无需手动调整。")
                            .font(.caption)
                            .foregroundStyle(appearance.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .yuePaper(appearance, selected: editingAddress)

                    if let errorMessage {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(appearance.sealAccent)
                                .padding(.top, 1)
                                .accessibilityHidden(true)
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(appearance.foreground)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(appearance.sealSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(appearance.sealAccent.opacity(0.35), lineWidth: 0.5)
                                .allowsHitTesting(false)
                        }
                        .accessibilityIdentifier("story.tavern.plugins.remoteInstall.error")
                        .yueRevealTransition()
                    }

                    if isInstalling {
                        HStack(spacing: 10) {
                            ProgressView()
                                .tint(appearance.accent)
                            Text("正在拉取扩展描述并静态映射…")
                                .font(.footnote)
                                .foregroundStyle(appearance.secondary)
                            Spacer(minLength: 8)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
                                .strokeBorder(appearance.edge.opacity(0.55), lineWidth: 0.5)
                                .allowsHitTesting(false)
                        }
                        .accessibilityIdentifier("story.tavern.plugins.remoteInstall.progress")
                        .yueRevealTransition()
                    }

                    if isInstalling {
                        Button {
                            cancelInstall()
                        } label: {
                            Text("取消安装")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(AppControlButtonStyle(
                            foreground: appearance.sealAccent,
                            surface: appearance.sealSoft,
                            border: appearance.sealAccent.opacity(0.32),
                            cornerRadius: 12
                        ))
                        .accessibilityIdentifier("story.tavern.plugins.remoteInstall.cancelTask")
                    } else {
                        Button {
                            startInstall()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: "icloud.and.arrow.down")
                                    .font(.footnote.weight(.semibold))
                                Text(offer == nil && enableNew ? "安装并启用新插件" : "拉取并安装")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(AppControlButtonStyle(
                            foreground: primaryButtonForeground,
                            surface: appearance.accent,
                            cornerRadius: 12
                        ))
                        .disabled(!canInstall)
                        .opacity(canInstall ? 1.0 : 0.5)
                        .accessibilityIdentifier("story.tavern.plugins.remoteInstall.submit")
                    }
                }
                .yueMotion(value: isInstalling)
                .yueMotion(value: errorMessage != nil)
                .padding(.horizontal, LibraryAppearance.horizontalInset)
                .padding(.top, 14)
                .padding(.bottom, 28)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(appearance.page.ignoresSafeArea())
            .foregroundStyle(appearance.foreground)
            .tint(appearance.accent)
            .storyKeyboardDismissible()
            .navigationTitle("通过 URL 安装扩展")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(appearance.page, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        cancelInstall()
                        dismiss()
                    }
                    .font(AppVisualStyle.actionFont)
                    .foregroundStyle(appearance.secondary)
                    .accessibilityIdentifier("story.tavern.plugins.remoteInstall.close")
                }
            }
        }
        .onDisappear {
            cancelInstall()
        }
        .accessibilityIdentifier("story.tavern.plugins.remoteInstall.sheet")
    }

    private func pasteFromClipboard() {
        guard let pasted = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              !pasted.isEmpty else {
            errorMessage = "剪贴板中没有可用的文本链接。"
            return
        }
        urlText = pasted
        errorMessage = nil
    }

    private func cancelInstall() {
        installGeneration = UUID()
        installTask?.cancel()
        installTask = nil
        isInstalling = false
    }

    private func startInstall() {
        let targetURL = trimmedURL
        guard !targetURL.isEmpty, !isInstalling else { return }
        let enableOnInstall = (offer == nil && enableNew) || (offer != nil && StoryTavernOpenPermissions.isEnabled())
        let generation = UUID()
        installGeneration = generation
        installTask?.cancel()
        isInstalling = true
        errorMessage = nil

        installTask = Task { @MainActor in
            defer {
                if installGeneration == generation {
                    isInstalling = false
                    installTask = nil
                }
            }
            do {
                try Task.checkCancellation()
                try offer?.authorize()
                let results = try await StoryTavernRemoteInstaller.prepareForURLInstallation(
                    from: targetURL,
                    useArchiveFastPath: true
                )
                guard !Task.isCancelled, installGeneration == generation else { return }
                try offer?.authorize()
                guard !results.isEmpty else { throw URLError(.cannotDecodeContentData) }
                try onInstalled(results, enableOnInstall && enableNew)
                if let offer { offer.complete(true) } else { dismiss() }
            } catch is StoryPluginCommandIssue {
                errorMessage = "原故事面板已关闭或正在处理其他操作，未安装。请重新打开安装页。"
            } catch is CancellationError {
                return
            } catch let urlError as URLError where urlError.code == .cancelled {
                return
            } catch {
                guard !Task.isCancelled, installGeneration == generation else { return }
                errorMessage = localizedInstallError(error)
            }
        }
    }

    private func localizedInstallError(_ error: Error) -> String {
        if let fetchError = error as? StoryPluginRemoteFetchError {
            return fetchError.localizedDescription
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .badURL, .unsupportedURL:
                return "链接格式不受支持，请输入有效的 http/https GitHub 仓库地址或直链。"
            case .dataLengthExceedsMaximum:
                return "文件或插件资源总量超过当前 64 MiB 缓冲区，未安装。"
            case .badServerResponse, .fileDoesNotExist:
                return "远端返回异常或未找到 manifest.json / 插件文件，请检查链接是否有效或已过期。"
            case .cannotDecodeContentData:
                return "远端文件不是有效的 UTF-8 文本，无法解析。"
            case .timedOut:
                return "网络请求超时（60s），请检查网络连接或先下载到本地 JSON 后再导入。"
            case .notConnectedToInternet, .networkConnectionLost:
                return "当前网络不可用，请联网后重试。"
            default:
                return "下载扩展失败：\(urlError.localizedDescription)"
            }
        }
        if error is DecodingError {
            return "未能识别远端文件格式，请确认指向声明式插件 JSON、酒馆助手脚本包或 manifest.json。"
        }
        return "安装失败：\(error.localizedDescription)"
    }
}

// MARK: - Shared Plugin Compatibility & Execution Receipt Views

@MainActor
struct StoryPluginCompatibilityBadgePill: View {
    let tier: StoryPluginCompatibilityTier
    let appearance: LibraryAppearance

    var body: some View {
        let bridgeActive = StoryPluginBridgeSettings.isVirtualFetchBridgeActive()
        let colors: (fg: Color, bg: Color) = {
            switch tier {
            case .nativeDeclarative:
                return (appearance.accent, appearance.accentSoft)
            case .scriptHostCompatible:
                return (appearance.accent, appearance.accent.opacity(0.12))
            case .partialWithBrowserNetworkHook:
                return bridgeActive
                    ? (appearance.accent, appearance.accent.opacity(0.12))
                    : (appearance.sealAccent, appearance.sealSoft)
            case .browserHostOnly:
                return (appearance.secondary, appearance.subtleSurface)
            }
        }()
        return Text(tier.resolvedBadgeTitle(virtualBridgeActive: bridgeActive))
            .font(.caption2.weight(.semibold))
            .foregroundStyle(colors.fg)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(colors.bg, in: RoundedRectangle(cornerRadius: 9))
    }
}

@MainActor
struct StoryWorkshopRunSummary: View {
    let sessionID: UUID
    let presetName: String?
    let enabledCount: Int
    let appearance: LibraryAppearance
    @ObservedObject var logs = StoryPluginExecutionLogCenter.shared

    var body: some View {
        let latest = logs.entries.first { $0.sessionID == sessionID && $0.phase != .importCheck }
        VStack(alignment: .leading, spacing: 8) {
            Label("本局运行", systemImage: "waveform.path.ecg").font(.headline)
            Text("预设 · \(presetName ?? "未指定")").fixedSize(horizontal: false, vertical: true)
            Text("已启用 \(enabledCount) 个扩展 · 启用不代表本轮已执行")
                .font(.caption).foregroundStyle(appearance.secondary)
            if let latest {
                StoryPluginLatestRunReceiptLine(entry: latest, appearance: appearance)
            } else {
                Text("本局还没有执行回执").font(.caption).foregroundStyle(appearance.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(appearance.accentSoft, in: RoundedRectangle(cornerRadius: 14))
    }
}

@MainActor
struct StoryPluginRunDetail: View {
    let plugin: StoryDeclarativePluginSpec
    let sessionID: UUID?
    let appearance: LibraryAppearance
    @ObservedObject var logs = StoryPluginExecutionLogCenter.shared

    var body: some View {
        let key = StoryPluginExecutionEntry.browserKey(for: plugin.id)
        let recent = logs.entries.filter { entry in
            (entry.pluginID == plugin.id || entry.pluginID == key) && entry.phase != .importCheck &&
                (sessionID == nil || entry.sessionID == sessionID)
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                StoryConfigGroupCard(title: sessionID == nil ? "跨局记录" : "本局运行", appearance: appearance) {
                    VStack(alignment: .leading, spacing: 10) {
                        Label(plugin.enabled ? "已启用" : "已停用", systemImage: plugin.enabled ? "checkmark.circle" : "pause.circle")
                        if let latest = recent.first {
                            Text("最近阶段 · \(latest.phase.title)")
                            Text(latest.receiptSummary).font(.footnote).foregroundStyle(appearance.secondary)
                        } else {
                            Text("暂无执行回执，尚不能确认生效。")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                }
                if let sessionID {
                    StorySharedNetworkReceipt(sessionID: sessionID, appearance: appearance)
                }
                Text("最近执行").font(.headline)
                ForEach(recent.prefix(12)) { entry in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.timestamp, style: .time).font(.caption2).foregroundStyle(appearance.secondary)
                        StoryPluginLatestRunReceiptLine(entry: entry, appearance: appearance)
                    }
                }
                DisclosureGroup("高级详情") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("工具 \(plugin.tools.count) · 规则 \(plugin.rules.count)")
                        if let latest = recent.first {
                            Text("执行引擎 · \(latest.engine.title)")
                            if let issue = latest.scriptIssue { Text(issue.summary) }
                        }
                        Text("故障信息只保留来源、阶段和错误类别。")
                    }
                    .font(.caption).frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 10)
                }
            }.padding()
        }
        .background(appearance.page.ignoresSafeArea())
        .foregroundStyle(appearance.foreground)
        .navigationTitle(plugin.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Only fixed labels, timing and counts; never interpolate JS exceptions, payloads or endpoints.
private extension StoryPluginExecutionEntry {
    var receiptSummary: String {
        if let browserNotice { return browserNotice }
        guard let receipt = networkReceipt else {
            if pluginID == "virtual-fetch-bridge" { return "网络链路 · 旧记录，统计 —" }
            let counts = [("注入", promptInjectionsCount), ("变量", variableUpdatesCount), ("工具", toolCallsCount),
                          ("预设", presetChangesCount), ("楼层", messageEditsCount)]
                .filter { $0.1 > 0 }.map { "\($0.0) \($0.1)" }
            let effect = counts.isEmpty ? "未记录独立改动" : counts.joined(separator: " · ")
            let label = status == .noOp ? "阶段结束" : status.title
            return "宿主事件 · \(phase.title) · \(label) · \(effect)"
        }
        let stages = receipt.stages
        if let attempt = receipt.attempt {
            var parts = ["网络链路 · 尝试 \(attempt)"]
            if let change = receipt.comparison {
                parts.append(change.bodyChanged ? "请求体有变" : "请求体未变")
                if let before = change.messagesBefore, let after = change.messagesAfter {
                    parts.append("消息 \(before)→\(after) 条")
                } else { parts.append("消息 —") }
                if let delta = change.netTextCharsDelta {
                    parts.append("文本净变化 \(delta > 0 ? "+" : "")\(delta) 字")
                } else { parts.append("文本净变化 —") }
                parts.append(change.parametersChanged ? "参数有变" : "参数未变")
            } else { parts.append("请求体回退 · 统计 —") }
            if stages.contains(.responseReceived) { parts.append("收到响应头") }
            if status == .failed { parts.append("请求未完成") }
            return parts.joined(separator: " · ")
        }
        let entered = stages.contains(.enteredBackendBridge)
        if stages.contains(.responseParsed) {
            return entered ? "网络链路 · 已进入后端桥 · 回复已解析" : "网络链路 · 插件自行返回 · 未进入后端桥"
        }
        return entered ? "网络链路 · 后端桥处理未完成" : "网络链路 · 未进入后端桥 · 已回退或中止"
    }
}

@MainActor
struct StorySharedNetworkReceipt: View {
    let sessionID: UUID
    let appearance: LibraryAppearance
    @ObservedObject var logs = StoryPluginExecutionLogCenter.shared
    var body: some View {
        let latest = logs.entries.first { $0.sessionID == sessionID && $0.networkReceipt != nil }
        let attempt = logs.entries.first { $0.sessionID == sessionID && $0.networkReceipt?.attempt != nil }
        VStack(alignment: .leading, spacing: 5) {
            Text("本局共享链路 · 不归因于单个插件").font(.caption.weight(.semibold))
            Text(latest?.receiptSummary ?? "网络链路 · —")
            if let attempt, let latest, latest.networkReceipt?.stages.contains(.enteredBackendBridge) == true,
               latest.id != attempt.id {
                StoryFittingRow(spacing: 6, stackedSpacing: 2) {
                    Text("最近后端尝试 · \(attempt.receiptSummary)")
                    Text("\(attempt.durationMs) ms").monospacedDigit()
                }
            }
        }
        .font(.footnote).foregroundStyle(appearance.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor
struct StoryPluginLatestRunReceiptLine: View {
    let entry: StoryPluginExecutionEntry
    let appearance: LibraryAppearance

    var body: some View {
        let statusColor: Color = {
            switch entry.status {
            case .effective:
                return appearance.accent
            case .noOp:
                return appearance.secondary
            case .partialNetworkOnly, .timedOut, .failed:
                return appearance.sealAccent
            }
        }()
        return HStack(alignment: .firstTextBaseline, spacing: 5) {
            Circle()
                .fill(statusColor)
                .frame(width: 5, height: 5)
                .accessibilityHidden(true)
            StoryFittingRow(spacing: 4, stackedSpacing: 2) {
                Text(entry.receiptSummary)
                    .font(.caption2)
                    .foregroundStyle(statusColor)
                if entry.durationMs > 0 {
                    Text("\(entry.durationMs) ms")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(appearance.secondary)
                }
            }
        }
        .multilineTextAlignment(.leading)
    }
}

@MainActor
struct StoryPluginExecutionLogSection: View {
    let entries: [StoryPluginExecutionEntry]
    let plugins: [StoryDeclarativePluginSpec]
    let sessionID: UUID?
    let appearance: LibraryAppearance
    let onClear: () -> Void
    @State private var isExpanded = false

    private var filteredEntries: [StoryPluginExecutionEntry] {
        if let sessionID {
            return Array(entries.filter { $0.sessionID == sessionID }.prefix(20))
        }
        return Array(entries.prefix(20))
    }

    private var hasIssue: Bool {
        filteredEntries.prefix(3).contains { $0.status == .failed || $0.status == .timedOut }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(hasIssue ? appearance.sealAccent : (filteredEntries.isEmpty ? appearance.secondary.opacity(0.4) : appearance.accent))
                            .frame(width: 6, height: 6)
                        StoryFittingRow(stackedSpacing: 2) {
                            Text("运行与兼容回执")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(appearance.foreground)
                            Text(filteredEntries.isEmpty ? "暂无" : "\(filteredEntries.count) 条")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(appearance.secondary)
                        }
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(appearance.secondary)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityValue(isExpanded ? "已展开" : "已收起")

                if isExpanded && !filteredEntries.isEmpty {
                    Button(action: onClear) {
                        Text("清除")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(appearance.secondary)
                            .fixedSize()
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("清除回执")
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
            .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
                    .strokeBorder(appearance.edge.opacity(0.55), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }

            if isExpanded {
                if filteredEntries.isEmpty {
                    Text("发送故事回合、触发工具或打开脚本面板后，这里会记录每次生效状态与耗时。")
                        .font(.caption)
                        .foregroundStyle(appearance.secondary)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
                } else {
                    let titles = plugins.reduce(into: [String: String]()) { names, plugin in
                        names[StoryPluginExecutionEntry.browserKey(for: plugin.id)] = plugin.name
                    }
                    VStack(spacing: 0) {
                        ForEach(Array(filteredEntries.enumerated()), id: \.element.id) { idx, entry in
                            if idx > 0 {
                                Rectangle()
                                    .fill(appearance.edge.opacity(0.4))
                                    .frame(height: 0.5)
                                    .padding(.leading, 14)
                            }
                            logRow(entry, installedTitle: titles[entry.pluginID])
                        }
                    }
                    .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
                            .strokeBorder(appearance.edge.opacity(0.55), lineWidth: 0.5)
                    }
                }
            }
        }
    }

    private func logRow(_ entry: StoryPluginExecutionEntry, installedTitle: String?) -> some View {
        let statusColor: Color = {
            switch entry.status {
            case .effective: return appearance.accent
            case .noOp: return appearance.secondary
            case .partialNetworkOnly, .timedOut, .failed: return appearance.sealAccent
            }
        }()
        return VStack(alignment: .leading, spacing: 3) {
            StoryFittingRow(spacing: 6, stackedSpacing: 4) {
                Text(installedTitle ?? entry.pluginName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(entry.phase.title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(appearance.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8))
                Text(entry.networkReceipt != nil ? "共享" : (entry.status == .noOp ? "阶段结束" : entry.status.title))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(statusColor)
            }
            StoryFittingRow(spacing: 6, stackedSpacing: 3) {
                Text(entry.receiptSummary)
                    .font(.footnote).foregroundStyle(appearance.secondary)
                if entry.durationMs > 0 {
                    Text("\(entry.durationMs) ms")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(appearance.secondary)
                }
            }
            DisclosureGroup("高级详情") {
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.timestamp.formatted(date: .abbreviated, time: .standard))
                    Text(entry.engine.title)
                    if let issue = entry.scriptIssue {
                        Text(issue.summary)
                        if issue.position != nil { Text("序号按当时同类脚本的加载列表计算。") }
                    }
                }
                .font(.caption2).foregroundStyle(appearance.secondary)
            }
            .font(.caption)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Regex & Macro Visual Debugger Card

@MainActor
private struct StoryRegexAndMacroDebuggerCard: View {
    let appearance: LibraryAppearance
    let rules: [StoryRegexRecord]
    let sessionTitle: String?

    @State private var sampleInput = "<think>先检查人物动机与场景氛围…</think>\n{{user}} 推开 {{char}} 所在的书房门，檐下细雨未歇。"
    @State private var charName = "沈砚"
    @State private var userName = "读者"

    private var enabledDisplayRules: [StoryRegexRecord] {
        rules.filter { $0.enabled && $0.stage == .display }
    }

    private var regexPreviewOutput: String {
        var output = sampleInput
        for rule in enabledDisplayRules {
            guard let regex = try? NSRegularExpression(pattern: rule.pattern, options: []) else {
                continue
            }
            let range = NSRange(output.startIndex..<output.endIndex, in: output)
            output = regex.stringByReplacingMatches(in: output, options: [], range: range, withTemplate: rule.replacement)
        }
        return output
    }

    private var macroExpandedOutput: String {
        let now = Date()
        let dateFormatter = DateFormatter()
        dateFormatter.locale = Locale(identifier: "zh_CN")
        dateFormatter.dateFormat = "yyyy-MM-dd"
        let timeFormatter = DateFormatter()
        timeFormatter.locale = Locale(identifier: "zh_CN")
        timeFormatter.dateFormat = "HH:mm"

        let replacements: [(String, String)] = [
            ("{{char}}", charName.isEmpty ? "角色" : charName),
            ("{{user}}", userName.isEmpty ? "读者" : userName),
            ("{{session}}", sessionTitle ?? "当前剧场"),
            ("{{date}}", dateFormatter.string(from: now)),
            ("{{time}}", timeFormatter.string(from: now))
        ]
        return replacements.reduce(regexPreviewOutput) { partial, pair in
            partial.replacingOccurrences(of: pair.0, with: pair.1)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: StorySafeSymbol.resolved("wand.and.rays", fallback: "wand.and.stars"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .accessibilityHidden(true)
                Text("正则与宏实时调试")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                Spacer(minLength: 4)
                Text("生效 \(enabledDisplayRules.count) 条展示规则")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(appearance.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(appearance.accentSoft, in: Capsule())
            }

            HStack(spacing: 8) {
                TextField("{{char}} 名称", text: $charName)
                    .font(.caption)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                TextField("{{user}} 名称", text: $userName)
                    .font(.caption)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("测试文本（支持 <think> 与 {{char}}/{{user}} 宏）")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(appearance.secondary)
                    Spacer(minLength: 4)
                    Button("填入 <think> 样例") {
                        sampleInput = "<think>内部推演：保持克制语调。</think>\n{{user}} 与 {{char}} 在 {{time}} 于书阁重逢。"
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .buttonStyle(.plain)
                }

                TextEditor(text: $sampleInput)
                    .font(.caption.monospaced())
                    .frame(minHeight: 72, maxHeight: 110)
                    .padding(6)
                    .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("正则清洗 + 宏展开实时预览")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.secondary)
                Text(macroExpandedOutput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "（清洗后为空）" : macroExpandedOutput)
                    .font(.caption)
                    .foregroundStyle(appearance.foreground)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(appearance.page.opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(appearance.edge.opacity(0.55), lineWidth: 0.75)
                            .allowsHitTesting(false)
                    }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.65), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier("story.tavern.regex.debugger")
    }
}

/// Compact 3-mode selector for SillyTavern script compatibility, external sub-API access, and pure-direct bypass.
@MainActor
struct StoryPluginBridgeControlsCard: View {
    let appearance: LibraryAppearance

    @AppStorage(StoryPluginBridgeSettings.virtualFetchBridgeEnabledKey) private var virtualFetchEnabled = true
    @AppStorage(StoryPluginBridgeSettings.allowExternalNetworkKey) private var allowExternalNet = true
    @AppStorage(StoryPluginBridgeSettings.bypassVirtualBridgeKey) private var bypassBridge = false

    private enum BridgeMode: String, CaseIterable {
        case openCompatible = "开放兼容"
        case localOnly = "仅本地脚本"
        case directBypass = "纯净直连"
    }

    private var currentMode: BridgeMode {
        if bypassBridge || !virtualFetchEnabled { return .directBypass }
        return allowExternalNet ? .openCompatible : .localOnly
    }

    private var summaryLine: String {
        switch currentMode {
        case .openCompatible:
            return "启用的脚本可读写聊天、修改请求并访问外部网络。请只启用信任的来源。主模型密钥由阅境保管。"
        case .localOnly:
            return "允许插件通过虚拟 fetch 修改主请求，但禁止脚本向外部域名/副 API 发起请求"
        case .directBypass:
            return "主请求绕过虚拟桥。已启用的脚本仍可处理事件，外部联网权限沿用上一项设置。"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 6) {
                Text("兼容运行策略")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.secondary)
                Spacer(minLength: 4)
                Text(currentMode.rawValue)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(currentMode == .directBypass ? appearance.sealAccent : appearance.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2)
                    .background(
                        currentMode == .directBypass ? appearance.sealSoft : appearance.accentSoft,
                        in: Capsule()
                    )
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)

            Picker("兼容运行策略", selection: Binding(
                get: { currentMode },
                set: { next in
                    switch next {
                    case .openCompatible:
                        virtualFetchEnabled = true
                        allowExternalNet = true
                        bypassBridge = false
                    case .localOnly:
                        virtualFetchEnabled = true
                        allowExternalNet = false
                        StoryTavernExtrasConnection.shared.disconnect()
                        bypassBridge = false
                        StoryPersistentWebHostPool.shared.revokeLoadedScripts()
                    case .directBypass:
                        bypassBridge = true
                    }
                    NotificationCenter.default.post(name: .storyTavernSettingsDidChange, object: nil)
                }
            )) {
                ForEach(BridgeMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 14)
            .accessibilityIdentifier("story.tavern.plugins.bridgeMode")

            Text(summaryLine)
                .font(.caption2)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 14)
                .padding(.bottom, 12)
        }
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.55), lineWidth: 0.5)
        }
    }
}
