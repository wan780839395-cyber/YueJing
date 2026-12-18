import Combine
import ReaderDomain
import SwiftUI

struct StorySettingsBadgeSnapshot: Equatable {
    var imageModelName: String? = nil
    var deckCount: Int? = nil
    var recapEntryCount: Int = 0
    var characterVisualCount: Int = 0
}

@MainActor
final class StorySettingsPresentationStore: ObservableObject {
    @Published var isPresented: Bool = false
    @Published var badgeSnapshot = StorySettingsBadgeSnapshot()
    var pendingDismissAction: (@MainActor () -> Void)?
    var pendingProfileDismissAction: (@MainActor () -> Void)?

    private(set) var ownsSheet = false

    func present() {
        guard !ownsSheet else { return }
        ownsSheet = true
        isPresented = true
    }

    func completeDismissal(onReturnToStage: @MainActor () -> Void) {
        guard ownsSheet, !isPresented else { return }
        ownsSheet = false
        let action = pendingDismissAction
        pendingDismissAction = nil
        if let action { action() } else { onReturnToStage() }
    }

    func reset() {
        pendingDismissAction = nil
        pendingProfileDismissAction = nil
        ownsSheet = false
        if isPresented { isPresented = false }
    }
}

/// The theater owns this holder. Only the sheet host observes presentation and badge changes.
@MainActor
final class StorySettingsPresentationHolder: ObservableObject {
    let store = StorySettingsPresentationStore()
}

@MainActor
struct StorySettingsSheetHost: View {
    @ObservedObject var store: StorySettingsPresentationStore
    let service: LibraryService?
    let sessionID: UUID
    let onReturnToStage: @MainActor () -> Void
    let appearance: LibraryAppearance
    let style: StoryResolvedStyle
    let currentSequence: Int
    let activePresetName: String?
    let modelName: String?
    let pendingMemoryCount: Int
    let queuedFailureCount: Int
    let hasCustomOpening: Bool
    let isImmersiveReading: Bool
    let canDelete: Bool
    let isBusyWithTurn: Bool
    let onOpenConfigCenter: () -> Void
    let onSelectPreset: () -> Void
    let onOpenModelConfig: () -> Void
    let onOpenExtensionsHub: () -> Void
    let onOpenVisualStyle: () -> Void
    let onRefreshTurns: () -> Void
    let onToggleImmersive: () -> Void
    let onOpenMemory: () -> Void
    let onOpenRecap: () -> Void
    let onOpenBranchGraph: () -> Void
    let onOpenImageGallery: () -> Void
    let onOpenOpeningEditor: () -> Void
    let onOpenPeople: () -> Void
    let onOpenDeck: () -> Void
    let onOpenCharacterVisuals: () -> Void
    let onOpenRequestLog: () -> Void
    let onDeleteSession: (() -> Void)?

    var body: some View {
        Color.clear
            .sheet(isPresented: $store.isPresented, onDismiss: { store.completeDismissal(onReturnToStage: onReturnToStage) }) {
                StoryTheaterSettingsSheet(
                    service: service,
                    appearance: appearance,
                    style: style,
                    currentSequence: currentSequence,
                    activePresetName: activePresetName,
                    modelName: modelName,
                    imageModelName: store.badgeSnapshot.imageModelName,
                    pendingMemoryCount: pendingMemoryCount,
                    queuedFailureCount: queuedFailureCount,
                    recapEntryCount: store.badgeSnapshot.recapEntryCount,
                    sessionID: sessionID,
                    characterVisualCount: store.badgeSnapshot.characterVisualCount,
                    deckCount: store.badgeSnapshot.deckCount,
                    hasCustomOpening: hasCustomOpening,
                    isImmersiveReading: isImmersiveReading,
                    canDelete: canDelete,
                    isBusyWithTurn: isBusyWithTurn,
                    onOpenConfigCenter: onOpenConfigCenter,
                    onSelectPreset: onSelectPreset,
                    onOpenModelConfig: onOpenModelConfig,
                    onOpenExtensionsHub: onOpenExtensionsHub,
                    onOpenVisualStyle: onOpenVisualStyle,
                    onRefreshTurns: onRefreshTurns,
                    onToggleImmersive: onToggleImmersive,
                    onOpenMemory: onOpenMemory,
                    onOpenRecap: onOpenRecap,
                    onOpenBranchGraph: onOpenBranchGraph,
                    onOpenImageGallery: onOpenImageGallery,
                    onOpenOpeningEditor: onOpenOpeningEditor,
                    onOpenPeople: onOpenPeople,
                    onOpenDeck: onOpenDeck,
                    onOpenCharacterVisuals: onOpenCharacterVisuals,
                    onOpenRequestLog: onOpenRequestLog,
                    onDeleteSession: onDeleteSession
                )
            }
    }
}

