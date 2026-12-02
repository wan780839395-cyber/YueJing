import QuartzCore
import ReaderDomain
import SwiftUI

enum LibraryFolioCoordinateSpace {
    static let name = "dev.yuejing.folio.space"
}

enum LibraryCoverAnchorRole: String, Equatable, Sendable {
    case hero
    case grid
    case list
}

struct LibraryCoverAnchorSnapshot: Equatable, Sendable {
    let bookID: String
    let versionID: String
    let role: LibraryCoverAnchorRole
    let frame: CGRect

    var bookKey: String { bookID + ":" + versionID }
}

struct LibraryCoverAnchorsPreferenceKey: PreferenceKey {
    static let defaultValue: [String: LibraryCoverAnchorSnapshot] = [:]

    static func reduce(
        value: inout [String: LibraryCoverAnchorSnapshot],
        nextValue: () -> [String: LibraryCoverAnchorSnapshot]
    ) {
        let incoming = nextValue()
        for (k, v) in incoming {
            value[k] = v
        }
    }
}

extension View {
    /// Reports the stationary resting frame of a shelf book cover in the root folio coordinate space,
    /// and hides the stationary cover while its 3D folio counterpart is actively mid-flight.
    func libraryFolioSourceCover(
        book: LibraryBook,
        role: LibraryCoverAnchorRole,
        ghostedBookKey: String?
    ) -> some View {
        let key = book.id + ":" + book.versionID
        return self
            .opacity(ghostedBookKey == key ? 0 : 1)
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: LibraryCoverAnchorsPreferenceKey.self,
                        value: [
                            book.id: LibraryCoverAnchorSnapshot(
                                bookID: book.id,
                                versionID: book.versionID,
                                role: role,
                                frame: proxy.frame(in: .named(LibraryFolioCoordinateSpace.name))
                            )
                        ]
                    )
                }
            }
    }
}

/// Coordinates non-blocking open/return folio transitions on MainActor without delaying route creation,
/// touching reader internals, or leaving stale overlays behind modals.
@MainActor
final class LibraryFolioTransitionController: ObservableObject {
    struct SpringFlight: Equatable {
        let sessionID: UUID
        let book: LibraryBook
        var anchor: LibraryCoverAnchorSnapshot
        let p0: Double
        let v0: Double
        let startTime: TimeInterval
        let target: Double
    }

    struct FadeFlight: Equatable {
        let sessionID: UUID
        let isOpening: Bool
        let startTime: TimeInterval
        let duration: TimeInterval
    }

    enum Phase: Equatable {
        case idle
        case spring(SpringFlight)
        case fade(FadeFlight)
    }

    private struct OpenedContext {
        let book: LibraryBook
        let role: LibraryCoverAnchorRole?
        let wasUnfilteredNonLead: Bool
    }

    @Published private(set) var phase: Phase = .idle
    private(set) var liveAnchors: [String: LibraryCoverAnchorSnapshot] = [:]
    var viewportSize: CGSize = .zero
    var safeAreaTop: CGFloat = 0
    var safeAreaBottom: CGFloat = 0
    private var lastOpenedContext: OpenedContext?
    private var settleTask: Task<Void, Never>?

    var isActive: Bool {
        if case .idle = phase { return false }
        return true
    }

    var ghostedCoverKey: String? {
        guard case .spring(let flight) = phase else { return nil }
        return flight.book.id + ":" + flight.book.versionID
    }

    /// Renders the live shelf layer above the newly mounted reader only during an active opening handoff,
    /// preserving frame-0 shelf visibility without mutating reader view identity or hiding WKWebView,
    /// then returns the shelf behind the reader once settled.
    func rendersManagementAboveReader(
        isReaderMounted: Bool,
        hasCompetingSystemModal: Bool = false
    ) -> Bool {
        guard isReaderMounted, !hasCompetingSystemModal else { return false }
        switch phase {
        case .spring(let flight) where flight.target == 1.0:
            return true
        case .fade(let fade) where fade.isOpening:
            return true
        default:
            return false
        }
    }

