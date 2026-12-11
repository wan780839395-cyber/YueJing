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
    @State private var entries: [StoryWorldBookRecord] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var scopeFilter: ScopeFilter = .all
    @State private var searchText = ""
    @State private var editingEntry: StoryWorldBookRecord?
    @State private var isPresentingNewEntry = false
    @State private var isPresentingDistillSheet = false
    @State private var pendingDeleteEntry: StoryWorldBookRecord?

    enum ScopeFilter: String, CaseIterable, Identifiable {
        case all = "全部"
        case global = "全局"
        case session = "本局"

        var id: String { rawValue }
    }

    private var filteredEntries: [StoryWorldBookRecord] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return entries.filter { entry in
            switch scopeFilter {
            case .all:
                break
            case .global:
                guard entry.sessionID == nil else { return false }
            case .session:
                guard entry.sessionID != nil else { return false }
            }
            guard !query.isEmpty else { return true }
            let inKeywords = entry.keywords.contains { $0.lowercased().contains(query) }
            let inContent = entry.content.lowercased().contains(query)
            return inKeywords || inContent
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    summaryHeaderCard

                    if sessionID != nil {
                        scopePickerBar
                    }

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
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                        .accessibilityIdentifier("story.worldBook.close")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        isPresentingNewEntry = true
                    } label: {
                        Label("新增条目", systemImage: "plus")
                    }
                    .accessibilityIdentifier("story.worldBook.add")
                }
            }
            .task {
                await loadEntries()
            }
            .sheet(isPresented: $isPresentingNewEntry) {
                StoryWorldBookEntryEditorSheet(
                    appearance: appearance,
                    existing: nil,
                    defaultSessionID: sessionID,
                    onSave: { record in
                        await saveEntry(record)
                    }
                )
            }
            .sheet(item: $editingEntry) { entry in
                StoryWorldBookEntryEditorSheet(
                    appearance: appearance,
                    existing: entry,
                    defaultSessionID: sessionID,
                    onSave: { record in
                        await saveEntry(record)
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
            .confirmationDialog(
                "确认删除这条世界书设定？",
                isPresented: Binding(
                    get: { pendingDeleteEntry != nil },
                    set: { if !$0 { pendingDeleteEntry = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("删除条目", role: .destructive) {
                    if let target = pendingDeleteEntry {
                        pendingDeleteEntry = nil
                        deleteEntry(target)
                    }
                }
                Button("取消", role: .cancel) {
                    pendingDeleteEntry = nil
                }
            } message: {
                Text("删除后将不再参与后续回合的关键词触发与上下文注入。")
            }
        }
    }

    @ViewBuilder
    private var entriesContent: some View {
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
        } else if filteredEntries.isEmpty {
            emptyStateCard
        } else {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(filteredEntries) { entry in
                    StoryWorldBookEntryRow(
                        entry: entry,
                        appearance: appearance,
                        onToggleEnabled: { newValue in
                            toggleEntry(entry, enabled: newValue)
                        },
                        onEdit: {
                            editingEntry = entry
                        },
                        onDelete: {
                            pendingDeleteEntry = entry
                        }
                    )
                }
            }
        }
    }

    private var summaryHeaderCard: some View {
        let enabledCount = entries.filter(\.enabled).count
        let globalCount = entries.filter { $0.sessionID == nil }.count
        let localCount = entries.count - globalCount
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "book.closed.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                        .accessibilityHidden(true)
                    Text(sessionTitle.map { "当前剧场：\($0)" } ?? "全局世界书")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("已启用 \(enabledCount)/\(entries.count)")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(appearance.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(appearance.accentSoft, in: Capsule())
                }
                Text("全局 \(globalCount) 条\(sessionID != nil ? " · 本局 \(localCount) 条" : "")。命中关键词或设为常驻的启用条目会自动注入本局上下文。")
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Rectangle()
                .fill(appearance.edge.opacity(0.45))
                .frame(height: 0.6)
                .accessibilityHidden(true)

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
                        Text("按关键词检索原著原文并整理为结构化条目")
                            .font(.caption2)
                            .foregroundStyle(appearance.secondary)
                            .lineLimit(1)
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
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.65), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    private var scopePickerBar: some View {
        Picker("范围筛选", selection: $scopeFilter) {
            ForEach(ScopeFilter.allCases) { scope in
                Text(scope.rawValue).tag(scope)
            }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("story.worldBook.scopePicker")
    }

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.caption)
                .foregroundStyle(appearance.secondary)
                .accessibilityHidden(true)
            TextField("搜索关键词、设定内容或分组名", text: $searchText)
                .font(.subheadline)
                .foregroundStyle(appearance.foreground)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityLabel("搜索关键词或设定正文")
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(appearance.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清空搜索")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.6), lineWidth: 0.75)
                .allowsHitTesting(false)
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
            Text("点按「从原著提炼」或右上角「+」即可新建设定条目，也可在酒馆工坊导入角色卡附带的世界书。")
                .font(.caption)
                .foregroundStyle(appearance.secondary)
                .multilineTextAlignment(.center)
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
            entries = try await service.storyWorldBookEntries(sessionID: sessionID)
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
                try await service.saveStoryWorldBookEntry(updated)
                errorMessage = nil
                onDidMutate?()
            } catch {
                errorMessage = "更新开关失败：\(error.localizedDescription)"
                await loadEntries()
            }
        }
    }

    private func saveEntry(_ record: StoryWorldBookRecord) async {
        guard let service else { return }
        do {
            try await service.saveStoryWorldBookEntry(record)
            entries = try await service.storyWorldBookEntries(sessionID: sessionID)
            errorMessage = nil
            onDidMutate?()
        } catch {
            errorMessage = "保存条目失败：\(error.localizedDescription)"
        }
    }

    private func deleteEntry(_ entry: StoryWorldBookRecord) {
        guard let service else { return }
        Task {
            do {
                try await service.deleteStoryWorldBookEntry(id: entry.id)
                entries.removeAll { $0.id == entry.id }
                errorMessage = nil
                onDidMutate?()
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
    let appearance: LibraryAppearance
    let onToggleEnabled: (Bool) -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    private var titleSummary: String {
        if !entry.keywords.isEmpty {
            return entry.keywords.prefix(3).joined(separator: " / ")
        }
        let firstLine = entry.content
            .components(separatedBy: .newlines)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return firstLine.isEmpty ? "未命名条目" : String(firstLine.prefix(24))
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
                VStack(alignment: .leading, spacing: 6) {
                    Text(titleSummary)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(entry.enabled ? appearance.foreground : appearance.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    badgesRow

                    Text(entry.content)
                        .font(.caption)
                        .foregroundStyle(appearance.secondary)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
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

            HStack(spacing: 12) {
                Text("优先级 \(entry.priority) · 扫描 \(entry.scanDepth) 轮")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(appearance.secondary.opacity(0.85))
                Spacer(minLength: 4)
                Button("编辑", action: onEdit)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(appearance.accent)
                    .buttonStyle(.plain)
                Button("删除", role: .destructive, action: onDelete)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(appearance.sealAccent)
                    .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    entry.enabled ? appearance.edge.opacity(0.75) : appearance.edge.opacity(0.35),
                    lineWidth: 0.75
                )
                .allowsHitTesting(false)
        }
        .opacity(entry.enabled ? 1.0 : 0.72)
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
    let onSave: (StoryWorldBookRecord) async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var keywordsText: String
    @State private var contentText: String
    @State private var isConstant: Bool
    @State private var spoilerGuard: Bool
    @State private var isEnabled: Bool
    @State private var priority: Int
    @State private var scanDepth: Int
    @State private var bindToSession: Bool
    @State private var isSaving = false

    init(
        appearance: LibraryAppearance,
        existing: StoryWorldBookRecord?,
        defaultSessionID: UUID?,
        onSave: @escaping (StoryWorldBookRecord) async -> Void
    ) {
        self.appearance = appearance
        self.existing = existing
        self.defaultSessionID = defaultSessionID
        self.onSave = onSave
        _keywordsText = State(initialValue: existing?.keywords.joined(separator: ", ") ?? "")
        _contentText = State(initialValue: existing?.content ?? "")
        _isConstant = State(initialValue: existing?.constant ?? false)
        _spoilerGuard = State(initialValue: existing?.spoilerGuard ?? false)
        _isEnabled = State(initialValue: existing?.enabled ?? true)
        _priority = State(initialValue: existing?.priority ?? 0)
        _scanDepth = State(initialValue: existing?.scanDepth ?? 4)
        _bindToSession = State(initialValue: existing != nil ? (existing?.sessionID != nil) : (defaultSessionID != nil))
    }

    private var canSave: Bool {
        !contentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSaving
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("例如：青云宗, 灵石, 师尊", text: $keywordsText)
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
                    if defaultSessionID != nil && existing == nil {
                        Toggle("仅作用于当前剧场", isOn: $bindToSession)
                            .tint(appearance.accent)
                    }
                    Stepper("优先级：\(priority)", value: $priority, in: -100...999)
                    Stepper("扫描轮数：\(scanDepth)", value: $scanDepth, in: 1...30)
                } header: {
                    Text("注入参数").foregroundStyle(appearance.secondary)
                }
                .listRowBackground(appearance.surface)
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
                        commitSave()
                    }
                    .foregroundStyle(appearance.accent)
                    .disabled(!canSave)
                }
            }
        }
    }

    private func commitSave() {
        let parsedKeywords = keywordsText
            .replacingOccurrences(of: "，", with: ",")
            .replacingOccurrences(of: "、", with: ",")
            .components(separatedBy: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let trimmedContent = contentText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedContent.isEmpty else { return }

        let targetSessionUUID: UUID?
        if let existing {
            targetSessionUUID = existing.sessionID.flatMap(UUID.init(uuidString:))
        } else {
            targetSessionUUID = bindToSession ? defaultSessionID : nil
        }

        let record = StoryWorldBookRecord(
            id: existing?.id ?? UUID().uuidString,
            sessionID: targetSessionUUID,
            keywords: parsedKeywords,
            content: trimmedContent,
            constant: isConstant,
            priority: priority,
            scanDepth: scanDepth,
            position: existing?.position ?? .beforeHistory,
            enabled: isEnabled,
            groupName: existing?.groupName,
            spoilerGuard: spoilerGuard
        )
        isSaving = true
        Task {
            await onSave(record)
            isSaving = false
            dismiss()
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
                        selectedSnippetCount: selectedSnippetTexts.count,
                        isDistilling: isDistilling,
                        isDisabled: resolvedModel.configuration == nil
                            || selectedBook == nil
                            || selectedSnippetTexts.isEmpty
                            || isBusy,
                        onDistill: { startDistillEntries() },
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
        if let summary = try? StoryModelVault.loadSummaryConfiguration() {
            resolvedModel = .summary(summary)
        } else if let main = try? StoryModelVault.load() {
            resolvedModel = .main(main)
        } else {
            resolvedModel = .unconfigured
        }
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
                let entries = try await StoryBookWorldBookDistiller.distill(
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
                        Image(systemName: "text.magnifyingglass")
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
    @State private var isExpanded = false

    private var isLongText: Bool {
        item.text.count > 120
    }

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

                        Text(item.text)
                            .font(.caption)
                            .foregroundStyle(item.isSelected ? appearance.foreground.opacity(0.9) : appearance.secondary)
                            .lineLimit(isExpanded ? nil : 4)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isBusy)
            .accessibilityLabel("\(item.isSelected ? "已勾选" : "未勾选") 片段 \(item.index + 1)")

            if isLongText {
                HStack {
                    Spacer(minLength: 0)
                    Button(isExpanded ? "收起片段" : "展开全文") {
                        isExpanded.toggle()
                    }
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(appearance.accent)
                    .buttonStyle(.plain)
                }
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
    let selectedSnippetCount: Int
    let isDistilling: Bool
    let isDisabled: Bool
    let onDistill: () -> Void
    let onCancelActive: () -> Void

    private var primaryButtonForeground: Color {
        appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            StoryDistillStepHeader(
                stepCode: "02",
                title: "模型提炼世界书",
                trailingText: selectedSnippetCount > 0 ? "已选 \(selectedSnippetCount) 段原文" : nil,
                appearance: appearance
            )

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
                    Text("未单独配置摘要模型，将使用主对话模型进行提炼")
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
                        Text("提炼为世界书条目")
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
            }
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
                        Text(displayTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(entry.isSelected ? appearance.foreground : appearance.secondary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)

                        metaBadges

                        if !entry.keywords.isEmpty {
                            Text("关键词：\(entry.keywords.joined(separator: " · "))")
                                .font(.caption2)
                                .foregroundStyle(appearance.secondary)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Text(entry.content)
                            .font(.caption)
                            .foregroundStyle(entry.isSelected ? appearance.foreground.opacity(0.92) : appearance.secondary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isWriting)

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
