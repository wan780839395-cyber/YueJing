import Foundation
import ReaderDomain
import SwiftUI

private struct StoryInitialRegexChoice: View {
    static let key = "story.preset.allowNewRegex"
    @AppStorage(Self.key) private var allowNewRegex = true

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("导入或首次选用时允许预设正则", isOn: $allowNewRegex)
                .font(.subheadline.weight(.medium))
                .frame(minHeight: 44)
                .accessibilityIdentifier("story.preset.regex.initial")
            Text("正则可调整显示和发给模型的文字。只对尚未决定的版本生效，保留已有授权、拒绝和每条规则的开关。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Native iOS 16.6 SwiftUI workshop for importing, inspecting, and optionally selecting
/// SillyTavern Chat Completion JSON narrative presets inside AI Story.
/// Never parses files locally or logs file contents; delegates security-scoped reading to `LibraryService`.
@MainActor
struct StoryPresetWorkshopView: View {
    enum Mode {
        case manage
        case pick(selectedID: String?, onSelect: (StoryPresetSummary?) -> Void)
    }

    @ObservedObject var model: LibraryViewModel
    let appearance: LibraryAppearance
    let mode: Mode

    @AppStorage("story.globalPresetID") private var globalPresetID = ""
    @AppStorage("story.globalPresetDisabled") private var globalPresetDisabled = false
    @AppStorage(StoryInitialRegexChoice.key) private var allowNewRegex = true
    @State private var choosing: StoryPresetSummary?
    @State private var presetSearch = ""
    @FocusState private var searchingPresets: Bool
    @State private var presets: [StoryPresetSummary] = []
    @State private var isLoading = false
    @State private var loadErrorMessage: String?
    @StateObject private var pickerHandoff = StoryDocumentPickerHandoff()
    @State private var isImporting = false
    @State private var importFeedback: (isError: Bool, message: String)?
    @State private var inspectingVersion: StoryPresetVersion?
    @State private var isLoadingDetail = false
    @State private var pendingDeletePreset: StoryPresetSummary?
    @State private var deletingPresetID: String?

    @State private var isViewActive = false
    @State private var loadGeneration = UUID()
    @State private var importRequestID: UUID?
    @State private var detailRequestID: UUID?
    @State private var deleteRequestID: UUID?
    @State private var loadTask: Task<Void, Never>?
    @State private var importTask: Task<Void, Never>?
    @State private var detailTask: Task<Void, Never>?
    @State private var deleteTask: Task<Void, Never>?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var primaryButtonForeground: Color {
        appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white
    }

    private var selectedPresetID: String? {
        if case .pick(let selectedID, _) = mode {
            return selectedID
        }
        return StoryPresetSelection.active(sessionPresetID: nil, globalID: globalPresetID, disabled: globalPresetDisabled)
    }

    private var canImportPreset: Bool {
        model.service != nil && !isImporting && !isLoadingDetail && deletingPresetID == nil && !pickerHandoff.isPresenting
    }

    var body: some View {
        NavigationStack {
            Group {
                if let version = inspectingVersion {
                    StoryPresetDetailView(
                        version: version,
                        appearance: appearance,
                        isLockedBanner: false,
                        service: model.service,
                        pickAction: pickActionFor(version.summary),
                        isGlobalDefault: !globalPresetDisabled && globalPresetID == version.summary.id,
                        managingGlobal: isManaging,
                        onBackToList: {
                            withMotion { inspectingVersion = nil }
                        },
                        onUpdateVersion: { updated in
                            applyUpdatedVersion(updated)
                        },
                        onDeletePreset: {
                            pendingDeletePreset = version.summary
                        },
                        isDeletingPreset: deletingPresetID == version.summary.id,
                        deleteErrorMessage: (importFeedback?.isError == true) ? importFeedback?.message : nil,
                        onDismissDeleteError: {
                            importFeedback = nil
                        }
                    )
                    .yueRevealTransition()
                } else {
                    presetListContent
                        .yueRevealTransition()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(appearance.page.ignoresSafeArea())
            .foregroundStyle(appearance.foreground)
            .tint(appearance.accent)
            .storyKeyboardDismissible()
            .navigationTitle(inspectingVersion == nil ? "叙事预设" : "预设详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(appearance.page, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    if inspectingVersion != nil {
                        Button {
                            withMotion { inspectingVersion = nil }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "chevron.left")
                                    .font(.subheadline.weight(.semibold))
                                    .accessibilityHidden(true)
                                Text("列表")
                                    .font(AppVisualStyle.actionFont)
                            }
                            .foregroundStyle(appearance.accent)
                            .padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("story.preset.detail.back")
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") {
                        dismiss()
                    }
                    .font(AppVisualStyle.actionFont)
                    .foregroundStyle(appearance.accent)
                    .accessibilityIdentifier("story.preset.close")
                }
            }
        }
        .disabled(choosing != nil)
        .overlay { if choosing != nil { ProgressView("正在选用预设…").padding().yuePaper(appearance) } }
        .task(id: choosing?.id) {
            if let choosing { await finishSelection(choosing) }
        }
        .sheet(item: $pickerHandoff.pickerAttempt, onDismiss: {
            pickerHandoff.handleSheetDismissed()
        }) { attempt in
            StoryDocumentFilePicker(
                attempt: attempt,
                coordinator: pickerHandoff.coordinator(for: attempt)
            )
        }
        .confirmationDialog(
            "删除叙事预设？",
            isPresented: Binding(
                get: { pendingDeletePreset != nil },
                set: { presented in
                    if !presented { pendingDeletePreset = nil }
                }
            ),
            titleVisibility: .visible,
            presenting: pendingDeletePreset
        ) { target in
            Button("删除预设", role: .destructive) {
                confirmDeletePreset(target)
            }
            .accessibilityIdentifier("story.preset.delete.confirm")
            Button("取消", role: .cancel) {
                pendingDeletePreset = nil
            }
            .accessibilityIdentifier("story.preset.delete.cancel")
        } message: { target in
            Text("将删除「\(target.name)」（指纹 \(Self.shortHash(target.id))）。删除后不会影响已创建故事的历史记录。")
        }
        .onAppear {
            isViewActive = true
            triggerLoadPresets()
        }
        .onDisappear {
            guard !pickerHandoff.isPresenting else { return }
            isViewActive = false
            choosing = nil
            cancelAllTasks()
            pickerHandoff.reset()
        }
        .storySheetChrome(appearance)
        .accessibilityIdentifier("story.preset.workshop")
    }

    // MARK: - List Content

    private var presetListContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                StoryInitialRegexChoice()
                    .disabled(isImporting)
                importActionCard
                Label("导入和编辑会保留当前选择。设为全局后，所有使用全局预设的对话都会按现有权限加载该预设的任务和脚本。",
                      systemImage: "globe")
                    .font(.footnote)
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                if let importFeedback {
                    feedbackBanner(isError: importFeedback.isError, message: importFeedback.message)
                }

                if case .pick(_, let onSelect) = mode {
                    skipPresetRow(onSelect: onSelect)
                }

                if model.service == nil {
                    statusCard(title: "本地存储尚未就绪", detail: "请等待书架服务初始化完成后再导入或查看叙事预设。")
                } else if isLoading && presets.isEmpty {
                    loadingRow(text: "正在读取本地预设版本…")
                        .accessibilityIdentifier("story.preset.loading")
                } else if let loadErrorMessage {
                    errorCard(message: loadErrorMessage)
                } else if presets.isEmpty {
                    emptyStateCard
                } else {
                    presetListSection
                }
            }
            .padding(.horizontal, LibraryAppearance.horizontalInset)
            .padding(.top, 12)
            .padding(.bottom, 28)
        }
    }

    private var importActionCard: some View {
        Button {
            importFeedback = nil
            pickerHandoff.present(kind: .presetJSON, allowedExtensions: ["json"]) { _, outcome in
                handlePresetPickerOutcome(outcome)
            }
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(primaryButtonForeground.opacity(0.16))
                        .frame(width: 36, height: 36)
                    if isImporting {
                        ProgressView()
                            .tint(primaryButtonForeground)
                    } else {
                        Image(systemName: "doc.badge.plus")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(primaryButtonForeground)
                            .accessibilityHidden(true)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(isImporting ? "正在导入并校验…" : "导入预设 JSON")
                        .font(.subheadline.weight(.semibold))
                    Text("从「文件」选择酒馆聊天补全预设")
                        .font(.caption)
                        .opacity(0.85)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .opacity(0.8)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
        }
        .buttonStyle(AppControlButtonStyle(
            foreground: primaryButtonForeground,
            surface: appearance.accent,
            cornerRadius: 14
        ))
        .disabled(!canImportPreset)
        .accessibilityLabel("从系统文件导入叙事预设 JSON")
        .accessibilityIdentifier("story.preset.import")
    }

    private func skipPresetRow(onSelect: @escaping (StoryPresetSummary?) -> Void) -> some View {
        let isSkipped = selectedPresetID == nil
        return Button {
            onSelect(nil)
            dismiss()
        } label: {
            HStack(spacing: 10) {
                Image(systemName: isSkipped ? "checkmark.circle.fill" : "circle")
                    .font(.subheadline)
                    .foregroundStyle(isSkipped ? appearance.accent : appearance.secondary.opacity(0.5))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("不使用预设")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                    Text("关闭全局预设，下一轮不再使用预设")
                        .font(.caption)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: LibraryAppearance.minimumControlHeight, alignment: .leading)
            .yuePaper(appearance, selected: isSkipped, radius: 16)
        }
        .buttonStyle(YuePressStyle())
        .accessibilityIdentifier("story.preset.skip")
    }

    private var emptyStateCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("暂无叙事预设")
                .font(.headline)
                .foregroundStyle(appearance.foreground)
            Text("点击上方按钮导入 SillyTavern JSON 预设，导入后可查看结构并绑定开局。")
                .font(.subheadline)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay { cardBorder(appearance.edge.opacity(0.8)) }
        .accessibilityIdentifier("story.preset.empty")
    }

    private var presetListSection: some View {
        let query = presetSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = query.isEmpty ? presets : presets.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.id.localizedCaseInsensitiveContains(query)
        }
        return VStack(alignment: .leading, spacing: 12) {
            YueSectionTitle(title: "已导入版本 · \(presets.count)", appearance: appearance)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(appearance.secondary).accessibilityHidden(true)
                TextField("搜索名称或版本指纹", text: $presetSearch)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($searchingPresets)
                    .accessibilityIdentifier("story.preset.search")
                if !presetSearch.isEmpty {
                    Button { presetSearch = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(appearance.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(YuePressStyle())
                    .accessibilityLabel("清空搜索")
                    .yueRevealTransition()
                }
            }
            .font(.subheadline)
            .padding(.horizontal, 12)
            .frame(minHeight: 48)
            .yuePaper(appearance, selected: searchingPresets, radius: 14)
            .yueMotion(value: presetSearch.isEmpty)

            if isLoadingDetail {
                loadingRow(text: "正在读取预设结构详情…")
            }

            if matches.isEmpty {
                Text("没有匹配的预设，可清空搜索查看全部版本。")
                    .font(.footnote)
                    .foregroundStyle(appearance.secondary)
            }
            LazyVStack(spacing: 12) {
                ForEach(matches) { summary in
                    presetSummaryRow(summary)
                }
            }
            .accessibilityIdentifier("story.preset.list")
        }
    }

    private func presetSummaryRow(_ summary: StoryPresetSummary) -> some View {
        let isSelected = selectedPresetID == summary.id
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                YueSeal(systemImage: isSelected ? "checkmark" : "slider.horizontal.3",
                        appearance: appearance, selected: isSelected)
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: StoryLongTextDisclosure.excerpt(summary.name))
                        .font(.headline)
                        .foregroundStyle(appearance.foreground)
                        .lineLimit(3)
                    StoryFittingRow {
                        presetStatusBadge(canSelect: summary.canSelect)
                        Text("指纹 \(Self.shortHash(summary.id))")
                            .font(.caption.monospaced())
                            .foregroundStyle(appearance.secondary)
                    }
                }
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    inspectButton(summary)
                    if case .pick = mode {
                        choosePresetButton(summary, isSelected: isSelected)
                    } else if summary.canSelect {
                        toggleGlobalPresetButton(summary, isSelected: isSelected)
                    }
                    deletePresetRowButton(summary)
                }
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        inspectButton(summary)
                        if case .pick = mode {
                            choosePresetButton(summary, isSelected: isSelected)
                        } else if summary.canSelect {
                            toggleGlobalPresetButton(summary, isSelected: isSelected)
                        }
                    }
                    deletePresetRowButton(summary, fullWidth: true)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .yuePaper(appearance, selected: isSelected)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("story.preset.row.\(Self.shortHash(summary.id))")
    }

    private func toggleGlobalPresetButton(_ summary: StoryPresetSummary, isSelected: Bool) -> some View {
        Button {
            choose(summary)
        } label: {
            Label(isSelected ? "取消全局" : "设为全局", systemImage: isSelected ? "checkmark.circle.fill" : "globe")
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(AppControlButtonStyle(
            foreground: isSelected ? primaryButtonForeground : appearance.accent,
            surface: isSelected ? appearance.accent : appearance.accentSoft,
            border: isSelected ? .clear : appearance.accent.opacity(0.28),
            cornerRadius: 11
        ))
        .disabled(deletingPresetID != nil)
        .accessibilityIdentifier("story.preset.enable.\(Self.shortHash(summary.id))")
    }

    private func inspectButton(_ summary: StoryPresetSummary) -> some View {
        let isPickMode: Bool
        if case .pick = mode {
            isPickMode = true
        } else {
            isPickMode = false
        }
        return Button {
            triggerLoadDetail(id: summary.id)
        } label: {
            Label("查看结构与授权", systemImage: "list.bullet.rectangle")
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(AppControlButtonStyle(
            foreground: isPickMode ? appearance.foreground : appearance.accent,
            surface: isPickMode ? appearance.subtleSurface.opacity(0.7) : appearance.accentSoft,
            border: isPickMode ? appearance.edge.opacity(0.8) : appearance.accent.opacity(0.28),
            cornerRadius: 10
        ))
        .disabled(isLoadingDetail || deletingPresetID != nil)
        .accessibilityIdentifier("story.preset.inspect.\(Self.shortHash(summary.id))")
    }

    private func choosePresetButton(
        _ summary: StoryPresetSummary,
        isSelected: Bool
    ) -> some View {
        Button {
            choose(summary)
        } label: {
            Text(summary.canSelect ? (isSelected ? "已选用" : "设为全局") : "不可选")
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(AppControlButtonStyle(
            foreground: summary.canSelect ? primaryButtonForeground : appearance.secondary,
            surface: summary.canSelect ? appearance.accent : appearance.subtleSurface,
            cornerRadius: 10
        ))
        .disabled(!summary.canSelect || deletingPresetID != nil)
        .accessibilityIdentifier("story.preset.select.\(Self.shortHash(summary.id))")
    }

    private func deletePresetRowButton(_ summary: StoryPresetSummary, fullWidth: Bool = false) -> some View {
        let isRowDeleting = deletingPresetID == summary.id
        return Button {
            pendingDeletePreset = summary
        } label: {
            HStack(spacing: 4) {
                if isRowDeleting {
                    ProgressView()
                        .tint(appearance.sealAccent)
                        .scaleEffect(0.75)
                } else {
                    Image(systemName: "trash")
                        .font(.caption.weight(.semibold))
                        .accessibilityHidden(true)
                }
                if fullWidth {
                    Text(isRowDeleting ? "正在删除…" : "删除预设")
                        .font(.caption.weight(.semibold))
                }
            }
            .frame(minWidth: fullWidth ? nil : 44, maxWidth: fullWidth ? .infinity : nil, minHeight: 44)
        }
        .buttonStyle(AppControlButtonStyle(
            foreground: appearance.sealAccent,
            surface: appearance.sealSoft.opacity(0.72),
            border: appearance.sealAccent.opacity(0.28),
            cornerRadius: 10
        ))
        .disabled(model.service == nil || deletingPresetID != nil || isLoadingDetail)
        .accessibilityLabel("删除预设 \(summary.name)")
        .accessibilityIdentifier("story.preset.delete.\(Self.shortHash(summary.id))")
    }
    private func presetStatusBadge(canSelect: Bool) -> some View {
        Text(canSelect ? "可用" : "含问题")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(canSelect ? appearance.accent : appearance.sealAccent)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(canSelect ? appearance.accentSoft : appearance.sealSoft, in: Capsule())
    }

    private func feedbackBanner(isError: Bool, message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(.subheadline)
                .foregroundStyle(isError ? appearance.sealAccent : appearance.accent)
                .accessibilityHidden(true)
            Text(message)
                .font(.footnote)
                .foregroundStyle(appearance.foreground)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isError ? appearance.sealSoft : appearance.accentSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityIdentifier("story.preset.feedback")
    }

    private func errorCard(message: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("未能读取本地预设列表")
                .font(.subheadline.weight(.semibold))
            Text(message)
                .font(.footnote)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                triggerLoadPresets()
            } label: {
                Label("重新读取", systemImage: "arrow.clockwise")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 14)
                    .frame(minHeight: 38)
            }
            .buttonStyle(AppControlButtonStyle(
                foreground: appearance.accent,
                surface: appearance.accentSoft,
                border: appearance.accent.opacity(0.28),
                cornerRadius: 12
            ))
            .accessibilityIdentifier("story.preset.retry")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay { cardBorder(appearance.sealAccent.opacity(0.45)) }
        .accessibilityIdentifier("story.preset.error")
    }

    private func statusCard(title: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            Text(detail).font(.subheadline).foregroundStyle(appearance.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func loadingRow(text: String) -> some View {
        HStack(spacing: 10) {
            ProgressView().tint(appearance.accent)
            Text(text).font(.subheadline).foregroundStyle(appearance.secondary)
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func cardBorder(_ color: Color) -> some View {
        RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
            .strokeBorder(color, lineWidth: 0.75)
            .allowsHitTesting(false)
    }

    private var isManaging: Bool {
        if case .manage = mode { return true }
        return false
    }

    private func setGlobalPreset(_ summary: StoryPresetSummary?) {
        globalPresetID = summary?.id ?? ""
        globalPresetDisabled = summary == nil
        NotificationCenter.default.post(name: .storyTavernSettingsDidChange, object: nil)
        StoryHaptics.selection()
    }

    private func pickActionFor(_ summary: StoryPresetSummary) -> (() -> Void)? {
        guard summary.canSelect else { return nil }
        return { choose(summary) }
    }

    private func choose(_ summary: StoryPresetSummary) {
        if isManaging && selectedPresetID == summary.id {
            setGlobalPreset(nil)
        } else {
            choosing = summary
        }
    }

    private func finishSelection(_ summary: StoryPresetSummary) async {
        defer { if !Task.isCancelled { choosing = nil } }
        do {
            guard let service = model.service else { throw StoryPresetStorageError.unavailable }
            let version = try await service.storyPresetForPlayerSelection(id: summary.id, allowNewRegex: allowNewRegex)
            guard !Task.isCancelled, isViewActive else { return }
            if inspectingVersion?.summary.id == summary.id { inspectingVersion = version }
            switch mode {
            case .pick(_, let onSelect):
                onSelect(version.summary)
                dismiss()
            case .manage:
                setGlobalPreset(version.summary)
            }
        } catch {
            guard !Task.isCancelled, isViewActive else { return }
            importFeedback = (true, "未切换预设。\(error.localizedDescription)")
        }
    }

    private func withMotion(_ body: () -> Void) {
        if reduceMotion {
            body()
        } else {
            withAnimation(.easeInOut(duration: 0.22), body)
        }
    }

    static func shortHash(_ id: String) -> String {
        String(id.prefix(12))
    }

    // MARK: - Async Store / Service Integration

    private func cancelAllTasks() {
        loadGeneration = UUID()
        importRequestID = nil
        detailRequestID = nil
        deleteRequestID = nil
        loadTask?.cancel()
        loadTask = nil
        importTask?.cancel()
        importTask = nil
        detailTask?.cancel()
        detailTask = nil
        deleteTask?.cancel()
        deleteTask = nil
        isLoading = false
        isImporting = false
        isLoadingDetail = false
        deletingPresetID = nil
        pendingDeletePreset = nil
    }
    private func triggerLoadPresets() {
        guard isViewActive, let store = model.service?.store else { return }
        let generation = UUID()
        loadGeneration = generation
        loadTask?.cancel()
        isLoading = true
        loadErrorMessage = nil

        loadTask = Task { @MainActor in
            defer {
                if loadGeneration == generation {
                    isLoading = false
                    loadTask = nil
                }
            }
            do {
                let loaded = try await store.storyPresets()
                guard !Task.isCancelled, loadGeneration == generation, isViewActive else { return }
                presets = loaded
            } catch {
                guard !Task.isCancelled, loadGeneration == generation, isViewActive else { return }
                loadErrorMessage = error.localizedDescription
            }
        }
    }

    private func handlePresetPickerOutcome(_ outcome: StoryDocumentFilePicker.Outcome) {
        isViewActive = true
        switch outcome {
        case .selected(let url):
            triggerImportPreset(from: url)
        case .unsupported:
            importFeedback = (true, "请选择 .json 格式的叙事预设文件。")
        case .unavailable:
            importFeedback = (true, "未能取得可读取的预设文件，请先在“文件”中下载到本地后重试。")
        case .cancelled:
            break
        }
    }

    private func triggerImportPreset(from url: URL) {
        guard isViewActive, !isImporting, let service = model.service else { return }
        let reqID = UUID()
        importRequestID = reqID
        isImporting = true
        importFeedback = nil
        importTask?.cancel()

        importTask = Task { @MainActor in
            defer {
                if importRequestID == reqID {
                    isImporting = false
                    importRequestID = nil
                    importTask = nil
                }
            }
            do {
                let version = try await service.importStoryPreset(from: url, allowNewRegex: allowNewRegex)
                guard !Task.isCancelled, importRequestID == reqID, isViewActive else { return }
                presets.removeAll { $0.id == version.summary.id }
                presets.insert(version.summary, at: 0)
                presetSearch = ""
                loadErrorMessage = nil
                if version.summary.canSelect {
                    importFeedback = (false, "已导入「\(version.summary.name)」，全局选择保持不变。")
                } else {
                    importFeedback = (true, "已导入「\(version.summary.name)」，检出 \(version.issues.count) 项问题，暂不可选用。")
                }
                if version.entries.isEmpty {
                    importFeedback = (
                        true,
                        "「\(version.summary.name)」没有可用的提示词条目。若这是酒馆插件或脚本包（如 JS-Slash-Runner、流式补丁），请改到「酒馆工坊 → 插件与扩展」导入。"
                    )
                }
                if let notice = version.logUploadNotice, let feedback = importFeedback {
                    importFeedback = (feedback.isError, feedback.message + "\n" + notice.explanation)
                }
                NotificationCenter.default.post(name: .storyTavernSettingsDidChange, object: nil)
                withMotion {
                    inspectingVersion = version
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, importRequestID == reqID, isViewActive else { return }
                importFeedback = (true, "预设导入失败：\(error.localizedDescription)。如果选的是酒馆插件或脚本包，请到「酒馆工坊 → 插件与扩展」导入。")
            }
        }
    }

    private func triggerLoadDetail(id: String) {
        guard isViewActive, !isLoadingDetail, deletingPresetID == nil, let store = model.service?.store else { return }
        let reqID = UUID()
        detailRequestID = reqID
        isLoadingDetail = true
        detailTask?.cancel()
        detailTask = Task { @MainActor in
            defer {
                if detailRequestID == reqID {
                    isLoadingDetail = false
                    detailRequestID = nil
                    detailTask = nil
                }
            }
            do {
                let version = try await store.storyPreset(id: id)
                guard !Task.isCancelled, detailRequestID == reqID, isViewActive else { return }
                withMotion {
                    inspectingVersion = version
                }
            } catch {
                guard !Task.isCancelled, detailRequestID == reqID, isViewActive else { return }
                importFeedback = (true, "未能读取该预设版本详情：\(error.localizedDescription)")
            }
        }
    }

    private func applyUpdatedVersion(_ updated: StoryPresetVersion) {
        inspectingVersion = updated
        if let existingIndex = presets.firstIndex(where: { $0.id == updated.summary.id }) {
            presets[existingIndex] = updated.summary
        } else {
            presets.insert(updated.summary, at: 0)
        }
        NotificationCenter.default.post(name: .storyTavernSettingsDidChange, object: nil)
    }

    private func confirmDeletePreset(_ target: StoryPresetSummary) {
        pendingDeletePreset = nil
        guard isViewActive, deletingPresetID == nil, let service = model.service else { return }
        let reqID = UUID()
        deleteRequestID = reqID
        deletingPresetID = target.id
        importFeedback = nil
        deleteTask?.cancel()

        deleteTask = Task { @MainActor in
            defer {
                if deleteRequestID == reqID {
                    deletingPresetID = nil
                    deleteRequestID = nil
                    deleteTask = nil
                }
            }
            do {
                try await service.deleteStoryPreset(id: target.id)
                guard !Task.isCancelled, deleteRequestID == reqID, isViewActive else { return }
                presets.removeAll { $0.id == target.id }
                if inspectingVersion?.summary.id == target.id {
                    withMotion {
                        inspectingVersion = nil
                    }
                }
                if case .pick(let selectedID, let onSelect) = mode, selectedID == target.id {
                    onSelect(nil)
                }
                if globalPresetID.trimmingCharacters(in: .whitespacesAndNewlines) == target.id {
                    globalPresetID = ""
                }
                NotificationCenter.default.post(name: .storyTavernSettingsDidChange, object: nil)
                StoryHaptics.selection()
                importFeedback = (false, "已删除预设「\(target.name)」，不影响已创建故事的历史记录。")
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, deleteRequestID == reqID, isViewActive else { return }
                importFeedback = (true, "删除预设失败：\(error.localizedDescription)")
            }
        }
    }
}

/// Inspection and editing view for a `StoryPresetVersion`: ordered prompt timeline,
/// per-entry toggles and editor sheet when unlocked (`isLockedBanner == false`),
/// read-only inspection when locked inside a live session, diagnostics, parameters, and regex rules.
@MainActor
struct StoryPresetDetailView: View {
    private struct EntryTarget: Identifiable {
        let id = UUID()
        let index: Int
        let entry: StoryPresetEntry
    }

    let version: StoryPresetVersion
    let appearance: LibraryAppearance
    let isLockedBanner: Bool
    var service: LibraryService? = nil
    var pickAction: (() -> Void)? = nil
    var isGlobalDefault = false
    var managingGlobal = false
    var onBackToList: (() -> Void)? = nil
    var onUpdateVersion: ((StoryPresetVersion) -> Void)? = nil
    var onDeletePreset: (() -> Void)? = nil
    var isDeletingPreset: Bool = false
    var deleteErrorMessage: String? = nil
    var onDismissDeleteError: (() -> Void)? = nil
    @State private var showTechnicalFields = false
    @State private var editingTarget: EntryTarget?
    @State private var readingTarget: EntryTarget?
    @State private var savingEntryIndex: Int?
    @State private var saveErrorMessage: String?
    @State private var toggleGeneration = UUID()
    @State private var toggleTask: Task<Void, Never>?

    @AppStorage(StoryXiaoBaiXRuntimeSettings.blockRenderEnabledKey) private var xiaoBaiXBlockRenderEnabled = true
    @AppStorage(StoryXiaoBaiXRuntimeSettings.interactiveBridgeEnabledKey) private var xiaoBaiXInteractiveBridgeEnabled = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var primaryButtonForeground: Color {
        appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white
    }

    private var canEditEntries: Bool {
        !isLockedBanner && service != nil
    }

    private var enabledEntryCount: Int {
        version.entries.filter(\.enabled).count
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                summaryHeaderCard
                if !version.regexRules.isEmpty {
                    presetRegexPermission
                }
                if let notice = version.logUploadNotice {
                    Label(notice.explanation, systemImage: "hand.raised.fill")
                        .font(.subheadline)
                        .foregroundStyle(appearance.sealAccent)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("story.preset.import.logUpload")
                }

                if let errorText = saveErrorMessage ?? deleteErrorMessage {
                    saveErrorBanner(message: errorText)
                }
                if !version.issues.isEmpty {
                    issuesCard
                }

                StoryPresetDiagnosticsCard(
                    version: version,
                    appearance: appearance,
                    blockRenderEnabled: xiaoBaiXBlockRenderEnabled,
                    interactiveBridgeEnabled: xiaoBaiXInteractiveBridgeEnabled
                )

                StoryPresetDependencyPanel(version: version, service: service, canEdit: canEditEntries,
                                           appearance: appearance) { saved in
                    onUpdateVersion?(saved)
                }
                .disabled(toggleTask != nil || isDeletingPreset)

                StoryPresetOrderEditor(version: version, service: service, canEdit: canEditEntries, appearance: appearance) { saved in
                    onUpdateVersion?(saved)
                }
                .disabled(toggleTask != nil || isDeletingPreset)

                entriesTimelineSection

                presetRegexRulesSection
                if !version.regexRules.isEmpty {
                    StoryPresetRegexInspector(rules: version.regexRules, appearance: appearance)
                }

                if !version.parameters.isEmpty || !version.effectiveIgnoredFields.isEmpty {
                    technicalDetailsCard
                }

                if !isLockedBanner, let onDeletePreset {
                    deleteDetailButton(action: onDeletePreset)
                }
            }
            .padding(.horizontal, LibraryAppearance.horizontalInset)
            .padding(.top, 12)
            .padding(.bottom, 32)
        }
        .sheet(item: $editingTarget) { target in
            StoryPresetEntryEditorSheet(
                entry: target.entry,
                appearance: appearance
            ) { updatedEntry in
                try await persistEntryUpdate(at: target.index, updatedEntry: updatedEntry)
            }
        }
        .sheet(item: $readingTarget) { target in
            StoryLongTextSheet(title: "预设条目 \(target.index + 1)", text: target.entry.content)
        }
        .onDisappear {
            toggleGeneration = UUID()
            toggleTask?.cancel()
            toggleTask = nil
            savingEntryIndex = nil
        }
        .accessibilityIdentifier("story.preset.detail")
    }

    private var summaryHeaderCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                YueSeal(systemImage: isGlobalDefault ? "checkmark" : "slider.horizontal.3",
                        appearance: appearance, selected: isGlobalDefault, size: 44)
                VStack(alignment: .leading, spacing: 5) {
                    if StoryLongTextDisclosure.needsPreview(version.summary.name) {
                        StoryLongTextDisclosure(title: "预设名称", text: version.summary.name)
                            .accessibilityAddTraits(.isHeader)
                    } else {
                        Text(verbatim: version.summary.name)
                            .font(AppVisualStyle.heroBookTitleFont)
                            .foregroundStyle(appearance.foreground)
                            .accessibilityAddTraits(.isHeader)
                    }
                    Text("SHA-256 · \(StoryPresetWorkshopView.shortHash(version.summary.id))")
                        .font(.caption.monospaced())
                        .foregroundStyle(appearance.secondary)
                    Text(isLockedBanner ? "本局锁定" : !version.summary.canSelect ? "需先解决导入问题" :
                         isGlobalDefault ? "当前全局预设" : "可选用")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(version.summary.canSelect ? appearance.accent : appearance.sealAccent)
                }
            }
            StoryWorkshopMetrics(appearance: appearance, items: [
                .init("已启用提示词", "\(enabledEntryCount)/\(version.entries.count)"),
                .init("正则", "\(version.regexRules.count)"),
                .init("任务", "\(version.scheduledTasks.count)")
            ])
            if let pickAction {
                VStack(alignment: .leading, spacing: 8) {
                    Text("全局选择影响所有使用全局预设的对话，任务和脚本会按现有权限加载。请先核对来源。")
                        .font(.footnote)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !(managingGlobal && isGlobalDefault), version.presetRegexAuthorization == nil, !version.regexRules.isEmpty {
                        StoryInitialRegexChoice()
                    }
                    Button(action: pickAction) {
                        Label(managingGlobal && isGlobalDefault ? "取消全局预设" : "设为全局预设", systemImage: "globe")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 46)
                    }
                    .buttonStyle(AppControlButtonStyle(
                        foreground: managingGlobal && isGlobalDefault ? appearance.accent : primaryButtonForeground,
                        surface: managingGlobal && isGlobalDefault ? appearance.accentSoft : appearance.accent,
                        cornerRadius: 14
                    ))
                    .disabled(isDeletingPreset || toggleTask != nil)
                    .accessibilityIdentifier("story.preset.detail.pick")
                }
                .yueRevealTransition()
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .yuePaper(appearance, selected: isGlobalDefault)
    }

    private func saveErrorBanner(message: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(appearance.sealAccent)
                .padding(.top, 1)
                .accessibilityHidden(true)
            Text(message)
                .font(.caption)
                .foregroundStyle(appearance.foreground)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button {
                saveErrorMessage = nil
                onDismissDeleteError?()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭错误提示")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.sealSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(appearance.sealAccent.opacity(0.35), lineWidth: 0.6)
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier("story.preset.detail.saveError")
    }

    private var issuesCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(appearance.sealAccent)
                    .accessibilityHidden(true)
                Text("结构提示（\(version.issues.count)）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
            }

            ForEach(Array(version.issues.enumerated()), id: \.offset) { idx, issue in
                HStack(alignment: .top, spacing: 5) {
                    Text("\(idx + 1).")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(appearance.sealAccent)
                    if StoryLongTextDisclosure.needsPreview(issue) {
                        StoryLongTextDisclosure(title: "结构提示 \(idx + 1)", text: issue)
                    } else {
                        Text(verbatim: issue)
                            .font(.caption)
                            .foregroundStyle(appearance.foreground)
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.sealSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.sealAccent.opacity(0.35), lineWidth: 0.6)
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier("story.preset.detail.issues")
    }

    private var presetRegexPermission: some View {
        let decision = version.presetRegexAuthorization
        let allowed = decision == true
        return VStack(alignment: .leading, spacing: 10) {
            Label(allowed ? "已允许本预设正则" : decision == nil ? "预设正则待授权" : "未允许本预设正则",
                  systemImage: allowed ? "checkmark.shield" : "hand.raised")
                .font(.subheadline.weight(.semibold))
                .accessibilityIdentifier("story.preset.regex.status")
            Text("这些规则可以改写发给模型的内容和屏幕上的显示。每条规则原来的开关已保留，允许后对使用此版本的故事生效。")
                .font(.footnote)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if canEditEntries, let service {
                HStack(spacing: 18) {
                    if !allowed {
                        Button("允许使用") {
                            saveToggle(version.authorizingPresetRegex(true), service: service)
                        }
                        .accessibilityIdentifier("story.preset.regex.allow")
                    }
                    if decision != false {
                        Button(allowed ? "撤销授权" : "不允许") {
                            saveToggle(version.authorizingPresetRegex(false), service: service)
                        }
                        .accessibilityIdentifier("story.preset.regex.deny")
                    }
                    if toggleTask != nil && savingEntryIndex == nil { ProgressView() }
                }
                .buttonStyle(.bordered)
                .tint(appearance.accent)
                .disabled(toggleTask != nil || isDeletingPreset)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .yuePaper(appearance)
    }

    private var presetRegexRulesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("提取的正则规则（\(version.regexRules.count)）")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                Spacer(minLength: 0)
            }

            if version.regexRules.isEmpty {
                Text("此预设未包含可提取的正则规则。")
                    .font(.footnote)
                    .foregroundStyle(appearance.secondary)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
                    .overlay { cardBorder(appearance.edge.opacity(0.7)) }
            } else {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(version.regexRules.indices, id: \.self) { index in
                        presetRegexRuleRow(version.regexRules[index])
                    }
                }
            }
        }
        .accessibilityIdentifier("story.preset.detail.regexRules")
    }

    private func presetRegexRuleRow(_ rule: StoryRegexRule) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(rule.name.isEmpty ? "未命名规则" : rule.name)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                    .lineLimit(1)

                Text(rule.enabled ? (version.presetRegexAuthorization != false ? "启用" : "已禁用正则") : "停用")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(rule.enabled ? appearance.accent : appearance.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(rule.enabled ? appearance.accentSoft : appearance.subtleSurface, in: Capsule())

                ForEach(rule.stages, id: \.self) { stage in
                    Text(presetRegexStageLabel(stage))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(appearance.sealAccent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(appearance.sealSoft, in: Capsule())
                }
                Spacer(minLength: 0)
            }

            regexSource("匹配", rule.pattern, color: appearance.foreground)
            regexSource("替换", rule.replacement.isEmpty ? "（清空）" : rule.replacement, color: appearance.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay { cardBorder(appearance.edge.opacity(rule.enabled ? 0.75 : 0.4)) }
        .opacity(rule.enabled ? 1.0 : 0.72)
    }

    @ViewBuilder
    private func regexSource(_ label: String, _ source: String, color: Color) -> some View {
        if StoryLongTextDisclosure.needsPreview(source) {
            Text(label).font(.caption2.weight(.semibold)).foregroundStyle(color)
            StoryLongTextDisclosure(title: "正则\(label)", text: source, monospaced: true)
        } else {
            Text(verbatim: "\(label)：\(source)")
                .font(.caption2.monospaced())
                .foregroundStyle(color)
                .textSelection(.enabled)
        }
    }

    private func presetRegexStageLabel(_ stage: StoryRegexRule.Stage) -> String {
        switch stage {
        case .source: return "原文"
        case .promptHistory: return "历史"
        case .display: return "展示"
        }
    }

    private var entriesTimelineSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            YueSectionTitle(title: "按序提示词", detail: canEditEntries ? "点按条目编辑，用右侧开关调整启用状态。" : nil,
                            appearance: appearance)

            if version.entries.isEmpty {
                Text("此预设不包含条目。")
                    .font(.subheadline)
                    .foregroundStyle(appearance.secondary)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else {
                LazyVStack(spacing: 10) {
                    ForEach(version.entries.indices, id: \.self) { index in
                        entryRow(index: index, entry: version.entries[index])
                    }
                }
            }
        }
    }

    private func displayTitle(for entry: StoryPresetEntry) -> String {
        let trimmedName = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty {
            return trimmedName
        }
        let trimmedID = entry.identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedID.isEmpty {
            return trimmedID
        }
        return entry.isHistory ? "chatHistory" : "未命名条目"
    }

    private func roleCapsuleStyle(for entry: StoryPresetEntry) -> (label: String, foreground: Color, background: Color) {
        if entry.isHistory {
            return ("chatHistory", appearance.sealAccent, appearance.sealSoft)
        }
        let role = entry.role.lowercased()
        switch role {
        case "system":
            return ("system", appearance.accent, appearance.accentSoft)
        case "user":
            return ("user", appearance.foreground.opacity(0.88), appearance.subtleSurface)
        case "assistant":
            return ("assistant", appearance.sealAccent, appearance.sealSoft)
        default:
            let fallback = entry.role.trimmingCharacters(in: .whitespacesAndNewlines)
            return (fallback.isEmpty ? "未指定" : fallback, appearance.secondary, appearance.subtleSurface)
        }
    }

    private func injectionCapsuleStyle(for entry: StoryPresetEntry) -> (label: String, foreground: Color, background: Color) {
        if entry.injectionPosition == 1 {
            return ("深度 \(entry.injectionDepth)", appearance.accent, appearance.accentSoft.opacity(0.85))
        }
        if entry.injectionPosition == 0 {
            return ("相对", appearance.secondary, appearance.subtleSurface)
        }
        return ("位置 \(entry.injectionPosition)", appearance.sealAccent, appearance.sealSoft)
    }

    private func entryRow(index: Int, entry: StoryPresetEntry) -> some View {
        let canExpand = !entry.content.dropFirst(90).isEmpty || entry.content.contains(where: \.isNewline)
        let title = displayTitle(for: entry)
        let roleStyle = roleCapsuleStyle(for: entry)
        let injectionStyle = injectionCapsuleStyle(for: entry)
        let isEditableEntry = canEditEntries && !entry.isHistory
        let isRowSaving = savingEntryIndex == index

        return VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .top, spacing: 10) {
                if isEditableEntry {
                    Button {
                        editingTarget = EntryTarget(index: index, entry: entry)
                    } label: {
                        entryTitleHeader(index: index, title: title)
                    }
                    .buttonStyle(YuePressStyle())
                    .disabled(toggleTask != nil)
                } else {
                    entryTitleHeader(index: index, title: title)
                }

                if isEditableEntry {
                    HStack(spacing: 6) {
                        Color.clear.frame(width: 16, height: 16)
                            .overlay {
                                if isRowSaving {
                                    ProgressView().tint(appearance.accent).scaleEffect(0.75)
                                }
                            }
                        Toggle(
                            "",
                            isOn: Binding(
                                get: { entry.enabled },
                                set: { newValue in
                                    toggleEntry(at: index, enabled: newValue)
                                }
                            )
                        )
                        .labelsHidden()
                        .tint(appearance.accent)
                        .fixedSize()
                        .disabled(toggleTask != nil)
                        .accessibilityLabel("启停条目 \(title)")
                        .accessibilityIdentifier("story.preset.entry.toggle.\(index)")
                    }
                } else {
                    Text(entry.enabled ? "已启用" : "已停用")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(entry.enabled ? appearance.foreground.opacity(0.85) : appearance.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(appearance.subtleSurface, in: Capsule())
                        .fixedSize()
                }
            }

            if isEditableEntry {
                Button {
                    editingTarget = EntryTarget(index: index, entry: entry)
                } label: {
                    VStack(alignment: .leading, spacing: 8) {
                        entryMetaRow(
                            entry: entry,
                            roleStyle: roleStyle,
                            injectionStyle: injectionStyle,
                            showsEditIndicator: true
                        )
                        entryBodyPreview(entry: entry)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(YuePressStyle())
                .disabled(toggleTask != nil)
                .accessibilityIdentifier("story.preset.entry.edit.\(index)")

                if canExpand {
                    Button {
                        readingTarget = EntryTarget(index: index, entry: entry)
                    } label: {
                        Label("查看全文", systemImage: "doc.text.magnifyingglass")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(appearance.accent)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(YuePressStyle())
                }
            } else {
                entryMetaRow(
                    entry: entry,
                    roleStyle: roleStyle,
                    injectionStyle: injectionStyle,
                    showsEditIndicator: false
                )

                if entry.isHistory {
                    HStack(spacing: 6) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.caption)
                            .foregroundStyle(appearance.sealAccent)
                            .accessibilityHidden(true)
                        Text("对话历史注入位置（History Slot）")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(appearance.foreground)
                    }
                } else if !entry.content.isEmpty {
                    StoryLongTextDisclosure(title: "预设条目 \(index + 1)", text: entry.content)
                        .tint(appearance.accent)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            entry.isHistory ? appearance.sealSoft.opacity(0.45) : appearance.surface,
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .opacity(entry.enabled ? 1.0 : 0.66)
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(
                    entry.isHistory ? appearance.sealAccent.opacity(0.45) : appearance.edge.opacity(0.75),
                    style: entry.isHistory ? StrokeStyle(lineWidth: 1, dash: [5, 3]) : StrokeStyle(lineWidth: 0.75)
                )
                .allowsHitTesting(false)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: entry.enabled)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("story.preset.entry.\(index)")
    }

    private func entryTitleHeader(index: Int, title: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text("#\(index + 1)")
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundStyle(appearance.secondary)
            Text(verbatim: StoryLongTextDisclosure.excerpt(title))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(appearance.foreground)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func entryMetaRow(
        entry: StoryPresetEntry,
        roleStyle: (label: String, foreground: Color, background: Color),
        injectionStyle: (label: String, foreground: Color, background: Color),
        showsEditIndicator: Bool
    ) -> some View {
        HStack(alignment: .center, spacing: 6) {
            Text(roleStyle.label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(roleStyle.foreground)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(roleStyle.background, in: Capsule())
                .fixedSize()

            if !entry.isHistory {
                Text(injectionStyle.label)
                    .font(.caption2.weight(.medium).monospacedDigit())
                    .foregroundStyle(injectionStyle.foreground)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(injectionStyle.background, in: Capsule())
                    .fixedSize()
            }

            Spacer(minLength: 4)

            if let group = entry.menuGroup?.trimmingCharacters(in: .whitespacesAndNewlines), !group.isEmpty {
                let menuText = [group, entry.menuLabel?.trimmingCharacters(in: .whitespacesAndNewlines)]
                    .compactMap { $0 }
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")
                HStack(spacing: 3) {
                    Image(systemName: entry.isRadioMenu ? "dot.circle.and.hand.point.up.left.fill" : "list.bullet.indent")
                        .font(.caption2.weight(.semibold))
                        .accessibilityHidden(true)
                    Text("\(entry.isRadioMenu ? "单选" : "菜单") · \(menuText)")
                        .font(.caption2.weight(.medium))
                        .lineLimit(1)
                }
                .foregroundStyle(appearance.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(appearance.subtleSurface, in: Capsule())
                .accessibilityIdentifier("story.preset.entry.menu")
            }

            if showsEditIndicator {
                HStack(spacing: 3) {
                    Image(systemName: "pencil")
                        .font(.caption2.weight(.semibold))
                        .accessibilityHidden(true)
                    Text("编辑")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(appearance.accent)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(appearance.accentSoft.opacity(0.65), in: Capsule())
                .fixedSize()
            } else if !entry.identifier.isEmpty && !entry.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && entry.identifier != entry.name {
                Text(entry.identifier)
                    .font(.caption2.monospaced())
                    .foregroundStyle(appearance.secondary)
                    .lineLimit(1)
            }
        }
    }

    @ViewBuilder
    private func entryBodyPreview(entry: StoryPresetEntry) -> some View {
        if !entry.content.isEmpty {
            Text(verbatim: StoryLongTextDisclosure.excerpt(entry.content))
                .font(.footnote)
                .lineSpacing(4)
                .foregroundStyle(entry.enabled ? appearance.foreground.opacity(0.92) : appearance.secondary)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
        } else {
            Text("暂无正文内容，轻点此处编辑")
                .font(.caption)
                .foregroundStyle(appearance.secondary)
        }
    }

    private func toggleEntry(at index: Int, enabled: Bool) {
        guard canEditEntries,
              let service,
              toggleTask == nil,
              version.entries.indices.contains(index) else {
            return
        }
        let original = version.entries[index]
        guard !original.isHistory, original.enabled != enabled else { return }

        var updatedVersion = version
        updatedVersion.entries[index].enabled = enabled
        // CatGodML radio groups are mutually exclusive: turning one on turns the others in that group off.
        if enabled, original.isRadioMenu,
           let group = original.menuGroup?.trimmingCharacters(in: .whitespacesAndNewlines),
           !group.isEmpty {
            for other in updatedVersion.entries.indices where other != index {
                let sibling = updatedVersion.entries[other]
                guard sibling.enabled, sibling.isRadioMenu, !sibling.isHistory,
                      sibling.menuGroup?.trimmingCharacters(in: .whitespacesAndNewlines) == group else { continue }
                updatedVersion.entries[other].enabled = false
            }
        }

        saveToggle(updatedVersion, service: service, entryIndex: index)
    }

    private func saveToggle(_ updatedVersion: StoryPresetVersion, service: LibraryService, entryIndex: Int? = nil) {
        guard toggleTask == nil else { return }
        let generation = UUID()
        toggleGeneration = generation
        savingEntryIndex = entryIndex
        saveErrorMessage = nil

        toggleTask = Task { @MainActor in
            defer {
                if toggleGeneration == generation {
                    savingEntryIndex = nil
                    toggleTask = nil
                }
            }
            do {
                let saved = try await service.editStoryPreset(updatedVersion, replacing: version)
                guard !Task.isCancelled, toggleGeneration == generation else { return }
                onUpdateVersion?(saved)
                StoryHaptics.selection()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, toggleGeneration == generation else { return }
                saveErrorMessage = "未能保存预设设置。\(error.localizedDescription)"
            }
        }
    }

    private func persistEntryUpdate(at index: Int, updatedEntry: StoryPresetEntry) async throws {
        guard canEditEntries, let service else { return }
        guard version.entries.indices.contains(index) else { return }
        var updatedVersion = version
        updatedVersion.entries[index] = updatedEntry
        let saved = try await service.editStoryPreset(updatedVersion, replacing: version)
        saveErrorMessage = nil
        onUpdateVersion?(saved)
        StoryHaptics.success()
    }

    private var technicalDetailsCard: some View {
        DisclosureGroup(isExpanded: $showTechnicalFields) {
            VStack(alignment: .leading, spacing: 12) {
                if !version.parameters.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("已识别参数（\(version.parameters.count)）")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(appearance.accent)
                        ForEach(version.parameters.keys.sorted(), id: \.self) { key in
                            HStack(alignment: .firstTextBaseline) {
                                Text(key)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(appearance.secondary)
                                Spacer(minLength: 8)
                                let value = version.parameters[key] ?? ""
                                if StoryLongTextDisclosure.needsPreview(value) {
                                    StoryLongTextDisclosure(title: "预设参数", text: value, monospaced: true)
                                } else {
                                    Text(verbatim: value)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(appearance.foreground)
                                }
                            }
                        }
                    }
                }

                let displayedIgnoredFields = version.effectiveIgnoredFields
                if !displayedIgnoredFields.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("已忽略字段（\(displayedIgnoredFields.count)）")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(appearance.secondary)
                        let fields = displayedIgnoredFields.joined(separator: " · ")
                        if StoryLongTextDisclosure.needsPreview(fields) {
                            StoryLongTextDisclosure(title: "已忽略字段", text: fields, monospaced: true)
                        } else {
                            Text(verbatim: fields)
                                .font(.caption.monospaced())
                                .foregroundStyle(appearance.secondary)
                        }
                    }
                }
            }
            .padding(.top, 8)
        } label: {
            Text("参数与已忽略字段")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(appearance.foreground)
        }
        .padding(16)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay { cardBorder(appearance.edge.opacity(0.75)) }
        .accessibilityIdentifier("story.preset.detail.technical")
    }

    private func deleteDetailButton(action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if isDeletingPreset {
                    ProgressView()
                        .tint(appearance.sealAccent)
                        .scaleEffect(0.8)
                } else {
                    Image(systemName: "trash")
                        .font(.subheadline.weight(.medium))
                        .accessibilityHidden(true)
                }
                Text(isDeletingPreset ? "正在删除预设…" : "删除此预设")
                    .font(.subheadline.weight(.medium))
            }
            .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(AppControlButtonStyle(
            foreground: appearance.sealAccent,
            surface: appearance.subtleSurface.opacity(0.65),
            border: appearance.sealAccent.opacity(0.28),
            cornerRadius: 14
        ))
        .disabled(isDeletingPreset || toggleTask != nil)
        .accessibilityIdentifier("story.preset.detail.delete")
    }

    private func cardBorder(_ color: Color) -> some View {
        RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
            .strokeBorder(color, lineWidth: 0.75)
            .allowsHitTesting(false)
    }
}

/// Sheet editor for modifying a single non-history `StoryPresetEntry` (name, role,
/// relative/depth injection settings, enabled toggle, and prompt content).
@MainActor
struct StoryPresetEntryEditorSheet: View {
    private static let supportedRoles = ["system", "user", "assistant"]

    let entry: StoryPresetEntry
    let appearance: LibraryAppearance
    let onSave: (StoryPresetEntry) async throws -> Void

    @State private var name: String
    @State private var role: String
    @State private var injectionPosition: Int
    @State private var injectionDepth: Int
    @State private var injectionOrder: Int
    @State private var injectionTriggers: String
    @State private var forbidOverrides: Bool
    @State private var enabled: Bool
    @State private var content: String
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var saveTask: Task<Void, Never>?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(
        entry: StoryPresetEntry,
        appearance: LibraryAppearance,
        onSave: @escaping (StoryPresetEntry) async throws -> Void
    ) {
        self.entry = entry
        self.appearance = appearance
        self.onSave = onSave
        _name = State(initialValue: entry.name)
        let normalizedRole = Self.supportedRoles.contains(entry.role.lowercased())
            ? entry.role.lowercased()
            : "system"
        _role = State(initialValue: normalizedRole)
        _injectionPosition = State(initialValue: entry.injectionPosition == 1 ? 1 : 0)
        _injectionDepth = State(initialValue: max(0, entry.injectionDepth))
        _injectionOrder = State(initialValue: entry.injectionOrder)
        _injectionTriggers = State(initialValue: entry.injectionTriggers.joined(separator: ", "))
        _forbidOverrides = State(initialValue: entry.forbidOverrides)
        _enabled = State(initialValue: entry.enabled)
        _content = State(initialValue: entry.content)
    }

    private var primaryButtonForeground: Color {
        appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white
    }

    private var trimmedContent: String {
        content.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSave: Bool {
        !isSaving && (!enabled || !trimmedContent.isEmpty)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    basicInfoCard
                    injectionCard
                    contentCard

                    if enabled && trimmedContent.isEmpty {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "info.circle")
                                .font(.caption)
                                .foregroundStyle(appearance.secondary)
                                .padding(.top, 1)
                                .accessibilityHidden(true)
                            Text("启用状态的条目需要填写正文内容；如暂不使用可先关闭启用开关。")
                                .font(.caption)
                                .foregroundStyle(appearance.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, 4)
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
                        .background(appearance.sealSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(appearance.sealAccent.opacity(0.35), lineWidth: 0.6)
                                .allowsHitTesting(false)
                        }
                        .accessibilityIdentifier("story.preset.entryEditor.error")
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
            .navigationTitle("编辑预设条目")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(appearance.page, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        saveTask?.cancel()
                        dismiss()
                    }
                    .font(AppVisualStyle.actionFont)
                    .foregroundStyle(appearance.secondary)
                    .disabled(isSaving)
                    .accessibilityIdentifier("story.preset.entryEditor.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                            .tint(appearance.accent)
                    } else {
                        Button("保存") {
                            submit()
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(canSave ? appearance.accent : appearance.secondary.opacity(0.5))
                        .disabled(!canSave)
                        .accessibilityIdentifier("story.preset.entryEditor.save")
                    }
                }
            }
        }
        .onDisappear {
            saveTask?.cancel()
            saveTask = nil
        }
        .accessibilityIdentifier("story.preset.entryEditor.sheet")
    }

    private var basicInfoCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("条目名称")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.secondary)

                TextField("输入条目名称（例如：主系统指令）", text: $name)
                    .font(.subheadline)
                    .foregroundStyle(appearance.foreground)
                    .disabled(isSaving)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(appearance.subtleSurface.opacity(0.7), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(appearance.edge.opacity(0.6), lineWidth: 0.5)
                            .allowsHitTesting(false)
                    }
                    .accessibilityIdentifier("story.preset.entryEditor.name")
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("消息角色")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.secondary)

                HStack(spacing: 6) {
                    ForEach(Self.supportedRoles, id: \.self) { option in
                        let isSelected = role == option
                        Button {
                            setRole(option)
                        } label: {
                            Text(option)
                                .font(.caption.weight(isSelected ? .semibold : .medium).monospaced())
                                .foregroundStyle(isSelected ? primaryButtonForeground : appearance.foreground)
                                .frame(maxWidth: .infinity, minHeight: 34)
                                .background(
                                    isSelected ? appearance.accent : appearance.subtleSurface.opacity(0.7),
                                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(isSaving)
                        .accessibilityIdentifier("story.preset.entryEditor.role.\(option)")
                    }
                }
            }

            Rectangle()
                .fill(appearance.edge.opacity(0.4))
                .frame(height: 0.5)

            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("启用此条目")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(appearance.foreground)
                    if !entry.identifier.isEmpty {
                        Text("标识符：\(entry.identifier)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(appearance.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                Toggle("", isOn: $enabled)
                    .labelsHidden()
                    .tint(appearance.accent)
                    .disabled(isSaving)
                    .accessibilityLabel("启用此条目")
                    .accessibilityIdentifier("story.preset.entryEditor.enabled")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay { cardBorder(appearance.edge.opacity(0.6)) }
    }

    private var injectionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("注入模式")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.secondary)

                HStack(spacing: 6) {
                    injectionModeButton(title: "相对位置", value: 0)
                    injectionModeButton(title: "绝对深度", value: 1)
                }
            }

            if injectionPosition == 1 {
                Rectangle()
                    .fill(appearance.edge.opacity(0.4))
                    .frame(height: 0.5)

                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent("注入深度") {
                        TextField("0", value: $injectionDepth, format: .number)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.numberPad)
                    }
                    .disabled(isSaving)
                    .accessibilityIdentifier("story.preset.entryEditor.depth")
                    LabeledContent("同深度顺序") {
                        TextField("100", value: $injectionOrder, format: .number)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.numbersAndPunctuation)
                    }
                    .disabled(isSaving)
                    .accessibilityIdentifier("story.preset.entryEditor.order")

                    Text("插入在最近对话倒数第 \(injectionDepth) 条消息之前（0 表示最末尾）。")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("按提示词轨道排列顺序注入。")
                    .font(.caption2)
                    .foregroundStyle(appearance.secondary)
            }
            TextField("生成类型，留空适用全部", text: $injectionTriggers, axis: .vertical)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textFieldStyle(.roundedBorder)
            Text("可用 normal、continue、regenerate、swipe、impersonate、quiet，用逗号分隔。")
                .font(.caption2)
                .foregroundStyle(appearance.secondary)
            if ["main", "jailbreak"].contains(entry.identifier) {
                Toggle("禁止角色卡覆盖此提示词", isOn: $forbidOverrides)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay { cardBorder(appearance.edge.opacity(0.6)) }
    }

    private func injectionModeButton(title: String, value: Int) -> some View {
        let isSelected = injectionPosition == value
        return Button {
            if reduceMotion {
                injectionPosition = value
            } else {
                withAnimation(.easeOut(duration: 0.16)) {
                    injectionPosition = value
                }
            }
        } label: {
            Text(title)
                .font(.caption.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? primaryButtonForeground : appearance.foreground)
                .frame(maxWidth: .infinity, minHeight: 34)
                .background(
                    isSelected ? appearance.accent : appearance.subtleSurface.opacity(0.7),
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .disabled(isSaving)
        .accessibilityIdentifier("story.preset.entryEditor.injection.\(value)")
    }

    private var contentCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center) {
                Text("提示词正文")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.secondary)
                Spacer(minLength: 8)
                Text("\(content.count) 字")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(appearance.secondary)
            }

            TextEditor(text: $content)
                .font(.footnote)
                .foregroundStyle(appearance.foreground)
                .scrollContentBackground(.hidden)
                .disabled(isSaving)
                .frame(minHeight: 190)
                .padding(8)
                .background(appearance.subtleSurface.opacity(0.7), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(appearance.edge.opacity(0.6), lineWidth: 0.5)
                        .allowsHitTesting(false)
                }
                .accessibilityIdentifier("story.preset.entryEditor.content")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay { cardBorder(appearance.edge.opacity(0.6)) }
    }

    private func cardBorder(_ color: Color) -> some View {
        RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
            .strokeBorder(color, lineWidth: 0.65)
            .allowsHitTesting(false)
    }

    private func setRole(_ nextRole: String) {
        if reduceMotion {
            role = nextRole
        } else {
            withAnimation(.easeOut(duration: 0.16)) {
                role = nextRole
            }
        }
    }

    private func submit() {
        guard canSave else { return }
        let updatedEntry = StoryPresetEntry(
            identifier: entry.identifier,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            role: role,
            enabled: enabled,
            content: content,
            isHistory: entry.isHistory,
            injectionPosition: injectionPosition,
            injectionDepth: max(0, injectionDepth),
            injectionOrder: injectionOrder,
            isBuiltinSlot: entry.isBuiltinSlot && entry.content == content,
            injectionTriggers: injectionTriggers.split(whereSeparator: { $0 == "," || $0 == "，" })
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
            menuGroup: entry.menuGroup,
            menuLabel: entry.menuLabel,
            isRadioMenu: entry.isRadioMenu,
            forbidOverrides: forbidOverrides
        )
        isSaving = true
        errorMessage = nil
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            defer {
                isSaving = false
                saveTask = nil
            }
            do {
                try await onSave(updatedEntry)
                guard !Task.isCancelled else { return }
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = "保存失败：\(error.localizedDescription)"
            }
        }
    }
}

