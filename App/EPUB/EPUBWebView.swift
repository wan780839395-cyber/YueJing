import Foundation
import ReaderDomain
import SwiftUI
import UIKit
import WebKit

/// One controlled chapter/epoch load or reflow request for EPUBWebViewController.
struct EPUBNavigationRequest: Equatable {
    let id: UUID
    let token: EPUBNavigationToken
    let publication: EPUBPublication
    let targetPosition: EPUBReadingPosition?
    let fragment: String?
    let preferences: ReaderPreferences
    let preserveTargetAnchor: Bool
    let reloadDocument: Bool
    var startAtEnd: Bool = false
    var readingMode: EPUBReadingMode = .scroll
    var preserveViewport: Bool = false
    var layoutMode: EPUBLayoutMode = .original
    var userFontID: String? = nil

    static func == (lhs: EPUBNavigationRequest, rhs: EPUBNavigationRequest) -> Bool {
        lhs.id == rhs.id &&
            lhs.token == rhs.token &&
            lhs.publication.package == rhs.publication.package &&
            lhs.publication.resourceRoot == rhs.publication.resourceRoot &&
            lhs.targetPosition == rhs.targetPosition &&
            lhs.fragment == rhs.fragment &&
            lhs.preferences == rhs.preferences &&
            lhs.preserveTargetAnchor == rhs.preserveTargetAnchor &&
            lhs.reloadDocument == rhs.reloadDocument && lhs.startAtEnd == rhs.startAtEnd &&
            lhs.readingMode == rhs.readingMode && lhs.preserveViewport == rhs.preserveViewport &&
            lhs.layoutMode == rhs.layoutMode && lhs.userFontID == rhs.userFontID
    }
}

struct EPUBSceneEvent: Equatable {
    let routeID: UUID
    let owner: ObjectIdentifier
    let binding: UUID
    let revision: UUID
    let active: Bool
}

/// Handle bridging EPUBReaderViewModel and the live EPUBWebViewController.
@MainActor
final class EPUBWebViewHandle {
    weak var controller: EPUBWebViewController?
    private(set) var latestPayload: EPUBLocatorPayload?
    private var preparedController: EPUBWebViewController?
    private(set) var interactionActive = true
    private var nativeRouteID: UUID?
    private var sceneBinding: UUID?
    private var sceneRevision = UUID()
    private var acceptedSceneActive: Bool?
    private struct ModelSceneRequest {
        let event: EPUBSceneEvent
        let apply: @MainActor (Bool) async -> Void
    }
    private struct ModelSceneTransition {
        let id: UUID
        let request: ModelSceneRequest
        var started = false
    }
    private var completedModelPhase: Bool? = true
    private var modelSceneRouteID: UUID?
    private var pendingModelScene: ModelSceneRequest?
    private var modelSceneTransition: ModelSceneTransition?
    private(set) var modelSceneTask: Task<Void, Never>?

    init(preparedController: EPUBWebViewController? = nil) {
        self.preparedController = preparedController
    }

    func configureSceneAuthority(_ value: EPUBWebViewController, routeID: UUID,
                                onChange: @escaping @MainActor (EPUBSceneEvent) -> Void) {
        guard controller === value else { return }
        if let modelSceneRouteID, modelSceneRouteID != routeID {
            modelSceneTask?.cancel(); pendingModelScene = nil; completedModelPhase = nil
        }
        modelSceneRouteID = routeID
        nativeRouteID = routeID
        value.prepareSceneAuthority(handle: self, routeID: routeID)
        value.onSceneInteraction = onChange
    }

    func ownsSceneController(_ value: EPUBWebViewController, routeID: UUID) -> Bool {
        controller === value && nativeRouteID == routeID
    }

    func beginSceneBinding(_ value: EPUBWebViewController, routeID: UUID, binding: UUID) -> Bool {
        guard ownsSceneController(value, routeID: routeID) else { return false }
        sceneBinding = binding; sceneRevision = UUID(); acceptedSceneActive = nil
        return true
    }

    func endSceneBinding(_ value: EPUBWebViewController, binding: UUID) {
        guard controller === value, sceneBinding == binding else { return }
        sceneBinding = nil; sceneRevision = UUID(); acceptedSceneActive = nil
        pendingModelScene = nil
    }

    @discardableResult
    func acceptScenePhase(_ active: Bool, from value: EPUBWebViewController, scene: UIWindowScene,
                          routeID: UUID, binding: UUID) -> Bool {
        guard ownsSceneController(value, routeID: routeID), sceneBinding == binding,
              value.matchesSceneBinding(binding, scene: scene),
              !active || scene.activationState == .foregroundActive,
              acceptedSceneActive != active else { return false }
        acceptedSceneActive = active; sceneRevision = UUID()
        interactionActive = active
        let event = EPUBSceneEvent(routeID: routeID, owner: ObjectIdentifier(value),
                                   binding: binding, revision: sceneRevision, active: active)
        value.onSceneInteraction?(event)
        return true
    }

    func isCurrent(_ event: EPUBSceneEvent, routeID: UUID) -> Bool {
        guard let controller else { return false }
        return event.routeID == routeID && nativeRouteID == routeID &&
            event.owner == ObjectIdentifier(controller) && event.binding == sceneBinding &&
            event.revision == sceneRevision && controller.matchesSceneBinding(event.binding)
    }

    func isSceneActiveForControls(routeID: UUID) -> Bool {
        guard interactionActive, let controller, ownsSceneController(controller, routeID: routeID) else {
            return false
        }
        guard let scene = controller.viewIfLoaded?.window?.windowScene else { return false }
        return scene.activationState == .foregroundActive
    }

    var isNativeSceneForegroundActive: Bool {
        interactionActive && controller?.viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive
    }

    func scheduleModelSceneTransition(_ event: EPUBSceneEvent, routeID: UUID,
                                     apply: @escaping @MainActor (Bool) async -> Void) {
        guard isCurrent(event, routeID: routeID) else { return }
        pendingModelScene = ModelSceneRequest(event: event, apply: apply)
        if let running = modelSceneTransition {
            if running.request.event.routeID != routeID ||
               (running.request.event.active != event.active && (!running.started || running.request.event.active)) {
                modelSceneTask?.cancel()
            }
            return
        }
        startModelSceneTransition()
    }

    private func startModelSceneTransition() {
        guard modelSceneTransition == nil, let request = pendingModelScene else { return }
        pendingModelScene = nil
        let event = request.event
        guard isCurrent(event, routeID: event.routeID), completedModelPhase != event.active else { return }
        let id = UUID()
        modelSceneTransition = ModelSceneTransition(id: id, request: request)
        modelSceneTask = Task { [weak self] in
            guard let self else { return }
            guard !Task.isCancelled, self.isCurrent(event, routeID: event.routeID) else {
                self.finishModelSceneTransition(id, completed: false); return
            }
            self.modelSceneTransition?.started = true
            await request.apply(event.active)
            self.finishModelSceneTransition(id, completed: !Task.isCancelled)
        }
    }

    private func finishModelSceneTransition(_ id: UUID, completed: Bool) {
        guard let running = modelSceneTransition, running.id == id else { return }
        if running.started, running.request.event.routeID == modelSceneRouteID {
            completedModelPhase = completed ? running.request.event.active : nil
        }
        modelSceneTask = nil; modelSceneTransition = nil
        startModelSceneTransition()
    }

    func makeController() -> EPUBWebViewController {
        let value = preparedController ?? EPUBWebViewController()
        preparedController = nil
        value.restoreCallbacks()
        attach(value)
        return value
    }

    func discardPendingReopen() {
        preparedController?.detachCallbacks()
        preparedController = nil
        controller?.discardParkedState() // Keep attached business callbacks available for retry/cold loading.
    }

    func detachAll() {
        if let controller { detach(controller) }
        preparedController?.detachCallbacks()
        preparedController = nil
        latestPayload = nil
    }

    func releaseParkedController(_ value: EPUBWebViewController) {
        guard controller === value else { return }
        nativeRouteID = nil; sceneBinding = nil; sceneRevision = UUID(); acceptedSceneActive = nil
        pendingModelScene = nil
        controller = nil // Old SwiftUI dismantle must not invalidate a transferred renderer.
        latestPayload = nil
    }

    func attach(_ value: EPUBWebViewController) {
        if let old = controller, old !== value {
            old.detachCallbacks()
        }
        if controller !== value {
            nativeRouteID = nil; sceneBinding = nil; sceneRevision = UUID(); acceptedSceneActive = nil
            pendingModelScene = nil
        }
        controller = value
    }

    func detach(_ value: EPUBWebViewController) {
        guard controller === value else { return }
        nativeRouteID = nil; sceneBinding = nil; sceneRevision = UUID(); acceptedSceneActive = nil
        pendingModelScene = nil
        value.detachCallbacks()
        controller = nil
    }

    func recordPayload(_ payload: EPUBLocatorPayload) {
        latestPayload = payload
    }

    func clearPayload() {
        latestPayload = nil
    }

    func sampleNow() async -> EPUBLocatorPayload? {
        guard let controller else { return latestPayload }
        if let fresh = await controller.sampleVisibleNow() {
            latestPayload = fresh
            return fresh
        }
        return latestPayload
    }
}

@MainActor
private final class WeakScriptMessageProxy: NSObject, WKScriptMessageHandler {
    weak var target: EPUBWebViewController?

    init(target: EPUBWebViewController) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.handleScriptMessage(message)
    }
}

/// Hosts WKWebView with custom yjepub: scheme, content rules, disabled page JS, and isolated locator world.
@MainActor
final class EPUBWebViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, UIScrollViewDelegate, UIGestureRecognizerDelegate {
    private static let contentRulesIdentifier = "dev.yuejing.epub.contentrules.v1"
    private static let contentRulesJSON = """
    [
      {
        "trigger": { "url-filter": "^https?://.*" },
        "action": { "type": "block" }
      },
      {
        "trigger": { "url-filter": "^wss?://.*" },
        "action": { "type": "block" }
      },
      {
        "trigger": { "url-filter": "^file://.*" },
        "action": { "type": "block" }
      },
      {
        "trigger": { "url-filter": "^ftp://.*" },
        "action": { "type": "block" }
      }
    ]
    """
    private static var cachedRuleList: WKContentRuleList?

