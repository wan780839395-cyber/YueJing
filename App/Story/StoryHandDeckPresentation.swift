import Combine
import Foundation
import ReaderDomain
import SwiftUI

/// Keep the presentation alive with the session. Only the overlay
/// observes changes, so a tap on the deck does not rebuild the transcript or web hosts.
@MainActor
final class StoryHandDeckOwner: ObservableObject {
    let presentation = StoryHandDeckPresentation()
}

@MainActor
final class StoryHandDeckPresentation: ObservableObject {
    @Published private(set) var sessionID: UUID?

    func present(_ id: UUID) {
        if sessionID != id { sessionID = id }
    }

    func dismiss() {
        if sessionID != nil { sessionID = nil }
    }
}

@MainActor
struct StoryHandDeckLayer: ViewModifier {
    @ObservedObject var presentation: StoryHandDeckPresentation
    let session: StorySession
    let isAvailable: Bool
    let appearance: LibraryAppearance
    let style: StoryResolvedStyle
    let turns: [StoryTurn]
    let onCallCharacter: (String) -> Void
    let onOpenProfileEditor: () -> Void
    let onOpenVisualManager: () -> Void
    let onReturnToStage: () -> Void
    var onJumpToTurn: ((Int) -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let visible = isAvailable && presentation.sessionID == session.id
        content
            .allowsHitTesting(!visible)
            .accessibilityHidden(visible)
            .overlay {
                ZStack {
                    if visible {
                        StoryHandFanCharacterDeckOverlay(
                            session: session,
                            appearance: LibraryAppearance(colorScheme: .dark, appAppearance: appearance.appAppearance),
                            style: style, turns: turns,
                            onCallCharacter: onCallCharacter,
                            onOpenProfileEditor: onOpenProfileEditor,
                            onOpenVisualManager: onOpenVisualManager,
                            onDismiss: { presentation.dismiss() }, onJumpToTurn: onJumpToTurn
                        )
                        .id(session.profile?.cast?.personaID ?? session.id)
                        .environment(\.colorScheme, .dark)
                        .transition(.opacity)
                    }
                }
                .allowsHitTesting(visible)
                .accessibilityHidden(!visible)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: visible)
            }
            .onChange(of: visible) { shown in
                if !shown && isAvailable && presentation.sessionID == nil { onReturnToStage() }
            }
    }
}