    func isAnimatingManagementLayer(
        isReaderMounted: Bool,
        hasCompetingSystemModal: Bool = false
    ) -> Bool {
        rendersManagementAboveReader(
            isReaderMounted: isReaderMounted,
            hasCompetingSystemModal: hasCompetingSystemModal
        )
    }

    func shouldSuspendManagementBackdrop(
        isReaderMounted: Bool,
        hasCompetingSystemModal: Bool = false
    ) -> Bool {
        guard isReaderMounted else { return false }
        return !rendersManagementAboveReader(
            isReaderMounted: isReaderMounted,
            hasCompetingSystemModal: hasCompetingSystemModal
        )
    }

    /// Keeps the real shelf visible on frame 0 as the folio opens, smoothly dissolves the outer shelf rim once
    /// the expanding folio covers the viewport, and rests at zero opacity while reading so shelf rendering is idle.
    func managementLayerOpacity(
        at now: TimeInterval = CACurrentMediaTime(),
        isReaderMounted: Bool,
        hasCompetingSystemModal: Bool = false
    ) -> Double {
        guard isReaderMounted else { return 1.0 }
        guard !hasCompetingSystemModal else { return 0.0 }
        switch phase {
        case .spring(let flight) where flight.target == 1.0:
            let p: Double = Self.clamp(Self.evaluateSpring(flight, at: now).p, min: 0.0, max: 1.0)
            return 1.0 - Self.smootherstep(edge0: 0.70, edge1: 0.85, x: p)
        case .fade(let fade) where fade.isOpening:
            let t: Double = Self.clamp((now - fade.startTime) / max(0.01, fade.duration), min: 0.0, max: 1.0)
            return 1.0 - Self.smootherstep(edge0: 0.0, edge1: 1.0, x: t)
        default:
            return 0.0
        }
    }

    func updateAnchors(_ anchors: [String: LibraryCoverAnchorSnapshot]) {
        liveAnchors = anchors
        // Track live shelf scroll or layout shifts while folding back to shelf; cancel cleanly if scrolled offscreen or reordered
        if case .spring(var current) = phase, current.target == 0.0 {
            guard let updated = anchors[current.book.id],
                  updated.versionID == current.anchor.versionID,
                  updated.role == current.anchor.role,
                  isAnchorVisibleInShelf(updated) else {
                cancelImmediately()
                return
            }
            if current.anchor != updated {
                current.anchor = updated
                phase = .spring(current)
            }
        }
    }

    func cancelImmediately() {
        settleTask?.cancel()
        settleTask = nil
        if case .idle = phase { return }
        phase = .idle
    }

    /// Triggered synchronously alongside `readerRoutes.open(...)` — never delays reader mounting or loading.
    func recordOpen(
        book: LibraryBook,
        wasUnfilteredNonLead: Bool,
        reduceMotion: Bool,
        voiceOver: Bool
    ) {
        let now = CACurrentMediaTime()

        // Seamless mid-close reversal if the user taps the exact same book while it is folding back to the shelf
        if !reduceMotion, !voiceOver,
           case .spring(let current) = phase,
           current.book.id == book.id,
           current.target == 0.0,
           let liveAnchor = liveAnchors[book.id],
           liveAnchor.versionID == book.versionID,
           isAnchorVisibleInShelf(liveAnchor) {
            let state = Self.evaluateSpring(current, at: now)
            let id = UUID()
            lastOpenedContext = OpenedContext(
                book: book,
                role: liveAnchor.role,
                wasUnfilteredNonLead: wasUnfilteredNonLead
            )
            phase = .spring(SpringFlight(
                sessionID: id,
                book: book,
                anchor: liveAnchor,
                p0: state.p,
                v0: state.v,
                startTime: now,
                target: 1.0
            ))
            scheduleGuaranteedSettle(sessionID: id, afterNanoseconds: 780_000_000)
            return
        }

        cancelImmediately()
        let anchor = liveAnchors[book.id]
        lastOpenedContext = OpenedContext(
            book: book,
            role: anchor?.role,
            wasUnfilteredNonLead: wasUnfilteredNonLead
        )

        guard !reduceMotion, !voiceOver,
              let anchor,
              anchor.versionID == book.versionID,
              isAnchorVisibleInShelf(anchor) else {
            startShortFade(isOpening: true, now: now, duration: 0.16)
            return
        }

        let id = UUID()
        phase = .spring(SpringFlight(
            sessionID: id,
            book: book,
            anchor: anchor,
            p0: 0.0,
            v0: 0.0,
            startTime: now,
            target: 1.0
        ))
        scheduleGuaranteedSettle(sessionID: id, afterNanoseconds: 780_000_000)
    }

