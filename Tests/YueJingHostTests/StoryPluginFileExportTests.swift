import Foundation
import Testing
import UIKit
import WebKit
@testable import YueJing

/// Only synthetic in-memory documents. No installed extension or real file
/// provider is involved and the destination picker is never opened.
@MainActor
@Suite(.serialized)
struct StoryPluginFileExportTests {
    @Test func onlyLocalBlobDownloadsAndSafeChatFilenamesAreEligible() throws {
        let token = UUID().uuidString
        let blob = try #require(URL(string: "blob:https://localhost/" + token))
        #expect(StoryPluginFileExport.accepts(url: blob, scheme: "https", host: "localhost", port: 0))
        #expect(!StoryPluginFileExport.accepts(url: blob, scheme: "https", host: "remote.invalid", port: 443))
        #expect(!StoryPluginFileExport.accepts(url: blob, scheme: "https", host: "localhost", port: 8080))
        #expect(!StoryPluginFileExport.accepts(url: blob, scheme: "http", host: "localhost", port: 0))
        let mounted = try #require(URL(string: "blob:yuejing-st://localhost/" + token))
        #expect(StoryPluginFileExport.accepts(url: mounted, scheme: "yuejing-st", host: "localhost",
                                              port: 0, packagePage: true))
        #expect(!StoryPluginFileExport.accepts(url: mounted, scheme: "yuejing-st", host: "localhost", port: 0))
        #expect(!StoryPluginFileExport.accepts(url: mounted, scheme: "yuejing-st", host: "bundle",
                                               port: 0, packagePage: true))
        #expect(!StoryPluginFileExport.accepts(url: mounted, scheme: "yuejing-st", host: "localhost",
                                               port: 443, packagePage: true))
        for prefix in ["blob:null/", "blob:https://localhost/", "blob:yuejing-st://bundle/",
                       "blob:yuejing-st://localhost@remote.invalid/", "blob:yuejing-st://localhost/other/"] {
            let other = try #require(URL(string: prefix + token))
            #expect(!StoryPluginFileExport.accepts(url: other, scheme: "yuejing-st", host: "localhost",
                                                   port: 0, packagePage: true))
        }
        for other in ["blob:null/", "blob:https://remote.invalid/", "blob:https://localhost@remote.invalid/",
                      "https://localhost/", "blob:https://localhost/folder/", "file:///"] {
            let url = try #require(URL(string: other + token))
            #expect(!StoryPluginFileExport.accepts(url: url, scheme: "https", host: "localhost", port: 443))
        }
        #expect(StoryPluginFileExport.filename("../../子目录\\雨夜.txt", mime: "text/plain;charset=utf-8") == "雨夜.txt")
        #expect(StoryPluginFileExport.filename("夜\u{202e}谈.HTML", mime: "text/html") == "夜谈.HTML")
        #expect(StoryPluginFileExport.filename("下载", mime: "application/epub+zip") == "扩展导出.epub")
        #expect(StoryPluginFileExport.filename("片段.md", mime: "text/plain") == "片段.md")
        #expect(StoryPluginFileExport.filename("配置.json", mime: "application/json") == "配置.json")
        #expect(StoryPluginFileExport.filename("人物.png", mime: "image/png") == "人物.png")
        #expect(StoryPluginFileExport.filename("主题.png", mime: "image/png", mode: .appearance) == "主题.png")
        #expect(StoryPluginFileExport.filename("主题.json", mime: "text/plain", mode: .appearance) == "主题.json")
        #expect(StoryPluginFileExport.filename("书.epub", mime: "application/zip") == "书.epub")
        for suffix in ["png", "json"] {
            let leaf = "主题." + suffix
            #expect(StoryPluginFileExport.filename(leaf, mime: "Application/Zip; charset=utf-8", mode: .appearance) == nil)
            #expect(StoryPluginFileExport.filename(leaf, mime: "application/octet-stream", mode: .appearance) == leaf)
            #expect(!StoryPluginFileExport.validAppearanceData(Data([0x50, 0x4b, 3, 4]), suffix: suffix))
        }
        let plain = plainPNG()
        #expect(StoryPluginFileExport.validAppearanceData(plain, suffix: "PNG"))
        #expect(!StoryPluginFileExport.validAppearanceData(Data(plain.prefix(8)), suffix: "png"))
        var corrupted = plain
        corrupted[corrupted.endIndex - 1] ^= 1
        #expect(!StoryPluginFileExport.validAppearanceData(corrupted, suffix: "png"))
        #expect(!StoryPluginFileExport.validAppearanceData(plain, suffix: "json"))
        #expect(StoryPluginFileExport.validAppearanceData(Data("[{}]".utf8), suffix: "json"))
        #expect(!StoryPluginFileExport.validAppearanceData(Data("[]trailing".utf8), suffix: "json"))
        #expect(!StoryPluginFileExport.validAppearanceData(Data("42".utf8), suffix: "json"))
        #expect(StoryPluginFileExport.filename("对话.html", mime: "text/html", mode: .appearance) == nil)
        #expect(StoryPluginFileExport.filename("错配.json", mime: "image/png", mode: .appearance) == nil)
        #expect(StoryPluginFileExport.filename("错配.txt", mime: "image/png", mode: .appearance) == nil)
        #expect(StoryPluginFileExport.filename("script.js", mime: "text/javascript") == nil)
        #expect(StoryPluginFileExport.filename("text.txt", mime: "text/html") == nil)
        #expect(StoryPluginFileExport.filename("unknown", mime: nil) == nil)
    }

    @MainActor
    private final class Probe: NSObject, WKNavigationDelegate {
        let files: StoryPluginFileExport
        let packagePage: Bool
        var active = true
        var pageReady = false
        var clicked = false
        var failure: String?
        var decisions: [WKNavigationActionPolicy] = []
        var downloads = 0
        var childSource = false
        var rejectedNavigation = false
        var localPackageBlob = false

        init(mode: StoryPluginFileExport.Mode, packagePage: Bool) {
            files = StoryPluginFileExport(mode: mode)
            self.packagePage = packagePage
            super.init()
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard !pageReady else { return }
            pageReady = true
            webView.evaluateJavaScript("window.requestDownload()") { [weak self] result, error in
                guard error == nil, result as? Bool == true else {
                    self?.failure = "anchor script"
                    return
                }
                self?.clicked = true
            }
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
            guard !pageReady else { return } // A later anchor is decided as a download or cancellation.
            failure = "provisional navigation \((error as NSError).code)"
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
            guard !pageReady else { return }
            failure = "navigation \((error as NSError).code)"
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            failure = "web content process terminated"
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            if action.shouldPerformDownload {
                childSource = !action.sourceFrame.isMainFrame
                let origin = action.sourceFrame.securityOrigin
                localPackageBlob = origin.protocol == "yuejing-st" && origin.host == "localhost"
                    && action.request.url?.absoluteString.hasPrefix("blob:yuejing-st://localhost/") == true
                let policy = files.policy(for: action, in: webView, packagePage: packagePage) { [weak self] in self?.active == true }
                decisions.append(policy)
                return policy
            }
            let base = StoryTavernBrowserRuntime.pageAddress(hasBundles: packagePage)
            if let url = action.request.url, ["about:blank", "about:srcdoc", base].contains(url.absoluteString),
               action.navigationType == .other { return .allow }
            rejectedNavigation = true
            return .cancel
        }

        func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
            downloads += 1
            files.adopt(download, from: navigationAction, in: webView)
        }
    }

    @Test func webKitDownloadsMainChildAndParentAnchorsBeforeRevocationWithoutOpeningContent() async throws {
        try await exercise(source: .main, name: "main.html", mime: "text/html",
                           data: Data("<html><body>保留原样</body></html>".utf8))
        try await exercise(source: .child, name: "child.txt", mime: "text/plain",
                           data: Data("首行\r\n转述📜\n".utf8))
        try await exercise(source: .parentAnchor, name: "binary.epub", mime: "application/epub+zip",
                           data: Data([0x50, 0x4b, 3, 4, 0, 0xff, 0x80, 0, 0x1a]))
        try await exercise(source: .main, name: "mounted.txt", mime: "text/plain",
                           data: Data("本地扩展\r\n原样输出📎".utf8), packagePage: true)
        try await exercise(source: .child, name: "subpage.txt", mime: "text/plain",
                           data: Data("unapproved".utf8), packagePage: true)
    }

    @Test func hiddenPanelCannotStageAFile() async throws {
        try await exercise(source: .main, name: "hidden.txt", mime: "text/plain", data: Data("x".utf8), active: false)
        try await exercise(source: .child, name: "panel.json", mime: "application/json", data: Data("{}".utf8), mode: .appearance)
        try await exercise(source: .main, name: "panel.json", mime: "application/json", data: Data("{}".utf8), mode: .appearance)
        try await exercise(source: .main, name: "plain.png", mime: "application/octet-stream", data: plainPNG(), mode: .appearance)
        try await exercise(source: .main, name: "items.json", mime: "application/octet-stream",
                           data: Data("[{}]".utf8), mode: .appearance)
        try await exercise(source: .main, name: "wrong.json", mime: "application/octet-stream",
                           data: Data("<html>".utf8), mode: .appearance, rejectsContent: true)
        try await exercise(source: .main, name: "wrong.png", mime: "image/png", data: Data("{}".utf8),
                           mode: .appearance, rejectsContent: true)
    }

    private func plainPNG() -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).pngData { context in
            context.cgContext.setFillColor(UIColor.blue.cgColor)
            context.cgContext.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }
    }

    private enum Source { case main, child, parentAnchor }

    private func exercise(source: Source, name: String, mime: String, data: Data, active: Bool = true,
                          mode: StoryPluginFileExport.Mode = .panel, rejectsContent: Bool = false,
                          packagePage: Bool = false) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let window = UIWindow(windowScene: scene)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        if packagePage {
            config.setURLSchemeHandler(StoryPluginBundleSchemeHandler(), forURLScheme: StoryPluginBundleSchemeHandler.scheme)
        }
        let web = WKWebView(frame: window.bounds, configuration: config)
        let delegate = Probe(mode: mode, packagePage: packagePage)
        delegate.active = active
        web.navigationDelegate = delegate
        root.view.addSubview(web)
        defer {
            delegate.files.cancel()
            web.navigationDelegate = nil
            web.stopLoading()
            web.removeFromSuperview()
            window.isHidden = true
            window.rootViewController = nil
        }
        // Finish loading the document and any child before clicking once. A click
        // during the initial parse can race the first navigation and frame setup.
        let child = source == .main ? "" : "<iframe></iframe>"
        let script = """
        <!doctype html><html><head>
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; frame-src 'self' about:; connect-src 'none'">
        </head><body>\(child)<script>
        window.requestDownload = function () {
            const source = \(source == .main ? "window" : "window.frames[0]");
            const owner = \(source == .child ? "source.document" : "document");
            const bytes = Uint8Array.from(atob('\(data.base64EncodedString())'), c=>c.charCodeAt(0));
            const link = owner.createElement('a');
            const url = source.URL.createObjectURL(new source.Blob([bytes], {type:'\(mime)'}));
            link.href = url;
            link.download = '\(name)';
            owner.body.appendChild(link);
            link.click();
            link.remove();
            setTimeout(()=>source.URL.revokeObjectURL(url), 4000);
            return true;
        };
        </script></body></html>
        """
        let address = StoryTavernBrowserRuntime.pageAddress(hasBundles: packagePage)
        // Ask the mounted, still empty page to respond before timing the
        // actual navigation. Starting WebKit on a new simulator can itself
        // take longer than the entire navigation + download budget.
        let start = ContinuousClock.now
        let blank = try await web.evaluateJavaScript(
            "document.nodeType === 9 && typeof window.requestDownload === 'undefined' && !document.querySelector('a,iframe')"
        )
        try #require(blank as? Bool == true)
        try #require(!delegate.pageReady && !delegate.clicked && delegate.decisions.isEmpty)
        try #require(delegate.downloads == 0 && delegate.files.offer == nil && delegate.failure == nil)
        print("PluginExport stage=load initialDocument=\(start.duration(to: ContinuousClock.now))")
        web.loadHTMLString(script, baseURL: URL(string: address))
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        let permitted = active && (mode == .panel || source == .main) && (!packagePage || source == .main)
        while ContinuousClock.now < deadline && !delegate.rejectedNavigation && delegate.failure == nil {
            if delegate.clicked && !delegate.decisions.isEmpty &&
                (!permitted || delegate.files.offer != nil || delegate.files.notice != nil) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let stage = "\(name), \(source), active=\(active), ready=\(delegate.pageReady), click=\(delegate.clicked)"
            + ", policy=\(delegate.decisions), downloads=\(delegate.downloads), failure=\(delegate.failure ?? "none")"
        try #require(delegate.failure == nil && delegate.clicked && !delegate.rejectedNavigation, "\(stage)")
        let expected: WKNavigationActionPolicy = permitted ? .download : .cancel
        try #require(delegate.decisions == [expected], "\(stage)")
        #expect(delegate.downloads == (permitted ? 1 : 0), "\(stage)")
        #expect(delegate.childSource == (source == .child), "\(stage)")
        if packagePage {
            if source == .main { #expect(delegate.localPackageBlob) }
        }
        guard permitted else {
            #expect(delegate.files.attempt == nil && delegate.files.offer == nil)
            return
        }
        if rejectsContent {
            #expect(delegate.files.notice?.contains("文件内容") == true)
            #expect(delegate.files.attempt == nil && delegate.files.offer == nil)
            return
        }
        let offer = try #require(delegate.files.offer, "\(stage), notice=\(delegate.files.notice ?? "none")")
        #expect(delegate.files.maySave(offer.id))
        #expect(offer.size == data.count)
        #expect(offer.url.pathExtension == (name as NSString).pathExtension)
        #expect(try Data(contentsOf: offer.url) == data)
        delegate.files.resolve(UUID(), saved: false)
        #expect(delegate.files.offer?.id == offer.id)
        delegate.active = false
        #expect(!delegate.files.maySave(offer.id))
        #expect(delegate.files.offer == nil && !FileManager.default.fileExists(atPath: offer.url.path))
    }
}
