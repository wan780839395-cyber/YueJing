import Foundation
import ReaderDomain
import SwiftUI
import UIKit

/// Persisted user preference for background recurring story analysis (`StoryRecurringTaskPlugin`).
/// Defaults to disabled so no extra model request is ever sent without explicit opt-in.
enum StoryRecurringAnalysisSettings {
    static let enabledKey = "story.recurringAnalysis.enabled"
    static let intervalKey = "story.recurringAnalysis.interval"
    static let customPromptKey = "story.recurringAnalysis.customPrompt"
    static let intervalOptions = [3, 5, 10]
    static let defaultInterval = 5

    static func normalizedInterval(_ value: Int) -> Int {
        intervalOptions.contains(value) ? value : defaultInterval
    }

    static func customPrompt(defaults: UserDefaults = .standard) -> String? {
        let raw = defaults.string(forKey: customPromptKey) ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    static func makePlugin(defaults: UserDefaults = .standard) -> StoryRecurringTaskPlugin {
        let enabled = defaults.bool(forKey: enabledKey)
        let storedInterval = defaults.integer(forKey: intervalKey)
        let interval = normalizedInterval(storedInterval)
        let customTemplate = customPrompt(defaults: defaults)
        return StoryRecurringTaskPlugin(
            every: interval,
            enabled: enabled,
            customPromptTemplate: customTemplate
        )
    }
}

/// Persisted user preference for story Function Calling (`StoryTavernConfiguration.toolModeEnabled`).
/// Defaults to disabled so tool definitions are only sent when explicitly opted in.
enum StoryTavernToolModeSettings {
    static let enabledKey = "story.tavern.toolModeEnabled"

    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: enabledKey)
    }
}

/// Centralized runtime settings for the XiaoBaiX compatibility suite.
/// Read directly by `StorySessionTheaterView` and persisted via `UserDefaults` / `@AppStorage`.
/// Preserves legacy keys `story.recurringAnalysis.enabled`, `story.recurringAnalysis.interval`,
/// and `story.tavern.toolModeEnabled`.
enum StoryXiaoBaiXRuntimeSettings {
    static let suiteDisplayName = "小白X 兼容套件"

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
    static let toolModeEnabledKey = StoryTavernToolModeSettings.enabledKey
    static let scheduledTasksEnabledKey = StoryCustomScheduledTaskStore.masterEnabledKey

    // MARK: Options & Defaults
    static let renderFloorLimitOptions = [5, 10, 20, 0]
    static let defaultRenderFloorLimit = 5
    static let variableModeOptions = ["1.0", "2.0", "3.0"]
    static let defaultVariableMode = "3.0"

    static func normalizedRenderFloorLimit(_ value: Int) -> Int {
        renderFloorLimitOptions.contains(value) ? value : defaultRenderFloorLimit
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

    /// Activates the recommended XiaoBaiX runtime defaults when the user installs a
    /// third-party plugin matched to `小白X 兼容套件`.
    static func applySuiteInstallDefaults(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: blockRenderEnabledKey)
        defaults.set(true, forKey: interactiveBridgeEnabledKey)
        defaults.set(true, forKey: variableSystemEnabledKey)
        defaults.set(true, forKey: toolModeEnabledKey)
        if defaults.object(forKey: scheduledTasksEnabledKey) == nil {
            defaults.set(true, forKey: scheduledTasksEnabledKey)
        }
    }
}

/// Persisted user preference for story vector memory recall (`StoryTavernConfiguration.vectorMemory`).
/// Defaults to disabled; when enabled, recalls semantically similar prior turns within the current branch only.
enum StoryVectorMemorySettings {
    static let enabledKey = "story.tavern.vectorMemory.enabled"
    static let topKKey = "story.tavern.vectorMemory.topK"
    static let topKOptions = [3, 5, 8]
    static let defaultTopK = 3

    static func normalizedTopK(_ value: Int) -> Int {
        topKOptions.contains(value) ? value : defaultTopK
    }

    static func makeConfig(defaults: UserDefaults = .standard) -> StoryVectorMemoryConfig {
        let enabled = defaults.bool(forKey: enabledKey)
        let storedTopK = defaults.integer(forKey: topKKey)
        let topK = normalizedTopK(storedTopK)
        return StoryVectorMemoryConfig(enabled: enabled, topK: topK)
    }
}

