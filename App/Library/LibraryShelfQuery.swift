import Foundation
import ReaderDomain

/// Ordering and filters apply only to the current shelf view. Never persist
/// an artificial last-read date or change which book owns the saved progress.
struct LibraryShelfQuery {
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
