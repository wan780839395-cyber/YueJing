import SwiftUI
import WebKit

/// No card or session arguments. Input files are selected from the page's
/// own standard file controls only after a separate, one-time native review.
@MainActor
struct StoryOfflineBuilderView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var picker = StoryDocumentPickerHandoff()
    @StateObject private var host = StoryOfflineBuilderHost()
    @State private var file: StoryOfflineBuilderDocument?
    @State private var trusted = false
    @State private var message: String?
    @State private var operation: Task<Void, Never>?
    @State private var attempt: UUID?

    var body: some View {
        NavigationStack {
            Group {
                if let web = host.webView {
                    VStack(spacing: 6) {
                        Text("本机工具 · 页面由所选文件提供")
                            .font(.caption.weight(.semibold))
                        StoryOfflineBuilderPage(web: web)
                            .id(ObjectIdentifier(web))
                            .overlay { if host.loading { ProgressView("正在打开…") } }
                        StoryPluginFileExportBar(files: host.files)
                    }
                } else if host.loading {
                    ProgressView("正在准备离线限制…")
                } else {
                    review
                }
            }
            .navigationTitle("独立 HTML 构建器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { stop(); dismiss() }
                }
                if host.webView != nil || host.loading {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("结束运行") { stop() }
                            .accessibilityIdentifier("story.card.builder.stop")
                    }
                }
            }
        }
        .sheet(item: $picker.pickerAttempt, onDismiss: { picker.handleSheetDismissed() }) { attempt in
            StoryDocumentFilePicker(attempt: attempt, coordinator: picker.coordinator(for: attempt))
        }
        .onChange(of: scenePhase) { state in
            if state == .background, host.webView != nil || host.loading || operation != nil {
                stop()
                message = "进入后台后已关闭工具。再次运行请重新选择文件。"
            }
        }
        .onDisappear { picker.reset(); stop() }
    }

    private var review: some View {
        Form {
            Section {
                Button { choose() } label: {
                    Label(file == nil ? "选择 HTML 构建器" : "重新选择 HTML", systemImage: "doc")
                }
                .accessibilityIdentifier("story.card.builder.select")
                if operation != nil { ProgressView("正在读取本机文件…") }
                if let file {
                    Text(verbatim: file.name).lineLimit(3)
                    Text("本机副本 · \(file.bytes) 字节 · 尚未运行").font(.footnote)
                }
                if let issue = message ?? host.problem { Text(issue).foregroundStyle(.secondary) }
            } footer: {
                Text("想只取数据、不运行网页时，请关闭此页，选择角色卡菜单中的「用美化包生成新版（静态）」。")
            }
            Section("开始前请核对来源") {
                Text("本次会运行所选 HTML 中的脚本。网页可能读取你在页面中选择的文件和输入的内容，也可能生成含代码的文件。请勿输入密钥。")
                Text("阅境不会把当前角色卡、聊天、模型配置或账号交给它。请在页面里点选文件，使用系统选择器指定要处理的卡。")
                Text("使用独立的临时网页存储。限制联网资源、页面跳转、子页及弹窗，需要外部资源或特殊接口的工具可能无法使用。这些限制不能保证任意来源的代码安全。")
                Text("只接收本页生成的 PNG 或 JSON 下载。请核对文件后选择新位置保存副本。不会自动写回卡库。关闭或进入后台会丢弃未保存的结果。")
            }
            .font(.subheadline)
            if let file {
                Section {
                    Toggle("我信任这份文件，仅本次允许运行", isOn: $trusted)
                        .accessibilityIdentifier("story.card.builder.trust")
                    Button("运行所选构建器") { launch(file) }
                        .disabled(!trusted || scenePhase != .active)
                        .accessibilityIdentifier("story.card.builder.launch")
                }
            }
        }
        .disabled(operation != nil || picker.isPresenting)
    }

    private func choose() {
        stop()
        picker.present(kind: .characterCard, allowedExtensions: ["html", "htm"]) { _, outcome in
            switch outcome {
            case .cancelled: break
            case .unsupported: message = "请选择 HTML 或 HTM 构建器。"
            case .unavailable: message = "未取得可读文件。请先下载到本机。"
            case .selected(let url): inspect(url)
            }
        }
    }

    private func inspect(_ url: URL) {
        let token = UUID()
        attempt = token
        operation = Task {
            defer { if attempt == token { operation = nil } }
            do {
                let snapshot = try await StoryOfflineBuilderDocument.read(url)
                guard attempt == token, !Task.isCancelled else { return }
                file = snapshot
            } catch {
                guard attempt == token, !Task.isCancelled else { return }
                message = "未读取到有效的 UTF‑8 HTML 文件。未打开网页。"
            }
        }
    }

    private func launch(_ selected: StoryOfflineBuilderDocument) {
        guard trusted, scenePhase == .active, operation == nil, file?.id == selected.id else { return }
        let token = UUID()
        attempt = token
        trusted = false
        file = nil
        message = nil
        operation = Task {
            guard !Task.isCancelled, attempt == token else { return }
            await host.open(selected)
            if attempt == token { operation = nil }
        }
    }

    private func stop() {
        attempt = nil
        operation?.cancel()
        operation = nil
        host.close()
        trusted = false
        file = nil
        message = nil
    }
}

private struct StoryOfflineBuilderPage: UIViewRepresentable {
    let web: WKWebView
    func makeUIView(context: Context) -> WKWebView { web }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