    /// Triggered synchronously when `ReaderScreen` / `EPUBReaderScreen` invokes its saved-exit callback.
    /// Always reads the current visible resting position on the shelf rather than stale coordinates from open time,
    /// and falls back cleanly to a brief cross-fade on Reduce Motion, VoiceOver, offscreen scroll, or shelf reorder.
    func recordSavedExit(
        bookID: String,
        fallbackBook: LibraryBook?,
        isOnShelfTab: Bool,
        reduceMotion: Bool,
        voiceOver: Bool
    ) {
        let now = CACurrentMediaTime()
        let opened = (lastOpenedContext?.book.id == bookID) ? lastOpenedContext : nil
        lastOpenedContext = nil

        // Case 1: Quick mid-open interruption -> preserve instantaneous spring velocity and reverse to current resting slot
        if case .spring(let current) = phase, current.book.id == bookID {
            let state = Self.evaluateSpring(current, at: now)
            guard !reduceMotion, !voiceOver, isOnShelfTab,
                  let liveAnchor = liveAnchors[bookID],
                  liveAnchor.versionID == current.book.versionID,
                  (opened?.role == nil || opened?.role == liveAnchor.role),
                  isAnchorVisibleInShelf(liveAnchor),
                  opened?.wasUnfilteredNonLead != true else {
                startShortFade(isOpening: false, now: now, duration: 0.14)
                return
            }
            let id = UUID()
            phase = .spring(SpringFlight(
                sessionID: id,
                book: current.book,
                anchor: liveAnchor,
                p0: state.p,
                v0: state.v,
                startTime: now,
                target: 0.0
            ))
            scheduleGuaranteedSettle(sessionID: id, afterNanoseconds: 760_000_000)
            return
        }

        cancelImmediately()

        // Case 2: Normal exit after reading.
        // If the book was opened from a non-lead card in the unfiltered shelf, saving `lastReadAt` promotes it
        // to the hero slot upon reload (a shelf reorder). Fall back to clean fade so it never flies to a stale slot.
        let book = opened?.book ?? fallbackBook
        guard !reduceMotion, !voiceOver, isOnShelfTab,
              let book,
              opened?.wasUnfilteredNonLead != true,
              let liveAnchor = liveAnchors[bookID],
              liveAnchor.versionID == book.versionID,
              (opened?.role == nil || opened?.role == liveAnchor.role),
              isAnchorVisibleInShelf(liveAnchor) else {
            startShortFade(isOpening: false, now: now, duration: 0.15)
            return
        }

        let id = UUID()
        phase = .spring(SpringFlight(
            sessionID: id,
            book: book,
            anchor: liveAnchor,
            p0: 1.0,
            v0: 0.0,
            startTime: now,
            target: 0.0
        ))
        scheduleGuaranteedSettle(sessionID: id, afterNanoseconds: 760_000_000)
    }

    func settleIfMatching(sessionID: UUID) {
        switch phase {
        case .spring(let f) where f.sessionID == sessionID:
            cancelImmediately()
        case .fade(let f) where f.sessionID == sessionID:
            cancelImmediately()
        default:
            break
        }
    }

