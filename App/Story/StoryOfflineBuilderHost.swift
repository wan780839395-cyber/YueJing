import Foundation
import SwiftUI
import UIKit
import WebKit

/// A detached picker snapshot. There is deliberately no session, card,
/// source URL, persistent browser store, or native script-message channel.
struct StoryOfflineBuilderDocument: Identifiable, Sendable {
    let id = UUID()
    let name: String
    let bytes: Int
    let page: String

    static let prefix = """
    <!doctype html><meta charset="utf-8">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob:; font-src data:; media-src data: blob:; connect-src 'none'; frame-src 'none'; child-src 'none'; worker-src 'none'; manifest-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'">
    <meta http-equiv="x-dns-prefetch-control" content="off">
    <meta name="referrer" content="no-referrer">
    """

    init(data: Data, name: String) throws {
        guard let source = String(data: data, encoding: .utf8),
              source.contains(where: { !$0.isWhitespace && $0 != "\u{FEFF}" }) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        self.name = name
        bytes = data.count
        page = Self.prefix + "\n" + (source.hasPrefix("\u{FEFF}") ? String(source.dropFirst()) : source)
    }

    static func read(_ url: URL) async throws -> Self {
        try Task.checkCancellation()
        guard url.isFileURL, ["html", "htm"].contains(url.pathExtension.lowercased()) else {
            throw CocoaError(.fileReadUnsupportedScheme)
        }
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let fields = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard fields.isRegularFile == true, fields.isSymbolicLink != true else { throw CocoaError(.fileReadUnknown) }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        try Task.checkCancellation()
        return try Self(data: data, name: url.lastPathComponent)
    }
}

