import Foundation
import ReaderDomain
import SwiftUI
import UIKit
import WebKit

/// Owned by one presentation. A suggested URL never starts a download.
struct StoryPluginWorkshopOffer: Identifiable {
    let id: UUID
    let suggestion: String
    let authorize: @MainActor () throws -> Void
    let recordSave: @MainActor () -> Void
    let complete: @MainActor (_ installed: Bool) -> Void
}

/// An anchor is a request for a local copy, never permission to choose its
/// destination. WebKit resolves its own Blob while the URL is still live.
@MainActor
final class StoryPluginFileExport: NSObject, ObservableObject, WKDownloadDelegate {
    enum Mode { case panel, appearance }
    let mode: Mode

    init(mode: Mode = .panel) {
        self.mode = mode
        super.init()
    }

    struct Offer: Identifiable {
        let id: UUID
        let url: URL
        let size: Int
    }

    private struct Request {
        let url: URL
        let stillPresented: @MainActor () -> Bool
    }

    @Published private(set) var workshop: StoryPluginWorkshopOffer?
    @Published private(set) var workshopSaved = 0
    @Published private(set) var offer: Offer?
    @Published private(set) var attempt: UUID?
    @Published private(set) var notice: String?
    private var request: Request?
    private var transfer: WKDownload?
    private var validation: Task<Void, Never>?
    private var temporaryFile: URL?
    private var expectedLength: Int64?

    static func accepts(url: URL, scheme: String, host: String, port: Int, packagePage: Bool = false) -> Bool {
        guard host == "localhost" else { return false }
        let prefixes: [String]
        if packagePage {
            guard scheme == StoryTavernBundleMount.scheme, port == 0 else { return false }
            prefixes = ["blob:" + StoryTavernBrowserRuntime.pageAddress(hasBundles: true)]
        } else {
            guard scheme == "https", port == 0 || port == 443 else { return false }
            prefixes = ["blob:https://localhost/", "blob:https://localhost:443/"]
        }
        let raw = url.absoluteString
        for prefix in prefixes where raw.hasPrefix(prefix) {
            let suffix = String(raw.dropFirst(prefix.count))
            guard let id = UUID(uuidString: suffix) else { return false }
            return id.uuidString.lowercased() == suffix.lowercased()
        }
        return false
    }