// MARK: - Preset Compatibility Diagnostics & Live Sample Preview

@MainActor
private struct StoryPresetDiagnosticsCard: View {
    let version: StoryPresetVersion
    let appearance: LibraryAppearance
    let blockRenderEnabled: Bool
    let interactiveBridgeEnabled: Bool

    /// Only these parts enter the diagnostic. Expanding a row or changing
    /// preview modes must not recompile every expression in the preset.
    private struct Input: Equatable, Sendable {
        let entries: [StoryPresetEntry]
        let rules: [StoryRegexRule]
        let render: Bool
        let interactive: Bool
    }
    @State private var analyzed: (input: Input, report: StoryPresetCompatibilityReport)?

    private enum SamplePreviewMode: String {
        case rendered
        case raw
    }

    @State private var isExpanded = true
    @State private var isSamplePreviewExpanded = true
    @State private var previewMode: SamplePreviewMode = .rendered
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var okColor: Color {
        appearance.isDarkSurface
            ? Color(red: 0.34, green: 0.78, blue: 0.56)
            : Color(red: 0.14, green: 0.54, blue: 0.36)
    }

    private var okSoft: Color {
        okColor.opacity(appearance.isDarkSurface ? 0.18 : 0.12)
    }

    var body: some View {
        let input = Input(entries: version.entries, rules: version.activePresetRegexRules,
                          render: blockRenderEnabled, interactive: interactiveBridgeEnabled)
        Group {
            // Keep the measured header in the scroll view while rechecking.
            // Collapsing an expanded sample to a spinner moves the lazy list
            // under the reader twice for each saved switch or edit.
            if let analyzed {
                let updating = analyzed.input != input
                diagnostics(analyzed.report)
                    .opacity(updating ? 0 : 1)
                    .allowsHitTesting(!updating)
                    .accessibilityHidden(updating)
                    .overlay(alignment: .topLeading) { if updating { progress } }
            } else {
                progress
            }
        }
        .task(id: input) {
            guard analyzed?.input != input, !Task.isCancelled else { return }
            let report = await Self.analyze(version, input: input)
            guard !Task.isCancelled else { return }
            analyzed = (input, report)
        }
    }

