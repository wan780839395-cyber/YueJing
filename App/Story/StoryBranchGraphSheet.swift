import Foundation
import ReaderDomain
import SwiftUI

/// Branch graph and rewind/fork management sheet presented exclusively from `StoryTheaterSettingsSheet`.
/// Follows the restrained "浑仪书阁" visual system and decomposes subviews for fast Swift 6 type-checking.
@MainActor
struct StoryBranchGraphSheet: View {
    struct BranchNode: Identifiable, Equatable {
        let session: StorySession
        let depth: Int
        let turnCount: Int
        let lastUpdatedAt: Date

        var id: UUID { session.id }
    }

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
    @State private var loadTask: Task<Void, Never>?
    @State private var forkTask: Task<Void, Never>?

    @Environment(\.dismiss) private var dismiss

    private var canFork: Bool {
        !isBusyWithTurn && forkingSequence == nil && model.service != nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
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
        .onAppear {
            loadBranchTree()
        }
        .onDisappear {
            loadTask?.cancel()
            loadTask = nil
            forkTask?.cancel()
            forkTask = nil
        }
        .accessibilityIdentifier("story.branchGraph.sheet")
    }

    // MARK: - Sections

    private var branchTreeSection: some View {
        VStack(alignment: .leading, spacing: 10) {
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
                VStack(spacing: 0) {
                    ForEach(Array(branchNodes.enumerated()), id: \.element.id) { index, node in
                        if index > 0 {
                            Divider()
                                .overlay(appearance.edge.opacity(0.5))
                                .padding(.leading, 14)
                        }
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
        VStack(alignment: .leading, spacing: 10) {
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

            VStack(spacing: 0) {
                StoryRewindTurnRow(
                    sequence: 0,
                    title: "序幕开篇",
                    preview: currentSession.premise.trimmingCharacters(in: .whitespacesAndNewlines),
                    appearance: appearance,
                    isForking: forkingSequence == 0,
                    canFork: canFork
                ) {
                    triggerFork(afterSequence: 0)
                }

                ForEach(currentTurns) { turn in
                    Divider()
                        .overlay(appearance.edge.opacity(0.5))
                        .padding(.leading, 14)
                    StoryRewindTurnRow(
                        sequence: turn.sequence,
                        title: "第 \(turn.sequence) 幕",
                        preview: turn.action.trimmingCharacters(in: .whitespacesAndNewlines),
                        appearance: appearance,
                        isForking: forkingSequence == turn.sequence,
                        canFork: canFork
                    ) {
                        triggerFork(afterSequence: turn.sequence)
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

    private func loadBranchTree() {
        guard let store = model.service?.store else {
            branchNodes = [
                BranchNode(
                    session: currentSession,
                    depth: 0,
                    turnCount: currentTurns.count,
                    lastUpdatedAt: currentSession.createdAt
                )
            ]
            return
        }
        isLoadingTree = true
        loadErrorMessage = nil
        loadTask?.cancel()
        loadTask = Task { @MainActor in
            defer {
                isLoadingTree = false
                loadTask = nil
            }
            do {
                let allSessions = try await store.storySessions()
                guard !Task.isCancelled else { return }
                let related = Self.relatedFamilySessions(for: currentSession, in: allSessions)
                var turnCounts: [UUID: Int] = [currentSession.id: currentTurns.count]
                for item in related where item.id != currentSession.id {
                    let turns = (try? await store.storyTurns(sessionID: item.id)) ?? []
                    guard !Task.isCancelled else { return }
                    turnCounts[item.id] = turns.count
                }
                branchNodes = Self.buildFlattenedTree(sessions: related, turnCounts: turnCounts)
            } catch is CancellationError {
                return
            } catch {
                loadErrorMessage = "读取分支图谱失败：\(error.localizedDescription)"
            }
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

    // MARK: - Tree Helpers

    private static func relatedFamilySessions(for target: StorySession, in all: [StorySession]) -> [StorySession] {
        let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        func rootID(of session: StorySession) -> UUID {
            var cursor = session
            var visited: Set<UUID> = [cursor.id]
            while let parentID = cursor.parentSessionID,
                  let parent = byID[parentID],
                  !visited.contains(parent.id) {
                visited.insert(parent.id)
                cursor = parent
            }
            return cursor.id
        }
        let targetRoot = rootID(of: target)
        let family = all.filter { rootID(of: $0) == targetRoot }
        if !family.isEmpty {
            return family
        }
        return [target]
    }

    private static func buildFlattenedTree(
        sessions: [StorySession],
        turnCounts: [UUID: Int]
    ) -> [BranchNode] {
        let ids = Set(sessions.map(\.id))
        var childrenByParent: [UUID?: [StorySession]] = [:]
        for session in sessions {
            let parentKey: UUID? = (session.parentSessionID.map { ids.contains($0) ? $0 : nil }) ?? nil
            childrenByParent[parentKey, default: []].append(session)
        }
        for key in childrenByParent.keys {
            childrenByParent[key]?.sort { lhs, rhs in
                if lhs.createdAt != rhs.createdAt {
                    return lhs.createdAt < rhs.createdAt
                }
                return lhs.id.uuidString < rhs.id.uuidString
            }
        }

        var result: [BranchNode] = []
        var visited: Set<UUID> = []

        func visit(parent: UUID?, depth: Int) {
            for item in childrenByParent[parent] ?? [] {
                guard !visited.contains(item.id) else { continue }
                visited.insert(item.id)
                result.append(
                    BranchNode(
                        session: item,
                        depth: depth,
                        turnCount: turnCounts[item.id] ?? 0,
                        lastUpdatedAt: item.createdAt
                    )
                )
                visit(parent: item.id, depth: depth + 1)
            }
        }

        visit(parent: nil, depth: 0)
        return result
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

                    Text("共 \(node.turnCount) 幕 · \(Self.dateFormatter.string(from: node.lastUpdatedAt))")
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