    func shelfScrimOpacity(at now: TimeInterval, isReaderMounted: Bool) -> Double {
        switch phase {
        case .idle:
            return 0.0
        case .fade(let f):
            guard !f.isOpening else { return 0.0 }
            let t: Double = Self.clamp((now - f.startTime) / max(0.01, f.duration), min: 0.0, max: 1.0)
            return 0.28 * (1.0 - t)
        case .spring(let f):
            let p: Double = Self.clamp(Self.evaluateSpring(f, at: now).p, min: 0.0, max: 1.0)
            if f.target == 1.0 {
                let shelfVisibility: Double = 1.0 - Self.smootherstep(edge0: 0.70, edge1: 0.85, x: p)
                return 0.26 * Self.smootherstep(edge0: 0.0, edge1: 0.68, x: p) * shelfVisibility
            }
            return 0.32 * Self.smootherstep(edge0: 0.0, edge1: 0.72, x: p)
        }
    }

    func mountedReaderOpacity(at now: TimeInterval) -> Double {
        switch phase {
        case .idle:
            return 1.0
        case .fade(let f):
            guard f.isOpening else { return 1.0 }
            let t: Double = Self.clamp((now - f.startTime) / max(0.01, f.duration), min: 0.0, max: 1.0)
            return Self.smootherstep(edge0: 0.0, edge1: 1.0, x: t)
        case .spring(let f):
            guard f.target == 1.0 else { return 1.0 }
            let p: Double = Self.clamp(Self.evaluateSpring(f, at: now).p, min: 0.0, max: 1.0)
            return Self.smootherstep(edge0: 0.85, edge1: 0.992, x: p)
        }
    }

    private func startShortFade(isOpening: Bool, now: TimeInterval, duration: TimeInterval) {
        cancelImmediately()
        let id = UUID()
        phase = .fade(FadeFlight(sessionID: id, isOpening: isOpening, startTime: now, duration: duration))
        let ns = UInt64((duration + 0.04) * 1_000_000_000)
        scheduleGuaranteedSettle(sessionID: id, afterNanoseconds: ns)
    }

    private func scheduleGuaranteedSettle(sessionID: UUID, afterNanoseconds ns: UInt64) {
        settleTask?.cancel()
        settleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: ns)
            guard !Task.isCancelled else { return }
            self?.settleIfMatching(sessionID: sessionID)
        }
    }

    private func isAnchorVisibleInShelf(_ anchor: LibraryCoverAnchorSnapshot) -> Bool {
        let r = anchor.frame
        guard viewportSize.width > 80, viewportSize.height > 120 else { return false }
        guard r.width >= 24, r.height >= 32, r.minX.isFinite, r.minY.isFinite else { return false }
        let topVisibleEdge = max(24.0, safeAreaTop + 6.0)
        let bottomVisibleEdge = viewportSize.height - max(68.0, safeAreaBottom + 56.0)
        return r.maxY > topVisibleEdge && r.minY < bottomVisibleEdge
    }

    // MARK: - Closed-Form Critically Damped Spring Math

    static func evaluateSpring(_ flight: SpringFlight, at now: TimeInterval) -> (p: Double, v: Double) {
        let t: Double = max(0.0, now - flight.startTime)
        let omega: Double = flight.target == 1.0 ? 11.4 : 12.2
        let x0: Double = flight.p0 - flight.target
        let c2: Double = flight.v0 + omega * x0
        let expTerm: Double = exp(-omega * t)
        let p: Double = flight.target + (x0 + c2 * t) * expTerm
        let v: Double = (c2 - omega * (x0 + c2 * t)) * expTerm
        return (p, v)
    }

    static func clamp(_ value: Double, min lower: Double, max upper: Double) -> Double {
        if value < lower { return lower }
        if value > upper { return upper }
        return value
    }

    /// Quintic Hermite C² smoothstep with zero velocity/acceleration kinks at endpoints.
    static func smootherstep(edge0: Double, edge1: Double, x: Double) -> Double {
        let t: Double = clamp((x - edge0) / max(0.0001, edge1 - edge0), min: 0.0, max: 1.0)
        return t * t * t * (t * (t * 6.0 - 15.0) + 10.0)
    }
}

