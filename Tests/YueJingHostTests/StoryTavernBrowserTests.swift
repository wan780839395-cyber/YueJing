import Foundation
@testable import ReaderDomain
import Testing
import UIKit
import WebKit
import XCTest
@testable import YueJing

/// A disposable document runs the same JavaScript installed by the resident host.
/// Only the chat shell, native callbacks and in-memory package source are fixtures.
@MainActor
@Suite(.serialized)
struct StoryTavernBrowserTests {
    @Test func retiredPanelWaitsForCommittedResumeOrAnExplicitNewAttempt() {
        var panel = StoryHostPanelState()
        let first = panel.attempt
        panel.receive(.loaded(true), attempt: first)
        #expect(panel.phase == .ready)
        panel.receive(.retired, attempt: first)
        panel.receive(.loaded(true), attempt: first)
        #expect(panel.phase == .retired)
        panel.receive(.resumed, attempt: first)
        #expect(panel.phase == .ready)
        panel.receive(.retired, attempt: first)
        panel.retry()
        let retry = panel.attempt
        panel.receive(.resumed, attempt: first)
        panel.receive(.loaded(true), attempt: first)
        #expect(panel.phase == .loading)
        panel.receive(.loaded(false), attempt: retry)
        panel.receive(.resumed, attempt: retry)
        #expect(panel.phase == .unavailable)
        panel.retry()
        let current = panel.attempt
        panel.receive(.loaded(true), attempt: current)
        panel.receive(.retired, attempt: retry)
        #expect(panel.phase == .ready)
    }

    @MainActor private final class WriteTrace {
        var changes: [Int] = []
        var reads = 0
        var cancelled = false
    }

    @Test func pageSnapshotWaitsForAcceptedAndFollowupWrites() async {
        let writes = StoryTavernPageWrites()
        let trace = WriteTrace()
        writes.enqueue {
            trace.changes.append(1)
            writes.enqueue { trace.changes.append(3) }
        }
        writes.enqueue { trace.changes.append(2) }
        let snapshot: [Int]? = await writes.readSettled {
            trace.reads += 1
            let captured = trace.changes
            if trace.reads == 1 { writes.enqueue { trace.changes.append(4) } }
            return captured
        }
        #expect(snapshot == [1, 2, 3, 4])
        #expect(trace.reads == 2)
    }

    @Test func retiringPageCancelsTheActiveWriteAndItsQueue() async {
        let writes = StoryTavernPageWrites()
        let trace = WriteTrace()
        writes.enqueue {
            trace.changes.append(1)
            writes.cancelAll()
            trace.cancelled = Task.isCancelled
        }
        writes.enqueue { trace.changes.append(2) }
        let oldTail = writes.tail
        await oldTail?.value
        #expect(trace.cancelled)
        #expect(trace.changes == [1])
        #expect(writes.tail == nil)
    }

    @Test func retiredSnapshotDoesNotRetryAgainstTheNextPage() async {
        let writes = StoryTavernPageWrites()
        let trace = WriteTrace()
        let outgoing: Int? = await writes.readSettled {
            trace.reads += 1
            writes.cancelAll()
            writes.enqueue { trace.changes.append(9) }
            return 1
        }
        let incoming: [Int]? = await writes.readSettled { trace.changes }
        #expect(outgoing == nil)
        #expect(trace.reads == 1)
        #expect(incoming == [9])
    }

