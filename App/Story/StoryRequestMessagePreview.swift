import ReaderDomain
import SwiftUI

/// Keep expansion state local. Reviewing one message should not lay out every
/// other message or regenerate the wire-format preview.
@MainActor
struct StoryRequestMessagePreview: View {
    let appearance: LibraryAppearance
    let index: Int
    let message: StoryModelMessage
    let estimatedTokens: Int?
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            StoryFittingRow {
                HStack(spacing: 8) {
                    Text("#\(index + 1)").font(.caption.monospacedDigit())
                    Text(verbatim: message.role)
                        .font(.caption.weight(.semibold)).foregroundStyle(appearance.accent)
                        .padding(.horizontal, 9).padding(.vertical, 4)
                        .background(appearance.accentSoft, in: Capsule())
                }
                Text(measurement)
                    .font(.caption.monospacedDigit())
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .foregroundStyle(appearance.secondary)
            if !message.sources.isEmpty {
                Text(verbatim: message.sources.map(\.label).joined(separator: " · "))
                    .font(.caption).foregroundStyle(appearance.secondary).textSelection(.enabled)
            }
            DisclosureGroup(isExpanded: $expanded) {
                if expanded {
                    prose.textSelection(.enabled).padding(.vertical, 6).yueRevealTransition()
                }
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    if !expanded { prose.lineLimit(3) }
                    Text(expanded ? "收起" : "展开查看全文")
                        .font(.caption.weight(.semibold)).foregroundStyle(appearance.accent)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .yuePaper(appearance, selected: expanded, radius: 16)
        .accessibilityIdentifier("story.genConfirm.message.\(index)")
    }

    private var prose: some View {
        Text(verbatim: message.content)
            .font(.footnote)
            .lineSpacing(4)
            .foregroundStyle(appearance.foreground)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var measurement: String {
        let count = message.content.count
        guard let estimatedTokens else { return "\(count) 字" }
        return "\(count) 字 · 约 \(estimatedTokens) tokens"
    }
}
