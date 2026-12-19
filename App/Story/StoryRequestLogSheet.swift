import Foundation
import ReaderDomain
import SwiftUI

/// Privacy-safe request, script, and non-overwriting failure queue center.
/// Never stores or displays book titles, URLs, endpoints, API keys, file paths, prose, or raw NSError descriptions.
@MainActor
struct StoryRequestLogSheet: View {
    let appearance: LibraryAppearance
    let sessionID: UUID?
    var onRetryFailure: ((StoryAuxiliaryModelFailure) -> Void)? = nil

    @ObservedObject private var noticeCenter = StoryAuxiliaryModelNoticeCenter.shared
    @ObservedObject private var logCenter = StoryRequestLogCenter.shared
    @Environment(\.dismiss) private var dismiss

    @State private var selectedStatusFilter: StatusFilter = .all
    @State private var selectedRoleFilter: StoryRequestLogRole? = nil
    @State private var onlyCurrentSession: Bool = false

    private enum StatusFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case failed = "失败"
        case succeeded = "成功"
        case cancelled = "已取消"

        var id: String { rawValue }

        func matches(_ status: StoryRequestLogEntry.Status) -> Bool {
            switch self {
            case .all: return true
            case .failed: return status == .failed
            case .succeeded: return status == .succeeded
            case .cancelled: return status == .cancelled
            }
        }
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "M月d日 HH:mm:ss"
        return f
    }()

    private var activeFailures: [StoryAuxiliaryModelFailure] {
        if let sessionID {
            return noticeCenter.queuedFailures(for: sessionID).reversed()
        }
        return noticeCenter.queuedFailuresBySession.values
            .flatMap { $0 }
            .reversed()
    }

    private var filteredEntries: [StoryRequestLogEntry] {
        logCenter.entries.filter { entry in
            if onlyCurrentSession, let sessionID, entry.sessionID != sessionID {
                return false
            }
            if !selectedStatusFilter.matches(entry.status) {
                return false
            }
            if let role = selectedRoleFilter, entry.role != role {
                return false
            }
            return true
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    failureQueueSection
                    logListSection
                    privacyFootnote
                }
                .padding(.horizontal, LibraryAppearance.horizontalInset)
                .padding(.top, 14)
                .padding(.bottom, 28)
            }
            .background(appearance.page.ignoresSafeArea())
            .foregroundStyle(appearance.foreground)
            .tint(appearance.accent)
            .navigationTitle("请求与脚本日志")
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
        }
        .storySheetChrome(appearance)
        .onAppear {
            onlyCurrentSession = (sessionID != nil)
        }
        .accessibilityIdentifier("story.requestLog.sheet")
    }

    // MARK: - Failure Queue

    private var failureQueueSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("待处理失败队列（\(activeFailures.count)）", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(activeFailures.isEmpty ? appearance.secondary : appearance.sealAccent)
                Spacer(minLength: 4)
                if !activeFailures.isEmpty {
                    Button {
                        StoryHaptics.selection()
                        if let sessionID {
                            noticeCenter.clearFailures(sessionID: sessionID)
                        } else {
                            let ids = Array(noticeCenter.queuedFailuresBySession.keys)
                            for sid in ids {
                                noticeCenter.clearFailures(sessionID: sid)
                            }
                        }
                    } label: {
                        Text("全部忽略")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.secondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(appearance.subtleSurface, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("story.requestLog.dismissAllFailures")
                }
            }

            if activeFailures.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.caption)
                        .foregroundStyle(appearance.accent)
                        .accessibilityHidden(true)
                    Text("当前无未处理失败任务，多条后台失败会自动排队保留，互不覆盖。")
                        .font(.caption)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(appearance.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(appearance.edge.opacity(0.65), lineWidth: 0.75)
                        .allowsHitTesting(false)
                }
            } else {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(activeFailures) { failure in
                        failureRow(failure)
                    }
                }
            }
        }
    }

    private func failureRow(_ failure: StoryAuxiliaryModelFailure) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 6) {
                Text(failure.kind.title)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.sealAccent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(appearance.sealSoft, in: Capsule())
                Text(failure.taskName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                    .lineLimit(1)
                Spacer(minLength: 4)
                Button {
                    StoryHaptics.selection()
                    noticeCenter.dismissFailure(id: failure.id, sessionID: failure.sessionID)
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(appearance.secondary)
                        .frame(width: 24, height: 24)
                        .background(appearance.subtleSurface, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("忽略此条失败")
            }

            Text(failure.message)
                .font(.caption)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let onRetryFailure, canRetry(failure) {
                HStack {
                    Spacer(minLength: 0)
                    Button {
                        StoryHaptics.selection()
                        onRetryFailure(failure)
                    } label: {
                        Label(failure.kind == .chat ? "重新预览" : "重试此项", systemImage: "arrow.clockwise")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(appearance.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(appearance.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("story.requestLog.retry.\(failure.kind.rawValue)")
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(appearance.sealAccent.opacity(0.32), lineWidth: 0.8)
                .allowsHitTesting(false)
        }
    }

    private func canRetry(_ failure: StoryAuxiliaryModelFailure) -> Bool {
        switch failure.kind {
        case .portrait:
            return failure.portraitRetry != nil
        case .stageSummary, .scheduledTask, .chat:
            return true
        case .illustration, .deconstruction, .opening, .advisor, .script, .catalog:
            return false
        }
    }

    // MARK: - Log List

    private var logListSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("近期记录（\(filteredEntries.count)/\(logCenter.entries.count)）", systemImage: "list.bullet.rectangle")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                Spacer(minLength: 4)
                if !logCenter.entries.isEmpty {
                    Button {
                        StoryHaptics.selection()
                        if onlyCurrentSession, let sessionID {
                            logCenter.clear(sessionID: sessionID)
                        } else {
                            logCenter.clearAll()
                        }
                    } label: {
                        Text(onlyCurrentSession && sessionID != nil ? "清空本局" : "清空全部")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.sealAccent)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(appearance.sealSoft.opacity(0.85), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("story.requestLog.clear")
                }
            }

            if sessionID != nil {
                Toggle("仅显示当前故事会话", isOn: $onlyCurrentSession)
                    .font(.caption.weight(.medium))
                    .tint(appearance.accent)
            }

            Picker("状态筛选", selection: $selectedStatusFilter) {
                ForEach(StatusFilter.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    roleFilterChip(title: "全部角色", isSelected: selectedRoleFilter == nil) {
                        selectedRoleFilter = nil
                    }
                    ForEach(StoryRequestLogRole.allCases, id: \.self) { role in
                        roleFilterChip(title: role.title, isSelected: selectedRoleFilter == role) {
                            selectedRoleFilter = role
                        }
                    }
                }
            }

            if filteredEntries.isEmpty {
                Text("暂无符合筛选条件的记录。")
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .background(appearance.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                LazyVStack(alignment: .leading, spacing: 8) {
                    ForEach(filteredEntries) { entry in
                        logRow(entry)
                    }
                }
            }
        }
    }

    private func roleFilterChip(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            StoryHaptics.selection()
            action()
        } label: {
            Text(title)
                .font(.caption2.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? appearance.accent : appearance.secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(isSelected ? appearance.accentSoft : appearance.subtleSurface, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private func logHeading(_ entry: StoryRequestLogEntry) -> some View {
        let statusMeta = statusBadge(for: entry.status)
        return HStack(spacing: 6) {
            Text(entry.taskName)
                .font(.caption.weight(.semibold))
                .foregroundStyle(appearance.foreground)
            Text(statusMeta.label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(statusMeta.color)
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(statusMeta.softColor, in: Capsule())
        }
    }

    private func logTiming(_ entry: StoryRequestLogEntry) -> some View {
        HStack(spacing: 6) {
            if let durationMs = entry.durationMs {
                Text(formatDuration(durationMs))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(appearance.secondary)
            }
            Text(Self.timeFormatter.string(from: entry.timestamp))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(appearance.secondary)
        }
    }

    private func logRow(_ entry: StoryRequestLogEntry) -> some View {
        let statusMeta = statusBadge(for: entry.status)
        return HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(statusMeta.color)
                .frame(width: 7, height: 7)
                .padding(.top, 5)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        logHeading(entry)
                        Spacer(minLength: 4)
                        logTiming(entry)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        logHeading(entry)
                        logTiming(entry)
                    }
                }

                Text(entry.safeMessage)
                    .font(.caption2)
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let diagnostic = entry.diagnostic {
                    Text(diagnostic.summary)
                        .font(.caption)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if entry.status == .failed || diagnostic.code == .savedTextOnly {
                        Text([diagnostic.code.rawValue, diagnostic.advice].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption2)
                            .foregroundStyle(appearance.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else if entry.status == .failed {
                    Text("这条记录没有保存详细阶段或送达状态。")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.55), lineWidth: 0.7)
                .allowsHitTesting(false)
        }
    }

    private func statusBadge(for status: StoryRequestLogEntry.Status) -> (label: String, color: Color, softColor: Color) {
        switch status {
        case .succeeded:
            return ("成功", appearance.accent, appearance.accentSoft)
        case .failed:
            return ("失败", appearance.sealAccent, appearance.sealSoft)
        case .cancelled:
            return ("已取消", appearance.secondary, appearance.subtleSurface)
        }
    }

    private func formatDuration(_ ms: Int) -> String {
        if ms >= 1000 {
            return String(format: "%.1fs", Double(ms) / 1000.0)
        }
        return "\(max(0, ms))ms"
    }

    private var privacyFootnote: some View {
        Text("本机保留最近 100 条请求摘要。除任务、时间、状态和耗时外，还可记录处理阶段、原因码、协议、工具归属、送达情况和 HTTP 状态。请求摘要不含书名、正文、地址、模型名、密钥或工具参数。")
            .font(.caption2)
            .foregroundStyle(appearance.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 4)
    }
}