    static func filename(_ proposed: String, mime: String?, mode: Mode = .panel) -> String? {
        // Use only a local leaf. Direction controls and paths in the proposed
        // name must not disguise the suffix in the native confirmation.
        let leaf = proposed.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        var safe = ""
        let excluded = CharacterSet.controlCharacters.union(.newlines)
        for scalar in leaf.unicodeScalars where !excluded.contains(scalar) && scalar != ":" {
            safe.unicodeScalars.append(scalar)
        }
        let name = safe.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        let suffix = (name as NSString).pathExtension.lowercased()
        let content = mime?.lowercased().components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces)
        let allowed: Set<String> = mode == .appearance ? ["png", "json"] : ["html", "htm", "txt", "epub", "md", "json", "png"]
        let inferred: String?
        switch content {
        case "application/epub+zip": inferred = "epub"
        case "text/plain": inferred = "txt"
        case "text/html": inferred = "html"
        case "application/json", "text/json": inferred = "json"
        case "text/markdown", "text/x-markdown": inferred = "md"
        case "image/png": inferred = "png"
        case "application/zip":
            guard mode == .panel, suffix == "epub" else { return nil }
            inferred = "epub"
        case "application/octet-stream", "", nil: inferred = nil
        default: return nil
        }
        if allowed.contains(suffix) {
            guard inferred == nil || inferred == suffix || (inferred == "html" && suffix == "htm")
                    || (inferred == "txt" && ["md", "json"].contains(suffix)) else { return nil }
            return name
        }
        guard let inferred, allowed.contains(inferred), suffix.isEmpty else { return nil }
        return "扩展导出." + inferred
    }

    nonisolated static func validAppearanceData(_ data: Data, suffix: String) -> Bool {
        guard !Task.isCancelled else { return false }
        switch suffix.lowercased() {
        case "png":
            do {
                try StoryTavernCardParser.validatePNGStructure(data)
                return true
            } catch { return false }
        case "json":
            guard let decoded = try? JSONSerialization.jsonObject(with: data) else { return false }
            return decoded is [String: Any] || decoded is [Any]
        default: return false
        }
    }

    private nonisolated static func validateAppearanceFile(_ url: URL, size: Int) async -> Bool {
        guard !Task.isCancelled, let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              data.count == size else { return false }
        return validAppearanceData(data, suffix: url.pathExtension)
    }

    func policy(for action: WKNavigationAction, in web: WKWebView, packagePage: Bool = false,
                stillPresented: @escaping @MainActor () -> Bool) -> WKNavigationActionPolicy {
        guard action.shouldPerformDownload, action.sourceFrame.webView === web, stillPresented(),
              mode == .panel || action.sourceFrame.isMainFrame else { return .cancel }
        // Mounted package documents use a distinct origin. Their child frames
        // and opaque blob:null URLs cannot request a download on the host's behalf.
        if packagePage {
            guard mode == .panel, action.sourceFrame.isMainFrame else { return .cancel }
        }
        let source = action.sourceFrame.securityOrigin
        guard let url = action.request.url,
              Self.accepts(url: url, scheme: source.protocol, host: source.host, port: source.port,
                           packagePage: packagePage) else {
            notice = "仅支持本机扩展页生成的文件。"
            return .cancel
        }
        guard request == nil, workshop == nil else {
            notice = "请先完成或取消当前文件。"
            return .cancel
        }
        request = Request(url: url, stillPresented: stillPresented)
        attempt = UUID()
        notice = nil
        return .download
    }

    func adopt(_ download: WKDownload, from action: WKNavigationAction, in web: WKWebView) {
        guard let request, action.shouldPerformDownload,
              action.sourceFrame.webView === web, action.request.url == request.url,
              transfer == nil, temporaryFile == nil else {
            download.cancel { _ in }
            return
        }
        guard request.stillPresented() else {
            download.cancel { _ in }
            cancel()
            return
        }
        transfer = download
        download.delegate = self
    }

    func download(_ download: WKDownload, willPerformHTTPRedirection response: HTTPURLResponse,
                  newRequest request: URLRequest) async -> WKDownload.RedirectPolicy { .cancel }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String) async -> URL? {
        guard transfer === download, temporaryFile == nil else { return nil }
        guard let request, request.stillPresented(), response.url == request.url,
              let filename = Self.filename(suggestedFilename, mime: response.mimeType, mode: mode) else {
            transfer = nil
            finish(message: mode == .appearance ? "美化工具只接受 PNG 和 JSON 文件。" : "文件不可用或格式不支持，请重新导出。")
            return nil
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let target = directory.appendingPathComponent(filename, isDirectory: false)
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                    attributes: [.protectionKey: FileProtectionType.complete])
        } catch {
            transfer = nil
            finish(message: "无法准备临时文件，请检查可用空间。")
            return nil
        }
        temporaryFile = target
        expectedLength = response.expectedContentLength
        return target
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard transfer === download else { return }
        transfer = nil
        guard let id = attempt, request?.stillPresented() == true, let file = temporaryFile,
              let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink == false, let size = info.fileSize,
              let expectedLength, expectedLength < 0 || Int64(size) == expectedLength else {
            finish(message: "没有收到完整文件，未导出。")
            return
        }
        if mode == .appearance {
            validation = Task { @MainActor [weak self] in
                let valid = await Self.validateAppearanceFile(file, size: size)
                guard !Task.isCancelled, let self, self.attempt == id, self.temporaryFile == file else { return }
                self.validation = nil
                guard self.request?.stillPresented() == true else { self.cancel(); return }
                guard valid else {
                    self.finish(message: "文件内容与 PNG 或 JSON 格式不符，未导出。")
                    return
                }
                self.offer = Offer(id: id, url: file, size: size)
            }
        } else {
            offer = Offer(id: id, url: file, size: size)
        }
    }

    func download(_ download: WKDownload, didFailWithError error: any Error, resumeData: Data?) {
        guard transfer === download else { return }
        transfer = nil
        finish(message: "扩展文件接收失败，请在当前面板重新导出。")
    }

    func maySave(_ id: UUID) -> Bool {
        guard offer?.id == id, attempt == id else { return false }
        guard request?.stillPresented() == true else { cancel(); return false }
        return true
    }

    func resolve(_ id: UUID, saved: Bool) {
        guard attempt == id else { return }
        finish(message: saved ? "已保存文件副本。" : "已取消导出。")
    }

    func presentWorkshop(suggestion: String, authorize: @escaping @MainActor () throws -> Void,
                         completion: @escaping @MainActor (Bool) -> Void) throws {
        guard request == nil, attempt == nil, workshop == nil else { throw StoryPluginCommandIssue.busy }
        try authorize()
        let id = UUID()
        workshopSaved = 0
        workshop = StoryPluginWorkshopOffer(id: id, suggestion: suggestion, authorize: { [weak self] in
            guard self?.workshop?.id == id else { throw StoryPluginCommandIssue.changed }
            try authorize()
        }, recordSave: { [weak self] in
            // Replacing an enabled script retires this page immediately. The
            // receipt belongs to the native sheet, never to that stale script.
            guard let self, self.workshop?.id == id else { return }
            self.workshopSaved += 1
        }, complete: { [weak self] installed in
            guard let self, self.workshop?.id == id else { return }
            self.workshop = nil
            completion(installed)
        })
    }

    func cancel() {
        workshop?.complete(false)
        finish(message: nil)
    }

    private func finish(message: String?) {
        validation?.cancel()
        validation = nil
        request = nil
        attempt = nil
        offer = nil
        notice = message
        let current = transfer
        transfer = nil
        current?.delegate = nil
        let directory = temporaryFile?.deletingLastPathComponent()
        temporaryFile = nil
        expectedLength = nil
        if let current {
            current.cancel { _ in
                if let directory { try? FileManager.default.removeItem(at: directory) }
            }
        } else if let directory {
            try? FileManager.default.removeItem(at: directory)
        }
    }
}

