import ReaderDomain
import SwiftUI

/// Only pages through the current speaker's available card greetings. The text
/// stays a preview until the existing launch form is committed.
@MainActor
struct StoryGreetingPreview: View {
    let appearance: LibraryAppearance
    let speaker: String
    let text: String
    let options: [StoryGreeting]
    @Binding var selection: String

    private var current: Int? {
        selection == "automatic" ? options.indices.first : options.firstIndex { $0.id == selection }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 9) {
                Image(systemName: "quote.opening").foregroundStyle(appearance.accent).accessibilityHidden(true)
                Text(speaker).font(LibraryAppearance.bookTitleFont)
            }
            ZStack(alignment: .topLeading) {
                Text(verbatim: text)
                    .font(.system(.body, design: .serif))
                    .lineSpacing(5)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .yueRevealTransition()
                    .id(selection)
                    .accessibilityIdentifier("story.cast.greetingPreview")
            }
            .yueMotion(value: selection)
            if options.count > 1, let current {
                Divider()
                HStack(spacing: 6) {
                    stepButton(-1, from: current)
                    VStack(spacing: 2) {
                        Text(options[current].title)
                            .font(.footnote.weight(.medium))
                            .multilineTextAlignment(.center)
                        Text("\(current + 1) / \(options.count)")
                            .font(.caption.monospacedDigit()).foregroundStyle(appearance.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .combine)
                    stepButton(1, from: current)
                }
            }
        }
        .foregroundStyle(appearance.foreground)
        .padding(.vertical, 6)
    }

    private func stepButton(_ offset: Int, from index: Int) -> some View {
        let previous = offset < 0
        let destination = index + offset
        return Button {
            guard options.indices.contains(destination) else { return }
            StoryHaptics.selection()
            selection = options[destination].id
        } label: {
            Image(systemName: previous ? "chevron.left" : "chevron.right")
                .font(.system(.body, design: .rounded).weight(.semibold))
                .foregroundStyle(appearance.accent)
                .frame(width: 44, height: 44)
                .background(appearance.accentSoft, in: Circle())
        }
        .buttonStyle(YuePressStyle())
        .disabled(!options.indices.contains(destination))
        .accessibilityLabel(previous ? "上一条开场" : "下一条开场")
        .accessibilityIdentifier(previous ? "story.cast.greeting.previous" : "story.cast.greeting.next")
    }
}
