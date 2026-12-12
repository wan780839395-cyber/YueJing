import ReaderDomain
import SwiftUI
import UniformTypeIdentifiers

private struct StoryQuickReplyFile: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let file = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        data = file
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

@MainActor
struct StoryQuickReplyExportView: View {
    let library: [StoryQuickAction]
    @Environment(\.dismiss) private var dismiss
    @State private var selection = ""
    @State private var name = ""
    @State private var extra = false
    @State private var plan: StoryQuickReplySetExport?
    @State private var file: StoryQuickReplyFile?
    @State private var exporting = false
    @State private var failure: String?
    private var labels: [String] { StoryQuickReplySetConfiguration.installed(in: library).setList.map(\.set) }

    var body: some View {
        NavigationStack {
            Form {
                Section("选择集合") {
                    Picker("原集合", selection: $selection) {
                        ForEach(labels, id: \.self) { key in
                            Text(key.isEmpty ? "未命名集合" : key).tag(key)
                        }
                    }
                    TextField("导出名称", text: $name)
                    Toggle("一并保留未知扩展字段", isOn: $extra)
                }
                Section {
                    Text("文件包含完整按钮脚本、隐藏项与作者的触发设置，导入其他应用后可能自动执行。脚本或自定义字段里可能有私人内容，请在分享前检查。")
                    Text("不附带阅境的执行许可、讲者关联或当前聊天变量。另取集合名时，脚本内写死的名称会保持原样。")
                }.font(.footnote)
                if let plan {
                    Section("导出核对") {
                        LabeledContent("按钮", value: "\(plan.count)")
                        LabeledContent("声明了触发条件", value: "\(plan.automatic)")
                        if plan.repairedIDs != 0 { Text("已为 \(plan.repairedIDs) 个缺失或重复的编号分配新编号。") }
                        if plan.mixedSettings {
                            Text("同名集合里有不同的配置。导出将按第一条的发送与插入选项合并，原件不变。")
                        }
                        DisclosureGroup("查看 JSON") {
                            Text(String(decoding: plan.data, as: UTF8.self))
                                .font(.caption.monospaced()).textSelection(.enabled)
                        }
                        Button("保存 V2 JSON") {
                            file = StoryQuickReplyFile(data: plan.data)
                            exporting = true
                        }
                    }
                } else {
                    Button("生成导出预览") { build() }.disabled(name.allSatisfy(\.isWhitespace))
                }
                if let failure { Text(failure).foregroundStyle(.secondary) }
            }
            .navigationTitle("导出快捷回复")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
            }
        }
        .onAppear {
            if name.isEmpty { selection = labels.first ?? ""; name = selection }
        }
        .onChange(of: selection) { value in name = value; reset() }
        .onChange(of: name) { _ in reset() }
        .onChange(of: extra) { _ in reset() }
        .onChange(of: library) { _ in reset() }
        .fileExporter(isPresented: $exporting, document: file, contentType: .json, defaultFilename: "quick-replies") { result in
            switch result {
            case .success: dismiss()
            case .failure: failure = "没有保存文件，原集合不受影响。"
            }
        }
    }

    private func reset() { plan = nil; failure = nil }
    private func build() {
        do {
            plan = try StoryQuickAction.exportQuickReplySet(selection, from: library, as: name, includingExtensions: extra)
            failure = nil
        } catch { failure = "无法复原所选按钮，请检查导入文件和集合名称。" }
    }
}
