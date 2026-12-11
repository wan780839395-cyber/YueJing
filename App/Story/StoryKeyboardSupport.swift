import SwiftUI
import UIKit

/// Single entry point for resigning the first responder so every Story editor dismisses the keyboard the same way.
@MainActor
enum StoryKeyboard {
    static func dismiss() {
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
    }
}

private struct StoryKeyboardDismissModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("收起键盘") {
                        StoryKeyboard.dismiss()
                    }
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("story.keyboard.dismiss")
                }
            }
    }
}

extension View {
    /// Adds interactive scroll-to-dismiss plus one clear「收起键盘」button on the keyboard accessory bar.
    /// Apply at most once per navigation page (never to both a host and its embedded child).
    func storyKeyboardDismissible() -> some View {
        modifier(StoryKeyboardDismissModifier())
    }
}
