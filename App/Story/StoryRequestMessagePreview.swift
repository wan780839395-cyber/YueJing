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
                let labels = message.sources.map(\.label).joined(separator: " · ")
                if StoryLongTextDisclosure.needsPreview(labels) {
                    StoryLongTextDisclosure(title: "消息 \(index + 1) 的来源", text: labels)
                } else {
                    Text(verbatim: labels)
                        .font(.caption).foregroundStyle(appearance.secondary).textSelection(.enabled)
                }
            }
            StoryLongTextDisclosure(title: "消息 \(index + 1)", text: message.content)
                .foregroundStyle(appearance.foreground)
                .tint(appearance.accent)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .yuePaper(appearance, radius: 16)
        .accessibilityIdentifier("story.genConfirm.message.\(index)")
    }

    private var measurement: String {
        let count = message.content.count
        guard let estimatedTokens else { return "\(count) 字" }
        return "\(count) 字 · 约 \(estimatedTokens) tokens"
    }
}
