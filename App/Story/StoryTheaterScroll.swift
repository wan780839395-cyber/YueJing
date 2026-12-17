import Combine
import ReaderDomain
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

enum StoryNewProseScrollPolicy {
    enum Mode: String, CaseIterable, Sendable {
        case proseStart
        case followTail

        var displayName: String {
            switch self {
            case .proseStart: return "停在新正文开头"
            case .followTail: return "跟随流式末尾"
            }
        }

        var subtitle: String {
            switch self {
            case .proseStart: return "新回复落盘后停在该幕开头，长篇小说无需手动上翻；可随时点底栏回到底部。"
            case .followTail: return "新回复落盘后停在对话最底部，适合短对话快节奏来回。"
            }
        }
    }

    static let storageKey = "story.theater.newProseLanding"
    static let defaultMode: Mode = .proseStart

    static func resolved(from raw: String?) -> Mode {
        guard let raw, let mode = Mode(rawValue: raw) else { return defaultMode }
        return mode
    }
}

private struct StoryTheaterWillMutateInlineLayoutKey: EnvironmentKey {
    static let defaultValue: @MainActor @Sendable () -> Void = {}
}

extension EnvironmentValues {
    /// Invoked right before an inline disclosure card (e.g. `<details>` 心声, opening text,
    /// historical HTML panel) expands or collapses so `StoryTheaterScroll` releases bottom-pin
    /// and never teleports the reader to the end on `contentSize` growth.
    var storyTheaterWillMutateInlineLayout: @MainActor @Sendable () -> Void {
        get { self[StoryTheaterWillMutateInlineLayoutKey.self] }
        set { self[StoryTheaterWillMutateInlineLayoutKey.self] = newValue }
    }
}

enum StoryLiveReplySlot {
    static func replacement(type: StoryGenerationType, target: UUID?, latest: UUID?) -> UUID? {
        guard let target, target == latest else { return nil }
        switch type {
        case .regenerate, .swipe, .normal: return target
        case .continue, .impersonate, .quiet: return nil
        }
    }
}

/// Follow intent is independent of the arrival of model tokens. UIKit may adjust
/// its estimated content height twice in one layout pass, including while idle.
struct StoryTheaterFollow: Equatable {
    private(set) var pinned = false
    private(set) var dragging = false
    private(set) var towardEnd = false
    private var translation: CGFloat = 0
    private(set) var awaitingMomentum = false

    // Use a small tolerance only for UIKit's fractional-point rounding. The much
    // larger distance for showing a button is not a signal to start following.
    static let endTolerance: CGFloat = 1

    mutating func jumpToEnd() {
        guard !dragging else { return }
        pinned = true
        towardEnd = false
        awaitingMomentum = false
    }

    mutating func leaveEnd() {
        pinned = false
        towardEnd = false
        awaitingMomentum = false
    }

    mutating func beginDrag() {
        dragging = true
        translation = 0
        leaveEnd()
    }

    mutating func drag(translationY: CGFloat, gap: CGFloat) {
        guard dragging else { return }
        let movement = translationY - translation
        translation = translationY
        if movement > 0 {
            // A deliberate move towards earlier text always wins, even when
            // the finger reverses within the same pan or is still near the end.
            leaveEnd()
        } else if movement < 0 {
            towardEnd = true
            if gap <= Self.endTolerance { pinned = true }
        }
    }

    mutating func endDrag(gap: CGFloat) {
        if towardEnd && gap <= Self.endTolerance { pinned = true }
        dragging = false
        awaitingMomentum = towardEnd
    }

    mutating func observe(gap: CGFloat, coasting: Bool) {
        if towardEnd && (dragging || coasting || awaitingMomentum) && gap <= Self.endTolerance { pinned = true }
        if !dragging && !coasting && !awaitingMomentum { towardEnd = false }
        // UIKit may not set isDecelerating until after the pan target is called.
        // Only a deferred sample can end that window, never an intermediate KVO.
    }

    mutating func finishLayout(coasting: Bool) {
        awaitingMomentum = false
        if !dragging && !coasting { towardEnd = false }
    }

    func shouldCorrect(gap: CGFloat, touching: Bool) -> Bool {
        pinned && !dragging && !touching && gap > Self.endTolerance
    }
}

