import Foundation
import ReaderDomain
import SwiftUI

/// 世界书（World Info）可视化管理与手动开关 Sheet。
/// 支持查看全局 / 本局世界书条目、一键切换启用状态、从原著提炼条目，以及新增、编辑与删除条目。
@MainActor
struct StoryWorldBookManagerSheet: View {
    let appearance: LibraryAppearance
    let service: LibraryService?
    let sessionID: UUID?
    let sessionTitle: String?
    var preferredBookID: String? = nil
    var onDidMutate: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @FocusState private var searchFocused: Bool
    @State private var entries: [StoryWorldBookRecord] = []
    @State private var session: StorySession?
    @State private var owners = StoryWorldBookOwnerOptions(session: nil)
    @State private var groupMap: [String: String] = [:]
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var scopeFilter: ScopeFilter = .all
    @State private var statusFilter: StatusFilter = .all
    @State private var searchText = ""
    @State private var editingEntry: StoryWorldBookRecord?
    @State private var isPresentingNewEntry = false
    @State private var isPresentingDistillSheet = false
    @State private var exportingGroupName: String?
    @State private var isSelectingEntries = false
    @State private var selectedEntryIDs: Set<String> = []
    @State private var isBatchMutating = false
    @State private var pendingDeletion: PendingDeletion?

    private struct PendingDeletion {
        let title: String
        let buttonTitle: String
        let entries: [StoryWorldBookRecord]

        var message: String {
            if entries.count == 1 {
                return "删除后将不再参与后续回合的关键词触发与上下文注入。"
            }
            let globalCount = entries.filter { $0.sessionID == nil }.count
            let sessionCount = entries.count - globalCount
            var parts: [String] = []
            if globalCount > 0 { parts.append("全局 \(globalCount) 条") }
            if sessionCount > 0 { parts.append("本局 \(sessionCount) 条") }
            let scope = parts.isEmpty ? "共 \(entries.count) 条" : parts.joined(separator: "、")
            return "将永久删除 \(scope)，删除后不再参与后续回合触发。原始角色卡文件与其他分支不受影响。"
        }
    }

    private struct BookGroupSummary: Identifiable {
        let name: String
        let entries: [StoryWorldBookRecord]
        var id: String { name }
        var totalCount: Int { entries.count }
        var enabledCount: Int { entries.filter(\.enabled).count }
        var isAllEnabled: Bool { !entries.isEmpty && enabledCount == totalCount }
        var hasAnyEnabled: Bool { enabledCount > 0 }
    }

    private func resolvedGroupName(for entry: StoryWorldBookRecord) -> String? {
        StoryWorldBookGroupSettings.normalizedGroupName(groupMap[entry.id])
            ?? StoryWorldBookGroupSettings.normalizedGroupName(entry.groupName)
    }

    private func bookGroups(in source: [StoryWorldBookRecord]) -> [BookGroupSummary] {
        var names: [String] = []
        var grouped: [String: [StoryWorldBookRecord]] = [:]
        for entry in source {
            guard let name = resolvedGroupName(for: entry) else { continue }
            if grouped[name] == nil { names.append(name) }
            grouped[name, default: []].append(entry)
        }
        return names.compactMap { name in
            guard let items = grouped[name], !items.isEmpty else { return nil }
            return BookGroupSummary(name: name, entries: items)
        }
    }

    enum ScopeFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case global = "全局"
        case session = "本局"
        case applicable = "当前适用"

