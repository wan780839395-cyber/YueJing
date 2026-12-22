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

/// Resolves the app's unified management appearance (`LibraryAppearance`) for Story sheets
/// that do not take an explicit `appearance` parameter, preserving full theme & color-scheme cohesion.
@MainActor
struct StoryAutoAppearanceReader<Content: View>: View {
    @AppStorage(AppAppearance.storageKey) private var rawAppearance = AppAppearance.ink.rawValue
    @Environment(\.colorScheme) private var scheme
    private let content: (LibraryAppearance) -> Content

    init(@ViewBuilder content: @escaping (LibraryAppearance) -> Content) {
        self.content = content
    }

    var body: some View {
        let appearance = LibraryAppearance(colorScheme: scheme, appAppearance: .restored(from: rawAppearance))
        content(appearance)
    }
}

@MainActor
private struct StoryAutoToolSurfaceModifier: ViewModifier {
    @AppStorage(AppAppearance.storageKey) private var rawAppearance = AppAppearance.ink.rawValue
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let appearance = LibraryAppearance(colorScheme: scheme, appAppearance: .restored(from: rawAppearance))
        content.storyToolSurface(appearance)
    }
}

@MainActor
private struct StoryAutoSheetChromeModifier: ViewModifier {
    @AppStorage(AppAppearance.storageKey) private var rawAppearance = AppAppearance.ink.rawValue
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let appearance = LibraryAppearance(colorScheme: scheme, appAppearance: .restored(from: rawAppearance))
        content.storySheetChrome(appearance)
    }
}

extension View {
    /// Unified modal sheet chrome matching the active management theme & color scheme.
    @MainActor
    func storySheetChrome(_ appearance: LibraryAppearance) -> some View {
        self
            .tint(appearance.accent)
            .preferredColorScheme(appearance.controlColorScheme)
    }

    /// Auto-resolving variant of `storyToolSurface(_:)` for sheets without an explicit `appearance` parameter.
    @MainActor
    func storyAutoToolSurface() -> some View {
        modifier(StoryAutoToolSurfaceModifier())
    }

    /// Auto-resolving variant of `storySheetChrome(_:)` for sheets without an explicit `appearance` parameter.
    @MainActor
    func storyAutoSheetChrome() -> some View {
        modifier(StoryAutoSheetChromeModifier())
    }
}
