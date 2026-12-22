import Foundation
import Testing
import UIKit
import WebKit
@testable import YueJing

/// Only synthetic HTML, files, and in-memory image bytes. These do not open the
/// operating system's input/output pickers or load an installed card or plugin.
@MainActor
@Suite(.serialized)
struct StoryOfflineBuilderTests {
    @Test func inspectionReadsOneSnapshotWithoutStartingAWebPage() async throws {
        let id = UUID().uuidString
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(id + ".HTML")
        defer { try? FileManager.default.removeItem(at: url) }
        let html = "<!doctype html><title>first</title><script>window.fromFirst=true;</script>"
        try Data(html.utf8).write(to: url)
        let host = StoryOfflineBuilderHost()
        let file = try await StoryOfflineBuilderDocument.read(url)
        try Data("<title>other</title>".utf8).write(to: url)
        #expect(file.bytes == html.utf8.count && file.page.hasSuffix(html))
        #expect(file.page.hasPrefix(StoryOfflineBuilderDocument.prefix))
        #expect(!file.page.contains("other") && !file.page.contains(id))
        #expect(host.webView == nil && !host.loading && host.files.attempt == nil)
        #expect(throws: CocoaError.self) { try StoryOfflineBuilderDocument(data: Data([0xff]), name: "bad.html") }
        #expect(throws: CocoaError.self) { try StoryOfflineBuilderDocument(data: Data(" \n".utf8), name: "blank.html") }
        #expect(StoryOfflineBuilderHost.isInitialURL(URL(string: "about:blank")))
        #expect(StoryOfflineBuilderHost.isInitialURL(URL(string: "https://localhost/")))
        for invalid in ["https://localhost/next", "https://localhost/?x", "http://localhost/",
                        "file:///fixture", "blob:https://localhost/a", "about:srcdoc", "data:text/html,test"] {
            #expect(!StoryOfflineBuilderHost.isInitialURL(URL(string: invalid)))
        }
    }

    @Test func onlyInlineDocumentRunsWithFileControlsAndWithoutHostOrNetworkAPIs() async throws {
        let html = """
        <!doctype html><html><head><meta charset="utf-8"></head>
        <body><script>
          window.inlineWorked = true;
          const input = document.createElement('input');
          input.type = 'file'; input.accept = '.png,.json'; document.body.appendChild(input);
          window.blocked = ['fetch','XMLHttpRequest','WebSocket','EventSource','open','RTCPeerConnection',
                            'webkitRTCPeerConnection','Worker','SharedWorker','TavernHelper','SillyTavern']
                            .every(k => typeof window[k] === 'undefined');
          window.receivedChild = false;
          window.addEventListener('message',()=>{window.receivedChild=true;});
          const frame = document.createElement('iframe');
          frame.src = 'data:text/html,' + encodeURIComponent('<script>parent.postMessage("child","*")<\\/script>');
          document.body.appendChild(frame);
          const external = document.createElement('script');
          external.src = 'data:text/javascript,window.externalRan=true'; document.head.appendChild(external);
        </script></body></html>
        """
        try await withPage(html) { host, web in
            #expect(!web.configuration.websiteDataStore.isPersistent)
            #expect(!web.allowsLinkPreview && !web.configuration.preferences.javaScriptCanOpenWindowsAutomatically)
            let inlineOnly = try await evaluate(web, """
                window.inlineWorked && window.blocked && !window.receivedChild && !window.externalRan
                && !navigator.sendBeacon && !navigator.serviceWorker
                && document.querySelector('input[type=file]').files.length === 0
                && typeof FileReader === 'function' && typeof Blob === 'function'
                && typeof URL.createObjectURL === 'function'
                """)
            #expect(inlineOnly)
            #expect(host.files.offer == nil && host.files.attempt == nil)
        }
    }

    @Test func fileReaderAndLocalBlobProduceAnExactPNGOfferRemovedWhenTheToolCloses() async throws {
        let png = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).pngData { context in
            context.cgContext.setFillColor(UIColor.blue.cgColor)
            context.cgContext.fill(CGRect(x: 0, y: 0, width: 2, height: 2))
        }
        let html = """
        <button id="copy">Copy</button>
        <script>
          document.querySelector('#copy').onclick = function () {
            const bytes = Uint8Array.from(atob('\(png.base64EncodedString())'), x => x.charCodeAt(0));
            const synthetic = new File([bytes], 'synthetic.png', {type:'image/png'});
            const reader = new FileReader();
            reader.onload = function () {
              const uri = URL.createObjectURL(new Blob([reader.result], { type: 'image/png' }));
              const a = document.createElement('a'); a.download='copy.png'; a.href=uri;
              document.body.appendChild(a); a.click(); a.remove();
              setTimeout(() => URL.revokeObjectURL(uri), 4000);
            };
            reader.readAsArrayBuffer(synthetic);
          };
        </script>
        """
        try await withPage(html) { host, web in
            #expect(try await evaluate(web, "document.querySelector('#copy').click(); true"))
            let deadline = ContinuousClock.now.advanced(by: .seconds(15))
            while ContinuousClock.now < deadline && host.files.offer == nil && host.files.notice == nil {
                try await Task.sleep(for: .milliseconds(20))
            }
            let offer = try #require(host.files.offer)
            #expect(host.files.maySave(offer.id) && offer.url.pathExtension == "png")
            #expect(try Data(contentsOf: offer.url) == png)
            host.close()
            #expect(host.files.offer == nil && host.files.attempt == nil && host.webView == nil)
            #expect(web.navigationDelegate != nil && !web.isUserInteractionEnabled)
            #expect(!FileManager.default.fileExists(atPath: offer.url.path))
        }
    }

    @Test func aFreshToolDoesNotShareThePreviousLocalStorageOrNativeState() async throws {
        try await withPage("<script>localStorage.setItem('test','one');</script>") { _, web in
            let stored = try await evaluate(web, "localStorage.getItem('test') === 'one'")
            #expect(stored)
        }
        try await withPage("<p>new document</p>") { host, web in
            let isolated = try await evaluate(web, "localStorage.getItem('test') === null")
            #expect(isolated)
            #expect(host.files.attempt == nil && host.files.offer == nil)
        }
    }

    private func evaluate(_ web: WKWebView, _ expression: String) async throws -> Bool {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Bool, Error>) in
            web.evaluateJavaScript(expression) { value, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: value as? Bool == true) }
            }
        }
    }

    private func withPage(_ html: String,
                          check: @MainActor (StoryOfflineBuilderHost, WKWebView) async throws -> Void) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let window = UIWindow(windowScene: scene)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        let host = StoryOfflineBuilderHost()
        defer {
            host.close()
            window.isHidden = true
            window.rootViewController = nil
        }
        let snapshot = try StoryOfflineBuilderDocument(data: Data(html.utf8), name: "test.html")
        await host.open(snapshot)
        let web = try #require(host.webView)
        web.frame = window.bounds
        root.view.addSubview(web)
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while ContinuousClock.now < deadline && host.loading {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(!host.loading && host.problem == nil && web.isUserInteractionEnabled)
        try await check(host, web)
    }
}
