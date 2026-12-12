import CryptoKit
import Foundation
import ReaderDomain
import SwiftUI
import UIKit
import WebKit

struct StoryHostPopupRequest: Identifiable {
    enum Kind { case text, confirm, input }
    let id = UUID()
    let sessionID: UUID
    let presentWhenInteractive: Bool
    let title: String
    let message: String
    let kind: Kind
    let defaultInput: String
    let okTitle: String
    let cancelTitle: String
    let onResolve: @MainActor (_ accepted: Bool, _ input: String?) -> Void
}

@MainActor
final class StoryHostPopupCenter: ObservableObject {
    static let shared = StoryHostPopupCenter()
    @Published var activePopup: StoryHostPopupRequest?
    private var queue: [StoryHostPopupRequest] = []

    private init() {}

    func enqueue(_ request: StoryHostPopupRequest) {
        if activePopup == nil {
            activePopup = request
        } else {
            queue.append(request)
        }
    }

    func finishCurrent(accepted: Bool, input: String?) {
        guard let current = activePopup else { return }
        activePopup = nil
        current.onResolve(accepted, input)
        if !queue.isEmpty {
            activePopup = queue.removeFirst()
        }
    }

    func cancelSession(_ sessionID: UUID) {
        if let active = activePopup, active.sessionID == sessionID {
            activePopup = nil
            active.onResolve(false, nil)
        }
        var kept: [StoryHostPopupRequest] = []
        for item in queue {
            if item.sessionID == sessionID {
                item.onResolve(false, nil)
            } else {
                kept.append(item)
            }
        }
        queue = kept
        if activePopup == nil && !queue.isEmpty {
            activePopup = queue.removeFirst()
        }
    }
}

@MainActor
final class StoryHostLiveBridgeState: ObservableObject {
    static let shared = StoryHostLiveBridgeState()
    @Published private(set) var scriptButtonsBySession: [UUID: [String]] = [:]
    var inlineEventBroadcaster: ((UUID, String, String?) -> Void)?

    private init() {}

    func updateButtons(_ buttons: [String], for sessionID: UUID) {
        if scriptButtonsBySession[sessionID] != buttons {
            scriptButtonsBySession[sessionID] = buttons
        }
    }

    func clearSession(_ sessionID: UUID) {
        scriptButtonsBySession.removeValue(forKey: sessionID)
    }
}

struct StoryHostPopupModalSheet: View {
    let request: StoryHostPopupRequest
    let appearance: LibraryAppearance
    @State private var inputText: String
    @Environment(\.dismiss) private var dismiss

    init(request: StoryHostPopupRequest, appearance: LibraryAppearance) {
        self.request = request
        self.appearance = appearance
        self._inputText = State(initialValue: request.defaultInput)
    }

    private var renderedPlainText: String {
        request.message
            .replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "</p>", with: "\n", options: .caseInsensitive)
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if !renderedPlainText.isEmpty {
                        Text(renderedPlainText)
                            .font(.subheadline)
                            .foregroundStyle(appearance.foreground)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .background(appearance.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    if request.kind == .input {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("输入内容")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(appearance.secondary)
                            TextField("请输入…", text: $inputText, axis: .vertical)
                                .lineLimit(2...6)
                                .font(.subheadline)
                                .foregroundStyle(appearance.foreground)
                                .padding(12)
                                .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(appearance.edge.opacity(0.65), lineWidth: 0.5)
                                        .allowsHitTesting(false)
                                }
                        }
                    }
                }
                .padding(16)
            }
            .background(appearance.page.ignoresSafeArea())
            .navigationTitle(request.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if request.kind != .text {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(request.cancelTitle) {
                            StoryHostPopupCenter.shared.finishCurrent(accepted: false, input: nil)
                            dismiss()
                        }
                        .foregroundStyle(appearance.secondary)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(request.okTitle) {
                        StoryHostPopupCenter.shared.finishCurrent(
                            accepted: true,
                            input: request.kind == .input ? inputText : nil
                        )
                        dismiss()
                    }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                }
            }
        }
        .interactiveDismissDisabled(request.kind == .confirm || request.kind == .input)
        .onDisappear {
            if StoryHostPopupCenter.shared.activePopup?.id == request.id {
                StoryHostPopupCenter.shared.finishCurrent(accepted: false, input: nil)
            }
        }
    }
}

@MainActor
private final class StoryPluginBundleSchemeHandler: NSObject, WKURLSchemeHandler {
    static let scheme = "yuejing-st"
    private var pluginIDsByDigest: [String: String] = [:]

    func register(pluginID: String) {
        pluginIDsByDigest[StoryPluginBundleStorage.pluginDigest(for: pluginID)] = pluginID
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url,
              url.scheme?.lowercased() == Self.scheme,
              url.host == "bundle" else {
            urlSchemeTask.didFailWithError(URLError(.unsupportedURL))
            return
        }
        let comps = url.pathComponents.filter { $0 != "/" }
        guard comps.count >= 2,
              let pluginID = pluginIDsByDigest[comps[0]] else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        let relPath = comps.dropFirst().joined(separator: "/")
        guard let asset = StoryPluginBundleStorage.asset(pluginID: pluginID, path: relPath),
              let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": asset.mimeType,
                    "Content-Length": String(asset.data.count),
                    "Access-Control-Allow-Origin": "*",
                    "Cache-Control": "no-store"
                ]
              ) else {
            urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
            return
        }
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(asset.data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
}

/// Coordinates one warm, session-scoped ST-Host `WKWebView` per active story session so plugins
/// maintain live DOM/listeners/timers across turns, share state between background hooks and the
/// interactive extensions sheet, and support the credential-free virtual `/api/backends/...` bridge.
@MainActor
final class StoryPersistentWebHostPool {
    static let shared = StoryPersistentWebHostPool()

    private var hosts: [UUID: StoryPersistentWebHost] = [:]
    private var didRegisterBridge = false

    private init() {}

    func ensureBridgeRegistered() {
        guard !didRegisterBridge else { return }
        didRegisterBridge = true
        StoryVirtualGenerationBridge.shared.registerTurnExecutor { sessionID, configuration, body, generationType, nativeToolNames, requireDirectApproval, onPartial in
            try await StoryPersistentWebHostPool.shared.executeVirtualGeneration(
                sessionID: sessionID,
                configuration: configuration,
                body: body,
                generationType: generationType,
                nativeToolNames: nativeToolNames,
                requireDirectApproval: requireDirectApproval,
                onPartial: onPartial
            )
        }
    }

    func host(for sessionID: UUID) -> StoryPersistentWebHost {
        ensureBridgeRegistered()
        if let existing = hosts[sessionID] {
            return existing
        }
        // Keep only the active theater session host resident to avoid accumulating WKWebView memory.
        for (oldID, oldHost) in hosts where oldID != sessionID {
            oldHost.teardown()
        }
        hosts.removeAll()
        let created = StoryPersistentWebHost(sessionID: sessionID)
        hosts[sessionID] = created
        return created
    }

    func existingHost(for sessionID: UUID) -> StoryPersistentWebHost? {
        hosts[sessionID]
    }

    func release(sessionID: UUID) {
        StoryHostPopupCenter.shared.cancelSession(sessionID)
        StoryHostLiveBridgeState.shared.clearSession(sessionID)
        if let existing = hosts.removeValue(forKey: sessionID) {
            existing.teardown()
        }
    }

    func triggerScriptButton(sessionID: UUID, name: String) {
        existingHost(for: sessionID)?.triggerScriptButton(name: name)
    }

    func broadcastHostEvent(sessionID: UUID, eventName: String, payloadJSON: String? = nil) {
        existingHost(for: sessionID)?.emitCustomEvent(eventName: eventName, payloadJSON: payloadJSON)
    }

    func prewarmIfNeeded(session: StorySession, presetID: String?, service: LibraryService) async {
        let host = self.host(for: session.id)
        await host.prewarmIfNeeded(session: session, presetID: presetID, service: service)
    }

    private func executeVirtualGeneration(
        sessionID: UUID,
        configuration: StoryModelConfiguration,
        body: Data,
        generationType: StoryGenerationType,
        nativeToolNames: Set<String>,
        requireDirectApproval: Bool,
        onPartial: @escaping @Sendable (String) async -> Void
    ) async throws -> StoryVirtualGenerationResult? {
        guard let host = hosts[sessionID] else { return nil }
        return try await host.performVirtualGeneration(
            configuration: configuration,
            body: body,
            generationType: generationType,
            nativeToolNames: nativeToolNames,
            requireDirectApproval: requireDirectApproval,
            onPartial: onPartial
        )
    }
}

/// Invisible 1x1 WebKit host anchor embedded inside `StorySessionTheaterView` so iOS keeps the
/// persistent `WKWebView` alive across turns without blocking layout or touches.
@MainActor
struct StoryPersistentWebHostMountView: UIViewRepresentable {
    let sessionID: UUID

    func makeUIView(context: Context) -> UIView {
        let container = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        container.backgroundColor = .clear
        container.isUserInteractionEnabled = false
        let host = StoryPersistentWebHostPool.shared.host(for: sessionID)
        host.attach(to: container, interactive: false)
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        let host = StoryPersistentWebHostPool.shared.host(for: sessionID)
        host.attachIfNotPresented(to: uiView)
    }
}

/// Interactive view used inside `StoryUniversalExtensionsHostSheet` to inspect and interact with
/// the exact live persistent `WKWebView` running for the active story session.
@MainActor
struct StoryPersistentWebHostInteractiveSheet: View {
    let sessionID: UUID
    let service: LibraryService?
    let appearance: LibraryAppearance
    @Environment(\.dismiss) private var dismiss
    @State private var isBooting = true
    @State private var statusText: String?
    @ObservedObject private var popupCenter = StoryHostPopupCenter.shared

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let statusText, !statusText.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle.fill")
                            .font(.caption)
                            .foregroundStyle(appearance.accent)
                        Text(statusText)
                            .font(.caption)
                            .foregroundStyle(appearance.foreground)
                            .lineLimit(2)
                        Spacer(minLength: 4)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(appearance.surface)
                }

                StoryPersistentWebHostInteractiveRepresentable(
                    sessionID: sessionID,
                    service: service,
                    onStatus: { msg in statusText = msg },
                    onReady: { isBooting = false }
                )
                .overlay {
                    if isBooting {
                        ProgressView("正在唤醒常驻宿主…")
                            .tint(appearance.accent)
                            .padding()
                            .background(appearance.surface, in: RoundedRectangle(cornerRadius: 12))
                    }
                }
                .ignoresSafeArea(edges: .bottom)
            }
            .background(appearance.page.ignoresSafeArea())
            .navigationTitle("通用扩展宿主 (#extensions_settings)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .font(AppVisualStyle.actionFont)
                        .foregroundStyle(appearance.accent)
                }
            }
            .onDisappear {
                StoryPersistentWebHostPool.shared.existingHost(for: sessionID)?.reclaimToBackgroundIfNeeded()
            }
            .sheet(item: Binding<StoryHostPopupRequest?>(
                get: {
                    guard let p = popupCenter.activePopup,
                          p.sessionID == sessionID,
                          p.presentWhenInteractive else { return nil }
                    return p
                },
                set: { next in
                    if next == nil { StoryHostPopupCenter.shared.finishCurrent(accepted: false, input: nil) }
                }
            )) { req in
                StoryHostPopupModalSheet(request: req, appearance: appearance)
                    .presentationDetents([.medium, .large])
            }
        }
    }
}

@MainActor
private struct StoryPersistentWebHostInteractiveRepresentable: UIViewRepresentable {
    let sessionID: UUID
    let service: LibraryService?
    let onStatus: (String) -> Void
    let onReady: () -> Void

    func makeUIView(context: Context) -> UIView {
        let container = UIView(frame: .zero)
        container.backgroundColor = .clear
        let host = StoryPersistentWebHostPool.shared.host(for: sessionID)
        host.isInteractivePresented = true
        host.interactiveNoticeHandler = onStatus
        host.attach(to: container, interactive: true)
        Task { @MainActor in
            if let service {
                await host.ensureBootstrappedForInteractiveSheet(service: service)
            }
            onReady()
        }
        return container
    }

    func updateUIView(_ uiView: UIView, context: Context) {}

    static func dismantleUIView(_ uiView: UIView, coordinator: ()) {
        // Detach back to theater background container seamlessly on next layout.
    }
}

extension StoryPersistentWebHostInteractiveRepresentable {
    func makeCoordinator() {}
}