    private(set) var resourceHandler = EPUBResourceHandler()
    convenience init(userFonts: EPUBUserFontStore) {
        self.init(nibName: nil, bundle: nil)
        resourceHandler = EPUBResourceHandler(userFonts: userFonts)
    }
    private(set) var webView: WKWebView!
    private let canvasAccessibilityView = UIView(frame: .zero)
    private var messageProxy: WeakScriptMessageProxy?
    private(set) var activeRequest: EPUBNavigationRequest?
    private var loadedDocumentToken: EPUBNavigationToken?
    private var loadedDocumentPath: String?
    private var loadTask: Task<Void, Never>?
    private var loadingNavigation: WKNavigation?
    private var readinessTask: Task<Void, Never>?
    private var beganTapDuringDeceleration = false
    private(set) var deniedNavigations: [String] = []
    private var readyToken: EPUBNavigationToken?
    private var pageAnimationToken: EPUBNavigationToken?
    // Owned by activeRequest, independent of manual page animation. Only a confirmed
    // landing receipt may cross a preserveViewport promotion (never a motion command).
    private enum AutoPage: Equatable {
        case idle, sliding(CGFloat), awaitingLocator(CGFloat), landed
    }
    private var autoPage = AutoPage.idle
    private var frozenAutoX: CGFloat?
    private var dragOrigin: (token: EPUBNavigationToken, offset: CGFloat)?
    private var pagePan: UIPanGestureRecognizer?
    private var pagePanToken: EPUBNavigationToken?
    private var interactionGeneration = UUID()
    private var scrollDirection: EPUBPageDirection?
    private var transitionSnapshot: UIView?
    private let restorationCover = UIView()
    var isRestorationCovered: Bool { !restorationCover.isHidden }
    private var pendingPresentationToken: EPUBNavigationToken?
    var hasTransitionSnapshot: Bool { transitionSnapshot != nil }
    private enum ReadinessPhase: String {
        case preparing, navigating, rebasing, configuring, restoringWindow, awaitingPresentation, ready
    }
    private var readinessPhase = ReadinessPhase.preparing
    private(set) var lastReadinessFailure: String?
    private(set) var documentLoadCount = 0
    private(set) var renderedChapterPaths: Set<String> = []
    private var windowTask: Task<Void, Never>?
    private var windowInFlight = false
    private var windowChapterCount = EPUBChapterWindow.defaultChapters
    private var windowRequestedPaths: Set<String> = []
    private var windowFailedToken: EPUBNavigationToken?
    private var windowDeferredToken: EPUBNavigationToken?
    private var pendingViewportRestoreToken: EPUBNavigationToken?
    private var nativeScrollActive = false
    private var runtimeTrace = EPUBRuntimeTrace()
    private var fontResourceFailureSummary: String?
#if DEBUG
    private(set) var debugSpeechSampleOutcome = "none"
    private(set) var debugApplyPath = "none"
    private(set) var debugRebaseOutcome = "none"
    private(set) var debugConfigureOutcome = "none"
    private(set) var debugNavigationOutcome = "none"
    private(set) var debugLastLocatorKind = "none"
    private(set) var debugLastJSReason = "none"
    var debugReadinessPhase: String { readinessPhase.rawValue }
    var debugHasActiveRequest: Bool { activeRequest != nil }
    var debugHasPendingViewportRestore: Bool { pendingViewportRestoreToken != nil }
    var debugWindowInFlight: Bool { windowInFlight }
    var debugWebViewLoading: Bool { webView?.isLoading ?? false }
    var debugRenderedCount: Int { renderedChapterPaths.count }
    func debugMatchesActiveToken(_ token: EPUBNavigationToken?) -> Bool { token != nil && activeRequest?.token == token }
    func debugMatchesReadyToken(_ token: EPUBNavigationToken?) -> Bool { token != nil && readyToken == token }
    func debugMatchesLoadedToken(_ token: EPUBNavigationToken?) -> Bool { token != nil && loadedDocumentToken == token }
    func debugContainsPath(_ path: String?) -> Bool { path.map(renderedChapterPaths.contains) ?? false }
    func debugRenderedEqualsSpine(_ spine: [String]) -> Bool { renderedChapterPaths == Set(spine) }
    private static func debugMapJSReason(_ reason: String?) -> String {
        guard let reason else { return "none" }
        switch reason {
        case "image-layout-not-ready": return "image_layout_not_ready"
        case "font-not-ready": return "font_not_ready"
        case "dom-node-count-mismatch": return "dom_node_count_mismatch"
        case "dom-node-length-mismatch": return "dom_node_length_mismatch"
        case "target-restore-failed": return "target_restore_failed"
        case "viewport-scroll-not-settled": return "viewport_scroll_not_settled"
        case "empty-visible-sample": return "empty_visible_sample"
        default: return "other"
        }
    }
#endif
    private struct ParkedDocument {
        let request: EPUBNavigationRequest
        let paths: Set<String>
        let chapterCount: Int
        let viewport: CGSize
    }
    private var parkedDocument: ParkedDocument?
    private var parkedLease: EPUBContentLease?
    private var parkingID: UUID?
    private var pendingParkReply: EPUBParkReply?
    private(set) var parkedEstimatedBytes = 0
    private(set) var parkedCost: EPUBRendererCost?
    private(set) var parkDiagnostics = EPUBReopenDiagnostics()
    var hasParkedDocument: Bool { parkedDocument != nil }
    private(set) var closedDocumentReuseCount = 0
    private var pendingClosedReuseToken: EPUBNavigationToken?
    var onPreloadFailure: (@MainActor () -> Void)?
    var interactionEnabled = true {
        didSet {
            if oldValue != interactionEnabled {
                interactionGeneration = UUID()
                pagePanToken = nil
                dragOrigin = nil
                if interactionEnabled, activeRequest?.preserveViewport == true,
                   let token = readyToken { reportVisiblePosition(for: token) }
            }
        }
    }
    var onChapterBoundary: (@MainActor (EPUBPageDirection, EPUBNavigationToken) -> Bool)?

    var onLocatorEvent: (@MainActor (EPUBLocatorPayload) -> Void)?
    var onLoadFailure: (@MainActor (Error, EPUBNavigationToken) -> Void)?
    var onInternalLink: (@MainActor (String, String?) -> Void)?
    var toolIntent: (@MainActor () -> UUID)?
    var onToolsInteraction: (@MainActor (ReadingToolsInteraction) -> Void)?
    private weak var sceneHandle: EPUBWebViewHandle?
    private var sceneRouteID: UUID?
    private weak var boundScene: UIWindowScene?
    private(set) var sceneBindingID: UUID?
    var onSceneInteraction: (@MainActor (EPUBSceneEvent) -> Void)?
    private var sceneObservation: SceneObservation?

    @MainActor
    private final class SceneObservation: NSObject {
        private weak var owner: EPUBWebViewController?
        private weak var scene: UIWindowScene?
        private let routeID: UUID
        private let binding: UUID
        init(owner: EPUBWebViewController, scene: UIWindowScene, routeID: UUID, binding: UUID) {
            self.owner = owner; self.scene = scene; self.routeID = routeID; self.binding = binding
            super.init()
            for name in [UIScene.didActivateNotification, UIScene.willDeactivateNotification, UIScene.didEnterBackgroundNotification] {
                NotificationCenter.default.addObserver(self, selector: #selector(receive(_:)), name: name, object: scene)
            }
        }
        @objc private func receive(_ notification: Notification) {
            owner?.sceneLifecycleChanged(notification, routeID: routeID, binding: binding)
        }
        func stop() {
            if let scene {
                for name in [UIScene.didActivateNotification, UIScene.willDeactivateNotification, UIScene.didEnterBackgroundNotification] {
                    NotificationCenter.default.removeObserver(self, name: name, object: scene)
                }
            }
            owner = nil
        }
    }

    func prepareSceneAuthority(handle: EPUBWebViewHandle, routeID: UUID) {
        guard sceneHandle !== handle || sceneRouteID != routeID else { return }
        revokeSceneBinding()
        sceneHandle = handle; sceneRouteID = routeID
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        bindCurrentScene()
    }

    private func bindCurrentScene() {
        guard let sceneHandle, let sceneRouteID,
              sceneHandle.ownsSceneController(self, routeID: sceneRouteID) else { return }
        guard let scene = viewIfLoaded?.window?.windowScene else { revokeSceneBinding(); return }
        if boundScene !== scene || sceneBindingID == nil {
            revokeSceneBinding()
            let binding = UUID()
            guard sceneHandle.beginSceneBinding(self, routeID: sceneRouteID, binding: binding) else { return }
            boundScene = scene; sceneBindingID = binding
            sceneObservation = SceneObservation(owner: self, scene: scene, routeID: sceneRouteID, binding: binding)
        }
        forwardScenePhase(scene.activationState == .foregroundActive, scene: scene)
    }

    func matchesSceneBinding(_ binding: UUID, scene: UIWindowScene? = nil) -> Bool {
        guard sceneBindingID == binding, let boundScene,
              viewIfLoaded?.window?.windowScene === boundScene else { return false }
        return scene == nil || scene === boundScene
    }

    private func sceneLifecycleChanged(_ notification: Notification, routeID: UUID, binding: UUID) {
        guard routeID == sceneRouteID, binding == sceneBindingID,
              let scene = notification.object as? UIWindowScene, scene === boundScene else { return }
        switch notification.name {
        case UIScene.didActivateNotification:
            guard scene.activationState == .foregroundActive else { return }
            forwardScenePhase(true, scene: scene)
        case UIScene.willDeactivateNotification, UIScene.didEnterBackgroundNotification:
            forwardScenePhase(false, scene: scene)
        default: return
        }
    }

    private func forwardScenePhase(_ active: Bool, scene: UIWindowScene) {
        guard let sceneRouteID, let binding = sceneBindingID else { return }
        sceneHandle?.acceptScenePhase(active, from: self, scene: scene, routeID: sceneRouteID, binding: binding)
    }

    private func revokeSceneBinding() {
        sceneObservation?.stop(); sceneObservation = nil
        if let binding = sceneBindingID { sceneHandle?.endSceneBinding(self, binding: binding) }
        boundScene = nil; sceneBindingID = nil
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        setupWebViewIfNeeded()
    }

