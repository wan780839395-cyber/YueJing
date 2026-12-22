import Foundation
import ReaderDomain
import SwiftUI

struct StoryOpeningAdvice: Equatable {
    let sessionID: UUID
    let opening: String
    let mode: StoryInlineImageGuidance.Mode
    let issue: StoryDirectorRouting.Issue?
    let automatic: Bool
}

/// A compact card survives a configuration sheet without stealing the composer's
/// retry button. Dismissal never schedules work.
@MainActor
struct StoryOpeningDirectorNotice: View {
    let issue: StoryDirectorRouting.Issue?
    let appearance: LibraryAppearance
    let configure: (StoryDirectorRouting.Role) -> Void
    let retry: () -> Void
    let dismiss: () -> Void

    private var canDraw: Bool {
        if case .needsConsent(_)? = issue { return true }
        return issue == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("序幕待配图", systemImage: "film")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Button(action: dismiss) {
                    Image(systemName: "xmark").frame(width: 44, height: 44)
                }
                .accessibilityLabel("稍后再说")
                .accessibilityIdentifier("story.opening.director.dismiss")
            }
            Text(issue?.message ?? "配置已就绪。你可以现在补画，或直接继续故事。")
                .font(.footnote)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
            StoryFittingRow(spacing: 12) {
                if let issue {
                    Button(issue.destination == .image ? "配置生图" : (issue.destination == .chat ? "配置主对话" : "配置导演")) { configure(issue.destination) }
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("story.opening.director.configure")
                }
                if canDraw {
                    Button("补画序幕", action: retry)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("story.opening.director.redo")
                }
            }
            .buttonStyle(.bordered)
            .tint(appearance.accent)
        }
        .foregroundStyle(appearance.foreground)
        .padding(.horizontal, 14).padding(.bottom, 10)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("story.opening.director.advice")
    }
}