        var id: String { rawValue }
    }

    enum StatusFilter: String, CaseIterable, Identifiable {
        case all = "全部状态"
        case enabled = "已启用"
        case disabled = "已停用"
        case constant = "常驻"

        var id: String { rawValue }
    }

    private var filteredEntries: [StoryWorldBookRecord] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty && scopeFilter == .all && statusFilter == .all { return entries }
        return entries.filter { entry in
            switch scopeFilter {
            case .all:
                break
            case .global:
                guard entry.sessionID == nil else { return false }
            case .session:
                guard entry.sessionID != nil else { return false }
            case .applicable:
                guard let session, entry.applies(to: session) else { return false }
            }
            switch statusFilter {
            case .all:
                break
            case .enabled:
                guard entry.enabled else { return false }
            case .disabled:
                guard !entry.enabled else { return false }
            case .constant:
                guard entry.constant else { return false }
            }
            guard !query.isEmpty else { return true }
            return entry.triggers?.label?.localizedCaseInsensitiveContains(query) == true
                || entry.keywords.contains { $0.localizedCaseInsensitiveContains(query) }
                || entry.groupName?.localizedCaseInsensitiveContains(query) == true
                || StoryWorldBookSource.label(entry, groups: groupMap).localizedCaseInsensitiveContains(query)
                || owners.label(entry.worldBookOwner).localizedCaseInsensitiveContains(query)
                || entry.content.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    summaryHeaderCard

                    if let service {
                        StoryWorldBookExportButton(store: service.store, sessionID: sessionID)
                            .disabled(isLoading || entries.isEmpty)
                        StoryWorldBookScanPanel(appearance: appearance, service: service, sessionID: sessionID,
                                                entries: entries, groups: groupMap)
                    }
                    if sessionID != nil { scopePickerBar }
                    if !entries.isEmpty { statusFilterBar }
                    searchBar

                    if let errorMessage {
                        errorBanner(errorMessage)
                    }

                    entriesContent
                }
                .padding(16)
            }
            .background(appearance.page.ignoresSafeArea())
            .storyKeyboardDismissible()
            .navigationTitle("世界书管理")
            .navigationBarTitleDisplayMode(.inline)
            .tint(appearance.accent)
            .toolbarBackground(appearance.page, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .accessibilityIdentifier("story.worldBook.close")
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    if !entries.isEmpty {
                        Button(isSelectingEntries ? "完成" : "多选") {
                            isSelectingEntries.toggle()
                            if !isSelectingEntries { selectedEntryIDs.removeAll() }
                        }
                        .accessibilityIdentifier("story.worldBook.selectMode")
                        .disabled(service == nil || isBatchMutating)
                    }
                    Button {
                        isPresentingNewEntry = true
                    } label: {
                        Label("新增条目", systemImage: "plus")
                    }
                    .accessibilityIdentifier("story.worldBook.add")
                    .disabled(service == nil || sessionID != nil && session == nil || isBatchMutating)
                }
            }
            .task(id: sessionID) {
                await loadEntries()
            }
            .sheet(isPresented: $isPresentingNewEntry) {
                StoryWorldBookEntryEditorSheet(
                    appearance: appearance,
                    existing: nil,
                    defaultSessionID: sessionID,
                    owners: owners,
                    onSave: { record in
                        await saveEntry(record, replacing: nil)
                    }
                )
            }
            .sheet(item: $editingEntry) { entry in
                StoryWorldBookEntryEditorSheet(
                    appearance: appearance,
                    existing: entry,
                    defaultSessionID: sessionID,
                    owners: owners,
                    onSave: { record in
                        await saveEntry(record, replacing: entry)
                    }
                )
            }
            .sheet(isPresented: $isPresentingDistillSheet) {
                StoryBookWorldBookDistillSheet(
                    appearance: appearance,
                    service: service,
                    sessionID: sessionID,
                    preferredBookID: preferredBookID,
                    onDidWriteEntries: {
                        await loadEntries()
                        onDidMutate?()
                    }
                )
            }
            .sheet(isPresented: Binding(
                get: { exportingGroupName != nil },
                set: { if !$0 { exportingGroupName = nil } }
            )) {
                if let service {
                    StoryWorldBookExportSheet(
                        store: service.store,
                        sessionID: sessionID,
                        initialGroup: exportingGroupName
                    )
                }
            }
            .confirmationDialog(
                pendingDeletion?.title ?? "确认删除这条世界书设定？",
                isPresented: Binding(
                    get: { pendingDeletion != nil },
                    set: { if !$0 { pendingDeletion = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let target = pendingDeletion {
                    Button(target.buttonTitle, role: .destructive) {
                        pendingDeletion = nil
                        deleteEntries(target.entries)
                    }
                }
                Button("取消", role: .cancel) {
                    pendingDeletion = nil
                }
            } message: {
                Text(pendingDeletion?.message ?? "删除后将不再参与后续回合的关键词触发与上下文注入。")
            }
        }
        .storySheetChrome(appearance)
    }

    @ViewBuilder
    private var entriesContent: some View {
        let matches = filteredEntries
        let groups = bookGroups(in: matches)
        if !groups.isEmpty { groupQuickBar(groups) }
        if !entries.isEmpty { batchSelectionBar(matches: matches) }
        if isLoading && entries.isEmpty {
            HStack(spacing: 8) {
                ProgressView()
                    .tint(appearance.accent)
                Text("正在读取世界书条目…")
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 28)
        } else if matches.isEmpty {
            emptyStateCard
        } else {
            LazyVStack(alignment: .leading, spacing: 12) {
                YueSectionTitle(title: "\(scopeFilter.rawValue) · \(matches.count) 条", appearance: appearance)
                    .yueMotion(value: scopeFilter)
                ForEach(matches) { entry in
                    StoryWorldBookEntryRow(
                        entry: entry,
                        sourceLabel: StoryWorldBookSource.label(entry, groups: groupMap),
                        ownerLabel: owners.label(entry.worldBookOwner),
                        applies: session.map { entry.applies(to: $0) },
                        appearance: appearance,
                        isSelecting: isSelectingEntries,
                        isSelected: selectedEntryIDs.contains(entry.id),
                        onToggleSelect: {
                            if selectedEntryIDs.contains(entry.id) {
                                selectedEntryIDs.remove(entry.id)
                            } else {
                                selectedEntryIDs.insert(entry.id)
                            }
                            StoryHaptics.selection()
                        },
                        onToggleEnabled: { newValue in
                            toggleEntry(entry, enabled: newValue)
                        },
                        onEdit: {
                            editingEntry = entry
                        },
                        onDelete: {
                            pendingDeletion = PendingDeletion(
                                title: "确认删除这条世界书设定？",
                                buttonTitle: "删除条目",
                                entries: [entry]
                            )
                        }
                    )
                }
            }
        }
    }

    private var summaryHeaderCard: some View {
        let totals = entries.reduce(into: (enabled: 0, global: 0)) { result, entry in
            if entry.enabled { result.enabled += 1 }
            if entry.sessionID == nil { result.global += 1 }
        }
        var metrics: [StoryWorkshopMetrics.Item] = [.init("全局", "\(totals.global)")]
        if sessionID != nil { metrics.append(.init("本局", "\(entries.count - totals.global)")) }
        metrics.append(.init("已启用", "\(totals.enabled)/\(entries.count)"))
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                YueSeal(systemImage: "books.vertical.fill", appearance: appearance, selected: true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(sessionTitle ?? (sessionID != nil ? "本局世界书" : "全局世界书"))
                        .font(.headline)
                        .foregroundStyle(appearance.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)
                    Text(sessionID == nil ? "全局条目可供多局使用。用试扫检查关键词和预算。"
                         : "切换讲者或玩家后，可用「当前适用」核对归属。其他人的条目仍保留。")
                        .font(.caption)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            StoryWorkshopMetrics(appearance: appearance, items: metrics)

            Button {
                isPresentingDistillSheet = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("从原著提炼")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(appearance.accent)
                        Text("按关键词查找原文，整理成条目")
                            .font(.caption)
                            .foregroundStyle(appearance.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(appearance.accent.opacity(0.75))
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
            }
            .buttonStyle(AppControlButtonStyle(
                foreground: appearance.accent,
                surface: appearance.accentSoft,
                border: appearance.accent.opacity(0.24),
                cornerRadius: 11
            ))
            .disabled(service == nil)
            .accessibilityIdentifier("story.worldbook.distill.open")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .yuePaper(appearance)
    }

    private var scopePickerBar: some View {
        let picker = Picker("范围筛选", selection: $scopeFilter) {
            ForEach(ScopeFilter.allCases) { scope in Text(scope.rawValue).tag(scope) }
        }
        return Group {
            if dynamicTypeSize.isAccessibilitySize { picker.pickerStyle(.menu) }
            else { picker.pickerStyle(.segmented) }
        }
        .accessibilityIdentifier("story.worldBook.scopePicker")
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(appearance.secondary)
                .accessibilityHidden(true)
            TextField("搜索关键词、设定、来源或分组", text: $searchText)
                .font(.subheadline)
                .focused($searchFocused)
                .foregroundStyle(appearance.foreground)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityLabel("搜索关键词或设定正文")
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.body)
                        .foregroundStyle(appearance.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(YuePressStyle())
                .accessibilityLabel("清空搜索")
                .yueRevealTransition()
            }
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 48)
        .yuePaper(appearance, selected: searchFocused, radius: 14)
        .yueMotion(value: searchText.isEmpty)
    }

    private func groupQuickBar(_ groups: [BookGroupSummary]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("整本世界书")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.secondary)
                Text("轻点启停 · 右侧一键删整本")
                    .font(.caption2)
                    .foregroundStyle(appearance.secondary.opacity(0.75))
                    .lineLimit(1)
                Spacer(minLength: 6)
                Menu {
                    ForEach(groups) { group in
                        Button(role: .destructive) {
                            pendingDeletion = PendingDeletion(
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
                .disabled(service == nil || isBatchMutating)
                .accessibilityIdentifier("story.worldBook.deleteGroupMenu")
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(groups) { group in
                        Button {
                            setEntriesEnabled(group.entries, enabled: !group.isAllEnabled)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: group.isAllEnabled ? "checkmark.circle.fill" : (group.hasAnyEnabled ? "circle.lefthalf.filled" : "circle"))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(group.hasAnyEnabled ? appearance.accent : appearance.secondary)
                                Text(group.name)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(appearance.foreground)
                                    .lineLimit(1)
                                Text("\(group.enabledCount)/\(group.totalCount)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(appearance.secondary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(group.hasAnyEnabled ? appearance.accentSoft : appearance.subtleSurface, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(service == nil || isBatchMutating)
                        .contextMenu {
                            Button {
                                setEntriesEnabled(group.entries, enabled: true)
                            } label: {
                                Label("开启整本（\(group.totalCount) 条）", systemImage: "checkmark.circle")
                            }
                            .disabled(group.isAllEnabled)
                            Button {
                                setEntriesEnabled(group.entries, enabled: false)
                            } label: {
                                Label("停用整本（\(group.totalCount) 条）", systemImage: "pause.circle")
                            }
                            .disabled(!group.hasAnyEnabled)
                            Button {
                                exportingGroupName = group.name
                            } label: {
                                Label("导出此本世界书", systemImage: "square.and.arrow.up")
                            }
                            .disabled(service == nil)
                            Button(role: .destructive) {
                                pendingDeletion = PendingDeletion(
                                    title: "删除整本世界书「\(group.name)」？",
                                    buttonTitle: "删除全部 \(group.totalCount) 条",
                                    entries: group.entries
                                )
                            } label: {
                                Label("删除整本世界书（\(group.totalCount) 条）", systemImage: "trash")
                            }
                        }
                    }
                }
                .padding(.vertical, 1)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .yuePaper(appearance, radius: 14)
    }

    @ViewBuilder
    private func batchSelectionBar(matches: [StoryWorldBookRecord]) -> some View {
        if isSelectingEntries {
            let matchIDs = Set(matches.map(\.id))
            let selected = entries.filter { selectedEntryIDs.contains($0.id) }
            let allVisibleSelected = !matchIDs.isEmpty && matchIDs.isSubset(of: selectedEntryIDs)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Button {
                        if allVisibleSelected {
                            selectedEntryIDs.subtract(matchIDs)
                        } else {
                            selectedEntryIDs.formUnion(matchIDs)
                        }
                    } label: {
                        Text(allVisibleSelected ? "取消全选当前" : "全选当前筛选 (\(matches.count))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(appearance.accent)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 34)
                            .background(appearance.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(matches.isEmpty || isBatchMutating)
                    .accessibilityIdentifier("story.worldBook.selectAllFiltered")

                    Spacer(minLength: 4)

                    Text("已选 \(selected.count) 条")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(appearance.secondary)
                }

                HStack(spacing: 8) {
                    Button {
                        setEntriesEnabled(selected, enabled: true)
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
                    .disabled(selected.isEmpty || isBatchMutating || service == nil)

                    Button {
                        setEntriesEnabled(selected, enabled: false)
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
                    .disabled(selected.isEmpty || isBatchMutating || service == nil)

                    Button(role: .destructive) {
                        pendingDeletion = PendingDeletion(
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
                    .disabled(selected.isEmpty || isBatchMutating || service == nil)
                    .accessibilityIdentifier("story.worldBook.batchDelete")
                }

                if let activeSession = sessionID {
                    let movableToGlobal = selected.filter { !$0.isIdentityBound && $0.sessionID != nil }
                    let movableToSession = selected.filter { !$0.isIdentityBound && $0.sessionID == nil }
                    HStack(spacing: 8) {
                        Button {
                            moveEntriesScope(movableToGlobal, targetSessionID: nil)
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
                        .disabled(movableToGlobal.isEmpty || isBatchMutating || service == nil)
                        .accessibilityIdentifier("story.worldBook.batchMoveGlobal")

                        Button {
                            moveEntriesScope(movableToSession, targetSessionID: activeSession)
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
                        .disabled(movableToSession.isEmpty || isBatchMutating || service == nil)
                        .accessibilityIdentifier("story.worldBook.batchMoveSession")
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .yuePaper(appearance, selected: true, radius: 14)
        }
    }

    private var statusFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(StatusFilter.allCases) { item in
                    let active = statusFilter == item
                    Button {
                        statusFilter = item
                    } label: {
                        Text(item.rawValue)
                            .font(.caption.weight(active ? .semibold : .medium))
                            .foregroundStyle(active ? appearance.accent : appearance.secondary)
                            .padding(.horizontal, 11)
                            .frame(minHeight: 32)
                            .background(active ? appearance.accentSoft : appearance.subtleSurface, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("story.worldBook.status.\(item.rawValue)")
                }
            }
        }
    }

    private func errorBanner(_ message: String) -> some View {
        Text(message)
            .font(.caption)
            .foregroundStyle(appearance.sealAccent)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(appearance.sealSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var emptyStateCard: some View {
        VStack(spacing: 10) {
            Image(systemName: "books.vertical")
                .font(.title3)
                .foregroundStyle(appearance.secondary.opacity(0.75))
                .accessibilityHidden(true)
            Text(entries.isEmpty ? "暂无世界书条目" : "没有匹配当前筛选的条目")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(appearance.foreground)
            if entries.isEmpty {
                Text("点按「从原著提炼」或右上角「+」新建条目，也可在酒馆工坊导入世界书，或随角色开局载入卡内世界书。")
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
                    .multilineTextAlignment(.center)
            } else {
                Button("清空搜索并查看全部") {
                    searchText = ""
                    scopeFilter = .all
                    statusFilter = .all
                    searchFocused = false
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.55), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    private func loadEntries() async {
        guard let service else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let current: StorySession?
            if let sessionID {
                guard let found = try await service.store.storySessions().first(where: { $0.id == sessionID }) else {
                    throw StoryTurnError.unavailableSession
                }
                current = found
            } else { current = nil }
            let records = try await service.storyWorldBookEntries(sessionID: sessionID)
            try Task.checkCancellation()
            session = current
            owners = StoryWorldBookOwnerOptions(session: current)
            entries = records
            groupMap = StoryWorldBookGroupSettings.loadMap()
            errorMessage = nil
        } catch {
            errorMessage = "读取世界书失败：\(error.localizedDescription)"
        }
    }

    private func toggleEntry(_ entry: StoryWorldBookRecord, enabled: Bool) {
        guard let service else { return }
        var updated = entry
        updated.enabled = enabled
        if let index = entries.firstIndex(where: { $0.id == entry.id }) {
            entries[index] = updated
        }
        Task {
            do {
                try await service.saveOwnedStoryWorldBookEntry(updated, replacing: entry, in: sessionID)
                await loadEntries()
                onDidMutate?()
            } catch {
                await loadEntries()
                errorMessage = "更新开关失败，请检查最新条目后重试。"
            }
        }
    }

    private func saveEntry(_ record: StoryWorldBookRecord, replacing original: StoryWorldBookRecord?) async -> Bool {
        guard let service else { return false }
        do {
            var updated = record
            if let original, original.sessionID != record.sessionID, let group = groupMap[original.id] {
                updated.groupName = group
            }
            try await service.saveOwnedStoryWorldBookEntry(updated, replacing: original, in: sessionID)
            onDidMutate?()
            await loadEntries()
            return true
        } catch {
            await loadEntries()
            errorMessage = "未保存，条目或当前角色可能已变化。请核对最新内容。"
            return false
        }
    }

    private func setEntriesEnabled(_ targets: [StoryWorldBookRecord], enabled: Bool) {
        guard let service, !targets.isEmpty, !isBatchMutating else { return }
        let ids = targets.filter { $0.enabled != enabled }.map(\.id)
        guard !ids.isEmpty else { return }
        isBatchMutating = true
        Task {
            defer { isBatchMutating = false }
            do {
                _ = try await service.setStoryWorldBookEntriesEnabled(ids: ids, enabled: enabled)
                await loadEntries()
                onDidMutate?()
                StoryHaptics.selection()
            } catch {
                await loadEntries()
                errorMessage = "批量更新开关失败：\(error.localizedDescription)"
            }
        }
    }

    private func moveEntriesScope(_ targets: [StoryWorldBookRecord], targetSessionID: UUID?) {
        guard let service, !targets.isEmpty, !isBatchMutating else { return }
        let ids = targets.map(\.id)
        isBatchMutating = true
        Task {
            defer { isBatchMutating = false }
            do {
                _ = try await service.moveStoryWorldBookEntriesScope(ids: ids, sessionID: targetSessionID)
                selectedEntryIDs.subtract(ids)
                await loadEntries()
                onDidMutate?()
                StoryHaptics.selection()
            } catch {
                await loadEntries()
                errorMessage = "批量调整归属失败：\(error.localizedDescription)"
            }
        }
    }

    private func deleteEntries(_ targets: [StoryWorldBookRecord]) {
        guard let service, !targets.isEmpty, !isBatchMutating else { return }
        let ids = targets.map(\.id)
        isBatchMutating = true
        Task {
            defer { isBatchMutating = false }
            do {
                _ = try await service.deleteStoryWorldBookEntries(ids: ids)
                StoryWorldBookGroupSettings.removeEntries(ids: ids)
                let removedSet = Set(ids)
                entries.removeAll { removedSet.contains($0.id) }
                selectedEntryIDs.subtract(removedSet)
                for id in ids { groupMap.removeValue(forKey: id) }
                if entries.isEmpty { isSelectingEntries = false }
                errorMessage = nil
                onDidMutate?()
                StoryHaptics.selection()
            } catch {
                errorMessage = "删除条目失败：\(error.localizedDescription)"
            }
        }
    }
}

// MARK: - Entry Row Subview

@MainActor
private struct StoryWorldBookEntryRow: View {
    let entry: StoryWorldBookRecord
    let sourceLabel: String
    let ownerLabel: String
    let applies: Bool?
    let appearance: LibraryAppearance
    var isSelecting: Bool = false
    var isSelected: Bool = false
    var onToggleSelect: (() -> Void)? = nil
    let onToggleEnabled: (Bool) -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void
    @State private var showingFullText = false

    private var titleSummary: String {
        if let label = entry.triggers?.label, !label.isEmpty { return label }
        if !entry.keywords.isEmpty {
            return entry.keywords.prefix(3).joined(separator: " / ")
        }
        let firstLine = entry.content.drop(while: { $0.isWhitespace && !$0.isNewline })
            .prefix(24).prefix(while: { !$0.isNewline })
        return firstLine.isEmpty ? "未命名条目" : String(firstLine)
    }

    private var scopeLabel: String {
        entry.sessionID == nil ? "全局" : "本局"
    }

    private var trimmedGroupName: String? {
        guard let raw = entry.groupName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                if isSelecting {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? appearance.accent : appearance.secondary)
                        .padding(.top, 2)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: StoryLongTextDisclosure.excerpt(titleSummary))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(entry.enabled ? appearance.foreground : appearance.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    badgesRow
                    if entry.isIdentityBound {
                        attribution("条目归属", ownerLabel)
                            .foregroundStyle(applies == false ? appearance.secondary : appearance.accent)
                        if applies == false {
                            Text("当前不适用").font(.caption.weight(.medium)).foregroundStyle(appearance.secondary)
                        }
                    }
                    attribution("条目来源", sourceLabel).foregroundStyle(appearance.secondary)
                }

                Spacer(minLength: 4)

                Toggle("", isOn: Binding(
                    get: { entry.enabled },
                    set: { onToggleEnabled($0) }
                ))
                .labelsHidden()
                .tint(appearance.accent)
                .accessibilityLabel("启用世界书条目 \(titleSummary)")
            }

            Text(verbatim: StoryLongTextDisclosure.excerpt(entry.content))
                .font(.subheadline)
                .foregroundStyle(appearance.secondary)
                .lineLimit(3)

            Divider()
            StoryFittingRow(spacing: 12) {
                Text("优先级 \(entry.priority) · 扫描 \(entry.scanDepth) \(entry.triggers?.messageDepth == true ? "条消息" : "轮")")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(appearance.secondary)
                HStack(spacing: 8) {
                    Button { showingFullText = true } label: {
                        Label("全文", systemImage: "doc.text.magnifyingglass")
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("展开条目全文")
                    Button(action: onEdit) {
                        Text("编辑").frame(minWidth: 44, minHeight: 44)
                    }
                    Button(role: .destructive, action: onDelete) {
                        Text("删除").frame(minWidth: 44, minHeight: 44)
                    }
                    .foregroundStyle(appearance.sealAccent)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(appearance.accent)
                .buttonStyle(YuePressStyle())
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .yuePaper(appearance, selected: isSelecting ? isSelected : showingFullText, radius: 16)
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onTapGesture {
            guard isSelecting else { return }
            onToggleSelect?()
        }
        .sheet(isPresented: $showingFullText) {
            StoryLongTextSheet(title: "世界书条目", text: entry.content)
        }
    }

    @ViewBuilder
    private func attribution(_ title: String, _ text: String) -> some View {
        if StoryLongTextDisclosure.needsPreview(text) {
            StoryLongTextDisclosure(title: title, text: text)
        } else {
            Text(verbatim: text).font(.caption)
        }
    }

    private var badgesRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                scopeBadge
                groupBadge
                constantBadge
                spoilerGuardBadge
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    scopeBadge
                    groupBadge
                    constantBadge
                }
                spoilerGuardBadge
            }
        }
    }

    private var scopeBadge: some View {
        Text(scopeLabel)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(entry.sessionID == nil ? appearance.secondary : appearance.accent)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                (entry.sessionID == nil ? appearance.subtleSurface : appearance.accentSoft),
                in: Capsule()
            )
    }

    @ViewBuilder
    private var groupBadge: some View {
        if let group = trimmedGroupName {
            Text(group)
                .font(.caption2.weight(.medium))
                .foregroundStyle(appearance.secondary)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(appearance.subtleSurface, in: Capsule())
        }
    }

    @ViewBuilder
    private var constantBadge: some View {
        if entry.constant {
            Text("常驻")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(appearance.sealAccent)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(appearance.sealSoft, in: Capsule())
        }
    }

    @ViewBuilder
    private var spoilerGuardBadge: some View {
        if entry.spoilerGuard {
            HStack(spacing: 3) {
                Image(systemName: "eye.slash")
                    .font(.system(size: 9, weight: .semibold))
                    .accessibilityHidden(true)
                Text("防穿帮保密")
                    .font(.caption2.weight(.semibold))
            }
            .foregroundStyle(appearance.sealAccent)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(appearance.sealSoft, in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(appearance.sealAccent.opacity(0.28), lineWidth: 0.6)
                    .allowsHitTesting(false)
            }
        }
    }
}

// MARK: - Entry Editor Sheet

@MainActor
private struct StoryWorldBookEntryEditorSheet: View {
    let appearance: LibraryAppearance
    let existing: StoryWorldBookRecord?
    let defaultSessionID: UUID?
    let owners: StoryWorldBookOwnerOptions
    let onSave: (StoryWorldBookRecord) async -> Bool

    @Environment(\.dismiss) private var dismiss
    @State private var keywordsText: String
    @State private var contentText: String
    @State private var isConstant: Bool
    @State private var spoilerGuard: Bool
    @State private var isEnabled: Bool
    @State private var priority: Int
    @State private var scanDepth: Int
    @State private var triggerDraft: StoryWorldBookTriggerDraft
    @State private var owner: StoryWorldBook.Owner
    @State private var confirmingChange = false
    @State private var failed = false
    @State private var isSaving = false

    init(
        appearance: LibraryAppearance,
        existing: StoryWorldBookRecord?,
        defaultSessionID: UUID?,
        owners: StoryWorldBookOwnerOptions,
        onSave: @escaping (StoryWorldBookRecord) async -> Bool
    ) {
        self.appearance = appearance
        self.existing = existing
        self.defaultSessionID = defaultSessionID
        self.owners = owners
        self.onSave = onSave
        _keywordsText = State(initialValue: existing?.keywords.joined(separator: ", ") ?? "")
        _contentText = State(initialValue: existing?.content ?? "")
        _isConstant = State(initialValue: existing?.constant ?? false)
        _spoilerGuard = State(initialValue: existing?.spoilerGuard ?? false)
        _isEnabled = State(initialValue: existing?.enabled ?? true)
        _priority = State(initialValue: existing?.priority ?? 0)
        _scanDepth = State(initialValue: existing?.scanDepth ?? 4)
        _triggerDraft = State(initialValue: StoryWorldBookTriggerDraft(record: existing))
        _owner = State(initialValue: existing?.worldBookOwner ?? (defaultSessionID == nil ? .global : .session))
    }

    private var canSave: Bool {
        !contentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSaving && scanDepth >= 0
            && owner != .invalid && (owner.isGlobal || defaultSessionID != nil)
            && (triggerDraft.destination != "outlet" || !triggerDraft.outlet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            && (triggerDraft.destination != "depth" || triggerDraft.injectionDepth >= 0)
    }

    var body: some View {
        NavigationStack {
            Form {
                if failed {
                    Text("未保存，编辑内容已保留。请核对条目或角色是否已变化。")
                        .font(.footnote).foregroundStyle(appearance.sealAccent)
                }
                if defaultSessionID != nil || existing?.isIdentityBound == true {
                    StoryWorldBookOwnerPicker(selection: $owner, options: owners, appearance: appearance)
                }
                Section {
                    TextField("条目名称（可选）", text: $triggerDraft.label)
                    TextField("例如：青云宗, 灵石, 师尊", text: $keywordsText, axis: .vertical)
                        .foregroundStyle(appearance.foreground)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityLabel("触发关键词")
                    Toggle("常驻生效（无须关键词触发）", isOn: $isConstant)
                        .tint(appearance.accent)
                    Toggle("仅作防穿帮红线（禁止剧透）", isOn: $spoilerGuard)
                        .tint(appearance.accent)
                        .accessibilityIdentifier("story.worldBook.editor.spoilerGuard")
                    Toggle("启用此条目", isOn: $isEnabled)
                        .tint(appearance.accent)
                } header: {
                    Text("触发关键词（逗号分隔）").foregroundStyle(appearance.secondary)
                }
                .listRowBackground(appearance.surface)

                Section {
                    TextEditor(text: $contentText)
                        .frame(minHeight: 140)
                        .font(.subheadline)
                        .foregroundStyle(appearance.foreground)
                        .scrollContentBackground(.hidden)
                } header: {
                    Text("设定内容").foregroundStyle(appearance.secondary)
                }
                .listRowBackground(appearance.surface)

                Section {
                    LabeledContent("优先级") {
                        TextField("0", value: $priority, format: .number)
                            .multilineTextAlignment(.trailing).keyboardType(.numbersAndPunctuation)
                    }
                    Toggle("按酒馆消息数扫描和计时", isOn: $triggerDraft.messageDepth)
                    LabeledContent(triggerDraft.messageDepth ? "扫描消息数" : "扫描轮数") {
                        TextField("4", value: $scanDepth, format: .number)
                            .multilineTextAlignment(.trailing).keyboardType(.numberPad)
                    }
                    if triggerDraft.messageDepth {
                        Text("当前输入计作一条消息。设为 0 时仅使用递归和额外匹配来源。")
                            .font(.caption).foregroundStyle(appearance.secondary)
                    }
                } header: {
                    Text("注入参数").foregroundStyle(appearance.secondary)
                }
                .listRowBackground(appearance.surface)

                StoryWorldBookTriggerForm(draft: $triggerDraft, appearance: appearance)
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
                        .disabled(isSaving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        if let existing, existing.worldBookOwner != owner { confirmingChange = true }
                        else { commitSave() }
                    }
                    .foregroundStyle(appearance.accent)
                    .disabled(!canSave)
                }
            }
            .interactiveDismissDisabled(isSaving)
            .confirmationDialog("更改世界书条目归属？", isPresented: $confirmingChange, titleVisibility: .visible) {
                Button("确认更改") { commitSave() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("此条目将移到「\(owners.label(owner))」，原归属不再保留，之前的持续和冷却计时会清除。"
                     + (owner.isGlobal ? "其他对话也可能使用此条目。" : ""))
            }
        }
    }

    private func commitSave() {
        let parsedKeywords: [String]
        if let existing, keywordsText == existing.keywords.joined(separator: ", ") {
            parsedKeywords = existing.keywords
        } else { parsedKeywords = StoryWorldBook.splitKeywords(keywordsText) }
        let trimmedContent = existing?.content == contentText ? contentText : contentText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedContent.isEmpty else { return }

        guard canSave else { return }
        var record = StoryWorldBookRecord(
            id: existing?.id ?? UUID().uuidString,
            sessionID: owner.isGlobal ? nil : defaultSessionID,
            keywords: parsedKeywords,
            content: trimmedContent,
            constant: isConstant,
            priority: priority,
            scanDepth: max(0, scanDepth),
            position: triggerDraft.position,
            enabled: isEnabled,
            groupName: existing?.groupName,
            spoilerGuard: spoilerGuard
        )
        var triggers = triggerDraft.updatedTriggers
        triggers.assignOwner(owner)
        record.triggers = triggers
        isSaving = true
        failed = false
        Task {
            let saved = await onSave(record)
            isSaving = false
            if saved { dismiss() }
            else { failed = true }
        }
    }
}

// MARK: - Book WorldBook Distill Sheet

private struct DistillSnippetItem: Identifiable {
    let id = UUID()
    let index: Int
    let text: String
    var isSelected: Bool = true
}

private struct DistillDraftEntry: Identifiable {
    let id = UUID()
    let name: String?
    let keywords: [String]
    let content: String
    let constant: Bool
    let groupName: String?
    var spoilerGuard: Bool
    var isSelected: Bool = true
}

private enum DistillModelChoice: String, CaseIterable {
    case summary
    case main
}

private enum ResolvedDistillModel {
    case summary(StoryModelConfiguration)
    case main(StoryModelConfiguration)
    case unconfigured

    var configuration: StoryModelConfiguration? {
        switch self {
        case .summary(let config), .main(let config):
            return config
        case .unconfigured:
            return nil
        }
    }
}

@MainActor
struct StoryBookWorldBookDistillSheet: View {
    let appearance: LibraryAppearance
    let service: LibraryService?
    let sessionID: UUID?
    var preferredBookID: String? = nil
    var onDidWriteEntries: () async -> Void = {}

    @Environment(\.dismiss) private var dismiss
    @State private var books: [LibraryBook] = []
    @State private var selectedBookID: String = ""
    @State private var isLoadingBooks = false
    @State private var keywordsInput: String = ""
    @State private var snippets: [DistillSnippetItem] = []
    @State private var hasExtractedSnippets = false
    @State private var isExtracting = false
    @State private var summaryModelConfig: StoryModelConfiguration?
    @State private var mainModelConfig: StoryModelConfiguration?
    @State private var preferredModelChoice: DistillModelChoice = .summary
    @State private var resolvedModel: ResolvedDistillModel = .unconfigured
    @State private var draftEntries: [DistillDraftEntry] = []
    @State private var hasDistilled = false
    @State private var isDistilling = false
    @State private var bindToSession: Bool
    @State private var isWriting = false
    @State private var errorMessage: String?
    @State private var activeTask: Task<Void, Never>?

    init(
        appearance: LibraryAppearance,
        service: LibraryService?,
        sessionID: UUID?,
        preferredBookID: String? = nil,
        onDidWriteEntries: @escaping () async -> Void = {}
    ) {
        self.appearance = appearance
        self.service = service
        self.sessionID = sessionID
        self.preferredBookID = preferredBookID
        self.onDidWriteEntries = onDidWriteEntries
        _bindToSession = State(initialValue: sessionID != nil)
    }

    private var selectedBook: LibraryBook? {
        books.first { $0.id == selectedBookID }
    }

    private var parsedKeywords: [String] {
        Self.parseKeywords(keywordsInput)
    }

    private var selectedSnippetTexts: [String] {
        snippets.filter(\.isSelected).map(\.text)
    }

    private var selectedDraftEntries: [DistillDraftEntry] {
        draftEntries.filter(\.isSelected)
    }

    private var isBusy: Bool {
        isExtracting || isDistilling || isWriting
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let errorMessage {
                        distillErrorBanner(errorMessage)
                    }

                    StoryDistillBookAndKeywordsSection(
                        appearance: appearance,
                        books: books,
                        selectedBookID: $selectedBookID,
                        isLoadingBooks: isLoadingBooks,
                        keywordsInput: $keywordsInput,
                        parsedKeywords: parsedKeywords,
                        isExtracting: isExtracting,
                        isDisabled: selectedBook == nil || parsedKeywords.isEmpty || isBusy,
                        onExtract: { startExtractSnippets() },
                        onCancelActive: { cancelActiveTask() }
                    )

                    if hasExtractedSnippets || !snippets.isEmpty {
                        StoryDistillSnippetsSection(
                            appearance: appearance,
                            bookTitle: selectedBook?.title ?? "",
                            snippets: $snippets,
                            isBusy: isBusy
                        )
                    }

                    StoryDistillModelActionSection(
                        appearance: appearance,
                        resolvedModel: resolvedModel,
                        canSwitchModel: summaryModelConfig != nil && mainModelConfig != nil,
                        modelChoice: $preferredModelChoice,
                        selectedSnippetCount: selectedSnippetTexts.count,
                        isDistilling: isDistilling,
                        isDisabled: resolvedModel.configuration == nil
                            || selectedBook == nil
                            || selectedSnippetTexts.isEmpty
                            || isBusy,
                        isKeepRawDisabled: selectedBook == nil
                            || selectedSnippetTexts.isEmpty
                            || isBusy,
                        onDistill: { startDistillEntries() },
                        onKeepRaw: { keepSelectedSnippetsAsRawEntries() },
                        onCancelActive: { cancelActiveTask() }
                    )

                    if hasDistilled || !draftEntries.isEmpty {
                        StoryDistillResultSection(
                            appearance: appearance,
                            draftEntries: $draftEntries,
                            showSessionBindingToggle: sessionID != nil,
                            bindToSession: $bindToSession,
                            isWriting: isWriting,
                            isDisabled: selectedDraftEntries.isEmpty || isBusy || service == nil,
                            onWrite: { startWriteEntries() }
                        )
                    }
                }
                .padding(16)
            }
            .background(appearance.page.ignoresSafeArea())
            .foregroundStyle(appearance.foreground)
            .tint(appearance.accent)
            .storyKeyboardDismissible()
            .navigationTitle("从原著提炼")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(appearance.page, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") {
                        cancelActiveTask()
                        dismiss()
                    }
                    .disabled(isWriting)
                    .accessibilityIdentifier("story.worldbook.distill.close")
                }
            }
            .task {
                loadInitialState()
            }
            .onChange(of: preferredModelChoice) { _ in
                applyResolvedModelChoice()
            }
            .onChange(of: selectedBookID) { _ in
                if hasExtractedSnippets || !snippets.isEmpty || hasDistilled || !draftEntries.isEmpty {
                    snippets = []
                    hasExtractedSnippets = false
                    draftEntries = []
                    hasDistilled = false
                    errorMessage = nil
                }
            }
            .onDisappear {
                cancelActiveTask()
            }
        }
        .accessibilityIdentifier("story.worldbook.distill.sheet")
    }

    private func distillErrorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(appearance.sealAccent)
                .padding(.top, 1)
                .accessibilityHidden(true)
            Text(message)
                .font(.caption)
                .foregroundStyle(appearance.sealAccent)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.sealSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(appearance.sealAccent.opacity(0.28), lineWidth: 0.7)
                .allowsHitTesting(false)
        }
    }

    private func loadInitialState() {
        refreshModelConfiguration()
        loadBooks()
    }

    private func refreshModelConfiguration() {
        summaryModelConfig = try? StoryModelVault.loadSummaryConfiguration()
        mainModelConfig = try? StoryModelVault.load()
        applyResolvedModelChoice()
    }

    private func applyResolvedModelChoice() {
        switch preferredModelChoice {
        case .summary:
            if let summaryModelConfig {
                resolvedModel = .summary(summaryModelConfig)
            } else if let mainModelConfig {
                resolvedModel = .main(mainModelConfig)
            } else {
                resolvedModel = .unconfigured
            }
        case .main:
            if let mainModelConfig {
                resolvedModel = .main(mainModelConfig)
            } else if let summaryModelConfig {
                resolvedModel = .summary(summaryModelConfig)
            } else {
                resolvedModel = .unconfigured
            }
        }
    }

    private func keepSelectedSnippetsAsRawEntries() {
        let chosenSnippets = selectedSnippetTexts
        guard !chosenSnippets.isEmpty else { return }
        let entries = StoryBookWorldBookDistiller.localEntries(
            keywords: parsedKeywords,
            snippets: chosenSnippets
        )
        draftEntries = entries.map { entry in
            DistillDraftEntry(
                name: entry.name,
                keywords: entry.keywords,
                content: entry.content,
                constant: entry.constant,
                groupName: entry.groupName,
                spoilerGuard: entry.spoilerGuard,
                isSelected: true
            )
        }
        hasDistilled = true
        errorMessage = nil
    }

    private func loadBooks() {
        guard let service else {
            books = []
            selectedBookID = ""
            errorMessage = "书库服务暂不可用，请稍后重试。"
            return
        }
        isLoadingBooks = true
        Task { @MainActor in
            defer { isLoadingBooks = false }
            do {
                let loaded = try await service.store.books()
                books = loaded
                if let preferred = preferredBookID,
                   loaded.contains(where: { $0.id == preferred }) {
                    selectedBookID = preferred
                } else {
                    selectedBookID = loaded.first?.id ?? ""
                }
                errorMessage = nil
            } catch {
                books = []
                selectedBookID = ""
                errorMessage = "读取书架书籍失败：\(error.localizedDescription)"
            }
        }
    }

    private func cancelActiveTask() {
        activeTask?.cancel()
        activeTask = nil
        isExtracting = false
        isDistilling = false
    }

    private func startExtractSnippets() {
        guard let service, let book = selectedBook else { return }
        let keywords = parsedKeywords
        guard !keywords.isEmpty else { return }

        cancelActiveTask()
        isExtracting = true
        errorMessage = nil

        activeTask = Task { @MainActor in
            defer {
                isExtracting = false
                activeTask = nil
            }
            do {
                let rawSnippets = try await StoryBookWorldBookDistiller.extractLocalSnippets(
                    for: keywords,
                    book: book,
                    store: service.store
                )
                guard !Task.isCancelled else { return }
                snippets = rawSnippets.enumerated().map { offset, text in
                    DistillSnippetItem(index: offset, text: text, isSelected: true)
                }
                hasExtractedSnippets = true
                draftEntries = []
                hasDistilled = false
                errorMessage = nil
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = "检索原著片段失败：\(error.localizedDescription)"
            }
        }
    }

    private func startDistillEntries() {
        refreshModelConfiguration()
        guard let book = selectedBook,
              let config = resolvedModel.configuration else {
            return
        }
        let chosenSnippets = selectedSnippetTexts
        guard !chosenSnippets.isEmpty else { return }
        let keywords = parsedKeywords

        cancelActiveTask()
        isDistilling = true
        errorMessage = nil

        activeTask = Task { @MainActor in
            defer {
                isDistilling = false
                activeTask = nil
            }
            do {
                let entries = try await StoryBookWorldBookDistiller.distillStrict(
                    bookTitle: book.title,
                    keywords: keywords,
                    snippets: chosenSnippets,
                    configuration: config
                )
                guard !Task.isCancelled else { return }
                draftEntries = entries.map { entry in
                    DistillDraftEntry(
                        name: entry.name,
                        keywords: entry.keywords,
                        content: entry.content,
                        constant: entry.constant,
                        groupName: entry.groupName,
                        spoilerGuard: entry.spoilerGuard,
                        isSelected: true
                    )
                }
                hasDistilled = true
                errorMessage = nil
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = "提炼世界书条目失败：\(error.localizedDescription)"
            }
        }
    }

    private func startWriteEntries() {
        guard let service else { return }
        let draftsToWrite = selectedDraftEntries
        guard !draftsToWrite.isEmpty, !isWriting else { return }

        let targetSessionID: UUID? = (sessionID != nil && bindToSession) ? sessionID : nil
        isWriting = true
        errorMessage = nil

        Task { @MainActor in
            var savedCount = 0
            defer { isWriting = false }
            do {
                for draft in draftsToWrite {
                    let record = StoryWorldBookRecord(
                        sessionID: targetSessionID,
                        keywords: draft.keywords,
                        content: draft.content,
                        constant: draft.constant,
                        priority: 0,
                        scanDepth: 4,
                        position: .beforeHistory,
                        enabled: true,
                        groupName: draft.groupName,
                        spoilerGuard: draft.spoilerGuard
                    )
                    try await service.saveStoryWorldBookEntry(record)
                    savedCount += 1
                }
                await onDidWriteEntries()
                dismiss()
            } catch {
                if savedCount > 0 {
                    await onDidWriteEntries()
                }
                errorMessage = savedCount > 0
                    ? "写入世界书失败（已写入 \(savedCount) 条）：\(error.localizedDescription)"
                    : "写入世界书失败：\(error.localizedDescription)"
            }
        }
    }

    private static func parseKeywords(_ raw: String) -> [String] {
        let separators = CharacterSet.whitespacesAndNewlines
            .union(CharacterSet(charactersIn: ",，、;；"))
        var seen: Set<String> = []
        var result: [String] = []
        for token in raw.components(separatedBy: separators) {
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let dedupeKey = trimmed.lowercased()
            if seen.insert(dedupeKey).inserted {
                result.append(trimmed)
            }
        }
        return result
    }
}

// MARK: - Distill Subviews

@MainActor
private struct StoryDistillStepHeader: View {
    let stepCode: String
    let title: String
    let trailingText: String?
    let appearance: LibraryAppearance

    var body: some View {
        HStack(spacing: 8) {
            Text(stepCode)
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundStyle(appearance.accent)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(appearance.accentSoft, in: Capsule())

            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(appearance.foreground)

            Spacer(minLength: 4)

            if let trailingText {
                Text(trailingText)
                    .font(.caption2.weight(.medium).monospacedDigit())
                    .foregroundStyle(appearance.secondary)
            }
        }
    }
}

@MainActor
private struct StoryDistillBookAndKeywordsSection: View {
    let appearance: LibraryAppearance
    let books: [LibraryBook]
    @Binding var selectedBookID: String
    let isLoadingBooks: Bool
    @Binding var keywordsInput: String
    let parsedKeywords: [String]
    let isExtracting: Bool
    let isDisabled: Bool
    let onExtract: () -> Void
    let onCancelActive: () -> Void

    private var selectedBook: LibraryBook? {
        books.first { $0.id == selectedBookID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StoryDistillStepHeader(
                stepCode: "01",
                title: "检索原著片段",
                trailingText: books.isEmpty ? nil : "\(books.count) 本可选",
                appearance: appearance
            )

            bookSelectorRow
            keywordsInputField

            if !parsedKeywords.isEmpty {
                parsedKeywordsStrip
            }

            extractActionRow
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.65), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var bookSelectorRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("目标原著")
                .font(.caption.weight(.medium))
                .foregroundStyle(appearance.secondary)

            if isLoadingBooks {
                HStack(spacing: 8) {
                    ProgressView()
                        .tint(appearance.accent)
                        .scaleEffect(0.85)
                    Text("正在读取书架书籍…")
                        .font(.caption)
                        .foregroundStyle(appearance.secondary)
                }
                .padding(.vertical, 8)
            } else if books.isEmpty {
                Text("书架中暂无可检索的原著书籍，请先导入书籍。")
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                HStack(spacing: 8) {
                    Picker("目标原著", selection: $selectedBookID) {
                        ForEach(books, id: \.id) { book in
                            Text("《\(book.title)》")
                                .tag(book.id)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .tint(appearance.foreground)
                    .accessibilityLabel("选择目标原著")
                    .accessibilityIdentifier("story.worldbook.distill.bookPicker")

                    Spacer(minLength: 4)

                    if let book = selectedBook {
                        Text(String(describing: book.format).uppercased())
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(appearance.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(appearance.surface, in: Capsule())
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(appearance.edge.opacity(0.6), lineWidth: 0.7)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    private var keywordsInputField: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("关键词")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(appearance.secondary)
                Spacer(minLength: 4)
                Text("空格、中英文逗号或顿号分隔")
                    .font(.caption2)
                    .foregroundStyle(appearance.secondary.opacity(0.8))
            }

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
                    .accessibilityHidden(true)

                TextField("", text: $keywordsInput)
                    .font(.subheadline)
                    .foregroundStyle(appearance.foreground)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .onSubmit {
                        if !isDisabled {
                            onExtract()
                        }
                    }
                    .accessibilityLabel("原著检索关键词")
                    .accessibilityIdentifier("story.worldbook.distill.keywords")

                if !keywordsInput.isEmpty {
                    Button {
                        keywordsInput = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(appearance.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("清空关键词")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(appearance.edge.opacity(0.6), lineWidth: 0.7)
                    .allowsHitTesting(false)
            }
        }
    }

    private var parsedKeywordsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(parsedKeywords, id: \.self) { keyword in
                    Text(keyword)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(appearance.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(appearance.accentSoft, in: Capsule())
                }
            }
        }
    }

    private var extractActionRow: some View {
        HStack(spacing: 8) {
            Button(action: onExtract) {
                HStack(spacing: 6) {
                    if isExtracting {
                        ProgressView()
                            .tint(appearance.accent)
                            .scaleEffect(0.8)
                        Text("正在检索原著片段…")
                    } else {
                        Image(systemName: StorySafeSymbol.resolved("text.magnifyingglass", fallback: "magnifyingglass"))
                            .accessibilityHidden(true)
                        Text("检索原著片段")
                    }
                }
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 40)
            }
            .buttonStyle(AppControlButtonStyle(
                foreground: appearance.accent,
                surface: appearance.accentSoft,
                border: appearance.accent.opacity(0.28),
                cornerRadius: 12
            ))
            .disabled(isDisabled)
            .accessibilityIdentifier("story.worldbook.distill.extract")

            if isExtracting {
                Button("取消", action: onCancelActive)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.sealAccent)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 40)
                    .background(appearance.sealSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .buttonStyle(.plain)
            }
        }
    }
}

@MainActor
private struct StoryDistillSnippetsSection: View {
    let appearance: LibraryAppearance
    let bookTitle: String
    @Binding var snippets: [DistillSnippetItem]
    let isBusy: Bool

    private var selectedCount: Int {
        snippets.filter(\.isSelected).count
    }

    private var allSelected: Bool {
        !snippets.isEmpty && selectedCount == snippets.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("本地命中片段")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                if !snippets.isEmpty {
                    Text("已选 \(selectedCount)/\(snippets.count)")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(appearance.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(appearance.accentSoft, in: Capsule())
                }
                Spacer(minLength: 4)
                if !snippets.isEmpty {
                    Button(allSelected ? "全不选" : "全选") {
                        let nextValue = !allSelected
                        for idx in snippets.indices {
                            snippets[idx].isSelected = nextValue
                        }
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(appearance.accent)
                    .buttonStyle(.plain)
                    .disabled(isBusy)
                }
            }

            if snippets.isEmpty {
                Text("未在《\(bookTitle)》中检索到包含当前关键词的原文片段，可更换或精简关键词后重新检索。")
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach($snippets) { $item in
                        StoryDistillSnippetRow(
                            item: $item,
                            appearance: appearance,
                            isBusy: isBusy
                        )
                    }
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
    }
}

@MainActor
private struct StoryDistillSnippetRow: View {
    @Binding var item: DistillSnippetItem
    let appearance: LibraryAppearance
    let isBusy: Bool
    @State private var showingSource = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                item.isSelected.toggle()
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: item.isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.subheadline)
                        .foregroundStyle(item.isSelected ? appearance.accent : appearance.secondary.opacity(0.6))
                        .padding(.top, 1)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text("片段 #\(item.index + 1)")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(item.isSelected ? appearance.foreground : appearance.secondary)
                            Text("· \(item.text.count) 字")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(appearance.secondary.opacity(0.8))
                            Spacer(minLength: 4)
                        }

                        Text(verbatim: StoryLongTextDisclosure.excerpt(item.text))
                            .font(.caption)
                            .foregroundStyle(item.isSelected ? appearance.foreground.opacity(0.9) : appearance.secondary)
                            .lineLimit(4)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isBusy)
            .accessibilityLabel("\(item.isSelected ? "已勾选" : "未勾选") 片段 \(item.index + 1)")

            Button { showingSource = true } label: {
                Label("查看原文", systemImage: "doc.text.magnifyingglass")
                    .frame(minHeight: 44)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(appearance.accent)
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .sheet(isPresented: $showingSource) {
                StoryLongTextSheet(title: "原文片段 \(item.index + 1)", text: item.text)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            (item.isSelected ? appearance.subtleSurface : appearance.subtleSurface.opacity(0.45)),
            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(
                    item.isSelected ? appearance.accent.opacity(0.32) : appearance.edge.opacity(0.45),
                    lineWidth: 0.7
                )
                .allowsHitTesting(false)
        }
    }
}

@MainActor
private struct StoryDistillModelActionSection: View {
    let appearance: LibraryAppearance
    let resolvedModel: ResolvedDistillModel
    let canSwitchModel: Bool
    @Binding var modelChoice: DistillModelChoice
    let selectedSnippetCount: Int
    let isDistilling: Bool
    let isDisabled: Bool
    let isKeepRawDisabled: Bool
    let onDistill: () -> Void
    let onKeepRaw: () -> Void
    let onCancelActive: () -> Void

    private var primaryButtonForeground: Color {
        appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StoryDistillStepHeader(
                stepCode: "02",
                title: "整理为世界书",
                trailingText: selectedSnippetCount > 0 ? "已选 \(selectedSnippetCount) 段原文" : nil,
                appearance: appearance
            )

            if canSwitchModel {
                Picker("提炼模型", selection: $modelChoice) {
                    Text("摘要模型").tag(DistillModelChoice.summary)
                    Text("主对话模型").tag(DistillModelChoice.main)
                }
                .pickerStyle(.segmented)
                .disabled(isDistilling)
                .accessibilityIdentifier("story.worldbook.distill.modelChoice")
            }

            modelStatusCard
            distillActionRow
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.65), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var modelStatusCard: some View {
        switch resolvedModel {
        case .summary(let config):
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(config.model)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                        .lineLimit(1)
                    Text("优先使用已配置的摘要模型进行提炼")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                }
                Spacer(minLength: 4)
                Text("摘要模型")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(appearance.accentSoft, in: Capsule())
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))

        case .main(let config):
            HStack(spacing: 8) {
                Image(systemName: "cpu")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(config.model)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                        .lineLimit(1)
                    Text(canSwitchModel ? "已切换为主对话模型进行提炼" : "未单独配置摘要模型，将使用主对话模型进行提炼")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                }
                Spacer(minLength: 4)
                Text("主模型")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(appearance.surface, in: Capsule())
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))

        case .unconfigured:
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "key.fill")
                    .font(.caption)
                    .foregroundStyle(appearance.sealAccent)
                    .padding(.top, 1)
                    .accessibilityHidden(true)
                Text("尚未配置可用模型，请先前往模型配置页面完成设置后再提炼。")
                    .font(.caption)
                    .foregroundStyle(appearance.sealAccent)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(appearance.sealSoft, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
    }

    private var distillActionRow: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button(action: onDistill) {
                    HStack(spacing: 6) {
                        if isDistilling {
                            ProgressView()
                                .tint(primaryButtonForeground)
                                .scaleEffect(0.8)
                            Text("正在提炼世界书条目…")
                        } else {
                            Image(systemName: "wand.and.stars")
                                .accessibilityHidden(true)
                            Text("AI 提炼条目")
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 40)
                }
                .buttonStyle(AppControlButtonStyle(
                    foreground: primaryButtonForeground,
                    surface: appearance.accent,
                    cornerRadius: 12
                ))
                .disabled(isDisabled)
                .accessibilityIdentifier("story.worldbook.distill.run")

                if isDistilling {
                    Button("取消", action: onCancelActive)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.sealAccent)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 40)
                        .background(appearance.sealSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .buttonStyle(.plain)
                } else {
                    Button(action: onKeepRaw) {
                        HStack(spacing: 4) {
                            Image(systemName: "text.quote")
                                .accessibilityHidden(true)
                            Text("直接保留原句")
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 40)
                        .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(appearance.edge.opacity(0.65), lineWidth: 0.7)
                                .allowsHitTesting(false)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(isKeepRawDisabled)
                    .accessibilityIdentifier("story.worldbook.distill.keepRaw")
                }
            }

            Text("提示：平时游玩已会自动实时检索原著原句直喂主模型；此处仅用于将常用总纲或精选原文长期存进世界书。")
                .font(.caption2)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

@MainActor
private struct StoryDistillResultSection: View {
    let appearance: LibraryAppearance
    @Binding var draftEntries: [DistillDraftEntry]
    let showSessionBindingToggle: Bool
    @Binding var bindToSession: Bool
    let isWriting: Bool
    let isDisabled: Bool
    let onWrite: () -> Void

    private var primaryButtonForeground: Color {
        appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white
    }

    private var selectedCount: Int {
        draftEntries.filter(\.isSelected).count
    }

    private var allSelected: Bool {
        !draftEntries.isEmpty && selectedCount == draftEntries.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                StoryDistillStepHeader(
                    stepCode: "03",
                    title: "提炼条目确认",
                    trailingText: draftEntries.isEmpty ? nil : "已选 \(selectedCount)/\(draftEntries.count)",
                    appearance: appearance
                )
            }

            if !draftEntries.isEmpty {
                HStack(spacing: 10) {
                    if showSessionBindingToggle {
                        Toggle("仅写入当前剧场", isOn: $bindToSession)
                            .font(.caption)
                            .foregroundStyle(appearance.secondary)
                            .tint(appearance.accent)
                            .disabled(isWriting)
                    } else {
                        Spacer(minLength: 0)
                    }

                    Button(allSelected ? "全不选" : "全选") {
                        let nextValue = !allSelected
                        for idx in draftEntries.indices {
                            draftEntries[idx].isSelected = nextValue
                        }
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(appearance.accent)
                    .buttonStyle(.plain)
                    .disabled(isWriting)
                }
            }

            if draftEntries.isEmpty {
                Text("模型未从当前片段提炼出可写入的世界书条目，可调整勾选片段后重试。")
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach($draftEntries) { $entry in
                        StoryDistillEntryCard(
                            entry: $entry,
                            appearance: appearance,
                            isWriting: isWriting
                        )
                    }
                }

                Button(action: onWrite) {
                    HStack(spacing: 6) {
                        if isWriting {
                            ProgressView()
                                .tint(primaryButtonForeground)
                                .scaleEffect(0.8)
                            Text("正在写入世界书…")
                        } else {
                            Image(systemName: "square.and.arrow.down")
                                .accessibilityHidden(true)
                            Text("写入世界书")
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 42)
                }
                .buttonStyle(AppControlButtonStyle(
                    foreground: primaryButtonForeground,
                    surface: appearance.accent,
                    cornerRadius: 12
                ))
                .disabled(isDisabled)
                .accessibilityIdentifier("story.worldbook.distill.write")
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
    }
}

@MainActor
private struct StoryDistillEntryCard: View {
    @Binding var entry: DistillDraftEntry
    let appearance: LibraryAppearance
    let isWriting: Bool
    @State private var showingEntry = false

    private var displayTitle: String {
        if let name = entry.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        if !entry.keywords.isEmpty {
            return entry.keywords.prefix(3).joined(separator: " / ")
        }
        return "提炼设定条目"
    }

    private var trimmedGroupName: String? {
        guard let raw = entry.groupName?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                entry.isSelected.toggle()
            } label: {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: entry.isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.subheadline)
                        .foregroundStyle(entry.isSelected ? appearance.accent : appearance.secondary.opacity(0.6))
                        .padding(.top, 1)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: StoryLongTextDisclosure.excerpt(displayTitle))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(entry.isSelected ? appearance.foreground : appearance.secondary)
                            .multilineTextAlignment(.leading)
                            .lineLimit(2)

                        metaBadges

                        if !entry.keywords.isEmpty {
                            Text("关键词：\(StoryLongTextDisclosure.excerpt(entry.keywords.joined(separator: " · ")))")
                                .font(.caption2)
                                .foregroundStyle(appearance.secondary)
                                .multilineTextAlignment(.leading)
                                .lineLimit(3)
                        }

                        Text(verbatim: StoryLongTextDisclosure.excerpt(entry.content))
                            .font(.caption)
                            .foregroundStyle(entry.isSelected ? appearance.foreground.opacity(0.92) : appearance.secondary)
                            .multilineTextAlignment(.leading)
                            .lineLimit(4)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isWriting)

            Button { showingEntry = true } label: {
                Label("查看条目全文", systemImage: "doc.text.magnifyingglass")
                    .font(.caption.weight(.semibold))
                    .frame(minHeight: 44)
            }
            .buttonStyle(.borderless)
            .sheet(isPresented: $showingEntry) {
                let terms = entry.keywords.joined(separator: " · ")
                let fields = [entry.name ?? "", terms.isEmpty ? "" : "关键词：\(terms)", entry.content]
                StoryLongTextSheet(title: "提炼条目", text: fields.filter { !$0.isEmpty }.joined(separator: "\n\n"))
            }

            Rectangle()
                .fill(appearance.edge.opacity(0.4))
                .frame(height: 0.6)
                .accessibilityHidden(true)

            Toggle(isOn: $entry.spoilerGuard) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("防穿帮保密红线")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(entry.spoilerGuard ? appearance.sealAccent : appearance.foreground)
                    Text("仅用于内部规避设定冲突，禁止直接向角色剧透")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                }
            }
            .tint(appearance.sealAccent)
            .disabled(isWriting || !entry.isSelected)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(cardBorderColor, lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .opacity(entry.isSelected ? 1.0 : 0.72)
    }

    private var cardBackground: Color {
        entry.isSelected ? appearance.subtleSurface : appearance.subtleSurface.opacity(0.45)
    }

    private var cardBorderColor: Color {
        if !entry.isSelected {
            return appearance.edge.opacity(0.45)
        }
        return entry.spoilerGuard ? appearance.sealAccent.opacity(0.35) : appearance.accent.opacity(0.3)
    }

    private var metaBadges: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                groupBadge
                constantBadge
                spoilerGuardBadge
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    groupBadge
                    constantBadge
                }
                spoilerGuardBadge
            }
        }
    }

    @ViewBuilder
    private var groupBadge: some View {
        if let group = trimmedGroupName {
            Text(group)
                .font(.caption2.weight(.medium))
                .foregroundStyle(appearance.secondary)
                .lineLimit(1)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(appearance.surface, in: Capsule())
        }
    }

    @ViewBuilder
    private var constantBadge: some View {
        if entry.constant {
            Text("常驻")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(appearance.accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(appearance.accentSoft, in: Capsule())
        }
    }

    @ViewBuilder
    private var spoilerGuardBadge: some View {
        if entry.spoilerGuard {
            HStack(spacing: 3) {
                Image(systemName: "eye.slash")
                    .font(.system(size: 9, weight: .semibold))
                    .accessibilityHidden(true)
                Text("防穿帮保密")
                    .font(.caption2.weight(.semibold))
            }
            .foregroundStyle(appearance.sealAccent)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(appearance.sealSoft, in: Capsule())
        }
    }
}
