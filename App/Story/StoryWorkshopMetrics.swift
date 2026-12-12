import SwiftUI

/// A compact tally for checking an import, a working selection or an export.
/// Long values and larger type use rows instead of squeezing digits into pills.
@MainActor
struct StoryWorkshopMetrics: View {
    struct Item: Identifiable {
        let label: String
        let value: String
        let attention: Bool
        var id: String { label }

        init(_ label: String, _ value: String, attention: Bool = false) {
            self.label = label
            self.value = value
            self.attention = attention
        }
    }

    let appearance: LibraryAppearance
    let items: [Item]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                ForEach(items) { item in
                    VStack(spacing: 4) {
                        value(item)
                        label(item)
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 10)
                    .background(item.attention ? appearance.sealSoft : appearance.subtleSurface,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: item.label))
                    .accessibilityValue(Text(verbatim: item.value))
                }
            }
            VStack(spacing: 8) {
                ForEach(items) { item in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        label(item)
                        Spacer(minLength: 0)
                        value(item)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(12)
            .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private func value(_ item: Item) -> some View {
        Text(verbatim: item.value)
            .font(.headline.monospacedDigit())
            .foregroundStyle(item.attention ? appearance.sealAccent : appearance.accent)
    }

    private func label(_ item: Item) -> some View {
        Text(verbatim: item.label)
            .font(.caption.weight(.medium))
            .foregroundStyle(item.attention ? appearance.sealAccent : appearance.secondary)
    }
}