    @Test func promptSaveSurvivesReopeningAndRejectsAStaleReceipt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = LibraryService(store: try LibraryStore(root: root))
        let file = root.appendingPathComponent("synthetic.json")
        let bytes = Data(#"""
        {"name":"Initial","prompts":[{"identifier":"tone","name":"Tone","role":"system","content":"old"},
        {"identifier":"worldInfoBefore","name":"World","marker":true},
        {"identifier":"chatHistory","name":"History","marker":true,"system_prompt":true}],
        "prompt_order":[{"character_id":100001,"order":[{"identifier":"tone","enabled":true},
        {"identifier":"worldInfoBefore","enabled":true},
        {"identifier":"chatHistory","enabled":true}]}]}
        """#.utf8)
        try bytes.write(to: file)
        let original = try await service.importStoryPreset(from: file)
        let serialized = StoryTaskJSWebViewRepresentable.Coordinator.serializeOAISettingsForJS(original, modelName: "fixture")
        let settings = try #require(JSONSerialization.jsonObject(with: Data(serialized.utf8)) as? [String: Any])
        var prompts = try #require(settings["prompts"] as? [[String: Any]])
        let group = try #require((settings["prompt_order"] as? [[String: Any]])?.first)
        let order = try #require(group["order"] as? [[String: Any]])
        let roundTrip = StoryTaskJSWebViewRepresentable.Coordinator.mergedPresetEntries(
            existing: original.entries, order: order, prompts: prompts
        )
        #expect(!roundTrip.changed)
        let index = try #require(prompts.firstIndex { $0["identifier"] as? String == "tone" })
        prompts[index]["content"] = "revised"
        var payload: [String: Any] = ["name": "current", "prompts": prompts, "order": order]
        let request = try #require(StoryTavernPresetWrite(payload, version: original))
        payload["name"] = "Other"
        #expect(StoryTavernPresetWrite(payload, version: original) == nil)
        let changes = StoryTaskJSWebViewRepresentable.Coordinator.mergedPresetEntries(
            existing: original.entries, order: request.order, prompts: request.prompts
        )
        #expect(changes.changed)
        var edited = original
        edited.entries = changes.entries
        let saved = try await StoryTavernPresetWrite.persist(edited, replacing: original, service: service)
        let reopened = try LibraryStore(root: root)
        let current = try await reopened.storyPreset(id: original.summary.id)
        #expect(current == saved)
        #expect(current.summary.canSelect && current.entries.filter(\.isHistory).count == 1)
        #expect(current.entries.first(where: { $0.identifier == "worldInfoBefore" })?.isBuiltinSlot == true)
        #expect(current.entries.first(where: { $0.identifier == "tone" })?.content == "revised")
        do {
            _ = try await StoryTavernPresetWrite.persist(original, replacing: original, service: service)
            Issue.record("A stale unchanged page received a successful save acknowledgement")
        } catch StoryPresetStorageError.changed {}
        let retained = try await reopened.storyPreset(id: original.summary.id)
        #expect(retained == current)
        #expect(try Data(contentsOf: file) == bytes)
    }

    // An optional Swift protocol method with a mismatched actor annotation can
    // compile without exporting the Objective-C entry point WebKit calls.
    @Test func webKitCanDispatchStoryDialogsAndBuilderPermissionPolicies() {
        let delegates: [NSObject.Type] = [
            StorySandboxedWKWebView.Coordinator.self,
            StoryPersistentWebHost.self,
            StoryOfflineBuilderHost.self
        ]
        let panels = [
            "webView:runJavaScriptAlertPanelWithMessage:initiatedByFrame:completionHandler:",
            "webView:runJavaScriptConfirmPanelWithMessage:initiatedByFrame:completionHandler:",
            "webView:runJavaScriptTextInputPanelWithPrompt:defaultText:initiatedByFrame:completionHandler:"
        ]
        for delegate in delegates {
            for panel in panels {
                let registered = delegate.instancesRespond(to: NSSelectorFromString(panel))
                #expect(registered, "Missing \(panel) on \(delegate)")
            }
        }
        for policy in [
            "webView:requestDeviceOrientationAndMotionPermissionForOrigin:initiatedByFrame:decisionHandler:",
            "webView:requestMediaCapturePermissionForOrigin:initiatedByFrame:type:decisionHandler:"
        ] {
            let registered = StoryOfflineBuilderHost.instancesRespond(to: NSSelectorFromString(policy))
            #expect(registered, "Missing builder policy \(policy)")
        }
    }

    @Test func residentPageDialogsWaitForTheRightSessionAndReturnTheSelectedValues() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        window.isHidden = false
        let sessionID = UUID()
        let host = StoryPersistentWebHost(sessionID: sessionID)
        host.isInteractivePresented = true
        host.attach(to: controller.view, interactive: true)
        let web = host.webView
        let ready = Probe()
        let probe = Probe()
        let center = StoryHostPopupCenter.shared
        // Supply only this inline document, without a story boot or server.
        // Retain the actual UI delegate connected by the production host.
        web.navigationDelegate = nil
        web.configuration.userContentController.add(ready, name: "dialogReady")
        web.configuration.userContentController.add(probe, name: "testReceipt")
        defer {
            web.configuration.userContentController.removeScriptMessageHandler(forName: "dialogReady")
            web.configuration.userContentController.removeScriptMessageHandler(forName: "testReceipt")
            host.teardown()
            window.isHidden = true
            window.rootViewController = nil
        }
        let connected = (web.uiDelegate as? StoryPersistentWebHost) === host
        try #require(connected)
        // Cold WebContent/GPU process startup and the three dialog round trips
        // are separate operations. Only start the dialog clock on a live page.
        web.loadHTMLString("""
        <!doctype html><meta charset="utf-8"><script>
        window.webkit.messageHandlers.dialogReady.postMessage("ready");
        </script>
        """, baseURL: nil)
        let boot = await XCTWaiter.fulfillment(of: [ready.finished], timeout: 60)
        try #require(boot == .completed)
        try #require(ready.status == "ready")
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        web.evaluateJavaScript("""
        alert("notice");
        const chosen = confirm("continue");
        const response = prompt("name", "initial");
        window.webkit.messageHandlers.testReceipt.postMessage(
          chosen === true && response === "edited" ? "ok" : "wrong response");
        """, completionHandler: nil)
        for message in ["notice", "continue", "name"] {
            while center.activePopup == nil && probe.status == nil && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            let request = try #require(center.activePopup, "WebKit did not present the expected \(message) dialog")
            try #require(request.sessionID == sessionID)
            #expect(request.presentWhenInteractive)
            #expect(request.message == message)
            #expect(probe.status == nil)
            switch request.kind {
            case .text: #expect(message == "notice")
            case .confirm: #expect(message == "continue")
            case .input:
                #expect(message == "name")
                #expect(request.defaultInput == "initial")
            default: Issue.record("Unexpected dialog kind")
            }
            center.cancelSession(UUID())
            #expect(center.activePopup?.id == request.id)
            center.finishCurrent(accepted: true, input: message == "name" ? "edited" : nil)
        }
        let done = await XCTWaiter.fulfillment(of: [probe.finished], timeout: 15)
        try #require(done == .completed)
        #expect(probe.status == "ok")
        #expect(center.activePopup == nil)
    }

    @Test func webKitBootsTavernTasksMacrosAndReviewedCommands() async throws {
        let paths = try await exercise(Self.tasksAndCommands)
        #expect(paths.isEmpty)
    }

    @Test func webKitLoadsIsolatedTavernLibrariesAndRejectsMissingExports() async throws {
        let paths = try await exercise(Self.libraries, mountClassic: true)
        #expect(paths == ["/test/box.js"])
    }

    @Test func webKitMountsPanelToolsOnProjectedMessagesOnly() async throws {
        let paths = try await exercise(Self.panels, includeDOM: true)
        #expect(paths.isEmpty)
    }

    /// Exercise the actual card coordinator and WKWebView, including a new
    /// host for the same DOM after a scroll off screen and back.
    @Test func branchVariableRemovalRespectsLiteralKeysAndNestedSiblings() throws {
        typealias Branch = StoryBranchVariableAccessor
        var values = ["bag": #"{"day":[4,7],"label":"moon"}"#, "bag.label": "literal", "home": "A"]
        try Branch.write("new", at: "bag.label", in: &values)
        #expect(Branch.read("bag.label", in: values) == "new")
        try Branch.write(nil, at: "bag.label", in: &values)
        #expect(Branch.read("bag.label", in: values) == "moon")
        try Branch.write(nil, at: "bag.label", in: &values)
        #expect(Branch.read("bag.label", in: values) == nil)
        try Branch.write(nil, at: "bag.day.0", in: &values)
        #expect(Branch.read("bag.day.0", in: values) == "null")
        #expect(Branch.read("bag.day.1", in: values) == "7")
        try Branch.write("9", at: "bag.day.2", in: &values)
        #expect(Branch.read("bag.day", in: values) == "[null,7,9]")
        let original = values
        #expect(throws: Branch.WriteError.self) { try Branch.write("1", at: "bag.day.12", in: &values) }
        #expect(throws: Branch.WriteError.self) { try Branch.write("1", at: "home.score", in: &values) }
        try Branch.write(nil, at: "missing.key", in: &values)
        try Branch.write(nil, at: "bag.day.9", in: &values)
        #expect(values == original)
        try Branch.write(nil, at: "bag", in: &values)
        #expect(values == ["home": "A"])
    }

    @Test func webKitInlineCardReusesThePageButRenewsTapAccessAndRespectsHearing() async throws {
        let member = StoryCastMember(name: "Reader")
        var cast = StoryCast(playerName: "Player")
        cast.add(member)
        cast.speakerID = member.id
        let session = StorySession(id: UUID(), bookID: "", versionID: "", bookTitle: "Inline", roleKind: .original,
            roleName: "Player", premise: "", opening: "", presetID: nil, createdAt: Date(), profile: cast.applying(to: .init()))
        let key = member.id.uuidString
        let hidden = StoryTurn(id: UUID(), sequence: 1, action: "private", narration: "private",
            envelope: .init(kind: .pair, userHearing: [key: .absent], replyHearing: [key: .report("report")]))
        let visible = StoryTurn(id: UUID(), sequence: 2, action: "question", narration: "visible")
        let turns = [hidden, visible]
        let cache = StoryInlineChatCache()
        let chat = cache.snapshot(session: session, turns: turns, allowsSharing: true)
        let same = cache.snapshot(session: session, turns: turns, allowsSharing: true)
        #expect(chat === same)
        #expect(!chat.allowsCardBridge(sessionID: session.id, sequence: 1))
        #expect(!chat.allowsCardBridge(sessionID: UUID(), sequence: 2))
        #expect(chat.allowsCardBridge(sessionID: session.id, sequence: 2))

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        let first = StoryWKHostContainerView(frame: window.bounds)
        let second = StoryWKHostContainerView(frame: window.bounds)
        root.view.addSubview(first)
        let style = StoryResolvedStyle.resolve(recipe: .standard, base: LibraryAppearance(colorScheme: .light, appAppearance: .mist))
        let tokens = StoryHTMLStyleTokens.cached(for: style)
        let html = """
        <div id="panel" style="height:180px">Panel</div>
        <script>
          window.signals = 0;
          eventOn('variables_updated', () => {
            window.signals += 1;
            window.postMessage({type:'resizeIframe', height:500 + window.signals}, '*');
          });
        </script>
        """
        let ready = XCTestExpectation(description: "First projection installed after the page subscribed")
        let remounted = XCTestExpectation(description: "Reused DOM reports its height to the new owner")
        let changed = XCTestExpectation(description: "Same sequence edit synchronized without a reload")
        let initial = StorySandboxedWKWebView.Coordinator(interactiveBridgeEnabled: true, minHeight: 80, maxHeight: 2400,
            onHeightChange: { if $0 == 501 { ready.fulfill() } }, onBridgeCommand: { _ in "" })
        var receivedHeight = false
        let resumed = StorySandboxedWKWebView.Coordinator(interactiveBridgeEnabled: true, minHeight: 80, maxHeight: 2400,
            onHeightChange: { height in
                if !receivedHeight { receivedHeight = true; remounted.fulfill() }
                if height == 502 { changed.fulfill() }
            }, onBridgeCommand: { _ in "" })
        defer {
            initial.detachToPool(from: first)
            resumed.detachToPool(from: second)
            cache.clear()
            StoryLiveWKWebViewPool.shared.retireChatPages(sessionID: session.id)
            window.isHidden = true
            window.rootViewController = nil
        }
        @MainActor func mount(_ coordinator: StorySandboxedWKWebView.Coordinator, _ host: StoryWKHostContainerView,
                   _ snapshot: StoryInlineChatSnapshot) {
            coordinator.attachOrReload(in: host, sessionID: session.id, blockID: "panel", html: html, tokens: tokens,
                interactiveBridgeEnabled: true, branchVariables: ["room": "A"], globalVariables: ["room": "B"],
                latestFloor: 2, projection: snapshot)
        }
        let deadline = Date().addingTimeInterval(15)
        @MainActor func waitFor(_ expectation: XCTestExpectation) async throws {
            let result = await XCTWaiter.fulfillment(of: [expectation], timeout: max(0, deadline.timeIntervalSinceNow))
            try #require(result == .completed)
        }
        mount(initial, first, chat)
        initial.detachToPool(from: first)
        #expect(first.attachedWebView == nil)
        mount(initial, first, chat)
        mount(initial, first, same)
        try await waitFor(ready)
        let web = try #require(first.attachedWebView)
        let originalMount = try await requireMatchingMount(web)
        try await requireInlineJS(web, """
            window.firstMount = window.__yjInlineMount;
            signals === 1 && typeof firstMount === 'string' && firstMount.length > 0
              && getCurrentMessageId() === 2 && getContext().chat.length === 3
              && getContext().chat[0].mes === '【转述，非亲历】report'
              && getContext().chat[0].is_hearing_projection === true
              && getContext().chat[2].mes === 'visible' && !JSON.stringify(getContext().chat).includes('private')
              && getVariables().room === 'A' && getVariables('global').room === 'B'
              && getContext().variables.local.get('room') === 'A' && getContext().variables.global.get('room') === 'B'
              && getContext().variables.local.has('room') && !getContext().variables.global.has('missing')
            """)
        initial.detachToPool(from: first)
        first.removeFromSuperview()
        root.view.addSubview(second)
        mount(resumed, second, chat)
        try await waitFor(remounted)
        #expect(second.attachedWebView === web)
        try await requireInlineJS(web, "signals === 1 && firstMount !== window.__yjInlineMount")
        let renewedMount = try await requireMatchingMount(web)
        #expect(renewedMount != originalMount)
        let edit = StoryTurn(id: visible.id, sequence: 2, action: "question", narration: "edited")
        let updated = cache.snapshot(session: session, turns: [hidden, edit], allowsSharing: true)
        #expect(!chat.isCurrent && updated !== chat)
        mount(resumed, second, updated)
        try await waitFor(changed)
        #expect(second.attachedWebView === web)
        try await requireInlineJS(web, "signals === 2 && getContext().chat[2].mes === 'edited'")
        let denied = cache.snapshot(session: session, turns: [hidden, edit], allowsSharing: false)
        #expect(!updated.isCurrent && !denied.allowsCardBridge(sessionID: session.id, sequence: 2))
        mount(resumed, second, denied)
        #expect(!resumed.interactiveBridgeEnabled && second.attachedWebView !== web)
        cache.clear()
        #expect(!denied.isCurrent)
    }

    /// A cached page is usable only if the click observer and the page's
    /// command bridge agree on the new owner. A page-side update alone is insufficient.
    private func requireMatchingMount(_ web: WKWebView) async throws -> String {
        @MainActor func mount(in world: WKContentWorld) async throws -> String {
            let value: String? = try await withCheckedThrowingContinuation { continuation in
                web.__evaluateJavaScript("window.__yjInlineMount", inFrame: nil, in: world) { result, error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume(returning: result as? String) }
                }
            }
            return try #require(value)
        }
        let visible = try await mount(in: .page)
        let observer = try await mount(in: .defaultClient)
        try #require(!visible.isEmpty && visible == observer)
        return visible
    }

    private func requireInlineJS(_ web: WKWebView, _ expression: String) async throws {
        let valid = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Bool, Error>) in
            web.evaluateJavaScript(expression) { value, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: value as? Bool == true) }
            }
        }
        try #require(valid)
    }

    /// A fresh scheme handler receives only this test's in-memory extension.
    /// The old classic-library fixture uses its own fixed, non-digest URL.
    @MainActor
    private final class Probe: NSObject, WKScriptMessageHandler, WKURLSchemeHandler {
        let finished = XCTestExpectation(description: "Tavern runtime completed its synthetic work")
        private(set) var status: String?
        private(set) var paths: [String] = []
        let mounted = StoryPluginBundleSchemeHandler()
        private let bundle = StoryPluginBundleStorage.Bundle(
            pluginID: "test", entryPath: "box.js",
            files: ["box.js": Data("window.TestBox = {wrap: value => '[' + value + ']'};".utf8)]
        )

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, status == nil else { return }
            status = message.body as? String ?? "invalid receipt"
            finished.fulfill()
        }

        func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
            if !mounted.bundles.isEmpty || task.request.url?.host == StoryTavernFrameLibrary.host {
                if let path = task.request.url?.path { paths.append(path) }
                mounted.webView(webView, start: task)
                return
            }
            guard let url = task.request.url, url.scheme == "yuejing-st", url.host == "bundle",
                  url.path == "/test/box.js", url.query == nil, url.fragment == nil,
                  let asset = StoryPluginBundleStorage.asset(in: bundle, path: url.lastPathComponent),
                  let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                      headerFields: ["Content-Type": asset.mimeType, "Content-Length": String(asset.data.count),
                                     "Access-Control-Allow-Origin": "*", "Cache-Control": "no-store"]) else {
                task.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
            paths.append(url.path)
            task.didReceive(response)
            task.didReceive(asset.data)
            task.didFinish()
        }

        func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
            mounted.webView(webView, stop: task)
        }
    }

    private func exercise(_ scenario: String, includeDOM: Bool = false, mountClassic: Bool = false,
                          bundle: StoryPluginBundleStorage.Bundle? = nil, builtins: Bool = false) async throws -> [String] {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        let probe = Probe()
        if let bundle {
            probe.mounted.bundles[StoryPluginBundleStorage.pluginDigest(for: bundle.pluginID)] = bundle
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(probe, forURLScheme: "yuejing-st")
        let controller = configuration.userContentController
        if builtins {
            await StoryTavernBuiltins.prepare()
            let installed = StoryTavernBuiltins.install(into: controller)
            try #require(installed)
            StoryTavernBuiltins.install(into: controller)
            let extras = [StoryTavernBuiltins.tokenizerResource, StoryTavernBuiltins.classicResource]
            #expect(controller.userScripts.count == StoryTavernBuiltins.resources.count + extras.count)
            for name in extras {
                #expect(controller.userScripts.filter { $0.source.hasPrefix("// YueJing built-in " + name + "\n") }.count == 1)
            }
        }
        controller.add(probe, name: "testReceipt")
        let web = WKWebView(frame: window.bounds, configuration: configuration)
        window.rootViewController = host
        window.isHidden = false
        host.view.addSubview(web)
        defer {
            controller.removeScriptMessageHandler(forName: "testReceipt")
            web.stopLoading()
            web.removeFromSuperview()
            window.isHidden = true
            window.rootViewController = nil
        }
        let hasBundles = mountClassic || bundle != nil
        let pageAddress = StoryTavernBrowserRuntime.pageAddress(hasBundles: hasBundles)
        let panelSource = includeDOM ? StoryTaskJSWebViewRepresentable.Coordinator.jQueryShimJS() : ""
        let document = """
        <!doctype html><html><head><meta charset="utf-8">
        \(StoryTavernBrowserRuntime.networkPolicy(allowExternal: false, hasBundles: hasBundles))
        <script>\(panelSource)</script></head><body><textarea id="send_textarea"></textarea>
        <div id="extensions_settings2"></div><div id="yj-current-settings" hidden></div>
        <div id="yj-message-tools" hidden><button id="yj-previous-message"></button>
          <span id="yj-message-label"></span><button id="yj-next-message"></button></div>
        <div id="chat"></div>
        <script>\(StoryTavernBrowserRuntime.javascript)</script>
        <script>
        (async function () {
          let step = 'startup';
          function check(value, stage) {
            step = stage;
            if (!value) throw new Error(stage);
          }
          try {
            const events = {on(){}, once(){}, off(){}, async emit(){}};
            const context = {eventSource:events, event_types:{}, extensionSettings:{},
                             name1:'Player', name2:'Guide', chat:[]};
            window.SillyTavern = {getContext:()=>context};
            window.__stScriptModule = {};
            window.__stEventSource = events;
            window.TavernHelper = {getVariables:()=>({})};
            const receipts = [];
            let calls = 0;
            const install = (config,tasks,items) => window.__yjInstall(
              {session:'synthetic', ...config}, tasks, items, item=>receipts.push(item),
              async ()=>{ calls++; throw new Error('no native operations'); }
            );
            \(scenario)
            check(calls===0 && !receipts.some(row=>row.type==='composeInput'), 'no native writes or proposed drafts');
            window.webkit.messageHandlers.testReceipt.postMessage('ok');
          } catch (error) {
            const kind = error instanceof Event ? error.type : error?.name;
            window.webkit.messageHandlers.testReceipt.postMessage('failed at ' + step + ' (' + (kind || 'unknown') + ')');
          }
        })();
        </script></body></html>
        """
        // Matches the resident document's base. No URLRequest is loaded.
        web.loadHTMLString(document, baseURL: URL(string: pageAddress))
        let done = await XCTWaiter.fulfillment(of: [probe.finished], timeout: 15)
        try #require(done == .completed)
        #expect(probe.status == "ok")
        return probe.paths
    }

    @Test func webKitLoadsBundledToolsBeforeExtensionsAndKeepsDialogsLocal() async throws {
        let paths = try await exercise(#"""
        check(_.get({branch:[{id:'a'}]},'branch[0].id')==='a' && typeof _.debounce==='function','first script');
        const runtime=install({automatic:false},[],[]);
        runtime.setPanelPresented(true);
        await runtime.boot();
        const c=window.SillyTavern.getContext();
        const api=await window.__yjImportHost('/lib.js');
        check(api.lodash===_ && _.VERSION==='4.18.1' && api.default.lodash===window.SillyTavern.libs.lodash,'shared library');
        const seen=[];const delayed=_.debounce(x=>seen.push(x),1);
        delayed(1);delayed(2);delayed.flush();
        check(seen.length===1 && seen[0]===2,'real debounce');
        check(!!$.ui && typeof $.fn.select2==='function' && api.hljs.getLanguage('swift'),'offline widgets');
        check(api.yaml.parse('answer: 7').answer===7 && !api.DOMPurify.sanitize('<img onerror="bad()">').includes('onerror'),
          'parser and sanitizer');
        check(c.getTextTokens(c.tokenizers.OPENAI,'hello world','gpt-4o').join(',')==='24912,2375','local vocabulary');
        const sheet=new c.Popup('Local',c.POPUP_TYPE.INPUT,'first');
        const pending=sheet.show();
        check(sheet.dlg.open,'opened real dialog');
        sheet.mainInput.value='changed';
        sheet.okButton.click();
        check(await pending==='changed' && !c.Popup.util.isPopupOpen(),'input completion');
        const waiting=c.Popup.show.confirm('Close','Return');
        runtime.setPanelPresented(false);
        check(await waiting===null && !document.querySelector('dialog[open]') && calls===0,'cancelled on dismissal');
        const selected={get:()=>37};
        window._=selected;
        check(api.lodash===selected && api.default.lodash===selected,'explicit page override');
        """#, includeDOM: true, builtins: true)
        #expect(paths.isEmpty)
    }

    @Test func webKitEmbeddedPagesLoadOnlyBundledFrameAssetsOffline() async throws {
        // Also exercise an HTTPS document with no installed package. Its
        // dynamic dependencies must work without a scheme request or network.
        let plain = try await exercise(#"""
        step='standalone installation';
        const ref='https://testingcf.jsdelivr.net/npm/vue/dist/vue.runtime.global.prod.min.js';
        install({builtinScripts:{[ref]:'yuejing-st://builtin/v1/vue.js'}},[],[]);
        const script=document.createElement('script');
        script.src=ref;
        check(script.src.startsWith('blob:https://localhost/'),'standalone document origin');
        const second=document.createElement('script');
        second.src=ref;
        check(second.src===script.src,'page-local reuse');
        for(const [type,integrity,url] of [['module','',ref],['','sha384-example',ref],['','',ref+'?v=1']]) {
          const untouched=document.createElement('script');
          untouched.type=type;
          if(integrity)untouched.integrity=integrity;
          untouched.src=url;
          check(untouched.src===url,'preserve module, integrity and pinned URLs');
        }
        step='standalone loading';
        const ready=new Promise((ok,no)=>{script.onload=ok;script.onerror=no;});
        document.head.appendChild(script);
        await ready;
        check(window.Vue?.version==='3.5.47','standalone Vue');
        """#, builtins: true)
        #expect(plain.isEmpty)

        // URL/ZIP extensions use the mounted origin. Exercise the actual
        // handler for every projected asset, including both child page kinds.
        let paths = try await exercise(#"""
        step='package installation';
        const root='yuejing-st://builtin/v1/';
        const ref='https://testingcf.jsdelivr.net/npm/vue/dist/vue.runtime.global.prod.min.js';
        install({builtinScripts:{[ref]:root+'vue.js'}},[],[]);
        const script=document.createElement('script');
        script.type='text/javascript';
        script.src=ref;
        check(script.src===root+'vue.js','mounted script address');
        step='mounted script loading';
        const loaded=new Promise((ok,no)=>{script.onload=ok;script.onerror=no;});
        document.head.appendChild(script);
        await loaded;
        check(window.Vue?.version==='3.5.47','dynamic panel dependency');
        const files=['fontawesome.css','jquery.js','jquery-ui.js','jquery-ui.css','touch.js','vue.js','vue-router.js','frame-console.js'];
        const tags=files.map(name=>name.endsWith('.css')?'<link rel="stylesheet" href="'+root+name+'">':
          '<script src="'+root+name+'"><\/script>').join('');
        const init='<script>window.frameEvents=[];window.getIframeName=()=>"frame";window._th_impl={'+
          '_init:key=>frameEvents.push(key),_log:(key,level,value)=>frameEvents.push(value)};<\/script>';
        const html='<!doctype html><meta charset="utf-8">'+init+tags+'<div id="target"></div>';
        for (const kind of ['srcdoc','blob']) {
          step=kind;
          const frame=document.createElement('iframe');
          const ready=new Promise(resolve=>{frame.onload=resolve;});
          if(kind==='srcdoc')frame.srcdoc=html;
          else frame.src=URL.createObjectURL(new Blob([html],{type:'text/html'}));
          document.body.append(frame);
          await ready;
          const realm=frame.contentWindow;
          check(realm.jQuery?.ui && realm.jQuery('#target').length===1 && realm.jQuery!==window.jQuery,kind+' document');
          check(realm.Vue?.version==='3.5.47' && typeof realm.VueRouter?.createRouter==='function',kind+' framework');
          realm.console.info('fixture');
          check(realm.frameEvents.join()==='frame,fixture' && realm.Vue!==window.Vue,kind+' child isolation');
          const vue=realm.Vue;
          const app=vue.createApp({render:()=>vue.h('button',{onClick:()=>realm.selected=true},'First')});
          app.mount('#target');
          realm.document.querySelector('#target button').click();
          check(realm.selected===true && !window.selected,kind+' child event');
          app.unmount();
          if(kind==='blob')URL.revokeObjectURL(frame.src);
          frame.remove();
        }
        """#, mountClassic: true, builtins: true)
        let expected = Set(StoryTavernFrameLibrary.names.map { "/v1/" + $0 })
        #expect(Set(paths) == expected)
    }

    @Test func bundledNoticesPreserveAllComponentsIncludingTheLastOne() async throws {
        let result = await LibraryTavernNotices.load()
        let index = try #require(result)
        #expect(index.entries.count == 39)
        let lodash = try #require(index.entries.first { $0.id.hasPrefix("lodash ") })
        #expect(lodash.body.contains("OpenJS Foundation"))
        #expect(index.entries.contains { $0.id.hasPrefix("vue-router ") })
        let url = try #require(Bundle.main.url(forResource: "YueJingTavern-LICENSE", withExtension: "txt"))
        let text = try String(contentsOf: url, encoding: .utf8)
        let full = index.preamble + index.entries.map { "\n==== " + $0.id + " ====\n" + $0.body }.joined()
        #expect(full == text)
    }

    @Test func builtinsReadAsAGroupRetryAndSkipTokenizerOnInlinePages() async throws {
        let retry = StoryTavernBuiltins.Group(names: StoryTavernBuiltins.resources)
        await retry.prepare(bundle: Bundle(for: NSString.self))
        #expect(retry.scripts.isEmpty)
        await retry.prepare()
        #expect(retry.scripts.count == StoryTavernBuiltins.resources.count)
        let incomplete = StoryTavernBuiltins.Group(names: ["YueJingTavernCore", "missing-fixture"])
        await incomplete.prepare()
        #expect(incomplete.scripts.isEmpty)
        // A successful navigation with unavailable dependencies must not
        // pin the degraded page for the next visit to this exact block.
        let pool = StoryLiveWKWebViewPool.shared
        let sessionID = UUID()
        defer { pool.retireChatPages(sessionID: sessionID) }
        let style = StoryResolvedStyle.resolve(recipe: .standard, base: LibraryAppearance(colorScheme: .light, appAppearance: .mist))
        let key = StoryLiveWKWebViewPool.Key(sessionID: sessionID, blockID: "library-retry", html: "<b>ok</b>",
                                             tokens: .cached(for: style), interactiveBridgeEnabled: false,
                                             hearingScope: nil, accessID: nil)
        let degraded = pool.checkout(key)
        _ = pool.materialize(degraded)
        degraded.hasLoadedContent = true
        degraded.builtinsInstalled = !incomplete.scripts.isEmpty
        pool.release(degraded)
        let replaced = pool.checkout(key)
        #expect(replaced !== degraded)
        pool.release(replaced)
        let license = try #require(Bundle.main.url(forResource: "YueJingTavern-LICENSE", withExtension: "txt"))
        let legal = try String(contentsOf: license, encoding: .utf8)
        #expect(legal.contains("lodash 4.18.1") && legal.contains("fontawesome-free 6.5.2"))
        await StoryTavernBuiltins.prepare(inline: true)
        let controller = WKUserContentController()
        for _ in 0..<2 {
            let ready = StoryTavernBuiltins.install(into: controller, inline: true)
            try #require(ready)
            #expect(controller.userScripts.count == StoryTavernBuiltins.resources.count)
            #expect(controller.userScripts.allSatisfy { $0.injectionTime == .atDocumentStart && $0.isForMainFrameOnly })
            controller.removeAllUserScripts()
        }
    }

    @Test func workshopSuggestionRequiresTheSamePanelThroughDownloadAndCommit() throws {
        let owner = StoryPluginFileExport()
        var active = true
        var completed: [Bool] = []
        let url = "https://example.invalid/demo"
        try owner.presentWorkshop(suggestion: url, authorize: {
            if !active { throw StoryPluginCommandIssue.changed }
        }, completion: { completed.append($0) })
        let first = try #require(owner.workshop)
        #expect(first.suggestion == url && completed.isEmpty && owner.workshopSaved == 0)
        #expect(throws: StoryPluginCommandIssue.self) {
            try owner.presentWorkshop(suggestion: "", authorize: {}, completion: { _ in })
        }
        try first.authorize()
        active = false
        #expect(throws: StoryPluginCommandIssue.self) { try first.authorize() }
        owner.cancel()
        try owner.presentWorkshop(suggestion: "", authorize: {}, completion: { completed.append($0) })
        let second = try #require(owner.workshop)
        first.recordSave()
        first.complete(true)
        #expect(throws: StoryPluginCommandIssue.self) { try first.authorize() }
        #expect(owner.workshop?.id == second.id && owner.workshopSaved == 0 && completed == [false])
        try second.authorize()
        second.recordSave()
        second.complete(true)
        second.complete(false)
        #expect(owner.workshop == nil && completed == [false, true])
        try owner.presentWorkshop(suggestion: "", authorize: {}, completion: { completed.append($0) })
        let replacing = try #require(owner.workshop)
        replacing.recordSave()
        owner.cancel()
        replacing.complete(true)
        #expect(owner.workshopSaved == 1 && completed == [false, true, false])
    }

    @Test func webKitStartsAPackagedWorkerFromTheTrustedPageUsingOnlyItsOwnImports() async throws {
        let paths = try await exercise(Self.packageWorker)
        #expect(paths.isEmpty)
    }

    @Test func webKitActivatesAnInstalledModuleThroughTheProductionSchemeAndStartsItsRelativeWorker() async throws {
        let fixture = [
            "/sample/manifest.json": #"{"name":"Synthetic","js":"dist/host/start.js","hooks":{"activate":"start"}}"#,
            "/sample/dist/host/start.js": #"export {start} from "../shared/lazy.js";"#,
            "/sample/dist/shared/lazy.js": #"""
            export function start() {
              window.started++;
              window.entryURL=import.meta.url;
              const url=new URL("../assets/compute.js",import.meta.url);
              const worker=window.worker=new Worker(url,{type:'module'});
              window.result=new Promise((resolve,reject)=>{
                worker.onmessage=e=>resolve(e.data);
                worker.onerror=()=>reject(new Error("worker unavailable"));
                worker.postMessage(5);
              });
            }
            """#,
            "/sample/dist/assets/compute.js": "self.onmessage=e=>self.postMessage(e.data*3);"
        ]
        let plan = try await StoryTavernRemoteInstaller.prepareForOpenHost(
            from: "https://fixture.invalid/sample/manifest.json"
        ) { url in
            guard url.host == "fixture.invalid", let text = fixture[url.path] else { throw URLError(.badURL) }
            return Data(text.utf8)
        }
        let bundle = try #require(plan.first?.bundle)
        let mount = StoryTavernBundleMount(bundle)
        let entry = try #require(mount.address(bundle.entryPath))
        let manifest = try #require(bundle.manifest)
        let workers = try #require(bundle.workerPaths)
        #expect(workers == ["dist/assets/compute.js"])
        #expect(bundle.workerSources["dist/assets/compute.js"] == fixture["/sample/dist/assets/compute.js"])
        let item: [String: Any] = [
            "id": bundle.pluginID, "bundleRoot": mount.root, "moduleURL": entry,
            "manifest": try JSONSerialization.jsonObject(with: JSONEncoder().encode(manifest)),
            "digest": StoryPluginBundleStorage.pluginDigest(for: bundle.pluginID),
            "workerPaths": workers, "workerSources": bundle.workerSources
        ]
        let scenario = """
        window.started=0;
        const source=\(StoryTavernBrowserRuntime.payload(item));
        const host=install({automatic:false},[],[source]);
        step='load mounted entry and relative re-export';
        try {
          await host.boot(); await host.boot();
          check(window.started===1 && receipts.filter(m=>m.event==='extension_activate').length===1,
            'single named activation from mounted package');
          check(window.entryURL===source.bundleRoot+'dist/shared/lazy.js','re-export target keeps its own package URL');
          step='mounted module Worker reply';
          check(await window.result===15 && !receipts.some(m=>m.type==='runtimeIssue'),'mounted worker completed');
        } finally { window.worker?.terminate(); }
        """
        let paths = try await exercise(scenario, bundle: bundle)
        let expected = [bundle.entryPath, "dist/shared/lazy.js"].compactMap { path in
            mount.address(path).flatMap { URL(string: $0)?.path }
        }
        #expect(expected.count == 2 && Set(paths) == Set(expected))
    }

    private static let packageWorker = #"""
    const root='yuejing-st://bundle/worker/scripts/extensions/third-party/Test/';
    const text='// 🍂\nimport {next} from "./step.js"; self.onmessage=e=>postMessage(next(e.data));';
    const source={
      id:'packaged',name:'Test',source:'void 0',folder:'Test',bundleRoot:root,digest:'worker',
      workerPaths:['run.js'],workerSources:{'run.js':text,'step.js':'export const next=x=>x+1;'},
      workerImports:{'run.js':[{start:text.indexOf('./step.js'),length:'./step.js'.length,path:'step.js'}]}
    };
    const host=install({automatic:false},[],[source]);
    await host.boot();
    step='worker constructor';
    const worker=new Worker(new URL('run.js',root),{type:'module',name:'local-test'});
    try {
      step='worker dependency and reply';
      const reply=await new Promise((resolve,reject)=>{
        worker.onmessage=e=>resolve(e.data);
        worker.onerror=()=>reject(new Error('worker'));
        worker.postMessage(13);
      });
      check(reply===14 && !receipts.some(item=>item.kind==='worker'),'same-page Worker round trip');
    } finally { worker.terminate(); }
    """#

    private static let tasksAndCommands = #"""
    step='install and boot';
    window.starts=0;
    window.invocations=0;
    const task={id:'boot',name:'Boot',scope:'preset',autoRuns:true,presetStart:true,
                commands:'<<taskjs>>window.starts += 1;<</taskjs>>'};
    const button={id:8,set:'Menu',label:'Say',message:'/greet {{arg::target}}',
                  preferred:true,scopes:['chat'],index:0};
    const plugin={id:'sample',name:'Sample',source:[
      "registerMacro('fixture','local');",
      "registerSlashCommand('greet',async (_args,text)=>{window.invocations++;return '['+text+']';},['hello'],'Greet');"
    ].join('\n')};
    const runtime=install({automatic:true,quickReplies:[button]},[task],[plugin]);
    await Promise.all([runtime.boot(), runtime.boot()]);
    check(window.starts===1 && window.invocations===0,'single startup and no implicit command');
    step='host module imports';
    const ctx=await window.__yjImportHost('/scripts/st-context.js');
    const macros=await window.__yjImportHost('/scripts/macros.js');
    check(ctx.getContext().chat.length===0 && macros.MacrosParser.has('fixture') &&
          ctx.getContext().substituteParams('{{fixture}}')==='local','empty chat and macro lookup');
    step='command registration';
    const row=window.__yjPluginCommands().find(item=>item.name==='greet');
    check(row && row.registrationID && row.aliases.includes('hello'),'command registration');
    step='reviewed command';
    const output=await window.__yjRunPluginCommand(row.name,'"A | B"',row.registrationID);
    check(!output.isError && output.pipe==='[A | B]','quoted argument');
    step='quick reply';
    const qr=await window.quickReplyApi.executeQuickReply('Menu',8,{target:'river'});
    check(qr==='[river]' && window.invocations===2,'shared quick reply');
    step='rejected requests';
    const denied=await window.__yjRunPluginCommand(row.name,'one | /greet two',row.registrationID);
    const stale=await window.__yjRunPluginCommand(row.name,'repeat','stale');
    check(denied.isError && stale.isError && window.invocations===2,'reject pipeline and stale registration');
    """#

    private static let libraries = #"""
    step='local library installation';
    check(!window.TestBox && !window.starts,'fresh document');
    step='local module URL creation';
    const moduleURL=URL.createObjectURL(new Blob(['export const decorate = value => value + "!";'],
                                                {type:'application/javascript'}));
    try {
      const items=[
        {id:'client',manifest:{loadingOrder:-1,dependencies:['box','module']},
         source:"const api=await window.__yjImportHost('/lib.js');window.output=api.FixtureES(api.FixtureBox.wrap('book'));"},
        {id:'box',moduleURL:'yuejing-st://bundle/test/box.js',library:{name:'FixtureBox',style:'classic',symbol:'TestBox'}},
        {id:'module',moduleURL,library:{name:'FixtureES',style:'namedExport',symbol:'decorate'}},
        {id:'missing',moduleURL,library:{name:'Absent',style:'namedExport',symbol:'unknown'}},
        {id:'blocked',manifest:{dependencies:['missing']},source:'window.unexpected=true;'}
      ];
      step='library boot';
      const runtime=install({automatic:false},[],items);
      await runtime.boot();
      step='host library import';
      const api=await window.__yjImportHost('/lib.js');
      check(typeof window.TestBox?.wrap==='function' && window.TestBox.wrap('ok')==='[ok]' &&
            receipts.some(r=>r.type==='libraryLoaded' && r.pluginID==='box'),'classic package loaded');
      check(api.FixtureBox===window.TestBox && !window.FixtureBox &&
            !document.querySelector('script[src]'),'classic package and temporary script cleanup');
      check(typeof api.FixtureES==='function' && api.FixtureES('ok')==='ok!' &&
            receipts.some(r=>r.type==='libraryLoaded' && r.pluginID==='module'),'named export loaded');
      check(window.output==='[book]!' && api.default.FixtureES===api.FixtureES &&
            receipts.filter(r=>r.type==='libraryLoaded').length===2,'local ES export and dependent extension');
      check(!window.unexpected && !api.Absent && receipts.some(r=>r.pluginID==='missing' && r.kind==='library') &&
            receipts.some(r=>r.pluginID==='blocked' && r.kind==='dependency'),'missing export and dependency refusal');
      step='relative resident API on local package page';
      const status=await window.__yjServiceFetch(new URL('/api/backends/chat-completions/status',location.href),
                                                 {method:'POST'});
      check(status?.status===503 && (await status.json()).error==='offline','local status stays on the virtual bridge');
    } finally { URL.revokeObjectURL(moduleURL); }
    """#

    private static let panels = #"""
    step='mount panel runtime';
    const runtime=install({automatic:false},[],[]);
    const $=window.jQuery;
    let prepared=false,hits=0;
    $(function(api){prepared=api===$ && document.readyState!=='loading';});
    await window.__yjHostDOMReady;
    await runtime.boot();
    await window.__yjFlushDocumentReady();
    check(prepared,'document ready');
    $('<button>',{class:'action',text:'inspect'}).appendTo('#extensions_settings2');
    const holder=$('#extensions_settings2');
    holder.on('click.test','.action',function(e){if(e.currentTarget===this)hits++;});
    holder.find('.action').trigger('click.test');
    holder.off('.test');
    holder.find('.action').trigger('click');
    check(hits===1,'delegated event and namespace cleanup');
    const player={turn_id:'a',name:'Player',is_user:true,mes:'<b>text</b>',message_id:0};
    const actor={turn_id:'a',name:'Speaker',is_user:false,mes:'account',message_id:1,is_hearing_projection:true};
    window.__yjReplaceChat([player,actor]);
    check($('#chat > .mes').length===2 && $('.mes[is_user="true"] .mes_text').text()==='<b>text</b>' &&
          !document.querySelector('.mes_text b') && $('.mes[mesid="1"] .avatar img').attr('alt')==='Speaker',
          'projected text stays inert and uses both sides of a turn');
    const text=$('#chat .mes_text').last().get(0);
    $('<button>',{class:'extra',text:'local'}).appendTo('.mes[mesid="1"] .mes_buttons');
    await Promise.resolve();
    check(text.hidden && !document.getElementById('yj-message-tools').hidden &&
          $('.mes[data-yj-selected] .extra').length===1,'message buttons without visible history');
    window.__yjReplaceChat([{...player,mes:'edit'},actor]);
    check($('#chat .mes_text').last().get(0)===text && $('.extra').length===1,'retain unchanged controls');
    window.__yjReplaceChat([{...player,mes:'edit'}, {is_system:true,mes:'not in scope'}]);
    check(!text.isConnected && text.textContent==='' && $('.extra').length===0 &&
          $('#chat .mes_text').text()==='edit' && document.getElementById('yj-message-tools').hidden,
          'remove hidden rows and stale controls');
    """#
}
