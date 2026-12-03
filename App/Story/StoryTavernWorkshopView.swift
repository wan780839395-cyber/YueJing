import Foundation
import ReaderDomain
import SwiftUI
import UniformTypeIdentifiers

/// Persisted user preference for background recurring story analysis (`StoryRecurringTaskPlugin`).
/// Defaults to disabled so no extra model request is ever sent without explicit opt-in.
enum StoryRecurringAnalysisSettings {
    static let enabledKey = "story.recurringAnalysis.enabled"
    static let intervalKey = "story.recurringAnalysis.interval"
    static let intervalOptions = [3, 5, 10]
    static let defaultInterval = 5

    static func normalizedInterval(_ value: Int) -> Int {
        intervalOptions.contains(value) ? value : defaultInterval
    }

    static func makePlugin(defaults: UserDefaults = .standard) -> StoryRecurringTaskPlugin {
        let enabled = defaults.bool(forKey: enabledKey)
        let storedInterval = defaults.integer(forKey: intervalKey)
        let interval = normalizedInterval(storedInterval)
        return StoryRecurringTaskPlugin(every: interval, enabled: enabled)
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
enum StoryDeclarativePluginSettings {
    static let storageKey = "story.tavern.declarativePlugins"

    static func loadAll(defaults: UserDefaults = .standard) -> [StoryDeclarativePluginSpec] {
        guard let data = defaults.data(forKey: storageKey) else { return [] }
        return (try? JSONDecoder().decode([StoryDeclarativePluginSpec].self, from: data)) ?? []
    }

    static func enabledPlugins(defaults: UserDefaults = .standard) -> [StoryDeclarativePluginSpec] {
        loadAll(defaults: defaults).filter(\.enabled)
    }

    static func saveAll(_ specs: [StoryDeclarativePluginSpec], defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(specs) else { return }
        defaults.set(data, forKey: storageKey)
    }

    static func updatingEnabled(_ spec: StoryDeclarativePluginSpec, to enabled: Bool) -> StoryDeclarativePluginSpec {
        guard let encoded = try? JSONEncoder().encode(spec),
              var object = (try? JSONSerialization.jsonObject(with: encoded)) as? [String: Any] else {
            return spec
        }
        object["enabled"] = enabled
        guard let updatedData = try? JSONSerialization.data(withJSONObject: object),
              let updated = try? JSONDecoder().decode(StoryDeclarativePluginSpec.self, from: updatedData) else {
            return spec
        }
        return updated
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
        NotificationCenter.default.post(name: didChangeNotification, object: nil)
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

    @State private var activeTab: SectionTab = .worldBook
    @State private var worldBookEntries: [StoryWorldBookRecord] = []
    @State private var worldBookGroupMap: [String: String] = StoryWorldBookGroupSettings.loadMap()
    @State private var regexRules: [StoryRegexRecord] = []
    @State private var quickActions: [StoryQuickAction] = StoryQuickActionSettings.loadAll()
    @State private var isLoading = false
    @State private var isImportingWorldBook = false
    @State private var togglingWorldBookGroup: String?
    @State private var errorMessage: String?
    @State private var feedbackMessage: String?

    @State private var isPresentingWorldBookEditor = false
    @State private var isPresentingWorldBookImporter = false
    @State private var isPresentingRegexEditor = false
    @State private var isPresentingQuickActionEditor = false
    @State private var isPresentingQuickRepliesImporter = false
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
        }
        .sheet(isPresented: $isPresentingWorldBookEditor) {
            StoryWorldBookEditorSheet(
                appearance: appearance,
                sessionID: sessionID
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
        .background {
            ZStack {
                Color.clear
                    .fileImporter(
                        isPresented: $isPresentingWorldBookImporter,
                        allowedContentTypes: [.json],
                        allowsMultipleSelection: false
                    ) { result in
                        handleWorldBookImport(result)
                    }
                Color.clear
                    .fileImporter(
                        isPresented: $isPresentingQuickRepliesImporter,
                        allowedContentTypes: [.json],
                        allowsMultipleSelection: false
                    ) { result in
                        handleQuickRepliesImport(result)
                    }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .onAppear {
            worldBookGroupMap = StoryWorldBookGroupSettings.loadMap()
            quickActions = StoryQuickActionSettings.loadAll()
            triggerReload()
        }
        .onDisappear {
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
        (recurringAnalysisEnabled ? 1 : 0)
            + (toolModeEnabled ? 1 : 0)
            + (vectorMemoryEnabled ? 1 : 0)
    }

    private var pluginsActiveSummary: String? {
        let selectedInterval = StoryRecurringAnalysisSettings.normalizedInterval(recurringAnalysisInterval)
        let selectedTopK = StoryVectorMemorySettings.normalizedTopK(vectorMemoryTopK)
        var parts: [String] = []
        if recurringAnalysisEnabled {
            parts.append("每 \(selectedInterval) 幕分析")
        }
        if toolModeEnabled {
            parts.append("工具调用")
        }
        if vectorMemoryEnabled {
            parts.append("召回 \(selectedTopK) 条")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var pluginsEntryCard: some View {
        NavigationLink {
            StoryPluginListView(
                model: model,
                appearance: appearance,
                sessionID: sessionID
            )
        } label: {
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
                VStack(alignment: .leading, spacing: 10) {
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
            isPresentingWorldBookImporter = true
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
        .disabled(isImportingWorldBook || togglingWorldBookGroup != nil || model.service == nil)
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
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(regexRules) { rule in
                        regexRow(rule)
                    }
                }
            }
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
                VStack(alignment: .leading, spacing: 10) {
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
            isPresentingQuickRepliesImporter = true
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
            feedbackMessage = "已删除正则规则。"
            errorMessage = nil
        } catch {
            errorMessage = "删除正则失败：\(error.localizedDescription)"
        }
    }

    private func handleWorldBookImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure:
            feedbackMessage = nil
            errorMessage = "无法读取所选世界书文件，请重试。"
        case .success(let urls):
            guard let url = urls.first else { return }
            guard let service = model.service else {
                feedbackMessage = nil
                errorMessage = "本地存储尚未就绪，请稍后再试。"
                return
            }

            let data: Data
            let accessed = url.startAccessingSecurityScopedResource()
            do {
                defer {
                    if accessed {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
                data = try Data(contentsOf: url)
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
                        let record = StoryWorldBookRecord(
                            sessionID: entry.sessionID ?? targetSessionID,
                            keywords: entry.keywords,
                            content: entry.content,
                            constant: entry.constant,
                            priority: entry.order,
                            scanDepth: max(0, entry.scanDepth ?? 4),
                            position: entry.position,
                            enabled: entry.enabled
                        )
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

    private func handleQuickRepliesImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure:
            feedbackMessage = nil
            errorMessage = "无法读取所选 Quick Replies 文件，请重试。"
        case .success(let urls):
            guard let url = urls.first else { return }

            let data: Data
            let accessed = url.startAccessingSecurityScopedResource()
            do {
                defer {
                    if accessed {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
                data = try Data(contentsOf: url)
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
    @AppStorage(StoryVectorMemorySettings.enabledKey) private var vectorMemoryEnabled = false
    @AppStorage(StoryVectorMemorySettings.topKKey) private var vectorMemoryTopK = StoryVectorMemorySettings.defaultTopK
    private struct UnmappedPluginAlert: Identifiable {
        let id = UUID()
        let pluginName: String
        let features: [String]
        let mappedRuleCount: Int
    }

    @State private var importedPlugins: [StoryDeclarativePluginSpec] = StoryDeclarativePluginSettings.loadAll()
    @State private var isPresentingPluginImporter = false
    @State private var isPresentingScriptMapperImporter = false
    @State private var unmappedPluginAlert: UnmappedPluginAlert?
    @State private var importErrorMessage: String?
    @State private var importFeedbackMessage: String?
    private var xiaoBaiXStatusBadge: (title: String, isHighlighted: Bool) {
        if recurringAnalysisEnabled && toolModeEnabled {
            let interval = StoryRecurringAnalysisSettings.normalizedInterval(recurringAnalysisInterval)
            return ("每 \(interval) 幕 · 工具", true)
        }
        if recurringAnalysisEnabled {
            let interval = StoryRecurringAnalysisSettings.normalizedInterval(recurringAnalysisInterval)
            return ("每 \(interval) 幕", true)
        }
        if toolModeEnabled {
            return ("工具已开", true)
        }
        return ("未开启", false)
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
                VStack(alignment: .leading, spacing: 8) {
                    sectionHeader("扩展")

                    VStack(spacing: 0) {
                        NavigationLink {
                            StoryXiaoBaiXSettingsView(
                                model: model,
                                appearance: appearance,
                                sessionID: sessionID
                            )
                        } label: {
                            pluginRow(
                                icon: "sparkles.rectangle.stack",
                                iconForeground: appearance.accent,
                                iconBackground: appearance.accentSoft,
                                title: "小白X 兼容套件",
                                subtitle: "循环分析 · 工具调用",
                                badgeText: xiaoBaiXStatusBadge.title,
                                badgeForeground: xiaoBaiXStatusBadge.isHighlighted ? appearance.accent : appearance.secondary,
                                badgeBackground: xiaoBaiXStatusBadge.isHighlighted ? appearance.accentSoft : appearance.subtleSurface,
                                showsChevron: true
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("story.tavern.plugins.xiaobaix")

                        insetDivider

                        NavigationLink {
                            StoryVectorMemorySettingsView(appearance: appearance)
                        } label: {
                            pluginRow(
                                icon: "doc.text.magnifyingglass",
                                iconForeground: appearance.accent,
                                iconBackground: appearance.accentSoft,
                                title: "向量记忆增强",
                                subtitle: "当前分支语义召回",
                                badgeText: vectorMemoryStatusBadge.title,
                                badgeForeground: vectorMemoryStatusBadge.isHighlighted ? appearance.accent : appearance.secondary,
                                badgeBackground: vectorMemoryStatusBadge.isHighlighted ? appearance.accentSoft : appearance.subtleSurface,
                                showsChevron: true
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("story.tavern.plugins.vectorMemory")
                    }
                    .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
                            .strokeBorder(appearance.edge.opacity(0.55), lineWidth: 0.5)
                    }
                }

                declarativePluginsSection

                VStack(alignment: .leading, spacing: 8) {
                    sectionHeader("内置")

                    pluginRow(
                        icon: "point.3.connected.trianglepath.dotted",
                        iconForeground: appearance.sealAccent,
                        iconBackground: appearance.sealSoft,
                        title: "分支变量状态",
                        subtitle: "自动维护角色状态与关键变量",
                        badgeText: "已内置",
                        badgeForeground: appearance.sealAccent,
                        badgeBackground: appearance.sealSoft,
                        showsChevron: false
                    )
                    .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
                            .strokeBorder(appearance.edge.opacity(0.55), lineWidth: 0.5)
                    }
                    .accessibilityIdentifier("story.tavern.plugins.branchVariables")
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
        .navigationTitle("插件与扩展")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(appearance.page, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
        .accessibilityIdentifier("story.tavern.plugins.list")
        .onAppear {
            importedPlugins = StoryDeclarativePluginSettings.loadAll()
        }
        .background {
            ZStack {
                Color.clear
                    .fileImporter(
                        isPresented: $isPresentingPluginImporter,
                        allowedContentTypes: [.json],
                        allowsMultipleSelection: false
                    ) { result in
                        handlePluginImport(result)
                    }
                Color.clear
                    .fileImporter(
                        isPresented: $isPresentingScriptMapperImporter,
                        allowedContentTypes: [.javaScript, .plainText],
                        allowsMultipleSelection: false
                    ) { result in
                        handleScriptPluginMapping(result)
                    }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .alert(
            "部分脚本能力无法静态映射",
            isPresented: Binding(
                get: { unmappedPluginAlert != nil },
                set: { presented in
                    if !presented { unmappedPluginAlert = nil }
                }
            ),
            presenting: unmappedPluginAlert
        ) { _ in
            Button("知道了", role: .cancel) {
                unmappedPluginAlert = nil
            }
            .accessibilityIdentifier("story.tavern.plugins.unmappedAlert.dismiss")
        } message: { info in
            Text(unmappedAlertMessage(for: info))
        }
    }

    private var declarativePluginsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionHeader("第三方插件规则")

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

            if let importErrorMessage {
                importStatusBanner(isError: true, message: importErrorMessage)
            } else if let importFeedbackMessage {
                importStatusBanner(isError: false, message: importFeedbackMessage)
            }

            VStack(spacing: 0) {
                if importedPlugins.isEmpty {
                    HStack(alignment: .center, spacing: 12) {
                        Image(systemName: "doc.badge.plus")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(appearance.secondary)
                            .frame(width: 32, height: 32)
                            .background(
                                appearance.subtleSurface,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )

                        VStack(alignment: .leading, spacing: 2) {
                            Text("尚未导入第三方插件规则")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(appearance.foreground)
                            Text("支持导入 .json 声明式规则，或静态映射 .js 脚本（仅保存在本机，不执行 JS）")
                                .font(.caption)
                                .foregroundStyle(appearance.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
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

    private var importPluginJsonButton: some View {
        Button {
            importErrorMessage = nil
            importFeedbackMessage = nil
            isPresentingPluginImporter = true
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "square.and.arrow.down")
                    .font(.caption.weight(.semibold))
                Text("导入插件规则 (.json)")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(appearance.accent)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .frame(minHeight: 32)
            .background(appearance.accentSoft, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("story.tavern.plugins.importJson")
    }

    private var mapPluginScriptButton: some View {
        Button {
            importErrorMessage = nil
            importFeedbackMessage = nil
            isPresentingScriptMapperImporter = true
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
        .accessibilityIdentifier("story.tavern.plugins.mapScript")
    }

    private func importedPluginRow(_ plugin: StoryDeclarativePluginSpec) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: "curlybraces.square")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(plugin.enabled ? appearance.accent : appearance.secondary)
                .frame(width: 32, height: 32)
                .background(
                    plugin.enabled ? appearance.accentSoft : appearance.subtleSurface,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(plugin.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                    .lineLimit(1)

                Text("\(plugin.tools.count) 个工具 · \(plugin.rules.count) 条规则")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(appearance.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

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

    private func importStatusBanner(isError: Bool, message: String) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle" : "checkmark.circle")
                .font(.caption.weight(.semibold))
                .foregroundStyle(isError ? appearance.sealAccent : appearance.accent)
            Text(message)
                .font(.caption)
                .foregroundStyle(appearance.foreground)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            (isError ? appearance.sealSoft : appearance.accentSoft),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
    }

    private func handlePluginImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure:
            importFeedbackMessage = nil
            importErrorMessage = "无法读取所选文件，请重试。"
        case .success(let urls):
            guard let url = urls.first else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            do {
                let data = try Data(contentsOf: url)
                let spec = try JSONDecoder().decode(StoryDeclarativePluginSpec.self, from: data)
                let trimmedID = spec.id.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedName = spec.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedID.isEmpty, !trimmedName.isEmpty else {
                    importFeedbackMessage = nil
                    importErrorMessage = "插件规则缺少有效的 id 或名称。"
                    return
                }
                if let existingIndex = importedPlugins.firstIndex(where: { $0.id == spec.id }) {
                    importedPlugins[existingIndex] = spec
                } else {
                    importedPlugins.append(spec)
                }
                StoryDeclarativePluginSettings.saveAll(importedPlugins)
                importErrorMessage = nil
                importFeedbackMessage = "已导入「\(spec.name)」"
            } catch is DecodingError {
                importFeedbackMessage = nil
                importErrorMessage = "JSON 解析失败，请确认文件符合插件规则格式。"
            } catch {
                importFeedbackMessage = nil
                importErrorMessage = "读取插件规则文件失败。"
            }
        }
    }

    private func handleScriptPluginMapping(_ result: Result<[URL], Error>) {
        switch result {
        case .failure:
            importFeedbackMessage = nil
            importErrorMessage = "无法读取所选脚本文件，请重试。"
        case .success(let urls):
            guard let url = urls.first else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            do {
                let data = try Data(contentsOf: url)
                guard let text = String(data: data, encoding: .utf8) else {
                    importFeedbackMessage = nil
                    importErrorMessage = "仅支持 UTF-8 编码的插件脚本文件。"
                    return
                }
                let mapping = StoryTavernPluginMapper.map(manifestJSON: nil, scriptSource: text)
                let spec = mapping.spec
                if let existingIndex = importedPlugins.firstIndex(where: { $0.id == spec.id }) {
                    importedPlugins[existingIndex] = spec
                } else {
                    importedPlugins.append(spec)
                }
                StoryDeclarativePluginSettings.saveAll(importedPlugins)
                importErrorMessage = nil
                if mapping.unmappedFeatures.isEmpty {
                    importFeedbackMessage = "已静态映射「\(spec.name)」（\(spec.tools.count) 个工具 · \(spec.rules.count) 条规则）"
                    StoryHaptics.success()
                } else {
                    importFeedbackMessage = "已存入「\(spec.name)」（默认停用，含 \(mapping.unmappedFeatures.count) 项未映射宿主依赖）"
                    unmappedPluginAlert = UnmappedPluginAlert(
                        pluginName: spec.name,
                        features: mapping.unmappedFeatures,
                        mappedRuleCount: spec.rules.count
                    )
                }
            } catch {
                importFeedbackMessage = nil
                importErrorMessage = "读取插件脚本失败：\(error.localizedDescription)"
            }
        }
    }

    private func unmappedAlertMessage(for info: UnmappedPluginAlert) -> String {
        let items = info.features
            .map { "• \(localizedUnmappedFeature($0))" }
            .joined(separator: "\n")
        return "「\(info.pluginName)」已保存至列表并默认停用（已映射 \(info.mappedRuleCount) 条声明式规则）。以下宿主依赖无法静态映射且不会执行：\n\n\(items)"
    }

    private func localizedUnmappedFeature(_ raw: String) -> String {
        switch raw {
        case "/xbgen":
            return "/xbgen（酒馆前端生成命令）"
        case "generate_interceptor":
            return "generate_interceptor（生成拦截钩子）"
        case "fetch", "XMLHttpRequest", "WebSocket", "axios", "ajax":
            return "\(raw)（外部网络请求）"
        case "querySelector", "querySelectorAll", "createElement", "appendChild", "addEventListener", "getElementById":
            return "\(raw)（浏览器 DOM 操作）"
        case "unsupported script syntax":
            return "不支持的脚本控制流或动态语法"
        case "script size limit":
            return "脚本体积超过 512 KB 上限"
        case "ambiguous command binding":
            return "命令与工具绑定关系不明确"
        case "requires", "dependencies":
            return "\(raw)（外部扩展依赖）"
        default:
            if raw.hasPrefix("document.") || raw.hasPrefix("window.") {
                return "\(raw)（浏览器 DOM / 宿主对象）"
            }
            if raw.hasPrefix("missing tool handler: ") {
                let toolName = String(raw.dropFirst("missing tool handler: ".count))
                return "缺少工具实现：\(toolName)"
            }
            return raw
        }
    }

    private func toggleImportedPlugin(id: String, enabled: Bool) {
        guard let index = importedPlugins.firstIndex(where: { $0.id == id }) else { return }
        importedPlugins[index] = StoryDeclarativePluginSettings.updatingEnabled(importedPlugins[index], to: enabled)
        StoryDeclarativePluginSettings.saveAll(importedPlugins)
    }

    private func deleteImportedPlugin(id: String) {
        importedPlugins.removeAll { $0.id == id }
        StoryDeclarativePluginSettings.saveAll(importedPlugins)
        importErrorMessage = nil
        importFeedbackMessage = nil
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(appearance.secondary)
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
    @ObservedObject var model: LibraryViewModel
    let appearance: LibraryAppearance
    var sessionID: UUID? = nil

    @AppStorage(StoryRecurringAnalysisSettings.enabledKey) private var recurringAnalysisEnabled = false
    @AppStorage(StoryRecurringAnalysisSettings.intervalKey) private var recurringAnalysisInterval = StoryRecurringAnalysisSettings.defaultInterval
    @AppStorage(StoryTavernToolModeSettings.enabledKey) private var toolModeEnabled = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var primaryButtonForeground: Color {
        appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                recurringAnalysisCard
                toolModeCard
            }
            .padding(.horizontal, LibraryAppearance.horizontalInset)
            .padding(.top, 12)
            .padding(.bottom, 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(appearance.page.ignoresSafeArea())
        .foregroundStyle(appearance.foreground)
        .tint(appearance.accent)
        .navigationTitle("小白X 兼容套件")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(appearance.page, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
        .accessibilityIdentifier("story.tavern.plugins.xiaobaix.settings")
    }

    private var recurringAnalysisCard: some View {
        let selectedInterval = StoryRecurringAnalysisSettings.normalizedInterval(recurringAnalysisInterval)
        return VStack(alignment: .leading, spacing: 12) {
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

            Rectangle()
                .fill(appearance.edge.opacity(0.4))
                .frame(height: 0.5)

            HStack(alignment: .center, spacing: 8) {
                Text("触发间隔")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(appearance.secondary)

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    ForEach(StoryRecurringAnalysisSettings.intervalOptions, id: \.self) { interval in
                        let isSelected = selectedInterval == interval
                        Button {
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
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay { cardBorder(appearance.edge.opacity(0.55)) }
        .onChange(of: recurringAnalysisEnabled) { enabled in
            if !enabled, let sessionID, let service = model.service {
                Task {
                    await service.cancelStoryAnalyses(sessionID: sessionID)
                }
            }
        }
        .accessibilityIdentifier("story.tavern.recurringAnalysis.card")
    }

    private var toolModeCard: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("工具调用模式")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                Text("允许模型只读查询当前分支状态")
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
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
        .overlay { cardBorder(appearance.edge.opacity(0.55)) }
        .accessibilityIdentifier("story.tavern.toolMode.card")
    }

    private func cardBorder(_ color: Color) -> some View {
        RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
            .strokeBorder(color, lineWidth: 0.5)
    }
}

// MARK: - Vector Memory Settings View (Level 3)

@MainActor
struct StoryVectorMemorySettingsView: View {
    let appearance: LibraryAppearance

    @AppStorage(StoryVectorMemorySettings.enabledKey) private var vectorMemoryEnabled = false
    @AppStorage(StoryVectorMemorySettings.topKKey) private var vectorMemoryTopK = StoryVectorMemorySettings.defaultTopK

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var primaryButtonForeground: Color {
        appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                vectorMemoryCard
            }
            .padding(.horizontal, LibraryAppearance.horizontalInset)
            .padding(.top, 12)
            .padding(.bottom, 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(appearance.page.ignoresSafeArea())
        .foregroundStyle(appearance.foreground)
        .tint(appearance.accent)
        .navigationTitle("向量记忆增强")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(appearance.page, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
        .accessibilityIdentifier("story.tavern.plugins.vectorMemory.settings")
    }

    private var vectorMemoryCard: some View {
        let selectedTopK = StoryVectorMemorySettings.normalizedTopK(vectorMemoryTopK)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("启用向量记忆")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                    Text("仅在当前分支内按语义召回历史幕次")
                        .font(.caption)
                        .foregroundStyle(appearance.secondary)
                }

                Spacer(minLength: 8)

                Toggle("", isOn: $vectorMemoryEnabled)
                    .labelsHidden()
                    .tint(appearance.accent)
                    .accessibilityLabel("启用向量记忆")
                    .accessibilityIdentifier("story.tavern.vectorMemory.toggle")
            }

            Rectangle()
                .fill(appearance.edge.opacity(0.4))
                .frame(height: 0.5)

            HStack(alignment: .center, spacing: 8) {
                Text("召回条数")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(appearance.secondary)

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    ForEach(StoryVectorMemorySettings.topKOptions, id: \.self) { count in
                        let isSelected = selectedTopK == count
                        Button {
                            if reduceMotion {
                                vectorMemoryTopK = count
                            } else {
                                withAnimation(.easeOut(duration: 0.16)) {
                                    vectorMemoryTopK = count
                                }
                            }
                        } label: {
                            Text("\(count) 条")
                                .font(.caption.weight(isSelected ? .semibold : .medium).monospacedDigit())
                                .foregroundStyle(
                                    isSelected
                                        ? (vectorMemoryEnabled ? primaryButtonForeground : appearance.foreground)
                                        : appearance.secondary
                                )
                                .padding(.horizontal, 10)
                                .frame(minHeight: 30)
                                .background(
                                    isSelected
                                        ? (vectorMemoryEnabled ? appearance.accent : appearance.subtleSurface)
                                        : appearance.subtleSurface.opacity(0.6),
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                )
                                .overlay {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(
                                            isSelected && !vectorMemoryEnabled
                                                ? appearance.edge.opacity(0.8)
                                                : Color.clear,
                                            lineWidth: 0.5
                                        )
                                }
                        }
                        .buttonStyle(.plain)
                        .disabled(!vectorMemoryEnabled)
                        .opacity(vectorMemoryEnabled ? 1 : 0.5)
                        .accessibilityIdentifier("story.tavern.vectorMemory.topK.\(count)")
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay { cardBorder(appearance.edge.opacity(0.55)) }
        .accessibilityIdentifier("story.tavern.vectorMemory.card")
    }

    private func cardBorder(_ color: Color) -> some View {
        RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
            .strokeBorder(color, lineWidth: 0.5)
    }
}

// MARK: - WorldBook Editor Sheet

@MainActor
private struct StoryWorldBookEditorSheet: View {
    let appearance: LibraryAppearance
    let sessionID: UUID?
    let onSave: (StoryWorldBookRecord, String?) async throws -> Void

    @State private var groupNameText = ""
    @State private var keywordsText = ""
    @State private var constant = false
    @State private var priority = 0
    @State private var position: StoryWorldBook.Position = .beforeHistory
    @State private var content = ""
    @State private var enabled = true
    @State private var isSaving = false
    @State private var errorMessage: String?

    @Environment(\.dismiss) private var dismiss

    private var canSave: Bool {
        !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSaving
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("触发条件") {
                    TextField("分组名称（可选）", text: $groupNameText)
                        .accessibilityIdentifier("story.tavern.worldbook.editor.groupName")

                    Toggle("常驻注入", isOn: $constant)
                        .tint(appearance.accent)

                    if !constant {
                        TextField("关键词（逗号或换行分隔）", text: $keywordsText)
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
                }

                Section("条目内容") {
                    TextEditor(text: $content)
                        .frame(minHeight: 140)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(appearance.sealAccent)
                    }
                }
            }
            .navigationTitle("新增世界书条目")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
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
        let trimmedContent = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedContent.isEmpty else { return }

        let parsedKeywords = keywordsText
            .components(separatedBy: CharacterSet(charactersIn: ",，\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let normalizedGroupName = StoryWorldBookGroupSettings.normalizedGroupName(groupNameText)

        let record = StoryWorldBookRecord(
            sessionID: sessionID,
            keywords: constant ? [] : parsedKeywords,
            content: trimmedContent,
            constant: constant,
            priority: priority,
            position: position,
            enabled: enabled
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
                Section("规则信息") {
                    TextField("规则名称", text: $name)

                    Picker("作用阶段", selection: $stage) {
                        Text("仅展示").tag(StoryRegexPipeline.Stage.display)
                        Text("历史提示词").tag(StoryRegexPipeline.Stage.promptHistory)
                    }

                    Stepper("优先级：\(priority)", value: $priority, in: -100...999)

                    Toggle("启用", isOn: $enabled)
                        .tint(appearance.accent)
                }

                Section("表达式与替换") {
                    TextField("正则表达式", text: $pattern)
                        .font(.footnote.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)

                    TextField("替换串（留空即删除）", text: $replacement)
                        .font(.footnote.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(true)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(appearance.sealAccent)
                    }
                }
            }
            .navigationTitle("新增正则规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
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
                Section("动作名称") {
                    TextField("例如：环顾四周 / 查探线索", text: $title)
                        .accessibilityIdentifier("story.tavern.quickAction.editor.title")
                }

                Section {
                    TextEditor(text: $draftText)
                        .frame(minHeight: 96)
                        .accessibilityIdentifier("story.tavern.quickAction.editor.draft")
                } header: {
                    Text("填入草稿文本（可选）")
                } footer: {
                    Text("在剧场点击该快捷动作时，仅将文本填入可编辑输入框，绝不自动发送请求。")
                }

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
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                        TextField("变量值", text: $pendingVarValue)
                            .font(.footnote.monospaced())
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                        Button("添加") {
                            commitPendingVariable()
                        }
                        .font(.footnote.weight(.semibold))
                        .disabled(trimmedPendingKey.isEmpty)
                    }
                } header: {
                    Text("同步更新分支变量（可选）")
                } footer: {
                    Text("留空则仅填入草稿；配置后点击时会同步写入当前分支变量。")
                }
            }
            .navigationTitle("新增快捷动作")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        submit()
                    }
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
