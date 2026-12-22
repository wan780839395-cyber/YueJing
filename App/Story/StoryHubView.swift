import Foundation
import ReaderDomain
import SwiftUI

/// A concrete root keeps the scroll content out of the launcher's navigation
/// and sheet types. A cold entry can only show an empty library after a read.
@MainActor
struct StoryHubView: View {
    let service: LibraryService?
    let appearance: LibraryAppearance
    let sessions: [StorySession]
    let isLoadingSessions: Bool
    let hasLoadedSessions: Bool
    let loadErrorMessage: String?
    let deleteErrorMessage: String?
    let deletingSessionID: UUID?
    let latestSequences: [UUID: Int]
    let shelfThemes: [UUID: StoryWorldTheme]
    let hasConfiguredModel: Bool?
    let hasPreset: Bool
    let globalPresetDisabled: Bool
    let onFreeStory: () -> Void
    let onNewStory: () -> Void
    let onConfigure: () -> Void
    let triggerReloadSessions: () -> Void
    let dismissDeleteError: () -> Void
    let openSession: (StorySession) -> Void
    let requestDeleteSession: (StorySession) -> Void
    let receiveNewConversation: (StorySession) -> Void
    @State private var isPresentingChatImport = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if service == nil {
                    serviceUnavailableCard
                } else if sessions.isEmpty && (isLoadingSessions || (!hasLoadedSessions && loadErrorMessage == nil)) {
                    loadingCard
                } else {
                    if let loadErrorMessage {
                        loadErrorCard(message: loadErrorMessage)
                    }
                    if let deleteErrorMessage {
                        deleteErrorBanner(message: deleteErrorMessage)
                    }
                    if sessions.isEmpty && loadErrorMessage == nil {
                        emptySessionsCard
                    } else {
                        newStoryActionRow
                    }
                    conversationActions
                    if let latest = sessions.first {
                        VStack(alignment: .leading, spacing: 10) {
                            sectionHeader(title: "继续游玩", badge: nil)
                            row(latest, isLatest: true).id(latest.id)
                        }
                    }
                }