/// Drives the live management stack's opacity during active opening transitions while preserving structural view
/// identity (`NavigationStack` / `ScrollView` state) and remaining paused at zero frame cost whenever idle.
@MainActor
struct LibraryManagementTransitionModifier: ViewModifier {
    @ObservedObject var controller: LibraryFolioTransitionController
    let isReaderMounted: Bool
    let hasCompetingSystemModal: Bool

    func body(content: Content) -> some View {
        let currentPhase = controller.phase
        let animating: Bool = controller.isAnimatingManagementLayer(
            isReaderMounted: isReaderMounted,
            hasCompetingSystemModal: hasCompetingSystemModal
        )
        TimelineView(.animation(minimumInterval: nil, paused: !animating)) { context in
            let _ = context.date
            let _ = currentPhase
            let now: TimeInterval = CACurrentMediaTime()
            content.opacity(
                controller.managementLayerOpacity(
                    at: now,
                    isReaderMounted: isReaderMounted,
                    hasCompetingSystemModal: hasCompetingSystemModal
                )
            )
        }
    }
}

/// Non-interactive visual folio overlay rendered above both shelf and reader container only while active.
/// Zero hit-testing interference and completely hidden from Accessibility / VoiceOver.
@MainActor
struct LibraryFolioTransitionOverlay: View {
    @ObservedObject var controller: LibraryFolioTransitionController
    let appearance: LibraryAppearance
    var coverLoader: (@Sendable (String) async -> Data?)? = nil

    private var folioPaperColor: Color {
        appearance.isDarkSurface
            ? Color(.sRGB, red: 0.11, green: 0.13, blue: 0.12, opacity: 1.0)
            : Color(.sRGB, red: 0.965, green: 0.945, blue: 0.895, opacity: 1.0)
    }

    private var endpaperColor: Color {
        appearance.isDarkSurface
            ? Color(.sRGB, red: 0.16, green: 0.18, blue: 0.17, opacity: 1.0)
            : Color(.sRGB, red: 0.945, green: 0.918, blue: 0.855, opacity: 1.0)
    }

