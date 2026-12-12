import SwiftUI

@MainActor
struct StoryLaunchChoice: View {
    let appearance: LibraryAppearance
    let title: String
    let detail: String
    let symbol: String
    var featured = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                YueSeal(systemImage: symbol, appearance: appearance, selected: featured, size: featured ? 42 : 34)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(featured ? LibraryAppearance.bookTitleFont : .subheadline.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                    Text(detail).font(.caption).foregroundStyle(appearance.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
                Spacer(minLength: 0)
                if featured {
                    Image(systemName: "chevron.right")
                        .font(.caption.bold()).foregroundStyle(appearance.accent)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, featured ? 16 : 12)
            .padding(.vertical, featured ? 16 : 12)
            .frame(maxWidth: .infinity, minHeight: 68, alignment: .leading)
            .yuePaper(appearance, selected: featured, radius: 18)
        }
        .buttonStyle(YuePressStyle())
    }
}