                hubStatusRow
                if service != nil && !sessions.isEmpty {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        if sessions.count > 1 {
                            sectionHeader(title: "其他故事", badge: "\(sessions.count - 1)")
                            ForEach(sessions.dropFirst()) { item in
                                row(item, isLatest: false)
                            }
                        }
                        Text("删除书架原书会清除绑定该书的故事。未绑定小说的对话不受影响。")
                            .font(.caption)
                            .foregroundStyle(appearance.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 4)
                    }
                }
            }
            .padding(.horizontal, LibraryAppearance.horizontalInset)
            .padding(.top, 12)
            .padding(.bottom, 28)
        }
    }

    private func row(_ item: StorySession, isLatest: Bool) -> StoryHubRow {
        StoryHubRow(item: item, theme: shelfThemes[item.id], sequence: latestSequences[item.id],
                    appearance: appearance, isLatest: isLatest, deletingSessionID: deletingSessionID,
                    openSession: openSession, requestDeleteSession: requestDeleteSession)
    }

    private var conversationActions: some View {
        StoryFittingRow(spacing: 10, stackedSpacing: 10) {
            StoryLaunchChoice(appearance: appearance, title: "角色卡或空白开局",
                              detail: "自由对话与群聊", symbol: "person.2") {
                onFreeStory()
            }
            .accessibilityIdentifier("story.action.tavern")
            StoryLaunchChoice(appearance: appearance, title: "导入聊天",
                              detail: "JSONL 文件", symbol: "square.and.arrow.down") {
                isPresentingChatImport = true
            }
            .accessibilityIdentifier("story.action.importChat")
        }
        .disabled(deletingSessionID != nil)
        .sheet(isPresented: $isPresentingChatImport) {
            if let service {
                StoryChatImportView(service: service) { created in
                    isPresentingChatImport = false
                    receiveNewConversation(created)
                }
                .tint(appearance.accent)
            }
        }
    }

    private var hubStatusRow: some View {
        let modelStatus = hasConfiguredModel.map { $0 ? "主对话已配置" : "主对话未配置" } ?? "正在读取模型配置"
        let presetStatus = hasPreset ? "预设已启用" : globalPresetDisabled ? "预设已关闭" : "默认预设"
        return Button {
            onConfigure()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: StorySafeSymbol.resolved("dial.medium", fallback: "slider.horizontal.3"))
                    .foregroundStyle(appearance.accent)
                    .accessibilityHidden(true)
                Text("\(modelStatus) · \(presetStatus)")
                    .foregroundStyle(appearance.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .foregroundStyle(appearance.secondary)
                    .accessibilityHidden(true)
            }
            .font(.footnote.weight(.medium))
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("查看模型与预设状态，打开故事配置中心")
        .accessibilityValue("\(modelStatus)，\(presetStatus)")
    }

    private var loadingCard: some View {
        HStack(spacing: 12) {
            ProgressView()
                .tint(appearance.accent)
            Text("正在读取本地故事记录…")
                .font(.subheadline)
                .foregroundStyle(appearance.secondary)
            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay {
            cardBorder(appearance.edge.opacity(0.8))
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("story.sessions.loading")
    }

    private var serviceUnavailableCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("书架服务尚未就绪")
                .font(.headline)
                .foregroundStyle(appearance.foreground)
            Text("请等待书架初始化完成后再进入本地故事开局。")
                .font(.subheadline)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay {
            cardBorder(appearance.edge.opacity(0.8))
        }
    }

    private func loadErrorCard(message: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(appearance.sealAccent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("未能读取本地故事记录")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Button {
                triggerReloadSessions()
            } label: {
                Label("重新读取", systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .frame(minHeight: LibraryAppearance.minimumControlHeight)
            }
            .buttonStyle(AppControlButtonStyle(
                foreground: appearance.accent,
                surface: appearance.accentSoft,
                border: appearance.accent.opacity(0.28),
                cornerRadius: 16
            ))
            .disabled(isLoadingSessions)
            .accessibilityIdentifier("story.sessions.retry")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay {
            cardBorder(appearance.sealAccent.opacity(0.45))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("story.sessions.error")
    }

    private var emptySessionsCard: some View {
        VStack(alignment: .center, spacing: 16) {
            StoryWorldEmptyState(motif: .plain, tint: appearance.accent,
                                 title: "第一卷，等你落笔",
                                 subtitle: "从小说、角色卡或空白对话开始。也可以导入已有聊天。")

            Button {
                onNewStory()
            } label: {
                Label("选择小说开始", systemImage: "plus.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 22)
                    .frame(minHeight: 48)
            }
            .buttonStyle(AppControlButtonStyle(
                foreground: primaryButtonForeground,
                surface: appearance.accent,
                cornerRadius: 24
            ))
            .accessibilityHint("选择书架小说或导入新书，设定角色并开启故事")
            .accessibilityIdentifier("story.action.new")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 26)
        .frame(maxWidth: .infinity)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.8), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .shadow(color: appearance.cardShadow, radius: 10, x: 0, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("story.sessions.empty")
    }

    private var newStoryActionRow: some View {
        StoryLaunchChoice(appearance: appearance, title: "从小说新建故事",
                          detail: "从书架选书，设定主角与开场", symbol: "book", featured: true) {
            onNewStory()
        }
        .accessibilityHint("选择小说与角色，开启一段新故事")
        .accessibilityIdentifier("story.action.new")
    }

    private func deleteErrorBanner(message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundStyle(appearance.sealAccent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("未能删除故事")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button {
                dismissDeleteError()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.secondary)
                    .frame(minWidth: 28, minHeight: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭删除错误提示")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.sealSoft, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(appearance.sealAccent.opacity(0.42), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier("story.delete.error")
    }

    private var primaryButtonForeground: Color {
        appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white
    }

    private func sectionHeader(title: String, badge: String?) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(appearance.accent)
                .frame(width: 3, height: 15)
                .accessibilityHidden(true)
            Text(title)
                .font(LibraryAppearance.sectionTitleFont)
                .foregroundStyle(appearance.foreground)
                .accessibilityAddTraits(.isHeader)
            if let badge {
                Text(badge)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(appearance.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(appearance.accentSoft, in: Capsule())
            }
        }
    }

    private func cardBorder(_ color: Color) -> some View {
        RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
            .strokeBorder(color, lineWidth: 0.75)
            .allowsHitTesting(false)
    }
}
