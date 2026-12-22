import Foundation
import Testing
@testable import ReaderDomain
@testable import YueJing

@MainActor
struct LibraryShelfNavigationTests {
    @Test func filterResetKeepsStableOrderAndDoesNotRewriteProgress() {
        func book(_ id: String, _ name: String, _ time: Double, format: LibraryBookFormat = .txt) -> LibraryBook {
            LibraryBook(id: id, title: name, encodingRaw: "utf8", versionID: id + "-v1", byteCount: 50,
                        utf16Count: 30, addedAt: time, format: format)
        }
        var read = book("one", "Zebra", 10)
        read.lastReadAt = 100
        let books = [read, book("two", "Apple", 40, format: .epub), book("three", "Apple", 40),
                     book("four", "Banana", 60)]
        var query = LibraryShelfQuery(order: .unread)
        #expect(query.results(in: books).map(\.id) == ["two", "three", "four", "one"])
        query.order = .newest
        query.title = " Apple "
        query.format = .txt
        #expect(query.results(in: books).map(\.id) == ["three"])
        query.clearFilters()
        #expect(query.order == .newest && !query.isFiltering)
        #expect(query.results(in: books).map(\.id) == ["four", "two", "three", "one"])
        query.order = .title
        #expect(query.results(in: books).map(\.id) == ["two", "three", "four", "one"])
        query.order = .library
        query.title = "   \n "
        #expect(!query.isFiltering && query.results(in: books) == books)
        #expect(books[0].lastReadAt == 100 && books[1].lastReadAt == nil)
    }

    @Test func storyLobbyRejectsCompetingTapsAndObsoleteDismissAfterReopening() throws {
        var navigation = LibraryPlannedNavigation()
        let busy = navigation.begin(.aiStory, allowed: false)
        #expect(!busy && !navigation.isActive)
        let started = navigation.begin(.aiStory)
        #expect(started && navigation.displayedFeature == .aiStory)
        let route = try #require(navigation.activeRoute)
        let second = navigation.begin(.aiStory)
        let competing = navigation.begin(.comics)
        let stale = navigation.end(id: UUID())
        #expect(!second && !competing && !stale)
        #expect(navigation.activeRoute == route && route.feature == .aiStory)
        let ended = navigation.end(id: route.id)
        let launched = navigation.begin(.aiStory)
        let reopened = try #require(navigation.activeRoute)
        #expect(ended && launched && reopened.id != route.id && reopened.feature == .aiStory)
        let obsolete = navigation.end(id: route.id)
        #expect(!obsolete && navigation.activeRoute == reopened)
    }
}
