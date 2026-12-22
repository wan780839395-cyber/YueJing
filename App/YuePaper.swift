import SwiftUI

/// A fine raised edge and one directional wash. A long list can use these
/// surfaces without a blur, nested drawing groups or a per-row shadow.
@MainActor
private struct YuePaper: ViewModifier {
    let appearance: LibraryAppearance
    let selected: Bool
    let radius: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.displayScale) private var scale

    func body(content: Content) -> some View {
        let paper = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let high = contrast == .increased
        let tone = selected ? appearance.accent : appearance.edge
        let start = selected ? appearance.accentSoft : appearance.elevatedSurface
        content
            .background {
                paper.fill(appearance.surface)
                    .overlay {
                        paper.fill(LinearGradient(colors: [start, .clear], startPoint: .topLeading, endPoint: .bottomTrailing))
                    }
                    .overlay {
                        paper.strokeBorder(
                            LinearGradient(
                                colors: [tone.opacity(high ? 1 : 0.94), tone.opacity(high ? 1 : 0.52)],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            ),
                            lineWidth: high || selected ? 1.4 : max(1 / scale, 0.65)
                        )
                    }
                    .allowsHitTesting(false)
            }
            .yueMotion(value: selected)
    }
}

extension View {
    func yuePaper(_ appearance: LibraryAppearance, selected: Bool = false, radius: CGFloat = 20) -> some View {
        modifier(YuePaper(appearance: appearance, selected: selected, radius: radius))
    }
}