/// Attach only to the outer transcript scroll view. Do not take its delegate or
/// compete with the gesture recognizers of a web card, text selection or the orb.
@MainActor
final class StoryTheaterScroll: NSObject, ObservableObject {
    /// A press can cover the last height change without ever starting a pan.
    /// Observe its release, without recognizing, delaying or preventing a gesture.
    private final class Contact: UIGestureRecognizer {
        weak var owner: StoryTheaterScroll?

        override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
        override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
            if numberOfTouches <= touches.count {
                owner?.contactEnded()
                state = .failed
            }
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
            owner?.contactEnded()
            state = .failed
        }
    }

    private let contact = Contact(target: nil, action: nil)
    @Published private(set) var away = false
    let beganReading = PassthroughSubject<Void, Never>()
    let reachedEnd = PassthroughSubject<Void, Never>()
    private(set) var follow = StoryTheaterFollow()
    private weak var scroll: UIScrollView?
    private weak var marker: UIView?
    private var observations: [NSKeyValueObservation] = []
    private var scheduled = false
    private var layoutRevision = 0
    private var applying = false
    private var active = true
    private var pendingEndNotice = false

    static func bottom(in view: UIScrollView) -> CGFloat {
        max(-view.adjustedContentInset.top, view.contentSize.height + view.adjustedContentInset.bottom - view.bounds.height)
    }

    func install(_ view: UIScrollView, marker: UIView) {
        self.marker = marker
        if scroll === view { return }
        detach()
        scroll = view
        view.panGestureRecognizer.addTarget(self, action: #selector(pan(_:)))
        contact.owner = self
        contact.cancelsTouchesInView = false
        contact.delaysTouchesBegan = false
        contact.delaysTouchesEnded = false
        view.addGestureRecognizer(contact)
        // UIKit changes these properties on the main thread. Sample immediately
        // to remember an actual touch at the end before a lazy height correction;
        // defer the correction itself until after SwiftUI finishes layout.
        observations = [
            view.observe(\.contentOffset) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.measured(view) }
            },
            view.observe(\.contentSize) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.measured(view) }
            },
            view.observe(\.bounds) { [weak self] view, _ in
                // SwiftUI can adjust just the origin to preserve a lazy row.
                MainActor.assumeIsolated { self?.measured(view) }
            },
            view.observe(\.contentInset) { [weak self] view, _ in
                MainActor.assumeIsolated { self?.measured(view) }
            }
        ]
        measured(view)
    }

    func uninstall(marker: UIView) {
        guard marker === self.marker else { return }
        self.marker = nil
        detach()
    }

    private func detach() {
        contact.owner = nil
        scroll?.removeGestureRecognizer(contact)
        scroll?.panGestureRecognizer.removeTarget(self, action: #selector(pan(_:)))
        observations.removeAll()
        scroll = nil
        invalidatePending()
        if follow.dragging { follow = StoryTheaterFollow() }
    }

    private func invalidatePending() {
        layoutRevision &+= 1
        scheduled = false
        pendingEndNotice = false
    }

    func setActive(_ enabled: Bool) {
        guard active != enabled else { return }
        active = enabled
        invalidatePending()
        if !enabled && follow.dragging { follow = StoryTheaterFollow() }
        if enabled, let scroll { measured(scroll) }
    }

    func reset() {
        invalidatePending()
        follow = StoryTheaterFollow()
        if away { away = false }
    }

    func readEarlier() {
        invalidatePending()
        follow.leaveEnd()
        if let scroll { measured(scroll) }
    }

    struct ReplyAnchor: Sendable {
        fileprivate let revision: Int
    }

    /// Capture the reader's intent at the tap, before any delayed hook or
    /// approval sheet. A plugin replacement has no right to move a reader.
    func replyAnchor(userRequestedReplacement: Bool) -> ReplyAnchor? {
        guard active, !follow.dragging, let scroll, !scroll.isTracking, !scroll.isDragging,
              !scroll.isDecelerating else { return nil }
        let gap = Self.bottom(in: scroll) - scroll.contentOffset.y
        guard userRequestedReplacement || follow.pinned || gap <= StoryTheaterFollow.endTolerance else { return nil }
        return ReplyAnchor(revision: layoutRevision)
    }

    var canAlignCommittedReply: Bool {
        guard active, follow.pinned, !follow.dragging, let scroll else { return false }
        return !scroll.isTracking && !scroll.isDragging && !scroll.isDecelerating
    }

    func startReply(_ anchor: ReplyAnchor?) {
        guard let anchor, anchor.revision == layoutRevision, active, !follow.dragging,
              let scroll, !scroll.isTracking, !scroll.isDragging, !scroll.isDecelerating else { return }
        follow.jumpToEnd()
        measured(scroll)
    }

    /// An explicit jump is the only operation that may claim the end when
    /// the player was browsing above it. Never steal a gesture in progress.
    @discardableResult
    func jumpToEnd() -> Bool {
        guard active, !follow.dragging else { return true }
        follow.jumpToEnd()
        guard let scroll, scroll.bounds.height > 0 else { return false }
        measured(scroll)
        return true
    }

    @objc private func pan(_ pan: UIPanGestureRecognizer) {
        guard let scroll, scroll.panGestureRecognizer === pan, active else { return }
        let wasPinned = follow.pinned
        let gap = Self.bottom(in: scroll) - scroll.contentOffset.y
        switch pan.state {
        case .began:
            invalidatePending()
            follow.beginDrag()
            beganReading.send()
            follow.drag(translationY: pan.translation(in: scroll).y, gap: gap)
        case .changed:
            follow.drag(translationY: pan.translation(in: scroll).y, gap: gap)
        case .ended:
            follow.drag(translationY: pan.translation(in: scroll).y, gap: gap)
            follow.endDrag(gap: gap)
        case .cancelled, .failed:
            follow.endDrag(gap: gap)
            follow.leaveEnd()
        default: return
        }
        if !wasPinned && follow.pinned { pendingEndNotice = true }
        measured(scroll)
    }

    private func measured(_ view: UIScrollView) {
        guard active, view === scroll, !applying, view.bounds.height > 0 else { return }
        let gap = Self.bottom(in: view) - view.contentOffset.y
        let wasPinned = follow.pinned
        follow.observe(gap: gap, coasting: view.isDecelerating)
        if !wasPinned && follow.pinned { pendingEndNotice = true }
        let touching = view.isTracking || view.isDragging
        let settling = follow.awaitingMomentum
        guard settling || pendingEndNotice || (gap > 60) != away ||
                follow.shouldCorrect(gap: gap, touching: touching) else { return }
        scheduleLayoutCheck()
    }

    func contactEnded() {
        guard active, let scroll,
              follow.shouldCorrect(gap: Self.bottom(in: scroll) - scroll.contentOffset.y, touching: false) else { return }
        scheduleLayoutCheck()
    }

    private func scheduleLayoutCheck() {
        guard !scheduled else { return }
        scheduled = true
        let revision = layoutRevision
        DispatchQueue.main.async { [weak self] in
            guard let self, layoutRevision == revision else { return }
            scheduled = false
            synchronize()
        }
    }

    private func synchronize() {
        guard active, let scroll, scroll.bounds.height > 0 else { return }
        let end = Self.bottom(in: scroll)
        let gap = end - scroll.contentOffset.y
        let wasPinned = follow.pinned
        follow.observe(gap: gap, coasting: scroll.isDecelerating)
        follow.finishLayout(coasting: scroll.isDecelerating)
        if !wasPinned && follow.pinned { pendingEndNotice = true }
        if follow.shouldCorrect(gap: gap, touching: scroll.isTracking || scroll.isDragging) {
            applying = true
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: end), animated: false)
            applying = false
        }
        let show = Self.bottom(in: scroll) - scroll.contentOffset.y > 60
        if show != away { away = show }
        if pendingEndNotice {
            pendingEndNotice = false
            if follow.pinned { reachedEnd.send() }
        }
    }
}

@MainActor
struct StoryTheaterScrollMarker: UIViewRepresentable {
    let owner: StoryTheaterScroll

    final class Marker: UIView {
        weak var owner: StoryTheaterScroll?

        func attach() {
            guard window != nil else { return }
            var candidate = superview
            while let view = candidate {
                if let scroll = view as? UIScrollView {
                    owner?.install(scroll, marker: self)
                    return
                }
                candidate = view.superview
            }
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { owner?.uninstall(marker: self) }
            else { attach() }
        }

        override func didMoveToSuperview() {
            super.didMoveToSuperview()
            attach()
        }
    }

    func makeUIView(context: Context) -> Marker {
        let view = Marker()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        view.owner = owner
        return view
    }

    func updateUIView(_ view: Marker, context: Context) {
        if view.owner !== owner {
            view.owner?.uninstall(marker: view)
            view.owner = owner
        }
        view.attach()
    }

    static func dismantleUIView(_ view: Marker, coordinator: ()) {
        view.owner?.uninstall(marker: view)
        view.owner = nil
    }
}
