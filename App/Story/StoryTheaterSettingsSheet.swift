import Combine
import ReaderDomain
import SwiftUI

struct StorySettingsBadgeSnapshot: Equatable {
    var imageModelName: String? = nil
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
    let onOpenCharacterVisuals: () -> Void
    let onOpenRequestLog: () -> Void
    let onDeleteSession: (() -> Void)?

    var body: some View {
        Color.clear
            .sheet(isPresented: $store.isPresented, onDismiss: { store.completeDismissal(onReturnToStage: onReturnToStage) }) {
                StoryTheaterSettingsSheet(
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
    let onOpenCharacterVisuals: () -> Void
    let onOpenRequestLog: () -> Void
    let onDeleteSession: (() -> Void)?
    @Environment(\.dismiss) private var dismiss

    fileprivate enum SettingsSubpageRoute: Hashable {
        case sessionProgress
        case readingDisplay
        case livingWorld
        case illustrationRules
        case extensionsWorkshop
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

                    StoryTheaterArchiveSettings(
                        appearance: appearance,
                        pendingMemoryCount: pendingMemoryCount,
                        recapEntryCount: recapEntryCount,
                        sessionID: sessionID,
                        characterVisualCount: characterVisualCount,
                        onOpenImageGallery: onOpenImageGallery,
                        onOpenCharacterVisuals: onOpenCharacterVisuals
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
                case .illustrationRules:
                    StoryIllustrationSettingsSubpage(appearance: appearance)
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
            Text(currentSequence > 0 ? "本局 · 第 \(currentSequence) 幕" : "本局 · 序幕")
                .font(.system(.title2, design: .serif).weight(.semibold)).accessibilityAddTraits(.isHeader)
            Button(action: onOpenVisualStyle) {
                Label(style.shortLabel, systemImage: StorySafeSymbol.resolved(style.worldMotif.symbol, fallback: "book.closed"))
                    .font(.footnote.weight(.medium)).padding(.horizontal, 10).padding(.vertical, 5)
                    .background(appearance.accentSoft, in: Capsule()).frame(minHeight: 44)
            }
            .foregroundStyle(appearance.accent)
            Text("主对话  \(modelName ?? "未配置")").font(.subheadline)
            Text("叙事预设  \(activePresetName ?? "原生默认")").font(.subheadline)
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
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Only the visible gallery row follows asynchronous additions and deletions.
@MainActor
private struct StorySettingsGalleryButton: View {
    let sessionID: UUID
    let appearance: LibraryAppearance
    let open: () -> Void
    @State private var count = 0

    var body: some View {
        Button(action: open) {
            StoryConfigActionRow(
                appearance: appearance, icon: "photo.stack", title: "生图画廊",
                subtitle: "查看本局已生成与本地缓存的全部场景插画",
                badgeText: count > 0 ? "\(count) 张" : "暂无",
                isHighlighted: count > 0
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("story.settings.imageGallery")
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
    let characterVisualCount: Int
    let onOpenImageGallery: () -> Void
    let onOpenCharacterVisuals: () -> Void

    var body: some View {
        StoryConfigGroupCard(title: "本局档案与画廊", appearance: appearance) {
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

                NavigationLink(value: StoryTheaterSettingsSheet.SettingsSubpageRoute.livingWorld) {
                    StoryConfigActionRow(appearance: appearance, icon: "globe.asia.australia.fill",
                        title: "世界与场记", subtitle: "人物动向 · 见闻与约定 · 请求队列", badgeText: "查看", isHighlighted: false)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("story.settings.world")

                StoryConfigRowDivider(appearance: appearance)

                Button(action: onOpenCharacterVisuals) {
                    StoryConfigActionRow(appearance: appearance, icon: "person.2.crop.square.stack", title: "生图角色形象库",
                        subtitle: "管理外貌、服装与 3:4 定妆照。轻点剧场页边的星标可打开角色手牌。",
                        badgeText: characterVisualCount > 0 ? "\(characterVisualCount) 位" : "管理", isHighlighted: characterVisualCount > 0)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("story.settings.characterVisuals")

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
                        subtitle: "主对话 · 摘要/任务 · 生图接口及密钥",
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
                        subtitle: "循环任务 · 故事配置中心 · 世界书与正则工坊",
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
