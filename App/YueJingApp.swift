import SwiftUI

@main
@MainActor
struct YueJingApp: App {
    var body: some Scene {
        WindowGroup {
            #if DEBUG && targetEnvironment(simulator)
            if EPUBFontPickerUITestFixture.isRequested {
                EPUBFontPickerUITestFixture()
            } else if let defaults = ReadingUITestFixture.appearanceDefaults {
                ContentView().defaultAppStorage(defaults)
            } else {
                ContentView()
            }
            #else
            ContentView()
            #endif
        }
    }
}
