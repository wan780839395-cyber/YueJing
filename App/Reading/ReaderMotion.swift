import SwiftUI

/// Render-only timing. These values are design parameters, not measured device latency.
@MainActor
enum ReaderMotion {
    static let toolVisibilityDuration: Double = 0.22
    static let selectionFeedbackDuration: Double = 0.18
    static let pressFeedbackDuration: Double = 0.11
    static let hiddenTravel: CGFloat = 10
    // Dock changes structure immediately; only the incoming branch fades, no morph.
    static let dockPresentationDuration: Double = 0.14
    static let tabSwitchDuration: Double = 0.28

    static var toolVisibility: Animation { .spring(response: 0.28, dampingFraction: 0.86) }
    static var selectionFeedback: Animation { .spring(response: 0.26, dampingFraction: 0.82) }
    static var pressFeedback: Animation { .easeOut(duration: pressFeedbackDuration) }
    static var dockPresentation: Animation { .easeOut(duration: dockPresentationDuration) }
    static var tabSwitch: Animation { .spring(response: 0.32, dampingFraction: 0.80) }
}