@MainActor
final class StoryOfflineBuilderHost: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    let files = StoryPluginFileExport(mode: .appearance)
    @Published private(set) var webView: WKWebView?
    @Published private(set) var loading = false
    @Published private(set) var problem: String?
    private var active: UUID?
    private var initialNavigation: WKNavigation?
    private var acceptsInitialRequest = false
    private var ready = false

    // Only the initial synthetic document uses the base URL. Subresources,
    // including those at that same URL, remain subject to the blocking rules.
    static let rules = """
    [
      {"trigger":{"url-filter":"^https?://.*"},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^wss?://.*"},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^file://.*"},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^ftp://.*"},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^https://localhost/$","resource-type":["document"]},"action":{"type":"ignore-previous-rules"}}
    ]
    """

    // Defense in depth for APIs outside traditional subresource loading.
    // Keep File, FileReader, Blob and URL.createObjectURL available.
    static let restrictions = """
    (() => {
      const block = (object, key) => {
        if (!object) return;
        try {
          Object.defineProperty(object, key, { value: undefined, writable: false, configurable: false });
        } catch (_) {}
      };
      const proto = Object.getPrototypeOf(window);
      for (const key of ['fetch', 'XMLHttpRequest', 'WebSocket', 'EventSource', 'WebTransport',
                          'RTCPeerConnection', 'webkitRTCPeerConnection', 'Worker', 'SharedWorker',
                          'BroadcastChannel', 'open', 'showOpenFilePicker', 'showSaveFilePicker']) {
        if (proto && Object.prototype.hasOwnProperty.call(proto, key)) block(proto, key);
        block(window, key);
      }
      for (const key of ['sendBeacon', 'serviceWorker', 'geolocation', 'mediaDevices', 'clipboard',
                          'share', 'getUserMedia', 'webkitGetUserMedia', 'credentials']) {
        block(Object.getPrototypeOf(navigator), key);
        block(navigator, key);
      }
    })();
    """

    /// Called only by the native one-time launch action, never by selection or view appearance.
    func open(_ document: StoryOfflineBuilderDocument) async {
        close()
        guard !Task.isCancelled else { return }
        let id = UUID()
        active = id
        loading = true
        do {
            guard let store = WKContentRuleListStore.default(),
                  let block = try await store.compileContentRuleList(
                    forIdentifier: "dev.yuejing.story.offline-builder.v1", encodedContentRuleList: Self.rules
                  ) else { throw CocoaError(.featureUnsupported) }
            guard active == id else { return }
            try Task.checkCancellation()
            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.defaultWebpagePreferences.allowsContentJavaScript = true
            config.preferences.javaScriptCanOpenWindowsAutomatically = false
            config.userContentController.add(block)
            config.userContentController.addUserScript(WKUserScript(
                source: Self.restrictions, injectionTime: .atDocumentStart, forMainFrameOnly: false
            ))
            let web = WKWebView(frame: .zero, configuration: config)
            web.navigationDelegate = self
            web.uiDelegate = self
            web.allowsLinkPreview = false
            web.allowsBackForwardNavigationGestures = false
            web.isUserInteractionEnabled = false
            webView = web
            acceptsInitialRequest = true
            guard let origin = URL(string: "https://localhost/"),
                  let navigation = web.loadHTMLString(document.page, baseURL: origin) else {
                throw CocoaError(.fileReadUnknown)
            }
            initialNavigation = navigation
        } catch {
            guard active == id else { return }
            close()
            if !Task.isCancelled { problem = "无法准备离线限制或载入网页。未改用普通浏览器，请尝试静态附入。" }
        }
    }

    func close() {
        active = nil
        ready = false
        acceptsInitialRequest = false
        initialNavigation = nil
        files.cancel()
        let previous = webView
        webView = nil
        loading = false
        problem = nil
        previous?.isUserInteractionEnabled = false
        // Discard active timers and in-page file references even if a system
        // picker still retains the web view. The delegate must outlive this host.
        previous?.navigationDelegate = StoryBuilderShutdownDelegate.shared
        previous?.uiDelegate = nil
        previous?.stopLoading()
        previous?.loadHTMLString("<!doctype html>", baseURL: nil)
    }

    static func isInitialURL(_ url: URL?) -> Bool {
        guard let url else { return false }
        return url.absoluteString == "about:blank" || url.absoluteString == "https://localhost/"
    }

    private func canExport(_ web: WKWebView, id: UUID) -> Bool {
        active == id && webView === web && ready && web.isUserInteractionEnabled
            && web.window?.windowScene?.activationState == .foregroundActive
    }

    func webView(_ web: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let id = active, webView === web else { return .cancel }
        if action.shouldPerformDownload {
            guard action.sourceFrame.isMainFrame, action.targetFrame?.isMainFrame != false else { return .cancel }
            return files.policy(for: action, in: web) { [weak self, weak web] in
                guard let self, let web else { return false }
                return self.canExport(web, id: id)
            }
        }
        guard acceptsInitialRequest, action.targetFrame?.isMainFrame == true, action.navigationType == .other,
              Self.isInitialURL(action.request.url) else { return .cancel }
        acceptsInitialRequest = false
        return .allow
    }

    func webView(_ web: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard active != nil, webView === web, loading, response.isForMainFrame, response.canShowMIMEType,
              response.response.mimeType?.lowercased() == "text/html", Self.isInitialURL(response.response.url)
        else { return .cancel }
        return .allow
    }

    func webView(_ web: WKWebView, navigationAction action: WKNavigationAction, didBecome download: WKDownload) {
        guard let id = active, canExport(web, id: id), action.sourceFrame.isMainFrame else {
            download.cancel { _ in }
            return
        }
        files.adopt(download, from: action, in: web)
    }

    func webView(_ web: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.cancel { _ in }
    }

    func webView(_ web: WKWebView, didFinish navigation: WKNavigation!) {
        guard let navigation, webView === web, initialNavigation === navigation, active != nil else { return }
        initialNavigation = nil
        acceptsInitialRequest = false
        ready = true
        loading = false
        web.isUserInteractionEnabled = true
    }

    func webView(_ web: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if let navigation, initialNavigation === navigation { stopAfterFailure(web) }
    }

    func webView(_ web: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if let navigation, initialNavigation === navigation { stopAfterFailure(web) }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { stopAfterFailure(webView) }

    private func stopAfterFailure(_ web: WKWebView) {
        guard webView === web else { return }
        close()
        problem = "网页未能载入或已退出。请重新选择，或改用静态附入。"
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @Sendable () -> Void) { completionHandler() }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor @Sendable (Bool) -> Void) { completionHandler(false) }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?,
                 initiatedByFrame frame: WKFrameInfo,
                 completionHandler: @escaping @MainActor @Sendable (String?) -> Void) { completionHandler(nil) }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision { .deny }

    func webView(_ webView: WKWebView, requestDeviceOrientationAndMotionPermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo,
                 decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void) {
        decisionHandler(.deny)
    }
}

/// WebKit keeps a weak navigation delegate. A closing tool may outlive its
/// SwiftUI owner while a system file chooser finishes dismissing.
@MainActor
private final class StoryBuilderShutdownDelegate: NSObject, WKNavigationDelegate {
    static let shared = StoryBuilderShutdownDelegate()

    func webView(_ web: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard !action.shouldPerformDownload, action.targetFrame?.isMainFrame == true,
              action.navigationType == .other, action.request.url?.absoluteString == "about:blank"
        else { return .cancel }
        return .allow
    }

    func webView(_ web: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard response.isForMainFrame, response.response.url?.absoluteString == "about:blank",
              response.response.mimeType?.lowercased() == "text/html" else { return .cancel }
        return .allow
    }
}