    func setupWebViewIfNeeded() {
        guard webView == nil else { return }
        resourceHandler.onFontResourceFailure = { [weak self] error, token in
            guard let self, self.activeRequest?.token == token else { return }
            switch error as? EPUBError {
            case .corruptResource: self.fontResourceFailureSummary = "font-resource: integrity-or-size-failure"
            case .unsafePath: self.fontResourceFailureSummary = "font-resource: unsafe-path-rejected"
            case .limitExceeded: self.fontResourceFailureSummary = "font-resource: budget-exceeded"
            default: self.fontResourceFailureSummary = "font-resource: transport-or-capability-failure"
            }
            self.failReadiness(for: token, error: error, revokeReady: true)
        }
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let pagePrefs = WKWebpagePreferences()
        pagePrefs.allowsContentJavaScript = false
        config.defaultWebpagePreferences = pagePrefs
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.setURLSchemeHandler(resourceHandler, forURLScheme: EPUBResourceHandler.scheme)
        config.userContentController.addUserScript(EPUBLocationScript.makeUserScript())
        let proxy = WeakScriptMessageProxy(target: self)
        messageProxy = proxy
        config.userContentController.add(
            proxy,
            contentWorld: EPUBLocationScript.world,
            name: EPUBLocationScript.handlerName
        )

        // Accessing view here can synchronously reenter via viewDidLoad before
        // webView is assigned. Publish the instance before loading the root view.
        runtimeTrace.record(.webViewCreationStarted)
        let created = WKWebView(frame: .zero, configuration: config)
        runtimeTrace.record(.webViewCreated)
        created.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        created.navigationDelegate = self
        created.uiDelegate = self
        created.scrollView.delegate = self
        created.scrollView.contentInsetAdjustmentBehavior = .never
        created.scrollView.alwaysBounceVertical = true
        created.scrollView.showsVerticalScrollIndicator = false
        created.scrollView.showsHorizontalScrollIndicator = false
        created.scrollView.panGestureRecognizer.maximumNumberOfTouches = 1
        created.scrollView.pinchGestureRecognizer?.isEnabled = false
        created.isOpaque = false
        created.allowsBackForwardNavigationGestures = false
        created.allowsLinkPreview = false
        created.accessibilityIdentifier = "reader.viewport"
        webView = created
        created.frame = view.bounds
        view.addSubview(created)

        canvasAccessibilityView.backgroundColor = .clear
        canvasAccessibilityView.isUserInteractionEnabled = false
        canvasAccessibilityView.isAccessibilityElement = false
        canvasAccessibilityView.accessibilityTraits = .staticText
        canvasAccessibilityView.accessibilityIdentifier = "reader.text.canvas"
        view.addSubview(canvasAccessibilityView)
        // Keep WebKit mounted/visible so layout and animation frames can run.
        // The native cover protects even the first document, where no snapshot exists.
        restorationCover.frame = view.bounds
        restorationCover.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        restorationCover.isUserInteractionEnabled = false
        restorationCover.accessibilityElementsHidden = true
        restorationCover.backgroundColor = view.backgroundColor ?? .systemBackground
        view.addSubview(restorationCover)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleViewportTap(_:)))
        tap.cancelsTouchesInView = false
        tap.delegate = self
        created.addGestureRecognizer(tap)

        let horizontal = UIPanGestureRecognizer(target: self, action: #selector(handlePagePan(_:)))
        horizontal.minimumNumberOfTouches = 1
        horizontal.maximumNumberOfTouches = 1
        horizontal.delegate = self
        pagePan = horizontal
        created.addGestureRecognizer(horizontal)
        created.scrollView.panGestureRecognizer.require(toFail: horizontal)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        webView?.frame = view.bounds
        restorationCover.frame = view.bounds
        transitionSnapshot?.frame = view.bounds
        webView?.scrollView.pinchGestureRecognizer?.isEnabled = false
        applyReadingGesturePolicy()
        let insetBounds = view.bounds.inset(by: UIEdgeInsets(top: 56, left: 16, bottom: 56, right: 16))
        if insetBounds.width > 0 && insetBounds.height > 0 {
            canvasAccessibilityView.frame = insetBounds
        } else {
            canvasAccessibilityView.frame = view.bounds
        }
    }

    private func applyReadingGesturePolicy() {
        guard let webView, let request = activeRequest else { return }
        let vertical = request.readingMode == .scroll
        // WebKit may reset UIScrollView gesture state while installing new content.
        // Reassert the policy at lifecycle boundaries, without resetting an active vertical drag.
        if webView.scrollView.isScrollEnabled != vertical { webView.scrollView.isScrollEnabled = vertical }
        if webView.scrollView.panGestureRecognizer.isEnabled != vertical {
            webView.scrollView.panGestureRecognizer.isEnabled = vertical
        }
        pagePan?.isEnabled = !vertical
        webView.scrollView.alwaysBounceVertical = vertical
        // This is a moving chapter window, not the whole book: its scrollbar jumps
        // as neighbors enter/leave. Keep reading immersive without a misleading thumb.
        webView.scrollView.showsVerticalScrollIndicator = false
        webView.scrollView.showsHorizontalScrollIndicator = false
    }

    func applyTheme(_ theme: ReaderTheme) {
        setupWebViewIfNeeded()
        view.backgroundColor = theme.background
        webView.backgroundColor = theme.background
        webView.scrollView.backgroundColor = theme.background
        restorationCover.backgroundColor = theme.background
    }

    func apply(_ request: EPUBNavigationRequest) {
        setupWebViewIfNeeded()
        applyTheme(request.preferences.theme)
        guard activeRequest != request else { return }
        fontResourceFailureSummary = nil
        #if DEBUG
        debugApplyPath = "none"
        debugRebaseOutcome = "none"
        debugConfigureOutcome = "none"
        debugNavigationOutcome = "none"
        debugLastLocatorKind = "none"
        debugLastJSReason = "none"
        #endif
        runtimeTrace.record(request.preserveViewport ? .promotion : .navigation)
        let parked = parkedDocument
        let reuseClosed = !request.reloadDocument && parked?.paths.contains(request.token.path) == true &&
            parked?.request.publication.package == request.publication.package &&
            parked?.request.userFontID == request.userFontID &&
            parked?.request.publication.resourceRoot == request.publication.resourceRoot &&
            parked?.request.token.sessionID != request.token.sessionID
        let previous = activeRequest ?? parked?.request
        let reuseDOM = reuseClosed || (!request.reloadDocument && renderedChapterPaths.contains(request.token.path) &&
            readyToken != nil && readyToken == previous?.token &&
            previous?.userFontID == request.userFontID &&
            loadedDocumentToken?.sessionID == request.token.sessionID &&
            previous?.publication.package == request.publication.package &&
            previous?.publication.resourceRoot == request.publication.resourceRoot)
        if !(reuseDOM && !reuseClosed && request.preserveViewport && autoPage == .landed) {
            cancelAutoPage()
        }
        frozenAutoX = nil
        if parked != nil || webView.navigationDelegate == nil { restoreCallbacks() }
        parkedDocument = nil // One take; fallback/retry cannot reuse a stale closed document.
        parkedLease = nil // The newly verified reader now owns an independent resource lease.
        pendingClosedReuseToken = nil
        if reuseClosed, let parked {
            renderedChapterPaths = parked.paths
            windowRequestedPaths = parked.paths
            windowChapterCount = parked.chapterCount
            pendingClosedReuseToken = request.token
        }
        // Verification has completed. Hidden WebViews may throttle animation frames needed by configure.
        webView.isHidden = false
        // Invalidated async preload work must not mutate a newly navigated document.
        if windowInFlight { runtimeTrace.record(.windowCancelled) }
        windowTask?.cancel()
        windowTask = nil
        windowInFlight = false
        windowFailedToken = nil
        windowDeferredToken = nil
        pendingViewportRestoreToken = nil
        if !reuseDOM {
            nativeScrollActive = false
            renderedChapterPaths.removeAll()
            windowRequestedPaths.removeAll()
            windowChapterCount = EPUBChapterWindow.defaultChapters
        }
        loadingNavigation = nil
        if !reuseDOM { webView.stopLoading() }
        activeRequest = request
        pendingPresentationToken = request.token
        readinessPhase = .preparing
        parkDiagnostics = EPUBReopenDiagnostics() // A new document/session attempt starts a new controller trace.
        readyToken = nil
        pageAnimationToken = nil
        dragOrigin = nil
        pagePanToken = nil
        scrollDirection = nil
        applyReadingGesturePolicy()
        readinessTask?.cancel()
        let expectedToken = request.token
        readinessTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.expireReadiness(for: expectedToken)
        }
        let capability = EPUBResourceCapability(
            token: request.token,
            publication: request.publication,
            preferences: request.preferences,
            readingMode: request.readingMode, layoutMode: request.layoutMode, userFontID: request.userFontID
        )
        resourceHandler.activate(capability)

