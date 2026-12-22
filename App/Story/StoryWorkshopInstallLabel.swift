import SwiftUI

/// Visible file types distinguish an assistant JSON from a ZIP extension,
/// a single script and a dependency that supplies browser exports.
@MainActor
struct StoryWorkshopInstallLabel: View {
    let title: String
    let detail: String
    let symbol: String
    let appearance: LibraryAppearance
    var fullWidth = false
    var accented = false

    var body: some View {
        let layout = fullWidth
            ? AnyLayout(HStackLayout(alignment: .center, spacing: 12))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
        layout {
            YueSeal(systemImage: symbol, appearance: appearance, selected: accented, size: 34)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                Text(verbatim: detail)
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            if fullWidth {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.secondary)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .padding(14)
        .yuePaper(appearance, selected: accented, radius: 16)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