    private var progress: some View {
        ProgressView("正在检查提示词与正则…")
            .font(.subheadline)
            .tint(appearance.accent)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .yuePaper(appearance)
    }

    private nonisolated static func analyze(_ version: StoryPresetVersion, input: Input) async -> StoryPresetCompatibilityReport {
        StoryPresetDiagnostics.diagnose(version, blockRenderEnabled: input.render, interactiveBridgeEnabled: input.interactive)
    }

    private func diagnostics(_ report: StoryPresetCompatibilityReport) -> some View {
        let attentionCount = report.items.filter { $0.severity == .attention }.count
        let okCount = report.items.filter { $0.severity == .ok }.count

        return VStack(alignment: .leading, spacing: 12) {
            Button {
                StoryHaptics.selection()
                let toggle = { isExpanded.toggle() }
                if reduceMotion {
                    toggle()
                } else {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86), toggle)
                }
            } label: {
                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: attentionCount > 0 ? "exclamationmark.triangle.fill" : "checkmark.shield.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(attentionCount > 0 ? appearance.sealAccent : okColor)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("兼容性诊断与规则预览")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(appearance.foreground)
                        Text("纯本地实时分析 · 不联网、不执行脚本")
                            .font(.caption2)
                            .foregroundStyle(appearance.secondary)
                    }