// Keep the iOS 16 sheet and each section in separate view types. Off-screen
// sections can then be constructed as they approach the scroll viewport.
@MainActor
private struct StoryTheaterSettingsSheet: View {
    let service: LibraryService?
    let appearance: LibraryAppearance
    let style: StoryResolvedStyle
    let currentSequence: Int
    let activePresetName: String?
    let modelName: String?
    let imageModelName: String?
    let pendingMemoryCount: Int
    let queuedFailureCount: Int
    let recapEntryCount: Int
    let sessionID: UUID
    let characterVisualCount: Int
    let deckCount: Int?
    let hasCustomOpening: Bool
    let isImmersiveReading: Bool
    let canDelete: Bool
    let isBusyWithTurn: Bool
    let onOpenConfigCenter: () -> Void
    let onSelectPreset: () -> Void
    let onOpenModelConfig: () -> Void
    let onOpenExtensionsHub: () -> Void
    let onOpenVisualStyle: () -> Void
    let onRefreshTurns: () -> Void
    let onToggleImmersive: () -> Void
    let onOpenMemory: () -> Void
    let onOpenRecap: () -> Void
    let onOpenBranchGraph: () -> Void
    let onOpenImageGallery: () -> Void
    let onOpenOpeningEditor: () -> Void
    let onOpenPeople: () -> Void
    let onOpenDeck: () -> Void
    let onOpenCharacterVisuals: () -> Void
    let onOpenRequestLog: () -> Void
    let onDeleteSession: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    fileprivate enum SettingsSubpageRoute: Hashable {
        case sessionProgress
        case readingDisplay
        case livingWorld
        case activity
        case illustrationRules
        case extensionsWorkshop
        case pluginSettings
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    StoryTheaterSettingsOverview(
                        appearance: appearance,
                        style: style,
                        currentSequence: currentSequence,
                        activePresetName: activePresetName,
                        modelName: modelName,
                        queuedFailureCount: queuedFailureCount,
                        onOpenModelConfig: onOpenModelConfig,
                        onOpenVisualStyle: onOpenVisualStyle,
                        onOpenRequestLog: onOpenRequestLog
                    )

                    StoryFeatureShortcuts(
                        appearance: appearance, sessionID: sessionID, deckCount: deckCount,
                        visualCount: characterVisualCount, onOpenDeck: onOpenDeck,
                        onOpenPeople: onOpenPeople, onOpenCharacterVisuals: onOpenCharacterVisuals
                    )

                    StoryTheaterArchiveSettings(
                        appearance: appearance,
                        pendingMemoryCount: pendingMemoryCount,
                        recapEntryCount: recapEntryCount,
                        sessionID: sessionID,
                        onOpenImageGallery: onOpenImageGallery
                    )

                    StoryConfigGroupCard(title: "阅读表现与配图", appearance: appearance) {
                        StoryTheaterReadingSettingsRows(appearance: appearance, isImmersiveReading: isImmersiveReading)
                    }

                    StoryTheaterModelSettings(
                        appearance: appearance,
                        activePresetName: activePresetName,
                        modelName: modelName,
                        imageModelName: imageModelName,
                        queuedFailureCount: queuedFailureCount,
                        isBusyWithTurn: isBusyWithTurn,
                        onSelectPreset: onSelectPreset,
                        onOpenModelConfig: onOpenModelConfig,
                        onOpenRequestLog: onOpenRequestLog
                    )

                    if let onDeleteSession {
                        StoryTheaterSessionManagement(
                            appearance: appearance,
                            canDelete: canDelete,
                            onDeleteSession: onDeleteSession
                        )
                    }
                }
                .padding(.horizontal, LibraryAppearance.horizontalInset)
                .padding(.top, 14)
                .padding(.bottom, 28)
            }
            .accessibilityIdentifier("story.settings.scroll")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(appearance.page.ignoresSafeArea())
            .foregroundStyle(appearance.foreground)
            .tint(appearance.accent)
            .navigationTitle("故事设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(appearance.page, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                        .accessibilityIdentifier("story.settings.done")
                        .font(AppVisualStyle.actionFont)
                        .foregroundStyle(appearance.accent)
                }
            }
            .navigationDestination(for: SettingsSubpageRoute.self) { route in
                switch route {
                case .sessionProgress:
                    StoryTheaterProgressSettings(
                        appearance: appearance,
                        pendingMemoryCount: pendingMemoryCount,
                        recapEntryCount: recapEntryCount,
                        hasCustomOpening: hasCustomOpening,
                        isBusyWithTurn: isBusyWithTurn,
                        onRefreshTurns: onRefreshTurns,
                        onOpenMemory: onOpenMemory,
                        onOpenRecap: onOpenRecap,
                        onOpenBranchGraph: onOpenBranchGraph,
                        onOpenOpeningEditor: onOpenOpeningEditor
                    )
                case .readingDisplay:
                    StoryReadingDisplaySubpage(
                        appearance: appearance,
                        onOpenVisualStyle: onOpenVisualStyle,
                        isImmersiveReading: isImmersiveReading,
                        onToggleImmersive: onToggleImmersive,
                        themeLabel: style.shortLabel
                    )
                case .livingWorld:
                    StoryWorldPanel(sessionID: sessionID, appearance: appearance, currentSequence: currentSequence)
                case .activity:
                    StoryWorldActivityPage(sessionID: sessionID, turn: currentSequence, appearance: appearance)
                        .id(sessionID)
                case .illustrationRules:
                    StoryIllustrationSettingsSubpage(appearance: appearance)
                case .pluginSettings:
                    AnyView(StoryPluginListView(service: service, appearance: appearance, sessionID: sessionID))
                case .extensionsWorkshop:
                    StoryTheaterWorkshopSettings(
                        appearance: appearance,
                        isBusyWithTurn: isBusyWithTurn,
                        onOpenConfigCenter: onOpenConfigCenter,
                        onOpenExtensionsHub: onOpenExtensionsHub
                    )
                }
            }
        }
        .preferredColorScheme(appearance.controlColorScheme)
        .accessibilityIdentifier("story.settings.sheet")
    }
}

