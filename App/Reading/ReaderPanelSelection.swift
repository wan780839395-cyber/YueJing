import SwiftUI

/// Only the indicator travels between tabs. The actual directory, search or
/// settings view can resign focus and cancel its pending work immediately.
@MainActor
struct ReaderPanelSelection: View {
    let selected: Bool
    let appearance: ReaderToolAppearance
    let tint: Color
    let namespace: Namespace.ID
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        if selected {
            let tab = RoundedRectangle(cornerRadius: 12, style: .continuous)
            let indicator = tab.fill(appearance.elevatedSurface)
                .overlay {
                    tab.strokeBorder(tint.opacity(0.32), lineWidth: 0.8)
                }
                .overlay(alignment: .bottom) {
                    Capsule().fill(tint).frame(width: 18, height: 2.5).padding(.bottom, 3)
                }
                .shadow(color: appearance.subtleShadow, radius: 4, x: 0, y: 1)
                .opacity(enabled ? 1 : 0.4)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            if reduceMotion {
                indicator
            } else {
                indicator.matchedGeometryEffect(id: "selection", in: namespace)
            }
        }
    }
}
