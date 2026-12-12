import ReaderDomain
import SwiftUI

/// Preview the target paper and ink even when the settings panel itself uses a different theme.
@MainActor
struct ReaderThemeSample: View {
    let theme: ReaderTheme
    let selected: Bool
    let appearance: ReaderToolAppearance
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let ink = Color(uiColor: theme.foreground)
        let paper = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text("阅")
                    .font(.system(.headline, design: .serif))
                    .foregroundStyle(ink)
                Spacer(minLength: 0)
                Image(systemName: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(ink)
                    .scaleEffect(selected || reduceMotion ? 1 : 0.72)
                    .opacity(selected ? 1 : 0)
                    .animation(reduceMotion ? nil : ReaderMotion.selectionFeedback, value: selected)
                    .transaction { if reduceMotion { $0.animation = nil } }
            }
            VStack(alignment: .leading, spacing: 3) {
                Capsule().fill(ink.opacity(0.36)).frame(height: 2.5)
                Capsule().fill(ink.opacity(0.22)).frame(width: 34, height: 2.5)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .background(Color(uiColor: theme.background), in: paper)
        .overlay {
            paper.strokeBorder(selected ? appearance.accent : appearance.edge.opacity(0.85),
                               lineWidth: selected ? 1.6 : 0.65)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
