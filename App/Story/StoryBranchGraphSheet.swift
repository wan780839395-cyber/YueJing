import Foundation
import ReaderDomain
import SwiftUI

/// Branch graph and rewind/fork management sheet presented exclusively from `StoryTheaterSettingsSheet`.
/// Follows the restrained "浑仪书阁" visual system and decomposes subviews for fast Swift 6 type-checking.
@MainActor
struct StoryBranchGraphSheet: View {
    typealias BranchNode = StoryBranchGraph.Node

    let currentSession: StorySession
    let currentTurns: [StoryTurn]
    @ObservedObject var model: LibraryViewModel
    let appearance: LibraryAppearance
    let isBusyWithTurn: Bool
    let onSwitchBranch: (StorySession) -> Void

    @State private var branchNodes: [BranchNode] = []
    @State private var isLoadingTree = false
    @State private var loadErrorMessage: String?
    @State private var forkingSequence: Int?
    @State private var forkErrorMessage: String?
    @State private var forkTask: Task<Void, Never>?

    @Environment(\.dismiss) private var dismiss

    private var canFork: Bool {
        !isBusyWithTurn && forkingSequence == nil && model.service != nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    branchTreeSection
                    rewindTurnsSection
                }
                .padding(.horizontal, LibraryAppearance.horizontalInset)
                .padding(.top, 14)
                .padding(.bottom, 28)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(appearance.page.ignoresSafeArea())
            .foregroundStyle(appearance.foreground)
            .tint(appearance.accent)
            .navigationTitle("分支图谱与回溯")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(appearance.page, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                        .font(AppVisualStyle.actionFont)
                        .foregroundStyle(appearance.accent)
                        .accessibilityIdentifier("story.branchGraph.close")
                }
            }
        }
        .storySheetChrome(appearance)
        .task(id: currentSession.id) {
            await loadBranchTree()
        }
        .onDisappear {
            forkTask?.cancel()
            forkTask = nil
        }
        .accessibilityIdentifier("story.branchGraph.sheet")
    }

    // MARK: - Sections

    private var branchTreeSection: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            StoryBranchSectionHeader(
                title: "故事分支图谱",
                subtitle: "点击任意分支即可切换当前故事线",
                appearance: appearance
            )

            if isLoadingTree && branchNodes.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                        .tint(appearance.accent)
                    Text("正在读取分支图谱…")
                        .font(.caption)
                        .foregroundStyle(appearance.secondary)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
            } else if let loadErrorMessage {
                Text(loadErrorMessage)
                    .font(.caption)
                    .foregroundStyle(appearance.sealAccent)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(appearance.sealSoft.opacity(0.6), in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
            } else if branchNodes.isEmpty {
                Text("暂无其他分支，可从下方任意回合回溯分叉。")
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(branchNodes) { node in
                        StoryBranchNodeRow(
                            node: node,
                            isCurrent: node.id == currentSession.id,
                            appearance: appearance,
                            disabled: isBusyWithTurn || forkingSequence != nil
                        ) {
                            guard node.id != currentSession.id else { return }
                            onSwitchBranch(node.session)
                            dismiss()
                        }
                        .overlay(alignment: .top) {
                            if node.id != branchNodes.first?.id {
                                Divider().overlay(appearance.edge.opacity(0.5)).padding(.leading, 14)
                            }
                        }
                    }
                }
                .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
                        .strokeBorder(appearance.edge.opacity(0.65), lineWidth: 0.75)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private var rewindTurnsSection: some View {
        LazyVStack(alignment: .leading, spacing: 10) {
            StoryBranchSectionHeader(
                title: "当前分支回溯分叉",
                subtitle: "从任意历史回合分出一条全新平行分支，原线完整保留",
                appearance: appearance
            )

            if let forkErrorMessage {
                Text(forkErrorMessage)
                    .font(.caption)
                    .foregroundStyle(appearance.sealAccent)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(appearance.sealSoft.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            LazyVStack(spacing: 0) {
                StoryRewindTurnRow(
                    sequence: 0,
                    title: "序幕开篇",
                    preview: Self.preview(currentSession.premise),
                    appearance: appearance,
                    isForking: forkingSequence == 0,
                    canFork: canFork
                ) {
                    triggerFork(afterSequence: 0)
                }

                ForEach(currentTurns) { turn in
                    StoryRewindTurnRow(
                        sequence: turn.sequence,
                        title: "第 \(turn.sequence) 幕",
                        preview: Self.preview(turn.action),
                        appearance: appearance,
                        isForking: forkingSequence == turn.sequence,
                        canFork: canFork
                    ) {
                        triggerFork(afterSequence: turn.sequence)
                    }
                    .overlay(alignment: .top) {
                        Divider().overlay(appearance.edge.opacity(0.5)).padding(.leading, 14)
                    }
                }
            }
            .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
                    .strokeBorder(appearance.edge.opacity(0.65), lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: - Actions

    private func loadBranchTree() async {
        guard let store = model.service?.store else {
            branchNodes = [BranchNode(session: currentSession, depth: 0, turnCount: currentTurns.count)]
            return
        }
        isLoadingTree = true
        loadErrorMessage = nil
        defer { if !Task.isCancelled { isLoadingTree = false } }
        do {
            let nodes = try await StoryBranchGraph.load(for: currentSession, turnCount: currentTurns.count, store: store)
            try Task.checkCancellation()
            branchNodes = nodes
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled { loadErrorMessage = "读取分支图谱失败：\(error.localizedDescription)" }
        }
    }

    private func triggerFork(afterSequence sequence: Int) {
        guard canFork, let service = model.service else { return }
        forkErrorMessage = nil
        forkingSequence = sequence
        let expectedCount = currentTurns.count
        let sourceSessionID = currentSession.id
        forkTask?.cancel()
        forkTask = Task { @MainActor in
            defer {
                forkingSequence = nil
                forkTask = nil
            }
            do {
                let forked = try await service.forkStory(
                    sessionID: sourceSessionID,
                    after: sequence,
                    expectedCount: expectedCount
                )
                guard !Task.isCancelled else { return }
                onSwitchBranch(forked)
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                forkErrorMessage = "回溯分叉失败：\(error.localizedDescription)"
            }
        }
    }

    private static func preview(_ text: String) -> String {
        // The row shows two lines. Preserve the complete original for the fork.
        let excerpt = text.drop(while: \.isWhitespace).prefix(160)
        return String(excerpt) + (excerpt.endIndex == text.endIndex ? "" : "…")
    }
}

// MARK: - Extracted Subviews

private struct StoryBranchSectionHeader: View {
    let title: String
    let subtitle: String
    let appearance: LibraryAppearance

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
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
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(appearance.secondary)
        }
    }
}

private struct StoryBranchNodeRow: View {
    let node: StoryBranchGraphSheet.BranchNode
    let isCurrent: Bool
    let appearance: LibraryAppearance
    let disabled: Bool
    let onTap: () -> Void

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

    private var branchBadgeText: String {
        if let seq = node.session.forkSequence {
            return seq == 0 ? "开篇分支" : "第 \(seq) 幕后分支"
        }
        return "原线"
    }

    var body: some View {
        Button(action: onTap) {
            HStack(alignment: .center, spacing: 10) {
                if node.depth > 0 {
                    Image(systemName: "arrow.turn.down.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.secondary.opacity(0.75))
                        .padding(.leading, CGFloat(min(node.depth, 4) - 1) * 14)
                        .accessibilityHidden(true)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(node.session.roleName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(appearance.foreground)
                            .lineLimit(1)
                        Text(branchBadgeText)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(isCurrent ? appearance.accent : appearance.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                isCurrent ? appearance.accentSoft : appearance.subtleSurface,
                                in: Capsule()
                            )
                    }

                    Text("共 \(node.turnCount) 幕 · \(Self.dateFormatter.string(from: node.session.createdAt))")
                        .font(.caption)
                        .foregroundStyle(appearance.secondary)
                }

                Spacer(minLength: 8)

                if isCurrent {
                    Text("当前")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(appearance.accentSoft, in: Capsule())
                } else {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(appearance.secondary.opacity(0.6))
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: LibraryAppearance.minimumControlHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled || isCurrent)
        .opacity(disabled ? 0.55 : 1)
    }
}

private struct StoryRewindTurnRow: View {
    let sequence: Int
    let title: String
    let preview: String
    let appearance: LibraryAppearance
    let isForking: Bool
    let canFork: Bool
    let onFork: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                if !preview.isEmpty {
                    Text(preview)
                        .font(.caption)
                        .foregroundStyle(appearance.secondary)
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 8)

            Button(action: onFork) {
                HStack(spacing: 4) {
                    if isForking {
                        ProgressView()
                            .tint(appearance.accent)
                            .scaleEffect(0.75)
                    } else {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.caption2.weight(.semibold))
                    }
                    Text(isForking ? "分叉中…" : "从此回溯分叉")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(appearance.accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(appearance.accentSoft, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(!canFork)
            .opacity(canFork ? 1 : 0.5)
            .accessibilityIdentifier("story.branchGraph.fork.\(sequence)")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: LibraryAppearance.minimumControlHeight, alignment: .leading)
    }
}
