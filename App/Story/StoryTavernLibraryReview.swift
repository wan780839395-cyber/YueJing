import Foundation
import ReaderDomain
import SwiftUI

@MainActor
struct StoryTavernLibraryReview: View {
    let file: StoryTavernPackageFile
    let install: (StoryTavernLibrary.File, StoryTavernLibrary) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var symbol = ""
    @State private var style = StoryTavernLibrary.Style.classic
    @State private var source: StoryTavernLibrary.File?
    @State private var problem: String?
    @State private var replacing = false

    private var library: StoryTavernLibrary? {
        try? StoryTavernLibrary(name: name, style: style, symbol: symbol)
    }

    private var prior: StoryTavernPackageFile.Target? {
        library.flatMap { file.installed[$0.id] }
    }

    var body: some View {
        NavigationStack {
            StoryWorkshopReviewList { appearance in
                Section("本机文件") {
                    HStack(spacing: 12) {
                        YueSeal(systemImage: "shippingbox", appearance: appearance, selected: source != nil)
                        Text(verbatim: file.url.lastPathComponent)
                            .font(.headline).fixedSize(horizontal: false, vertical: true)
                    }
                    if let source {
                        LabeledContent("大小", value: "\(source.data.count) 字节")
                        Text("SHA-256 · " + source.digest)
                            .font(.caption.monospaced()).textSelection(.enabled)
                        NavigationLink("核对共享库原文") {
                            StoryWorkshopSourceText(title: "共享库原文", source: .bytes(source.data))
                        }
                    } else if problem == nil { ProgressView("读取单文件库…") }
                }
                Section {
                    Menu("从常用库名选择") {
                        ForEach(StoryTavernLibrary.suggestions, id: \.self) { key in
                            Button(key) { name = key; symbol = "" }
                        }
                    }
                    TextField("共享库名，如 DOMPurify", text: $name)
                        .autocorrectionDisabled().textInputAutocapitalization(.never)
                    Picker("文件提供方式", selection: $style) {
                        Text("浏览器全局变量 / UMD").tag(StoryTavernLibrary.Style.classic)
                        Text("ES 模块默认导出").tag(StoryTavernLibrary.Style.defaultExport)
                        Text("ES 模块具名导出").tag(StoryTavernLibrary.Style.namedExport)
                        Text("ES 模块全部导出").tag(StoryTavernLibrary.Style.namespace)
                    }
                    if style == .classic || style == .namedExport {
                        TextField(style == .classic ? "脚本提供的全局变量名（可选）" : "模块内的导出名（可选）", text: $symbol)
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                    }
                    if let library {
                        if let output = library.symbol {
                            Text(style == .classic ? "查找 window." + output : "查找具名导出 " + output)
                        }
                        Text("共享为 SillyTavern.libs." + library.name)
                            .font(.callout.monospaced()).textSelection(.enabled)
                    } else {
                        Text("名称须为单个标识符，可用英文字母、数字、下划线和 $，不能以数字开头。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                } header: {
                    Text("按作者说明核对导出方式和大小写")
                } footer: {
                    Text("适合浏览器单文件版。需要相对模块或资源的扩展请使用 ZIP。此处只读取文件，实际导出要等剧场加载后确认。")
                }
                Section {
                    if let prior {
                        Text("已有「\(prior.name)」。更换版本后要重新启用，可从列表恢复上一版。")
                    }
                    Text("启用后会在剧场的常驻网页里先于扩展运行，可访问与扩展相同的聊天和网页接口。只使用你信任的来源。")
                    if let problem { Text(problem).foregroundStyle(.red) }
                    Button(prior == nil ? "保存到工坊，暂不启用" : "核对并更新") {
                        if prior != nil { replacing = true }
                        else { save() }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(library == nil || source == nil || problem != nil)
                    .accessibilityIdentifier("story.tavern.library.save")
                    .confirmationDialog("更新同名共享库？", isPresented: $replacing, titleVisibility: .visible) {
                        Button("更新") { save() }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("依赖这份库的扩展会在下次加载时使用新版。完全相同的版本保留当前启用状态。")
                    }
                }
            }
            .navigationTitle("核对共享库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
            }
            .task(id: file.id) {
                // Popping the source viewer must keep the reviewed bytes and
                // the user's export name and module type for this file.
                guard source == nil else { return }
                name = StoryTavernLibrary.suggestedName(for: file.url.lastPathComponent) ?? ""
                style = file.url.pathExtension.lowercased() == "mjs" ? .defaultExport : .classic
                do {
                    let value = try await StoryTavernLibrary.File.read(file.url)
                    try Task.checkCancellation()
                    source = value
                } catch {
                    if !Task.isCancelled { problem = error.localizedDescription }
                }
            }
        }
    }

    private func save() {
        guard let source, let library else { return }
        do {
            try file.checkTarget(library.id)
            try install(source, library)
            dismiss()
        } catch { problem = error.localizedDescription }
    }
}
