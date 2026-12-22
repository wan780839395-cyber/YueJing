import SwiftUI

/// Geometry is independent of paint: quiet actions have no persistent surface.
enum ReaderControlRole: Equatable {
    case quiet, primary
}

/// Only the local fill animates; the label and its >=44pt hit bounds never animate.
@MainActor
struct ReaderCompactButtonStyle: ButtonStyle {
    let tint: Color
    var role: ReaderControlRole = .quiet
    @Environment(\.isEnabled) private var isEnabled
    var cornerRadius: CGFloat = 14
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        let pressed = isEnabled && configuration.isPressed
        let animatePress = isEnabled && !reduceMotion
        let pressedAlpha = contrast == .increased ? 0.28 : 0.20
        return configuration.label
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .foregroundStyle(tint)
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(tint.opacity(pressed ? pressedAlpha : (role == .primary ? 0.10 : 0)))
                    .allowsHitTesting(false)
                    .animation(animatePress ? ReaderMotion.pressFeedback : nil,
                               value: animatePress ? (pressed ? 1 : 2) : 0)
                    .transaction { transaction in
                        if !animatePress { transaction.animation = nil }
                    }
            }
            .opacity(isEnabled ? 1 : 0.38)
    }
}
