import SwiftUI

/// Keep native list recycling, navigation and disclosure behavior in import reviews.
@MainActor
struct StoryWorkshopReviewList<Content: View>: View {
    @AppStorage(AppAppearance.storageKey) private var rawAppearance = AppAppearance.ink.rawValue
    @Environment(\.colorScheme) private var scheme
    private let content: (LibraryAppearance) -> Content

    init(@ViewBuilder content: @escaping (LibraryAppearance) -> Content) {
        self.content = content
    }

    var body: some View {
        let style = LibraryAppearance(colorScheme: scheme, appAppearance: .restored(from: rawAppearance))
        List { content(style) }
            .listStyle(.insetGrouped)
            .scrollDismissesKeyboard(.interactively)
            .scrollContentBackground(.hidden)
            .background(style.page.ignoresSafeArea())
            .tint(style.accent)
            .toolbarBackground(style.page, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(style.controlColorScheme, for: .navigationBar)
            .environment(\.colorScheme, style.controlColorScheme)
    }
}
