import SwiftUI

/// Opaque card labels cover a button's background. Put feedback over the
/// existing surface, preserving label geometry and the caller's disabled tint.
@MainActor
struct ReaderPressedCardStyle: ButtonStyle {
    let tint: Color
    var radius: CGFloat = 16
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        let pressed = enabled && configuration.isPressed
        return configuration.label
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(tint.opacity(contrast == .increased ? 0.22 : 0.13))
                    .opacity(pressed ? 1 : 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .animation(enabled && !reduceMotion ? ReaderMotion.pressFeedback : nil, value: pressed)
            }
    }
}
