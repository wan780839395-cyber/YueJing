import SwiftUI

@MainActor
struct YueSectionTitle: View {
    let title: String
    var detail: String? = nil
    let appearance: LibraryAppearance

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 9) {
                Capsule().fill(appearance.accent).frame(width: 3, height: 16).accessibilityHidden(true)
                Text(title)
                    .font(LibraryAppearance.sectionTitleFont)
                    .foregroundStyle(appearance.foreground)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .textCase(nil)
    }
}
