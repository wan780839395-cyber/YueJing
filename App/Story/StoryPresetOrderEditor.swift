import Foundation
import ReaderDomain
import SwiftUI
import UniformTypeIdentifiers

private extension StoryPresetEntry {
    var orderIdentifier: Data { Data(identifier.utf8) }
}

private struct StoryPresetExportDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data
    init(_ data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw StoryPresetStorageError.invalidFile }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

@MainActor
struct StoryPresetOrderEditor: View {
    let version: StoryPresetVersion
    let service: LibraryService?
    let canEdit: Bool
    let appearance: LibraryAppearance
    let onSave: (StoryPresetVersion) -> Void

    @State private var isOrdering = false
    @State private var isExporting = false
    @State private var document: StoryPresetExportDocument?
    @State private var activeOperation: Task<Void, Never>?
    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("排序组与原格式导出", systemImage: "list.number")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(appearance.foreground)
            if version.hasSourceDocument {
                if let current = version.orderGroups.first(where: { $0.id == version.selectedOrderIndex }) {
                    Text("当前组 \(String(current.characterID)) · \(version.entries.count) 项已排序 · \(version.unassignedEntries.count) 项未加入")
                        .font(.caption).foregroundStyle(appearance.secondary)
                }
                if version.regexConflictCount > 0 {
                    Text("有 \(version.regexConflictCount) 条同编号正则在酒馆与 SPreset 中设置不同。选择优先列表后，另一份列表中独有的规则会接在末尾。导出保留原来的两份设置。")
                        .font(.caption).foregroundStyle(appearance.secondary)
                    Picker("优先使用的正则", selection: Binding(get: { version.prefersBoundRegex }, set: { switchRegex($0) })) {
                        Text("酒馆主列表").tag(false)
                        Text("SPreset 绑定").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .disabled(!canEdit || service == nil)
                    .accessibilityIdentifier("story.preset.regex.priority")
                }
                if canEdit {
                    Menu {
                        ForEach(version.orderGroups) { group in
                            let count = group.id == version.selectedOrderIndex ? version.entries.count : group.count
                            Button("组 \(String(group.characterID)) · \(count) 项") { switchOrder(group.id) }
                        }
                    } label: {
                        Label("选择提示词排序组", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .accessibilityIdentifier("story.preset.order.select")
                    Button { isOrdering = true } label: {
                        Label("调整顺序与未排序条目", systemImage: "list.bullet.indent")
                    }
                    .accessibilityIdentifier("story.preset.order.edit")
                    Text("同一预设的排序组共享提示词正文，各组的开关与顺序独立保存。切换后，使用这一预设的故事将采用所选组。")
                        .font(.caption).foregroundStyle(appearance.secondary)
                }
                if service != nil {
                    Button(action: export) {
                        Label("导出当前预设 JSON", systemImage: "square.and.arrow.up")
                    }
                    .accessibilityIdentifier("story.preset.export")
                    Text(version.removedConnectionSettings
                         ? "导出包含原有脚本与扩展，已移除识别出的连接设置。分享前请自行核对脚本和自定义字段。"
                         : "导出包含原有脚本与扩展。请在分享前检查脚本和自定义字段。")
                        .font(.caption).foregroundStyle(appearance.secondary)
                }
                if activeOperation != nil { ProgressView() }
                if let errorMessage { Text(errorMessage).font(.caption).foregroundStyle(appearance.sealAccent) }
            } else {
                Text("这是旧版快照。重新导入同一份原文件即可补全排序组和扩展，并保留已编辑条目。")
                    .font(.caption).foregroundStyle(appearance.secondary)
            }
        }
        .font(.subheadline)
        .tint(appearance.accent)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius))
        .disabled(activeOperation != nil)
        .sheet(isPresented: $isOrdering) {
            if let service {
                StoryPresetOrderSheet(version: version, service: service, onSave: onSave)
            }
        }
        .fileExporter(isPresented: $isExporting, document: document, contentType: .json,
                      defaultFilename: version.summary.name) { result in
            if case .failure = result { errorMessage = "导出失败，请检查目标位置后重试。" }
            document = nil
        }
        .onDisappear { activeOperation?.cancel(); activeOperation = nil }
    }

    private func switchRegex(_ preferBound: Bool) {
        guard let service, canEdit, activeOperation == nil, version.prefersBoundRegex != preferBound else { return }
        errorMessage = nil
        activeOperation = Task {
            defer { activeOperation = nil }
            do {
                let saved = try await service.chooseStoryPresetRegexBinding(preferBound, for: version)
                if !Task.isCancelled { onSave(saved) }
            } catch is CancellationError {
                return
            } catch { errorMessage = error.localizedDescription }
        }
    }

    private func switchOrder(_ index: Int) {
        guard let service, canEdit, activeOperation == nil else { return }
        errorMessage = nil
        activeOperation = Task {
            defer { activeOperation = nil }
            do {
                let saved = try await service.editStoryPreset(version, replacing: version, selectingOrder: index)
                if !Task.isCancelled { onSave(saved) }
            } catch is CancellationError {
                return
            } catch { errorMessage = error.localizedDescription }
        }
    }

    private func export() {
        guard let service, activeOperation == nil else { return }
        errorMessage = nil
        activeOperation = Task {
            defer { activeOperation = nil }
            do {
                let bytes = try await service.exportStoryPreset(version)
                guard !Task.isCancelled else { return }
                document = StoryPresetExportDocument(bytes)
                isExporting = true
            } catch is CancellationError {
                return
            } catch { errorMessage = "无法生成预设 JSON，请检查当前排序组。" }
        }
    }
}

