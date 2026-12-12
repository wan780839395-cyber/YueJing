import Foundation
import GRDB

/// An explicit, local rehearsal for giving an independent conversation a book
/// as a new source. It never starts a reading session or uses a model.
public struct StoryBookConnectionPreview: Sendable {
    public let book: LibraryBook
    public let chapter: StoryOpeningChapter?
    public let excerpt: String
    public let turnCount: Int
    let session: StorySession
    let revision: Int
}

extension LibraryService {
    private func connectionExcerpt(book: LibraryBook, chapter: StoryOpeningChapter?) async throws -> String {
        let raw: String
        if let chapter { raw = try await storyChapterDigest(chapter, in: book).excerpt }
        else { raw = try await storyOpening(for: book) }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw StoryLaunchError.missingOpening }
        return value
    }

    public func previewStoryBookConnection(session: StorySession, turns: [StoryTurn], book: LibraryBook,
                                            chapter: StoryOpeningChapter?) async throws -> StoryBookConnectionPreview {
        guard session.isStandalone else { throw StoryTurnError.unavailableSession }
        let excerpt = try await connectionExcerpt(book: book, chapter: chapter)
        try Task.checkCancellation()
        let snapshot = try await store.storyGenerationHistory(for: session)
        guard snapshot.turns == turns else { throw StoryTurnError.staleCount }
        return .init(book: book, chapter: chapter, excerpt: excerpt, turnCount: turns.count,
                     session: session, revision: snapshot.revision)
    }

    /// A book relationship belongs to the new branch. It is not a change to
    /// the selected assistant swipe or the independent conversation.
    public func connectStoryBook(_ preview: StoryBookConnectionPreview, pureTavern: Bool,
                                 references: StoryReferenceSettings = .init(scope: .openingOnly)) async throws -> StorySession {
        let key = preview.session.id
        try Task.checkCancellation()
        guard activeStoryGenerations.insert(key).inserted else { throw StoryGenerationError.busy }
        defer { activeStoryGenerations.remove(key) }
        let current = try await connectionExcerpt(book: preview.book, chapter: preview.chapter)
        guard current.utf8.elementsEqual(preview.excerpt.utf8) else { throw LibraryError.changedFile }
        let connection = StoryBookConnection(preview: preview, pure: pureTavern, references: references)
        try Task.checkCancellation()
        return try await store.forkStory(sessionID: key, after: preview.turnCount, expectedCount: preview.turnCount,
                                         connection: connection)
    }
}

struct StoryBookConnection: Sendable {
    let preview: StoryBookConnectionPreview
    let pure: Bool
    private let references: StoryReferenceSettings
    private let legacyPersona = UUID()
    private let legacyMember = UUID()

    init(preview: StoryBookConnectionPreview, pure: Bool, references: StoryReferenceSettings) {
        self.preview = preview
        self.pure = pure
        self.references = pure ? .init(scope: .openingOnly) : references
    }

    func attach(from parent: UUID, to child: UUID, through sequence: Int, in db: Database) throws {
        let book = preview.book
        guard preview.session.id == parent, preview.session.isStandalone, sequence == preview.turnCount,
              try Int.fetchOne(db, sql: """
                SELECT historyRevision FROM storySessions WHERE id=? AND bookID IS NULL AND versionID IS NULL
                """, arguments: [parent.uuidString]) == preview.revision else { throw StoryTurnError.staleCount }
        guard let latest = try LibraryBook.fetchOne(db, key: book.id), latest.versionID == book.versionID,
              latest.addedAt == book.addedAt, latest.format == book.format else { throw LibraryError.missingBook }
        try db.execute(sql: """
            UPDATE storySessions SET bookID=?, versionID=?, bookTitle=?, opening=?
            WHERE id=? AND parentSessionID=? AND bookID IS NULL AND versionID IS NULL
            """, arguments: [book.id, book.versionID, latest.title, preview.excerpt, child.uuidString, parent.uuidString])
        guard db.changesCount == 1 else { throw StoryTurnError.staleCount }
    }

    /// Reuse the existing persona, cast and character knowledge of each frame.
    /// Never seed new world-book facts from text the player didn't preview.
    func adapt(_ state: inout StoryTimelineState) throws {
        let profile = try state.profileJSON.map { try JSONDecoder().decode(StoryCharacterProfile.self, from: Data($0.utf8)) }
            ?? StoryCharacterProfile()
        var cast: StoryCast
        if let previous = profile.cast { cast = previous }
        else {
            // One stable identity per legacy branch. Never backfill a new roster
            // or its private knowledge into an older frame without a cast.
            cast = StoryCast(playerName: state.roleName)
            cast.personas = [.init(id: legacyPersona, name: state.roleName, usesCharacterProfile: true)]
            cast.personaID = legacyPersona
            if let card = profile.tavernCard { cast.add(.init(id: legacyMember, card: card)) }
            cast.rememberOpeningIdentities()
        }
        cast.isPureTavern = pure
        cast.openingChapter = preview.chapter
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        state.profileJSON = String(decoding: try encoder.encode(cast.applying(to: profile)), as: UTF8.self)
        state.projection.divergence.references = references
    }
}
