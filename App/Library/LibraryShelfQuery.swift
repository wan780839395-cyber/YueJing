import Foundation
import ReaderDomain

/// Ordering and filters apply only to the current shelf view. Never persist
/// an artificial last-read date or change which book owns the saved progress.
struct LibraryShelfQuery: Equatable {
    enum Order: String, CaseIterable {
        case library, newest, unread, title
        var title: String {
            switch self {
            case .library: "书架顺序"
            case .newest: "最近导入"
            case .unread: "未读在前"
            case .title: "按书名"
            }
        }
    }

    var order: Order = .library
    var title = ""
    var format: LibraryShelfFormatFilter = .all

    var isFiltering: Bool { format != .all || title.contains { !$0.isWhitespace } }

    mutating func clearFilters() {
        title = ""
        format = .all
    }

    func results(in books: [LibraryBook]) -> [LibraryBook] {
        let needle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = isFiltering ? books.filter { book in
            (format == .all || format.rawValue == book.format.rawValue) &&
                (needle.isEmpty || book.title.localizedStandardContains(needle))
        } : books
        switch order {
        case .library: return matches
        case .newest: return matches.sorted { $0.addedAt > $1.addedAt }
        case .unread: return matches.sorted { $0.lastReadAt == nil && $1.lastReadAt != nil }
        case .title: return matches.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        }
    }
}

/// A new index belongs to exactly one value of the library. A notice change,
/// layout toggle or cover completion can reuse the same localized query.
@MainActor
final class LibraryShelfIndex {
    let books: [LibraryBook]
    let txtCount: Int
    let titleCounts: [String: Int]
    private var cached: (query: LibraryShelfQuery, locale: Locale, books: [LibraryBook])?

    nonisolated init(books: [LibraryBook]) {
        var counts: [String: Int] = [:]
        var txt = 0
        for book in books {
            counts[book.title, default: 0] += 1
            if book.format == .txt { txt += 1 }
        }
        self.books = books
        txtCount = txt
        titleCounts = counts
    }

    nonisolated static func replacement(for previous: [LibraryBook], with books: [LibraryBook]) async -> LibraryShelfIndex? {
        previous == books ? nil : LibraryShelfIndex(books: books)
    }

    func results(for query: LibraryShelfQuery) -> [LibraryBook] {
        if query.order == .library && !query.isFiltering { return books }
        let locale = Locale.current
        if let cached, cached.query == query && cached.locale == locale { return cached.books }
        let visible = query.results(in: books)
        cached = (query, locale, visible)
        return visible
    }
}