@MainActor
private struct StoryTheaterSettingsOverview: View {
    let appearance: LibraryAppearance
    let style: StoryResolvedStyle
    let currentSequence: Int
    let activePresetName: String?
    let modelName: String?
    let queuedFailureCount: Int
    let onOpenModelConfig: () -> Void
    let onOpenVisualStyle: () -> Void
    let onOpenRequestLog: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            StoryFittingRow(spacing: 10) {
                Text(currentSequence > 0 ? "第 \(currentSequence) 幕" : "序幕")
                    .font(.system(.title2, design: .serif).weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button(action: onOpenVisualStyle) {
                    Label(style.shortLabel, systemImage: StorySafeSymbol.resolved(style.worldMotif.symbol, fallback: "book.closed"))
                        .font(.footnote.weight(.medium))
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(appearance.surface, in: Capsule())
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(appearance.accent)
            }
            Label("主对话  \(modelName ?? "未配置")", systemImage: "bubble.left")
                .font(.subheadline)
            Label("叙事预设  \(activePresetName ?? "原生默认")", systemImage: "text.book.closed")
                .font(.subheadline)
            if queuedFailureCount > 0 || modelName == nil {
                Button(action: queuedFailureCount > 0 ? onOpenRequestLog : onOpenModelConfig) {
                    Label(queuedFailureCount > 0 ? "查看 \(queuedFailureCount) 条待处理通知" : "配置主对话模型", systemImage: "exclamationmark.circle")
                        .font(.footnote.weight(.semibold)).frame(minHeight: 44)
                        .padding(.horizontal, 12).background(Color.orange.opacity(0.13), in: Capsule())
                }
                .foregroundStyle(appearance.isDarkSurface ? Color.orange : Color(red: 0.53, green: 0.28, blue: 0.02))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(colors: [appearance.accentSoft, appearance.surface], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
    }
}

/// Keep the first screen cheap. Only the selected destination reads its model,
/// character files, scene snapshot or scheduler. All six controls share a layout.
@MainActor
private struct StoryFeatureShortcuts: View {
    let appearance: LibraryAppearance
    let sessionID: UUID
    let deckCount: Int?
    let visualCount: Int
    let onOpenDeck: () -> Void
    let onOpenPeople: () -> Void
    let onOpenCharacterVisuals: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.storyWorldAccess) private var access
    @State private var showDirector = false

    var body: some View {
        let columns: [GridItem] = typeSize >= .xxLarge
            ? [GridItem(.flexible())]
            : [GridItem(.adaptive(minimum: 146), spacing: 10)]
        let pure = access.sessionID == sessionID && access.pure
        return LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
            Button(action: onOpenDeck) {
                tile("角色手牌", icon: "rectangle.stack", detail: deckCount.map { "\($0) 张 · 翻看卡牌" } ?? "翻看卡牌")
            }
            .accessibilityIdentifier("story.settings.hand")
            Button(action: onOpenPeople) {
                tile("人物册", icon: "person.2", detail: "分组、羁绊与经历")
            }
            .accessibilityIdentifier("story.settings.people")
            NavigationLink(value: StoryTheaterSettingsSheet.SettingsSubpageRoute.livingWorld) {
                tile("世界与场记", icon: "globe.asia.australia.fill", detail: pure ? "纯酒馆模式" : "约定、见闻与年鉴")
            }
            .accessibilityIdentifier("story.settings.world")
            NavigationLink(value: StoryTheaterSettingsSheet.SettingsSubpageRoute.activity) {
                tile("任务与用量", icon: "chart.bar.doc.horizontal", detail: pure ? "纯酒馆模式" : "重试、预算与模型")
            }
            .accessibilityIdentifier("story.settings.activity")
            Button { showDirector = true } label: {
                tile("电影导演", icon: "film", detail: "分镜、画风与预设")
            }
            .accessibilityIdentifier("story.settings.cinema")
            Button(action: onOpenCharacterVisuals) {
                tile("形象与定妆", icon: "person.crop.rectangle", detail: visualCount > 0 ? "\(visualCount) 位 · 形象库" : "造型与定妆照")
            }
            .accessibilityIdentifier("story.settings.characterVisuals")
        }
        .buttonStyle(YuePressStyle())
        .sheet(isPresented: $showDirector) {
            StoryCinemaSettingsSheet(appearance: appearance, sessionID: sessionID)
        }
    }

    private func tile(_ name: String, icon: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                StorySettingIcon(name: icon, appearance: appearance)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.secondary).accessibilityHidden(true)
            }
            Text(name).font(.system(.headline, design: .serif)).foregroundStyle(appearance.foreground)
            Text(detail).font(.caption).foregroundStyle(appearance.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .multilineTextAlignment(.leading)
        .padding(13)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.55), lineWidth: 0.7)
                .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Only the visible gallery row follows asynchronous additions and deletions.