    var body: some View {
        switch controller.phase {
        case .idle:
            EmptyView()
        case .fade(let fade):
            TimelineView(.animation) { context in
                let _ = context.date
                let now: TimeInterval = CACurrentMediaTime()
                let _ = checkFadeCompletion(fade, now: now)
                fadeOverlayBody(fade, now: now)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        case .spring(let flight):
            GeometryReader { proxy in
                let overlayOrigin: CGPoint = proxy.frame(in: .named(LibraryFolioCoordinateSpace.name)).origin
                let overlaySize: CGSize = proxy.size
                TimelineView(.animation) { context in
                    let _ = context.date
                    let now: TimeInterval = CACurrentMediaTime()
                    let _ = checkSpringCompletion(flight, now: now)
                    springOverlayBody(
                        flight,
                        now: now,
                        overlayOrigin: overlayOrigin,
                        overlaySize: overlaySize
                    )
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private func fadeOverlayBody(_ fade: LibraryFolioTransitionController.FadeFlight, now: TimeInterval) -> some View {
        let t: Double = LibraryFolioTransitionController.clamp(
            (now - fade.startTime) / max(0.01, fade.duration),
            min: 0.0,
            max: 1.0
        )
        let veilAlpha: Double = 1.0 - LibraryFolioTransitionController.smootherstep(edge0: 0.0, edge1: 1.0, x: t)
        if fade.isOpening {
            // Opening cross-fade is performed directly by the live management layer dissolving over the mounted reader
            Color.clear
        } else {
            folioPaperColor
                .opacity(veilAlpha * 0.88)
                .ignoresSafeArea()
        }
    }

    @ViewBuilder
    private func springOverlayBody(
        _ flight: LibraryFolioTransitionController.SpringFlight,
        now: TimeInterval,
        overlayOrigin: CGPoint,
        overlaySize: CGSize
    ) -> some View {
        let sample = LibraryFolioTransitionController.evaluateSpring(flight, at: now)
        let p: Double = LibraryFolioTransitionController.clamp(sample.p, min: 0.0, max: 1.0)
        let resolvedWidth: CGFloat = overlaySize.width > 1.0 ? overlaySize.width : controller.viewportSize.width
        let resolvedHeight: CGFloat = overlaySize.height > 1.0 ? overlaySize.height : controller.viewportSize.height
        let vpW: Double = max(1.0, Double(resolvedWidth))
        let vpH: Double = max(1.0, Double(resolvedHeight))
        let originDX: CGFloat = overlayOrigin.x.isFinite ? -overlayOrigin.x : 0.0
        let originDY: CGFloat = overlayOrigin.y.isFinite ? -overlayOrigin.y : 0.0
        let src: CGRect = flight.anchor.frame.offsetBy(dx: originDX, dy: originDY)
        let cX: Double = Double(src.minX)
        let cY: Double = Double(src.minY)
        let cW: Double = max(16.0, Double(src.width))
        let cH: Double = max(24.0, Double(src.height))
        let coverSize = CGSize(width: CGFloat(cW), height: CGFloat(cH))

        let travelT: Double = LibraryFolioTransitionController.smootherstep(edge0: 0.0, edge1: 1.0, x: p)
        let bell: Double = sin(Double.pi * travelT)
        let spineClearance: Double = max(12.0, 48.0 - cX * 0.38) * bell
        let liftY: Double = -8.0 * bell

        let curX: Double = cX * (1.0 - travelT) + spineClearance * (1.0 - travelT * 0.55)
        let curY: Double = cY * (1.0 - travelT) + liftY
        let curW: Double = cW + (vpW - cW) * travelT
        let curH: Double = cH + (vpH - cH) * travelT
        let scaleCoverX: CGFloat = CGFloat(curW / cW)
        let scaleCoverY: CGFloat = CGFloat(curH / cH)
        let swingT: Double = LibraryFolioTransitionController.smootherstep(edge0: 0.0, edge1: 0.96, x: p)
        let angleDeg: Double = -168.0 * swingT
        let angleRad: Double = abs(angleDeg) * (.pi / 180.0)
        let showingInside: Bool = angleDeg <= -90.0

        let shelfScrimAlpha: Double = controller.shelfScrimOpacity(
            at: now,
            isReaderMounted: flight.target == 1.0
        )
        let paperVisibility: Double = flight.target == 1.0
            ? (1.0 - LibraryFolioTransitionController.smootherstep(edge0: 0.85, edge1: 0.992, x: p))
            : LibraryFolioTransitionController.smootherstep(edge0: 0.015, edge1: 0.16, x: p)
        let baseCardRadius: Double = Double(max(6.0, min(11.0, coverSize.width * 0.13)))
        let cornerR: CGFloat = CGFloat(baseCardRadius * (1.0 - travelT) + 18.0 * bell)
        let spineShadeAlpha: Double = pow(1.0 - swingT, 1.35) * 0.42
        let frontSheenAlpha: Double = showingInside ? 0.0 : max(0.0, sin(angleRad * 1.6)) * 0.48
        let insideShadeAlpha: Double = showingInside
            ? LibraryFolioTransitionController.clamp(1.0 - (abs(angleDeg) - 90.0) / 78.0, min: 0.0, max: 1.0) * 0.36
            : 0.0

        ZStack(alignment: .topLeading) {
            if shelfScrimAlpha > 0.003 {
                Rectangle()
                    .fill(Color.black.opacity(shelfScrimAlpha))
            } else {
                Color.clear
            }

            // 1. Expanding / folding inner folio page block; progressively reveals the already-mounted reader on open
            if paperVisibility > 0.004 {
                folioPageBlock(
                    width: CGFloat(curW),
                    height: CGFloat(curH),
                    cornerRadius: cornerR,
                    spineShadeAlpha: spineShadeAlpha,
                    visibility: paperVisibility
                )
                .offset(x: CGFloat(curX), y: CGFloat(curY))
            }

            // 2. Real source book cover swinging on its left spine hinge (-168° past left bezel, never fading mid-air)
            folioSwingingCover(
                book: flight.book,
                coverSize: coverSize,
                showingInside: showingInside,
                frontSheenAlpha: frontSheenAlpha,
                insideShadeAlpha: insideShadeAlpha,
                angleDeg: angleDeg,
                scaleX: scaleCoverX,
                scaleY: scaleCoverY
            )
            .offset(x: CGFloat(curX), y: CGFloat(curY))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .clipped()
    }

    @ViewBuilder
    private func folioPageBlock(
        width: CGFloat,
        height: CGFloat,
        cornerRadius: CGFloat,
        spineShadeAlpha: Double,
        visibility: Double
    ) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(folioPaperColor)
            .overlay(alignment: .leading) {
                LinearGradient(
                    colors: [
                        Color.black.opacity(spineShadeAlpha),
                        Color.black.opacity(spineShadeAlpha * 0.25),
                        Color.clear
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .frame(width: max(24.0, width * 0.32))
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(appearance.edge.opacity(0.45), lineWidth: 0.65)
            }
            .frame(width: width, height: height)
            .shadow(color: Color.black.opacity(0.22 * visibility), radius: 18, x: 0, y: 8)
            .opacity(visibility)
    }

    @ViewBuilder
    private func folioSwingingCover(
        book: LibraryBook,
        coverSize: CGSize,
        showingInside: Bool,
        frontSheenAlpha: Double,
        insideShadeAlpha: Double,
        angleDeg: Double,
        scaleX: CGFloat,
        scaleY: CGFloat
    ) -> some View {
        let coverRadius: CGFloat = max(6.0, min(11.0, coverSize.width * 0.13))
        ZStack {
            if !showingInside {
                LibraryBookCoverView(
                    book: book,
                    appearance: appearance,
                    size: coverSize,
                    coverLoader: coverLoader
                )
                .overlay {
                    LinearGradient(
                        colors: [
                            Color.clear,
                            Color.white.opacity(frontSheenAlpha),
                            Color.clear
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    .clipShape(RoundedRectangle(cornerRadius: coverRadius, style: .continuous))
                }
            } else {
                RoundedRectangle(cornerRadius: coverRadius, style: .continuous)
                    .fill(endpaperColor)
                    .overlay {
                        RoundedRectangle(cornerRadius: coverRadius, style: .continuous)
                            .fill(Color.black.opacity(insideShadeAlpha))
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: coverRadius, style: .continuous)
                            .strokeBorder(appearance.edge.opacity(0.55), lineWidth: 0.6)
                    }
                    .frame(width: coverSize.width, height: coverSize.height)
                    .scaleEffect(x: -1, y: 1)
            }
        }
        .frame(width: coverSize.width, height: coverSize.height)
        .rotation3DEffect(
            .degrees(angleDeg),
            axis: (x: 0, y: 1, z: 0),
            anchor: .leading,
            perspective: 0.55
        )
        .scaleEffect(x: scaleX, y: scaleY, anchor: .topLeading)
    }

    private func checkSpringCompletion(_ flight: LibraryFolioTransitionController.SpringFlight, now: TimeInterval) {
        let sample = LibraryFolioTransitionController.evaluateSpring(flight, at: now)
        if abs(sample.p - flight.target) < 0.0008 && abs(sample.v) < 0.008 {
            let id = flight.sessionID
            Task { @MainActor in
                controller.settleIfMatching(sessionID: id)
            }
        }
    }

    private func checkFadeCompletion(_ fade: LibraryFolioTransitionController.FadeFlight, now: TimeInterval) {
        if now - fade.startTime >= fade.duration {
            let id = fade.sessionID
            Task { @MainActor in
                controller.settleIfMatching(sessionID: id)
            }
        }
    }
}
