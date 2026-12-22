import Foundation
import ReaderDomain
import SwiftUI
import UniformTypeIdentifiers

private struct StoryWorldDocument: FileDocument, Sendable {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data
    init(_ data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let bytes = configuration.file.regularFileContents else { throw StoryTaskProblem.unsupported }
        data = bytes
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { .init(regularFileWithContents:data) }

    static func read(_ url: URL) async throws -> StoryWorldPackage {
        try Task.checkCancellation()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let bytes = try Data(contentsOf:url)
        try Task.checkCancellation()
        return try StoryWorldPackage(data:bytes)
    }

    static func prepare(_ settings: StoryWorldSettings, _ modules: Set<StoryWorldSettings.Module>,
                        cinema: Bool) async throws -> Self {
        try Task.checkCancellation()
        return try Self(StoryWorldPackage.export(settings,modules:modules,includeCinema:cinema))
    }

    static func apply(_ package: StoryWorldPackage, to settings: StoryWorldSettings,
                      modules: Set<StoryWorldSettings.Module>, cinema: Bool) async throws -> StoryWorldSettings {
        try package.applying(to:settings,modules:modules,includeCinema:cinema)
    }
}

struct StoryWorldTransfer: View {
    @Binding var settings: StoryWorldSettings
    let appearance: LibraryAppearance
    @StateObject private var picker = StoryDocumentPickerHandoff()
    @State private var modules = Set(StoryWorldSettings.Module.allCases)
    @State private var cinema = true
    @State private var draft: StoryWorldDocument?
    @State private var sending = false
    @State private var loaded: StoryWorldPackage?
    @State private var message: String?
    @State private var processing: Task<Void,Never>?
    @State private var progress = ""

    var body: some View {
        List {
            Section {
                Button { choose() } label: { Label("选择 JSON 文件",systemImage:"square.and.arrow.down") }
                    .disabled(processing != nil || picker.isPresenting || sending)
                    .accessibilityIdentifier("story.world.import")
                if processing != nil { ProgressView(progress) }
                if let message { Text(message).font(.footnote).foregroundStyle(appearance.secondary) }
            } footer: { Text("先预览内容，再决定应用哪些模块。原有的模型绑定、预算与自动请求开关保持不变。") }
            .listRowBackground(appearance.surface)
            Section {
                StoryWorldSelection(modules:$modules,cinema:$cinema)
                    .disabled(processing != nil)
                Button { export() } label: { Label("导出所选方案",systemImage:"square.and.arrow.up") }
                    .disabled((modules.isEmpty && !cinema) || processing != nil || picker.isPresenting || sending)
                    .accessibilityIdentifier("story.world.export")
            } header: { Text("组合分享") }
              footer: { Text("包括自定义提示和提取规则。请先检查这些文字中的私人设定。不会包含故事、相册、角色档案或密钥。") }
              .listRowBackground(appearance.surface)
        }
        .storyToolSurface(appearance)
        .tint(appearance.accent)
        .navigationTitle("分享方案")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item:$picker.pickerAttempt,onDismiss:{ picker.handleSheetDismissed() }) { attempt in
            StoryDocumentFilePicker(attempt:attempt,coordinator:picker.coordinator(for:attempt))
        }
        .sheet(item:$loaded) { package in
            StoryWorldPackageReview(package:package) { chosen, importCinema in
                settings = try await StoryWorldDocument.apply(package,to:settings,modules:chosen,cinema:importCinema)
                if importCinema { StoryImageStyleObservableStore.shared.reload() }
                message = "所选设置已经更新。"
            }
        }
        .fileExporter(isPresented:$sending,document:draft,contentType:.json,defaultFilename:"阅境创作方案") { result in
            draft = nil
            if case .failure = result { message = "文件未能保存。" }
        }
        .onDisappear { processing?.cancel() }
    }

    private func choose() {
        guard processing == nil else { return }
        message = nil
        picker.present(kind:.presetJSON,allowedExtensions:["json"]) { _, result in
            switch result {
            case .cancelled: break
            case .unsupported,.unavailable: message = "请选择可读取的 JSON 方案。"
            case .selected(let url):
                progress = "检查预设"
                processing = Task { @MainActor in
                    defer { processing = nil }
                    do {
                        let package = try await StoryWorldDocument.read(url)
                        if !Task.isCancelled { loaded = package }
                    } catch {
                        if !Task.isCancelled { message = "不能识别这份方案，原有设置已保留。" }
                    }
                }
            }
        }
    }

    private func export() {
        guard processing == nil else { return }
        message = nil
        progress = "准备分享方案"
        processing = Task { @MainActor in
            defer { processing = nil }
            do {
                let document = try await StoryWorldDocument.prepare(settings,modules,cinema:cinema)
                guard !Task.isCancelled else { return }
                draft = document
                sending = true
            } catch {
                if !Task.isCancelled { message = "未能导出所选的方案。" }
            }
        }
    }
}

private struct StoryWorldSelection: View {
    @Binding var modules: Set<StoryWorldSettings.Module>
    @Binding var cinema: Bool
    var available = Set(StoryWorldSettings.Module.allCases)
    var includesCinema = true

    var body: some View {
        ForEach(StoryWorldSettings.Module.allCases,id:\.self) { module in
            if available.contains(module) {
                Toggle(module.title,isOn:Binding(get:{ modules.contains(module) },set:{ value in
                    if value { modules.insert(module) } else { modules.remove(module) }
                }))
            }
        }
        if includesCinema { Toggle("导演与画风",isOn:$cinema) }
    }
}

private struct StoryWorldPackageReview: View {
    let package: StoryWorldPackage
    let apply: @MainActor (Set<StoryWorldSettings.Module>,Bool) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var modules: Set<StoryWorldSettings.Module>
    @State private var cinema: Bool
    @State private var message: String?
    @State private var applying = false

    init(package: StoryWorldPackage, apply: @escaping @MainActor (Set<StoryWorldSettings.Module>,Bool) async throws -> Void) {
        self.package = package
        self.apply = apply
        _modules = State(initialValue:package.modules)
        _cinema = State(initialValue:package.cinema != nil)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    StoryWorldSelection(modules:$modules,cinema:$cinema,available:package.modules,includesCinema:package.cinema != nil)
                } footer: { Text("自定义指令与变量路径会影响已启用的辅助功能。确认只使用你信任且适合本局的公开资料。") }
                Section("文件内容") {
                    NavigationLink {
                        StoryWorkshopSourceText(title:"方案文件", source:.bytes(package.data))
                    } label: { Label("查看并搜索 JSON 原文",systemImage:"doc.text.magnifyingglass") }
                }
                if applying {
                    ProgressView("正在应用方案")
                }
                if let message { Text(message) }
            }
            .disabled(applying)
            .navigationTitle("预览方案")
            .toolbar {
                ToolbarItem(placement:.cancellationAction) { Button("返回") { dismiss() }.disabled(applying) }
                ToolbarItem(placement:.confirmationAction) {
                    Button("应用") { commit() }.disabled(applying || (modules.isEmpty && !cinema))
                }
            }
        }
        .interactiveDismissDisabled(applying)
    }

    private func commit() {
        guard !applying else { return }
        applying = true
        Task { @MainActor in
            defer { applying = false }
            do { try await apply(modules,cinema); dismiss() }
            catch { message = "暂时无法应用所选方案。" }
        }
    }
}
