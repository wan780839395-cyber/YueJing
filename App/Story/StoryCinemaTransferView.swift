import Foundation
import ReaderDomain
import SwiftUI
import UniformTypeIdentifiers

private struct StoryCinemaDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

private struct StoryCinemaImport: Identifiable, Sendable {
    let id = UUID()
    let preset: StoryCinemaPreset

    static func read(_ url: URL) async throws -> Self {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let item = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard item.isRegularFile == true, item.isSymbolicLink != true else { throw CocoaError(.fileReadCorruptFile) }
        let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
        try Task.checkCancellation()
        return try .init(preset: StoryCinemaPreset.decode(bytes))
    }
}

@MainActor
struct StoryCinemaTransferView: View {
    let appearance: LibraryAppearance
    let applied: () -> Void
    @StateObject private var picker = StoryDocumentPickerHandoff()
    @State private var selection = Set(StoryCinemaModule.allCases)
    @State private var document: StoryCinemaDocument?
    @State private var exporting = false
    @State private var pending: StoryCinemaImport?
    @State private var message: String?
    @State private var reading = false
    @State private var importTask: Task<Void, Never>?

    var body: some View {
        List {
            Section {
                Button { choose() } label: {
                    Label("从文件导入", systemImage: "square.and.arrow.down")
                }
                .disabled(reading || picker.isPresenting)
                .accessibilityIdentifier("story.cinema.import")
                if reading { ProgressView("正在读取导演预设") }
                if let message { Text(message).font(.footnote).foregroundStyle(appearance.secondary) }
            } footer: {
                Text("导入前可逐项检查，只应用勾选的模块。不会改动自动发送权限、模型或请求预算。")
            }
            .listRowBackground(appearance.surface)
            Section {
                Button(selection.count == StoryCinemaModule.allCases.count ? "清空选择" : "全选") {
                    selection = selection.count == StoryCinemaModule.allCases.count ? [] : Set(StoryCinemaModule.allCases)
                }
                StoryCinemaModuleChecklist(selection: $selection, preview: nil)
                Button { exportSelection() } label: {
                    Label("导出 \(selection.count) 个模块", systemImage: "square.and.arrow.up")
                }
                .disabled(selection.isEmpty)
                .accessibilityIdentifier("story.cinema.export")
            } header: {
                Text("选择要分享的内容")
            } footer: {
                Text("包括勾选模块的自定义文字和画风。请先检查私人设定。不会导出剧情、地点档案、人物、图片或密钥。")
            }
            .listRowBackground(appearance.surface)
        }
        .storyToolSurface(appearance)
        .tint(appearance.accent)
        .navigationTitle("分享导演预设")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $picker.pickerAttempt, onDismiss: { picker.handleSheetDismissed() }) { attempt in
            StoryDocumentFilePicker(attempt: attempt, coordinator: picker.coordinator(for: attempt))
        }
        .sheet(item: $pending) { item in
            StoryCinemaImportReview(item, appearance: appearance) { chosen in apply(item, chosen) }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: .json,
                      defaultFilename: "阅境电影导演") { result in
            switch result {
            case .success: message = "导演预设已保存到文件。"
            case .failure(let error):
                if (error as NSError).code != CocoaError.userCancelled.rawValue { message = "无法保存到所选位置。" }
            }
            document = nil
        }
        .onDisappear { picker.reset(); importTask?.cancel() }
    }

    private func exportSelection() {
        do {
            let data = try StoryCinemaPreset.export(selection)
            document = .init(data: data)
            exporting = true
        } catch { message = "导演预设未能导出。" }
    }

    private func choose() {
        picker.present(kind: .presetJSON, allowedExtensions: ["json"]) { _, outcome in
            switch outcome {
            case .cancelled: return
            case .unsupported, .unavailable: message = "请选择可读取的导演预设 JSON。"
            case .selected(let url):
                reading = true
                message = nil
                importTask = Task { @MainActor in
                    defer { reading = false }
                    do {
                        let item = try await StoryCinemaImport.read(url)
                        if !Task.isCancelled { pending = item }
                    } catch {
                        if !Task.isCancelled { message = "文件无法读取或预设版本不兼容。原设置已保留。" }
                    }
                }
            }
        }
    }

    private func apply(_ item: StoryCinemaImport, _ chosen: Set<StoryCinemaModule>) {
        do {
            try item.preset.apply(including: chosen)
            applied()
            message = "已应用 \(chosen.count) 个模块，其余设置保持原样。"
        } catch { message = "未能应用这份预设。原设置已保留。" }
    }
}

@MainActor
private struct StoryCinemaModuleChecklist: View {
    @Binding var selection: Set<StoryCinemaModule>
    let preview: StoryCinemaPreset?

    var body: some View {
        ForEach(preview?.modules ?? StoryCinemaModule.allCases) { module in
            Toggle(isOn: Binding(get: { selection.contains(module) }, set: { included in
                if included { selection.insert(module) } else { selection.remove(module) }
            })) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(module.title)
                    if let preview {
                        Text(preview.summary(for: module))
                            .font(.footnote).foregroundStyle(.secondary)
                            .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

@MainActor
private struct StoryCinemaImportReview: View {
    let item: StoryCinemaImport
    let appearance: LibraryAppearance
    let apply: (Set<StoryCinemaModule>) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<StoryCinemaModule>

    init(_ item: StoryCinemaImport, appearance: LibraryAppearance, apply: @escaping (Set<StoryCinemaModule>) -> Void) {
        self.item = item
        self.appearance = appearance
        self.apply = apply
        _selected = State(initialValue: Set(item.preset.modules))
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    StoryCinemaModuleChecklist(selection: $selected, preview: item.preset)
                } footer: {
                    Text("应用后将替换勾选项的创作偏好。自定义文字可能会用于之后的模型请求。")
                }
                .listRowBackground(appearance.surface)
            }
            .storyToolSurface(appearance)
            .tint(appearance.accent)
            .navigationTitle("检查导演预设")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("应用所选") { apply(selected); dismiss() }.disabled(selected.isEmpty)
                }
            }
        }
    }
}
