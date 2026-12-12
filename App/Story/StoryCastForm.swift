import SwiftUI

/// The theater and the card library present these forms independently.
/// Resolve the same management palette even when the presenting page has its own scene theme.
@MainActor
struct StoryCastForm<Content: View>: View {
    @AppStorage(AppAppearance.storageKey) private var rawAppearance = AppAppearance.ink.rawValue
    @Environment(\.colorScheme) private var scheme
    private let content: (LibraryAppearance) -> Content

    init(@ViewBuilder content: @escaping (LibraryAppearance) -> Content) {
        self.content = content
    }

    var body: some View {
        let style = LibraryAppearance(colorScheme: scheme, appAppearance: .restored(from: rawAppearance))
        Form {
            content(style)
        }
        .scrollContentBackground(.hidden)
        .background {
            style.page.ignoresSafeArea()
            StoryPaperSurface(dark: style.isDarkSurface, tint: style.accent).ignoresSafeArea()
        }
        .tint(style.accent)
        .toolbarBackground(style.page, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(style.controlColorScheme, for: .navigationBar)
        .environment(\.colorScheme, style.controlColorScheme)
        .scrollDismissesKeyboard(.interactively)
    }
}
