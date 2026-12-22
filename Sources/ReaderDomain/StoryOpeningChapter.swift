import Foundation
import TXTCore

/// A catalog choice, never a bookmark or an offset from another book version.
public struct StoryOpeningChapter: Identifiable, Codable, Hashable, Sendable {
    public var id: Int { index }
    public let index: Int
    public let title: String
    let bookID: String
    let versionID: String
    let sourceID: String

    init(book: LibraryBook, index: Int, title: String?, sourceID: String) {
        self.index = index
        self.sourceID = sourceID
        self.bookID = book.id
        self.versionID = book.versionID
        let cleaned = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.title = cleaned.isEmpty ? "正文 \(index + 1)" : cleaned
    }
}

extension LibraryService {
    /// Read only directory entries. No reading session, no progress updates and no model work.
    public func storyOpeningChapters(for book: LibraryBook) async throws -> [StoryOpeningChapter] {
        try await validateStoryBook(book)
        switch book.format {
        case .epub:
            let package = try await verifiedOpeningPackage(book)
            return Self.epubChoices(package).enumerated().map { index, item in
                StoryOpeningChapter(book: book, index: index, title: item.title, sourceID: item.id)
            }
        case .txt:
            let budget = try ReaderStoragePolicy.budget()
            let source = try await openDerivedBook(id: book.id, budget: budget, rebuildIfNeeded: true)
            do {
                guard source.metadata.versionID == book.versionID else { throw LibraryError.changedFile }
                var result: [StoryOpeningChapter] = []
                while result.count < source.metadata.chapterCount {
                    try Task.checkCancellation()
                    let page = try await source.chapters(start: result.count, limit: min(ReadingDirectory.pageSize, budget.maximumChapterEntries))
                    guard !page.isEmpty else { throw ReadingDirectoryError.incompleteMetadata }
                    for chapter in page {
                        result.append(StoryOpeningChapter(book: book, index: result.count, title: chapter.title, sourceID: chapter.id))
                    }
                }
                await source.close()
                return result
            } catch { await source.close(); throw error }
        }
    }

    func storyChapterDigest(_ choice: StoryOpeningChapter, in book: LibraryBook) async throws -> StoryBookContextDigest {
        guard choice.bookID == book.id, choice.versionID == book.versionID, choice.index >= 0 else {
            throw LibraryError.changedFile
        }
        try await validateStoryBook(book)
        switch book.format {
        case .epub:
            let package = try await verifiedOpeningPackage(book)
            let items = Self.epubChoices(package)
            guard items.indices.contains(choice.index) else { throw StoryLaunchError.missingOpening }
            let item = items[choice.index]
            guard item.id == choice.sourceID, let nodes = try package.nodes(at: item.path) else {
                throw StoryLaunchError.missingOpening
            }
            let excerpt = try Self.epubChapterExcerpt(item, siblings: items.filter { $0.path == item.path }, nodes: nodes)
            return .init(chapterTitles: [item.title], excerpt: excerpt)
        case .txt:
            let budget = try ReaderStoragePolicy.budget()
            let source = try await openDerivedBook(id: book.id, budget: budget, rebuildIfNeeded: true)
            do {
                guard source.metadata.versionID == book.versionID, choice.index < source.metadata.chapterCount,
                      let chapter = try await source.chapters(start: choice.index, limit: 1).first,
                      chapter.id == choice.sourceID else { throw LibraryError.changedFile }
                var cursor = chapter.utf16Range.location.value
                let end = chapter.utf16Range.end.value
                var excerpt = ""
                while cursor < end && excerpt.count <= StoryOpeningText.limit {
                    try Task.checkCancellation()
                    let boundary = cursor + min(end - cursor, budget.maximumReadUTF16)
                    let next = try await source.composedStart(at: boundary)
                    guard next > cursor else { throw DerivedStorageError.budgetExceeded }
                    let range = try UTF16Range(location: UTF16Offset(cursor), length: next - cursor)
                    let fragment = try await source.text(in: range)
                    excerpt += fragment.text.prefix(StoryOpeningText.limit + 1 - excerpt.count)
                    cursor = next
                }
                await source.close()
                return .init(chapterTitles: [chapter.title].compactMap { $0 }, excerpt: excerpt)
            } catch { await source.close(); throw error }
        }
    }

    private func validateStoryBook(_ book: LibraryBook) async throws {
        try Task.checkCancellation()
        guard let current = try await store.book(id: book.id), current.versionID == book.versionID,
              current.format == book.format, current.addedAt == book.addedAt else { throw LibraryError.missingBook }
    }

    private func verifiedOpeningPackage(_ book: LibraryBook) async throws -> EPUBPackage {
        let url = try await store.epubFileURL(bookID: book.id)
        guard try EPUBResourceStore.sourceDigest(url) == book.id else { throw LibraryError.changedFile }
        let package = try await store.storedEPUBSnapshot(bookID: book.id).package
        guard package.versionID == book.versionID else { throw LibraryError.changedFile }
        return package
    }

    private static func epubChoices(_ package: EPUBPackage) -> [EPUBNavigationItem] {
        let paths = Set(package.spine)
        let items = package.navigation.filter { paths.contains($0.path) }
        if !items.isEmpty { return items }
        return package.spine.enumerated().map { index, path in
            EPUBNavigationItem(title: "正文 \(index + 1)", path: path, fragment: nil)
        }
    }

    static func epubChapterExcerpt(_ item: EPUBNavigationItem, siblings: [EPUBNavigationItem], nodes: [String]) throws -> String {
        // A shared XHTML file does not retain a fragment-to-text-node map. Require unambiguous
        // headings on both sides instead of silently including the previous or next chapter.
        func startIndex(_ target: EPUBNavigationItem) throws -> Int {
            let title = target.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let matches = nodes.indices.filter { nodes[$0].trimmingCharacters(in: .whitespacesAndNewlines) == title }
            guard !title.isEmpty, matches.count == 1, let index = matches.first else { throw StoryLaunchError.missingOpening }
            return index
        }
        var start = nodes.startIndex
        var end = nodes.endIndex
        if siblings.count > 1 {
            guard let index = siblings.firstIndex(of: item) else { throw StoryLaunchError.missingOpening }
            if item.fragment != nil || index > 0 { start = try startIndex(item) }
            if index + 1 < siblings.count { end = try startIndex(siblings[index + 1]) }
            guard start < end else { throw StoryLaunchError.missingOpening }
        } else if item.fragment != nil, let match = try? startIndex(item) {
            // A lone navigation label can abbreviate the heading. The spine item itself
            // is the available boundary when this package has no other chapter in it.
            start = match
        }
        var text = ""
        for node in nodes[start..<end] {
            try Task.checkCancellation()
            let part = node.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !part.isEmpty, part != "图片页", part != "空白页" else { continue }
            if !text.isEmpty { text.append("\n") }
            text += part.prefix(max(0, StoryOpeningText.limit + 1 - text.count))
            if text.count > StoryOpeningText.limit { break }
        }
        guard !text.isEmpty else { throw StoryLaunchError.missingOpening }
        return StoryOpeningText.bounded(text)
    }
}