@MainActor
struct StoryPluginFileExportBar: View {
    @ObservedObject var files: StoryPluginFileExport

    var body: some View {
        if let offer = files.offer {
            Confirmation(offer: offer, files: files).id(offer.id)
        } else if let id = files.attempt {
            HStack {
                ProgressView()
                Text("正在接收扩展文件…")
                Spacer()
                Button("取消") { files.resolve(id, saved: false) }
            }
            .padding()
        }
        if files.workshopSaved > 0, files.workshop == nil {
            Label("已保存到插件工坊。请在工坊查看并启用新插件。", systemImage: "checkmark.circle")
                .font(.callout)
                .padding(.horizontal)
                .accessibilityIdentifier("story.host.workshop.receipt")
        }
        if let notice = files.notice {
            Text(notice).font(.caption).padding(.horizontal)
        }
    }

    private struct Confirmation: View {
        let offer: StoryPluginFileExport.Offer
        let files: StoryPluginFileExport
        @State private var choosing = false

        var body: some View {
            VStack(alignment: .leading, spacing: 6) {
                Text(offer.url.lastPathComponent).font(.headline).lineLimit(2).truncationMode(.middle)
                Text("扩展生成的文件，\(offer.size) 字节。可能含私人对话或可执行内容，请确认来源后保存。阅境不会打开它。")
                    .font(.caption)
                HStack {
                    Button("取消") { files.resolve(offer.id, saved: false) }
                    Spacer()
                    Button("选择保存位置") {
                        if files.maySave(offer.id) { choosing = true }
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding()
            .sheet(isPresented: $choosing, onDismiss: { files.resolve(offer.id, saved: false) }) {
                Destination(file: offer.url) { saved in
                    choosing = false
                    files.resolve(offer.id, saved: saved)
                }
            }
        }
    }

    private struct Destination: UIViewControllerRepresentable {
        let file: URL
        let completion: @MainActor (Bool) -> Void

        func makeCoordinator() -> Coordinator { Coordinator(completion: completion) }
        func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
            let controller = UIDocumentPickerViewController(forExporting: [file], asCopy: true)
            controller.delegate = context.coordinator
            return controller
        }
        func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

        @MainActor final class Coordinator: NSObject, UIDocumentPickerDelegate {
            let completion: @MainActor (Bool) -> Void
            init(completion: @escaping @MainActor (Bool) -> Void) { self.completion = completion }
            func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
                completion(!urls.isEmpty)
            }
            func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { completion(false) }
        }
    }
}