@MainActor
final class StoryPersistentWebHost: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
    enum HookPhase {
        case chatChanged
        case preGeneration
        case postReply(replyText: String)

        var jsPhaseName: String {
            switch self {
            case .chatChanged: return "chat_changed"
            case .preGeneration: return "pre_generation"
            case .postReply: return "post_reply"
            }
        }

        var logPhase: StoryPluginExecutionEntry.Phase {
            switch self {
            case .chatChanged: return .chatChanged
            case .preGeneration: return .preGeneration
            case .postReply: return .postReply
            }
        }
    }

    struct PluginInput {
        let id: String
        let name: String
        let source: String
        let usesBrowserNetworkHook: Bool
    }

    private struct ActiveVirtualTurn {
        let onPartial: @Sendable (String) async -> Void
        let allowsTools: Bool
        var parser: StoryModelSSEParser?
        var streamedContentType: String?
        var accumulatedRaw = ""
        let continuation: CheckedContinuation<StoryVirtualGenerationResult?, Error>
    }

    private struct RawHostMessage: Sendable {
        let role: String
        let content: String
    }

    private struct RawHostCustomAPI: Sendable {
        let rawURL: String
        let model: String?
    }

    private struct NetworkAttempt {
        let index: Int
        let startedAt = ProcessInfo.processInfo.systemUptime
        let comparison: StoryPluginNetworkReceipt.Comparison?
        var received = false
        var httpFailure = false
    }

    private struct VirtualRequestContext {
        let turnReqID: String
        let startedAt = ProcessInfo.processInfo.systemUptime
        var attemptCount = 0
        var attempts: [String: NetworkAttempt] = [:]
        let configuration: StoryModelConfiguration
        let originalBody: Data
        let nativeToolNames: Set<String>
        let requireDirectApproval: Bool
        var disablesNativeToolLoop = false
        var conflictNotice: String?
        var lastUpstreamError: Error?
        var latestBackendRequestID: String?
        var reconciledBody: Data?
        var deadline: Task<Void, Never>?
        var backendStreamTasks: [String: Task<Void, Never>] = [:]
    }

    let sessionID: UUID
    let webView: WKWebView
    var isInteractivePresented = false
    var interactiveNoticeHandler: ((String) -> Void)?

    private weak var backgroundContainer: UIView?
    private var loadedFingerprint: String?
    private var inFlightBootTask: Task<Void, Never>?
    private var bootContinuation: CheckedContinuation<Void, Never>?
    private var pendingHookContinuation: CheckedContinuation<Bool, Never>?
    private var pendingPhaseID: String?
    private var hostBusy = false
    private var hostWaiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []
    private var tornDown = false
    private var hasCardScripts = false

    // Serializes snapshot mutation across actor suspension points without blocking WebKit callbacks.
    private func acquireHost() async -> Bool {
        guard !tornDown, !Task.isCancelled else { return false }
        if !hostBusy { hostBusy = true; return true }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                hostWaiters.append((id, continuation))
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, let index = self.hostWaiters.firstIndex(where: { $0.id == id }) else { return }
                self.hostWaiters.remove(at: index).continuation.resume(returning: false)
            }
        }
    }

    private func releaseHost() {
        if hostWaiters.isEmpty { hostBusy = false }
        else { hostWaiters.removeFirst().continuation.resume(returning: true) }
    }
    private var bootTimeout: Task<Void, Never>?
    private var hookTimeout: Task<Void, Never>?
    private var isPageLoaded = false
    private var externalAllowedOnBoot = StoryPluginBridgeSettings.allowsExternalNetwork()

    // Active turn/hook state mutated from JS bridge callbacks
    private var activeService: LibraryService?
    private var activePreset: StoryPresetVersion?
    private var hasRealPreset = false
    private var allPresetsPayloadJSON = "[]"
    private var activeVariables: [String: String] = [:]
    private var snapshotTurnsByID: [UUID: StoryTurn] = [:]
    private var pendingTurnEdits: [UUID: (action: String?, narration: String?)] = [:]
    private var persistedUpdatedTurns: [StoryTurn] = []
    private var didMutatePreset = false
    private var didMutateVariables = false
    private var pluginErrorsByID: [String: String] = [:]
    private var injectionCount = 0
    private var variableChangeCount = 0
    private var presetChangeCount = 0
    private var messageEditCount = 0
    private let schemeHandler = StoryPluginBundleSchemeHandler()

    // Virtual fetch & turn driver tracking
    private var activeVirtualRequestContext: VirtualRequestContext?
    private var activeVirtualTurns: [String: ActiveVirtualTurn] = [:]
    private var externalFetchTasks: [String: Task<Void, Never>] = [:]

    init(sessionID: UUID) {
        self.sessionID = sessionID
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.setURLSchemeHandler(schemeHandler, forURLScheme: StoryPluginBundleSchemeHandler.scheme)
        let controller = WKUserContentController()
        config.userContentController = controller
        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
        wv.isOpaque = false
        wv.backgroundColor = .clear
        self.webView = wv
        super.init()
        controller.add(self, name: "xbTaskBridge")
        wv.navigationDelegate = self
        wv.uiDelegate = self
    }

    private func finishPageWaiters(error: Error) {
        loadedFingerprint = nil
        for task in externalFetchTasks.values { task.cancel() }
        externalFetchTasks.removeAll()
        inFlightBootTask?.cancel()
        inFlightBootTask = nil
        if let ctx = activeVirtualRequestContext {
            finishBackendStreams(turnReqID: ctx.turnReqID, abort: true)
        }
        isPageLoaded = false
        let turns = activeVirtualTurns
        activeVirtualTurns.removeAll()
        for turn in turns.values { turn.continuation.resume(throwing: error) }
        finishHook(timedOut: true)
        finishBoot()
    }

    func teardown() {
        tornDown = true
        for waiter in hostWaiters { waiter.continuation.resume(returning: false) }
        hostWaiters.removeAll()
        finishPageWaiters(error: CancellationError())
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "xbTaskBridge")
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.removeFromSuperview()
    }

    func attach(to container: UIView, interactive: Bool) {
        if !interactive {
            backgroundContainer = container
        }
        if webView.superview !== container {
            webView.removeFromSuperview()
            webView.frame = container.bounds
            webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.addSubview(webView)
        }
        webView.isUserInteractionEnabled = interactive
    }

    func attachIfNotPresented(to bgContainer: UIView) {
        backgroundContainer = bgContainer
        guard !isInteractivePresented else { return }
        if webView.superview !== bgContainer {
            attach(to: bgContainer, interactive: false)
        }
    }

    private func runScriptIgnoringResult(_ script: String) {
        webView.evaluateJavaScript(script + "\n; void 0;", completionHandler: nil)
    }

    func reclaimToBackgroundIfNeeded() {
        isInteractivePresented = false
        interactiveNoticeHandler = nil
        runScriptIgnoringResult("window.syncPresetEntriesToHost && window.syncPresetEntriesToHost();")
        if let bg = backgroundContainer {
            attach(to: bg, interactive: false)
        }
    }

    func triggerScriptButton(name: String) {
        guard isPageLoaded else { return }
        let lit = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(name)
        let js = """
        (function(title){
          if (window.__stEventSource && window.__stEventSource.emit) {
            window.__stEventSource.emit('button:' + title);
            window.__stEventSource.emit('xb_script_btn_' + title);
          }
        })(\(lit));
        """
        runScriptIgnoringResult(js)
    }

    func emitCustomEvent(eventName: String, payloadJSON: String? = nil) {
        guard isPageLoaded else { return }
        let nameLit = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(eventName)
        let argLiteral = payloadJSON ?? "null"
        let js = "window.__stEventSource && window.__stEventSource.emit && window.__stEventSource.emit(\(nameLit), \(argLiteral));"
        runScriptIgnoringResult(js)
    }

    // MARK: - Lifecycle Hook Entry Points

    func runHooks(
        session: StorySession,
        preset: StoryPresetVersion?,
        turns: [StoryTurn],
        modelName: String?,
        service: LibraryService,
        phase: HookPhase
    ) async -> (preset: StoryPresetVersion?, updatedTurns: [StoryTurn]) {
        guard await acquireHost() else { return (preset, []) }
        defer { releaseHost() }
        guard !tornDown, !Task.isCancelled else { return (preset, []) }
        hasCardScripts = session.profile?.tavernCard?.helperScripts?.contains { $0.enabled && !$0.content.isEmpty } == true
        let masterEnabled = StoryCustomScheduledTaskStore.isMasterEnabled()
        let hookTasks: [StoryPresetScheduledTask] = masterEnabled ? (preset?.scheduledTasks ?? []).filter {
            $0.autoEnabled && !$0.disabled && !$0.buttonActivated && $0.scaffold.isEmpty
                && $0.commands.localizedCaseInsensitiveContains("<<taskjs>>")
        } : []
        let plugins = Self.enabledPluginInputs(session: session)
        if hookTasks.isEmpty && plugins.isEmpty {
            return (preset, [])
        }
        for plugin in plugins { schemeHandler.register(pluginID: plugin.id) }

        let startedUptime = ProcessInfo.processInfo.systemUptime
        let basePreset = preset ?? Self.emptyPresetPlaceholder()
        self.activeService = service
        self.activePreset = basePreset
        self.hasRealPreset = (preset != nil)
        self.snapshotTurnsByID = Dictionary(uniqueKeysWithValues: turns.map { ($0.id, $0) })
        self.pendingTurnEdits = [:]
        self.persistedUpdatedTurns = []
        self.didMutatePreset = false
        self.didMutateVariables = false
        self.pluginErrorsByID = [:]
        self.injectionCount = 0
        self.variableChangeCount = 0
        self.presetChangeCount = 0
        self.messageEditCount = 0

        let vars = (try? await service.storyTavernVariables(sessionID: session.id)) ?? [:]
        self.activeVariables = vars
        self.allPresetsPayloadJSON = await Self.serializeAllPresetsJSON(service: service)

        let allowExt = StoryPluginBridgeSettings.allowsExternalNetwork()
        let fingerprint = Self.makeFingerprint(
            presetID: preset?.summary.id,
            hookTasks: hookTasks,
            plugins: plugins,
            allowExternalNet: allowExt
        )

        if loadedFingerprint != fingerprint || !isPageLoaded {
            guard !Task.isCancelled, !tornDown else { return (preset, []) }
            await ensureBooted(
                fingerprint: fingerprint,
                session: session,
                preset: basePreset,
                hookTasks: hookTasks,
                plugins: plugins,
                turns: turns,
                variables: vars,
                modelName: modelName,
                allowExternalNet: allowExt
            )
        }

        let timedOut = await dispatchPhaseEvent(
            phase: phase,
            preset: basePreset,
            turns: turns,
            variables: vars,
            name1: Self.resolvedUserName(session: session),
            name2: Self.resolvedCharName(session: session),
            modelName: modelName
        )

        guard !Task.isCancelled else { return (preset, []) }

        if didMutateVariables {
            try? await service.importStoryVariables(
                StoryVariableSnapshot(sessionID: session.id, values: activeVariables)
            )
        }
        var finalPreset = activePreset
        if didMutatePreset, hasRealPreset, let updated = finalPreset {
            if let saved = try? await service.updateStoryPresetVersion(updated) {
                finalPreset = saved
                activePreset = saved
            }
        }
        if !pendingTurnEdits.isEmpty {
            for (turnID, edit) in pendingTurnEdits {
                guard !Task.isCancelled, let snapshot = snapshotTurnsByID[turnID] else { continue }
                if let saved = try? await service.editStoryTurn(
                    sessionID: session.id,
                    turnID: turnID,
                    action: edit.action,
                    narration: edit.narration,
                    expected: snapshot
                ) {
                    persistedUpdatedTurns.append(saved)
                }
            }
        }

        let durationMs = Int((ProcessInfo.processInfo.systemUptime - startedUptime) * 1000)
        if plugins.count + hookTasks.count > 1, injectionCount > 0 || variableChangeCount > 0 || presetChangeCount > 0 || messageEditCount > 0 {
            StoryPluginExecutionLogCenter.shared.record(.init(
                sessionID: session.id, pluginID: "host-phase-total", pluginName: "宿主事件 · 阶段合计",
                phase: phase.logPhase, engine: .wkWebViewHost, status: timedOut ? .timedOut : .effective,
                durationMs: durationMs, promptInjectionsCount: injectionCount, variableUpdatesCount: variableChangeCount,
                presetChangesCount: presetChangeCount, messageEditsCount: messageEditCount
            ))
        }
        let attributable = plugins.count == 1 && hookTasks.isEmpty
        for plugin in plugins {
            let err = pluginErrorsByID[plugin.id]
            let hasEffects = attributable && (injectionCount > 0 || variableChangeCount > 0 || presetChangeCount > 0 || messageEditCount > 0)
            let status: StoryPluginExecutionEntry.Status
            let detail: String
            if let err, !err.isEmpty {
                status = .failed
                detail = err
            } else if timedOut {
                status = .timedOut
                detail = "常驻宿主事件等待超时（4.5s）"
            } else if hasEffects {
                status = .effective
                detail = "宿主事件已产生改动，网络请求另计。"
            } else if plugin.usesBrowserNetworkHook {
                status = StoryPluginBridgeSettings.isVirtualFetchBridgeActive() ? .noOp : .partialNetworkOnly
                detail = StoryPluginBridgeSettings.isVirtualFetchBridgeActive()
                    ? "脚本声明了网络钩子，实际请求以共享链路回执为准。"
                    : "虚拟网络桥当前已暂停或被绕过"
            } else {
                status = .noOp
                detail = "常驻宿主已加载，本轮事件未产生变量或提示词变动"
            }
            StoryPluginExecutionLogCenter.shared.record(.init(
                sessionID: session.id,
                pluginID: plugin.id,
                pluginName: plugin.name,
                phase: phase.logPhase,
                engine: .wkWebViewHost,
                status: status,
                durationMs: durationMs,
                promptInjectionsCount: attributable ? injectionCount : 0,
                variableUpdatesCount: attributable ? variableChangeCount : 0,
                presetChangesCount: attributable ? presetChangeCount : 0,
                messageEditsCount: attributable ? messageEditCount : 0,
                detailSummary: detail
            ))
        }

        return (hasRealPreset ? finalPreset : preset, persistedUpdatedTurns)
    }

    func prewarmIfNeeded(session: StorySession, presetID: String?, service: LibraryService) async {
        guard await acquireHost() else { return }
        defer { releaseHost() }
        guard !tornDown, !Task.isCancelled else { return }
        let masterEnabled = StoryCustomScheduledTaskStore.isMasterEnabled()
        var preset: StoryPresetVersion?
        if let presetID {
            preset = try? await service.store.storyPreset(id: presetID)
        }
        let hookTasks: [StoryPresetScheduledTask] = masterEnabled ? (preset?.scheduledTasks ?? []).filter {
            $0.autoEnabled && !$0.disabled && !$0.buttonActivated && $0.scaffold.isEmpty
                && $0.commands.localizedCaseInsensitiveContains("<<taskjs>>")
        } : []
        let plugins = Self.enabledPluginInputs(session: session)
        guard !hookTasks.isEmpty || !plugins.isEmpty else { return }
        for plugin in plugins { schemeHandler.register(pluginID: plugin.id) }
        let allowExt = StoryPluginBridgeSettings.allowsExternalNetwork()
        let fp = Self.makeFingerprint(presetID: preset?.summary.id, hookTasks: hookTasks, plugins: plugins, allowExternalNet: allowExt)
        guard loadedFingerprint != fp || !isPageLoaded else { return }

        let turns = (try? await service.store.storyTurns(sessionID: session.id)) ?? []
        let vars = (try? await service.storyTavernVariables(sessionID: session.id)) ?? [:]
        self.activeService = service
        self.activeVariables = vars
        self.allPresetsPayloadJSON = await Self.serializeAllPresetsJSON(service: service)
        self.activePreset = preset ?? Self.emptyPresetPlaceholder()
        self.hasRealPreset = (preset != nil)
        self.snapshotTurnsByID = Dictionary(uniqueKeysWithValues: turns.map { ($0.id, $0) })
        await ensureBooted(
            fingerprint: fp,
            session: session,
            preset: self.activePreset ?? Self.emptyPresetPlaceholder(),
            hookTasks: hookTasks,
            plugins: plugins,
            turns: turns,
            variables: vars,
            modelName: (try? StoryModelVault.load())?.model,
            allowExternalNet: allowExt
        )
    }

    func ensureBootstrappedForInteractiveSheet(service: LibraryService) async {
        guard await acquireHost() else { return }
        defer { releaseHost() }
        guard !tornDown, !Task.isCancelled else { return }
        self.activeService = service
        let sessions = (try? await service.store.storySessions()) ?? []
        guard let session = sessions.first(where: { $0.id == sessionID }) else { return }
        var preset: StoryPresetVersion?
        if let pid = session.presetID {
            preset = try? await service.store.storyPreset(id: pid)
        }
        let turns = (try? await service.store.storyTurns(sessionID: sessionID)) ?? []
        let plugins = Self.enabledPluginInputs(session: session)
        for plugin in plugins { schemeHandler.register(pluginID: plugin.id) }
        let masterEnabled = StoryCustomScheduledTaskStore.isMasterEnabled()
        let hookTasks: [StoryPresetScheduledTask] = masterEnabled ? (preset?.scheduledTasks ?? []).filter {
            $0.autoEnabled && !$0.disabled && !$0.buttonActivated && $0.scaffold.isEmpty
                && $0.commands.localizedCaseInsensitiveContains("<<taskjs>>")
        } : []
        let allowExt = StoryPluginBridgeSettings.allowsExternalNetwork()
        let fp = Self.makeFingerprint(presetID: preset?.summary.id, hookTasks: hookTasks, plugins: plugins, allowExternalNet: allowExt)
        if loadedFingerprint != fp || !isPageLoaded {
            let vars = (try? await service.storyTavernVariables(sessionID: sessionID)) ?? [:]
            self.activeVariables = vars
            self.allPresetsPayloadJSON = await Self.serializeAllPresetsJSON(service: service)
            self.activePreset = preset ?? Self.emptyPresetPlaceholder()
            self.hasRealPreset = (preset != nil)
            self.snapshotTurnsByID = Dictionary(uniqueKeysWithValues: turns.map { ($0.id, $0) })
            await ensureBooted(
                fingerprint: fp,
                session: session,
                preset: self.activePreset ?? Self.emptyPresetPlaceholder(),
                hookTasks: hookTasks,
                plugins: plugins,
                turns: turns,
                variables: vars,
                modelName: (try? StoryModelVault.load())?.model,
                allowExternalNet: allowExt
            )
        }
    }

    // MARK: - Virtual Generation (/api/backends/...)

    func performVirtualGeneration(
        configuration: StoryModelConfiguration,
        body: Data,
        generationType: StoryGenerationType,
        nativeToolNames: Set<String>,
        requireDirectApproval: Bool,
        onPartial: @escaping @Sendable (String) async -> Void
    ) async throws -> StoryVirtualGenerationResult? {
        guard await acquireHost() else { throw CancellationError() }
        defer { releaseHost() }
        try Task.checkCancellation()
        guard !tornDown else { throw CancellationError() }
        guard StoryPluginBridgeSettings.isVirtualFetchBridgeActive(), isPageLoaded,
              hasCardScripts || !Self.enabledPluginInputs().isEmpty else { return nil }

        // Sample the live settings in the same WebKit round trip as the hook check.
        let hookedSource = try? await webView.evaluateJavaScript("""
            (() => {
              if (typeof window.fetch !== 'function' || window.fetch === window.__stOrigFetch) return null;
              const source = window.oai_settings?.chat_completion_source;
              return typeof source === 'string' ? source : 'custom';
            })()
            """)
        guard let source = hookedSource as? String else { return nil }
        let pluginBody = StoryToolCoordinationGuard.prepareVirtualPluginRequestBody(
            body, generationType: generationType, chatCompletionSource: source
        )
        guard let bodyString = String(data: pluginBody, encoding: .utf8) else {
            return nil
        }

        try Task.checkCancellation()
        guard isPageLoaded else { throw StoryModelTransportError.network }
        guard activeVirtualRequestContext == nil else { throw StoryGenerationError.busy }
        let turnReqID = "vturn_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        self.activeVirtualRequestContext = VirtualRequestContext(
            turnReqID: turnReqID,
            configuration: configuration,
            originalBody: body,
            nativeToolNames: nativeToolNames,
            requireDirectApproval: requireDirectApproval
        )
        var completed = false
        defer {
            finishBackendStreams(turnReqID: turnReqID, abort: !completed)
        }

        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<StoryVirtualGenerationResult?, Error>) in
                self.activeVirtualTurns[turnReqID] = ActiveVirtualTurn(
                    onPartial: onPartial,
                    allowsTools: !nativeToolNames.isEmpty,
                    parser: nil,
                    streamedContentType: nil,
                    accumulatedRaw: "",
                    continuation: cont
                )
                let timeout = max(10, configuration.runtime.totalTimeoutSeconds) + 5
                self.activeVirtualRequestContext?.deadline = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(timeout))
                    guard !Task.isCancelled else { return }
                    self?.abortVirtualTurn(turnReqID, error: URLError(.timedOut))
                }
                let reqLiteral = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(turnReqID)
                let bodyLiteral = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(bodyString)
                // WebKit must receive a primitive, not the async function's Promise.
                let js = """
                (() => {
                  if (typeof window.__stExecuteTurnFetch !== 'function') return false;
                  void window.__stExecuteTurnFetch(\(reqLiteral), \(bodyLiteral));
                  return true;
                })()
                """
                self.webView.evaluateJavaScript(js) { [weak self] value, error in
                    guard let self else { return }
                    if error != nil {
                        self.abortVirtualTurn(turnReqID, error: StoryModelTransportError.network)
                    } else if (value as? Bool) != true {
                        self.fallbackIfNotStarted(turnReqID)
                    }
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.abortVirtualTurn(turnReqID, error: CancellationError())
            }
        }
        try Task.checkCancellation()
        completed = result != nil
        return result
    }

    private func fallbackIfNotStarted(_ turnReqID: String) {
        guard let ctx = activeVirtualRequestContext, ctx.turnReqID == turnReqID else { return }
        // Never replay a request that may already have reached the upstream service.
        guard ctx.latestBackendRequestID == nil else {
            abortVirtualTurn(turnReqID, error: StoryModelTransportError.network)
            return
        }
        activeVirtualTurns.removeValue(forKey: turnReqID)?.continuation.resume(returning: nil)
    }

    private func abortVirtualTurn(_ turnReqID: String, error: Error) {
        guard let entry = activeVirtualTurns.removeValue(forKey: turnReqID) else { return }
        finishBackendStreams(turnReqID: turnReqID, abort: true)
        entry.continuation.resume(throwing: error)
    }

    // Only the shared bridge can attest to the final request. Transient routing IDs stay in memory.
    private func recordAttempt(_ attempt: NetworkAttempt, failed: Bool) {
        var stages: [StoryPluginNetworkReceipt.Stage] = [.hookDetected, .enteredBackendBridge]
        if let comparison = attempt.comparison {
            stages.append(comparison.bodyChanged ? .bodyModified : .bodyUnchanged)
        } else {
            stages.append(.fallbackOrFailed)
        }
        if attempt.received { stages.append(.responseReceived) }
        if failed && attempt.comparison != nil { stages.append(.fallbackOrFailed) }
        StoryPluginExecutionLogCenter.shared.record(.init(
            sessionID: sessionID, pluginID: "virtual-fetch-bridge", pluginName: "共享网络链路",
            phase: .preGeneration, engine: .wkWebViewHost, status: failed ? .failed : .effective,
            durationMs: Int((ProcessInfo.processInfo.systemUptime - attempt.startedAt) * 1000),
            networkReceipt: .init(stages: stages, comparison: attempt.comparison, attempt: attempt.index)
        ))
    }

    private func finishAttempt(turnReqID: String, reqID: String, failed: Bool) {
        guard activeVirtualRequestContext?.turnReqID == turnReqID,
              let attempt = activeVirtualRequestContext?.attempts.removeValue(forKey: reqID) else { return }
        recordAttempt(attempt, failed: failed || attempt.httpFailure)
    }

    private func finishBackendStreams(turnReqID: String, abort: Bool) {
        guard let ctx = activeVirtualRequestContext, ctx.turnReqID == turnReqID else { return }
        activeVirtualRequestContext = nil
        ctx.deadline?.cancel()
        for task in ctx.backendStreamTasks.values { task.cancel() }
        for attempt in ctx.attempts.values { recordAttempt(attempt, failed: true) }
        var stages: [StoryPluginNetworkReceipt.Stage] = [.hookDetected]
        if ctx.attemptCount > 0 { stages.append(.enteredBackendBridge) }
        stages.append(abort ? .fallbackOrFailed : .responseParsed)
        StoryPluginExecutionLogCenter.shared.record(.init(
            sessionID: sessionID, pluginID: "virtual-fetch-bridge", pluginName: "共享网络链路",
            phase: .preGeneration, engine: .wkWebViewHost, status: abort ? .failed : .effective,
            durationMs: Int((ProcessInfo.processInfo.systemUptime - ctx.startedAt) * 1000),
            networkReceipt: .init(stages: stages)
        ))
        if isPageLoaded && (abort || !ctx.backendStreamTasks.isEmpty) {
            let literal = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(turnReqID)
            runScriptIgnoringResult("window.__stAbortAllVirtualFetches && window.__stAbortAllVirtualFetches(\(literal));")
        }
    }

    // MARK: - WKNavigationDelegate & Boot / Phase Dispatch

    nonisolated func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isPageLoaded = false
            self.finishPageWaiters(error: StoryModelTransportError.network)
        }
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor [weak self] in
            guard let self, self.bootContinuation != nil else { return }
            self.isPageLoaded = true
            self.finishBoot()
        }
    }

    private func finishBoot() {
        bootTimeout?.cancel()
        bootTimeout = nil
        let pending = bootContinuation
        bootContinuation = nil
        pending?.resume()
    }

    private func ensureBooted(
        fingerprint: String,
        session: StorySession,
        preset: StoryPresetVersion,
        hookTasks: [StoryPresetScheduledTask],
        plugins: [PluginInput],
        turns: [StoryTurn],
        variables: [String: String],
        modelName: String?,
        allowExternalNet: Bool
    ) async {
        while let running = inFlightBootTask {
            await running.value
        }
        guard !tornDown, !Task.isCancelled, activeVirtualRequestContext == nil,
              loadedFingerprint != fingerprint || !isPageLoaded else { return }
        hasCardScripts = plugins.contains { $0.id.hasPrefix("card-script::") }
        self.externalAllowedOnBoot = allowExternalNet
        let bootTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, self.activeVirtualRequestContext == nil else { return }
            await self.reloadHostHTML(
                session: session,
                preset: preset,
                hookTasks: hookTasks,
                plugins: plugins,
                turns: turns,
                variables: variables,
                modelName: modelName,
                allowExternalNet: allowExternalNet
            )
            guard !Task.isCancelled, self.isPageLoaded else { return }
            self.loadedFingerprint = fingerprint
        }
        inFlightBootTask = bootTask
        await bootTask.value
        if inFlightBootTask == bootTask {
            inFlightBootTask = nil
        }
    }

    private func reloadHostHTML(
        session: StorySession,
        preset: StoryPresetVersion,
        hookTasks: [StoryPresetScheduledTask],
        plugins: [PluginInput],
        turns: [StoryTurn],
        variables: [String: String],
        modelName: String?,
        allowExternalNet: Bool
    ) async {
        isPageLoaded = false
        let html = makePersistentHostHTML(
            session: session,
            preset: preset,
            hookTasks: hookTasks,
            plugins: plugins,
            turns: turns,
            variables: variables,
            modelName: modelName,
            allowExternalNet: allowExternalNet
        )
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            self.finishBoot()
            self.bootContinuation = cont
            self.webView.loadHTMLString(html, baseURL: URL(string: "https://localhost/"))
            self.bootTimeout = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(5))
                guard !Task.isCancelled, let self, self.bootContinuation != nil else { return }
                self.isPageLoaded = true
                self.finishBoot()
            }
        }
        guard !Task.isCancelled, isPageLoaded else { return }
        // Give initial synchronous/microtask plugin registrations a tick before resolving
        await waitForHookDrain(timeoutNanoseconds: 1_500_000_000) { phaseLiteral in
            let js = "window.__stBootPluginsOnce && window.__stBootPluginsOnce(\(phaseLiteral));"
            self.runScriptIgnoringResult(js)
        }
    }

    private func dispatchPhaseEvent(
        phase: HookPhase,
        preset: StoryPresetVersion,
        turns: [StoryTurn],
        variables: [String: String],
        name1: String,
        name2: String,
        modelName: String?
    ) async -> Bool {
        let statePayload: [String: Any] = [
            "phase": phase.jsPhaseName,
            "replyText": {
                if case .postReply(let txt) = phase { return txt }
                return ""
            }(),
            "presetName": preset.summary.name,
            "name1": name1,
            "name2": name2,
            "variables": variables,
            "globalVariables": StoryGlobalVariablesStore.load(),
            "allPresetsJSON": allPresetsPayloadJSON,
            "chatJSON": StoryTaskJSWebViewRepresentable.Coordinator.serializeChatForJS(turns: turns, name1: name1, name2: name2),
            "oaiJSON": StoryTaskJSWebViewRepresentable.Coordinator.serializeOAISettingsForJS(preset.entries, modelName: modelName)
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: statePayload),
              let jsonStr = String(data: data, encoding: .utf8) else {
            return false
        }
        return await waitForHookDrain(timeoutNanoseconds: 4_500_000_000) { phaseLiteral in
            let literal = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(jsonStr)
            let js = "window.__stDispatchHostPhase && window.__stDispatchHostPhase(\(literal), \(phaseLiteral));"
            self.runScriptIgnoringResult(js)
        }
    }

    @discardableResult
    private func waitForHookDrain(timeoutNanoseconds: UInt64, trigger: (String) -> Void) async -> Bool {
        guard isPageLoaded, !Task.isCancelled, !tornDown else { return true }
        let phaseID = UUID().uuidString
        return await withCheckedContinuation { cont in
            self.pendingPhaseID = phaseID
            self.pendingHookContinuation = cont
            self.hookTimeout = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: timeoutNanoseconds)
                guard !Task.isCancelled, self?.pendingPhaseID == phaseID else { return }
                self?.finishHook(timedOut: true)
            }
            trigger(StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(phaseID))
        }
    }

    private func finishHook(timedOut: Bool) {
        pendingPhaseID = nil
        hookTimeout?.cancel()
        hookTimeout = nil
        let pending = pendingHookContinuation
        pendingHookContinuation = nil
        pending?.resume(returning: timedOut)
    }

    // MARK: - WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        handleBridgeMessage(message.body)
    }

    private func handleBridgeMessage(_ rawBody: Any) {
        guard let dict = rawBody as? [String: Any],
              let type = dict["type"] as? String else { return }

        switch type {
        case "hookDone":
            guard let phaseID = dict["phaseID"] as? String, phaseID == pendingPhaseID else { return }
            finishHook(timedOut: false)

        case "scriptError":
            guard let phaseID = dict["phaseID"] as? String, phaseID == pendingPhaseID,
                  let pluginID = dict["pluginID"] as? String else { return }
            let summary = dict["kind"] as? String == "load" ? "扩展脚本加载失败" : "扩展事件执行失败"
            pluginErrorsByID[pluginID] = summary
            interactiveNoticeHandler?(summary)

        case "syncWebStorage":
            if let items = dict["items"] as? [String: Any] {
                StoryTaskJSWebViewRepresentable.Coordinator.persistWebStorageFromJS(items)
            }

        case "syncExtensionSettings":
            if let raw = dict["data"] as? [String: Any] {
                StoryTaskJSWebViewRepresentable.Coordinator.persistExtensionSettingsFromJS(raw)
            }

        case "syncPresetEntries":
            let orderArray = (dict["order"] as? [[String: Any]]) ?? []
            let promptsArray = (dict["prompts"] as? [[String: Any]]) ?? []
            applySyncPresetEntries(order: orderArray, prompts: promptsArray)

        case "replaceVariables":
            if let rawVars = dict["variables"] as? [String: Any] {
                applyReplaceVariables(rawVars)
            }

        case "setGlobalVar":
            if let key = (dict["key"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty {
                let rawVal = dict["value"]
                let strVal: String?
                if rawVal == nil || rawVal is NSNull {
                    strVal = nil
                } else if let s = rawVal as? String {
                    strVal = s
                } else if let n = rawVal as? NSNumber {
                    strVal = n.stringValue
                } else if let raw = rawVal, JSONSerialization.isValidJSONObject(raw),
                          let data = try? JSONSerialization.data(withJSONObject: raw),
                          let json = String(data: data, encoding: .utf8) {
                    strVal = json
                } else {
                    strVal = nil
                }
                StoryGlobalVariablesStore.set(strVal, forKey: key)
                variableChangeCount += 1
            }

        case "replaceGlobalVariables":
            if let rawVars = dict["variables"] as? [String: Any] {
                var nextGlobals: [String: String] = [:]
                for (key, value) in rawVars {
                    if let s = value as? String { nextGlobals[key] = s }
                    else if let n = value as? NSNumber { nextGlobals[key] = n.stringValue }
                    else if JSONSerialization.isValidJSONObject(value),
                            let data = try? JSONSerialization.data(withJSONObject: value),
                            let json = String(data: data, encoding: .utf8) {
                        nextGlobals[key] = json
                    }
                }
                StoryGlobalVariablesStore.save(nextGlobals)
                variableChangeCount += 1
            }

        case "syncScriptButtons":
            if let names = dict["buttons"] as? [String] {
                StoryHostLiveBridgeState.shared.updateButtons(names, for: sessionID)
            }

        case "callGenericPopup":
            let callId = (dict["callId"] as? String) ?? ""
            let html = (dict["html"] as? String) ?? ""
            let title = (dict["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let kindRaw = (dict["popupType"] as? String) ?? "text"
            let defaultInput = (dict["inputValue"] as? String) ?? ""
            let okTitle = (dict["okButton"] as? String) ?? "确定"
            let cancelTitle = (dict["cancelButton"] as? String) ?? "取消"
            handleCallGenericPopup(
                callId: callId,
                title: title.isEmpty ? "扩展交互弹窗" : title,
                message: html,
                kindRaw: kindRaw,
                defaultInput: defaultInput,
                okTitle: okTitle,
                cancelTitle: cancelTitle
            )

        case "triggerSlash":
            let callId = (dict["callId"] as? String) ?? ""
            let script = (dict["script"] as? String) ?? ""
            Task { @MainActor [weak self] in
                await self?.handleTriggerSlash(callId: callId, script: script)
            }

        case "loadPreset":
            let callId = (dict["callId"] as? String) ?? ""
            let name = (dict["name"] as? String) ?? ""
            Task { @MainActor [weak self] in
                await self?.handleLoadPreset(callId: callId, name: name)
            }

        case "setChatMessages":
            if let updates = dict["updates"] as? [[String: Any]] {
                for row in updates {
                    guard let turnIDStr = row["turn_id"] as? String,
                          let turnID = UUID(uuidString: turnIDStr),
                          let isUser = row["is_user"] as? Bool,
                          let text = row["message"] as? String else { continue }
                    var current = pendingTurnEdits[turnID] ?? (nil, nil)
                    if isUser { current.action = text } else { current.narration = text }
                    pendingTurnEdits[turnID] = current
                    messageEditCount += 1
                }
            }

        case "injectPrompts":
            if let items = dict["items"] as? [[String: Any]] {
                let parsed: [StoryHostPromptInjection] = items.compactMap { raw in
                    guard let id = (raw["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !id.isEmpty,
                          let content = raw["content"] as? String else { return nil }
                    let role = (raw["role"] as? String) ?? "system"
                    let position = (raw["position"] as? String) ?? "before_prompt"
                    let depth = (raw["depth"] as? Int) ?? (raw["depth"] as? NSNumber)?.intValue ?? 0
                    let order = (raw["order"] as? Int) ?? (raw["order"] as? NSNumber)?.intValue ?? 0
                    return StoryHostPromptInjection(id: id, role: role, content: content, position: position, depth: depth, order: order)
                }
                if !parsed.isEmpty {
                    injectionCount += parsed.count
                    StoryHostPromptInjectionStore.upsert(parsed, sessionID: sessionID)
                }
            }

        case "uninjectPrompts":
            if let ids = dict["ids"] as? [String], !ids.isEmpty {
                StoryHostPromptInjectionStore.remove(ids: ids, sessionID: sessionID)
            }

        case "notice":
            if let msg = dict["message"] as? String, !msg.isEmpty {
                interactiveNoticeHandler?(msg)
            }

        case "generateRaw":
            let callId = (dict["callId"] as? String) ?? ""
            let prompt = (dict["prompt"] as? String) ?? ""
            let systemPrompt = dict["systemPrompt"] as? String
            let orderedMessages: [RawHostMessage]? = (dict["messages"] as? [[String: Any]])?.compactMap { row in
                guard let content = row["content"] as? String else { return nil }
                let rawRole = (row["role"] as? String) ?? "user"
                let role = ["system", "assistant", "user"].contains(rawRole) ? rawRole : "user"
                return RawHostMessage(role: role, content: content)
            }
            let customAPI: RawHostCustomAPI? = {
                guard let raw = dict["customAPI"] as? [String: Any],
                      let rawURL = (raw["apiurl"] as? String) ?? (raw["url"] as? String) else { return nil }
                let model = (raw["model"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                return RawHostCustomAPI(rawURL: rawURL, model: model)
            }()
            Task { @MainActor [weak self] in
                await self?.handleGenerateRaw(
                    callId: callId,
                    prompt: prompt,
                    systemPrompt: systemPrompt,
                    orderedMessages: orderedMessages,
                    customAPI: customAPI
                )
            }

        case "getWorldbook":
            let callId = (dict["callId"] as? String) ?? ""
            let name = (dict["name"] as? String) ?? "default"
            Task { @MainActor [weak self] in
                await self?.handleGetWorldbook(callId: callId, name: name)
            }

        case "upsertWorldbookEntries":
            let callId = (dict["callId"] as? String) ?? ""
            let name = (dict["name"] as? String) ?? "default"
            let entries: [StoryWorldBookRecord] = ((dict["entries"] as? [[String: Any]]) ?? []).compactMap { item in
                let content = (item["content"] as? String) ?? ""
                guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
                let id = (item["uid"] as? String) ?? (item["id"] as? String) ?? UUID().uuidString
                let keywords: [String] = (item["key"] as? [String])
                    ?? (item["keys"] as? [String])
                    ?? (item["keywords"] as? [String])
                    ?? []
                let constant = (item["constant"] as? Bool) ?? false
                let enabled = (item["enabled"] as? Bool) ?? true
                let priority = (item["order"] as? Int) ?? (item["priority"] as? Int) ?? 0
                let scanDepth = (item["depth"] as? Int) ?? 4
                let groupName = (item["name"] as? String) ?? name
                return StoryWorldBookRecord(
                    id: id,
                    sessionID: sessionID,
                    keywords: keywords,
                    content: content,
                    constant: constant,
                    priority: priority,
                    scanDepth: max(0, scanDepth),
                    position: .beforeHistory,
                    enabled: enabled,
                    groupName: groupName
                )
            }
            Task { @MainActor [weak self] in
                await self?.handleUpsertWorldbookEntries(callId: callId, entries: entries)
            }

        case "virtualBackendFetch":
            handleVirtualBackendFetch(dict)

        case "virtualBackendAbort":
            if let turnReqID = dict["turnReqId"] as? String,
               activeVirtualRequestContext?.turnReqID == turnReqID,
               let reqID = dict["reqId"] as? String {
                activeVirtualRequestContext?.backendStreamTasks.removeValue(forKey: reqID)?.cancel()
                finishAttempt(turnReqID: turnReqID, reqID: reqID, failed: true)
            }

        case "virtualExternalFetch":
            handleVirtualExternalFetch(dict)

        case "virtualTurnNotHooked":
            if let turnReqID = dict["turnReqId"] as? String {
                fallbackIfNotStarted(turnReqID)
            }

        case "virtualTurnChunk":
            handleVirtualTurnChunk(dict)

        case "virtualTurnDone":
            handleVirtualTurnDone(dict)

        case "virtualTurnError":
            handleVirtualTurnError(dict)

        default:
            break
        }
    }

    // MARK: - Virtual Fetch Handlers (Main Vault Bridge + External Sub-API Proxy)

    private func handleVirtualBackendFetch(_ dict: [String: Any]) {
        guard let reqID = dict["reqId"] as? String else { return }
        guard let ctx = activeVirtualRequestContext,
              let turnReqID = dict["turnReqId"] as? String, turnReqID == ctx.turnReqID,
              activeVirtualTurns[turnReqID] != nil, ctx.backendStreamTasks[reqID] == nil else {
            sendJSStreamError(reqID: reqID, message: "No active story generation context.")
            return
        }
        let rawBodyText = (dict["body"] as? String) ?? "{}"
        let pluginData = Data(rawBodyText.utf8)
        let reconciled = StoryToolCoordinationGuard.reconcile(
            originalBody: ctx.originalBody,
            pluginBody: pluginData,
            nativeToolNames: ctx.nativeToolNames
        )
        var updatedCtx = ctx
        if reconciled.disablesNativeToolLoop {
            updatedCtx.disablesNativeToolLoop = true
        }
        if let notice = reconciled.conflictNotice {
            updatedCtx.conflictNotice = notice
        }
        updatedCtx.latestBackendRequestID = reqID
        updatedCtx.attemptCount += 1
        updatedCtx.attempts[reqID] = NetworkAttempt(index: updatedCtx.attemptCount, comparison: reconciled.comparison)
        updatedCtx.reconciledBody = reconciled.mergedBody
        updatedCtx.lastUpstreamError = nil
        activeVirtualRequestContext = updatedCtx

        let config = ctx.configuration
        let approval = ctx.requireDirectApproval
        let dispatchHeaders: @MainActor @Sendable (Int, String) -> Void = { [weak self] status, contentType in
            guard self?.ownsBackendStream(turnReqID: turnReqID, reqID: reqID) == true else { return }
            self?.activeVirtualRequestContext?.attempts[reqID]?.received = true
            self?.activeVirtualRequestContext?.attempts[reqID]?.httpFailure = !(200..<300).contains(status)
            self?.sendJSStreamHeaders(reqID: reqID, status: status, contentType: contentType)
        }
        let dispatchChunk: @MainActor @Sendable (String) -> Void = { [weak self] b64 in
            guard self?.ownsBackendStream(turnReqID: turnReqID, reqID: reqID) == true else { return }
            self?.sendJSStreamChunk(reqID: reqID, base64Chunk: b64)
        }
        let task = Task { @MainActor [weak self] in
            do {
                try await StoryModelTransport.streamRawExchange(
                    configuration: config,
                    body: reconciled.mergedBody,
                    requireDirectApproval: approval,
                    onHeaders: { status, contentType in
                        await dispatchHeaders(status, contentType)
                    },
                    onChunk: { chunkData in
                        await dispatchChunk(chunkData.base64EncodedString())
                    }
                )
                guard !Task.isCancelled, let self, self.ownsBackendStream(turnReqID: turnReqID, reqID: reqID) else { return }
                self.activeVirtualRequestContext?.backendStreamTasks.removeValue(forKey: reqID)
                self.finishAttempt(turnReqID: turnReqID, reqID: reqID, failed: false)
                self.sendJSStreamEnd(reqID: reqID)
            } catch {
                guard !Task.isCancelled, let self, self.ownsBackendStream(turnReqID: turnReqID, reqID: reqID) else { return }
                self.activeVirtualRequestContext?.backendStreamTasks.removeValue(forKey: reqID)
                self.finishAttempt(turnReqID: turnReqID, reqID: reqID, failed: true)
                if self.activeVirtualRequestContext?.latestBackendRequestID == reqID {
                    self.activeVirtualRequestContext?.lastUpstreamError = error
                }
                self.sendJSStreamError(reqID: reqID, message: StoryAuxiliaryModelFailure.safeMessage(for: error))
            }
        }
        activeVirtualRequestContext?.backendStreamTasks[reqID] = task
    }

    private func ownsBackendStream(turnReqID: String, reqID: String) -> Bool {
        activeVirtualRequestContext?.turnReqID == turnReqID &&
            activeVirtualRequestContext?.backendStreamTasks[reqID] != nil && activeVirtualTurns[turnReqID] != nil
    }

    private func handleVirtualExternalFetch(_ dict: [String: Any]) {
        guard let reqID = dict["reqId"] as? String else { return }
        guard StoryPluginBridgeSettings.allowsExternalNetwork() else {
            sendJSExternalResponse(reqID: reqID, status: 403, headers: [:], bodyBase64: Data("{\"error\":\"External network disabled in YueJing settings\"}".utf8).base64EncodedString())
            return
        }
        let rawURLString = (dict["url"] as? String) ?? ""
        let targetURL = Self.resolveExternalURL(rawURLString)
        guard let url = targetURL,
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            sendJSExternalError(reqID: reqID, message: "Unsupported external URL scheme")
            return
        }

        let method = ((dict["method"] as? String) ?? "GET").uppercased()
        let headers = (dict["headers"] as? [String: String]) ?? [:]
        let bodyString = dict["body"] as? String

        let task = Task { @MainActor [weak self] in
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.timeoutIntervalForRequest = 60
            config.timeoutIntervalForResource = 120
            let session = URLSession(configuration: config)
            defer { session.invalidateAndCancel() }

            var req = URLRequest(url: url)
            req.httpMethod = method
            req.timeoutInterval = 60
            for (k, v) in headers {
                let lower = k.lowercased()
                if lower != "host" && lower != "content-length" {
                    req.setValue(v, forHTTPHeaderField: k)
                }
            }
            if let bodyString, method != "GET", method != "HEAD" {
                req.httpBody = Data(bodyString.utf8)
            }

            do {
                let (data, response) = try await session.data(for: req)
                let http = response as? HTTPURLResponse
                let status = http?.statusCode ?? 200
                var respHeaders: [String: String] = [:]
                if let fields = http?.allHeaderFields {
                    for (k, v) in fields {
                        if let ks = k as? String, let vs = v as? String {
                            respHeaders[ks] = vs
                        }
                    }
                }
                let b64 = data.prefix(8 * 1024 * 1024).base64EncodedString()
                guard !Task.isCancelled else { return }
                self?.externalFetchTasks.removeValue(forKey: reqID)
                self?.sendJSExternalResponse(reqID: reqID, status: status, headers: respHeaders, bodyBase64: b64)
            } catch {
                guard !Task.isCancelled else { return }
                self?.externalFetchTasks.removeValue(forKey: reqID)
                self?.sendJSExternalError(reqID: reqID, message: StoryAuxiliaryModelFailure.safeMessage(for: error))
            }
        }
        externalFetchTasks[reqID] = task
    }

    private func handleVirtualTurnChunk(_ dict: [String: Any]) {
        guard let turnReqID = dict["turnReqId"] as? String,
              var entry = activeVirtualTurns[turnReqID] else { return }
        let status = (dict["status"] as? Int) ?? 200
        let contentType = (dict["contentType"] as? String) ?? "text/event-stream"
        let chunkText = (dict["textChunk"] as? String) ?? ""
        guard (200..<300).contains(status), !chunkText.isEmpty else { return }

        entry.streamedContentType = contentType
        let tail = entry.accumulatedRaw.suffix(7)
        let sample = (tail.count == 7 ? "x" : "") + String(tail) + chunkText
        let isStream = entry.parser != nil || StoryVirtualResponseParser.isEventStream(sample, contentType: contentType)
        entry.accumulatedRaw += chunkText
        if isStream {
            let input = entry.parser == nil ? entry.accumulatedRaw : chunkText
            var parser = entry.parser ?? StoryModelSSEParser(format: .stream, allowsTools: entry.allowsTools)
            var shouldEmitPartial = false
            do {
                for byte in input.utf8 {
                    if try parser.feed(byte) { shouldEmitPartial = true }
                }
            } catch {
                // Preserve the preview only. Final validation replays the full transformed response.
                entry.parser = parser
                activeVirtualTurns[turnReqID] = entry
                return
            }
            entry.parser = parser
            let currentText = parser.text
            if shouldEmitPartial, !currentText.isEmpty {
                let partial = entry.onPartial
                Task { await partial(currentText) }
            }
        }
        activeVirtualTurns[turnReqID] = entry
    }

    private func handleVirtualTurnDone(_ dict: [String: Any]) {
        guard let turnReqID = dict["turnReqId"] as? String,
              let entry = activeVirtualTurns.removeValue(forKey: turnReqID) else { return }
        let status = (dict["status"] as? Int) ?? 200
        let contentType = (dict["contentType"] as? String) ?? entry.streamedContentType ?? "text/event-stream"
        let fullText = (dict["fullText"] as? String) ?? entry.accumulatedRaw
        let ctx = activeVirtualRequestContext

        guard (200..<300).contains(status) else {
            entry.continuation.resume(throwing: StoryModelTransportError.http(status))
            return
        }

        let effectiveRaw = fullText.isEmpty ? entry.accumulatedRaw : fullText
        do {
            let parsed = try StoryVirtualResponseParser.validatedResponse(
                rawBody: effectiveRaw,
                contentType: contentType,
                allowsTools: !(ctx?.disablesNativeToolLoop ?? false) && entry.allowsTools
            )
            entry.continuation.resume(returning: StoryVirtualGenerationResult(
                text: parsed.text,
                rawCalls: parsed.toolCalls,
                disablesNativeToolLoop: ctx?.disablesNativeToolLoop ?? false,
                conflictNotice: ctx?.conflictNotice,
                reconciledBody: ctx?.reconciledBody
            ))
        } catch {
            // An incomplete reply is recoverable preview text, never a committed turn.
            if let preview = entry.parser?.text, !preview.isEmpty {
                Task { @MainActor in
                    await entry.onPartial(preview)
                    entry.continuation.resume(throwing: error)
                }
            } else {
                entry.continuation.resume(throwing: error)
            }
        }
    }

    private func handleVirtualTurnError(_ dict: [String: Any]) {
        guard let turnReqID = dict["turnReqId"] as? String,
              let entry = activeVirtualTurns.removeValue(forKey: turnReqID) else { return }
        // Plugin exceptions may contain endpoint details or raw response data.
        let upstreamError = activeVirtualRequestContext?.lastUpstreamError
        entry.continuation.resume(throwing: upstreamError ?? StoryModelTransportError.network)
    }

    // MARK: - JS Callback Helpers

    private func sendJSStreamHeaders(reqID: String, status: Int, contentType: String) {
        let r = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(reqID)
        let ct = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(contentType)
        runScriptIgnoringResult("window.__stVirtualStreamHeaders && window.__stVirtualStreamHeaders(\(r), \(status), \(ct));")
    }

    private func sendJSStreamChunk(reqID: String, base64Chunk: String) {
        let r = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(reqID)
        let b = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(base64Chunk)
        runScriptIgnoringResult("window.__stVirtualStreamChunk && window.__stVirtualStreamChunk(\(r), \(b));")
    }

    private func sendJSStreamEnd(reqID: String) {
        let r = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(reqID)
        runScriptIgnoringResult("window.__stVirtualStreamEnd && window.__stVirtualStreamEnd(\(r));")
    }

    private func sendJSStreamError(reqID: String, message: String) {
        let r = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(reqID)
        let m = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(message)
        runScriptIgnoringResult("window.__stVirtualStreamError && window.__stVirtualStreamError(\(r), \(m));")
    }

    private func sendJSExternalResponse(reqID: String, status: Int, headers: [String: String], bodyBase64: String) {
        let r = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(reqID)
        let hdrData = (try? JSONSerialization.data(withJSONObject: headers)) ?? Data("{}".utf8)
        let hdrJSON = String(data: hdrData, encoding: .utf8) ?? "{}"
        let b = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(bodyBase64)
        runScriptIgnoringResult("window.__stVirtualExtResponse && window.__stVirtualExtResponse(\(r), \(status), \(hdrJSON), \(b));")
    }

    private func sendJSExternalError(reqID: String, message: String) {
        let r = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(reqID)
        let m = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(message)
        runScriptIgnoringResult("window.__stVirtualExtError && window.__stVirtualExtError(\(r), \(m));")
    }

    private func resolveHostCallRaw(callId: String, rawJSON: String, error: String?) async {
        guard !callId.isEmpty else { return }
        let cLiteral = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(callId)
        let eLiteral = error.map { StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral($0) } ?? "null"
        _ = try? await webView.evaluateJavaScript("window.__stResolveHostCall && window.__stResolveHostCall(\(cLiteral), \(rawJSON), \(eLiteral)); void 0;")
    }

    private func handleGenerateRaw(
        callId: String,
        prompt: String,
        systemPrompt: String?,
        orderedMessages: [RawHostMessage]? = nil,
        customAPI: RawHostCustomAPI? = nil
    ) async {
        guard !callId.isEmpty else { return }
        guard let service = activeService else {
            await resolveHostCallRaw(callId: callId, rawJSON: "\"\"", error: "故事服务未就绪")
            return
        }
        var targetConfig = try? StoryModelVault.load()
        if let customAPI,
           externalAllowedOnBoot,
           let customURL = Self.resolveExternalURL(customAPI.rawURL) {
            let customModel = customAPI.model
            let fallbackModel = targetConfig?.model ?? "gpt-4o-mini"
            targetConfig = StoryModelConfiguration(
                endpoint: customURL,
                model: (customModel?.isEmpty == false ? customModel! : fallbackModel),
                runtime: targetConfig?.runtime ?? .default
            )
        }
        guard let config = targetConfig else {
            await resolveHostCallRaw(callId: callId, rawJSON: "\"\"", error: "模型未配置")
            return
        }
        let transport = StoryModelTransport(configuration: config) { cfg, body in
            try await StoryModelTransport.complete(configuration: cfg, body: body, requireDirectApproval: true) { _ in }
        }
        do {
            let reply: String
            if let orderedMessages, !orderedMessages.isEmpty {
                let chatRows: [[String: String]] = orderedMessages.map { row in
                    ["role": row.role, "content": row.content]
                }
                let reqPayload: [String: Any] = ["model": config.model, "stream": false, "messages": chatRows]
                let reqBody = try JSONSerialization.data(withJSONObject: reqPayload)
                reply = try await transport.fetch(config, reqBody)
            } else {
                reply = try await service.runStoryHostRawGeneration(
                    sessionID: sessionID,
                    prompt: prompt,
                    systemPrompt: systemPrompt,
                    transport: transport
                )
            }
            let literal = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(reply)
            await resolveHostCallRaw(callId: callId, rawJSON: literal, error: nil)
        } catch {
            await resolveHostCallRaw(callId: callId, rawJSON: "\"\"", error: error.localizedDescription)
        }
    }

    private func handleCallGenericPopup(
        callId: String,
        title: String,
        message: String,
        kindRaw: String,
        defaultInput: String,
        okTitle: String,
        cancelTitle: String
    ) {
        let kind: StoryHostPopupRequest.Kind = {
            switch kindRaw.lowercased() {
            case "confirm", "2": return .confirm
            case "input", "3": return .input
            default: return .text
            }
        }()
        StoryHostPopupCenter.shared.enqueue(StoryHostPopupRequest(
            sessionID: sessionID,
            presentWhenInteractive: isInteractivePresented,
            title: title,
            message: message,
            kind: kind,
            defaultInput: defaultInput,
            okTitle: okTitle,
            cancelTitle: cancelTitle
        ) { [weak self] accepted, inputText in
            guard let self, !callId.isEmpty else { return }
            Task { @MainActor in
                if kind == .input {
                    let resultJSON = accepted
                        ? StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(inputText ?? "")
                        : "null"
                    await self.resolveHostCallRaw(callId: callId, rawJSON: resultJSON, error: nil)
                } else {
                    await self.resolveHostCallRaw(callId: callId, rawJSON: accepted ? "1" : "0", error: nil)
                }
            }
        })
    }

    private func handleLoadPreset(callId: String, name: String) async {
        guard !callId.isEmpty else { return }
        guard let service = activeService else {
            await resolveHostCallRaw(callId: callId, rawJSON: "false", error: "服务未就绪")
            return
        }
        let targetName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !targetName.isEmpty,
              let allPresets = try? await service.store.storyPresets(),
              let matchSummary = allPresets.first(where: { $0.name == targetName }),
              let loaded = try? await service.store.storyPreset(id: matchSummary.id) else {
            await resolveHostCallRaw(callId: callId, rawJSON: "false", error: nil)
            return
        }
        activePreset = loaded
        hasRealPreset = true
        let oaiJSON = StoryTaskJSWebViewRepresentable.Coordinator.serializeOAISettingsForJS(
            loaded.entries,
            modelName: (try? StoryModelVault.load())?.model
        )
        let nameLit = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(loaded.summary.name)
        _ = try? await webView.evaluateJavaScript("""
            if (window.__stApplyActivePresetPayload) {
              void window.__stApplyActivePresetPayload(\(nameLit), \(oaiJSON));
            }
        """)
        await resolveHostCallRaw(callId: callId, rawJSON: "true", error: nil)
    }

    private func handleTriggerSlash(callId: String, script: String) async {
        let commands = StorySTscriptCommandParser.splitCommands(script)
        var lastResult = ""
        for command in commands {
            switch command {
            case .setVariable(let key, let value):
                StoryBranchVariableAccessor.write(value, at: key, in: &activeVariables)
                didMutateVariables = true
                variableChangeCount += 1
                lastResult = StoryBranchVariableAccessor.read(key, in: activeVariables) ?? value
            case .getVariable(let key):
                lastResult = StoryBranchVariableAccessor.read(key, in: activeVariables) ?? ""
            case .getGlobalVariable(let key):
                lastResult = StoryGlobalVariablesStore.get(key) ?? ""
            case .setGlobalVariable(let key, let value):
                StoryGlobalVariablesStore.set(value, forKey: key)
                lastResult = value
            case .addVariable(let key, let delta):
                let existing = StoryBranchVariableAccessor.read(key, in: activeVariables) ?? "0"
                let next: String = {
                    if let l = Double(existing), let r = Double(delta) {
                        let s = l + r
                        return (s.rounded() == s && abs(s) < 1e15) ? String(Int64(s)) : String(s)
                    }
                    return existing + delta
                }()
                StoryBranchVariableAccessor.write(next, at: key, in: &activeVariables)
                didMutateVariables = true
                lastResult = next
            case .incVariable(let key):
                let cur = Double(StoryBranchVariableAccessor.read(key, in: activeVariables) ?? "0") ?? 0
                let val = cur + 1
                let next = (val.rounded() == val && abs(val) < 1e15) ? String(Int64(val)) : String(val)
                StoryBranchVariableAccessor.write(next, at: key, in: &activeVariables)
                didMutateVariables = true
                lastResult = next
            case .decVariable(let key):
                let cur = Double(StoryBranchVariableAccessor.read(key, in: activeVariables) ?? "0") ?? 0
                let val = cur - 1
                let next = (val.rounded() == val && abs(val) < 1e15) ? String(Int64(val)) : String(val)
                StoryBranchVariableAccessor.write(next, at: key, in: &activeVariables)
                didMutateVariables = true
                lastResult = next
            case .addGlobalVariable(let key, let delta):
                let cur = StoryGlobalVariablesStore.get(key) ?? "0"
                let next: String = {
                    if let l = Double(cur), let r = Double(delta) {
                        let s = l + r
                        return (s.rounded() == s && abs(s) < 1e15) ? String(Int64(s)) : String(s)
                    }
                    return cur + delta
                }()
                StoryGlobalVariablesStore.set(next, forKey: key)
                lastResult = next
            case .incGlobalVariable(let key):
                let cur = Double(StoryGlobalVariablesStore.get(key) ?? "0") ?? 0
                let val = cur + 1
                let next = (val.rounded() == val && abs(val) < 1e15) ? String(Int64(val)) : String(val)
                StoryGlobalVariablesStore.set(next, forKey: key)
                lastResult = next
            case .decGlobalVariable(let key):
                let cur = Double(StoryGlobalVariablesStore.get(key) ?? "0") ?? 0
                let val = cur - 1
                let next = (val.rounded() == val && abs(val) < 1e15) ? String(Int64(val)) : String(val)
                StoryGlobalVariablesStore.set(next, forKey: key)
                lastResult = next
            case .inject(let id, let content, let position, let depth):
                let item = StoryHostPromptInjection(id: id, role: "system", content: content, position: position, depth: depth, order: 0)
                StoryHostPromptInjectionStore.upsert([item], sessionID: sessionID)
                injectionCount += 1
                lastResult = content
            case .flushInject(let id):
                if let id, !id.isEmpty {
                    StoryHostPromptInjectionStore.remove(ids: [id], sessionID: sessionID)
                } else {
                    StoryHostPromptInjectionStore.save([], sessionID: sessionID)
                }
                lastResult = ""
            case .setLorebook(let title, let content):
                if let service = activeService {
                    let rec = StoryWorldBookRecord(id: UUID().uuidString, sessionID: sessionID, keywords: [title], content: content, groupName: "default")
                    try? await service.saveStoryWorldBookEntry(rec)
                    lastResult = content
                }
            case .setPresetEntryEnabled(let identifier, let enabled):
                if var preset = activePreset,
                   let idx = preset.entries.firstIndex(where: { $0.identifier == identifier || $0.name == identifier }) {
                    preset.entries[idx].enabled = enabled
                    activePreset = preset
                    didMutatePreset = true
                    presetChangeCount += 1
                    lastResult = enabled ? "true" : "false"
                }
            case .echo(let text):
                if !text.isEmpty { interactiveNoticeHandler?(text) }
                lastResult = text
            case .gen(let prompt), .genRaw(let prompt):
                if let service = activeService, let cfg = try? StoryModelVault.load() {
                    let transport = StoryModelTransport(configuration: cfg) { c, body in
                        try await StoryModelTransport.complete(configuration: c, body: body, requireDirectApproval: true) { _ in }
                    }
                    lastResult = (try? await service.runStoryHostRawGeneration(sessionID: sessionID, prompt: prompt, systemPrompt: nil, transport: transport)) ?? ""
                }
            case .getChatMessages, .getLorebook, .getPreset, .setInput, .appendInput, .send, .sendAs, .trigger:
                break
            }
        }
        if didMutateVariables, let service = activeService {
            try? await service.importStoryVariables(StoryVariableSnapshot(sessionID: sessionID, values: activeVariables))
        }
        let lit = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(lastResult)
        await resolveHostCallRaw(callId: callId, rawJSON: lit, error: nil)
    }

    // MARK: - WKUIDelegate (Interactive Popups / Alerts / Prompts)

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        nil
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable () -> Void
    ) {
        StoryHostPopupCenter.shared.enqueue(StoryHostPopupRequest(
            sessionID: sessionID,
            presentWhenInteractive: isInteractivePresented,
            title: "插件提示",
            message: message,
            kind: .text,
            defaultInput: "",
            okTitle: "好",
            cancelTitle: "取消"
        ) { _, _ in
            completionHandler()
        })
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        StoryHostPopupCenter.shared.enqueue(StoryHostPopupRequest(
            sessionID: sessionID,
            presentWhenInteractive: isInteractivePresented,
            title: "请确认",
            message: message,
            kind: .confirm,
            defaultInput: "",
            okTitle: "确定",
            cancelTitle: "取消"
        ) { accepted, _ in
            completionHandler(accepted)
        })
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable (String?) -> Void
    ) {
        StoryHostPopupCenter.shared.enqueue(StoryHostPopupRequest(
            sessionID: sessionID,
            presentWhenInteractive: isInteractivePresented,
            title: "请输入",
            message: prompt,
            kind: .input,
            defaultInput: defaultText ?? "",
            okTitle: "确定",
            cancelTitle: "取消"
        ) { accepted, input in
            completionHandler(accepted ? input : nil)
        })
    }

    private func handleGetWorldbook(callId: String, name: String) async {
        guard !callId.isEmpty else { return }
        guard let service = activeService else {
            await resolveHostCallRaw(callId: callId, rawJSON: "[]", error: nil)
            return
        }
        do {
            let records = try await service.storyWorldBookEntries(sessionID: sessionID)
            let mapped: [[String: Any]] = records.map { rec in
                [
                    "uid": rec.id,
                    "id": rec.id,
                    "name": rec.groupName ?? name,
                    "key": rec.keywords,
                    "keys": rec.keywords,
                    "content": rec.content,
                    "constant": rec.constant,
                    "enabled": rec.enabled,
                    "order": rec.priority,
                    "priority": rec.priority,
                    "depth": rec.scanDepth
                ]
            }
            let data = (try? JSONSerialization.data(withJSONObject: mapped, options: [])) ?? Data("[]".utf8)
            let json = String(data: data, encoding: .utf8) ?? "[]"
            await resolveHostCallRaw(callId: callId, rawJSON: json, error: nil)
        } catch {
            await resolveHostCallRaw(callId: callId, rawJSON: "[]", error: error.localizedDescription)
        }
    }

    private func handleUpsertWorldbookEntries(callId: String, entries: [StoryWorldBookRecord]) async {
        guard let service = activeService else {
            if !callId.isEmpty {
                await resolveHostCallRaw(callId: callId, rawJSON: "false", error: "服务不可用")
            }
            return
        }
        do {
            for record in entries {
                try await service.saveStoryWorldBookEntry(record)
            }
            if !callId.isEmpty {
                await resolveHostCallRaw(callId: callId, rawJSON: "true", error: nil)
            }
        } catch {
            if !callId.isEmpty {
                await resolveHostCallRaw(callId: callId, rawJSON: "false", error: error.localizedDescription)
            }
        }
    }

    // MARK: - State Sync Helpers

    private func applyReplaceVariables(_ rawVars: [String: Any]) {
        var normalized: [String: String] = [:]
        for (key, value) in rawVars {
            if let text = value as? String {
                normalized[key] = text
            } else if let number = value as? NSNumber {
                normalized[key] = number.stringValue
            } else if JSONSerialization.isValidJSONObject(value),
                      let data = try? JSONSerialization.data(withJSONObject: value),
                      let json = String(data: data, encoding: .utf8) {
                normalized[key] = json
            }
        }
        if normalized != activeVariables {
            variableChangeCount += abs(normalized.count - activeVariables.count) + 1
            activeVariables = normalized
            didMutateVariables = true
        }
    }

    private func applySyncPresetEntries(order: [[String: Any]], prompts: [[String: Any]]) {
        guard hasRealPreset, var version = activePreset else { return }
        let (reconciled, changed) = StoryTaskJSWebViewRepresentable.Coordinator.mergedPresetEntries(
            existing: version.entries,
            order: order,
            prompts: prompts
        )
        if changed {
            version.entries = reconciled
            activePreset = version
            didMutatePreset = true
            presetChangeCount += 1
        }
    }

    // MARK: - Static Utilities

    static func enabledPluginInputs(session: StorySession? = nil) -> [PluginInput] {
        var list: [PluginInput] = StoryDeclarativePluginSettings.enabledPlugins().compactMap { plugin in
            let trimmed = plugin.scriptSource?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !trimmed.isEmpty else { return nil }
            return PluginInput(
                id: plugin.id,
                name: plugin.name,
                source: trimmed,
                usesBrowserNetworkHook: StoryTavernPluginMapper.requiresBrowserNetworkHook(trimmed)
            )
        }
        if let cardScripts = session?.profile?.tavernCard?.helperScripts {
            for script in cardScripts where script.enabled {
                let trimmed = script.content.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                list.append(PluginInput(
                    id: "card-script::\(script.id)",
                    name: script.name,
                    source: trimmed,
                    usesBrowserNetworkHook: StoryTavernPluginMapper.requiresBrowserNetworkHook(trimmed)
                ))
            }
        }
        return list
    }

    private static func serializeAllPresetsJSON(service: LibraryService) async -> String {
        let summaries = (try? await service.store.storyPresets()) ?? []
        let rows: [[String: Any]] = summaries.map { s in
            ["id": s.id, "name": s.name, "canSelect": s.canSelect]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: rows),
              let json = String(data: data, encoding: .utf8) else { return "[]" }
        return json
    }

    private static func resolveExternalURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("/proxy/") {
            let tail = String(trimmed.dropFirst("/proxy/".count))
            let decoded = tail.removingPercentEncoding ?? tail
            return URL(string: decoded)
        }
        if let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            if url.host == "localhost" && url.path.hasPrefix("/proxy/") {
                let tail = String(url.path.dropFirst("/proxy/".count))
                let decoded = tail.removingPercentEncoding ?? tail
                return URL(string: decoded)
            }
            return url
        }
        return nil
    }

    private static func emptyPresetPlaceholder() -> StoryPresetVersion {
        StoryPresetVersion(
            summary: StoryPresetSummary(id: "persistent-st-host", name: "Default", canSelect: false),
            entries: [],
            issues: [],
            parameters: [:],
            ignoredFields: [],
            regexRules: []
        )
    }

    private static func resolvedUserName(session: StorySession) -> String {
        let trimmed = session.roleName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "User" : trimmed
    }

    private static func resolvedCharName(session: StorySession) -> String {
        let trimmed = session.bookTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Character" : trimmed
    }

    private static func makeFingerprint(
        presetID: String?,
        hookTasks: [StoryPresetScheduledTask],
        plugins: [PluginInput],
        allowExternalNet: Bool
    ) -> String {
        func digest(_ text: String) -> String {
            Data(SHA256.hash(data: Data(text.utf8))).base64EncodedString()
        }
        let taskSig = hookTasks.map { "\($0.id):\(digest($0.commands))" }.joined(separator: ",")
        let pluginSig = plugins.map { "\($0.id):\(digest($0.source))" }.joined(separator: ",")
        return "\(presetID ?? "nil")|\(taskSig)|\(pluginSig)|ext:\(allowExternalNet)"
    }

    // MARK: - Persistent ST-Host HTML Builder (No CSP restriction; Live Virtual Fetch + External CORS Proxy)

    private func makePersistentHostHTML(
        session: StorySession,
        preset: StoryPresetVersion,
        hookTasks: [StoryPresetScheduledTask],
        plugins: [PluginInput],
        turns: [StoryTurn],
        variables: [String: String],
        modelName: String?,
        allowExternalNet: Bool
    ) -> String {
        let masterTasksEnabled = StoryCustomScheduledTaskStore.isMasterEnabled()
        let name1 = Self.resolvedUserName(session: session)
        let name2 = Self.resolvedCharName(session: session)
        let tasksPayload = StoryTaskJSWebViewRepresentable.Coordinator.serializeTasksForJS(preset.scheduledTasks)
        let oaiSettingsPayload = StoryTaskJSWebViewRepresentable.Coordinator.serializeOAISettingsForJS(preset.entries, modelName: modelName)
        let hiddenModelControls = StoryTaskJSWebViewRepresentable.Coordinator.hiddenModelControlsHTML(modelName: modelName)
        let chatPayload = StoryTaskJSWebViewRepresentable.Coordinator.serializeChatForJS(turns: turns, name1: name1, name2: name2)
        let variablesPayload = StoryTaskJSWebViewRepresentable.Coordinator.serializeVariablesForJS(variables)
        let savedProfilesPayload = StoryTaskJSWebViewRepresentable.Coordinator.serializeSavedProfilesForJS()
        let persistedStoragePayload = StoryTaskJSWebViewRepresentable.Coordinator.serializePersistedWebStorageForJS()
        let persistedExtSettingsPayload = StoryTaskJSWebViewRepresentable.Coordinator.serializePersistedExtensionSettingsForJS()
        let initialButtonsPayload: String = {
            let btns = StoryDeclarativePluginSettings.enabledPlugins().flatMap { plugin in
                StoryDeclarativePluginSettings.loadMetadataMap()[plugin.id]?.scriptButtons ?? []
            }
            guard let data = try? JSONSerialization.data(withJSONObject: btns),
                  let str = String(data: data, encoding: .utf8) else { return "[]" }
            return str
        }()
        let globalVarsPayload: String = {
            let g = StoryGlobalVariablesStore.load()
            guard let data = try? JSONSerialization.data(withJSONObject: g),
                  let str = String(data: data, encoding: .utf8) else { return "{}" }
            return str
        }()
        let presetNameJSON = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(preset.summary.name)
        let name1JSON = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(name1)
        let name2JSON = StoryTaskJSWebViewRepresentable.Coordinator.jsonLiteral(name2)
        let jqShim = StoryTaskJSWebViewRepresentable.Coordinator.jQueryShimJS()
        let tasksEnabledLiteral = masterTasksEnabled ? "true" : "false"
        let allowExtLiteral = allowExternalNet ? "true" : "false"

        var bundleCSSTags = ""
        var scriptItems: [[String: Any]] = []
        for task in hookTasks {
            let cleaned = StoryTaskJSWebViewRepresentable.Coordinator.stripTaskJSTag(from: task.commands)
            let rewritten = StoryTaskJSWebViewRepresentable.Coordinator.rewriteRelativeImports(in: cleaned)
            let b64 = Data(rewritten.utf8).base64EncodedString()
            scriptItems.append(["id": task.id, "b64": b64])
        }
        for plugin in plugins {
            let bundle = StoryPluginBundleStorage.load(forPluginID: plugin.id)
            if let cssText = bundle?.cssText, !cssText.isEmpty {
                let safeCSS = cssText.replacingOccurrences(of: "</style>", with: "<\\/style>", options: .caseInsensitive)
                bundleCSSTags += "\n<style data-plugin-id=\"\(plugin.id)\">\n\(safeCSS)\n</style>"
            }
            if let bundle, bundle.files.count > 1 {
                let digest = StoryPluginBundleStorage.pluginDigest(for: plugin.id)
                let moduleURL = "\(StoryPluginBundleSchemeHandler.scheme)://bundle/\(digest)/\(bundle.entryPath)"
                scriptItems.append(["id": plugin.id, "moduleURL": moduleURL])
            } else {
                let cleaned = StoryTaskJSWebViewRepresentable.Coordinator.stripTaskJSTag(from: plugin.source)
                let rewritten = StoryTaskJSWebViewRepresentable.Coordinator.rewriteRelativeImports(in: cleaned)
                let b64 = Data(rewritten.utf8).base64EncodedString()
                scriptItems.append(["id": plugin.id, "b64": b64])
            }
        }
        let scriptsArrayJSON: String = {
            guard let data = try? JSONSerialization.data(withJSONObject: scriptItems),
                  let str = String(data: data, encoding: .utf8) else { return "[]" }
            return str
        }()

        return """
        <!doctype html>
        <html>
        <head>
          <meta charset="utf-8">
          <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1">\(bundleCSSTags)
          <style>
            body {
              margin: 0;
              padding: 12px;
              font-family: -apple-system, BlinkMacSystemFont, sans-serif;
              background: #14161d;
              color: #eef1f8;
            }
            #xb-script-buttons-bar {
              display: flex;
              flex-wrap: wrap;
              gap: 8px;
              margin-bottom: 10px;
            }
            #xb-script-buttons-bar:empty { display: none; }
            .xb-script-btn {
              appearance: none;
              border: 1px solid rgba(130, 155, 255, 0.35);
              background: rgba(98, 125, 255, 0.18);
              color: #eef1f8;
              border-radius: 999px;
              padding: 6px 12px;
              font-size: 13px;
              font-weight: 600;
              cursor: pointer;
            }
            #extensions_settings, #extensions_settings2, #extensionsMenu {
              margin-top: 8px;
            }
          </style>
          <script>
          (function() {
            window.__stAllowExternalNet = \(allowExtLiteral);
            window.__stNativeFetch = typeof window.fetch === 'function' ? window.fetch.bind(window) : null;

            const persistedStorage = Object.assign({}, \(persistedStoragePayload));
            let lsFlushTimer = null;
            function flushLS() {
              if (lsFlushTimer) return;
              lsFlushTimer = setTimeout(function() {
                lsFlushTimer = null;
                postBridge({ type: 'syncWebStorage', items: persistedStorage });
              }, 80);
            }
            const safeStorage = {
              getItem: function(k) { return Object.prototype.hasOwnProperty.call(persistedStorage, String(k)) ? persistedStorage[String(k)] : null; },
              setItem: function(k, v) { persistedStorage[String(k)] = String(v); flushLS(); },
              removeItem: function(k) { delete persistedStorage[String(k)]; flushLS(); },
              clear: function() { Object.keys(persistedStorage).forEach(function(k) { delete persistedStorage[k]; }); flushLS(); },
              key: function(i) { const ks = Object.keys(persistedStorage); return ks[i] !== undefined ? ks[i] : null; },
              get length() { return Object.keys(persistedStorage).length; }
            };
            try {
              Object.defineProperty(window, 'localStorage', { configurable: true, enumerable: true, get: function() { return safeStorage; } });
            } catch (_) {}

            function postBridge(payload) {
              if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.xbTaskBridge) {
                window.webkit.messageHandlers.xbTaskBridge.postMessage(payload);
              }
            }

            // Virtual Backend Stream & External Proxy Dispatchers
            const pendingStreams = {};
            const pendingExt = {};
            const abortControllersByTurn = {};
            const turnBySignal = new WeakMap();
            const turnHeader = 'X-YueJing-Virtual-Turn';
            // Only synchronous wrappers can inherit this scope. A delayed retry must carry
            // its original signal or virtual header, never borrow a different active turn.
            let dispatchingTurn = null;
            function ownerOfBackendRequest(input, init, signal) {
              const headers = new Headers((init && init.headers) || (input && input.headers) || {});
              const header = headers.get(turnHeader);
              const owner = signal && turnBySignal.get(signal);
              if (owner && header && owner !== header) return null;
              return owner || header || dispatchingTurn;
            }

            function fetchBodyText(body) {
              if (typeof body === 'string') return body;
              if (body instanceof Uint8Array || body instanceof ArrayBuffer) {
                return new TextDecoder('utf-8').decode(body);
              }
              if (body instanceof URLSearchParams) return body.toString();
              return null;
            }

            function b64ToUint8(b64) {
              const bin = atob(b64 || '');
              const arr = new Uint8Array(bin.length);
              for (let i = 0; i < bin.length; i++) arr[i] = bin.charCodeAt(i);
              return arr;
            }

            window.__stVirtualStreamHeaders = function(reqId, status, contentType) {
              const entry = pendingStreams[reqId];
              if (!entry || entry.resolved) return;
              const headers = { 'Content-Type': contentType || 'application/json' };
              if (status === 204 || status === 205 || status === 304) {
                delete pendingStreams[reqId];
                entry.resolve(new Response(null, { status, headers }));
                return;
              }
              if (status < 200 || status > 599) {
                window.__stVirtualStreamError(reqId, 'Invalid response status');
                return;
              }
              entry.resolved = true;
              const stream = new ReadableStream({
                start: function(controller) {
                  entry.controller = controller;
                  if (entry.queuedChunks.length > 0) {
                    entry.queuedChunks.forEach(function(c) { controller.enqueue(c); });
                    entry.queuedChunks = [];
                  }
                  if (entry.ended) {
                    try { controller.close(); } catch (_) {}
                    delete pendingStreams[reqId];
                  } else if (entry.errored !== null) {
                    try { controller.error(new Error(entry.errored)); } catch (_) {}
                    delete pendingStreams[reqId];
                  }
                }
              });
              entry.resolve(new Response(stream, { status, headers }));
            };

            window.__stVirtualStreamChunk = function(reqId, b64) {
              const entry = pendingStreams[reqId];
              if (!entry) return;
              const bytes = b64ToUint8(b64);
              if (entry.controller) {
                try { entry.controller.enqueue(bytes); } catch (_) {}
              } else {
                entry.queuedChunks.push(bytes);
              }
            };

            window.__stVirtualStreamEnd = function(reqId) {
              const entry = pendingStreams[reqId];
              if (!entry) return;
              entry.ended = true;
              if (entry.controller) {
                try { entry.controller.close(); } catch (_) {}
                delete pendingStreams[reqId];
              }
            };

            window.__stVirtualStreamError = function(reqId, message) {
              const entry = pendingStreams[reqId];
              if (!entry) return;
              if (!entry.resolved) {
                entry.resolved = true;
                entry.reject(new Error(message || 'Network error'));
                delete pendingStreams[reqId];
                return;
              }
              entry.errored = message || 'Stream error';
              if (entry.controller) {
                try { entry.controller.error(new Error(entry.errored)); } catch (_) {}
                delete pendingStreams[reqId];
              }
            };

            window.__stVirtualExtResponse = function(reqId, status, headers, b64) {
              const entry = pendingExt[reqId];
              if (!entry) return;
              delete pendingExt[reqId];
              const bytes = b64ToUint8(b64);
              entry.resolve(new Response(bytes, { status: status, headers: headers || {} }));
            };

            window.__stVirtualExtError = function(reqId, message) {
              const entry = pendingExt[reqId];
              if (!entry) return;
              delete pendingExt[reqId];
              entry.reject(new Error(message || 'External request failed'));
            };

            function isMainBackendURL(urlStr) {
              const u = String(urlStr || '').toLowerCase();
              return u.indexOf('/api/backends/chat-completions/generate') >= 0
                || u.indexOf('/api/backends/text-completions/generate') >= 0
                || u.indexOf('/api/backends/anthropic') >= 0
                || u.indexOf('/api/backends/google') >= 0;
            }

            window.__stOrigFetch = async function(input, init) {
              const urlStr = typeof input === 'string' ? input : (input && input.url ? String(input.url) : '');
              const lower = urlStr.toLowerCase();
              if (lower.indexOf('/csrf-token') >= 0) {
                return new Response(JSON.stringify({ token: 'st-virtual-csrf' }), {
                  status: 200,
                  headers: { 'Content-Type': 'application/json' }
                });
              }
              if (lower.indexOf('/api/settings/save') >= 0) {
                postBridge({ type: 'syncExtensionSettings', data: extSettings });
                return new Response(JSON.stringify({ result: 'ok' }), {
                  status: 200,
                  headers: { 'Content-Type': 'application/json' }
                });
              }
              if (isMainBackendURL(urlStr)) {
                const reqId = 'vreq_' + Date.now() + '_' + Math.random().toString(36).slice(2, 8);
                const signal = (init && init.signal) || (input && input.signal);
                const turnReqId = ownerOfBackendRequest(input, init, signal);
                const turn = abortControllersByTurn[turnReqId];
                let bodyText = fetchBodyText(init && init.body);
                if (bodyText == null && input && typeof input.clone === 'function') {
                  try { bodyText = await input.clone().text(); } catch (_) {}
                }
                if (!turn || abortControllersByTurn[turnReqId] !== turn || turn.signal.aborted || (signal && signal.aborted)) {
                  throw new DOMException('Aborted', 'AbortError');
                }
                return new Promise(function(resolve, reject) {
                  pendingStreams[reqId] = {
                    turnReqId: turnReqId,
                    resolve: resolve,
                    reject: reject,
                    resolved: false,
                    controller: null,
                    queuedChunks: [],
                    ended: false,
                    errored: null
                  };
                  if (signal) {
                    signal.addEventListener('abort', function() {
                      if (!pendingStreams[reqId]) return;
                      postBridge({ type: 'virtualBackendAbort', turnReqId: turnReqId, reqId: reqId });
                      window.__stVirtualStreamError(reqId, 'Aborted');
                    }, { once: true });
                  }
                  postBridge({ type: 'virtualBackendFetch', turnReqId: turnReqId, reqId: reqId, body: bodyText ?? '{}' });
                });
              }
              if (lower.indexOf('/proxy/') >= 0 || lower.indexOf('http://') === 0 || lower.indexOf('https://') === 0) {
                if (!window.__stAllowExternalNet) {
                  return Promise.reject(new Error('插件外部联网已在设置中关闭'));
                }
                const reqId = 'ext_' + Date.now() + '_' + Math.random().toString(36).slice(2, 8);
                const method = (init && init.method) ? String(init.method).toUpperCase() : 'GET';
                const hdrs = {};
                if (init && init.headers) {
                  if (typeof init.headers.forEach === 'function') {
                    init.headers.forEach(function(v, k) { hdrs[k] = String(v); });
                  } else if (typeof init.headers === 'object') {
                    Object.keys(init.headers).forEach(function(k) { hdrs[k] = String(init.headers[k]); });
                  }
                }
                const bodyStr = (init && init.body != null) ? (fetchBodyText(init.body) ?? String(init.body)) : null;
                return new Promise(function(resolve, reject) {
                  delete hdrs[turnHeader];
                  Object.keys(hdrs).forEach(k => { if (k.toLowerCase() === turnHeader.toLowerCase()) delete hdrs[k]; });
                  pendingExt[reqId] = { resolve: resolve, reject: reject };
                  postBridge({ type: 'virtualExternalFetch', reqId: reqId, url: urlStr, method: method, headers: hdrs, body: bodyStr });
                });
              }
              if (window.__stNativeFetch) {
                return window.__stNativeFetch(input, init);
              }
              return Promise.reject(new Error('Unsupported fetch endpoint: ' + urlStr));
            };
            window.fetch = window.__stOrigFetch;

            // Lightweight XHR shim routed through window.fetch so both fetch- and XHR-based plugins benefit
            window.XMLHttpRequest = function() {
              const xhr = this;
              this.readyState = 0;
              this.status = 0;
              this.statusText = '';
              this.responseText = '';
              this.response = '';
              this.responseType = '';
              this._headers = {};
              this._respHeaders = {};
              this.onreadystatechange = null;
              this.onload = null;
              this.onerror = null;
              this.open = function(method, url) {
                xhr._method = String(method || 'GET').toUpperCase();
                xhr._url = String(url || '');
                xhr.readyState = 1;
              };
              this.setRequestHeader = function(k, v) { xhr._headers[String(k)] = String(v); };
              this.getResponseHeader = function(k) { return xhr._respHeaders[String(k).toLowerCase()] || null; };
              this.abort = function() { xhr._aborted = true; };
              this.send = function(body) {
                if (xhr._aborted) return;
                window.fetch(xhr._url, {
                  method: xhr._method || 'GET',
                  headers: xhr._headers,
                  body: (xhr._method === 'GET' || xhr._method === 'HEAD') ? undefined : body
                }).then(async function(res) {
                  if (xhr._aborted) return;
                  xhr.status = res.status;
                  xhr.statusText = res.statusText || '';
                  if (res.headers && typeof res.headers.forEach === 'function') {
                    res.headers.forEach(function(v, k) { xhr._respHeaders[String(k).toLowerCase()] = String(v); });
                  }
                  const txt = await res.text();
                  xhr.responseText = txt;
                  xhr.response = txt;
                  xhr.readyState = 4;
                  if (typeof xhr.onreadystatechange === 'function') xhr.onreadystatechange();
                  if (typeof xhr.onload === 'function') xhr.onload();
                }).catch(function(err) {
                  xhr.readyState = 4;
                  if (typeof xhr.onerror === 'function') xhr.onerror(err);
                });
              };
            };

            \(jqShim)
            let presetName = \(presetNameJSON);
            const initialTasks = \(tasksPayload);
            let initialOAISettings = \(oaiSettingsPayload);
            let initialPresetsList = \(allPresetsPayloadJSON);
            let initialChat = \(chatPayload);
            let userName1 = \(name1JSON);
            let charName2 = \(name2JSON);
            let rawVariables = \(variablesPayload);
            let rawGlobalVariables = \(globalVarsPayload);
            let messageVariables = {};
            function hydrateVal(v) {
              if (typeof v !== 'string') return v;
              const t = v.trim();
              if ((t.startsWith('{') && t.endsWith('}')) || (t.startsWith('[') && t.endsWith(']'))) {
                try { return JSON.parse(t); } catch (_) { return v; }
              }
              return v;
            }
            function hydrateDict(raw) {
              const out = {};
              if (raw && typeof raw === 'object') {
                Object.keys(raw).forEach(function(k) { out[k] = hydrateVal(raw[k]); });
              }
              return out;
            }
            function serializeDict(dict) {
              const out = {};
              if (dict && typeof dict === 'object') {
                Object.keys(dict).forEach(function(k) {
                  const v = dict[k];
                  out[k] = (v === undefined || v === null) ? '' : (typeof v === 'string' ? v : JSON.stringify(v));
                });
              }
              return out;
            }
            let currentVariables = hydrateDict(rawVariables);
            let currentGlobalVariables = hydrateDict(rawGlobalVariables);
            const presetTaskMap = {};
            presetTaskMap[presetName] = initialTasks;
            const persistedExtRaw = \(persistedExtSettingsPayload);
            const extSettings = Object.assign({}, persistedExtRaw, {
              connectionManager: Object.assign({ enabled: true, profiles: \(savedProfilesPayload) }, persistedExtRaw.connectionManager || {}),
              LittleWhiteBox: Object.assign({}, persistedExtRaw.LittleWhiteBox || {}, { tasksEnabled: \(tasksEnabledLiteral), presetTasks: presetTaskMap }),
              xiaobai_ext: Object.assign({}, persistedExtRaw.xiaobai_ext || {}, { tasksEnabled: \(tasksEnabledLiteral), presetTasks: presetTaskMap, scheduledTasks: initialTasks })
            });
            window.extension_settings = extSettings;
            const pendingHostCalls = {};
            let nextHostCallId = 1;
            window.__stResolveHostCall = function(callId, resultValue, errorMsg) {
              const entry = pendingHostCalls[callId];
              if (!entry) return;
              delete pendingHostCalls[callId];
              if (errorMsg) entry.reject(new Error(errorMsg));
              else entry.resolve(resultValue);
            };
            const eventListeners = {};
            const stEventTypes = {
              APP_READY: 'app_ready',
              MESSAGE_SENT: 'message_sent',
              MESSAGE_RECEIVED: 'message_received',
              MESSAGE_EDITED: 'message_edited',
              MESSAGE_DELETED: 'message_deleted',
              MESSAGE_SWIPED: 'message_swiped',
              MESSAGE_UPDATED: 'message_updated',
              USER_MESSAGE_RENDERED: 'user_message_rendered',
              CHARACTER_MESSAGE_RENDERED: 'character_message_rendered',
              STREAM_TOKEN_RECEIVED: 'stream_token_received',
              GENERATION_STARTED: 'generation_started',
              GENERATION_AFTER_COMMANDS: 'generation_after_commands',
              GENERATION_ENDED: 'generation_ended',
              GENERATION_STOPPED: 'generation_stopped',
              CHAT_COMPLETION_PROMPT_READY: 'chat_completion_prompt_ready',
              CHAT_COMPLETION_SETTINGS_READY: 'chat_completion_settings_ready',
              CHAT_CHANGED: 'chat_changed',
              OAI_PRESET_CHANGED_AFTER: 'oai_preset_changed_after',
              PRESET_CHANGED: 'preset_changed',
              SETTINGS_UPDATED: 'settings_updated',
              WORLDINFO_UPDATED: 'worldinfo_updated',
              WORLDINFO_SETTINGS_UPDATED: 'worldinfo_settings_updated',
              WORLD_INFO_ACTIVATED: 'world_info_activated',
              CHARACTER_EDITED: 'character_edited'
            };
            function syncPresetEntriesToHost() {
              const oai = window.__stOpenAIModule && window.__stOpenAIModule.oai_settings;
              if (oai) {
                const orderGroup = Array.isArray(oai.prompt_order) && oai.prompt_order.length > 0 ? oai.prompt_order[0] : null;
                const orderList = (orderGroup && Array.isArray(orderGroup.order)) ? orderGroup.order : [];
                postBridge({
                  type: 'syncPresetEntries',
                  order: orderList,
                  prompts: Array.isArray(oai.prompts) ? oai.prompts : []
                });
              }
              postBridge({ type: 'syncExtensionSettings', data: extSettings });
            }
            window.syncPresetEntriesToHost = syncPresetEntriesToHost;
            const stEventSource = {
              events: eventListeners,
              on: function(ev, fn) {
                const key = String(ev || '');
                if (!key || typeof fn !== 'function') return function() {};
                if (!eventListeners[key]) eventListeners[key] = [];
                eventListeners[key].push(fn);
                return function() { stEventSource.off(key, fn); };
              },
              makeFirst: function(ev, fn) {
                const key = String(ev || '');
                if (!key || typeof fn !== 'function') return function() {};
                if (!eventListeners[key]) eventListeners[key] = [];
                eventListeners[key].unshift(fn);
                return function() { stEventSource.off(key, fn); };
              },
              off: function(ev, fn) {
                const key = String(ev || '');
                if (!key || !eventListeners[key]) return;
                if (typeof fn === 'function') {
                  eventListeners[key] = eventListeners[key].filter(function(f) { return f !== fn; });
                } else {
                  delete eventListeners[key];
                }
              },
              removeListener: function(ev, fn) { stEventSource.off(ev, fn); },
              once: function(ev, fn) {
                let unsub = null;
                unsub = stEventSource.on(ev, function() {
                  if (unsub) unsub();
                  return fn.apply(null, arguments);
                });
                return unsub;
              },
              emit: async function(ev) {
                const key = String(ev || '');
                const args = Array.prototype.slice.call(arguments, 1);
                const list = eventListeners[key] ? eventListeners[key].slice() : [];
                for (let i = 0; i < list.length; i++) {
                  try { await list[i].apply(null, args); } catch (_) {}
                }
              }
            };
            window.__stEventSource = stEventSource;
            window.__stApplyActivePresetPayload = function(nextName, nextOAI) {
              if (typeof nextName === 'string') presetName = nextName;
              if (nextOAI && typeof nextOAI === 'object') {
                initialOAISettings = nextOAI;
                window.oai_settings = initialOAISettings;
                if (window.__stOpenAIModule) window.__stOpenAIModule.oai_settings = initialOAISettings;
              }
              stEventSource.emit(stEventTypes.PRESET_CHANGED, presetName);
              stEventSource.emit(stEventTypes.OAI_PRESET_CHANGED_AFTER, presetName);
            };
            let scriptButtonsList = [];
            function syncAndRenderScriptButtons() {
              const bar = document.getElementById('xb-script-buttons-bar');
              if (bar) {
                bar.innerHTML = '';
                scriptButtonsList.forEach(function(b) {
                  if (b.visible === false) return;
                  const btn = document.createElement('button');
                  btn.id = 'xb-btn-' + b.name;
                  btn.type = 'button';
                  btn.className = 'xb-script-btn';
                  btn.textContent = b.name;
                  btn.addEventListener('click', function() {
                    stEventSource.emit('button:' + b.name);
                    stEventSource.emit('xb_script_btn_' + b.name);
                  });
                  bar.appendChild(btn);
                });
              }
              const visibleNames = scriptButtonsList.filter(function(b) { return b.visible !== false; }).map(function(b) { return b.name; });
              postBridge({ type: 'syncScriptButtons', buttons: visibleNames });
            }
            window.__stScriptModule = {
              saveSettings: syncPresetEntriesToHost,
              saveSettingsDebounced: syncPresetEntriesToHost,
              eventSource: stEventSource,
              event_types: stEventTypes
            };
            window.__stOpenAIModule = {
              oai_settings: initialOAISettings,
              sendOpenAIRequest: async function() { return ''; }
            };
            window.__stWorldInfoModule = {
              world_info: {},
              selected_world_info: [],
              loadWorldInfo: async function() { return { entries: {} }; },
              saveWorldInfo: async function() { return true; }
            };
            window.oai_settings = initialOAISettings;
            window.toastr = {
              info: function(m){ if (m) postBridge({ type: 'notice', message: String(m) }); },
              success: function(m){ if (m) postBridge({ type: 'notice', message: String(m) }); },
              warning: function(m){ if (m) postBridge({ type: 'notice', message: String(m) }); },
              error: function(m){ if (m) postBridge({ type: 'notice', message: String(m) }); }
            };
            window.TavernHelper = {
              getVariables: function(opts) {
                const type = typeof opts === 'string' ? opts : ((opts && opts.type) || 'chat');
                if (type === 'global') return Object.assign({}, currentGlobalVariables);
                if (type === 'message') {
                  const mid = opts && (opts.message_id ?? opts.id);
                  const idKey = mid === 'latest' || mid === undefined ? Math.max(0, initialChat.length - 1) : Number(mid);
                  return Object.assign({}, messageVariables[idKey] || {});
                }
                return Object.assign({}, currentVariables);
              },
              getVar: function(key, opts) {
                const target = window.TavernHelper.getVariables(opts);
                const k = String(key || '');
                if (!k) return undefined;
                if (Object.prototype.hasOwnProperty.call(target, k)) return target[k];
                const parts = k.split('.');
                let cur = target;
                for (let i = 0; i < parts.length; i++) {
                  if (cur && typeof cur === 'object' && Object.prototype.hasOwnProperty.call(cur, parts[i])) {
                    cur = cur[parts[i]];
                  } else { return undefined; }
                }
                return cur;
              },
              setVar: function(key, val, opts) {
                const k = String(key || '').trim();
                if (!k) return;
                const patch = {};
                patch[k] = val;
                window.TavernHelper.insertOrAssignVariables(patch, opts);
              },
              getGlobalVar: function(key) {
                return window.TavernHelper.getVar(key, { type: 'global' });
              },
              setGlobalVar: function(key, val) {
                const k = String(key || '').trim();
                if (!k) return;
                if (val === undefined || val === null) delete currentGlobalVariables[k];
                else currentGlobalVariables[k] = hydrateVal(val);
                postBridge({ type: 'setGlobalVar', key: k, value: val === undefined ? null : val });
              },
              replaceVariables: function(nextVars, opts) {
                const type = typeof opts === 'string' ? opts : ((opts && opts.type) || 'chat');
                if (nextVars && typeof nextVars === 'object') {
                  if (type === 'global') {
                    currentGlobalVariables = hydrateDict(nextVars);
                    postBridge({ type: 'replaceGlobalVariables', variables: serializeDict(currentGlobalVariables) });
                    return Object.assign({}, currentGlobalVariables);
                  }
                  if (type === 'message') {
                    const mid = opts && (opts.message_id ?? opts.id);
                    const idKey = mid === 'latest' || mid === undefined ? Math.max(0, initialChat.length - 1) : Number(mid);
                    messageVariables[idKey] = hydrateDict(nextVars);
                    return Object.assign({}, messageVariables[idKey]);
                  }
                  currentVariables = hydrateDict(nextVars);
                  postBridge({ type: 'replaceVariables', variables: serializeDict(currentVariables) });
                }
                return Object.assign({}, currentVariables);
              },
              insertOrAssignVariables: function(vars, opts) {
                const type = typeof opts === 'string' ? opts : ((opts && opts.type) || 'chat');
                if (vars && typeof vars === 'object') {
                  if (type === 'global') {
                    Object.keys(vars).forEach(function(k) { currentGlobalVariables[k] = hydrateVal(vars[k]); });
                    postBridge({ type: 'replaceGlobalVariables', variables: serializeDict(currentGlobalVariables) });
                    return Object.assign({}, currentGlobalVariables);
                  }
                  if (type === 'message') {
                    const mid = opts && (opts.message_id ?? opts.id);
                    const idKey = mid === 'latest' || mid === undefined ? Math.max(0, initialChat.length - 1) : Number(mid);
                    messageVariables[idKey] = Object.assign({}, messageVariables[idKey] || {});
                    Object.keys(vars).forEach(function(k) { messageVariables[idKey][k] = hydrateVal(vars[k]); });
                    return Object.assign({}, messageVariables[idKey]);
                  }
                  Object.keys(vars).forEach(function(k) { currentVariables[k] = hydrateVal(vars[k]); });
                  postBridge({ type: 'replaceVariables', variables: serializeDict(currentVariables) });
                }
                return Object.assign({}, currentVariables);
              },
              updateVariablesWith: function(fn, opts) {
                const type = typeof opts === 'string' ? opts : ((opts && opts.type) || 'chat');
                if (typeof fn === 'function') {
                  const draft = window.TavernHelper.getVariables(opts);
                  const res = fn(draft);
                  return window.TavernHelper.replaceVariables(res && typeof res === 'object' ? res : draft, opts);
                }
                return window.TavernHelper.getVariables(type);
              },
              deleteVariable: function(key, opts) {
                const k = String(key || '');
                const type = typeof opts === 'string' ? opts : ((opts && opts.type) || 'chat');
                if (type === 'global') {
                  if (k) {
                    delete currentGlobalVariables[k];
                    postBridge({ type: 'setGlobalVar', key: k, value: null });
                  }
                  return Object.assign({}, currentGlobalVariables);
                }
                if (k && Object.prototype.hasOwnProperty.call(currentVariables, k)) {
                  delete currentVariables[k];
                  postBridge({ type: 'replaceVariables', variables: serializeDict(currentVariables) });
                }
                return Object.assign({}, currentVariables);
              },
              getChatMessages: function(range, opts) {
                const list = Array.isArray(initialChat) ? initialChat.map(function(m, idx) {
                  return Object.assign({ message_id: idx, message: m.mes || '', role: m.is_user ? 'user' : 'assistant' }, m);
                }) : [];
                let filtered = list;
                if (opts && opts.role && opts.role !== 'all') {
                  filtered = filtered.filter(function(m) { return m.role === opts.role; });
                }
                if (range === undefined || range === null) return filtered;
                if (typeof range === 'number') {
                  const idx = range < 0 ? filtered.length + range : range;
                  return (idx >= 0 && idx < filtered.length) ? [filtered[idx]] : [];
                }
                if (typeof range === 'string') {
                  const parts = range.split('-').map(function(s) { return parseInt(s.trim(), 10); });
                  if (parts.length === 2 && !isNaN(parts[0]) && !isNaN(parts[1])) {
                    const start = parts[0] < 0 ? Math.max(0, filtered.length + parts[0]) : parts[0];
                    const end = parts[1] < 0 ? Math.max(0, filtered.length + parts[1]) : parts[1];
                    return filtered.slice(start, end + 1);
                  }
                }
                return filtered;
              },
              setChatMessages: function(messages) {
                const updates = [];
                if (Array.isArray(messages)) {
                  messages.forEach(function(item) {
                    if (!item || typeof item !== 'object') return;
                    const id = typeof item.message_id === 'number' ? item.message_id : -1;
                    if (id >= 0 && id < initialChat.length) {
                      const nextText = typeof item.message === 'string'
                        ? item.message
                        : (typeof item.mes === 'string' ? item.mes : null);
                      if (nextText !== null) {
                        initialChat[id].mes = nextText;
                        if (initialChat[id].turn_id) {
                          updates.push({
                            turn_id: String(initialChat[id].turn_id),
                            is_user: !!initialChat[id].is_user,
                            message: nextText
                          });
                        }
                        stEventSource.emit(stEventTypes.MESSAGE_EDITED, id);
                        stEventSource.emit(stEventTypes.MESSAGE_UPDATED, id);
                      }
                    }
                  });
                }
                if (updates.length > 0) postBridge({ type: 'setChatMessages', updates: updates });
                return initialChat;
              },
              createChatMessages: function(messages) {
                const arr = Array.isArray(messages) ? messages : (messages ? [messages] : []);
                arr.forEach(function(m) {
                  if (!m) return;
                  initialChat.push({
                    name: m.name || (m.role === 'user' ? userName1 : charName2),
                    is_user: m.role === 'user' || !!m.is_user,
                    mes: m.message || m.mes || ''
                  });
                });
                return window.TavernHelper.getChatMessages();
              },
              deleteChatMessages: function(ids) {
                const idSet = new Set(Array.isArray(ids) ? ids : [ids]);
                initialChat = initialChat.filter(function(_, idx) { return !idSet.has(idx); });
                Array.from(idSet).forEach(function(id) { stEventSource.emit(stEventTypes.MESSAGE_DELETED, id); });
                return true;
              },
              saveChat: async function() { syncPresetEntriesToHost(); return true; },
              stopGeneration: function() {
                Object.keys(abortControllersByTurn).forEach(function(k) {
                  try { abortControllersByTurn[k].abort(); } catch (_) {}
                });
                stEventSource.emit(stEventTypes.GENERATION_STOPPED);
                return true;
              },
              injectPrompts: function(list) {
                const items = Array.isArray(list) ? list : (list && typeof list === 'object' ? [list] : []);
                postBridge({ type: 'injectPrompts', items: items });
                return true;
              },
              uninjectPrompts: function(ids) {
                const idList = Array.isArray(ids) ? ids.map(String) : (ids ? [String(ids)] : []);
                postBridge({ type: 'uninjectPrompts', ids: idList });
                return true;
              },
              setExtensionPrompt: function(key, value, position, depth, scan, role) {
                const id = String(key || '').trim();
                if (!id) return false;
                const text = value == null ? '' : String(value);
                if (position === -1 || !text.trim()) {
                  postBridge({ type: 'uninjectPrompts', ids: [id] });
                } else {
                  const posMap = { '0': 'after_prompt', '1': 'in_chat', '2': 'before_prompt' };
                  const roleMap = ['system', 'user', 'assistant'];
                  const pos = typeof position === 'number' ? (posMap[String(position)] || 'before_prompt') : String(position || 'before_prompt');
                  const mappedRole = typeof role === 'number' ? (roleMap[role] || 'system') : String(role || 'system');
                  postBridge({
                    type: 'injectPrompts',
                    items: [{ id: id, role: mappedRole, content: text, position: pos, depth: typeof depth === 'number' ? depth : 0, order: 0 }]
                  });
                }
                return true;
              },
              getLastMessageId: function() { return Math.max(0, (Array.isArray(initialChat) ? initialChat.length : 0) - 1); },
              getWorldbookNames: function() { return ['default']; },
              getCharWorldbookNames: function() { return { primary: 'default', additional: [] }; },
              getWorldbook: function(name) {
                const callId = 'call_' + (nextHostCallId++);
                return new Promise(function(resolve, reject) {
                  pendingHostCalls[callId] = { resolve: resolve, reject: reject };
                  postBridge({ type: 'getWorldbook', callId: callId, name: String(name || 'default') });
                });
              },
              getLorebookEntries: function(name) { return window.TavernHelper.getWorldbook(name); },
              createWorldbookEntries: function(name, entries) {
                const callId = 'call_' + (nextHostCallId++);
                const list = Array.isArray(entries) ? entries : [];
                return new Promise(function(resolve, reject) {
                  pendingHostCalls[callId] = { resolve: resolve, reject: reject };
                  postBridge({ type: 'upsertWorldbookEntries', callId: callId, name: String(name || 'default'), entries: list });
                });
              },
              setLorebookEntries: function(name, entries) {
                return window.TavernHelper.createWorldbookEntries(name, entries);
              },
              updateWorldbookWith: async function(name, updater) {
                const current = await window.TavernHelper.getWorldbook(name);
                if (typeof updater === 'function') {
                  const updated = updater(current);
                  if (Array.isArray(updated)) {
                    await window.TavernHelper.createWorldbookEntries(name, updated);
                  }
                  return updated;
                }
                return current;
              },
              generateRaw: function(opts) {
                const callId = 'call_' + (nextHostCallId++);
                let promptText = '';
                let systemPrompt = null;
                let structuredMessages = null;
                let customAPI = null;
                if (typeof opts === 'string') {
                  promptText = opts;
                } else if (opts && typeof opts === 'object') {
                  if (typeof opts.prompt === 'string') promptText = opts.prompt;
                  else if (typeof opts.user_input === 'string') promptText = opts.user_input;
                  if (Array.isArray(opts.ordered_prompts)) {
                    const mapped = [];
                    opts.ordered_prompts.forEach(function(p) {
                      if (typeof p === 'string' && p) mapped.push({ role: 'user', content: p });
                      else if (p && typeof p === 'object' && typeof p.content === 'string' && p.content) {
                        mapped.push({ role: p.role || 'user', content: p.content });
                      }
                    });
                    if (mapped.length > 0) structuredMessages = mapped;
                    promptText = mapped.map(function(m) { return m.content; }).join('\\n\\n');
                  }
                  if (Array.isArray(opts.injects) && opts.injects.length > 0) {
                    const base = structuredMessages || (promptText ? [{ role: 'user', content: promptText }] : []);
                    opts.injects.forEach(function(inj) {
                      if (inj && typeof inj.content === 'string' && inj.content) {
                        base.push({ role: inj.role || 'system', content: inj.content });
                      }
                    });
                    structuredMessages = base;
                  }
                  if (typeof opts.system_prompt === 'string') systemPrompt = opts.system_prompt;
                  else if (typeof opts.systemPrompt === 'string') systemPrompt = opts.systemPrompt;
                  if (opts.custom_api && typeof opts.custom_api === 'object') customAPI = opts.custom_api;
                }
                return new Promise(function(resolve, reject) {
                  pendingHostCalls[callId] = { resolve: resolve, reject: reject };
                  postBridge({
                    type: 'generateRaw',
                    callId: callId,
                    prompt: promptText,
                    systemPrompt: systemPrompt,
                    messages: structuredMessages,
                    customAPI: customAPI
                  });
                });
              },
              generate: function(opts) {
                return window.TavernHelper.generateRaw(typeof opts === 'string' ? { user_input: opts } : (opts || {}));
              },
              generateQuietPrompt: function(opts) {
                return window.TavernHelper.generateRaw(typeof opts === 'string' ? { prompt: opts } : (opts || {}));
              },
              triggerSlash: function(scriptText) {
                const callId = 'call_' + (nextHostCallId++);
                return new Promise(function(resolve, reject) {
                  pendingHostCalls[callId] = { resolve: resolve, reject: reject };
                  postBridge({ type: 'triggerSlash', callId: callId, script: String(scriptText || '') });
                });
              },
              callGenericPopup: function(html, type, inputValue, opts) {
                const callId = 'call_' + (nextHostCallId++);
                return new Promise(function(resolve, reject) {
                  pendingHostCalls[callId] = { resolve: resolve, reject: reject };
                  postBridge({
                    type: 'callGenericPopup',
                    callId: callId,
                    html: String(html || ''),
                    popupType: type !== undefined && type !== null ? String(type) : 'text',
                    inputValue: inputValue !== undefined && inputValue !== null ? String(inputValue) : '',
                    title: (opts && opts.title) ? String(opts.title) : '扩展交互弹窗',
                    okButton: (opts && opts.okButton) ? String(opts.okButton) : '确定',
                    cancelButton: (opts && opts.cancelButton) ? String(opts.cancelButton) : '取消'
                  });
                });
              },
              substituteParams: function(text) {
                return String(text || '')
                  .replace(/\\{\\{user\\}\\}/gi, userName1)
                  .replace(/\\{\\{char\\}\\}/gi, charName2)
                  .replace(/\\{\\{(getvar|getglobalvar|xbgetvar|var)::([^{}]+)\\}\\}/gi, function(_, kind, k) {
                    const isG = kind.toLowerCase() === 'getglobalvar';
                    const v = window.TavernHelper.getVar(k, { type: isG ? 'global' : 'chat' });
                    if (v === undefined || v === null) return '';
                    return typeof v === 'string' ? v : JSON.stringify(v);
                  });
              },
              getPresetNames: function() {
                const names = Array.isArray(initialPresetsList) ? initialPresetsList.map(function(p) { return p.name; }).filter(Boolean) : [];
                return names.length > 0 ? names : [presetName];
              },
              getLoadedPresetName: function() { return presetName; },
              getPreset: function() { return initialOAISettings; },
              setPreset: function(name, data) {
                if (data && typeof data === 'object') {
                  Object.assign(initialOAISettings, data);
                  syncPresetEntriesToHost();
                }
                return initialOAISettings;
              },
              updatePresetWith: function(name, updater) {
                if (typeof updater === 'function') {
                  const res = updater(initialOAISettings);
                  if (res && typeof res === 'object') initialOAISettings = res;
                  syncPresetEntriesToHost();
                }
                return initialOAISettings;
              },
              loadPreset: function(name) {
                const callId = 'call_' + (nextHostCallId++);
                return new Promise(function(resolve, reject) {
                  pendingHostCalls[callId] = { resolve: resolve, reject: reject };
                  postBridge({ type: 'loadPreset', callId: callId, name: String(name || '') });
                });
              },
              getButtonEvent: function(name) { return 'button:' + String(name || ''); },
              getScriptButtons: function() {
                return scriptButtonsList.map(function(b) { return { name: b.name, visible: b.visible !== false }; });
              },
              appendInexistentScriptButtons: function(names) {
                const list = Array.isArray(names) ? names : \(initialButtonsPayload);
                list.forEach(function(item) {
                  const title = (typeof item === 'string') ? item : (item && item.name ? String(item.name) : '');
                  if (!title) return;
                  if (!scriptButtonsList.some(function(b) { return b.name === title; })) {
                    scriptButtonsList.push({ name: title, visible: (item && typeof item.visible === 'boolean') ? item.visible : true });
                  }
                });
                syncAndRenderScriptButtons();
                return window.TavernHelper.getScriptButtons();
              },
              replaceScriptButtons: function(btns) {
                const arr = Array.isArray(btns) ? btns : [];
                scriptButtonsList = arr.map(function(item) {
                  const title = (typeof item === 'string') ? item : (item && item.name ? String(item.name) : '');
                  return title ? { name: title, visible: (item && typeof item.visible === 'boolean') ? item.visible : true } : null;
                }).filter(Boolean);
                syncAndRenderScriptButtons();
                return window.TavernHelper.getScriptButtons();
              },
              eventOn: stEventSource.on,
              eventMakeFirst: stEventSource.makeFirst,
              eventOnce: stEventSource.once,
              eventOff: stEventSource.off,
              eventEmit: stEventSource.emit
            };
            window.TavernHelper.substitudeMacros = window.TavernHelper.substituteParams;
            window.generateRaw = window.TavernHelper.generateRaw;
            window.generateQuietPrompt = window.TavernHelper.generateQuietPrompt;
            window.triggerSlash = window.TavernHelper.triggerSlash;
            window.STscript = window.TavernHelper.triggerSlash;
            window.stscript = window.TavernHelper.triggerSlash;
            window.callGenericPopup = window.TavernHelper.callGenericPopup;
            window.getVariables = window.TavernHelper.getVariables;
            window.replaceVariables = window.TavernHelper.replaceVariables;
            window.insertOrAssignVariables = window.TavernHelper.insertOrAssignVariables;
            window.updateVariablesWith = window.TavernHelper.updateVariablesWith;
            window.deleteVariable = window.TavernHelper.deleteVariable;
            window.getChatMessages = window.TavernHelper.getChatMessages;
            window.setChatMessages = window.TavernHelper.setChatMessages;
            window.createChatMessages = window.TavernHelper.createChatMessages;
            window.deleteChatMessages = window.TavernHelper.deleteChatMessages;
            window.injectPrompts = window.TavernHelper.injectPrompts;
            window.uninjectPrompts = window.TavernHelper.uninjectPrompts;
            window.eventOn = window.TavernHelper.eventOn;
            window.eventEmit = window.TavernHelper.eventEmit;
            window.getPreset = window.TavernHelper.getPreset;
            window.setPreset = window.TavernHelper.setPreset;
            window.loadPreset = window.TavernHelper.loadPreset;
            window.getScriptButtons = window.TavernHelper.getScriptButtons;
            window.appendInexistentScriptButtons = window.TavernHelper.appendInexistentScriptButtons;
            window.replaceScriptButtons = window.TavernHelper.replaceScriptButtons;
            window.getWorldbookNames = window.TavernHelper.getWorldbookNames;
            window.getCharWorldbookNames = window.TavernHelper.getCharWorldbookNames;
            window.getWorldbook = window.TavernHelper.getWorldbook;
            window.createWorldbookEntries = window.TavernHelper.createWorldbookEntries;
            window.updateWorldbookWith = window.TavernHelper.updateWorldbookWith;
            window.SillyTavern = {
              getContext: function() {
                return {
                  extensionSettings: extSettings,
                  chatCompletionSettings: initialOAISettings,
                  oai_settings: initialOAISettings,
                  chat: initialChat,
                  name1: userName1,
                  name2: charName2,
                  characterId: 0,
                  characters: [{ name: charName2, avatar: 'character.png' }],
                  eventSource: stEventSource,
                  event_types: stEventTypes,
                  getPresetManager: function() {
                    const pMap = {};
                    const pNames = window.TavernHelper.getPresetNames();
                    pNames.forEach(function(n, idx) { pMap[n] = idx; });
                    return {
                      getSelectedPresetName: function() { return presetName; },
                      getPresetList: function() { return { presets: initialPresetsList || [], preset_names: pMap }; },
                      getCompletionPresetByName: function() { return initialOAISettings; },
                      selectPreset: function(idxOrName) {
                        const target = typeof idxOrName === 'number' ? pNames[idxOrName] : idxOrName;
                        if (target) return window.TavernHelper.loadPreset(target);
                        return Promise.resolve(false);
                      }
                    };
                  },
                  executeSlashCommandsWithOptions: function(script) { return window.TavernHelper.triggerSlash(script); },
                  callGenericPopup: window.TavernHelper.callGenericPopup,
                  setExtensionPrompt: window.TavernHelper.setExtensionPrompt,
                  injectPrompts: window.TavernHelper.injectPrompts,
                  uninjectPrompts: window.TavernHelper.uninjectPrompts,
                  getChatMessages: window.TavernHelper.getChatMessages,
                  saveChat: window.TavernHelper.saveChat,
                  stopGeneration: window.TavernHelper.stopGeneration,
                  saveSettings: syncPresetEntriesToHost,
                  saveSettingsDebounced: syncPresetEntriesToHost
                };
              }
            };

            let pluginsBooted = false;
            window.__stBootPluginsOnce = async function(phaseID) {
              if (pluginsBooted) { postBridge({ type: 'hookDone', phaseID }); return; }
              pluginsBooted = true;
              try { window.TavernHelper.appendInexistentScriptButtons(); } catch (_) {}
              const items = \(scriptsArrayJSON);
              const AsyncFunction = Object.getPrototypeOf(async function(){}).constructor;
              for (let i = 0; i < items.length; i++) {
                const entry = items[i] || {};
                try {
                  if (entry.moduleURL) {
                    await import(entry.moduleURL);
                  } else {
                    const bytes = b64ToUint8(entry.b64 || '');
                    const src = new TextDecoder('utf-8').decode(bytes);
                    const fn = new AsyncFunction(src);
                    await fn();
                  }
                } catch (err) {
                  postBridge({
                    type: 'scriptError', phaseID, kind: 'load',
                    pluginID: String(entry.id || '')
                  });
                }
              }
              await stEventSource.emit(stEventTypes.APP_READY);
              await new Promise(function(r) { setTimeout(r, 30); });
              postBridge({ type: 'hookDone', phaseID });
            };

            window.__stDispatchHostPhase = async function(stateJSON, phaseID) {
              try {
                const s = JSON.parse(stateJSON || '{}');
                if (typeof s.presetName === 'string') presetName = s.presetName;
                if (typeof s.name1 === 'string') userName1 = s.name1;
                if (typeof s.name2 === 'string') charName2 = s.name2;
                if (s.variables && typeof s.variables === 'object') currentVariables = hydrateDict(s.variables);
                if (s.globalVariables && typeof s.globalVariables === 'object') currentGlobalVariables = hydrateDict(s.globalVariables);
                if (typeof s.allPresetsJSON === 'string') { try { initialPresetsList = JSON.parse(s.allPresetsJSON); } catch (_) {} }
                if (typeof s.chatJSON === 'string') { try { initialChat = JSON.parse(s.chatJSON); } catch (_) {} }
                if (typeof s.oaiJSON === 'string') {
                  try {
                    initialOAISettings = JSON.parse(s.oaiJSON);
                    window.oai_settings = initialOAISettings;
                    window.__stOpenAIModule.oai_settings = initialOAISettings;
                  } catch (_) {}
                }
                if (s.phase === 'post_reply') {
                  const idx = Math.max(0, (Array.isArray(initialChat) ? initialChat.length : 1) - 1);
                  await stEventSource.emit(stEventTypes.MESSAGE_RECEIVED, idx);
                  await stEventSource.emit(stEventTypes.CHARACTER_MESSAGE_RENDERED, idx);
                  await stEventSource.emit(stEventTypes.GENERATION_ENDED, s.replyText || '');
                } else if (s.phase === 'chat_changed') {
                  await stEventSource.emit(stEventTypes.CHAT_CHANGED, presetName);
                  await stEventSource.emit(stEventTypes.OAI_PRESET_CHANGED_AFTER, presetName);
                  await stEventSource.emit(stEventTypes.SETTINGS_UPDATED);
                } else {
                  await stEventSource.emit(stEventTypes.MESSAGE_SENT, Math.max(0, (Array.isArray(initialChat) ? initialChat.length : 1) - 1));
                  await stEventSource.emit(stEventTypes.GENERATION_STARTED, 'normal', {}, false);
                  await stEventSource.emit(stEventTypes.GENERATION_AFTER_COMMANDS, 'normal', {}, false);
                  await stEventSource.emit(stEventTypes.WORLD_INFO_ACTIVATED, []);
                  await stEventSource.emit(stEventTypes.CHAT_COMPLETION_SETTINGS_READY, initialOAISettings);
                  const prompts = Array.isArray(initialOAISettings.prompts) ? initialOAISettings.prompts : [];
                  await stEventSource.emit(stEventTypes.CHAT_COMPLETION_PROMPT_READY, {
                    chat: prompts.filter(function(p) { return p && p.enabled && !p.marker; }),
                    dryRun: false
                  });
                }
                syncPresetEntriesToHost();
              } catch (e) {
                postBridge({ type: 'scriptError', phaseID, kind: 'event', pluginID: 'persistent-host' });
              }
              postBridge({ type: 'hookDone', phaseID });
            };

            window.__stExecuteTurnFetch = async function(turnReqId, pluginBodyJSON) {
              try {
                if (typeof window.fetch !== 'function' || window.fetch === window.__stOrigFetch) {
                  postBridge({ type: 'virtualTurnNotHooked', turnReqId: turnReqId });
                  return;
                }
                const ac = new AbortController();
                abortControllersByTurn[turnReqId] = ac;
                turnBySignal.set(ac.signal, turnReqId);
                let pending;
                dispatchingTurn = turnReqId;
                try {
                  pending = window.fetch('/api/backends/chat-completions/generate', {
                    method: 'POST',
                    headers: { 'Content-Type': 'application/json', 'Accept': 'text/event-stream, application/json', [turnHeader]: turnReqId },
                    body: pluginBodyJSON,
                    signal: ac.signal
                  });
                } finally {
                  dispatchingTurn = null;
                }
                const res = await pending;
                const status = res.status || 200;
                const ct = (res.headers && res.headers.get ? res.headers.get('content-type') : '') || 'text/event-stream';
                let fullText = '';
                if (res.body && typeof res.body.getReader === 'function') {
                  const reader = res.body.getReader();
                  const decoder = new TextDecoder('utf-8');
                  while (true) {
                    const step = await reader.read();
                    if (step.done) break;
                    const textChunk = decoder.decode(step.value, { stream: true });
                    if (textChunk) {
                      fullText += textChunk;
                      postBridge({ type: 'virtualTurnChunk', turnReqId: turnReqId, status: status, contentType: ct, textChunk: textChunk });
                    }
                  }
                  const tail = decoder.decode();
                  if (tail) {
                    fullText += tail;
                    postBridge({ type: 'virtualTurnChunk', turnReqId: turnReqId, status: status, contentType: ct, textChunk: tail });
                  }
                } else {
                  fullText = await res.text();
                }
                postBridge({ type: 'syncWebStorage', items: persistedStorage });
                syncPresetEntriesToHost();
                postBridge({ type: 'virtualTurnDone', turnReqId: turnReqId, status: status, contentType: ct, fullText: fullText });
              } catch {
                postBridge({ type: 'virtualTurnError', turnReqId: turnReqId });
              } finally {
                delete abortControllersByTurn[turnReqId];
              }
            };

            window.__stAbortAllVirtualFetches = function(turnReqId) {
              const ac = abortControllersByTurn[turnReqId];
              if (ac) {
                try { ac.abort(); } catch (_) {}
                delete abortControllersByTurn[turnReqId];
              }
              // A plugin may have omitted the original AbortSignal when rebuilding the request.
              Object.keys(pendingStreams).forEach(function(reqId) {
                if (pendingStreams[reqId]?.turnReqId === turnReqId) {
                  window.__stVirtualStreamError(reqId, 'Aborted');
                }
              });
            };
          })();
          </script>
        </head>
        <body>
          <div id="xb-script-buttons-bar"></div>
          <button id="extensionsMenuButton" type="button" hidden aria-hidden="true"></button>
          <div id="extensionsMenu"></div>
          <div id="extensions_settings"></div>
          <div id="extensions_settings2"></div>
          \(hiddenModelControls)
        </body>
        </html>
        """
    }
}
