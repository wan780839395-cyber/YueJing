import SwiftUI

@MainActor
struct YueSeal: View {
    let systemImage: String
    let appearance: LibraryAppearance
    var selected: Bool = false
    var size: CGFloat = 38
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let stamp = RoundedRectangle(cornerRadius: size * 0.31, style: .continuous)
        let ink = appearance.accent
        ZStack {
            stamp.fill(selected ? ink : appearance.accentSoft)
            stamp.inset(by: size * 0.086)
                .stroke(selected ? appearance.page.opacity(0.53) : ink.opacity(0.26), lineWidth: 0.75)
                .rotationEffect(.degrees(selected && !reduceMotion ? -4 : 0))
            Image(systemName: systemImage)
                .font(.system(size: size * 0.412, weight: .semibold))
                .foregroundStyle(selected ? appearance.page : ink)
                .scaleEffect(selected && !reduceMotion ? 1.05 : 1)
        }
        .frame(width: size, height: size)
        .yueMotion(value: selected)
        .accessibilityHidden(true)
    }
}
