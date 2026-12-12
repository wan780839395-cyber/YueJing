import SwiftUI

/// Keep animations local to a selection, expansion or press. Continuous
/// values such as text streams and reading offsets must not drive springs.
@MainActor
private struct YueMotion<Value: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let value: Value

    func body(content: Content) -> some View {
        content.animation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.88), value: value)
    }
}

extension AnyTransition {
    static var yueReveal: AnyTransition {
        .asymmetric(
            insertion: .opacity.combined(with: .offset(x: 0, y: 7)),
            removal: .opacity
        )
    }
}

private struct YueReveal: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.transition(reduceMotion ? .opacity : .yueReveal)
    }
}

extension View {
    func yueMotion<Value: Equatable>(value: Value) -> some View {
        modifier(YueMotion(value: value))
    }

    func yueRevealTransition() -> some View {
        modifier(YueReveal())
    }

    func yuePressed(_ pressed: Bool, enabled: Bool, reduceMotion: Bool) -> some View {
        scaleEffect(pressed && enabled && !reduceMotion ? 0.978 : 1)
            .opacity(!enabled ? 0.48 : pressed ? 0.84 : 1)
            .animation(reduceMotion ? nil : pressed
                       ? .easeOut(duration: 0.1)
                       : .spring(response: 0.27, dampingFraction: 0.74), value: pressed)
            .contentShape(Rectangle())
    }
}

/// For buttons whose label already owns its typography and surface.
struct YuePressStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.yuePressed(configuration.isPressed, enabled: isEnabled, reduceMotion: reduceMotion)
    }
}