                    Spacer(minLength: 4)

                    Text(attentionCount > 0 ? "\(attentionCount) 项需注意" : "样本识别 \(okCount)/\(report.items.count)")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(attentionCount > 0 ? appearance.sealAccent : okColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(attentionCount > 0 ? appearance.sealSoft : okSoft, in: Capsule())

                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(appearance.secondary)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(YuePressStyle())
            .accessibilityIdentifier("story.preset.diagnostics.toggle")

            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(report.items) { item in
                        diagnosticItemRow(item)
                    }
                }

                Rectangle()
                    .fill(appearance.edge.opacity(0.45))
                    .frame(height: 0.5)
                    .accessibilityHidden(true)

                samplePreviewSection(report.samplePreview)
                    .yueRevealTransition()
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
                .strokeBorder(
                    attentionCount > 0 ? appearance.sealAccent.opacity(0.42) : appearance.edge.opacity(0.8),
                    lineWidth: attentionCount > 0 ? 0.9 : 0.75
                )
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier("story.preset.detail.diagnostics")
    }

    private func diagnosticItemRow(_ item: StoryPresetDiagnosticItem) -> some View {
        let badge = severityBadgeSpec(item.severity)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 7) {
                Image(systemName: categoryIcon(item.category))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(badge.tint)
                    .frame(width: 16)
                    .accessibilityHidden(true)

                Text(item.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.foreground)

                Spacer(minLength: 4)

                HStack(spacing: 3) {
                    Image(systemName: badge.icon)
                        .font(.system(size: 9.5, weight: .semibold))
                        .accessibilityHidden(true)
                    Text(badge.label)
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(badge.tint)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(badge.surface, in: Capsule())
            }

            Text(item.summary)
                .font(.caption2)
                .lineSpacing(3)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !item.matchedRuleNames.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        Text("命中规则")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(appearance.secondary)
                        ForEach(Array(item.matchedRuleNames.enumerated()), id: \.offset) { _, ruleName in
                            Text(ruleName.isEmpty ? "未命名规则" : ruleName)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(item.severity == .attention ? appearance.sealAccent : appearance.accent)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(
                                    item.severity == .attention ? appearance.sealSoft : appearance.accentSoft,
                                    in: Capsule()
                                )
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.subtleSurface.opacity(0.48), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    item.severity == .attention ? appearance.sealAccent.opacity(0.32) : appearance.edge.opacity(0.5),
                    lineWidth: 0.65
                )
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier("story.preset.diagnostics.item.\(item.category.rawValue)")
    }

    private func samplePreviewSection(_ sample: StoryPresetSamplePreview) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                StoryHaptics.selection()
                let toggle = { isSamplePreviewExpanded.toggle() }
                if reduceMotion {
                    toggle()
                } else {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86), toggle)
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "eye")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                        .accessibilityHidden(true)
                    Text("实时样本预览")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                    Spacer(minLength: 4)
                    Text(isSamplePreviewExpanded ? "收起" : "展开")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(appearance.accent)
                    Image(systemName: isSamplePreviewExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                        .accessibilityHidden(true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(YuePressStyle())
            .accessibilityIdentifier("story.preset.diagnostics.preview.toggle")

            if isSamplePreviewExpanded {
                HStack(spacing: 4) {
                    previewModePill(title: "渲染效果", mode: .rendered)
                        .accessibilityIdentifier("story.preset.diagnostics.preview.mode.rendered")
                    previewModePill(title: "原始样本", mode: .raw)
                        .accessibilityIdentifier("story.preset.diagnostics.preview.mode.raw")
                    Spacer(minLength: 4)
                }

                if previewMode == .rendered {
                    renderedSamplePreview(sample)
                } else {
                    rawSamplePreview(sample)
                }
            }
        }
    }

    private func previewModePill(title: String, mode: SamplePreviewMode) -> some View {
        let selected = previewMode == mode
        return Button {
            guard previewMode != mode else { return }
            StoryHaptics.selection()
            previewMode = mode
        } label: {
            Text(title)
                .font(.caption2.weight(selected ? .semibold : .medium))
                .foregroundStyle(selected ? appearance.accent : appearance.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(selected ? appearance.accentSoft : appearance.subtleSurface.opacity(0.65), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func renderedSamplePreview(_ sample: StoryPresetSamplePreview) -> some View {
        let previewStyle = StoryResolvedStyle.resolve(recipe: .standard, base: appearance)
        return VStack(alignment: .leading, spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if sample.extractedThinking != nil {
                        sampleFactChip("思维链已提取", tint: appearance.accent, surface: appearance.accentSoft)
                    }
                    if sample.hasInnerThoughtSpans {
                        sampleFactChip("内心想法高亮", tint: okColor, surface: okSoft)
                    }
                    if sample.hasFrontendHTMLBlock {
                        sampleFactChip("正则转为 HTML 卡片", tint: appearance.sealAccent, surface: appearance.sealSoft)
                    }
                    if !sample.extractedChoices.isEmpty {
                        sampleFactChip("行动选项 ×\(sample.extractedChoices.count)", tint: appearance.accent, surface: appearance.accentSoft)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 11) {
                if let thinking = sample.extractedThinking, !thinking.isEmpty {
                    StoryThinkingChainCard(
                        thinking: thinking,
                        isStreaming: false,
                        defaultExpanded: false,
                        style: previewStyle,
                        toggleAccessibilityID: "story.preset.diagnostics.preview.thinking"
                    )
                }

                StoryPresetSampleOutput(sample: sample, previewStyle: previewStyle, appearance: appearance)

                if let tips = sample.extractedTips, tips.contains(where: { !$0.isWhitespace }) {
                    HStack(alignment: .top, spacing: 7) {
                        Image(systemName: "lightbulb.min")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(previewStyle.sealAccent)
                            .padding(.top, 1)
                            .accessibilityHidden(true)
                        sampleText(tips, title: "示例提示", color: previewStyle.foreground.opacity(0.9))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(previewStyle.sealSoft.opacity(0.85), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(previewStyle.sealAccent.opacity(0.3), lineWidth: 0.65)
                            .allowsHitTesting(false)
                    }
                }

                if !sample.extractedChoices.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("提取到的行动选项")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(previewStyle.accent)
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(sample.extractedChoices.indices, id: \.self) { idx in
                                HStack(alignment: .top, spacing: 8) {
                                    Text("\(idx + 1)")
                                        .font(.caption2.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(previewStyle.accent)
                                        .frame(width: 18, height: 18)
                                        .background(previewStyle.accentSoft, in: Circle())
                                    sampleText(sample.extractedChoices[idx], title: "行动选项 \(idx + 1)",
                                               color: previewStyle.foreground.opacity(0.92))
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(previewStyle.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(previewStyle.edge.opacity(0.65), lineWidth: 0.65)
                                        .allowsHitTesting(false)
                                }
                            }
                        }
                    }
                } else {
                    Text("当前规则下未提取到原生 <small> 行动选项（若规则将选项转为 HTML 卡片，将以卡片形式展示）。")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(previewStyle.pageBackground.opacity(previewStyle.isDark ? 0.6 : 0.72), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(previewStyle.edge.opacity(0.65), lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityIdentifier("story.preset.diagnostics.preview.rendered")
    }

    @ViewBuilder
    private func sampleText(_ value: String, title: String, color: Color, monospaced: Bool = false) -> some View {
        if StoryLongTextDisclosure.needsPreview(value) {
            StoryLongTextDisclosure(title: title, text: value, monospaced: monospaced)
        } else {
            Text(verbatim: value)
                .font(monospaced ? .system(.caption2, design: .monospaced) : .caption)
                .foregroundStyle(color)
                .textSelection(.enabled)
        }
    }

    private func rawSamplePreview(_ sample: StoryPresetSamplePreview) -> some View {
        sampleText(sample.rawSample, title: "原始示例", color: appearance.foreground.opacity(0.9), monospaced: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(appearance.subtleSurface.opacity(0.62), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(appearance.edge.opacity(0.6), lineWidth: 0.65)
                    .allowsHitTesting(false)
            }
            .accessibilityIdentifier("story.preset.diagnostics.preview.raw")
    }

    private func sampleFactChip(_ title: String, tint: Color, surface: Color) -> some View {
        Text(title)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(surface, in: Capsule())
    }

    private func categoryIcon(_ category: StoryPresetDiagnosticItem.Category) -> String {
        switch category {
        case .innerThought: return "quote.bubble"
        case .thinkingCoT: return "brain.head.profile"
        case .actionChoices: return "list.bullet.rectangle"
        case .frontendHTML: return "rectangle.3.group"
        case .regexPipeline: return "wand.and.rays"
        }
    }

    private func severityBadgeSpec(_ severity: StoryPresetDiagnosticItem.Severity) -> (label: String, icon: String, tint: Color, surface: Color) {
        switch severity {
        case .ok:
            return ("兼容", "checkmark.circle.fill", okColor, okSoft)
        case .attention:
            return ("注意冲突", "exclamationmark.triangle.fill", appearance.sealAccent, appearance.sealSoft)
        case .inactive:
            return ("未启用", "minus.circle", appearance.secondary, appearance.surface)
        }
    }
}

/// Keep the frontend preview's conditional layouts out of the workshop's main
/// view type. The full result is always inspected as inert, selectable text.
@MainActor
private struct StoryPresetSampleOutput: View {
    let sample: StoryPresetSamplePreview
    let previewStyle: StoryResolvedStyle
    let appearance: LibraryAppearance

    var body: some View {
        // A tiny built-in sample may expand to an entire HTML front end after
        // replacement. Do not parse a large result a second time on the UI actor.
        let showSource = StoryLongTextDisclosure.needsPreview(sample.displayProse, preserveShortLines: true)
        let segments = showSource ? [] : StoryFrontendBlockParser.split(sample.displayProse)
        let hasStructuredSegments = segments.contains { segment in
            if case .prose = segment { return false }
            return true
        }
        if showSource {
            if sample.hasFrontendHTMLBlock {
                Text("正则生成了 HTML 卡片。这里仅展示原文，不执行脚本。")
                    .font(.caption).foregroundStyle(appearance.secondary)
            }
            StoryLongTextDisclosure(title: "正则处理后的示例", text: sample.displayProse,
                                    monospaced: sample.hasFrontendHTMLBlock)
        } else if sample.hasFrontendHTMLBlock || hasStructuredSegments {
            if sample.hasFrontendHTMLBlock {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "rectangle.3.group")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                        .padding(.top, 1)
                        .accessibilityHidden(true)
                    Text("当前预设正则会将部分样本输出转换为前端 HTML 卡片（此处仅静态标示结构，不执行脚本）。")
                        .font(.caption2)
                        .foregroundStyle(appearance.foreground.opacity(0.9))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(appearance.accentSoft.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(segments.enumerated()), id: \.offset) { idx, segment in
                    switch segment {
                    case .prose(let text):
                        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            StoryFormattedProseView(text: trimmed, style: previewStyle)
                        }
                    case .html(let htmlFragment), .inlineHTML(let htmlFragment, _):
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 5) {
                                Image(systemName: "chevron.left.forwardslash.chevron.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(appearance.accent)
                                    .accessibilityHidden(true)
                                Text("前端 HTML 卡片块")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(appearance.accent)
                            }
                            StoryLongTextDisclosure(title: "HTML 卡片", text: htmlFragment, monospaced: true)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(appearance.accent.opacity(0.35), lineWidth: 0.7)
                                .allowsHitTesting(false)
                        }
                    case .details(let summary, let body):
                        StoryDetailsDisclosureCard(
                            summary: summary,
                            bodyText: body,
                            style: previewStyle,
                            accessibilityID: "story.preset.diagnostics.preview.details.\(idx)"
                        )
                    case .comment(let commentText):
                        let trimmed = commentText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty {
                            StoryCommentCalloutCard(
                                text: trimmed,
                                style: previewStyle,
                                accessibilityID: "story.preset.diagnostics.preview.comment.\(idx)"
                            )
                        }
                    }
                }
            }
        } else {
            let trimmedProse = sample.displayProse.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedProse.isEmpty {
                StoryFormattedProseView(text: trimmedProse, style: previewStyle)
            } else {
                Text("当前展示正则下正文输出为空。")
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
            }
        }
    }
}
