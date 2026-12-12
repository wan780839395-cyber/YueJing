import Foundation
import Testing
import XCTest
@testable import YueJing

@MainActor
struct StoryPluginOriginTests {
    @Test func extensionIDIsNotACardGrantAndHostIDsCannotCollide() {
        typealias Input = StoryPersistentWebHost.PluginInput
        let external = Input(id: "card-script::a", name: "outside", source: "x", usesBrowserNetworkHook: false)
        var occupied = Set([external.id])
        let first = Input.cardID("a", occupied: &occupied)
        let second = Input.cardID("a", occupied: &occupied)
        let card = Input(id: first, name: "card", source: "x", usesBrowserNetworkHook: false, isCardScript: true)
        #expect(!external.isCardScript && card.isCardScript)
        #expect(first != external.id && first != second && occupied.count == 3)
    }
}