        loadTask?.cancel()
        loadTask = nil
        // Explicit jumps/reflow can reuse the DOM too. Preserve the last frame
        // before any CSS/font/anchor mutation, not only before a full reload.
        if !request.preserveViewport, loadedDocumentPath != nil, transitionSnapshot == nil {
            transitionSnapshot = webView.snapshotView(afterScreenUpdates: false)
            if let transitionSnapshot {
                transitionSnapshot.frame = webView.frame
                transitionSnapshot.isUserInteractionEnabled = false
                transitionSnapshot.accessibilityElementsHidden = true
                view.addSubview(transitionSnapshot)
            }
        }
        if !request.preserveViewport || reuseClosed || loadedDocumentPath == nil {
            coverUnconfirmedContent()
            if let transitionSnapshot { view.bringSubviewToFront(transitionSnapshot) }
        }
        if reuseDOM, let previous {
            // The DOM is verified already. Move resource/link URLs to the new capability
            // without admitting the old epoch's URLs or downloading the XHTML again.
            #if DEBUG
            debugApplyPath = reuseClosed ? "reuse_closed" : "reuse_dom"
            #endif
            rebaseLoadedDOM(from: previous.token, to: request, reopening: reuseClosed)
            return
        }
        #if DEBUG
        debugApplyPath = "full_load"
        #endif
        clearAccessibilityCanvas()
        loadedDocumentPath = nil
        loadedDocumentToken = nil
        loadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await Self.installContentRulesIfNeeded(on: self.webView.configuration.userContentController)
                guard !Task.isCancelled, self.activeRequest == request else { return }
                guard let url = EPUBResourceCapability.url(for: request.token) else { throw EPUBError.invalidPackage }
                self.documentLoadCount += 1
                self.runtimeTrace.record(.documentLoad)
                self.readinessPhase = .navigating
                self.loadingNavigation = self.webView.load(URLRequest(url: url))
            } catch {
                guard !Task.isCancelled, self.activeRequest == request else { return }
                self.failReadiness(for: request.token, error: error)
            }
        }
    }

    private func coverUnconfirmedContent() {
        restorationCover.isHidden = false
        view.bringSubviewToFront(restorationCover)
        canvasAccessibilityView.accessibilityElementsHidden = true
        webView?.accessibilityElementsHidden = true
    }

    /// Locator readiness is not the model's markReady acknowledgement. Keep the last
    /// frame until that current-token transaction succeeds; never add a visual delay.
    @discardableResult
    func acknowledgePresentation(for token: EPUBNavigationToken) -> Bool {
        guard activeRequest?.token == token, readyToken == token else { return false }
        readinessTask?.cancel()
        pendingPresentationToken = nil
        readinessTask = nil
        readinessPhase = .ready
        transitionSnapshot?.removeFromSuperview()
        transitionSnapshot = nil
        restorationCover.isHidden = true
        canvasAccessibilityView.accessibilityElementsHidden = false
        webView.accessibilityElementsHidden = false
        return true
    }

    /// Reject a current presentation without leaving a stale frame or resource authority.
    func rejectPresentation(for token: EPUBNavigationToken) {
        failReadiness(for: token, error: EPUBError.invalidPosition, revokeReady: true)
    }

    /// A missing didFinish/JS-ready callback must not leave the reader loading forever.
    /// The deadline starts before content rules/navigation; stale deadlines cannot cancel a retry.
    func expireReadiness(for token: EPUBNavigationToken) {
        guard activeRequest?.token == token, readyToken != token || pendingPresentationToken == token else { return }
        lastReadinessFailure = "就绪截止阶段：\(readinessPhase.rawValue)；邻章任务：\(windowInFlight)；运动中：\(nativeScrollActive)。预算未延长，原记录保留。"
        #if DEBUG && targetEnvironment(simulator)
        if EPUBUITestFixture.isRequested {
            print("EPUB_FIXTURE_DEADLINE phase=\(debugReadinessPhase) nav=\(debugNavigationOutcome) configure=\(debugConfigureOutcome) locator=\(debugLastLocatorKind) pending=\(pendingPresentationToken == token)")
        }
        #endif
        failReadiness(for: token, error: URLError(.timedOut))
    }

    private func failReadiness(for token: EPUBNavigationToken, error: Error, revokeReady: Bool = false) {
        guard activeRequest?.token == token, revokeReady || readyToken != token || pendingPresentationToken == token else { return }
        cancelAutoPage()
        readinessTask?.cancel()
        readinessTask = nil
        loadTask?.cancel()
        loadTask = nil
        if windowInFlight { runtimeTrace.record(.windowCancelled) }
        windowTask?.cancel()
        windowTask = nil
        windowInFlight = false
        pendingViewportRestoreToken = nil
        readyToken = nil
        pendingPresentationToken = nil
        activeRequest = nil
        loadingNavigation = nil
        loadedDocumentToken = nil
        loadedDocumentPath = nil
        renderedChapterPaths.removeAll()
        resourceHandler.invalidate()
        webView.stopLoading()
        coverUnconfirmedContent()
        transitionSnapshot?.removeFromSuperview()
        transitionSnapshot = nil
        onLoadFailure?(error, token)
    }

    /// Revoke native authority first; cancel JS transactions and retain only acknowledged installed paths.
    func parkForReopen(lease: EPUBContentLease) async -> Bool {
        let terminatedBeforePark = parkDiagnostics.samples.contains { $0.reason == .processTerminated }
        parkDiagnostics = EPUBReopenDiagnostics()
        if terminatedBeforePark { parkDiagnostics.record(.processTerminated) }
        guard let request = activeRequest, readyToken == request.token,
              loadedDocumentToken != nil, renderedChapterPaths.contains(request.token.path), let webView else {
            parkDiagnostics.record(.parkNotReady); return false
        }
        guard lease.publication.resourceRoot == request.publication.resourceRoot,
              lease.publication.package == request.publication.package else {
            parkDiagnostics.record(.parkContentMismatch); return false
        }
        let permitted = renderedChapterPaths.union(windowRequestedPaths)
        let count = windowChapterCount, viewport = view.bounds.size
        detachCallbacks()
        let id = UUID(); parkingID = id
        parkedLease = lease
        webView.isHidden = true
        webView.navigationDelegate = self
        let state: EPUBParkState? = await withCheckedContinuation { continuation in
            let reply = EPUBParkReply(continuation) { [weak self] in
                guard self?.parkingID == id else { return }
                self?.parkDiagnostics.record(.parkTimeout)
            }
            pendingParkReply = reply
            let script = "window.__yjEpub && JSON.stringify(window.__yjEpub.parkForReopen());"
            webView.__evaluateJavaScript(script, inFrame: nil, in: EPUBLocationScript.world) { [weak self] value, error in
                guard let self, self.parkingID == id else { reply.finish(nil); return }
                guard error == nil else {
                    self.parkDiagnostics.record(.parkJavaScriptFailure); reply.finish(nil); return
                }
                guard let json = value as? String, json.utf8.count <= 32768,
                      let data = json.data(using: .utf8), let parsed = try? JSONDecoder().decode(EPUBParkState.self, from: data) else {
                    self.parkDiagnostics.record(.parkMalformedReply); reply.finish(nil); return
                }
                reply.finish(parsed)
            }
        }
        guard parkingID == id else { return false }
        pendingParkReply = nil; parkingID = nil
        guard !Task.isCancelled else {
            parkDiagnostics.record(.parkCancelled); detachCallbacks(); return false
        }
        guard let state else { detachCallbacks(); return false }
        guard state.paths.contains(request.token.path),
              !state.paths.isEmpty, state.paths.count <= EPUBChapterWindow.maximumChapters,
              Set(state.paths).count == state.paths.count, Set(state.paths).isSubset(of: permitted),
              state.imageBytes >= 0, state.imageBytes <= 512 * 1024 * 1024 else {
            parkDiagnostics.record(.parkInvalidState); detachCallbacks(); return false
        }
        let cost = EPUBRendererCost(xhtmlBytes: request.publication.package.resources
            .filter { $0.mediaType == "application/xhtml+xml" }.reduce(0) { $0 + $1.byteCount }, imageBytes: state.imageBytes)
        parkedCost = cost
        parkedEstimatedBytes = cost.total
        parkDiagnostics.append(.init(reason: .parked, estimatedBytes: cost.total,
                                     imageBytes: cost.imageBytes, xhtmlBytes: cost.xhtmlBytes))
        parkedDocument = ParkedDocument(request: request, paths: Set(state.paths), chapterCount: count, viewport: viewport)
        return true
    }

    func restoreCallbacks() {
        setupWebViewIfNeeded()
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.scrollView.delegate = self
        let userContent = webView.configuration.userContentController
        userContent.removeScriptMessageHandler(forName: EPUBLocationScript.handlerName, contentWorld: EPUBLocationScript.world)
        let proxy = WeakScriptMessageProxy(target: self)
        messageProxy = proxy
        userContent.add(proxy, contentWorld: EPUBLocationScript.world, name: EPUBLocationScript.handlerName)
    }

    func discardParkedState() {
        if parkingID != nil { parkDiagnostics.record(.parkInvalidated) }
        parkingID = nil
        pendingParkReply?.finish(nil); pendingParkReply = nil
        parkedLease = nil
        parkedEstimatedBytes = 0
        parkedCost = nil
        pendingClosedReuseToken = nil
        parkedDocument = nil
    }

    func detachCallbacks() {
        cancelAutoPage()
        discardParkedState()
        revokeSceneBinding()
        sceneHandle = nil; sceneRouteID = nil; onSceneInteraction = nil
        nativeScrollActive = false
        interactionEnabled = false
        readinessTask?.cancel()
        readinessTask = nil
        loadTask?.cancel()
        loadTask = nil
        activeRequest = nil
        pendingViewportRestoreToken = nil
        readyToken = nil
        pendingPresentationToken = nil
        pageAnimationToken = nil
        dragOrigin = nil
        pagePanToken = nil
        if windowInFlight { runtimeTrace.record(.windowCancelled) }
        windowTask?.cancel()
        windowTask = nil
        windowInFlight = false
        renderedChapterPaths.removeAll()
        windowRequestedPaths.removeAll()
        onPreloadFailure = nil
        onChapterBoundary = nil
        loadedDocumentPath = nil
        loadedDocumentToken = nil
        if isViewLoaded { coverUnconfirmedContent() }
        transitionSnapshot?.removeFromSuperview()
        transitionSnapshot = nil
        scrollDirection = nil
        loadingNavigation = nil
        onLocatorEvent = nil
        onLoadFailure = nil
        onInternalLink = nil
        toolIntent = nil
        onToolsInteraction = nil
        resourceHandler.invalidate()
        clearAccessibilityCanvas()
        if let webView {
            webView.stopLoading()
            webView.navigationDelegate = nil
            webView.uiDelegate = nil
            webView.scrollView.delegate = nil
            webView.configuration.userContentController.removeScriptMessageHandler(
                forName: EPUBLocationScript.handlerName,
                contentWorld: EPUBLocationScript.world
            )
        }
    }

    private static func installContentRulesIfNeeded(on controller: WKUserContentController) async throws {
        if let cached = cachedRuleList {
            controller.add(cached)
            return
        }
        guard let store = WKContentRuleListStore.default() else { throw EPUBError.unsupportedContent }
        guard let list = try await store.compileContentRuleList(
            forIdentifier: contentRulesIdentifier, encodedContentRuleList: contentRulesJSON
        ) else { throw EPUBError.unsupportedContent }
        cachedRuleList = list
        controller.add(list)
    }

    private func rebaseLoadedDOM(from oldToken: EPUBNavigationToken, to request: EPUBNavigationRequest, reopening: Bool = false) {
        readinessPhase = .rebasing
        let oldHost = EPUBResourceCapability.host(for: oldToken)
        let prefix = oldHost.components(separatedBy: "--e-")[0] + "--e-"
        let hosts = [prefix, EPUBResourceCapability.host(for: request.token)]
        guard let data = try? JSONSerialization.data(withJSONObject: hosts),
              let json = String(data: data, encoding: .utf8) else { return }
        let script = """
        (function(hosts) {
            if (!window.__yjEpub) { throw new Error('retained-document-unavailable'); }
            document.querySelectorAll('[src], [href]').forEach(function(el) {
                ['src', 'href'].forEach(function(attr) {
                    var value = el.getAttribute(attr); if (!value) return;
                    // Keep decoded pixels attached. Reassigning complete image src can flash at every crossing.
                    if (attr === 'src' && el.complete && el.naturalWidth > 0) return;
                    try {
                        var url = new URL(value, document.baseURI);
                        if (url.protocol === 'yjepub:' && url.hostname.indexOf(hosts[0]) === 0) {
                            url.hostname = hosts[1]; el.setAttribute(attr, url.href);
                        }
                    } catch (_) {}
                });
            });
        })(\(json));
        """
        webView.__evaluateJavaScript(script, inFrame: nil, in: EPUBLocationScript.world) { [weak self] _, error in
            guard let self else { return }
            guard self.activeRequest == request else {
                #if DEBUG
                if self.debugRebaseOutcome == "none" { self.debugRebaseOutcome = "stale" }
                #endif
                return
            }
            if error != nil && reopening {
                #if DEBUG
                self.debugRebaseOutcome = "reopen_retry"
                #endif
                // A discarded WebContent process/DOM is recoverable, not a reason to strand opening.
                self.activeRequest = nil
                self.loadedDocumentToken = nil
                self.loadedDocumentPath = nil
                self.apply(request)
                return
            }
            if let error {
                #if DEBUG
                self.debugRebaseOutcome = "error"
                #endif
                self.failReadiness(for: request.token, error: error)
                return
            }
            #if DEBUG
            self.debugRebaseOutcome = "ok"
            #endif
            self.loadedDocumentToken = request.token
            self.loadedDocumentPath = request.token.path
            self.configureLoadedDOM(for: request)
        }
    }

    private func configureLoadedDOM(for request: EPUBNavigationRequest, installBootstrap: Bool = false) {
        readinessPhase = .configuring
        do {
            let invoke = try EPUBLocationScript.configurationInvokeScript(
                token: request.token,
                package: request.publication.package,
                targetPosition: request.targetPosition,
                fragment: request.fragment,
                preferences: request.preferences,
                preserveTargetAnchor: request.preserveTargetAnchor,
                startAtEnd: request.startAtEnd,
                readingMode: request.readingMode,
                preserveViewport: request.preserveViewport, layoutMode: request.layoutMode,
                userFontID: request.userFontID
            )
            let motion = "window.__yjEpub && window.__yjEpub.setScrollActive(\(nativeScrollActive));"
            let combined = (installBootstrap ? EPUBLocationScript.bootstrapSource + "\n" : "") + motion + invoke
            // Use the public NS_REFINED_FOR_SWIFT ObjC entry point, not libswiftWebKit.
            webView.__evaluateJavaScript(combined, inFrame: nil, in: EPUBLocationScript.world) { [weak self] _, error in
                guard let self else { return }
                guard let error else {
                    #if DEBUG
                    if self.activeRequest?.token == request.token { self.debugConfigureOutcome = "ok" }
                    #endif
                    return
                }
                Task { @MainActor [weak self] in
                    guard let self, self.activeRequest?.token == request.token else { return }
                    #if DEBUG
                    self.debugConfigureOutcome = "js_error"
                    #endif
                    self.failReadiness(for: request.token, error: error)
                }
            }
        } catch {
            #if DEBUG
            debugConfigureOutcome = "throw"
            #endif
            failReadiness(for: request.token, error: error)
        }
    }

    func refreshChapterWindow() {
        guard let current = activeRequest,
              readyToken == current.token || pendingViewportRestoreToken == current.token,
              !windowInFlight, windowFailedToken != current.token,
              windowDeferredToken != current.token || !nativeScrollActive else { return }
        let desired = EPUBChapterWindow.paths(in: current.publication.package, around: current.token.path, count: windowChapterCount)
        guard Set(desired) != renderedChapterPaths else { return }
        windowInFlight = true
        runtimeTrace.record(.windowRequested)
        windowRequestedPaths.formUnion(Set(desired).union(renderedChapterPaths))
        let chapterCount = windowChapterCount
        let installed = renderedChapterPaths
        let publication = current.publication
        let token = current.token
        let urls = Dictionary(uniqueKeysWithValues: desired.compactMap { path -> (String, String)? in
            guard let url = EPUBResourceCapability.url(for: token, path: path) else { return nil }
            return (path, url.absoluteString)
        })
        windowTask = Task { @MainActor [weak self] in
            do {
                let work = Task.detached(priority: .userInitiated) {
                    try EPUBChapterWindow.invocation(publication: publication, token: token,
                                                     installedPaths: installed, urls: urls, chapterCount: chapterCount)
                }
                let script = try await withTaskCancellationHandler {
                    try await work.value
                } onCancel: { work.cancel() }
                guard !Task.isCancelled, let self, self.activeRequest?.token == token else { return }
                self.webView.__evaluateJavaScript(script, inFrame: nil, in: EPUBLocationScript.world) { [weak self] value, error in
                    guard let self, self.activeRequest?.token == token else { return }
                    if error != nil || value as? Bool != true { self.failChapterWindow(token) }
                }
                // The JS transaction includes bounded image readiness; no unbounded busy state.
                try await Task.sleep(for: .seconds(12))
                guard !Task.isCancelled, self.activeRequest?.token == token, self.windowInFlight else { return }
                self.failChapterWindow(token)
            } catch is CancellationError {
            } catch {
                guard let self, self.activeRequest?.token == token else { return }
                self.failChapterWindow(token)
            }
        }
    }

    private func failChapterWindow(_ token: EPUBNavigationToken) {
        guard activeRequest?.token == token else { return }
        runtimeTrace.record(.windowFailed)
        windowTask?.cancel()
        windowTask = nil
        windowInFlight = false
        windowFailedToken = token
        if pendingViewportRestoreToken == token {
            failReadiness(for: token, error: EPUBError.corruptResource)
            return
        }
        onPreloadFailure?()
    }

    private func handleWindowResult(_ body: [String: Any]) {
        guard let current = activeRequest, windowInFlight,
              body["sessionID"] as? String == current.token.sessionID,
              let epoch = body["epoch"] as? String, UUID(uuidString: epoch) == current.token.epoch,
              let paths = body["paths"] as? [String],
              paths.count <= EPUBChapterWindow.maximumChapters,
              Set(paths).count == paths.count,
              paths.contains(current.token.path),
              Set(paths).isSubset(of: windowRequestedPaths) else { return }
        let previousPaths = renderedChapterPaths
        renderedChapterPaths = Set(paths)
        windowInFlight = false
        windowTask?.cancel()
        windowTask = nil
        if body["deferred"] as? Bool == true, body["error"] as? Bool != true {
            runtimeTrace.record(.windowDeferred)
            windowDeferredToken = current.token
            // Idle can arrive before this IPC acknowledgement. Retry in that case,
            // otherwise wait for the real end of dragging AND deceleration.
            if !nativeScrollActive {
                windowDeferredToken = nil
                refreshChapterWindow()
            }
            return
        }
        windowDeferredToken = nil
        if body["error"] as? Bool != true { runtimeTrace.record(.windowCommitted) }
        applyReadingGesturePolicy()
        if body["error"] as? Bool == true {
            failChapterWindow(current.token)
        } else if pendingViewportRestoreToken == current.token {
            // JS must resample/reapply the original target before it can confirm readiness.
            // Its next provisional/final reply schedules any further bounded work.
            return
        } else if body["needsMore"] as? Bool == true, windowChapterCount < EPUBChapterWindow.maximumChapters,
                  Set(EPUBChapterWindow.paths(in: current.publication.package, around: current.token.path,
                                              count: windowChapterCount)).isSubset(of: renderedChapterPaths) {
            windowChapterCount = min(EPUBChapterWindow.maximumChapters, windowChapterCount + EPUBChapterWindow.defaultChapters)
            refreshChapterWindow()
        } else if previousPaths != renderedChapterPaths {
            // One neighbor is now readable; prepare the next without blocking it.
            refreshChapterWindow()
        }
        // Refresh only accessibility diagnostics; preload completion must not save progress.
        Task { @MainActor [weak self] in _ = await self?.sampleVisibleNow() }
    }

    func handleScriptMessage(_ message: WKScriptMessage) {
        guard message.name == EPUBLocationScript.handlerName else { return }
        if let body = message.body as? [String: Any], body["kind"] as? String == "window" {
            handleWindowResult(body)
            return
        }
        guard let payload = EPUBLocationScript.parseMessage(message.body) else { return }
        receiveLocatorPayload(payload)
    }

    private func receiveLocatorPayload(_ payload: EPUBLocatorPayload) {
        guard let current = activeRequest,
              payload.sessionID == current.token.sessionID,
              payload.epoch == current.token.epoch else { return }
        if payload.kind == .scroll {
            switch autoPage {
            case .sliding: return // Intermediate columns must not save/promote a chapter.
            case .awaitingLocator(let x):
                guard abs(CGFloat(payload.scrollX) - x) < 1,
                      abs(webView.scrollView.contentOffset.x - x) < 1 else { return }
                autoPage = .landed
            case .idle, .landed: break
            }
            // Ignore IPC queued before the animation stopped at these pixels.
            if let x = frozenAutoX, abs(webView.scrollView.contentOffset.x - x) < 1,
               abs(CGFloat(payload.scrollX) - x) >= 1 { return }
        }
        if payload.path != current.token.path {
            // This is an observation, never a save authority. The model mints a new epoch.
            guard payload.kind == .scroll, interactionEnabled,
                  renderedChapterPaths.contains(payload.path) else { return }
            onLocatorEvent?(payload)
            return
        }
        if payload.kind == .ready {
            #if DEBUG
            debugLastLocatorKind = payload.restorationPending ? "ready_pending" : "ready"
            #endif
            if payload.restorationPending {
                guard current.readingMode == .scroll, current.targetPosition != nil,
                      !current.preserveViewport else { return }
                pendingViewportRestoreToken = current.token
                readinessPhase = .restoringWindow
                renderedChapterPaths.insert(current.token.path)
                var desired = EPUBChapterWindow.paths(in: current.publication.package, around: current.token.path, count: windowChapterCount)
                if Set(desired).isSubset(of: renderedChapterPaths) {
                    guard windowChapterCount < EPUBChapterWindow.maximumChapters else {
                        failChapterWindow(current.token); return
                    }
                    windowChapterCount = min(EPUBChapterWindow.maximumChapters, windowChapterCount + EPUBChapterWindow.defaultChapters)
                    desired = EPUBChapterWindow.paths(in: current.publication.package, around: current.token.path, count: windowChapterCount)
                    guard !Set(desired).isSubset(of: renderedChapterPaths) else {
                        failChapterWindow(current.token); return
                    }
                }
                refreshChapterWindow()
                return // Not presented, not saved, and the original readiness deadline remains active.
            }
            pendingViewportRestoreToken = nil
            if pendingClosedReuseToken == current.token {
                closedDocumentReuseCount += 1
                pendingClosedReuseToken = nil
            }
            runtimeTrace.record(.locatorReady)
            // DOM readiness never cancels the original business/presentation deadline,
            // even when snapshot creation returned nil. Only the current owner can acknowledge.
            readyToken = current.token
            readinessPhase = .awaitingPresentation
            applyReadingGesturePolicy()
            renderedChapterPaths.insert(current.token.path)
            refreshChapterWindow()
        }
        if payload.kind == .error {
            #if DEBUG
            debugLastLocatorKind = "error"
            debugLastJSReason = Self.debugMapJSReason(payload.reason)
            #endif
            cancelAutoPage()
            readinessTask?.cancel()
            readinessTask = nil
            readyToken = nil
            pendingPresentationToken = nil
            coverUnconfirmedContent()
            transitionSnapshot?.removeFromSuperview()
            transitionSnapshot = nil
        }
        if payload.kind == .ready || payload.kind == .scroll {
            updateAccessibilityCanvas(with: payload, preferences: current.preferences)
        }
        onLocatorEvent?(payload)
        #if DEBUG
        if payload.kind == .scroll { debugLastLocatorKind = "scroll_same" }
        #endif
    }

    /// Read once on demand. Never samples/changes the locator or drives navigation.
    func performanceSummary() async -> String {
        let native = runtimeTrace.summary + "\n同书关闭页面复用次数：\(closedDocumentReuseCount)；全文档加载次数：\(documentLoadCount)"
            + "\n" + (fontResourceFailureSummary ?? "font-resource: no-failure-recorded")
        guard let expected = activeRequest?.token, let webView else { return native }
        let script = "window.__yjEpub && JSON.stringify(window.__yjEpub.diagnostics());"
        let browser: String = await withCheckedContinuation { continuation in
            webView.__evaluateJavaScript(script, inFrame: nil, in: EPUBLocationScript.world) { [weak self] value, error in
                guard let self, self.activeRequest?.token == expected else {
                    continuation.resume(returning: "会话已变化，未采用旧快照。")
                    return
                }
                guard error == nil, let value = value as? String, value.utf8.count <= 32768 else {
                    continuation.resume(returning: "JS诊断快照未取得。")
                    return
                }
                continuation.resume(returning: value)
            }
        }
        guard !Task.isCancelled, activeRequest?.token == expected else { return "会话已变化，未采用旧快照。" }
        return native + "\nJS事件：脚本安装起计时；与原生时钟起点不同，非帧率/首绘\n" + browser
    }

    func sampleVisibleNow() async -> EPUBLocatorPayload? {
        guard let initial = activeRequest, webView != nil else { return nil }
        let initialLoadCount = documentLoadCount
        // A real scroll sample can promote a visible chapter while this IPC is in flight.
        // Discard that old callback, then sample anew under the promoted token; never
        // relabel stale data or retry across a new session/document/explicit navigation.
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(500))
        repeat {
            guard !Task.isCancelled, let current = activeRequest,
                  current.token.sessionID == initial.token.sessionID,
                  documentLoadCount == initialLoadCount,
                  current.publication.package == initial.publication.package,
                  current.publication.resourceRoot == initial.publication.resourceRoot,
                  current.token == initial.token || (current.preserveViewport && !current.reloadDocument) else { return nil }
            if let payload = await sampleVisibleOnce(for: current) { return payload }
            guard ContinuousClock.now < deadline else { return nil }
            do { try await Task.sleep(for: .milliseconds(10)) } catch { return nil }
        } while true
    }

    private enum SpeechStartProbe: Sendable {
        case payload(EPUBLocatorPayload)
        case transient
        case unavailable
    }

    func sampleSpeechStart(for token: EPUBNavigationToken) async -> EPUBLocatorPayload? {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(1500))
        repeat {
            guard !Task.isCancelled else {
                #if DEBUG
                debugSpeechSampleOutcome = "cancelled"
                #endif
                return nil
            }
            guard readyToken == token, let request = activeRequest, request.token == token, webView != nil else {
                #if DEBUG
                debugSpeechSampleOutcome = "not_ready_token"
                #endif
                return nil
            }
            switch await probeSpeechStartOnce(for: request) {
            case .payload(let payload):
                return payload
            case .unavailable:
                return nil
            case .transient:
                guard ContinuousClock.now < deadline else {
                    #if DEBUG
                    debugSpeechSampleOutcome = "transient_timeout"
                    #endif
                    return nil
                }
                do { try await Task.sleep(for: .milliseconds(10)) } catch {
                    #if DEBUG
                    debugSpeechSampleOutcome = "cancelled"
                    #endif
                    return nil
                }
            }
        } while true
    }

    private func probeSpeechStartOnce(for current: EPUBNavigationRequest) async -> SpeechStartProbe {
        await withCheckedContinuation { continuation in
            webView.__evaluateJavaScript(
                "window.__yjEpub && window.__yjEpub.sampleSpeechStart ? window.__yjEpub.sampleSpeechStart() : null;",
                inFrame: nil,
                in: EPUBLocationScript.world
            ) { [weak self] raw, error in
                guard let self else {
                    continuation.resume(returning: .unavailable)
                    return
                }
                guard error == nil, let raw else {
                    #if DEBUG
                    self.debugSpeechSampleOutcome = "js_error"
                    #endif
                    continuation.resume(returning: .unavailable)
                    return
                }
                guard self.activeRequest?.token == current.token,
                      self.readyToken == current.token else {
                    #if DEBUG
                    self.debugSpeechSampleOutcome = "not_ready_token"
                    #endif
                    continuation.resume(returning: .unavailable)
                    return
                }
                if let dict = raw as? [String: Any], dict["transient"] as? Bool == true {
                    continuation.resume(returning: .transient)
                    return
                }
                if raw is NSNull {
                    #if DEBUG
                    self.debugSpeechSampleOutcome = "null_no_visible"
                    #endif
                    continuation.resume(returning: .unavailable)
                    return
                }
                guard let payload = EPUBLocationScript.parseMessage(raw) else {
                    #if DEBUG
                    self.debugSpeechSampleOutcome = "parse_failed"
                    #endif
                    continuation.resume(returning: .unavailable)
                    return
                }
                guard payload.sessionID == current.token.sessionID,
                      payload.epoch == current.token.epoch else {
                    #if DEBUG
                    self.debugSpeechSampleOutcome = "token_mismatch"
                    #endif
                    continuation.resume(returning: .unavailable)
                    return
                }
                guard self.renderedChapterPaths.contains(payload.path) else {
                    #if DEBUG
                    self.debugSpeechSampleOutcome = "unrendered_path"
                    #endif
                    continuation.resume(returning: .unavailable)
                    return
                }
                #if DEBUG
                self.debugSpeechSampleOutcome = "ok"
                #endif
                continuation.resume(returning: .payload(payload))
            }
        }
    }

    enum SpeechFollowInspection: Equatable, Sendable {
        case visible
        case reveal(CGPoint)
        case missing
        case busy
        case unavailable
    }

    private enum SpeechFollowProbe: Sendable {
        case visible
        case reveal(CGPoint)
        case missing
        case busy
        case transient
        case unavailable
    }

    func inspectSpeechPosition(
        _ position: EPUBReadingPosition,
        for token: EPUBNavigationToken,
        stillCurrent: @escaping @MainActor () -> Bool
    ) async -> SpeechFollowInspection {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(1500))
        repeat {
            guard !Task.isCancelled, stillCurrent() else { return .unavailable }
            guard readyToken == token, let request = activeRequest, request.token == token,
                  readinessPhase == .ready, let scroll = webView?.scrollView else {
                return .unavailable
            }
            guard !scroll.isTracking, !scroll.isDecelerating, !nativeScrollActive,
                  pageAnimationToken == nil, autoPage == .idle else {
                return .busy
            }
            guard renderedChapterPaths.contains(position.path) else {
                return .missing
            }
            switch await probeSpeechPositionOnce(position, for: request) {
            case .visible:
                return .visible
            case .reveal(let point):
                return .reveal(point)
            case .missing:
                return .missing
            case .busy:
                return .busy
            case .unavailable:
                return .unavailable
            case .transient:
                guard ContinuousClock.now < deadline else { return .unavailable }
                do { try await Task.sleep(for: .milliseconds(10)) } catch { return .unavailable }
            }
        } while true
    }

    private func probeSpeechPositionOnce(
        _ position: EPUBReadingPosition,
        for current: EPUBNavigationRequest
    ) async -> SpeechFollowProbe {
        guard let script = EPUBLocationScript.inspectSpeechPositionScript(
            path: position.path,
            node: position.node,
            offset: position.utf16Offset
        ) else {
            return .unavailable
        }
        return await withCheckedContinuation { continuation in
            webView.__evaluateJavaScript(
                script,
                inFrame: nil,
                in: EPUBLocationScript.world
            ) { [weak self] raw, error in
                guard let self, error == nil, let dict = raw as? [String: Any],
                      self.activeRequest?.token == current.token,
                      self.readyToken == current.token,
                      self.readinessPhase == .ready else {
                    continuation.resume(returning: .unavailable)
                    return
                }
                switch dict["status"] as? String {
                case "transient":
                    continuation.resume(returning: .transient)
                case "busy":
                    continuation.resume(returning: .busy)
                case "missing":
                    continuation.resume(returning: .missing)
                case "visible":
                    guard dict["sessionID"] as? String == current.token.sessionID,
                          let epoch = dict["epoch"] as? String,
                          UUID(uuidString: epoch) == current.token.epoch else {
                        continuation.resume(returning: .unavailable)
                        return
                    }
                    continuation.resume(returning: .visible)
                case "reveal":
                    guard dict["sessionID"] as? String == current.token.sessionID,
                          let epoch = dict["epoch"] as? String,
                          UUID(uuidString: epoch) == current.token.epoch,
                          let x = (dict["x"] as? NSNumber)?.doubleValue,
                          let y = (dict["y"] as? NSNumber)?.doubleValue,
                          x.isFinite, y.isFinite, x >= 0, y >= 0 else {
                        continuation.resume(returning: .unavailable)
                        return
                    }
                    continuation.resume(returning: .reveal(CGPoint(x: x, y: y)))
                default:
                    continuation.resume(returning: .unavailable)
                }
            }
        }
    }

    @discardableResult
    func applySpeechReveal(to point: CGPoint, for token: EPUBNavigationToken) -> Bool {
        guard let request = activeRequest, request.token == token, readyToken == token,
              readinessPhase == .ready, pageAnimationToken == nil, autoPage == .idle,
              let scroll = webView?.scrollView,
              !scroll.isTracking, !scroll.isDecelerating, !nativeScrollActive,
              point.x.isFinite, point.y.isFinite else {
            return false
        }
        let target: CGPoint
        switch request.readingMode {
        case .scroll:
            guard pageGeometry.valid else { return false }
            let y = min(max(point.y, pageGeometry.minimum), pageGeometry.maximum)
            target = CGPoint(x: scroll.contentOffset.x, y: y)
        case .paged:
            guard scroll.bounds.width > 0 else { return false }
            let maxX = max(0, scroll.contentSize.width - scroll.bounds.width)
            let x = min(max(point.x, 0), maxX)
            target = CGPoint(x: x, y: 0)
        }
        guard abs(target.x - scroll.contentOffset.x) > 0.5 || abs(target.y - scroll.contentOffset.y) > 0.5 else {
            return false
        }
        frozenAutoX = nil
        scroll.setContentOffset(target, animated: false)
        reportVisiblePosition(for: token)
        return true
    }

    private func sampleVisibleOnce(for current: EPUBNavigationRequest) async -> EPUBLocatorPayload? {
        await withCheckedContinuation { continuation in
            webView.__evaluateJavaScript(
                "window.__yjEpub && window.__yjEpub.sampleNow ? window.__yjEpub.sampleNow() : null;",
                inFrame: nil,
                in: EPUBLocationScript.world
            ) { [weak self] raw, error in
                guard error == nil, let raw,
                      let self, let payload = EPUBLocationScript.parseMessage(raw),
                      self.activeRequest?.token == current.token,
                      payload.sessionID == current.token.sessionID,
                      payload.epoch == current.token.epoch,
                      self.renderedChapterPaths.contains(payload.path) else {
                    continuation.resume(returning: nil)
                    return
                }
                self.updateAccessibilityCanvas(with: payload, preferences: current.preferences)
                continuation.resume(returning: payload)
            }
        }
    }

    #if DEBUG
    func evaluatePageJavaScriptForTesting(_ script: String) async throws -> Any? {
        try await evaluateJSONForTesting(script, world: .page)
    }

    func evaluateLocatorJavaScriptForTesting(_ script: String) async throws -> Any? {
        try await evaluateJSONForTesting(script, world: EPUBLocationScript.world)
    }

    private func evaluateJSONForTesting(_ script: String, world: WKContentWorld) async throws -> Any? {
        setupWebViewIfNeeded()
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            webView.__evaluateJavaScript(script, inFrame: nil, in: world) { value, error in
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                do {
                    continuation.resume(returning: try JSONSerialization.data(withJSONObject: value ?? NSNull(), options: [.fragmentsAllowed]))
                } catch { continuation.resume(throwing: error) }
            }
        }
        return try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }
    #endif

    private func updateAccessibilityCanvas(with payload: EPUBLocatorPayload, preferences: ReaderPreferences) {
        let text = payload.visibleText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            clearAccessibilityCanvas()
            return
        }
        canvasAccessibilityView.isAccessibilityElement = true
        canvasAccessibilityView.accessibilityLabel = text
        // Locator diagnostics are an explicit UI-test protocol, not spoken content.
        #if DEBUG
        let diagnosticsRequested = EPUBUITestFixture.isRequested
        #else
        let diagnosticsRequested = false
        #endif
        guard diagnosticsRequested else {
            canvasAccessibilityView.accessibilityValue = nil
            return
        }
        let validated = preferences.validated
        let node = payload.kind == .ready ? payload.restoredNode : payload.node
        let offset = payload.kind == .ready ? payload.restoredOffset : payload.utf16Offset
        canvasAccessibilityView.accessibilityValue =
            "path=\(payload.path)|node=\(node)|offset=\(offset)|scrollY=\(Int(payload.scrollY.rounded()))|" +
            "font=\(Int(validated.fontSize.rounded()))|spacing=\(Int(validated.lineSpacing.rounded()))|" +
            "theme=\(validated.theme.rawValue)|scrollX=\(Int(payload.scrollX.rounded()))|" +
            "mode=\(activeRequest?.readingMode.rawValue ?? "scroll")|zoom=\(webView.scrollView.zoomScale)|" +
            "layout=\(activeRequest?.layoutMode.rawValue ?? "original")|" +
            "window=\(renderedChapterPaths.count)|loads=\(documentLoadCount)"
    }

    private func clearAccessibilityCanvas() {
        canvasAccessibilityView.isAccessibilityElement = false
        canvasAccessibilityView.accessibilityLabel = nil
        canvasAccessibilityView.accessibilityValue = nil
    }

    // MARK: - WKNavigationDelegate & WKUIDelegate

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
    ) {
        preferences.allowsContentJavaScript = false
        guard let url = navigationAction.request.url else {
            deniedNavigations.append("<nil>")
            decisionHandler(.cancel, preferences)
            return
        }
        guard navigationAction.targetFrame?.isMainFrame == true,
              navigationAction.navigationType != .formSubmitted,
              navigationAction.navigationType != .formResubmitted,
              (navigationAction.request.httpMethod?.uppercased() ?? "GET") == "GET",
              let current = activeRequest,
              url.scheme?.lowercased() == EPUBResourceHandler.scheme,
              url.user == nil,
              url.password == nil,
              url.port == nil,
              url.query == nil,
              url.host?.lowercased() == EPUBResourceCapability.host(for: current.token) else {
            deniedNavigations.append(url.absoluteString)
            decisionHandler(.cancel, preferences)
            return
        }
        let rawPath = String(url.path.drop(while: { $0 == "/" }))
        guard let canonical = try? EPUBResourcePath.canonical(rawPath),
              canonical == rawPath else {
            deniedNavigations.append(url.absoluteString)
            decisionHandler(.cancel, preferences)
            return
        }
        if navigationAction.navigationType == .linkActivated {
            if current.publication.package.spine.contains(canonical) {
                onInternalLink?(canonical, url.fragment)
            } else {
                deniedNavigations.append(url.absoluteString)
            }
            decisionHandler(.cancel, preferences)
            return
        }
        guard canonical == current.token.path else {
            deniedNavigations.append(url.absoluteString)
            decisionHandler(.cancel, preferences)
            return
        }
        decisionHandler(.allow, preferences)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
    ) {
        guard navigationResponse.isForMainFrame,
              navigationResponse.canShowMIMEType,
              navigationResponse.response.url?.scheme?.lowercased() == EPUBResourceHandler.scheme,
              navigationResponse.response.mimeType?.lowercased() == "application/xhtml+xml" else {
            if let badURL = navigationResponse.response.url?.absoluteString {
                deniedNavigations.append(badURL)
            }
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let navigation, let loadingNavigation, navigation === loadingNavigation else { return }
        guard let current = activeRequest, webView.url == EPUBResourceCapability.url(for: current.token) else {
            #if DEBUG
            debugNavigationOutcome = "did_finish_mismatch"
            #endif
            return
        }
        #if DEBUG
        debugNavigationOutcome = "did_finish"
        #endif
        runtimeTrace.record(.documentFinished)
        loadedDocumentPath = current.token.path
        loadedDocumentToken = current.token
        renderedChapterPaths = [current.token.path]
        webView.scrollView.pinchGestureRecognizer?.isEnabled = false
        applyReadingGesturePolicy()
        configureLoadedDOM(for: current, installBootstrap: true)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard let navigation, let loadingNavigation, navigation === loadingNavigation else { return }
        #if DEBUG
        debugNavigationOutcome = "did_fail"
        #endif
        handleWebKitNavigationFailure(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard let navigation, let loadingNavigation, navigation === loadingNavigation else { return }
        #if DEBUG
        debugNavigationOutcome = "did_fail_prov"
        #endif
        handleWebKitNavigationFailure(error)
    }

    private func handleWebKitNavigationFailure(_ error: Error) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            #if DEBUG
            debugNavigationOutcome = "cancelled"
            #endif
            return
        }
        guard let current = activeRequest else { return }
        cancelAutoPage()
        readinessTask?.cancel()
        readinessTask = nil
        loadedDocumentPath = nil
        loadedDocumentToken = nil
        if windowInFlight { runtimeTrace.record(.windowCancelled) }
        windowTask?.cancel()
        windowTask = nil
        windowInFlight = false
        renderedChapterPaths.removeAll()
        pendingViewportRestoreToken = nil
        readyToken = nil
        pendingPresentationToken = nil
        coverUnconfirmedContent()
        transitionSnapshot?.removeFromSuperview()
        transitionSnapshot = nil
        onLoadFailure?(error, current.token)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        parkDiagnostics.record(.processTerminated)
        parkingID = nil
        pendingParkReply?.finish(nil); pendingParkReply = nil
        parkedLease = nil
        parkedDocument = nil
        handleWebKitNavigationFailure(EPUBError.corruptResource)
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url?.absoluteString {
            deniedNavigations.append(url)
        }
        return nil
    }

    // MARK: - UIScrollViewDelegate & Tap Gesture

    private var pageGeometry: EPUBPageGeometry {
        let scroll = webView.scrollView
        return EPUBPageGeometry(
            offset: scroll.contentOffset.y, contentHeight: scroll.contentSize.height,
            viewportHeight: scroll.bounds.height,
            topInset: scroll.adjustedContentInset.top, bottomInset: scroll.adjustedContentInset.bottom
        )
    }

    /// Invalidate a pending edge/centre hit-test before the first scheduled step.
    func beginAutoRead(for token: EPUBNavigationToken) -> Bool {
        guard interactionEnabled, activeRequest?.token == token, readyToken == token,
              readinessPhase == .ready, windowFailedToken != token, pageAnimationToken == nil, autoPage == .idle,
              let scroll = webView?.scrollView, !scroll.isTracking, !scroll.isDecelerating else { return false }
        interactionGeneration = UUID()
        pagePanToken = nil
        return true
    }

    /// The timer polls a single outstanding turn. A poll consuming its landing
    /// receipt starts the next full interval; it never moves a second page.
    func autoReadStep(for token: EPUBNavigationToken, distance: CGFloat) -> AutoReadStep {
        guard let request = activeRequest, request.token == token, windowFailedToken != token,
              let scroll = webView?.scrollView else { return .stop }
        guard readyToken == token, readinessPhase == .ready, interactionEnabled,
              !windowInFlight, pageAnimationToken == nil, pageGeometry.valid,
              scroll.bounds.width > 0, scroll.contentSize.height > 0 else { return .waiting }
        guard !scroll.isTracking, !scroll.isDecelerating else { return .stop }

        let hasBookEnd = request.publication.package.spine.last.map(renderedChapterPaths.contains) == true
        switch request.readingMode {
        case .scroll:
            guard distance.isFinite, distance > 0 else { return .waiting }
            let maximum = pageGeometry.maximum
            let next = min(maximum, scroll.contentOffset.y + distance)
            if next > scroll.contentOffset.y {
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: next), animated: false)
                return hasBookEnd && next == maximum ? .stop : .advanced
            }
        case .paged:
            guard scroll.contentSize.width > 0 else { return .waiting }
            let width = scroll.bounds.width, x = scroll.contentOffset.x
            // A pause can leave two columns visible. Resume at the very next
            // column boundary (not nearest + 1), clamping a partial final column.
            let next = min(((max(0, x) + 0.5) / width).rounded(.down) * width + width,
                           max(0, scroll.contentSize.width - width))
            let canAdvance = next - x > 0.5
            switch autoPage {
            case .sliding, .awaitingLocator: return .waiting
            case .landed:
                autoPage = .idle
                return hasBookEnd && !canAdvance ? .stop : .advanced
            case .idle: break
            }
            if canAdvance {
                let animate = !UIAccessibility.isReduceMotionEnabled
                autoPage = animate ? .sliding(next) : .awaitingLocator(next)
                frozenAutoX = next
                scroll.setContentOffset(CGPoint(x: next, y: 0), animated: animate)
                if !animate { reportVisiblePosition(for: token) }
                return .waiting
            }
        }
        guard !hasBookEnd else { return .stop }
        // The end of this DOM need not be the end of the book. Tiny chapters
        // may all fit on screen without moving the leading locator into a new
        // chapter. Ask the existing bounded window transaction for more room.
        let package = request.publication.package
        let desired = EPUBChapterWindow.paths(in: package, around: token.path, count: windowChapterCount)
        if Set(desired).isSubset(of: renderedChapterPaths) {
            windowChapterCount = min(EPUBChapterWindow.maximumChapters, windowChapterCount + EPUBChapterWindow.defaultChapters)
        }
        refreshChapterWindow()
        return .waiting
    }

    /// Revoke first: stopping UIKit can itself deliver a scroll callback. Do not
    /// snap to either page; the locator must sample the text actually left visible.
    func cancelAutoPage() {
        let phase = autoPage
        autoPage = .idle
        guard phase != .idle, let scroll = webView?.scrollView else { return }
        if case .sliding = phase {
            let visible = scroll.layer.presentation()?.bounds.origin ?? scroll.contentOffset
            frozenAutoX = visible.x
            scroll.setContentOffset(visible, animated: false)
        }
        if let token = readyToken { reportVisiblePosition(for: token) }
    }

    @discardableResult
    func turnPage(_ direction: EPUBPageDirection, animated: Bool = true) -> Bool {
        guard interactionEnabled, let token = activeRequest?.token, readyToken == token,
              pageAnimationToken == nil, autoPage == .idle, webView != nil, pageGeometry.valid else { return false }
        frozenAutoX = nil
        let scroll = webView.scrollView
        let horizontal = activeRequest?.readingMode == .paged
        let destination = horizontal
            ? EPUBPageGeometry.horizontalDestination(direction, offset: scroll.contentOffset.x,
                contentWidth: scroll.contentSize.width, viewportWidth: scroll.bounds.width)
            : pageGeometry.destination(direction)
        if let destination {
            dragOrigin = nil
            scrollDirection = nil
            onToolsInteraction?(.scrollingBegan)
            let animate = animated && !UIAccessibility.isReduceMotionEnabled
            pageAnimationToken = animate ? token : nil
            let point = horizontal ? CGPoint(x: destination, y: 0) : CGPoint(x: 0, y: destination)
            scroll.setContentOffset(point, animated: animate)
            if !animate { reportVisiblePosition(for: token) }
            return true
        }
        // A window edge is not a chapter-navigation gesture. Never replace the document here.
        windowFailedToken = nil
        refreshChapterWindow()
        return false
    }

    private func reportVisiblePosition(for token: EPUBNavigationToken) {
        Task { @MainActor [weak self] in
            guard let self, self.activeRequest?.token == token, self.readyToken == token,
                  let payload = await self.sampleVisibleNow(),
                  self.activeRequest?.token == token, self.readyToken == token else { return }
            self.receiveLocatorPayload(payload)
        }
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        if case .sliding(let x) = autoPage {
            guard let token = readyToken, activeRequest?.token == token,
                  scrollView === webView.scrollView, abs(scrollView.contentOffset.x - x) < 1 else { return }
            autoPage = .awaitingLocator(x)
            reportVisiblePosition(for: token)
            return
        }
        guard let token = pageAnimationToken else { return }
        pageAnimationToken = nil
        reportVisiblePosition(for: token)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === pagePan, let pan = pagePan else { return true }
        let velocity = pan.velocity(in: view)
        return activeRequest?.readingMode == .paged && interactionEnabled && readyToken != nil && readyToken == activeRequest?.token &&
            pageAnimationToken == nil && !UIAccessibility.isVoiceOverRunning &&
            abs(velocity.x) > abs(velocity.y) * 1.5
    }

    @objc private func handlePagePan(_ recognizer: UIPanGestureRecognizer) {
        if recognizer.state == .began {
            pagePanToken = readyToken
            return
        }
        guard recognizer.state == .ended || recognizer.state == .cancelled || recognizer.state == .failed else { return }
        let token = pagePanToken
        pagePanToken = nil
        guard recognizer.state == .ended, let token, token == readyToken, token == activeRequest?.token else { return }
        let delta = recognizer.translation(in: view)
        guard abs(delta.x) >= 48, abs(delta.x) > abs(delta.y) * 1.5 else { return }
        _ = turnPage(delta.x < 0 ? .next : .previous)
    }

    private func turnPageAtEdge(_ direction: EPUBPageDirection, point: CGPoint) {
        guard interactionEnabled, let token = readyToken, token == activeRequest?.token else { return }
        let interaction = interactionGeneration
        // Preserve actual publication links and text selection rather than consuming their taps.
        let script = """
        (function() {
            var selection = window.getSelection();
            var element = document.elementFromPoint(\(point.x), \(point.y));
            return Boolean(element && !element.closest('a, button, input, textarea, select') &&
                (!selection || selection.isCollapsed));
        })();
        """
        webView.__evaluateJavaScript(script, inFrame: nil, in: EPUBLocationScript.world) { [weak self] value, error in
            guard error == nil, value as? Bool == true, let self,
                  self.interactionGeneration == interaction,
                  self.activeRequest?.token == token, self.readyToken == token else { return }
            _ = self.turnPage(direction)
        }
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        setNativeScrollActive(true)
        interactionGeneration = UUID() // Revoke an asynchronous tap hit-test before dragging.
        pageAnimationToken = nil
        scrollDirection = nil
        if interactionEnabled, activeRequest?.readingMode == .scroll,
           let token = readyToken, token == activeRequest?.token {
            dragOrigin = (token, scrollView.contentOffset.y)
        } else {
            dragOrigin = nil
        }
        onToolsInteraction?(.scrollingBegan)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard let origin = dragOrigin, interactionEnabled,
              activeRequest?.readingMode == .scroll,
              origin.token == readyToken, origin.token == activeRequest?.token else { return }
        let delta = scrollView.contentOffset.y - origin.offset
        if abs(delta) > 0.5 {
            scrollDirection = delta > 0 ? .next : .previous
            dragOrigin = (origin.token, scrollView.contentOffset.y)
        }
        // Native scrolling stays in one DOM across chapter boundaries.
    }

    private func setNativeScrollActive(_ active: Bool) {
        if nativeScrollActive != active { runtimeTrace.record(active ? .dragging : .settled) }
        nativeScrollActive = active
        if !active { windowDeferredToken = nil }
        guard let webView else { return }
        let script = "window.__yjEpub && window.__yjEpub.setScrollActive(\(active));"
        webView.__evaluateJavaScript(script, inFrame: nil, in: EPUBLocationScript.world, completionHandler: nil)
    }

    private func continueUserScroll() {
        // Refresh only when the gesture settles; never hand the drag to a new document.
        setNativeScrollActive(false)
        refreshChapterWindow()
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        // Finger-up is not idle while UIScrollView is still decelerating.
        if !decelerate {
            continueUserScroll()
            dragOrigin = nil
            scrollDirection = nil
            if let token = readyToken { reportVisiblePosition(for: token) }
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        continueUserScroll()
        dragOrigin = nil
        scrollDirection = nil
        if let token = readyToken { reportVisiblePosition(for: token) }
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        gestureRecognizer !== pagePan && otherGestureRecognizer !== pagePan
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        beganTapDuringDeceleration = webView?.scrollView.isDecelerating ?? false
        return true
    }

    @objc private func handleViewportTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, let webView else { return }
        let began = beganTapDuringDeceleration
        beganTapDuringDeceleration = false
        handleViewportTap(at: recognizer.location(in: webView), beganDuringDeceleration: began)
    }

    /// Viewport coordinates, not text bounds: short chapters and bottom whitespace
    /// have the same tool gesture as body text. UI controls sit above this view.
    func handleViewportTap(at location: CGPoint, beganDuringDeceleration: Bool = false) {
        guard let webView, interactionEnabled, let token = readyToken,
              token == activeRequest?.token, webView.bounds.contains(location) else { return }
        let scroll = webView.scrollView
        if activeRequest?.readingMode == .paged,
           let direction = EPUBPageGeometry.edgeDirection(at: location, size: view.bounds.size) {
            let canTurn = !beganDuringDeceleration && !scroll.isDragging && !scroll.isDecelerating &&
                !UIAccessibility.isVoiceOverRunning
            if canTurn { turnPageAtEdge(direction, point: location) }
            return
        }
        let scrollView = webView.scrollView
        let decision = ReadingToolsGesturePolicy.tap(
            beganDuringDeceleration: beganDuringDeceleration,
            dragging: scrollView.isDragging,
            decelerating: scrollView.isDecelerating,
            voiceOver: UIAccessibility.isVoiceOverRunning
        )
        if decision == .stopMomentum {
            runtimeTrace.record(.momentumStopped)
            scrollView.setContentOffset(scrollView.contentOffset, animated: false)
            continueUserScroll() // Programmatic momentum stop may not deliver didEndDecelerating.
            return
        }
        guard decision == .toggle, let expected = toolIntent?() else { return }
        let interaction = interactionGeneration
        let script = """
        (function() {
            var selection = window.getSelection();
            var element = document.elementFromPoint(\(location.x), \(location.y));
            return (!element || !element.closest('a, button, input, textarea, select, summary')) &&
                (!selection || selection.isCollapsed);
        })();
        """
        webView.__evaluateJavaScript(script, inFrame: nil, in: EPUBLocationScript.world) { [weak self] value, error in
            guard let self, error == nil, value as? Bool == true,
                  self.interactionEnabled, self.interactionGeneration == interaction,
                  self.activeRequest?.token == token, self.readyToken == token,
                  !self.webView.scrollView.isDragging, !self.webView.scrollView.isDecelerating,
                  self.toolIntent?() == expected else { return }
            self.onToolsInteraction?(.tap(expected, .toggle))
        }
    }
}