@MainActor
private struct StorySettingsGalleryButton: View {
    let sessionID: UUID
    let appearance: LibraryAppearance
    let open: () -> Void
    @State private var count = 0
    @State private var pendingLinks = false

    var body: some View {
        Button(action: open) {
            StoryConfigActionRow(
                appearance: appearance, icon: "photo.stack", title: "生图画廊",
                subtitle: pendingLinks ? "有旧图待关联，打开画廊可在本地恢复" : "查看本局插图、切换版本或重拍",
                badgeText: count > 0 ? "\(count) 张" : "暂无",
                isHighlighted: count > 0
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("story.settings.imageGallery")
        .onReceive(StoryGeneratedImageGalleryStore.shared.$linkIssues
            .map { $0[sessionID] != nil }.removeDuplicates()) { next in
                if next != pendingLinks { pendingLinks = next }
            }
        .onReceive(StoryGeneratedImageGalleryStore.shared.$items
            .map { rows in rows.lazy.filter { $0.sessionID == sessionID }.count }
            .removeDuplicates()) { next in
                if next != count { count = next }
            }
    }
}

@MainActor
private struct StoryTheaterArchiveSettings: View {
    let appearance: LibraryAppearance
    let pendingMemoryCount: Int
    let recapEntryCount: Int
    let sessionID: UUID
    let onOpenImageGallery: () -> Void

    var body: some View {
        StoryConfigGroupCard(title: "剧情与画廊", appearance: appearance) {
            VStack(spacing: 0) {
                NavigationLink(value: StoryTheaterSettingsSheet.SettingsSubpageRoute.sessionProgress) {
                    StoryConfigActionRow(
                        appearance: appearance,
                        icon: pendingMemoryCount > 0 ? "exclamationmark.bubble" : "text.book.closed",
                        title: "本局剧情与推进",
                        subtitle: "本局记忆 · 剧情回顾时间轴 · 分支图谱 · 沉浸开场白",
                        badgeText: pendingMemoryCount > 0
                            ? "\(pendingMemoryCount) 幕待补记"
                            : (recapEntryCount > 0 ? "\(recapEntryCount) 幕回顾" : "查看"),
                        isHighlighted: pendingMemoryCount > 0
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("story.settings.sessionProgress")

                StoryConfigRowDivider(appearance: appearance)

                StorySettingsGalleryButton(sessionID: sessionID, appearance: appearance, open: onOpenImageGallery)
            }
        }
    }
}

@MainActor
private struct StoryTheaterModelSettings: View {
    let appearance: LibraryAppearance
    let activePresetName: String?
    let modelName: String?
    let imageModelName: String?
    let queuedFailureCount: Int
    let isBusyWithTurn: Bool
    let onSelectPreset: () -> Void
    let onOpenModelConfig: () -> Void
    let onOpenRequestLog: () -> Void

    private var modelBadgeText: String {
        if let modelName, !modelName.isEmpty {
            return imageModelName != nil ? "\(modelName) · +生图" : modelName
        }
        return imageModelName != nil ? "主对话未配 · +生图" : "未配置"
    }

    var body: some View {
        StoryConfigGroupCard(title: "模型、预设与扩展", appearance: appearance) {
            VStack(spacing: 0) {
                Button(action: onOpenModelConfig) {
                    StoryConfigActionRow(
                        appearance: appearance,
                        icon: "key",
                        title: "模型接口与多角色配置",
                        subtitle: "主对话 · 摘要/任务 · 生图接口 · 提示词后处理",
                        badgeText: modelBadgeText,
                        isHighlighted: modelName != nil || imageModelName != nil
                    )
                }
                .buttonStyle(.plain)
                .disabled(isBusyWithTurn)
                .opacity(isBusyWithTurn ? 0.5 : 1)
                .accessibilityIdentifier("story.settings.modelConfig")

                StoryConfigRowDivider(appearance: appearance)

                Button(action: onSelectPreset) {
                    StoryConfigActionRow(
                        appearance: appearance,
                        icon: "slider.horizontal.3",
                        title: "全局叙事预设",
                        subtitle: "切换或管理当前生效的 SillyTavern 叙事预设",
                        badgeText: activePresetName ?? "未启用",
                        isHighlighted: activePresetName != nil
                    )
                }
                .buttonStyle(.plain)
                .disabled(isBusyWithTurn)
                .opacity(isBusyWithTurn ? 0.5 : 1)
                .accessibilityIdentifier("story.settings.preset")

                StoryConfigRowDivider(appearance: appearance)

                NavigationLink(value: StoryTheaterSettingsSheet.SettingsSubpageRoute.extensionsWorkshop) {
                    StoryConfigActionRow(
                        appearance: appearance,
                        icon: "puzzlepiece.extension",
                        title: "扩展与酒馆工坊",
                        subtitle: "插件设置 · 循环任务 · 世界书与全局/本局正则",
                        badgeText: "进入",
                        isHighlighted: false
                    )
                }
                .buttonStyle(.plain)
                .disabled(isBusyWithTurn)
                .opacity(isBusyWithTurn ? 0.5 : 1)
                .accessibilityIdentifier("story.settings.extensionsWorkshop")

                StoryConfigRowDivider(appearance: appearance)

                Button(action: onOpenRequestLog) {
                    StoryConfigActionRow(
                        appearance: appearance,
                        icon: queuedFailureCount > 0 ? "exclamationmark.triangle" : "list.bullet.rectangle",
                        title: "请求与脚本日志",
                        subtitle: "待处理失败队列 · 近期请求耗时与脱敏错误记录",
                        badgeText: queuedFailureCount > 0 ? "\(queuedFailureCount) 条待处理" : "查看",
                        isHighlighted: queuedFailureCount > 0
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("story.settings.requestLog")
            }
        }
    }
}

@MainActor
private struct StoryTheaterSessionManagement: View {
    let appearance: LibraryAppearance
    let canDelete: Bool
    let onDeleteSession: () -> Void

    var body: some View {
        StoryConfigGroupCard(title: "本局管理", appearance: appearance) {
            Button(role: .destructive, action: onDeleteSession) {
                HStack(spacing: 12) {
                    Image(systemName: "trash")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(appearance.sealAccent)
                        .frame(width: 32, height: 32)
                        .background(appearance.sealSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("删除本局故事")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(appearance.sealAccent)
                        Text("仅删除本局存档与回合，不影响书架原书")
                            .font(.caption)
                            .foregroundStyle(appearance.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 13)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!canDelete)
            .opacity(canDelete ? 1 : 0.45)
            .accessibilityIdentifier("story.settings.deleteSession")
        }
    }
}

@MainActor
private struct StoryTheaterProgressSettings: View {
    let appearance: LibraryAppearance
    let pendingMemoryCount: Int
    let recapEntryCount: Int
    let hasCustomOpening: Bool
    let isBusyWithTurn: Bool
    let onRefreshTurns: () -> Void
    let onOpenMemory: () -> Void
    let onOpenRecap: () -> Void
    let onOpenBranchGraph: () -> Void
    let onOpenOpeningEditor: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                StoryConfigGroupCard(title: "剧情记录与分支", appearance: appearance) {
                    VStack(spacing: 0) {
                        Button(action: onOpenMemory) {
                            StoryConfigActionRow(
                                appearance: appearance,
                                icon: pendingMemoryCount > 0 ? "exclamationmark.bubble" : "bookmark",
                                title: "本局记忆",
                                subtitle: "查看已保存记忆条目或手动补记遗漏幕次",
                                badgeText: pendingMemoryCount > 0 ? "\(pendingMemoryCount) 幕待补记" : "查看",
                                isHighlighted: pendingMemoryCount > 0
                            )
                        }
                        .buttonStyle(.plain)

                        StoryConfigRowDivider(appearance: appearance)

                        Button(action: onOpenRecap) {
                            StoryConfigActionRow(
                                appearance: appearance,
                                icon: "clock.arrow.circlepath",
                                title: "剧情回顾",
                                subtitle: "搜人物、正文和总结，回到想看的那一幕",
                                badgeText: recapEntryCount > 0 ? "\(recapEntryCount) 幕" : "暂无",
                                isHighlighted: recapEntryCount > 0
                            )
                        }
                        .buttonStyle(.plain)

                        StoryConfigRowDivider(appearance: appearance)

                        Button(action: onOpenBranchGraph) {
                            StoryConfigActionRow(
                                appearance: appearance,
                                icon: "arrow.triangle.branch",
                                title: "分支图谱与回溯",
                                subtitle: "查看故事分支结构或从历史幕次另走一路",
                                badgeText: "打开",
                                isHighlighted: false
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(isBusyWithTurn)
                        .opacity(isBusyWithTurn ? 0.5 : 1)
                    }
                }

                StoryConfigGroupCard(title: "开场白与同步", appearance: appearance) {
                    VStack(spacing: 0) {
                        Button(action: onOpenOpeningEditor) {
                            StoryConfigActionRow(
                                appearance: appearance,
                                icon: "sparkles",
                                title: hasCustomOpening ? "编辑沉浸开场白" : "编撰沉浸开场白",
                                subtitle: hasCustomOpening ? "修改、润色或重新生成当前序幕" : "为本局自定义沉浸开篇序幕",
                                badgeText: hasCustomOpening ? "已编撰" : "去编撰",
                                isHighlighted: hasCustomOpening
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(isBusyWithTurn)
                        .opacity(isBusyWithTurn ? 0.5 : 1)

                        StoryConfigRowDivider(appearance: appearance)

                        Button(action: onRefreshTurns) {
                            StoryConfigActionRow(
                                appearance: appearance,
                                icon: "arrow.clockwise",
                                title: "刷新回合",
                                subtitle: "重新从本地存储同步本局最新存档",
                                badgeText: "同步",
                                isHighlighted: false
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(isBusyWithTurn)
                        .opacity(isBusyWithTurn ? 0.5 : 1)
                    }
                }
            }
            .padding(.horizontal, LibraryAppearance.horizontalInset)
            .padding(.top, 14)
            .padding(.bottom, 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(appearance.page.ignoresSafeArea())
        .foregroundStyle(appearance.foreground)
        .navigationTitle("本局剧情与推进")
        .navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor
private struct StoryTheaterWorkshopSettings: View {
    let appearance: LibraryAppearance
    let isBusyWithTurn: Bool
    let onOpenConfigCenter: () -> Void
    let onOpenExtensionsHub: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                StoryConfigGroupCard(title: "扩展脚本与酒馆配置", appearance: appearance) {
                    VStack(spacing: 0) {
                        NavigationLink(value: StoryTheaterSettingsSheet.SettingsSubpageRoute.pluginSettings) {
                            StoryConfigActionRow(
                                appearance: appearance, icon: "slider.horizontal.3", title: "插件设置",
                                subtitle: "调整已安装插件的选项，或使用原版面板",
                                badgeText: "进入", isHighlighted: false
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(isBusyWithTurn)
                        .accessibilityIdentifier("story.settings.pluginOptions")

                        StoryConfigRowDivider(appearance: appearance)

                        Button(action: onOpenExtensionsHub) {
                            StoryConfigActionRow(
                                appearance: appearance,
                                icon: "sparkles.tv",
                                title: "扩展与循环任务",
                                subtitle: "预设周期任务 · 人物与随身状态 · 已导入扩展脚本",
                                badgeText: "进入",
                                isHighlighted: false
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(isBusyWithTurn)
                        .opacity(isBusyWithTurn ? 0.5 : 1)

                        StoryConfigRowDivider(appearance: appearance)

                        Button(action: onOpenConfigCenter) {
                            StoryConfigActionRow(
                                appearance: appearance,
                                icon: "gearshape",
                                title: "故事配置中心",
                                subtitle: "导入角色卡 / 独立世界书 · 酒馆工坊（世界书与正则）",
                                badgeText: "进入",
                                isHighlighted: false
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(isBusyWithTurn)
                        .opacity(isBusyWithTurn ? 0.5 : 1)
                    }
                }
            }
            .padding(.horizontal, LibraryAppearance.horizontalInset)
            .padding(.top, 14)
            .padding(.bottom, 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(appearance.page.ignoresSafeArea())
        .foregroundStyle(appearance.foreground)
        .navigationTitle("扩展与酒馆工坊")
        .navigationBarTitleDisplayMode(.inline)
    }
}

@MainActor
private struct StoryTheaterReadingSettingsRows: View {
    let appearance: LibraryAppearance
    let isImmersiveReading: Bool

    init(appearance: LibraryAppearance, isImmersiveReading: Bool) {
        self.appearance = appearance
        self.isImmersiveReading = isImmersiveReading
    }

    @ObservedObject private var imageStyleStore = StoryImageStyleObservableStore.shared
    @AppStorage(StoryImageRuntimeSettings.autoGenerateKey) private var autoGenerateImages = true
    @AppStorage(StoryReadingDensity.storageKey) private var readingDensityRaw = StoryReadingDensity.comfortable.rawValue

    private var illustrationBadgeText: String {
        let modeText = autoGenerateImages ? "自动" : "手动"
        return "\(modeText) · \(imageStyleStore.selectedPreset.name)"
    }

    private var readingBadgeText: String {
        let density = StoryReadingDensity.resolved(from: readingDensityRaw).displayName
        return isImmersiveReading ? "\(density) · 专注中" : density
    }

    var body: some View {
        VStack(spacing: 0) {
            NavigationLink(value: StoryTheaterSettingsSheet.SettingsSubpageRoute.readingDisplay) {
                StoryConfigActionRow(
                    appearance: appearance,
                    icon: "textformat.size",
                    title: "阅读表现与排版",
                    subtitle: "字体风格 · 留白行距 · 台词分层 · 思维链 · 专注阅读",
                    badgeText: readingBadgeText,
                    isHighlighted: isImmersiveReading
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("story.settings.readingDisplay")

            StoryConfigRowDivider(appearance: appearance)

            NavigationLink(value: StoryTheaterSettingsSheet.SettingsSubpageRoute.illustrationRules) {
                StoryConfigActionRow(
                    appearance: appearance,
                    icon: "sparkles.rectangle.stack",
                    title: "正文生图与导演规则",
                    subtitle: "主画风 · 自动生图 · 锚点配图 · 并发/顺序 · 参考图",
                    badgeText: illustrationBadgeText,
                    isHighlighted: autoGenerateImages
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("story.settings.illustrationRules")

            StoryConfigRowDivider(appearance: appearance)

            StoryFateDiceSettingsRows(
                appearance: appearance,
                accessibilityPrefix: "story.settings.fateDice"
            )
            StoryConfigRowDivider(appearance: appearance)
            StoryHapticSettingsRow(appearance: appearance)
        }
    }
}