/// Persisted user-imported declarative plugins (`StoryDeclarativePluginSpec`).
/// Heavy `scriptSource` bodies are stored on disk via `StoryDeclarativePluginStorage` to bypass iOS's 4 MiB `UserDefaults` cap.
enum StoryDeclarativePluginSettings {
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
        loadAll(defaults: defaults).filter(\.enabled)
    }

    static func saveAll(_ specs: [StoryDeclarativePluginSpec], defaults: UserDefaults = .standard) {
        StoryDeclarativePluginStorage.saveAll(specs, defaults: defaults)
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .storyTavernSettingsDidChange, object: nil)
        }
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

    static func updatingEnabled(_ spec: StoryDeclarativePluginSpec, to enabled: Bool) -> StoryDeclarativePluginSpec {
        StoryDeclarativePluginSpec(
            id: spec.id,
            name: spec.name,
            enabled: enabled,
            tools: spec.tools,
            rules: spec.rules,
            scriptSource: spec.scriptSource
        )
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
        DispatchQueue.main.async {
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
    @State private var installedPluginCount: Int = 0
    @State private var enabledPluginCount: Int = 0
    @State private var localDefaultsTask: Task<Void, Never>?

    private enum WorkshopRoute: Hashable {
        case plugins
    }
    @State private var isLoading = false
    @State private var isImportingWorldBook = false
    @State private var togglingWorldBookGroup: String?
    @State private var errorMessage: String?
    @State private var feedbackMessage: String?

    @State private var isPresentingWorldBookEditor = false
    @State private var editingWorldBook: StoryWorldBookRecord?
    @State private var isPresentingRegexEditor = false
    @State private var isPresentingQuickActionEditor = false
    @StateObject private var pickerHandoff = StoryDocumentPickerHandoff()
    @State private var loadTask: Task<Void, Never>?
    @State private var worldBookImportTask: Task<Void, Never>?
    @State private var groupToggleTask: Task<Void, Never>?
    @AppStorage(StoryRecurringAnalysisSettings.enabledKey) private var recurringAnalysisEnabled = false
    @AppStorage(StoryRecurringAnalysisSettings.intervalKey) private var recurringAnalysisInterval = StoryRecurringAnalysisSettings.defaultInterval
    @AppStorage(StoryTavernToolModeSettings.enabledKey) private var toolModeEnabled = false
    @AppStorage(StoryVectorMemorySettings.enabledKey) private var vectorMemoryEnabled = false
    @AppStorage(StoryVectorMemorySettings.topKKey) private var vectorMemoryTopK = StoryVectorMemorySettings.defaultTopK
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var primaryButtonForeground: Color {
        appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white
    }

    var body: some View {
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
                                worldBookContent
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
                                regexContent
                            }
                        case .quickActions:
                            quickActionsContent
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
                        model: model,
                        appearance: appearance,
                        sessionID: sessionID
                    )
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
                Image(systemName: "puzzlepiece.extension")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(appearance.accent)
                    .frame(width: 32, height: 32)
                    .background(
                        appearance.accentSoft,
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )

                VStack(alignment: .leading, spacing: 2) {
                    Text("插件与扩展")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(appearance.foreground)

                    if let summary = pluginsActiveSummary {
                        Text(summary)
                            .font(.caption)
                            .foregroundStyle(appearance.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                badge(
                    activePluginCount > 0 ? "已开 \(activePluginCount) 项" : "未开启",
                    foreground: activePluginCount > 0 ? appearance.accent : appearance.secondary,
                    background: activePluginCount > 0 ? appearance.accentSoft : appearance.subtleSurface
                )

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

            if !worldBookGroups.isEmpty {
                worldBookGroupBar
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

    private var worldBookGroupBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 6) {
                Text("世界书分组")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.secondary)

                Text("点击一键启停")
                    .font(.caption2)
                    .foregroundStyle(appearance.secondary.opacity(0.75))

                Spacer(minLength: 8)

                Text("\(worldBookGroups.count) 组")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(appearance.secondary)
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
                    Image(systemName: iconName)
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
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 6) {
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

            Text(entry.content)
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
        .overlay { cardBorder(appearance.edge.opacity(entry.enabled ? 0.55 : 0.3)) }
        .opacity(entry.enabled ? 1.0 : 0.68)
    }

    // MARK: - Regex Tab

    private var regexContent: some View {
        VStack(alignment: .leading, spacing: 12) {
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

            if regexRules.isEmpty {
                emptyOrStatusCard(
                    title: "暂无正则规则",
                    detail: "用于清洗历史提示词或改写展示文本。"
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

            hairlineDivider

            HStack(alignment: .center) {
                Text("点击仅填入草稿或更新变量，不自动发送")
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
        if let normalizedGroup = StoryWorldBookGroupSettings.normalizedGroupName(groupName) {
            worldBookGroupMap[record.id] = normalizedGroup
            StoryWorldBookGroupSettings.saveMap(worldBookGroupMap)
        }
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
            var updatedCount = 0
            do {
                for entry in targetEntries where entry.enabled != targetEnabled {
                    try Task.checkCancellation()
                    var updated = entry
                    updated.enabled = targetEnabled
                    try await service.saveStoryWorldBookEntry(updated)
                    updatedCount += 1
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
                if updatedCount > 0,
                   let refreshed = try? await service.storyWorldBookEntries(sessionID: targetSessionID) {
                    worldBookEntries = refreshed
                }
                feedbackMessage = nil
                errorMessage = "更新分组「\(targetGroupName)」状态失败：\(error.localizedDescription)"
            }
        }
    }

    private func deleteWorldBook(id: String) async {
        guard let service = model.service else { return }
        do {
            try await service.deleteStoryWorldBookEntry(id: id)
            if worldBookGroupMap.removeValue(forKey: id) != nil {
                StoryWorldBookGroupSettings.saveMap(worldBookGroupMap)
            }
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
        feedbackMessage = "已保存正则规则。"
        errorMessage = nil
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
                importedEntries = try StoryWorldBookEntry.importSillyTavernJSON(data, sessionID: sessionID)
            } catch is DecodingError {
                feedbackMessage = nil
                errorMessage = "世界书 JSON 格式不符，请确认文件包含有效的 entries 字段。"
                return
            } catch {
                feedbackMessage = nil
                errorMessage = "解析世界书 JSON 失败：\(error.localizedDescription)"
                return
            }

            guard !importedEntries.isEmpty else {
                feedbackMessage = nil
                errorMessage = "未在文件中找到可导入的有效世界书条目。"
                return
            }

            let targetSessionID = sessionID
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
                        let record = StoryWorldBookRecord(entry: entry, sessionID: entry.sessionID ?? targetSessionID)
                        try await service.saveStoryWorldBookEntry(record)
                        if let resolvedGroup = StoryWorldBookGroupSettings.normalizedGroupName(entry.groupName) ?? fallbackGroupName {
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

            let validActions = importedActions.filter { action in
                let hasTitle = !action.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let hasDraft = !(action.draftText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                return hasTitle && (hasDraft || !action.variableUpdates.isEmpty)
            }

            guard !validActions.isEmpty else {
                feedbackMessage = nil
                errorMessage = "未在文件中找到可导入的有效快捷动作。"
                return
            }

            var merged = StoryQuickActionSettings.loadAll()
            var addedCount = 0
            var skippedCount = 0
            for action in validActions {
                let isDuplicate = merged.contains { existing in
                    existing.title == action.title
                        && existing.draftText == action.draftText
                        && existing.variableUpdates == action.variableUpdates
                }
                if isDuplicate {
                    skippedCount += 1
                } else {
                    merged.append(action)
                    addedCount += 1
                }
            }

            if addedCount == 0 {
                quickActions = merged
                errorMessage = nil
                feedbackMessage = "所选文件中的 \(validActions.count) 条快捷动作均已存在，未重复导入。"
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

/// Second-level plugin directory pushed from `StoryTavernWorkshopView`.
/// Structured so additional native plugins can be mounted with dedicated settings views.
@MainActor
struct StoryPluginListView: View {
    @ObservedObject var model: LibraryViewModel
    let appearance: LibraryAppearance
    var sessionID: UUID? = nil

    @AppStorage(StoryRecurringAnalysisSettings.enabledKey) private var recurringAnalysisEnabled = false
    @AppStorage(StoryRecurringAnalysisSettings.intervalKey) private var recurringAnalysisInterval = StoryRecurringAnalysisSettings.defaultInterval
    @AppStorage(StoryTavernToolModeSettings.enabledKey) private var toolModeEnabled = false
    @AppStorage(StoryXiaoBaiXRuntimeSettings.blockRenderEnabledKey) private var blockRenderEnabled = true
    @AppStorage(StoryXiaoBaiXRuntimeSettings.variableSystemEnabledKey) private var variableSystemEnabled = true
    @AppStorage(StoryVectorMemorySettings.enabledKey) private var vectorMemoryEnabled = false
    @AppStorage(StoryVectorMemorySettings.topKKey) private var vectorMemoryTopK = StoryVectorMemorySettings.defaultTopK
    private enum FeedbackTone {
        case success
        case notice
        case error
    }

    @State private var importedPlugins: [StoryDeclarativePluginSpec] = []
    @State private var pluginSuiteMap: [String: String] = [:]
    @State private var pluginMetadataMap: [String: StoryDeclarativePluginSettings.PluginImportMetadata] = [:]
    @State private var pluginLoadTask: Task<Void, Never>?

    private enum PluginListRoute: Hashable {
        case xiaoBaiXSettings
    }
    @StateObject private var pluginLogCenter = StoryPluginExecutionLogCenter.shared
    @StateObject private var pickerHandoff = StoryDocumentPickerHandoff()
    @State private var isPresentingRemoteInstallSheet = false
    @State private var isPresentingUniversalHost = false
    @State private var activeScriptWebViewPlugin: StoryDeclarativePluginSpec?
    @State private var importErrorMessage: String?
    @State private var importFeedbackMessage: String?
    @State private var importFeedbackIsNotice = false
    private var xiaoBaiXStatusBadge: (title: String, isHighlighted: Bool) {
        var activeParts: [String] = []
        if blockRenderEnabled { activeParts.append("渲染") }
        if variableSystemEnabled { activeParts.append("变量") }
        if recurringAnalysisEnabled {
            let interval = StoryRecurringAnalysisSettings.normalizedInterval(recurringAnalysisInterval)
            activeParts.append("每 \(interval) 幕")
        }
        if toolModeEnabled { activeParts.append("工具") }
        if activeParts.isEmpty {
            return ("未开启", false)
        }
        if activeParts.count <= 2 {
            return (activeParts.joined(separator: " · "), true)
        }
        return ("已开 \(activeParts.count) 项", true)
    }

    private var vectorMemoryStatusBadge: (title: String, isHighlighted: Bool) {
        guard vectorMemoryEnabled else {
            return ("未开启", false)
        }
        let topK = StoryVectorMemorySettings.normalizedTopK(vectorMemoryTopK)
        return ("召回 \(topK) 条", true)
    }

    var body: some View {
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


                declarativePluginsSection

                StoryPluginBridgeControlsCard(appearance: appearance)

                if !pluginLogCenter.entries.isEmpty {
                    StoryPluginExecutionLogSection(
                        entries: pluginLogCenter.entries,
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
                let loaded: (
                    plugins: [StoryDeclarativePluginSpec],
                    suites: [String: String],
                    meta: [String: StoryDeclarativePluginSettings.PluginImportMetadata]
                ) = await Task.detached(priority: .userInitiated) {
                    (
                        StoryDeclarativePluginSettings.loadAll(),
                        StoryDeclarativePluginSettings.loadSuiteMap(),
                        StoryDeclarativePluginSettings.loadMetadataMap()
                    )
                }.value
                await MainActor.run {
                    guard !Task.isCancelled else { return }
                    importedPlugins = loaded.plugins
                    pluginSuiteMap = loaded.suites
                    pluginMetadataMap = loaded.meta
                    pluginLoadTask = nil
                }
            }
        }
        .onDisappear {
            pluginLoadTask?.cancel()
            pluginLoadTask = nil
        }
        .navigationDestination(for: PluginListRoute.self) { destination in
            switch destination {
            case .xiaoBaiXSettings:
                StoryXiaoBaiXSettingsView(
                    model: model,
                    appearance: appearance,
                    sessionID: sessionID
                )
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
        .sheet(item: $activeScriptWebViewPlugin) { plugin in
            let hostTask = StoryPresetScheduledTask(
                id: plugin.id,
                name: plugin.name,
                commands: plugin.scriptSource ?? "",
                interval: 0,
                floorType: "all",
                triggerTiming: "after_ai",
                disabled: false,
                buttonActivated: true,
                autoEnabled: false,
                extractRegex: StoryPresetScheduledTask.defaultExtractRegex,
                scaffold: [],
                specialIndex: nil,
                specialRoleType: nil,
                historyDepth: nil,
                includeWorldInfo: false,
                userPrefEnabled: false,
                userPrefRole: "user",
                userPrefBefore: "",
                userPrefAfter: "",
                userPrefInsertAt: nil,
                userPrefText: "",
                cleanAnchors: [],
                cleanBlockTags: [],
                cleanStripComments: false,
                archiveCallEnabled: false,
                archiveAutoSync: false,
                archiveEntries: [:]
            )
            let emptyVersion = StoryPresetVersion(
                summary: StoryPresetSummary(id: "tavern-script", name: plugin.name, canSelect: true),
                entries: [],
                issues: [],
                parameters: [:],
                ignoredFields: [],
                regexRules: []
            )
            StoryTaskJSWebViewSheet(
                sessionID: sessionID ?? UUID(),
                task: hostTask,
                version: emptyVersion,
                variables: [:],
                service: model.service,
                appearance: appearance,
                initialScriptButtons: pluginMetadataMap[plugin.id]?.scriptButtons ?? [],
                onVersionUpdated: { _ in },
                onVariablesUpdated: { _ in }
            )
        }
        .sheet(isPresented: $isPresentingRemoteInstallSheet) {
            StoryRemotePluginInstallSheet(appearance: appearance) { results in
                handleRemoteInstallResults(results)
            }
        }
        .sheet(isPresented: $isPresentingUniversalHost) {
            let aggregatedButtons = StoryDeclarativePluginSettings.enabledPlugins().flatMap { plugin in
                pluginMetadataMap[plugin.id]?.scriptButtons ?? []
            }
            StoryUniversalExtensionsHostSheet(
                sessionID: sessionID ?? UUID(),
                service: model.service,
                appearance: appearance,
                initialScriptButtons: aggregatedButtons
            )
        }
    }

    private var declarativePluginsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("第三方插件规则")

            LazyVStack(alignment: .leading, spacing: 8) {
                installFromURLButton
                universalExtensionsHostButton
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        importPluginJsonButton
                        mapPluginScriptButton
                        Spacer(minLength: 0)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        importPluginJsonButton
                        mapPluginScriptButton
                    }
                }
            }


            VStack(spacing: 0) {
                if importedPlugins.isEmpty {
                    StoryWorldEmptyState(motif: .plain, tint: appearance.accent, title: "尚未导入扩展",
                                         subtitle: "你可以通过链接安装扩展，也可以从本地导入脚本或规则。")
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ForEach(Array(importedPlugins.enumerated()), id: \.element.id) { index, plugin in
                        if index > 0 {
                            insetDivider
                        }
                        importedPluginRow(plugin)
                    }
                }
            }
            .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
                    .strokeBorder(appearance.edge.opacity(0.55), lineWidth: 0.5)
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
            HStack(spacing: 8) {
                Image(systemName: "link.badge.plus")
                    .font(.footnote.weight(.semibold))
                Text("通过 URL 安装扩展")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .opacity(0.75)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
        }
        .buttonStyle(AppControlButtonStyle(
            foreground: appearance.accent,
            surface: appearance.accentSoft,
            border: appearance.accent.opacity(0.28),
            cornerRadius: 12
        ))
        .disabled(pickerHandoff.isPresenting)
        .accessibilityIdentifier("story.tavern.plugins.installUrl")
    }

    private var universalExtensionsHostButton: some View {
        Button {
            isPresentingUniversalHost = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "puzzlepiece.extension.fill")
                    .font(.footnote.weight(.semibold))
                Text("打开通用扩展宿主面板 (#extensions_settings)")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .opacity(0.75)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 42, alignment: .leading)
        }
        .buttonStyle(AppControlButtonStyle(
            foreground: appearance.foreground,
            surface: appearance.subtleSurface,
            border: appearance.edge.opacity(0.6),
            cornerRadius: 12
        ))
        .accessibilityIdentifier("story.tavern.plugins.universalHost")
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
            HStack(spacing: 4) {
                Image(systemName: "square.and.arrow.down")
                    .font(.caption.weight(.semibold))
                Text("导入插件 (.json)")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(appearance.foreground)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .frame(minHeight: 32)
            .background(appearance.surface, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.6)
            }
        }
        .buttonStyle(.plain)
        .disabled(pickerHandoff.isPresenting)
        .accessibilityIdentifier("story.tavern.plugins.importJson")
    }

    private var mapPluginScriptButton: some View {
        Button {
            importErrorMessage = nil
            importFeedbackMessage = nil
            importFeedbackIsNotice = false
            pickerHandoff.present(kind: .pluginScript, allowedExtensions: ["js", "mjs", "txt", "json"]) { _, outcome in
                handlePluginScriptPickerOutcome(outcome)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.caption.weight(.semibold))
                Text("从插件脚本 (.js) 静态映射")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(appearance.foreground)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .frame(minHeight: 32)
            .background(appearance.surface, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.6)
            }
        }
        .buttonStyle(.plain)
        .disabled(pickerHandoff.isPresenting)
        .accessibilityIdentifier("story.tavern.plugins.mapScript")
    }

    private func importedPluginRow(_ plugin: StoryDeclarativePluginSpec) -> some View {
        let matchedSuite = pluginSuiteMap[plugin.id]
        let metadata = pluginMetadataMap[plugin.id]
        let isXiaoBaiXSuite = matchedSuite == StoryXiaoBaiXRuntimeSettings.suiteDisplayName
        return HStack(alignment: .center, spacing: 12) {
            if isXiaoBaiXSuite {
                NavigationLink(value: PluginListRoute.xiaoBaiXSettings) {
                    importedPluginRowIdentity(
                        plugin: plugin,
                        matchedSuite: matchedSuite,
                        metadata: metadata,
                        showsSettingsHint: true
                    )
                }
                .buttonStyle(.plain)
                .accessibilityHint("轻点进入小白X 兼容套件配置")
                .accessibilityIdentifier("story.tavern.plugins.imported.configure.\(plugin.id)")
            } else {
                importedPluginRowIdentity(
                    plugin: plugin,
                    matchedSuite: matchedSuite,
                    metadata: metadata,
                    showsSettingsHint: false
                )
            }

            NavigationLink {
                StoryPluginRunDetail(plugin: plugin, sessionID: sessionID, appearance: appearance)
            } label: {
                Image(systemName: "list.bullet.rectangle").frame(width: 44, height: 44)
            }
            .accessibilityLabel("\(plugin.name) 执行详情")
            .buttonStyle(.plain)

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
                deleteImportedPlugin(id: plugin.id)
            } label: {
                Image(systemName: "trash")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(appearance.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("删除 \(plugin.name)")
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
        let trimmedScript = plugin.scriptSource?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasScriptSource = !trimmedScript.isEmpty || StoryDeclarativePluginSettings.hasExternalScript(forPluginID: plugin.id)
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

        return HStack(alignment: .center, spacing: 12) {
            Image(systemName: matchedSuite != nil ? "sparkles.rectangle.stack" : "curlybraces.square")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(plugin.enabled ? appearance.accent : appearance.secondary)
                .frame(width: 32, height: 32)
                .background(
                    plugin.enabled ? appearance.accentSoft : appearance.subtleSurface,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )

            VStack(alignment: .leading, spacing: 4) {
                Text(plugin.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    if let matchedSuite, !matchedSuite.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "link")
                                .font(.system(size: 9, weight: .semibold))
                                .accessibilityHidden(true)
                            Text(matchedSuite)
                                .font(.caption2.weight(.semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(appearance.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(appearance.accentSoft, in: Capsule())
                        .accessibilityIdentifier("story.tavern.plugins.suiteBadge.\(plugin.id)")
                    } else if let metadata, metadata.format != .declarativeSpec {
                        Text(metadata.format.displayTitle)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(appearance.secondary)
                            .lineLimit(1)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(appearance.subtleSurface, in: Capsule())
                    }

                    if let resolvedTier {
                        StoryPluginCompatibilityBadgePill(tier: resolvedTier, appearance: appearance)
                    }
                }

                Text("\(plugin.tools.count) 个工具 · \(plugin.rules.count) 条规则")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(appearance.secondary)
                    .lineLimit(1)

                if let latestLog {
                    StoryPluginLatestRunReceiptLine(entry: latestLog, appearance: appearance)
                }

                let scriptButtons = metadata?.scriptButtons ?? []
                if hasScriptSource {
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
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("story.tavern.plugins.imported.button.\(plugin.id).\(btnName)")
                            }
                            Button {
                                activeScriptWebViewPlugin = plugin
                            } label: {
                                Label("打开脚本面板", systemImage: "terminal.fill")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(appearance.accent)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(appearance.accentSoft, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("story.tavern.plugins.imported.panel.\(plugin.id)")
                        }
                    }
                } else if !scriptButtons.isEmpty {
                    Text("脚本按钮：\(formattedDiagnosticList(scriptButtons, limit: 4))")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                        .lineLimit(1)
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

            Spacer(minLength: 6)

            if showsSettingsHint {
                HStack(spacing: 3) {
                    Text("配置")
                        .font(.caption2.weight(.medium))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                }
                .foregroundStyle(appearance.secondary.opacity(0.8))
                .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    @MainActor
    private func runPluginScriptButton(_ buttonName: String, plugin: StoryDeclarativePluginSpec) async {
        if let sessionID,
           StoryPersistentWebHostPool.shared.existingHost(for: sessionID) != nil {
            StoryPersistentWebHostPool.shared.triggerScriptButton(sessionID: sessionID, name: buttonName)
            pluginLogCenter.record(StoryPluginExecutionEntry(
                sessionID: sessionID,
                pluginID: plugin.id,
                pluginName: plugin.name,
                phase: .scriptButton,
                engine: .wkWebViewHost,
                status: .effective,
                detailSummary: "已派发按钮「\(buttonName)」至常驻 ST-Host"
            ))
            importErrorMessage = nil
            importFeedbackIsNotice = false
            importFeedbackMessage = "已触发「\(buttonName)」"
            return
        }
        let scriptSource = plugin.scriptSource ?? ""
        var currentVariables: [String: String] = [:]
        if let sessionID, let service = model.service {
            currentVariables = (try? await service.exportStoryVariables(sessionID: sessionID).values) ?? [:]
        }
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

        if !result.localStorageUpdates.isEmpty || !result.removedLocalStorageKeys.isEmpty {
            var nextLS = existingLocalStorage
            for (k, v) in result.localStorageUpdates { nextLS[k] = v }
            for k in result.removedLocalStorageKeys { nextLS.removeValue(forKey: k) }
            StoryPluginWebStorageStore.shared.replaceLocalStorage(nextLS)
        }

        let varChanges = result.variableUpdates.count + result.removedVariables.count
        let promptCount = result.injectedPrompts.count
        let hasEffect = varChanges > 0 || promptCount > 0 || !result.localStorageUpdates.isEmpty

        if let error = result.errorMessage, !error.isEmpty {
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
                detailSummary: "脚本按钮执行失败"
            ))
            importFeedbackMessage = nil
            importErrorMessage = "脚本按钮执行失败，请检查兼容设置。"
            return
        }
        if let sessionID,
           let service = model.service,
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
            Image(systemName: iconName)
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
        highlights: [String]? = nil
    ) -> StoryDeclarativePluginSettings.PluginImportMetadata {
        let tier = StoryTavernPluginMapper.compatibilityTier(
            for: spec,
            unmappedFeatures: unmappedFeatures,
            format: format
        )
        let hasScript = !(spec.scriptSource?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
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
            status: status,
            detailSummary: summary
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
            do {
                let data = try StoryDocumentFilePicker.readData(from: url)
                let fallbackName = url.deletingPathExtension().lastPathComponent
                let mappings = try StoryTavernPluginMapper.importJSON(
                    data,
                    fallbackName: fallbackName.isEmpty ? "Tavern Plugin" : fallbackName
                )
                guard !mappings.isEmpty else {
                    importFeedbackMessage = nil
                    importFeedbackIsNotice = false
                    importErrorMessage = "未在文件中识别到可导入的插件项。"
                    return
                }

                var validMappings: [StoryTavernPluginMapper.Mapping] = []
                for mapping in mappings {
                    let trimmedID = mapping.spec.id.trimmingCharacters(in: .whitespacesAndNewlines)
                    let trimmedName = mapping.spec.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmedID.isEmpty, !trimmedName.isEmpty else { continue }
                    upsertImportedPlugin(mapping.spec)
                    let highlights = StoryTavernPluginMapper.unsupportedHighlights(for: mapping)
                    let meta = makePluginImportMetadata(
                        for: mapping.spec,
                        format: mapping.format,
                        unmappedFeatures: mapping.unmappedFeatures,
                        scriptButtons: mapping.scriptButtons,
                        info: mapping.info,
                        highlights: highlights
                    )
                    pluginMetadataMap[mapping.spec.id] = meta
                    if pluginSuiteMap.removeValue(forKey: mapping.spec.id) != nil {
                        StoryDeclarativePluginSettings.saveSuiteMap(pluginSuiteMap)
                    }
                    let tier = meta.compatibilityTier ?? .browserHostOnly
                    let bridgeActive = StoryPluginBridgeSettings.isVirtualFetchBridgeActive()
                    recordImportCheckLog(
                        spec: mapping.spec,
                        tier: tier,
                        summary: "\(tier.resolvedBadgeTitle(virtualBridgeActive: bridgeActive))：\(tier.resolvedDetailNote(virtualBridgeActive: bridgeActive))"
                    )
                    validMappings.append(mapping)
                }

                guard !validMappings.isEmpty else {
                    importFeedbackMessage = nil
                    importFeedbackIsNotice = false
                    importErrorMessage = "插件缺少有效的 id 或名称。"
                    return
                }
                StoryDeclarativePluginSettings.saveMetadataMap(pluginMetadataMap)

                let totalTools = validMappings.reduce(0) { $0 + $1.spec.tools.count }
                let totalRules = validMappings.reduce(0) { $0 + $1.spec.rules.count }
                var uniqueUnmapped: [String] = []
                var seenUnmapped: Set<String> = []
                for mapping in validMappings {
                    for feature in mapping.unmappedFeatures where seenUnmapped.insert(feature).inserted {
                        uniqueUnmapped.append(feature)
                    }
                }

                importErrorMessage = nil
                let allDeclarative = validMappings.allSatisfy { $0.format == .declarativeSpec }
                let hasBrowserFetchHook = validMappings.contains {
                    StoryTavernPluginMapper.compatibilityTier(
                        for: $0.spec,
                        unmappedFeatures: $0.unmappedFeatures,
                        format: $0.format
                    ) == .partialWithBrowserNetworkHook
                }
                let hasAnyEnabled = validMappings.contains { $0.spec.enabled }
                if uniqueUnmapped.isEmpty && (totalRules > 0 || totalTools > 0 || allDeclarative) {
                    importFeedbackIsNotice = false
                    if validMappings.count == 1, let first = validMappings.first {
                        importFeedbackMessage = "已导入「\(first.spec.name)」（\(first.spec.tools.count) 个工具 · \(first.spec.rules.count) 条规则）"
                    } else {
                        importFeedbackMessage = "已导入 \(validMappings.count) 个插件（共 \(totalTools) 个工具 · \(totalRules) 条规则）"
                    }
                    StoryHaptics.success()
                } else {
                    importFeedbackIsNotice = true
                    let formatTitles = Array(NSOrderedSet(array: validMappings.map(\.format.displayTitle)))
                        .compactMap { $0 as? String }
                        .joined(separator: " / ")
                    let countSummary: String
                    if validMappings.count == 1, let first = validMappings.first {
                        countSummary = "「\(first.spec.name)」"
                    } else {
                        countSummary = "\(validMappings.count) 个脚本项"
                    }
                    if hasBrowserFetchHook {
                        let bridgeActive = StoryPluginBridgeSettings.isVirtualFetchBridgeActive()
                        let stateHint = hasAnyEnabled
                            ? (bridgeActive
                                ? "已导入并启用（脚本面板、事件钩子与 fetch 拦截将接入常驻 ST-Host 虚拟网络桥）。"
                                : "已导入并启用（脚本面板与变量/事件钩子可运行）；当前虚拟网络桥已暂停，未开启时不会拦截原生请求。")
                            : "已默认停用。"
                        importFeedbackMessage = "已识别为\(formatTitles)并保存\(countSummary)。\(stateHint)"
                    } else if !uniqueUnmapped.isEmpty {
                        let hostList = formattedDiagnosticList(uniqueUnmapped, limit: 6)
                        let stateNote = hasAnyEnabled ? "已保存并在 ST-Host 中启用；部分接口（\(hostList)）将按兼容范围运行。" : "检测到需酒馆浏览器宿主 API（\(hostList)），暂不可在本地原样执行，已默认停用。"
                        importFeedbackMessage = "已识别为\(formatTitles)并保存\(countSummary)。\(stateNote)"
                    } else {
                        importFeedbackMessage = "已识别为\(formatTitles)并保存\(countSummary)。暂未提取到可直接运行的声明式规则或工具，你可在列表中自主决定启停。"
                    }
                }
            } catch is DecodingError {
                importFeedbackMessage = nil
                importFeedbackIsNotice = false
                importErrorMessage = "无法解析该 JSON 文件，请确认其为有效的声明式插件规则、酒馆助手脚本包、SillyTavern 扩展清单或工具声明。"
            } catch {
                importFeedbackMessage = nil
                importFeedbackIsNotice = false
                importErrorMessage = "导入插件文件失败：\(error.localizedDescription)"
            }
        }
    }

    private func handlePluginScriptPickerOutcome(_ outcome: StoryDocumentFilePicker.Outcome) {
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
            do {
                let data = try StoryDocumentFilePicker.readData(from: url)
                guard let text = String(data: data, encoding: .utf8) else {
                    importFeedbackMessage = nil
                    importFeedbackIsNotice = false
                    importErrorMessage = "仅支持 UTF-8 编码的插件脚本文件。"
                    return
                }
                let lowerHead = String(text.prefix(200_000)).lowercased()
                if lowerHead.contains("\"prompt_order\"") && lowerHead.contains("\"prompts\"") {
                    importFeedbackMessage = nil
                    importFeedbackIsNotice = false
                    importErrorMessage = "这看起来是完整的酒馆预设 JSON（含 prompts / prompt_order），不是插件脚本。请返回「叙事预设」页面导入，导入后其中的正则、周期任务与脚本会一并识别。"
                    return
                }
                let mapping = StoryTavernPluginMapper.map(manifestJSON: nil, scriptSource: text)
                let spec = mapping.spec
                upsertImportedPlugin(spec)
                let highlights = StoryTavernPluginMapper.unsupportedHighlights(for: mapping)
                let meta = makePluginImportMetadata(
                    for: spec,
                    format: mapping.format,
                    unmappedFeatures: mapping.unmappedFeatures,
                    scriptButtons: mapping.scriptButtons,
                    info: mapping.info,
                    highlights: highlights
                )
                pluginMetadataMap[spec.id] = meta
                StoryDeclarativePluginSettings.saveMetadataMap(pluginMetadataMap)
                let tier = meta.compatibilityTier ?? .browserHostOnly
                let bridgeActive = StoryPluginBridgeSettings.isVirtualFetchBridgeActive()
                recordImportCheckLog(
                    spec: spec,
                    tier: tier,
                    summary: "\(tier.resolvedBadgeTitle(virtualBridgeActive: bridgeActive))：\(tier.resolvedDetailNote(virtualBridgeActive: bridgeActive))"
                )
                importErrorMessage = nil
                if tier == .partialWithBrowserNetworkHook {
                    importFeedbackIsNotice = !bridgeActive
                    importFeedbackMessage = bridgeActive
                        ? "已保存「\(spec.name)」（\(tier.resolvedBadgeTitle(virtualBridgeActive: true))）。脚本已落盘保存（不受 UserDefaults 4 MiB 限制），发包时将由常驻 ST-Host 虚拟网络桥自动接入。"
                        : "已保存「\(spec.name)」（\(tier.badgeTitle)）。脚本已落盘保存（不受 UserDefaults 4 MiB 限制）；面板与事件钩子可运行，虚拟网络桥当前未开启。"
                } else if spec.rules.isEmpty && spec.tools.isEmpty {
                    importFeedbackIsNotice = true
                    if !mapping.unmappedFeatures.isEmpty {
                        let hostList = formattedDiagnosticList(mapping.unmappedFeatures, limit: 6)
                        importFeedbackMessage = "已保存「\(spec.name)」（\(mapping.format.displayTitle)）。检测到需酒馆宿主 API（\(hostList)），暂不可原样执行，你可在列表中自主决定启停。"
                    } else {
                        importFeedbackMessage = "已保存「\(spec.name)」。暂未识别到可静态映射的规则或工具，你可在列表中自主决定启停。"
                    }
                } else {
                    importFeedbackIsNotice = false
                    importFeedbackMessage = "已静态映射「\(spec.name)」（\(spec.tools.count) 个工具 · \(spec.rules.count) 条规则）"
                    StoryHaptics.success()
                }
            } catch {
                importFeedbackMessage = nil
                importFeedbackIsNotice = false
                importErrorMessage = "读取插件脚本失败：\(error.localizedDescription)"
            }
        }
    }

    private func handleRemoteInstallResults(_ results: [StoryRemotePluginInstallResult]) {
        guard !results.isEmpty else { return }
        if results.count == 1, let first = results.first {
            handleSingleRemoteInstallResult(first)
            return
        }

        for result in results {
            let spec = result.spec
            upsertImportedPlugin(spec)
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
            let bridgeActive = StoryPluginBridgeSettings.isVirtualFetchBridgeActive()
            recordImportCheckLog(spec: spec, tier: tier, summary: "URL 多项导入 · \(tier.resolvedBadgeTitle(virtualBridgeActive: bridgeActive))")
        }
        StoryDeclarativePluginSettings.saveMetadataMap(pluginMetadataMap)
        importErrorMessage = nil
        importFeedbackIsNotice = false
        importFeedbackMessage = "已通过 URL 导入 \(results.count) 个插件脚本项，可在列表中查看兼容等级与运行回执。"
        StoryHaptics.success()
    }

    private func handleSingleRemoteInstallResult(_ result: StoryRemotePluginInstallResult) {
        let spec = result.spec
        upsertImportedPlugin(spec)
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
            summary: "URL 导入 · \(tier.resolvedBadgeTitle(virtualBridgeActive: bridgeActive))：\(tier.resolvedDetailNote(virtualBridgeActive: bridgeActive))"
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

        if let suite = normalizedSuite {
            pluginSuiteMap[spec.id] = suite
            StoryDeclarativePluginSettings.saveSuiteMap(pluginSuiteMap)
            if suite == StoryXiaoBaiXRuntimeSettings.suiteDisplayName {
                StoryXiaoBaiXRuntimeSettings.applySuiteInstallDefaults()
            }
            importFeedbackIsNotice = false
            importFeedbackMessage = "已安装「\(spec.name)」（\(spec.tools.count) 个工具 · \(spec.rules.count) 条规则），并已关联内置「\(suite)」"
            StoryHaptics.success()
            return
        }

        if pluginSuiteMap.removeValue(forKey: spec.id) != nil {
            StoryDeclarativePluginSettings.saveSuiteMap(pluginSuiteMap)
        }

        if tier == .partialWithBrowserNetworkHook {
            let bridgeActive = StoryPluginBridgeSettings.isVirtualFetchBridgeActive()
            let versionTag = normalizedVersion.map { " v\($0)" } ?? ""
            importFeedbackIsNotice = !bridgeActive
            importFeedbackMessage = bridgeActive
                ? "已安装「\(spec.name)」\(versionTag)（\(tier.resolvedBadgeTitle(virtualBridgeActive: true))）。脚本面板、事件钩子与 fetch 拦截已接入常驻 ST-Host 虚拟网络桥。"
                : "已安装「\(spec.name)」\(versionTag)（\(tier.badgeTitle)）。脚本面板与事件钩子可运行，虚拟网络桥当前未开启。"
            StoryHaptics.success()
            return
        }

        if spec.rules.isEmpty && spec.tools.isEmpty {
            let versionTag = normalizedVersion.map { " v\($0)" } ?? ""
            importFeedbackIsNotice = true
            if !result.unmappedFeatures.isEmpty {
                let hostList = formattedDiagnosticList(result.unmappedFeatures, limit: 6)
                importFeedbackMessage = "已保存「\(spec.name)」\(versionTag)。检测到需酒馆宿主 API（\(hostList)），暂不可原样执行，你可在列表中自主决定启停。"
            } else {
                importFeedbackMessage = "已保存「\(spec.name)」\(versionTag)。暂未识别到可静态映射的规则或工具，你可在列表中自主决定启停。"
            }
            return
        }

        let sourceHost = URL(string: result.sourceURL)?.host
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

    private func upsertImportedPlugin(_ spec: StoryDeclarativePluginSpec) {
        if let existingIndex = importedPlugins.firstIndex(where: { $0.id == spec.id }) {
            importedPlugins[existingIndex] = spec
        } else {
            importedPlugins.append(spec)
        }
        StoryDeclarativePluginSettings.saveAll(importedPlugins)
    }

    private func toggleImportedPlugin(id: String, enabled: Bool) {
        guard let index = importedPlugins.firstIndex(where: { $0.id == id }) else { return }
        importedPlugins[index] = StoryDeclarativePluginSettings.updatingEnabled(importedPlugins[index], to: enabled)
        StoryDeclarativePluginSettings.saveAll(importedPlugins)
    }

    private func deleteImportedPlugin(id: String) {
        importedPlugins.removeAll { $0.id == id }
        StoryDeclarativePluginSettings.saveAll(importedPlugins)
        StoryPluginBundleStorage.remove(forPluginID: id)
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

    private func sectionHeader(_ title: String) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(appearance.accent.opacity(0.8))
                .frame(width: 5, height: 5)
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(appearance.secondary)
                .tracking(0.35)
        }
        .padding(.horizontal, 4)
    }

    private var insetDivider: some View {
        Rectangle()
            .fill(appearance.edge.opacity(0.4))
            .frame(height: 0.5)
            .padding(.leading, 58)
    }

    private func pluginRow(
        icon: String,
        iconForeground: Color,
        iconBackground: Color,
        title: String,
        subtitle: String,
        badgeText: String,
        badgeForeground: Color,
        badgeBackground: Color,
        showsChevron: Bool
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: icon)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(iconForeground)
                .frame(width: 32, height: 32)
                .background(
                    iconBackground,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)

                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Text(badgeText)
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundStyle(badgeForeground)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(badgeBackground, in: Capsule())

            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.secondary.opacity(0.65))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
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

    @ObservedObject var model: LibraryViewModel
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
    @AppStorage(StoryTavernToolModeSettings.enabledKey) private var toolModeEnabled = false

    // Vector Memory
    @AppStorage(StoryVectorMemorySettings.enabledKey) private var vectorMemoryEnabled = false
    @AppStorage(StoryVectorMemorySettings.topKKey) private var vectorMemoryTopK = StoryVectorMemorySettings.defaultTopK

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedTab: XiaoBaiXTab = .render
    @State private var effectiveGlobalPresetID: String? = UserDefaults.standard.string(forKey: "story.globalPresetID")
    @State private var activeSummaryModelName: String?
    @State private var savedTextProfileCount: Int = 0
    @State private var importedPlugins: [StoryDeclarativePluginSpec] = []
    @State private var pluginMetadataMap: [String: StoryDeclarativePluginSettings.PluginImportMetadata] = [:]
    @State private var activeScriptPlugin: StoryDeclarativePluginSpec?
    @State private var regexRules: [StoryRegexRecord] = []
    @State private var sessionTitle: String?

    var body: some View {
        VStack(spacing: 0) {
            Picker("小白X 功能分区", selection: $selectedTab) {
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
                            customAnalysisPrompt: $customAnalysisPrompt,
                            onDisableRecurring: {
                                if let sessionID, let service = model.service {
                                    Task {
                                        await service.cancelStoryAnalyses(sessionID: sessionID)
                                    }
                                }
                            }
                        )

                        StoryPresetScheduledTasksSheet(
                            sessionID: sessionID ?? UUID(),
                            presetID: effectiveGlobalPresetID,
                            service: model.service,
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
            let hostTask = StoryPresetScheduledTask(
                id: plugin.id,
                name: plugin.name,
                commands: plugin.scriptSource ?? "",
                interval: 0,
                floorType: "all",
                triggerTiming: "after_ai",
                disabled: false,
                buttonActivated: true,
                autoEnabled: false,
                extractRegex: StoryPresetScheduledTask.defaultExtractRegex,
                scaffold: [],
                specialIndex: nil,
                specialRoleType: nil,
                historyDepth: nil,
                includeWorldInfo: false,
                userPrefEnabled: false,
                userPrefRole: "user",
                userPrefBefore: "",
                userPrefAfter: "",
                userPrefInsertAt: nil,
                userPrefText: "",
                cleanAnchors: [],
                cleanBlockTags: [],
                cleanStripComments: false,
                archiveCallEnabled: false,
                archiveAutoSync: false,
                archiveEntries: [:]
            )
            let emptyVersion = StoryPresetVersion(
                summary: StoryPresetSummary(id: "tavern-script", name: plugin.name, canSelect: true),
                entries: [],
                issues: [],
                parameters: [:],
                ignoredFields: [],
                regexRules: []
            )
            StoryTaskJSWebViewSheet(
                sessionID: sessionID ?? UUID(),
                task: hostTask,
                version: emptyVersion,
                variables: [:],
                service: model.service,
                appearance: appearance,
                initialScriptButtons: pluginMetadataMap[plugin.id]?.scriptButtons ?? [],
                onVersionUpdated: { _ in },
                onVariablesUpdated: { _ in }
            )
        }
        .task {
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
            importedPlugins = localSnapshot.0
            pluginMetadataMap = localSnapshot.1
            activeSummaryModelName = localSnapshot.2
            savedTextProfileCount = localSnapshot.3
            if let service = model.service {
                regexRules = (try? await service.storyRegexRules(sessionID: sessionID)) ?? []
                if let sessionID,
                   let sessions = try? await service.store.storySessions(),
                   let activeSession = sessions.first(where: { $0.id == sessionID }) {
                    sessionTitle = activeSession.bookTitle
                    if let pid = activeSession.presetID?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !pid.isEmpty {
                        effectiveGlobalPresetID = pid
                    } else {
                        let global = UserDefaults.standard.string(forKey: "story.globalPresetID")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                        effectiveGlobalPresetID = global.isEmpty ? nil : global
                    }
                } else {
                    let global = UserDefaults.standard.string(forKey: "story.globalPresetID")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    effectiveGlobalPresetID = global.isEmpty ? nil : global
                }
            } else {
                let global = UserDefaults.standard.string(forKey: "story.globalPresetID")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                effectiveGlobalPresetID = global.isEmpty ? nil : global
            }
        }
    }

    private var importedScriptsHostCard: some View {
        let scriptPlugins = importedPlugins.filter {
            !($0.scriptSource?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "terminal.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                Text("已导入脚本（ST-Host WebView）")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                Spacer(minLength: 4)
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
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(plugin.name)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(appearance.foreground)
                            if let buttons = pluginMetadataMap[plugin.id]?.scriptButtons, !buttons.isEmpty {
                                Text("按钮：\(buttons.joined(separator: "、"))")
                                    .font(.caption2)
                                    .foregroundStyle(appearance.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 4)
                        Button {
                            activeScriptPlugin = plugin
                        } label: {
                            Text("打开脚本面板")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(appearance.accent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(appearance.accentSoft.opacity(0.8), in: Capsule())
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
                Image(systemName: "brain.head.profile")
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
                Toggle("启用向量记忆", isOn: $vectorMemoryEnabled)
                    .labelsHidden()
                    .tint(appearance.accent)
            }

            if vectorMemoryEnabled {
                HStack(spacing: 8) {
                    Text("检索条数 (Top-K)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(appearance.foreground)
                    Spacer(minLength: 4)
                    Picker("Top-K", selection: $vectorMemoryTopK) {
                        ForEach(StoryVectorMemorySettings.topKOptions, id: \.self) { count in
                            Text("Top \(count)").tag(count)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 190)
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
}

@MainActor
private struct StoryXiaoBaiXRenderSectionCard: View {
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
                    subtitle: "自动把正文里的 HTML / 前端代码块渲染为可交互视图，适配自由创建前端",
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
    let onDisableRecurring: () -> Void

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
            .onChange(of: recurringAnalysisEnabled) { enabled in
                if !enabled {
                    onDisableRecurring()
                }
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
                    Text("允许模型通过 Function Calling 读写当前分支变量与世界书")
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
        let trimmedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedContent.isEmpty else { return }

        let parsedKeywords = keywordsText
            .components(separatedBy: CharacterSet(charactersIn: ",，\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let normalizedGroupName = StoryWorldBookGroupSettings.normalizedGroupName(groupNameText)

        let record = StoryWorldBookRecord(
            id: existing?.id ?? UUID().uuidString,
            sessionID: existing == nil ? sessionID : existing?.sessionID.flatMap(UUID.init(uuidString:)),
            keywords: constant ? [] : parsedKeywords,
            content: trimmedContent,
            constant: constant,
            priority: priority,
            scanDepth: existing?.scanDepth ?? 4,
            position: position,
            enabled: enabled,
            groupName: existing?.groupName,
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
    let onSave: (StoryRegexRecord) async throws -> Void

    @State private var name = ""
    @State private var pattern = ""
    @State private var replacement = ""
    @State private var stage: StoryRegexPipeline.Stage = .display
    @State private var priority = 0
    @State private var enabled = true
    @State private var isSaving = false
    @State private var errorMessage: String?

    @Environment(\.dismiss) private var dismiss

    private var canSave: Bool {
        !pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSaving
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("规则名称", text: $name)
                        .foregroundStyle(appearance.foreground)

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
            .navigationTitle("新增正则规则")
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
        let record = StoryRegexRecord(
            sessionID: sessionID,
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
                    Text("留空则仅填入草稿；配置后点击时会同步写入当前分支变量。")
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
    let onInstalled: ([StoryRemotePluginInstallResult]) -> Void
    @State private var urlText = ""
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
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .center) {
                            Text("扩展地址")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(appearance.secondary)

                            Spacer(minLength: 8)

                            if !urlText.isEmpty && !isInstalling {
                                Button("清空") {
                                    urlText = ""
                                    errorMessage = nil
                                }
                                .font(.caption.weight(.medium))
                                .foregroundStyle(appearance.secondary)
                                .buttonStyle(.plain)
                            }

                            Button {
                                pasteFromClipboard()
                            } label: {
                                Label("粘贴", systemImage: "doc.on.clipboard")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(appearance.accent)
                            }
                            .buttonStyle(.plain)
                            .disabled(isInstalling)
                            .accessibilityIdentifier("story.tavern.plugins.remoteInstall.paste")
                        }

                        TextField("https://example.com/plugin.json", text: $urlText)
                            .font(.footnote.monospaced())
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

                        Text("支持粘贴公开仓库地址（自动读取 manifest.json）、分支/文件直链，或任意 .json / .js 插件地址。注意带时效签名的临时附件链接过期后会返回 403/404，如失效请先保存本地再从文件导入。")
                            .font(.caption)
                            .foregroundStyle(appearance.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
                            .strokeBorder(appearance.edge.opacity(0.55), lineWidth: 0.5)
                            .allowsHitTesting(false)
                    }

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
                                Text("拉取并安装")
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
                let results = try await StoryTavernRemoteInstaller.installForOpenHost(from: targetURL)
                guard !Task.isCancelled, installGeneration == generation else { return }
                onInstalled(results)
                dismiss()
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
                return "远端文件超过 64 MiB 安全保护范围，未安装。"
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
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(colors.bg, in: Capsule())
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
            Text("预设 · \(presetName ?? "未指定")").lineLimit(2)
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
        let recent = logs.entries.filter { entry in
            entry.pluginID == plugin.id && entry.phase != .importCheck && (sessionID == nil || entry.sessionID == sessionID)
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
                        if let latest = recent.first { Text("执行引擎 · \(latest.engine.title)") }
                        Text("仅显示阶段、状态与耗时，不展示脚本异常原文。")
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
                Text("最近后端尝试 · \(attempt.receiptSummary) · \(attempt.durationMs) ms")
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
        return HStack(spacing: 4) {
            Circle()
                .fill(statusColor)
                .frame(width: 5, height: 5)
            Text(entry.receiptSummary)
                .font(.caption2)
                .foregroundStyle(statusColor)
                .fixedSize(horizontal: false, vertical: true)
            if entry.durationMs > 0 {
                Text("(\(entry.durationMs)ms)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(appearance.secondary)
            }
        }
    }
}

@MainActor
struct StoryPluginExecutionLogSection: View {
    let entries: [StoryPluginExecutionEntry]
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
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    Circle()
                        .fill(hasIssue ? appearance.sealAccent : (filteredEntries.isEmpty ? appearance.secondary.opacity(0.4) : appearance.accent))
                        .frame(width: 6, height: 6)
                    Text("运行与兼容回执")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                    Text(filteredEntries.isEmpty ? "暂无" : "\(filteredEntries.count) 条")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(appearance.secondary)
                    Spacer(minLength: 4)
                    if isExpanded && !filteredEntries.isEmpty {
                        Button("清除", action: onClear)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(appearance.secondary)
                            .buttonStyle(.plain)
                    }
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(appearance.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
                        .strokeBorder(appearance.edge.opacity(0.55), lineWidth: 0.5)
                }
            }
            .buttonStyle(.plain)

            if isExpanded {
                if filteredEntries.isEmpty {
                    Text("发送故事回合、触发工具或打开脚本面板后，这里会记录每次生效状态与耗时。")
                        .font(.caption)
                        .foregroundStyle(appearance.secondary)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
                } else {
                    VStack(spacing: 0) {
                        ForEach(Array(filteredEntries.enumerated()), id: \.element.id) { idx, entry in
                            if idx > 0 {
                                Rectangle()
                                    .fill(appearance.edge.opacity(0.4))
                                    .frame(height: 0.5)
                                    .padding(.leading, 14)
                            }
                            logRow(entry)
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

    private func logRow(_ entry: StoryPluginExecutionEntry) -> some View {
        let statusColor: Color = {
            switch entry.status {
            case .effective: return appearance.accent
            case .noOp: return appearance.secondary
            case .partialNetworkOnly, .timedOut, .failed: return appearance.sealAccent
            }
        }()
        return VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .center, spacing: 6) {
                Text(entry.pluginName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                    .lineLimit(1)
                Text(entry.phase.title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(appearance.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(appearance.subtleSurface, in: Capsule())
                Spacer(minLength: 4)
                Text(entry.networkReceipt != nil ? "共享" : (entry.status == .noOp ? "阶段结束" : entry.status.title))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(statusColor)
            }
            Text(entry.receiptSummary)
                .font(.footnote).foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                DisclosureGroup("高级详情") {
                    Text(entry.engine.title)
                        .font(.caption2).foregroundStyle(appearance.secondary)
                }
                .font(.caption)
                Spacer(minLength: 4)
                if entry.durationMs > 0 {
                    Text("\(entry.durationMs)ms")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(appearance.secondary)
                }
            }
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
                Image(systemName: "wand.and.rays")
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
            return "常驻宿主 + 虚拟 fetch 代理 + 副 API 联网（主 API Key 绝不暴露给 JS，工具冲突自动避让）"
        case .localOnly:
            return "允许插件通过虚拟 fetch 修改主请求，但禁止脚本向外部域名/副 API 发起请求"
        case .directBypass:
            return "暂时绕过第三方插件的网络拦截与重写，下一回合恢复纯粹原生请求"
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
                        bypassBridge = false
                    case .directBypass:
                        bypassBridge = true
                    }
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