/// SwiftUI bridge for EPUBWebViewController.
@MainActor
struct EPUBWebView: UIViewControllerRepresentable {
    @MainActor
    final class Coordinator {
        let handle: EPUBWebViewHandle
        init(handle: EPUBWebViewHandle) {
            self.handle = handle
        }
    }

    let request: EPUBNavigationRequest?
    let preferences: ReaderPreferences
    let handle: EPUBWebViewHandle
    let routeID: UUID
    let onSceneInteraction: @MainActor (EPUBSceneEvent) -> Void
    let onLocatorEvent: @MainActor (EPUBLocatorPayload) -> Void
    let onLoadFailure: @MainActor (Error, EPUBNavigationToken) -> Void
    let onInternalLink: @MainActor (String, String?) -> Void
    let onChapterBoundary: @MainActor (EPUBPageDirection, EPUBNavigationToken) -> Bool
    let onPreloadFailure: @MainActor () -> Void
    let interactionEnabled: Bool
    let toolIntent: @MainActor () -> UUID
    let onToolsInteraction: @MainActor (ReadingToolsInteraction) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(handle: handle)
    }

    func makeUIViewController(context: Context) -> EPUBWebViewController {
        let controller = handle.makeController()
        controller.onLocatorEvent = onLocatorEvent
        controller.onLoadFailure = onLoadFailure
        controller.onInternalLink = onInternalLink
        controller.onChapterBoundary = onChapterBoundary
        controller.onPreloadFailure = onPreloadFailure
        controller.interactionEnabled = interactionEnabled
        controller.toolIntent = toolIntent
        controller.onToolsInteraction = onToolsInteraction
        controller.applyTheme(preferences.theme)
        handle.configureSceneAuthority(controller, routeID: routeID, onChange: onSceneInteraction)
        return controller
    }

    func updateUIViewController(_ controller: EPUBWebViewController, context: Context) {
        guard handle.controller === controller else { return }
        handle.configureSceneAuthority(controller, routeID: routeID, onChange: onSceneInteraction)
        controller.onLocatorEvent = onLocatorEvent
        controller.onLoadFailure = onLoadFailure
        controller.onInternalLink = onInternalLink
        controller.onChapterBoundary = onChapterBoundary
        controller.onPreloadFailure = onPreloadFailure
        controller.interactionEnabled = interactionEnabled
        controller.toolIntent = toolIntent
        controller.onToolsInteraction = onToolsInteraction
        controller.applyTheme(preferences.theme)
        if let request {
            controller.apply(request)
        }
    }

    static func dismantleUIViewController(_ controller: EPUBWebViewController, coordinator: Coordinator) {
        coordinator.handle.detach(controller)
    }
}