@MainActor
private struct StoryPresetOrderSheet: View {
    let version: StoryPresetVersion
    let service: LibraryService
    let onSave: (StoryPresetVersion) -> Void
    @State private var draft: StoryPresetVersion
    @State private var isSaving = false
    @State private var errorMessage: String?
    @Environment(\.dismiss) private var dismiss

    init(version: StoryPresetVersion, service: LibraryService, onSave: @escaping (StoryPresetVersion) -> Void) {
        self.version = version
        self.service = service
        self.onSave = onSave
        _draft = State(initialValue: version)
    }

    var body: some View {
        NavigationStack {
            List {
                if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
                Section("拖动调整顺序，移出仍保留定义") {
                    ForEach(draft.entries, id: \.orderIdentifier) { item in
                        HStack {
                            Text(item.name.isEmpty ? item.identifier : item.name)
                            Spacer()
                            if item.isHistory {
                                if item.enabled {
                                    Label("历史", systemImage: "clock")
                                } else {
                                    Button("启用历史") {
                                        if let index = draft.entries.firstIndex(where: { $0.isHistory }) {
                                            draft.entries[index].enabled = true
                                        }
                                    }
                                    .buttonStyle(.borderless)
                                }
                            } else {
                                Button("移出") { draft.removeFromOrder(identifier: item.identifier) }
                                    .buttonStyle(.borderless)
                            }
                        }
                    }
                    .onMove { source, destination in draft.entries.move(fromOffsets: source, toOffset: destination) }
                }
                Section("未排序 · 加入后手动启用") {
                    ForEach(draft.unassignedEntries, id: \.orderIdentifier) { item in
                        Button {
                            draft.addToOrder(identifier: item.identifier)
                        } label: {
                            Label(item.name.isEmpty ? item.identifier : item.name, systemImage: "plus.circle")
                        }
                    }
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("提示词顺序")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存", action: save) }
            }
            .disabled(isSaving)
            .interactiveDismissDisabled(isSaving)
        }
    }

    private func save() {
        guard !isSaving else { return }
        isSaving = true
        Task {
            defer { isSaving = false }
            do {
                let saved = try await service.editStoryPreset(draft, replacing: version)
                onSave(saved)
                dismiss()
            } catch { errorMessage = error.localizedDescription }
        }
    }
}
