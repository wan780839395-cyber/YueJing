import Foundation
import GRDB

/// SQLite and managed-file commits are serialized here, independently of UI cancellation tasks.
public actor LibraryStore {
    private enum Ticket { case open, cancelled, committed(ImportReceipt) }
    private let queue: DatabaseQueue
    private let root: URL
    private var tickets: [UUID: Ticket] = [:]
    private var closedSessions: Set<String> = []
    private var derivedBuilds: [String: String] = [:]
    private var derivedReservations: [String: Int] = [:]
    private var derivedLeases: [UUID: DerivedPackPin] = [:]
    private var readerOpens: [String: UUID] = [:]
    private var readerPreferenceSequences: [String: Int64] = [:]
    private var epubSessions: [String: (package: EPUBPackage, token: EPUBNavigationToken?, ready: Bool)] = [:]

    public init(root suppliedRoot: URL) throws {
        guard suppliedRoot.isFileURL else { throw LibraryError.notRegularFile }
        let files = FileManager.default
        try files.createDirectory(at: suppliedRoot, withIntermediateDirectories: true)
        try EPUBReadyArtifact.requireDirectory(suppliedRoot)
        // Stable spelling for lease keys (e.g. /var and /private/var) under the trusted library root.
        let root = suppliedRoot.resolvingSymlinksInPath().standardizedFileURL
        self.root = root
        try files.createDirectory(at: root.appendingPathComponent("Books"), withIntermediateDirectories: true)
        try files.createDirectory(at: root.appendingPathComponent("Imports"), withIntermediateDirectories: true)
        try EPUBReadyArtifact.requireDirectory(root.appendingPathComponent("Books"))
        try EPUBReadyArtifact.requireDirectory(root.appendingPathComponent("Imports"))
        queue = try DatabaseQueue(path: root.appendingPathComponent("library.sqlite").path)
        try LibrarySchema.migrator().migrate(queue)
        try queue.write { db in try db.execute(sql: "UPDATE books SET activeSession = NULL") }
        // Reconcile only recognized app-owned artifacts, and only after the database opened successfully.
        let bookIDs = try queue.read { db in Set(try String.fetchAll(db, sql: "SELECT id FROM books")) }
        for url in try files.contentsOfDirectory(at: root.appendingPathComponent("Books"), includingPropertiesForKeys: nil) {
            let id = url.deletingPathExtension().lastPathComponent
            if ["txt", "epub"].contains(url.pathExtension), Self.isBookID(id), !bookIDs.contains(id),
               (try? ManagedFile.exists(url, as: .typeRegular)) == true { try? files.removeItem(at: url) }
        }
        for url in try files.contentsOfDirectory(at: root.appendingPathComponent("Imports"), includingPropertiesForKeys: nil) {
            if ["txt", "epub", "epubwork"].contains(url.pathExtension), UUID(uuidString: url.deletingPathExtension().lastPathComponent) != nil {
                try files.removeItem(at: url)
            }
        }
    }

    public func storyPresets() throws -> [StoryPresetSummary] {
        try StoryPresetRows.protect { try queue.read { db in try StoryPresetRows.list(db) } }
    }

    public func storyPreset(id: String) throws -> StoryPresetVersion {
        try StoryPresetRows.protect { try queue.read { db in try StoryPresetRows.read(id, in: db) } }
    }

    func saveStoryPreset(_ value: StoryPresetVersion) throws -> StoryPresetVersion {
        try StoryPresetRows.protect { try queue.write { db in try StoryPresetRows.insert(value, in: db) } }
    }

    func updateStoryPreset(_ version: StoryPresetVersion) throws -> StoryPresetVersion {
        try StoryPresetRows.protect { try queue.write { db in try StoryPresetRows.update(version, in: db) } }
    }

    public func updateStoryPresetEntryEnabled(presetID: String, identifier: String, enabled: Bool) async throws -> StoryPresetVersion {
        try StoryPresetRows.protect {
            try queue.write { db in
                var preset = try StoryPresetRows.read(presetID, in: db)
                guard let index = preset.entries.firstIndex(where: { $0.identifier.utf8.elementsEqual(identifier.utf8) })
                else { throw StoryPresetStorageError.unavailable }
                let entry = preset.entries[index]
                preset.entries[index] = .init(identifier: entry.identifier, name: entry.name, role: entry.role,
                    enabled: enabled, content: entry.content, isHistory: entry.isHistory, injectionPosition: entry.injectionPosition,
                    injectionDepth: entry.injectionDepth, injectionOrder: entry.injectionOrder, isBuiltinSlot: entry.isBuiltinSlot, injectionTriggers: entry.injectionTriggers)
                return try StoryPresetRows.update(preset, in: db)
            }
        }
    }

    func deleteStoryPreset(id: String) throws {
        try StoryPresetRows.protect { try queue.write { db in try StoryPresetRows.delete(id, in: db) } }
    }

    func updateStoryOpening(sessionID: UUID, customOpening: String?) throws -> StorySession {
        try updateStoryProfileAndOpening(sessionID: sessionID, profile: nil, customOpening: customOpening)
    }

    /// A nil profile edits only the prologue; never erase an existing character dossier implicitly.
    public func updateStoryProfileAndOpening(sessionID: UUID, profile: StoryCharacterProfile?, customOpening: String?) throws -> StorySession {
        try queue.write { db in
            let json = try profile.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
            try db.execute(sql: "UPDATE storySessions SET profileJSON=COALESCE(?,profileJSON), customOpening=? WHERE id=?",
                           arguments: [json, customOpening, sessionID.uuidString])
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM storySessions WHERE id=?", arguments: [sessionID.uuidString]) else {
                throw StoryTurnError.unavailableSession
            }
            return try StoryRows.decode(row)
        }
    }

    public func updateStoryProfile(sessionID: UUID, profile: StoryCharacterProfile?) throws -> StorySession {
        try queue.write { db in
            let json = try profile.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
            try db.execute(sql: "UPDATE storySessions SET profileJSON=? WHERE id=?",
                           arguments: [json, sessionID.uuidString])
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM storySessions WHERE id=?", arguments: [sessionID.uuidString]) else {
                throw StoryTurnError.unavailableSession
            }
            return try StoryRows.decode(row)
        }
    }

    public func storySessions() throws -> [StorySession] {
        try queue.read { db in try StoryRows.list(in: db) }
    }

    /// One metadata-only read for the story shelf, including sessions without any turns.
    public func storyLatestSequences() throws -> [UUID: Int] {
        try queue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT s.id, COALESCE(MAX(t.sequence), 0) AS latest
                FROM storySessions s LEFT JOIN storyTurns t ON t.sessionID = s.id
                GROUP BY s.id
                """)
            var result: [UUID: Int] = [:]
            for row in rows {
                let raw: String = row["id"]
                if let id = UUID(uuidString: raw) { result[id] = row["latest"] as Int }
            }
            return result
        }
    }

    /// A confirmed branch deletion is idempotent. Its turns and model origins cascade;
    /// its source book, reader position, sibling branches and shared preset are not owned here.
    public func deleteStorySession(id: UUID) throws {
        try queue.write { db in
            try Task.checkCancellation()
            try db.execute(sql: "DELETE FROM storySessions WHERE id = ?", arguments: [id.uuidString])
        }
        StoryHostPromptInjectionStore.save([], sessionID: id)
    }

    func forkStory(sessionID: UUID, after sequence: Int, expectedCount: Int) throws -> StorySession {
        let fork = try StoryTurnError.protect {
            try queue.write { db in
                try StoryForkRows.fork(sessionID: sessionID, after: sequence, expectedCount: expectedCount, in: db)
            }
        }
        StoryContinuityLedgerStore.clone(from: sessionID, to: fork.id, maxTurnIndex: sequence)
        StoryHostPromptInjectionStore.clone(from: sessionID, to: fork.id)
        StoryCustomScheduledTaskStore.cloneCharacterTasks(from: sessionID, to: fork.id)
        StoryCharacterVisualStore.clone(from: sessionID, to: fork.id, maxTurnIndex: sequence)
        return fork
    }

    func commitStory(_ session: StorySession, for book: LibraryBook, initialEntries: [StoryWorldBookEntry] = []) throws {
        try queue.write { db in
            try StoryRows.insert(session, for: book, in: db)
            for entry in initialEntries {
                try Task.checkCancellation()
                try StoryWorldBookRecord(entry: entry, sessionID: session.id).insert(db)
            }
        }
    }

    public func books() throws -> [LibraryBook] {
        try queue.read { db in try LibraryBook.fetchAll(db, sql: "SELECT * FROM books ORDER BY COALESCE(lastReadAt, addedAt) DESC, id") }
    }

    /// Decorative shelf phase, never a restore coordinate. Do not acquire a reader/session.
    public func shelfReadingFraction(for requested: LibraryBook) throws -> Double? {
        let readyRoot = epubReadyURL()
        return try queue.read { db in
            guard let book = try LibraryBook.fetchOne(db, key: requested.id), book.versionID == requested.versionID,
                  book.addedAt == requested.addedAt, book.format == requested.format else { return nil }
            switch book.format {
            case .txt:
                guard book.byteCount > 0, let row = try ProgressRow.fetchOne(db, key: book.id),
                      let anchor = row.anchor(matching: book) else { return nil }
                return Double(anchor.rawByteOffset) / Double(book.byteCount)
            case .epub:
                guard let row = try Self.epubProgressRow(db, bookID: book.id) else { return nil }
                let package = try Self.epubSnapshot(in: db, book: book, readyRoot: readyRoot, reusing: nil).package
                guard let position = try Self.checkedEPUBProgress(row, in: package), package.spine.count > 1,
                      let chapter = package.spine.firstIndex(of: position.path) else { return nil }
                // Reading-order phase, not page/word percentage; single-spine stays unmarked.
                return Double(chapter) / Double(package.spine.count)
            }
        }
    }

    public func book(id: String) throws -> LibraryBook? {
        try queue.read { db in try LibraryBook.fetchOne(db, key: id) }
    }

    public func fileURL(bookID: String) throws -> URL {
        guard Self.isBookID(bookID) else { throw LibraryError.missingBook }
        return root.appendingPathComponent("Books").appendingPathComponent(bookID + ".txt")
    }

    public func stagingURL(ticket: UUID) -> URL {
        root.appendingPathComponent("Imports").appendingPathComponent(ticket.uuidString + ".txt")
    }

    public func beginImport(_ id: UUID) throws {
        if case .cancelled? = tickets[id] { throw CancellationError() }
        if tickets[id] == nil { tickets[id] = .open }
    }

    public func cancelImport(_ id: UUID) -> ImportCancellation {
        if case .committed(let receipt)? = tickets[id] { return .alreadyCommitted(receipt) }
        tickets[id] = .cancelled
        return .cancelled
    }

    /// No await within the decision/rename/transaction: cancellation and commit have one serial winner.
    public func commitImport(ticket: UUID, proposed: LibraryBook) throws -> ImportReceipt {
        try commitTXT(ticket: ticket, proposed: proposed, duplicateOnly: false)
    }

    func commitTXT(ticket: UUID, proposed: LibraryBook, duplicateOnly: Bool) throws -> ImportReceipt {
        switch tickets[ticket] {
        case .committed(let receipt)?: return receipt
        case .open?: break
        default: throw CancellationError()
        }
        try Task.checkCancellation()
        let staging = stagingURL(ticket: ticket), destination = try fileURL(bookID: proposed.id)
        let files = FileManager.default
        if let existing = try book(id: proposed.id) {
            guard existing.format == .txt else { throw LibraryError.changedFile }
            try Task.checkCancellation()
            if !files.fileExists(atPath: destination.path) { try files.moveItem(at: staging, to: destination) }
            else if files.fileExists(atPath: staging.path) { try files.removeItem(at: staging) }
            let receipt = ImportReceipt(book: existing, duplicate: true)
            tickets[ticket] = .committed(receipt)
            return receipt
        }
        guard !duplicateOnly, proposed.format == .txt else { throw LibraryError.missingBook }
        try prepareDeletedDestination(kind: .txt, id: proposed.id)
        guard !files.fileExists(atPath: destination.path) else { throw LibraryError.changedFile }
        try files.moveItem(at: staging, to: destination)
        do {
            try queue.write { db in
                try proposed.insert(db)
                try Task.checkCancellation()
            }
        } catch {
            try? files.removeItem(at: destination)
            throw error
        }
        // A cancellation after SQLite committed must return the committed truth, never "cancelled".
        let receipt = ImportReceipt(book: proposed, duplicate: false)
        tickets[ticket] = .committed(receipt)
        return receipt
    }

    func storyReadingAnchor(for book: LibraryBook) throws -> ReadingAnchor? {
        try queue.read { try ProgressRow.fetchOne($0, key: book.id)?.anchor(matching: book) }
    }

    public func beginReading(bookID: String, versionID: String) throws -> ReadingStart {
        try beginReading(bookID: bookID, versionID: versionID, addedAt: nil)
    }

    func beginReading(bookID: String, versionID: String, addedAt: Double?) throws -> ReadingStart {
        let token = ReadingSession(id: UUID().uuidString, bookID: bookID, versionID: versionID)
        return try queue.write { db in
            guard let book = try LibraryBook.fetchOne(db, key: bookID) else { throw LibraryError.missingBook }
            guard book.versionID == versionID else { throw LibraryError.invalidAnchor }
            guard addedAt == nil || book.addedAt == addedAt else { throw LibraryError.missingBook }
            let old = try ProgressRow.fetchOne(db, key: bookID)
            let anchor = old?.anchor(matching: book)
            try db.execute(sql: "UPDATE books SET activeSession = ?, lastReadAt = ? WHERE id = ?",
                           arguments: [token.id, Date().timeIntervalSince1970, bookID])
            return ReadingStart(session: token, anchor: anchor, ignoredIncompatibleProgress: old != nil && anchor == nil)
        }
    }

    @discardableResult
    public func saveProgress(session: ReadingSession, anchor: ReadingAnchor, sequence: Int64) throws -> Bool {
        guard !closedSessions.contains(session.id) else { return false }
        return try queue.write { db in try Self.save(db, session: session, anchor: anchor, sequence: sequence) }
    }

    /// Final save and closing the session are one transaction; later callbacks cannot write through it.
    public func finishReading(session: ReadingSession, anchor: ReadingAnchor?, sequence: Int64) throws {
        // Closing authority is revoked even if the final anchor or SQLite write fails.
        closedSessions.insert(session.id)
        try queue.write { db in
            if let anchor { _ = try Self.save(db, session: session, anchor: anchor, sequence: sequence) }
            try db.execute(sql: "UPDATE books SET activeSession = NULL WHERE id = ? AND activeSession = ?",
                           arguments: [session.bookID, session.id])
        }
    }

    public func preferences() throws -> ReaderPreferences {
        try queue.read { db in
            guard let data = try Data.fetchOne(db, sql: "SELECT data FROM preferences WHERE id = 1"),
                  let value = try? JSONDecoder().decode(ReaderPreferences.self, from: data) else { return ReaderPreferences() }
            return value.validated
        }
    }

    public func savePreferences(_ value: ReaderPreferences) throws {
        let data = try JSONEncoder().encode(value.validated)
        try queue.write { db in
            try db.execute(sql: "INSERT INTO preferences(id, data) VALUES (1, ?) ON CONFLICT(id) DO UPDATE SET data = excluded.data", arguments: [data])
        }
    }

    private static func save(_ db: Database, session: ReadingSession, anchor: ReadingAnchor, sequence: Int64) throws -> Bool {
        guard anchor.bookID == session.bookID, anchor.versionID == session.versionID, sequence > 0,
              let book = try LibraryBook.fetchOne(db, key: session.bookID), book.versionID == session.versionID,
              anchor.rawByteOffset >= 0, anchor.rawByteOffset <= book.byteCount else { throw LibraryError.invalidAnchor }
        guard book.activeSession == session.id else { return false }
        if let old = try ProgressRow.fetchOne(db, key: session.bookID), old.sessionID == session.id, sequence <= old.sequence { return false }
        try ProgressRow(bookID: anchor.bookID, versionID: anchor.versionID, unit: anchor.unit,
                        rawByteOffset: anchor.rawByteOffset, lineFraction: anchor.lineFraction,
                        sessionID: session.id, sequence: sequence).save(db)
        return true
    }

    private static func isBookID(_ value: String) -> Bool {
        value.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

// Independent cache authority. Existing import/progress decision methods above are unchanged.
extension LibraryStore {
    func reserveReaderOpen(bookID: String) throws -> ReaderOpenPermit {
        try Task.checkCancellation()
        guard try book(id: bookID) != nil else { throw LibraryError.missingBook }
        let permit = ReaderOpenPermit(bookID: bookID, id: UUID()); readerOpens[bookID] = permit.id
        return permit
    }
    func beginReader(_ permit: ReaderOpenPermit, versionID: String) throws -> ReadingStart {
        try Task.checkCancellation()
        guard readerOpens[permit.bookID] == permit.id else { throw CancellationError() }
        return try beginReading(bookID: permit.bookID, versionID: versionID)
    }
    func confirmReaderOpen(_ permit: ReaderOpenPermit, session: ReadingSession) throws {
        try Task.checkCancellation()
        guard readerOpens[permit.bookID] == permit.id,
              let book = try book(id: permit.bookID), book.activeSession == session.id,
              book.versionID == session.versionID else { throw CancellationError() }
    }
    func endReaderOpen(_ permit: ReaderOpenPermit) {
        if readerOpens[permit.bookID] == permit.id { readerOpens.removeValue(forKey: permit.bookID) }
    }
    func activeDerivedLeaseCount() -> Int { derivedLeases.count }
    func saveReaderPreferences(_ value: ReaderPreferences, session: ReadingSession, sequence: Int64) throws -> Bool {
        try Task.checkCancellation()
        guard !closedSessions.contains(session.id), sequence > (readerPreferenceSequences[session.id] ?? 0),
              let book = try book(id: session.bookID), book.activeSession == session.id,
              book.versionID == session.versionID else { return false }
        try savePreferences(value); readerPreferenceSequences[session.id] = sequence; return true
    }
    func finishReader(session: ReadingSession, anchor: ReadingAnchor?, sequence: Int64,
                      preferences: ReaderPreferences?, preferencesSequence: Int64) throws {
        closedSessions.insert(session.id)
        try queue.write { db in
            guard let book = try LibraryBook.fetchOne(db, key: session.bookID), book.activeSession == session.id else { return }
            if let anchor { _ = try Self.save(db, session: session, anchor: anchor, sequence: sequence) }
            if let preferences, preferencesSequence > (readerPreferenceSequences[session.id] ?? 0) {
                let data = try JSONEncoder().encode(preferences.validated)
                try db.execute(sql: "INSERT INTO preferences(id,data) VALUES(1,?) ON CONFLICT(id) DO UPDATE SET data=excluded.data", arguments: [data])
            }
            try db.execute(sql: "UPDATE books SET activeSession=NULL WHERE id=? AND activeSession=?", arguments: [session.bookID, session.id])
        }
        readerPreferenceSequences.removeValue(forKey: session.id)
    }
    private var derivedRoot: URL { root.appendingPathComponent("Derived", isDirectory: true) }

    private func ensureDerivedRoot() throws {
        let files = FileManager.default
        if files.fileExists(atPath: derivedRoot.path) {
            let values = try derivedRoot.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values.isDirectory == true, values.isSymbolicLink != true else { throw DerivedStorageError.corruptArtifact }
        } else { try files.createDirectory(at: derivedRoot, withIntermediateDirectories: false) }
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        var url = derivedRoot; try url.setResourceValues(values)
    }
    private func derivedURL(generation: String, staging: Bool) throws -> URL {
        guard DerivedBookFormat.isGeneration(generation) else { throw DerivedStorageError.corruptArtifact }
        return derivedRoot.appendingPathComponent(generation + (staging ? ".stage" : ".pack"))
    }
    private func pointer(_ db: Database, bookID: String) throws -> DerivedPointer? {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM derivedArtifacts WHERE bookID = ?", arguments: [bookID]) else { return nil }
        let value = DerivedPointer(bookID: row["bookID"], versionID: row["versionID"], generation: row["generation"],
                                   manifestSHA256: row["manifestSHA256"], byteCount: row["byteCount"])
        guard DerivedBookFormat.isDigest(value.bookID), DerivedBookFormat.isDigest(value.versionID),
              DerivedBookFormat.isGeneration(value.generation), DerivedBookFormat.isDigest(value.manifestSHA256),
              value.byteCount >= DerivedBookFormat.headerBytes else { throw DerivedStorageError.corruptArtifact }
        return value
    }
    func reserveDerived(bookID: String, budget: DerivedBookBudget, evictUnleased: Bool = false) throws -> DerivedBuildPermit {
        try Task.checkCancellation()
        guard let book = try book(id: bookID) else { throw LibraryError.missingBook }
        try ensureDerivedRoot()
        let previous = try queue.read { db in try pointer(db, bookID: bookID)?.generation }
        var occupied = 0, visiblePacks: Set<String> = []
        for url in try FileManager.default.contentsOfDirectory(at: derivedRoot, includingPropertiesForKeys: nil) {
            let generation = url.deletingPathExtension().lastPathComponent
            guard DerivedBookFormat.isGeneration(generation), ["stage", "pack"].contains(url.pathExtension) else { continue }
            // A live stage is already charged by its full reservation.
            if url.pathExtension == "stage", derivedReservations[generation] != nil { continue }
            try DerivedBookFormat.regularFile(url)
            guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw DerivedStorageError.corruptArtifact }
            occupied = try DerivedBookFormat.add(occupied, size)
            if url.pathExtension == "pack" { visiblePacks.insert(generation) }
        }
        // Unlinked files can remain allocated while an old reader holds its descriptor.
        var chargedLeases: Set<String> = []
        for pin in derivedLeases.values where !visiblePacks.contains(pin.pointer.generation) {
            let lease = pin.pointer
            if chargedLeases.insert(lease.generation).inserted { occupied = try DerivedBookFormat.add(occupied, lease.byteCount) }
        }
        for bytes in derivedReservations.values { occupied = try DerivedBookFormat.add(occupied, bytes) }
        let required = try DerivedBookFormat.add(occupied, budget.maximumArtifactBytes)
        if required > budget.maximumStoredBytes {
            guard evictUnleased else { throw DerivedStorageError.budgetExceeded }
            try evictReadingArtifacts(excluding: bookID, reclaim: required - budget.maximumStoredBytes)
            return try reserveDerived(bookID: bookID, budget: budget, evictUnleased: false)
        }
        let generation = UUID().uuidString.lowercased()
        derivedBuilds[bookID] = generation; derivedReservations[generation] = budget.maximumArtifactBytes
        return DerivedBuildPermit(book: book, generation: generation, previousGeneration: previous)
    }
    private func evictReadingArtifacts(excluding bookID: String, reclaim bytes: Int) throws {
        let candidates = try queue.read { db in
            try String.fetchAll(db, sql: """
                SELECT d.bookID FROM derivedArtifacts d JOIN books b ON b.id=d.bookID
                WHERE d.bookID<>? ORDER BY COALESCE(b.lastReadAt,b.addedAt),d.bookID
                """, arguments: [bookID])
        }
        var reclaimed = 0
        for id in candidates where reclaimed < bytes {
            try Task.checkCancellation()
            guard derivedBuilds[id] == nil,
                  let value = try queue.read({ db in try pointer(db, bookID: id) }),
                  !derivedLeases.values.contains(where: { $0.pointer.generation == value.generation }) else { continue }
            let url = try derivedURL(generation: value.generation, staging: false)
            var size = 0
            if FileManager.default.fileExists(atPath: url.path) {
                try DerivedBookFormat.regularFile(url)
                guard let actual = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize else { throw DerivedStorageError.corruptArtifact }
                size = actual
            }
            try invalidateDerived(value)
            if size > 0, try !DerivedPackPin.unlinkIfUnpinned(url, generation: value.generation) { continue }
            reclaimed = try DerivedBookFormat.add(reclaimed, size)
        }
        // Only cache pointers/recognized ordinary pack files above can be removed. No recursion,
        // original/progress mutation or unlimited exemption for previously read books.
    }
    func derivedStagingURL(_ permit: DerivedBuildPermit) throws -> URL { try derivedURL(generation: permit.generation, staging: true) }
    func abandonDerived(_ permit: DerivedBuildPermit) {
        if derivedBuilds[permit.book.id] == permit.generation { derivedBuilds.removeValue(forKey: permit.book.id) }
        derivedReservations.removeValue(forKey: permit.generation)
        // Exact app-generated file only; no recursive delete and never a Books/Imports path.
        if let url = try? derivedURL(generation: permit.generation, staging: true) { try? FileManager.default.removeItem(at: url) }
    }
    func publishDerived(_ prepared: PreparedDerivedBook, permit: DerivedBuildPermit,
                        inject: DerivedBuildInjection?) throws -> DerivedPointer {
        let value = prepared.pointer
        guard derivedBuilds[permit.book.id] == permit.generation, value.generation == permit.generation,
              value.bookID == permit.book.id, value.versionID == permit.book.versionID,
              value.byteCount <= (derivedReservations[permit.generation] ?? 0) else { throw DerivedStorageError.staleBuild }
        try Task.checkCancellation(); try inject?(.beforePublish); try Task.checkCancellation()
        let stage = try derivedURL(generation: permit.generation, staging: true)
        let destination = try derivedURL(generation: permit.generation, staging: false)
        try DerivedBookFormat.regularFile(stage)
        guard !FileManager.default.fileExists(atPath: destination.path) else { throw DerivedStorageError.staleBuild }
        let file = try FileHandle(forReadingFrom: stage)
        defer { try? file.close() }
        guard try DerivedBookFormat.integer(file.seekToEnd()) == value.byteCount,
              try DerivedBookFormat.digest(DerivedBookFormat.read(file, offset: 0, count: DerivedBookFormat.headerBytes,
                  maximumBytes: DerivedBookFormat.headerBytes)) == value.manifestSHA256 else {
            throw DerivedStorageError.corruptArtifact
        }
        // Same directory rename; no heavy export or awaits within this decision/transaction.
        try FileManager.default.moveItem(at: stage, to: destination)
        do {
            try inject?(.renamed)
            try queue.write { db in
                guard let current = try LibraryBook.fetchOne(db, key: value.bookID), current.versionID == value.versionID,
                      current.encodingRaw == permit.book.encodingRaw, current.byteCount == permit.book.byteCount,
                      current.utf16Count == permit.book.utf16Count, current.addedAt == permit.book.addedAt,
                      try pointer(db, bookID: value.bookID)?.generation == permit.previousGeneration else {
                    throw DerivedStorageError.staleBuild
                }
                try Task.checkCancellation()
                try db.execute(sql: """
                    INSERT INTO derivedArtifacts(bookID, versionID, generation, manifestSHA256, byteCount) VALUES (?, ?, ?, ?, ?)
                    ON CONFLICT(bookID) DO UPDATE SET versionID=excluded.versionID, generation=excluded.generation,
                        manifestSHA256=excluded.manifestSHA256, byteCount=excluded.byteCount
                    """, arguments: [value.bookID, value.versionID, value.generation, value.manifestSHA256, value.byteCount])
            }
        } catch {
            // If commit outcome cannot be inspected, leave an orphan for reconciliation rather than deleting uncertain truth.
            let committed = try? queue.read { db in try pointer(db, bookID: value.bookID)?.generation == value.generation }
            if committed == false {
                try? FileManager.default.removeItem(at: destination)
            }
            throw error
        }
        derivedBuilds.removeValue(forKey: permit.book.id); derivedReservations.removeValue(forKey: permit.generation)
        try? inject?(.published) // After commit, cancellation/fault must not report an uncommitted outcome.
        return value
    }
    func leaseDerived(bookID: String) throws -> DerivedLease {
        guard let value = try queue.read({ db in try pointer(db, bookID: bookID) }) else { throw DerivedStorageError.missingArtifact }
        try ensureDerivedRoot()
        let id = UUID(); derivedLeases[id] = DerivedPackPin(value)
        return DerivedLease(id: id, pointer: value)
    }
    func derivedFileURL(_ lease: DerivedLease) throws -> URL {
        guard derivedLeases[lease.id]?.pointer == lease.pointer else { throw DerivedStorageError.closed }
        return try derivedURL(generation: lease.pointer.generation, staging: false)
    }
    func releaseDerivedLease(_ lease: DerivedLease) {
        guard derivedLeases.removeValue(forKey: lease.id) != nil else { return }
        try? retryLocalRemoval(kind: .pack, name: lease.pointer.generation)
    }
    func invalidateDerived(_ value: DerivedPointer) throws {
        try queue.write { db in
            try db.execute(sql: "DELETE FROM derivedArtifacts WHERE bookID = ? AND generation = ? AND manifestSHA256 = ?",
                           arguments: [value.bookID, value.generation, value.manifestSHA256])
        }
    }
    /// Explicit, bounded-to-recognized-files reconciliation. Does not run in the old opening path.
    public func recoverDerivedStorage() throws {
        guard FileManager.default.fileExists(atPath: derivedRoot.path) else { return }
        try ensureDerivedRoot()
        let values = try queue.read { db in try String.fetchAll(db, sql: "SELECT bookID FROM derivedArtifacts") }
        var referenced: Set<String> = []
        for id in values {
            guard let value = try queue.read({ db in try pointer(db, bookID: id) }) else { continue }
            let url = try derivedURL(generation: value.generation, staging: false)
            if FileManager.default.fileExists(atPath: url.path) { referenced.insert(value.generation) }
            else { try invalidateDerived(value) }
        }
        referenced.formUnion(derivedLeases.values.map(\.pointer.generation))
        referenced.formUnion(derivedReservations.keys)
        for url in try FileManager.default.contentsOfDirectory(at: derivedRoot, includingPropertiesForKeys: nil) {
            let name = url.deletingPathExtension().lastPathComponent
            guard ["stage", "pack"].contains(url.pathExtension), DerivedBookFormat.isGeneration(name), !referenced.contains(name) else { continue }
            try DerivedBookFormat.regularFile(url)
            if url.pathExtension == "pack" { _ = try DerivedPackPin.unlinkIfUnpinned(url, generation: name) }
            else { try FileManager.default.removeItem(at: url) }
        }
    }
}

private struct ProgressRow: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "progress"
    let bookID: String
    let versionID: String
    let unit: String
    let rawByteOffset: Int
    let lineFraction: Double
    let sessionID: String
    let sequence: Int64

    func anchor(matching book: LibraryBook) -> ReadingAnchor? {
        guard versionID == book.versionID, unit == "raw-byte-v1", rawByteOffset >= 0,
              rawByteOffset <= book.byteCount, lineFraction.isFinite, (0...1).contains(lineFraction) else { return nil }
        return ReadingAnchor(bookID: bookID, versionID: versionID, rawByteOffset: rawByteOffset, lineFraction: lineFraction)
    }
}

// Bookmark transactions never write reading state or derived-cache authority.
extension LibraryStore {
    private func admitBookmark(_ db: Database, session: ReadingSession, request: BookmarkRequest) throws -> LibraryBook {
        try request.check()
        guard !closedSessions.contains(session.id),
              let book = try LibraryBook.fetchOne(db, key: session.bookID),
              book.activeSession == session.id, book.versionID == session.versionID else { throw CancellationError() }
        // Last revocation check at admission. No await or post-commit cancellation check.
        try request.check()
        return book
    }

    func bookmarkPage(session: ReadingSession, start: Int, request: BookmarkRequest) throws -> ReadingBookmarkPage {
        guard start >= 0, start % ReadingBookmarkPage.pageSize == 0 else { throw LibraryError.invalidAnchor }
        return try queue.read { db in
            _ = try admitBookmark(db, session: session, request: request)
            // DatabaseQueue.read provides one snapshot for COUNT, clamping, and the bounded fetch.
            let total = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM bookmarks WHERE bookID = ?", arguments: [session.bookID]) ?? 0
            let last = total == 0 ? 0 : (total - 1) / ReadingBookmarkPage.pageSize * ReadingBookmarkPage.pageSize
            let offset = min(start, last)
            let items = try ReadingBookmark.fetchAll(db, sql: """
                SELECT * FROM bookmarks WHERE bookID = ? ORDER BY createdAt DESC, id ASC LIMIT ? OFFSET ?
                """, arguments: [session.bookID, ReadingBookmarkPage.pageSize, offset])
            return ReadingBookmarkPage(start: offset, total: total, items: items)
        }
    }

    func bookmark(session: ReadingSession, anchor: ReadingAnchor, request: BookmarkRequest) throws -> ReadingBookmark? {
        try queue.read { db in
            let book = try admitBookmark(db, session: session, request: request)
            try Self.checkBookmarkPosition(anchor, book: book)
            return try Self.bookmark(db, at: anchor)
        }
    }

    func bookmark(session: ReadingSession, id: String, request: BookmarkRequest) throws -> ReadingBookmark? {
        try queue.read { db in
            _ = try admitBookmark(db, session: session, request: request)
            return try ReadingBookmark.fetchOne(db, sql: "SELECT * FROM bookmarks WHERE id = ? AND bookID = ?",
                                                arguments: [id, session.bookID])
        }
    }

    func addBookmark(session: ReadingSession, anchor: ReadingAnchor, id: UUID, chapterTitle: String?,
                     name: String = "", request: BookmarkRequest, afterCommit: (@Sendable () -> Void)? = nil) throws -> ReadingBookmark {
        try request.check()
        let customName = try ReadingBookmark.validatedCustomName(name)
        let result = try queue.write { db in
            let book = try admitBookmark(db, session: session, request: request)
            try Self.checkBookmarkPosition(anchor, book: book)
            // A reused request UUID may retry its position, but may never move another record.
            if let collision = try ReadingBookmark.fetchOne(db, key: id.uuidString) {
                guard collision.bookID == anchor.bookID, collision.versionID == anchor.versionID,
                      collision.unit == anchor.unit, collision.rawByteOffset == anchor.rawByteOffset else {
                    throw LibraryError.invalidAnchor
                }
            }
            if let existing = try Self.bookmark(db, at: anchor) { return existing }
            let value = ReadingBookmark(id: id.uuidString, bookID: book.id, versionID: book.versionID,
                rawByteOffset: anchor.rawByteOffset, createdAt: Date().timeIntervalSince1970,
                chapterTitleSnapshot: chapterTitle.map { String($0.prefix(80)) }, customName: customName)
            try value.insert(db)
            return value
        }
        afterCommit?() // Internal deterministic test seam; cannot throw or change committed truth.
        return result
    }

    func deleteBookmark(session: ReadingSession, id: String, request: BookmarkRequest) throws {
        try queue.write { db in
            _ = try admitBookmark(db, session: session, request: request)
            // Intentionally no bookmark-version predicate: incompatible records remain user-deletable.
            try db.execute(sql: "DELETE FROM bookmarks WHERE id = ? AND bookID = ?", arguments: [id, session.bookID])
        }
    }

    func renameBookmark(session: ReadingSession, id: String, name: String, request: BookmarkRequest,
                        afterCommit: (@Sendable () -> Void)? = nil) throws -> ReadingBookmark {
        try request.check()
        let customName = try ReadingBookmark.validatedCustomName(name)
        let result = try queue.write { db in
            _ = try admitBookmark(db, session: session, request: request)
            guard try ReadingBookmark.fetchOne(db, sql: "SELECT * FROM bookmarks WHERE id = ? AND bookID = ?",
                                              arguments: [id, session.bookID]) != nil else { throw LibraryError.invalidAnchor }
            try db.execute(sql: "UPDATE bookmarks SET customName = ? WHERE id = ? AND bookID = ?",
                           arguments: [customName, id, session.bookID])
            guard let updated = try ReadingBookmark.fetchOne(db, sql: "SELECT * FROM bookmarks WHERE id = ? AND bookID = ?",
                                                            arguments: [id, session.bookID]) else { throw LibraryError.invalidAnchor }
            return updated
        }
        afterCommit?() // Same committed-truth boundary as addition; no late cancellation check.
        return result
    }

    private static func checkBookmarkPosition(_ anchor: ReadingAnchor, book: LibraryBook) throws {
        guard anchor.bookID == book.id, anchor.versionID == book.versionID, anchor.unit == "raw-byte-v1",
              anchor.rawByteOffset >= 0, anchor.rawByteOffset < book.byteCount else { throw LibraryError.invalidAnchor }
    }
    private static func bookmark(_ db: Database, at anchor: ReadingAnchor) throws -> ReadingBookmark? {
        try ReadingBookmark.fetchOne(db, sql: """
            SELECT * FROM bookmarks WHERE bookID = ? AND versionID = ? AND unit = ? AND rawByteOffset = ?
            """, arguments: [anchor.bookID, anchor.versionID, anchor.unit, anchor.rawByteOffset])
    }
}

// EPUB has independent resources and progress units. Existing TXT transactions are not repurposed.
extension LibraryStore {
    public func epubFileURL(bookID: String) throws -> URL {
        guard Self.isBookID(bookID) else { throw LibraryError.missingBook }
        return root.appendingPathComponent("Books").appendingPathComponent(bookID + ".epub")
    }
    func epubStagingURL(ticket: UUID) -> URL {
        root.appendingPathComponent("Imports").appendingPathComponent(ticket.uuidString + ".epub")
    }
    func epubWorkURL(id: UUID) -> URL {
        root.appendingPathComponent("Imports").appendingPathComponent(id.uuidString + ".epubwork", isDirectory: true)
    }
    func epubCacheURL() -> URL {
        root.appendingPathComponent("EPUBCache", isDirectory: true)
            .appendingPathComponent("last-publication-v1", isDirectory: true)
    }
    func epubContentPoolURL() -> URL {
        root.appendingPathComponent("EPUBContent-v2", isDirectory: true)
    }
    func epubReadyURL() -> URL { root.appendingPathComponent("EPUBReady-v1", isDirectory: true) }

    func referencedEPUBReadyDirectories() throws -> Set<String> {
        try queue.read { db in Set(try String.fetchAll(db, sql: "SELECT directory FROM epubReadyVersions")) }
    }

    /// Disk publication precedes this compare-and-swap. A failed transaction leaves old metadata/progress untouched.
    func publishEPUBReady(bookID: String, previous: EPUBMetadataSnapshot, lease: EPUBContentLease) throws {
        try Task.checkCancellation()
        let package = lease.publication.package
        guard let ready = package.ready, package.sourceSHA256 == bookID,
              package.versionID == previous.package.versionID else { throw EPUBError.corruptResource }
        try EPUBReadyArtifact.validate(ready, package: package)
        if previous.package.needsAuthorStyleUpgrade {
            try EPUBAuthorStyleMigration.validate(previous: previous.package, replacement: package)
        } else {
            guard package == previous.package.withReady(ready) else { throw EPUBError.corruptResource }
            if let old = previous.package.ready {
                guard ready.hasSameContent(as: old) else { throw EPUBError.corruptResource }
            } else {
                guard try EPUBMetadataFingerprintCache.canonical(previous.package) == ready.legacyPackageSHA256 else { throw EPUBError.corruptResource }
            }
        }
        let metadata = try JSONEncoder().encode(package)
        try queue.write { db in
            guard let old = try Data.fetchOne(db, sql: "SELECT metadata FROM epubPackages WHERE bookID=?", arguments: [bookID]),
                  previous.matches(old) else { throw EPUBError.corruptResource }
            if previous.package.needsWOFF2Upgrade || package.woff2Revision != nil {
                // Read the latest committed anchor inside the publication CAS. Never
                // translate, replace, or silently drop a same-version position.
                if let row = try Self.epubProgressRow(db, bookID: bookID) {
                    _ = try Self.checkedEPUBProgress(row, in: package)
                }
            }
            try db.execute(sql: "UPDATE epubPackages SET metadata=? WHERE bookID=?", arguments: [metadata, bookID])
            try db.execute(sql: "INSERT INTO epubReadyVersions(bookID,directory) VALUES(?,?) ON CONFLICT(bookID) DO UPDATE SET directory=excluded.directory",
                           arguments: [bookID, ready.directory])
            try Task.checkCancellation()
        }
    }


    func storedEPUBSnapshot(bookID: String, reusing: EPUBMetadataSnapshot.Decoded? = nil) throws -> EPUBMetadataSnapshot {
        guard let book = try book(id: bookID), book.format == .epub else { throw LibraryError.missingBook }
        let readyRoot = epubReadyURL()
        return try queue.read { db in
            try Self.epubSnapshot(in: db, book: book, readyRoot: readyRoot, reusing: reusing)
        }
    }

    private static func epubSnapshot(in db: Database, book: LibraryBook, readyRoot: URL,
                                     reusing: EPUBMetadataSnapshot.Decoded?) throws -> EPUBMetadataSnapshot {
        guard let metadata = try Data.fetchOne(db, sql: "SELECT metadata FROM epubPackages WHERE bookID=?", arguments: [book.id]) else {
            throw EPUBError.corruptResource
        }
        let snapshot = try EPUBMetadataSnapshot(metadata: metadata, reusing: reusing, readyRoot: readyRoot)
        let package = snapshot.package
        guard package.sourceSHA256 == book.id, package.versionID == book.versionID,
              package.parserVersion == EPUBFormat.parserVersion else { throw EPUBError.corruptResource }
        let directory = try String.fetchOne(db, sql: "SELECT directory FROM epubReadyVersions WHERE bookID=?", arguments: [book.id])
        guard directory == package.ready?.directory else { throw EPUBError.corruptResource }
        return snapshot
    }

    func commitEPUB(ticket: UUID, proposed: LibraryBook, package: EPUBPackage, cover: Data?) throws -> ImportReceipt {
        switch tickets[ticket] {
        case .committed(let receipt)?: return receipt
        case .open?: break
        default: throw CancellationError()
        }
        try Task.checkCancellation()
        guard proposed.format == .epub, proposed.id == package.sourceSHA256,
              proposed.versionID == package.versionID, package.parserVersion == EPUBFormat.parserVersion,
              !package.spine.isEmpty, (cover?.count ?? 0) <= 2 * 1024 * 1024 else { throw EPUBError.invalidPackage }
        let staging = epubStagingURL(ticket: ticket), destination = try epubFileURL(bookID: proposed.id)
        let files = FileManager.default
        guard try EPUBResourceStore.sourceDigest(staging) == proposed.id else { throw EPUBError.corruptResource }
        if let existing = try book(id: proposed.id) {
            guard existing.format == .epub, existing.versionID == proposed.versionID else { throw EPUBError.invalidPackage }
            if !files.fileExists(atPath: destination.path) { try files.moveItem(at: staging, to: destination) }
            else { try files.removeItem(at: staging) }
            let receipt = ImportReceipt(book: existing, duplicate: true)
            tickets[ticket] = .committed(receipt)
            return receipt
        }
        let metadata = try JSONEncoder().encode(package)
        if let ready = package.ready { try EPUBReadyArtifact.validate(ready, package: package) }
        try prepareDeletedDestination(kind: .epub, id: proposed.id)
        guard !files.fileExists(atPath: destination.path) else { throw LibraryError.changedFile }
        try files.moveItem(at: staging, to: destination)
        do {
            try queue.write { db in
                try proposed.insert(db)
                try db.execute(sql: "INSERT INTO bookFormats(bookID,format) VALUES(?,'epub')", arguments: [proposed.id])
                try db.execute(sql: "INSERT INTO epubPackages(bookID,versionID,metadata,cover) VALUES(?,?,?,?)",
                               arguments: [proposed.id, proposed.versionID, metadata, cover])
                if let ready = package.ready {
                    try db.execute(sql: "INSERT INTO epubReadyVersions(bookID,directory) VALUES(?,?)", arguments: [proposed.id, ready.directory])
                }
                try Task.checkCancellation()
            }
        } catch {
            try? files.removeItem(at: destination)
            throw error
        }
        let receipt = ImportReceipt(book: proposed, duplicate: false)
        tickets[ticket] = .committed(receipt)
        return receipt
    }

    public func epubCover(bookID: String) throws -> Data? {
        try queue.read { db in
            let data = try Data.fetchOne(db, sql: "SELECT cover FROM epubPackages WHERE bookID=?", arguments: [bookID])
            return (data?.count ?? 0) <= 2 * 1024 * 1024 ? data : nil
        }
    }

    private static func epubProgressRow(_ db: Database, bookID: String) throws -> Row? {
        try Row.fetchOne(db, sql: "SELECT versionID,unit,anchor FROM epubProgress WHERE bookID=?", arguments: [bookID])
    }

    private static func checkedEPUBProgress(_ row: Row, in package: EPUBPackage) throws -> EPUBReadingPosition? {
        guard let bytes = Data.fromDatabaseValue(row["anchor"]),
              let position = try? JSONDecoder().decode(EPUBReadingPosition.self, from: bytes),
              position.bookID == package.sourceSHA256,
              String.fromDatabaseValue(row["versionID"]) == position.versionID,
              String.fromDatabaseValue(row["unit"]) == position.unit else {
            throw EPUBError.invalidPosition
        }
        guard position.versionID == package.versionID else { return nil }
        try position.validate(in: package)
        return position
    }

    func storyReadingSpineIndex(in package: EPUBPackage) throws -> Int {
        try queue.read { db in
            guard let row = try Self.epubProgressRow(db, bookID: package.sourceSHA256),
                  let position = try Self.checkedEPUBProgress(row, in: package) else { return 0 }
            return package.spine.firstIndex(of: position.path) ?? 0
        }
    }

    func beginEPUB(_ permit: ReaderOpenPermit, snapshot: EPUBMetadataSnapshot) throws -> EPUBReadingStart {
        try beginEPUBMeasured(permit, snapshot: snapshot, requestedAt: ContinuousClock.now).start
    }

    func beginEPUBMeasured(_ permit: ReaderOpenPermit, snapshot: EPUBMetadataSnapshot,
                           requestedAt: ContinuousClock.Instant) throws -> EPUBMeasuredReadingStart {
        let enteredAt = ContinuousClock.now
        let package = snapshot.package
        try Task.checkCancellation()
        guard readerOpens[permit.bookID] == permit.id, permit.bookID == package.sourceSHA256 else { throw CancellationError() }
        let session = ReadingSession(id: UUID().uuidString, bookID: permit.bookID, versionID: package.versionID)
        let queueStarted = ContinuousClock.now
        let transaction = try queue.write { db -> EPUBMeasuredReadingStart in
            var details = EPUBSessionBreakdown()
            details.record(.actorAdmission, since: requestedAt, until: enteredAt)
            details.record(.storeSetup, since: enteredAt, until: queueStarted)
            details.record(.databaseEntry, since: queueStarted)
            let storedBook = try details.measure(.bookRead) {
                try LibraryBook.fetchOne(db, key: permit.bookID)
            }
            guard let book = storedBook, book.format == .epub else { throw EPUBError.corruptResource }
            let format = try details.measure(.formatRead) {
                try String.fetchOne(db, sql: "SELECT format FROM bookFormats WHERE bookID=?", arguments: [permit.bookID])
            }
            guard format == "epub", book.versionID == package.versionID else { throw EPUBError.corruptResource }
            let storedMetadata = try details.measure(.metadataRead) {
                try Data.fetchOne(db, sql: "SELECT metadata FROM epubPackages WHERE bookID=?", arguments: [book.id])
            }
            guard let metadata = storedMetadata else { throw EPUBError.corruptResource }
            details.metadataBytes = metadata.count
            guard details.measure(.metadataCompare, { snapshot.matches(metadata) }) else { throw EPUBError.corruptResource }
            let row = try details.measure(.progressRead) { try Self.epubProgressRow(db, bookID: book.id) }
            let valid: EPUBReadingPosition?
            if package.woff2Revision != nil, let row {
                valid = try details.measure(.positionValidation) { try Self.checkedEPUBProgress(row, in: package) }
            } else {
                let decoded = details.measure(.progressDecode) {
                    row.flatMap { Data.fromDatabaseValue($0["anchor"]) }
                        .flatMap { try? JSONDecoder().decode(EPUBReadingPosition.self, from: $0) }
                }
                valid = details.measure(.positionValidation) {
                    decoded.flatMap { (try? $0.validate(in: package)) != nil ? $0 : nil }
                }
            }
            try details.measure(.rowUpdate) {
                try db.execute(sql: "UPDATE books SET activeSession=?,lastReadAt=? WHERE id=?",
                               arguments: [session.id, Date().timeIntervalSince1970, book.id])
            }
            let start = EPUBReadingStart(session: session, position: valid, ignoredIncompatibleProgress: row != nil && valid == nil)
            return EPUBMeasuredReadingStart(start: start, details: details, finishedAt: ContinuousClock.now)
        }
        let transactionReturned = ContinuousClock.now
        var details = transaction.details
        details.record(.transactionReturn, since: transaction.finishedAt, until: transactionReturned)
        epubSessions[session.id] = (package, nil, false)
        details.record(.storePublish, since: transactionReturned)
        return EPUBMeasuredReadingStart(start: transaction.start, details: details, finishedAt: ContinuousClock.now)
    }

    func beginEPUBNavigation(session: ReadingSession, path: String) throws -> EPUBNavigationToken {
        try Task.checkCancellation()
        guard var authority = epubSessions[session.id], !closedSessions.contains(session.id),
              authority.package.spine.contains(path),
              let book = try book(id: session.bookID), book.activeSession == session.id else { throw EPUBError.staleSession }
        guard try authority.package.nodes(at: path) != nil else { throw EPUBError.corruptResource }
        let token = EPUBNavigationToken(sessionID: session.id, path: path)
        authority.token = token; authority.ready = false; epubSessions[session.id] = authority
        return token
    }

    func markEPUBReady(session: ReadingSession, token: EPUBNavigationToken) throws -> Bool {
        guard var authority = epubSessions[session.id], authority.token == token,
              !closedSessions.contains(session.id),
              let book = try book(id: session.bookID), book.activeSession == session.id else { return false }
        authority.ready = true; epubSessions[session.id] = authority; return true
    }

    @discardableResult
    func saveEPUB(session: ReadingSession, position: EPUBReadingPosition, sequence: Int64,
                  token: EPUBNavigationToken) throws -> Bool {
        guard !closedSessions.contains(session.id), let authority = epubSessions[session.id],
              authority.token == token, authority.ready, token.path == position.path else { return false }
        try position.validate(in: authority.package)
        return try queue.write { db in try Self.saveEPUBRow(db, session: session, position: position, sequence: sequence) }
    }

    private static func saveEPUBRow(_ db: Database, session: ReadingSession, position: EPUBReadingPosition,
                                    sequence: Int64) throws -> Bool {
        guard position.bookID == session.bookID, position.versionID == session.versionID, sequence > 0,
              let book = try LibraryBook.fetchOne(db, key: session.bookID), book.format == .epub,
              book.versionID == session.versionID else { throw EPUBError.invalidPosition }
        guard book.activeSession == session.id else { return false }
        if let old = try Row.fetchOne(db, sql: "SELECT sessionID,sequence FROM epubProgress WHERE bookID=?", arguments: [book.id]),
           (old["sessionID"] as String) == session.id, sequence <= (old["sequence"] as Int64) { return false }
        let data = try JSONEncoder().encode(position)
        try db.execute(sql: """
            INSERT INTO epubProgress(bookID,versionID,unit,anchor,sessionID,sequence) VALUES(?,?,?,?,?,?)
            ON CONFLICT(bookID) DO UPDATE SET versionID=excluded.versionID,unit=excluded.unit,
                anchor=excluded.anchor,sessionID=excluded.sessionID,sequence=excluded.sequence
            """, arguments: [book.id, position.versionID, position.unit, data, session.id, sequence])
        return true
    }

    func finishEPUB(session: ReadingSession, position: EPUBReadingPosition?, sequence: Int64,
                    token: EPUBNavigationToken?, preferences: ReaderPreferences) throws {
        let authority = epubSessions.removeValue(forKey: session.id)
        closedSessions.insert(session.id)
        defer { readerPreferenceSequences.removeValue(forKey: session.id) }
        try queue.write { db in
            guard let book = try LibraryBook.fetchOne(db, key: session.bookID), book.activeSession == session.id else { return }
            if let position, let token, let authority, authority.ready, authority.token == token,
               position.path == token.path {
                try position.validate(in: authority.package)
                _ = try Self.saveEPUBRow(db, session: session, position: position, sequence: sequence)
            }
            let data = try JSONEncoder().encode(preferences.validated)
            try db.execute(sql: "INSERT INTO preferences(id,data) VALUES(1,?) ON CONFLICT(id) DO UPDATE SET data=excluded.data", arguments: [data])
            try db.execute(sql: "UPDATE books SET activeSession=NULL WHERE id=? AND activeSession=?", arguments: [session.bookID, session.id])
        }
    }
}

extension LibraryStore {
    func abandonEPUB(session: ReadingSession) throws {
        epubSessions.removeValue(forKey: session.id)
        closedSessions.insert(session.id)
        readerPreferenceSequences.removeValue(forKey: session.id)
        try queue.write { db in
            try db.execute(sql: "UPDATE books SET activeSession=NULL WHERE id=? AND activeSession=?", arguments: [session.bookID, session.id])
        }
    }
}

// Bookmark operations never use the reading-progress transaction or its sequence counter.
extension LibraryStore {
    private static let epubBookmarkLimit = 1024 // Per book/version/unit; list never silently truncates.

    private func bookmarkPackage(_ session: ReadingSession, token: EPUBNavigationToken? = nil) throws -> EPUBPackage {
        try Task.checkCancellation()
        guard let authority = epubSessions[session.id], !closedSessions.contains(session.id),
              authority.package.sourceSHA256 == session.bookID,
              authority.package.versionID == session.versionID else { throw EPUBError.staleSession }
        if let token {
            guard authority.ready, authority.token == token, token.sessionID == session.id else { throw EPUBError.staleSession }
        }
        return authority.package
    }

    // Read the durable authority inside the same DB snapshot/transaction as the bookmark operation.
    private static func requireBookmarkSession(_ db: Database, _ session: ReadingSession) throws {
        guard try Int.fetchOne(db, sql: """
            SELECT 1 FROM books b JOIN bookFormats f ON f.bookID=b.id JOIN epubPackages p ON p.bookID=b.id
            WHERE b.id=? AND b.versionID=? AND b.activeSession=? AND f.format='epub' AND p.versionID=b.versionID
            """, arguments: [session.bookID, session.versionID, session.id]) != nil else { throw EPUBError.staleSession }
    }

    func addEPUBBookmark(session: ReadingSession, position: EPUBReadingPosition, title: String,
                         token: EPUBNavigationToken) throws -> Bool {
        let package = try bookmarkPackage(session, token: token)
        guard token.path.utf8.elementsEqual(position.path.utf8),
              package.spine.contains(where: { $0.utf8.elementsEqual(position.path.utf8) }) else { throw EPUBError.invalidPosition }
        try position.validate(in: package)
        guard title.utf8.count <= 1024 else { throw EPUBError.limitExceeded }
        return try queue.write { db in
            try Self.requireBookmarkSession(db, session)
            try db.execute(sql: """
                INSERT INTO epubBookmarks(id,bookID,versionID,unit,path,node,utf16Offset,viewportOffset,title,createdAt)
                VALUES(?,?,?,?,?,?,?,?,?,?) ON CONFLICT(bookID,versionID,unit,path,node,utf16Offset) DO NOTHING
                """, arguments: [UUID().uuidString, session.bookID, session.versionID, position.unit,
                                  position.path, position.node, position.utf16Offset, position.viewportOffset,
                                  title, Date().timeIntervalSince1970])
            guard db.changesCount == 1 else { return false }
            // Check after insert so a duplicate at capacity still returns false. Throw rolls back only this insert.
            guard try Int.fetchOne(db, sql: """
                SELECT 1 FROM epubBookmarks WHERE bookID=? AND versionID=? AND unit=? LIMIT 1 OFFSET ?
                """, arguments: [session.bookID, session.versionID, position.unit, Self.epubBookmarkLimit]) == nil else {
                throw EPUBError.limitExceeded
            }
            return true
        }
    }

    func epubBookmarks(session: ReadingSession) throws -> [EPUBBookmark] {
        _ = try bookmarkPackage(session)
        return try queue.read { db in
            try Self.requireBookmarkSession(db, session)
            let records = try EPUBBookmarkRecord.fetchAll(db, sql: """
                SELECT * FROM epubBookmarks WHERE bookID=? AND versionID=? AND unit=?
                ORDER BY createdAt DESC, id ASC LIMIT ?
                """, arguments: [session.bookID, session.versionID, EPUBFormat.positionUnit, Self.epubBookmarkLimit + 1])
            guard records.count <= Self.epubBookmarkLimit else { throw EPUBError.limitExceeded }
            return records.map(\.bookmark)
        }
    }

    func epubBookmarkPosition(session: ReadingSession, id: String) throws -> EPUBReadingPosition {
        let package = try bookmarkPackage(session)
        return try queue.read { db in
            try Self.requireBookmarkSession(db, session)
            guard let record = try EPUBBookmarkRecord.fetchOne(db, sql: """
                SELECT * FROM epubBookmarks WHERE bookID=? AND versionID=? AND unit=? AND id=?
                """, arguments: [session.bookID, session.versionID, EPUBFormat.positionUnit, id]) else { throw EPUBError.invalidPosition }
            let position = record.bookmark.position
            try position.validate(in: package)
            return position
        }
    }

    func deleteEPUBBookmark(session: ReadingSession, id: String) throws {
        _ = try bookmarkPackage(session)
        try queue.write { db in
            try Self.requireBookmarkSession(db, session)
            try db.execute(sql: """
                DELETE FROM epubBookmarks WHERE bookID=? AND versionID=? AND unit=? AND id=?
                """, arguments: [session.bookID, session.versionID, EPUBFormat.positionUnit, id])
            guard db.changesCount == 1 else { throw EPUBError.invalidPosition }
        }
    }
}

private struct EPUBBookmarkRecord: FetchableRecord, Decodable {
    let id, bookID, versionID, unit, path, title: String
    let node, utf16Offset: Int
    let viewportOffset: Double?
    let createdAt: Double

    var bookmark: EPUBBookmark {
        let position = EPUBReadingPosition(bookID: bookID, versionID: versionID, path: path, node: node,
                                           utf16Offset: utf16Offset, unit: unit, viewportOffset: viewportOffset)
        return EPUBBookmark(id: id, position: position, title: title, createdAt: Date(timeIntervalSince1970: createdAt))
    }
}

extension LibraryStore {
    /// The only destructive catalog decision. No filesystem mutation or suspension before commit.
    func deleteBook(_ requested: LibraryBook) throws -> [ManagedRemoval] {
        try Task.checkCancellation()
        guard readerOpens[requested.id] == nil, derivedBuilds[requested.id] == nil else { throw LibraryError.bookInUse }
        let token = UUID().uuidString
        let removals = try queue.write { db -> [ManagedRemoval] in
            guard Self.isBookID(requested.id), let book = try LibraryBook.fetchOne(db, key: requested.id),
                  book.versionID == requested.versionID, book.format == requested.format,
                  book.addedAt == requested.addedAt else { throw LibraryError.missingBook }
            guard book.activeSession == nil else { throw LibraryError.bookInUse }
            let discriminator = try String.fetchOne(db, sql: "SELECT format FROM bookFormats WHERE bookID=?", arguments: [book.id])
            // New TXT imports have no v6 row; migrated TXT and every EPUB do.
            guard (discriminator ?? "txt") == book.format.rawValue else { throw LibraryError.changedFile }
            var jobs = [ManagedRemoval(kind: book.format == .txt ? .txt : .epub, name: book.id, token: token)]
            if let generation = try String.fetchOne(db, sql: "SELECT generation FROM derivedArtifacts WHERE bookID=?", arguments: [book.id]),
               DerivedBookFormat.isGeneration(generation) {
                jobs.append(.init(kind: .pack, name: generation, token: token))
            }
            if book.format == .epub {
                if let directory = try String.fetchOne(db, sql: "SELECT directory FROM epubReadyVersions WHERE bookID=?", arguments: [book.id]),
                   UUID(uuidString: directory)?.uuidString == directory {
                    jobs.append(.init(kind: .ready, name: directory, token: token))
                }
                if book.versionID.hasPrefix(book.id + ":") {
                    jobs.append(.init(kind: .publication, name: book.versionID, token: token))
                    jobs.append(.init(kind: .content, name: book.versionID, token: token))
                }
            }
            for job in jobs { try job.enqueue(db) }
            // All reading state, package/cover, format and index tables reference books ON DELETE CASCADE.
            guard try LibraryBook.deleteOne(db, key: book.id) else { throw LibraryError.missingBook }
            try Task.checkCancellation()
            return jobs
        }
        readerOpens.removeValue(forKey: requested.id)
        derivedBuilds.removeValue(forKey: requested.id) // Staging/reservation stays owned by its producer.
        epubSessions = epubSessions.filter { $0.value.package.sourceSHA256 != requested.id }
        return removals
    }

    func pendingRemovals() throws -> [ManagedRemoval] {
        try queue.read { try ManagedRemoval.fetchAll($0, sql: "SELECT * FROM managedRemovals") }
    }

    private func retryLocalRemoval(kind: ManagedRemoval.Kind, name: String) throws {
        if let job = try queue.read({ try ManagedRemoval.fetchOne($0, sql: "SELECT * FROM managedRemovals WHERE kind=? AND name=?", arguments: [kind.rawValue, name]) }) {
            _ = try reclaimLocal(job)
        }
    }

    /// Don't adopt or overwrite arbitrary orphans. Only retry an unlink authorized by a committed delete.
    private func prepareDeletedDestination(kind: ManagedRemoval.Kind, id: String) throws {
        try EPUBReadyArtifact.requireDirectory(root)
        try EPUBReadyArtifact.requireDirectory(root.appendingPathComponent("Books"))
        try retryLocalRemoval(kind: kind, name: id)
    }

    /// Return true only for a pool-owned job that still needs processing. Guard both replay and
    /// path reuse with the live SQLite record, never with a cached book or a caller-supplied URL.
    private func reclaimLocal(_ job: ManagedRemoval) throws -> Bool {
        try queue.write { db in
            guard try String.fetchOne(db, sql: "SELECT token FROM managedRemovals WHERE kind=? AND name=?",
                                      arguments: [job.kind.rawValue, job.name]) == job.token else { return false }
            try EPUBReadyArtifact.requireDirectory(root)
            switch job.kind {
            case .txt, .epub:
                guard Self.isBookID(job.name) else { throw LibraryError.missingBook }
                if try String.fetchOne(db, sql: "SELECT id FROM books WHERE id=? COLLATE NOCASE", arguments: [job.name]) == nil {
                    let url = try job.kind == .txt ? fileURL(bookID: job.name) : epubFileURL(bookID: job.name)
                    if try ManagedFile.exists(url.deletingLastPathComponent(), as: .typeDirectory) {
                        try ManagedFile.remove(url, as: .typeRegular)
                    }
                }
            case .pack:
                guard DerivedBookFormat.isGeneration(job.name) else { throw DerivedStorageError.corruptArtifact }
                if try String.fetchOne(db, sql: "SELECT bookID FROM derivedArtifacts WHERE generation=? COLLATE NOCASE", arguments: [job.name]) == nil,
                   try ManagedFile.exists(derivedRoot, as: .typeDirectory) {
                    let url = try derivedURL(generation: job.name, staging: false)
                    guard try DerivedPackPin.unlinkIfUnpinned(url, generation: job.name) else { return false }
                }
            case .ready:
                guard UUID(uuidString: job.name)?.uuidString == job.name else { throw EPUBError.corruptResource }
                if try String.fetchOne(db, sql: "SELECT bookID FROM epubReadyVersions WHERE directory=? COLLATE NOCASE", arguments: [job.name]) == nil { return true }
            case .publication, .content:
                if try String.fetchOne(db, sql: "SELECT id FROM books WHERE versionID=?", arguments: [job.name]) == nil {
                    if job.kind == .content { return true }
                    try EPUBPublicationCache.removeIfMatching(version: job.name, cache: epubCacheURL())
                }
            }
            try job.finish(db)
            return false
        }
    }

    // An unlink failure cannot turn a committed delete into a failed catalog operation. The
    // ticket is retried on default library open; a source collision is also retried before import.
    func reclaim(_ jobs: [ManagedRemoval]) async {
        for job in jobs {
            do {
                guard try reclaimLocal(job) else { continue }
                switch job.kind {
                case .ready:
                    guard try await EPUBContentPool.shared.retireReady(directory: job.name, root: epubReadyURL()) else { continue }
                case .content:
                    guard try await EPUBContentPool.shared.retireContent(version: job.name, root: epubContentPoolURL()) else { continue }
                default: continue
                }
                try finishPoolRemoval(job)
            } catch { continue }
        }
    }

    private func finishPoolRemoval(_ job: ManagedRemoval) throws {
        try queue.write { try job.finish($0) }
    }
}

extension LibraryStore {
    /// Returns the persisted branch in play order; never regenerates its narration.
    public func storyTurns(sessionID: UUID) throws -> [StoryTurn] {
        try StoryTurnError.protect {
            try queue.read { db in try StoryTurnRows.list(sessionID: sessionID, in: db) }
        }
    }

    func canIllustrate(sessionID: UUID, expected: StoryTurn) throws -> Bool {
        try StoryTurnError.protect { try queue.read { db in
            guard try Self.savedTurn(sessionID: sessionID, turnID: expected.id, in: db) == expected else { throw StoryTurnError.staleCount }
            return try Int.fetchOne(db, sql: "SELECT 1 FROM storyRecallClips WHERE turnID=? LIMIT 1", arguments: [expected.id.uuidString]) == nil
        } }
    }

    private static func savedTurn(sessionID: UUID, turnID: UUID, in db: Database) throws -> StoryTurn {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT t.sequence, t.action, t.narration, o.modelName FROM storyTurns t
            LEFT JOIN storyModelOrigins o ON o.turnID=t.id WHERE t.sessionID=? AND t.id=?
            """, arguments: [sessionID.uuidString, turnID.uuidString]) else { throw StoryTurnError.staleCount }
        return StoryTurn(id: turnID, sequence: row["sequence"], action: row["action"],
                         narration: row["narration"], modelName: row["modelName"])
    }

    public func editStoryTurn(sessionID: UUID, turnID: UUID, action: String?, narration: String?, expected: StoryTurn? = nil) async throws -> StoryTurn {
        try editTurn(sessionID: sessionID, turnID: turnID, action: action, narration: narration, expected: expected)
    }

    public func updateStoryTurnNarration(sessionID: UUID, turnID: UUID, narration: String) throws {
        _ = try editTurn(sessionID: sessionID, turnID: turnID, action: nil, narration: narration)
    }

    private func editTurn(sessionID: UUID, turnID: UUID, action: String?, narration: String?, expected: StoryTurn? = nil) throws -> StoryTurn {
        for case let text? in [action, narration] where text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw StoryTurnError.invalidAction
        }
        return try StoryTurnError.protect {
            try queue.write { db in
                if let expected, try Self.savedTurn(sessionID: sessionID, turnID: turnID, in: db) != expected { throw StoryTurnError.staleCount }
                try db.execute(sql: """
                    UPDATE storyTurns SET action=COALESCE(?,action), narration=COALESCE(?,narration)
                    WHERE sessionID=? AND id=?
                    """, arguments: [action, narration, sessionID.uuidString, turnID.uuidString])
                let turn = try Self.savedTurn(sessionID: sessionID, turnID: turnID, in: db)
                try Task.checkCancellation()
                return turn
            }
        }
    }

    public func popLastStoryTurn(sessionID: UUID, expectedCount: Int) async throws -> StoryTurn {
        try popTurn(sessionID: sessionID, expectedCount: expectedCount, expectedID: nil)
    }

    public func deleteLatestStoryTurn(sessionID: UUID, turnID: UUID, expectedCount: Int) throws {
        _ = try popTurn(sessionID: sessionID, expectedCount: expectedCount, expectedID: turnID)
    }

    private func popTurn(sessionID: UUID, expectedCount: Int, expectedID: UUID?) throws -> StoryTurn {
        try StoryTurnError.protect {
            try queue.write { db in
                let key = sessionID.uuidString
                guard let id = try String.fetchOne(db, sql: """
                    SELECT id FROM storyTurns WHERE sessionID=? AND ?=(SELECT COUNT(*) FROM storyTurns WHERE sessionID=?)
                    ORDER BY sequence DESC LIMIT 1
                    """, arguments: [key, expectedCount, key]) else { throw StoryTurnError.staleCount }
                guard let turnID = UUID(uuidString: id) else { throw StoryTurnError.storage }
                if let expectedID, expectedID != turnID { throw StoryTurnError.staleCount }
                let turn = try Self.savedTurn(sessionID: sessionID, turnID: turnID, in: db)
                // Deleting the owner cascades through storyModelOrigins to storyMemoryJobs.
                try db.execute(sql: "DELETE FROM storyTurns WHERE sessionID=? AND id=?", arguments: [key, id])
                guard db.changesCount == 1 else { throw StoryTurnError.staleCount }
                try Task.checkCancellation()
                return turn
            }
        }
    }

    public func storyMemoryPending(sessionID: UUID) throws -> [StoryTurn] {
        try StoryTurnError.protect { try queue.read { try StoryMemoryRows.pending(sessionID, in: $0) } }
    }

    public func applyMemory(sessionID: UUID, turnID: UUID, narration: String, changes: [StoryMemoryFact]) throws {
        do {
            try queue.write { db in
                try StoryMemoryRows.apply(sessionID, turnID: turnID, narration: narration, changes: changes, in: db)
            }
        } catch is DatabaseError { throw StoryTurnError.storage }
    }

    func storyMemoryContext(sessionID: UUID, action: String, recentStart: Int, expectedTurns: Int? = nil) throws -> StorySceneMemory {
        do {
            return try queue.read { db in
                try StoryMemoryRows.context(sessionID, action: action, recentStart: recentStart, expectedTurns: expectedTurns, in: db)
            }
        } catch is DatabaseError { throw StoryTurnError.storage }
    }

    func checkGenerationDraft(_ draft: StoryGenerationDraft) throws {
        try StoryTurnError.protect { try queue.read { db in try StoryGenerationRows.check(draft, in: db) } }
    }

    func commitStoryGeneration(_ draft: StoryGenerationDraft, text: String, variableUpdates: [String: String],
                               toolState: StoryBranchToolState, removedVariables: Set<String> = [],
                               worldBookActivations: Set<String> = []) throws -> StoryTurn {
        try StoryTurnError.protect {
            try queue.write { db in
                let turn = try StoryGenerationRows.commit(draft, text: text, in: db)
                for entryID in worldBookActivations {
                    // A row deleted since preview no longer has a timer. Never activate another branch's row.
                    try db.execute(sql: """
                        INSERT INTO storyWorldBookActivations(turnID, entryID)
                        SELECT ?, id FROM storyWorldBookEntries WHERE id=? AND (sessionID IS NULL OR sessionID=?)
                        """, arguments: [turn.id.uuidString, entryID, draft.session.id.uuidString])
                }
                if !variableUpdates.isEmpty || !removedVariables.isEmpty {
                    // A snapshot import may have occurred since preview: merge into the current row.
                    let current = try Self.variables(draft.session.id, in: db)
                    var values = current.values.merging(variableUpdates) { _, update in update }
                    for key in removedVariables { values.removeValue(forKey: key) }
                    try Self.saveVariables(.init(sessionID: current.sessionID, values: values), in: db)
                }
                for row in toolState.entryUpdates.values {
                    guard row.sessionID == draft.session.id.uuidString else { throw StoryTurnError.staleCount }
                    if let original = toolState.originals[row.id] {
                        guard try StoryWorldBookRecord.fetchOne(db, key: row.id) == original else { throw StoryTurnError.staleCount }
                        try row.update(db)
                    } else {
                        try row.insert(db)
                    }
                }
                try Task.checkCancellation()
                return turn
            }
        }
    }

    /// Appends only if this live branch still has the caller's expected number of turns.
    public func playStoryTurn(sessionID: UUID, expectedCount: Int, action: String) async throws -> StoryTurn {
        let turn = try appendOfflineTurn(sessionID: sessionID, expectedCount: expectedCount, action: action)
        if let session = try? taskSession(sessionID) {
            await runDuePresetTasks(session: session, presetID: session.presetID, turn: turn)
        }
        return turn
    }

    private func appendOfflineTurn(sessionID: UUID, expectedCount: Int, action: String) throws -> StoryTurn {
        try StoryTurnError.protect {
            try queue.write { db in
                try StoryTurnRows.play(sessionID: sessionID, expectedCount: expectedCount, action: action, in: db)
            }
        }
    }
}

public struct StoryWorldBookRecord: Codable, Identifiable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "storyWorldBookEntries"
    public let id: String
    public let sessionID: String?
    public var keywords: [String], content: String, constant: Bool, priority: Int, scanDepth: Int
    public var position: StoryWorldBook.Position, enabled: Bool
    public var groupName: String?
    public var spoilerGuard: Bool
    public var triggers: StoryWorldBook.Triggers?

    public init(id: String = UUID().uuidString, sessionID: UUID? = nil, keywords: [String] = [], content: String,
                constant: Bool = false, priority: Int = 0, scanDepth: Int = 4,
                position: StoryWorldBook.Position = .beforeHistory, enabled: Bool = true, groupName: String? = nil,
                spoilerGuard: Bool = false) {
        self.groupName = groupName; self.spoilerGuard = spoilerGuard
        self.id = id; self.sessionID = sessionID?.uuidString; self.keywords = keywords; self.content = content
        self.constant = constant; self.priority = priority; self.scanDepth = scanDepth; self.position = position; self.enabled = enabled
    }

    /// Shared by standalone, character-card, and initial-session imports.
    public init(entry: StoryWorldBook.Entry, sessionID: UUID?) {
        self.init(sessionID: sessionID, keywords: entry.keywords, content: entry.content,
                  constant: entry.constant, priority: entry.order, scanDepth: max(0, entry.scanDepth ?? 4),
                  position: entry.position, enabled: entry.enabled, groupName: entry.groupName,
                  spoilerGuard: entry.spoilerGuard)
        self.triggers = entry.triggers
    }

    var entry: StoryWorldBook.Entry {
        var value = StoryWorldBook.Entry(content, enabled: enabled, constant: constant, keywords: keywords, position: position, order: priority, groupName: groupName, spoilerGuard: spoilerGuard)
        value.scanDepth = scanDepth
        value.sessionID = sessionID.flatMap(UUID.init(uuidString:)); value.recordID = id
        if let triggers { value.triggers = triggers }
        return value
    }
}

public struct StoryRegexRecord: Codable, Identifiable, Equatable, Sendable, FetchableRecord, PersistableRecord {
    public static let databaseTableName = "storyRegexRules"
    public let id: String
    public let sessionID: String?
    public var name: String, pattern: String, replacement: String
    public var stage: StoryRegexPipeline.Stage, priority: Int, enabled: Bool

    public init(id: String = UUID().uuidString, sessionID: UUID? = nil, name: String, pattern: String, replacement: String,
                stage: StoryRegexPipeline.Stage, priority: Int = 0, enabled: Bool = true) {
        self.id = id; self.sessionID = sessionID?.uuidString; self.name = name; self.pattern = pattern
        self.replacement = replacement; self.stage = stage; self.priority = priority; self.enabled = enabled
    }

    func rule() throws -> StoryRegexPipeline.Rule {
        try .init(stage, pattern: pattern, replacement: replacement, order: priority, enabled: enabled)
    }
}

extension LibraryStore {
    // nil lists global rows only; a session lists both global and local rows. Preserve insertion order on ties.
    private static func applicable<R: FetchableRecord & TableRecord>(_ type: R.Type, to sessionID: UUID?, in db: Database) throws -> [R] {
        try R.fetchAll(db, sql: "SELECT * FROM \(R.databaseTableName) WHERE sessionID IS NULL OR sessionID = ? ORDER BY priority, rowid",
                       arguments: [sessionID?.uuidString])
    }

    public func storyWorldBookEntries(sessionID: UUID? = nil) throws -> [StoryWorldBookRecord] {
        try queue.read { try Self.applicable(StoryWorldBookRecord.self, to: sessionID, in: $0) }
    }

    public func saveStoryWorldBookEntry(_ entry: StoryWorldBookRecord) throws {
        try queue.write { db in
            var row = entry
            // Older editors reconstruct basic fields. An absent payload is not a request to clear it.
            if row.triggers == nil { row.triggers = try StoryWorldBookRecord.fetchOne(db, key: row.id)?.triggers }
            try row.save(db)
        }
    }

    func insertStoryWorldBookEntries(_ records: [StoryWorldBookRecord]) throws {
        try queue.write { db in
            for row in records { try row.insert(db) }
        }
    }

    func applyStoryAnalysis(_ entries: [StoryBranchAnalysis.Entry], originals: [StoryWorldBookRecord],
                            sessionID: UUID, summary: StorySummaryDraft?) throws {
        try queue.write { db in
            for update in entries {
                let text = update.content.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { throw StoryGenerationError.incomplete }
                if let id = update.id {
                    guard var row = originals.first(where: { $0.id == id && $0.sessionID == sessionID.uuidString }),
                          try StoryWorldBookRecord.fetchOne(db, key: id) == row else { throw StoryTurnError.staleCount }
                    row.content = text
                    if let keywords = update.keywords { row.keywords = keywords }
                    try row.update(db)
                } else {
                    let keywords = update.keywords ?? []
                    try StoryWorldBookRecord(sessionID: sessionID, keywords: keywords, content: text, constant: keywords.isEmpty).insert(db)
                }
            }
            if let summary {
                try db.execute(sql: "INSERT INTO storyAnalysisSummaries(turnID, text) VALUES (?, ?)",
                               arguments: [summary.turnID.uuidString, summary.text])
            }
            try Task.checkCancellation()
        }
    }

    func storyVectorRows(sessionID: UUID, space: String) throws -> [Int: StoryVectorRow] {
        try StoryTurnError.protect {
            try queue.read { db in
                let rows = try Row.fetchAll(db, sql: """
                    SELECT turnSequence, textSnippet, vectorJSON FROM storyVectorMemory WHERE sessionID=? AND spaceID=?
                    """, arguments: [sessionID.uuidString, space])
                var result: [Int: StoryVectorRow] = [:]
                for row in rows {
                    let sequence: Int = row["turnSequence"], json: String = row["vectorJSON"]
                    let vector = try JSONDecoder().decode([Double].self, from: Data(json.utf8))
                    result[sequence] = StoryVectorRow(sequence: sequence, snippet: row["textSnippet"], vector: vector)
                }
                return result
            }
        }
    }

    func saveStoryVectors(_ rows: [StoryVectorRow], sessionID: UUID, space: String) throws {
        try StoryTurnError.protect {
            try queue.write { db in
                for row in rows {
                    try Task.checkCancellation()
                    let json = String(decoding: try JSONEncoder().encode(row.vector), as: UTF8.self)
                    try db.execute(sql: """
                        INSERT INTO storyVectorMemory(sessionID, turnSequence, textSnippet, vectorJSON, spaceID)
                        VALUES (?, ?, ?, ?, ?) ON CONFLICT(sessionID, turnSequence) DO UPDATE SET
                        textSnippet=excluded.textSnippet, vectorJSON=excluded.vectorJSON, spaceID=excluded.spaceID
                        """, arguments: [sessionID.uuidString, row.sequence, row.snippet, json, space])
                }
            }
        }
    }

    func savedStorySummaries(sessionID: UUID) throws -> [StorySummaryDraft] {
        try queue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT a.turnID, a.text FROM storyAnalysisSummaries a JOIN storyTurns t ON t.id=a.turnID
                WHERE t.sessionID=? ORDER BY t.sequence, a.rowid
                """, arguments: [sessionID.uuidString])
            return try rows.map { row in
                guard let turnID = UUID(uuidString: row["turnID"]) else { throw StoryTurnError.storage }
                return StorySummaryDraft(sessionID: sessionID, turnID: turnID, text: row["text"])
            }
        }
    }

    public func deleteStoryWorldBookEntry(id: String) throws {
        try queue.write { _ = try StoryWorldBookRecord.deleteOne($0, key: id) }
    }

    public func storyRegexRules(sessionID: UUID? = nil) throws -> [StoryRegexRecord] {
        try queue.read { try Self.applicable(StoryRegexRecord.self, to: sessionID, in: $0) }
    }

    public func saveStoryRegexRule(_ rule: StoryRegexRecord) throws {
        _ = try rule.rule() // Reject invalid expressions before publishing an unusable configuration.
        try queue.write { try rule.save($0) }
    }

    public func deleteStoryRegexRule(id: String) throws {
        try queue.write { _ = try StoryRegexRecord.deleteOne($0, key: id) }
    }

    private static func variables(_ id: UUID, in db: Database) throws -> StoryVariableSnapshot {
        guard let data = try Data.fetchOne(db, sql: "SELECT snapshot FROM storyVariableSnapshots WHERE sessionID = ?", arguments: [id.uuidString])
        else { return .init(sessionID: id, values: [:]) }
        let snapshot = try JSONDecoder().decode(StoryVariableSnapshot.self, from: data)
        guard snapshot.sessionID == id else { throw StoryTurnError.storage }
        return snapshot
    }

    private static func saveVariables(_ snapshot: StoryVariableSnapshot, in db: Database) throws {
        let data = try JSONEncoder().encode(snapshot)
        try db.execute(sql: """
            INSERT INTO storyVariableSnapshots(sessionID, snapshot) VALUES(?, ?)
            ON CONFLICT(sessionID) DO UPDATE SET snapshot = excluded.snapshot
            """, arguments: [snapshot.sessionID.uuidString, data])
    }

    private func taskSession(_ id: UUID) throws -> StorySession {
        try queue.read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM storySessions WHERE id=?", arguments: [id.uuidString])
            else { throw StoryTurnError.unavailableSession }
            return try StoryRows.decode(row)
        }
    }

    private static func auxiliaryConfiguration(profileID: UUID?) -> StoryModelConfiguration? {
        if let profileID, let configuration = try? StoryModelVault.loadConfiguration(forProfileID: profileID) {
            return configuration
        }
        return try? StoryModelVault.loadSummaryConfiguration()
    }

    private static func resolveTaskConfiguration(for task: StoryPresetScheduledTask?, fallback: StoryModelConfiguration? = nil) -> StoryModelConfiguration? {
        auxiliaryConfiguration(profileID: task?.assignedProfileID) ?? fallback
    }

    public static func resolvedTaskConfiguration(for task: StoryPresetScheduledTask?, fallback: StoryModelConfiguration) -> StoryModelConfiguration {
        resolveTaskConfiguration(for: task) ?? fallback
    }

    private static func auxiliaryModelTransport(configuration: StoryModelConfiguration?) throws -> StoryModelTransport {
        guard let configuration else { return try StoryModelTransport.direct() }
        return StoryModelTransport(configuration: configuration) { config, body in
            try await StoryModelTransport.complete(configuration: config, body: body, requireDirectApproval: true) { _ in }
        }
    }

    /// A standalone completion: no branch history is sent and no turn or variables are committed.
    public func runStoryHostRawGeneration(sessionID: UUID, prompt: String, systemPrompt: String? = nil,
                                          transport: StoryModelTransport? = nil) async throws -> String {
        try await runStoryHostRawGeneration(sessionID: sessionID, prompt: prompt, systemPrompt: systemPrompt,
                                            profileID: nil, transport: transport)
    }

    public func runStoryHostRawGeneration(sessionID: UUID, prompt: String, systemPrompt: String? = nil,
                                          profileID: UUID?, transport: StoryModelTransport? = nil) async throws -> String {
        try Task.checkCancellation()
        _ = try taskSession(sessionID)
        _ = try StoryGenerationBuilder.validatedAction(prompt)
        let transport = try transport ?? Self.auxiliaryModelTransport(configuration: Self.auxiliaryConfiguration(profileID: profileID))
        let config = transport.configuration
        var messages = [[String: String]]()
        if let systemPrompt { messages.append(["role": "system", "content": systemPrompt]) }
        messages.append(["role": "user", "content": prompt])
        let body = try JSONSerialization.data(withJSONObject: ["model": config.model, "stream": config.runtime.streamEnabled,
                                                               "messages": messages] as [String: Any])
        guard body.count <= StoryBuffer.maxBytes else { throw StoryGenerationError.budget }
        let reply = try await transport.fetch(config, body)
        try Task.checkCancellation()
        guard reply.utf8.count <= StoryModelSSEParser.maxBytes else { throw StoryGenerationError.budget }
        return reply
    }

    public func runStoryPresetScheduledTask(sessionID: UUID, taskID: String,
                                            transport: StoryModelTransport? = nil) async throws -> [String: String] {
        try await runStoryPresetScheduledTask(sessionID: sessionID, taskID: taskID, fallbackPresetID: nil, transport: transport)
    }

    public func runStoryPresetScheduledTask(sessionID: UUID, taskID: String, fallbackPresetID: String?,
                                            transport: StoryModelTransport? = nil) async throws -> [String: String] {
        let session = try taskSession(sessionID)
        guard let id = session.presetID ?? fallbackPresetID else { throw StoryPresetStorageError.unavailable }
        let preset = try storyPreset(id: id)
        guard let task = preset.scheduledTasks.first(where: { $0.id == taskID }) ?? preset.scheduledTasks.first(where: { $0.name == taskID })
        else { throw StoryPresetStorageError.unavailable }
        let updates = try await execute(task, source: .preset(preset), session: session, expectedTurn: nil, transport: transport)
        await StoryAuxiliaryModelNoticeCenter.shared.clear(sessionID: sessionID, kind: .scheduledTask, taskID: task.id, source: .preset(id))
        return updates
    }

    public func runStoryCustomScheduledTask(sessionID: UUID, task: StoryPresetScheduledTask,
                                            transport: StoryModelTransport? = nil) async throws -> [String: String] {
        let session = try taskSession(sessionID)
        let character = StoryCustomTaskScope.character(sessionID)
        let scope: StoryCustomTaskScope = !StoryCustomScheduledTaskStore.load(scope: character).contains(task)
            && StoryCustomScheduledTaskStore.load(scope: .global).contains(task) ? .global : character
        let resolved = transport.map {
            StoryModelTransport(configuration: Self.resolvedTaskConfiguration(for: task, fallback: $0.configuration), fetch: $0.fetch)
        }
        return try await execute(task, source: .custom(scope), session: session, expectedTurn: nil, transport: resolved)
    }

    func retryAuxiliaryScheduledTask(_ failure: StoryAuxiliaryModelFailure) async throws -> [String: String] {
        guard let taskID = failure.taskID, let source = failure.source else { throw StoryPresetStorageError.unavailable }
        let session = try taskSession(failure.sessionID)
        let tasks: [StoryPresetScheduledTask], executionSource: TaskSource
        switch source {
        case .preset(let id):
            let preset = try storyPreset(id: id)
            tasks = preset.scheduledTasks; executionSource = .preset(preset)
        case .custom(let scope):
            tasks = StoryCustomScheduledTaskStore.load(scope: scope); executionSource = .custom(scope)
        }
        guard let task = tasks.first(where: { $0.id == taskID && !$0.disabled }) else { throw StoryPresetStorageError.unavailable }
        // This one request is an explicit native retry of the selected notice, not a script or automatic hook.
        let config: StoryModelConfiguration
        if let id = task.assignedProfileID {
            guard let selected = try StoryModelVault.loadConfiguration(forProfileID: id) else { throw StoryModelVaultError.configurationChanged }
            config = selected
        } else if let selected = try StoryModelVault.loadSummaryConfiguration() ?? StoryModelVault.load() { config = selected }
        else { throw StoryModelVaultError.configurationChanged }
        let manual = StoryModelTransport(configuration: config) { selected, body in
            try await StoryModelTransport.complete(configuration: selected, body: body) { _ in }
        }
        let updates = try await execute(task, source: executionSource, session: session, expectedTurn: nil, transport: manual)
        await StoryAuxiliaryModelNoticeCenter.shared.clear(sessionID: session.id, kind: .scheduledTask, taskID: taskID, source: source)
        return updates
    }

    private enum TaskSource {
        case preset(StoryPresetVersion)
        case custom(StoryCustomTaskScope)

        var archiveNamespace: String {
            switch self {
            case .preset(let preset): preset.summary.id
            case .custom(.global): "global"
            case .custom(.character): "character"
            }
        }
    }

    func runDuePresetTasks(session: StorySession, presetID: String?, turn: StoryTurn,
                           defaultsSuiteName: String? = nil,
                           transportForTask: (@Sendable (StoryPresetScheduledTask) -> StoryModelTransport)? = nil) async {
        guard Self.areScheduledTasksEnabled(defaultsSuiteName: defaultsSuiteName) else { return }
        func run(_ tasks: [StoryPresetScheduledTask], source: TaskSource) async {
            for task in tasks where !task.disabled && task.autoEnabled && !task.buttonActivated && !task.scaffold.isEmpty
                    && task.interval > 0 && turn.sequence.isMultiple(of: task.interval) {
                // A browser-only helper is not a scheduled native model task.
                if task.commands.contains("<<taskjs>>"), StoryTavernPluginMapper.isBrowserOnly(task.commands) { continue }
                guard !Task.isCancelled else { return }
                // A follow-up failure cannot undo a committed turn or prevent another independent task.
                let transport = transportForTask?(task)
                do {
                    _ = try await execute(task, source: source, session: session, expectedTurn: turn.id,
                                          transport: transport, defaultsSuiteName: defaultsSuiteName)
                } catch is CancellationError { continue }
                catch {
                    guard !Task.isCancelled else { return }
                    let origin: StoryAuxiliaryModelFailure.Source
                    switch source {
                    case .preset(let preset): origin = .preset(preset.summary.id)
                    case .custom(let scope): origin = .custom(scope)
                    }
                    let model = transport?.configuration.model ?? Self.resolveTaskConfiguration(for: task)?.model
                    await StoryAuxiliaryModelNoticeCenter.shared.report(.init(kind: .scheduledTask, sessionID: session.id, taskID: task.id, taskName: task.name, modelName: model, error: error, source: origin))
                }
            }
        }
        if let presetID, let preset = try? storyPreset(id: presetID) {
            await run(preset.scheduledTasks, source: .preset(preset))
        }
        for scope in [StoryCustomTaskScope.global, .character(session.id)] {
            await run(Self.customScheduledTasks(scope: scope, defaultsSuiteName: defaultsSuiteName), source: .custom(scope))
        }
    }

    private static func areScheduledTasksEnabled(defaultsSuiteName: String?) -> Bool {
        let defaults = defaultsSuiteName.flatMap { UserDefaults(suiteName: $0) } ?? .standard
        return StoryCustomScheduledTaskStore.isMasterEnabled(defaults: defaults)
    }

    private static func customScheduledTasks(scope: StoryCustomTaskScope, defaultsSuiteName: String?) -> [StoryPresetScheduledTask] {
        let defaults = defaultsSuiteName.flatMap { UserDefaults(suiteName: $0) } ?? .standard
        return StoryCustomScheduledTaskStore.load(scope: scope, defaults: defaults)
    }

    private func execute(_ task: StoryPresetScheduledTask, source: TaskSource, session: StorySession,
                         expectedTurn: UUID?, transport: StoryModelTransport?, defaultsSuiteName: String? = nil) async throws -> [String: String] {
        try Task.checkCancellation()
        guard !task.scaffold.isEmpty else { throw StoryGenerationError.unsupported }
        if case .preset(let preset) = source, !preset.summary.canSelect { throw StoryGenerationError.unsupported }
        let turns = try storyTurns(sessionID: session.id)
        if let expectedTurn, turns.last?.id != expectedTurn { throw StoryTurnError.staleCount }
        let messages = StoryPresetTaskRunner.buildMessages(for: task, session: session, profile: session.profile ?? .init(), turns: turns,
            worldBookEntries: try storyWorldBookEntries(sessionID: session.id), variables: try exportStoryVariables(sessionID: session.id).values)
        guard !messages.isEmpty else { throw StoryGenerationError.budget }
        let transport = try transport ?? Self.auxiliaryModelTransport(configuration: Self.resolveTaskConfiguration(for: task))
        let config = transport.configuration
        var payload: [String: Any] = ["model": config.model, "stream": config.runtime.streamEnabled,
                                      "messages": messages.map { ["role": $0.role, "content": $0.content] }]
        if case .preset(let preset) = source {
            for (key, raw) in preset.parameters {
                guard let value = StoryPresetSampling.value(for: key, raw: raw) else { throw StoryGenerationError.unsupported }
                payload[key] = value
            }
        }
        let body = try JSONSerialization.data(withJSONObject: payload)
        guard body.count <= StoryBuffer.maxBytes else { throw StoryGenerationError.budget }
        return try await StoryRequestMeasure.run(sessionID: session.id, role: .scheduledTask) {
            let reply = try await transport.fetch(config, body)
            guard reply.utf8.count <= StoryModelSSEParser.maxBytes else { throw StoryGenerationError.budget }
            let updates = StoryPresetTaskRunner.extractTaggedVariables(from: reply, task: task)
            if expectedTurn != nil, case .custom(let scope) = source,
               !Self.customScheduledTasks(scope: scope, defaultsSuiteName: defaultsSuiteName).contains(task) {
                throw StoryTurnError.staleCount
            }
            try self.publishTaskUpdates(updates, task: task, sessionID: session.id, source: source, latest: turns.last?.id)
            return updates
        }
    }

    private func publishTaskUpdates(_ updates: [String: String], task: StoryPresetScheduledTask, sessionID: UUID,
                                    source: TaskSource, latest: UUID?) throws {
        try queue.write { db in
            try Task.checkCancellation()
            // The transport suspended: don't publish stale history or overwrite a changed task configuration.
            let newest = try String.fetchOne(db, sql: "SELECT id FROM storyTurns WHERE sessionID=? ORDER BY sequence DESC LIMIT 1",
                                             arguments: [sessionID.uuidString])
            if case .preset(let preset) = source, try !StoryPresetRows.read(preset.summary.id, in: db).scheduledTasks.contains(task) {
                throw StoryTurnError.staleCount
            }
            guard newest == latest?.uuidString,
                  try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM storySessions WHERE id=?)", arguments: [sessionID.uuidString]) == true
            else { throw StoryTurnError.staleCount }
            guard !updates.isEmpty else { return }
            let current = try Self.variables(sessionID, in: db).values
            try Self.saveVariables(.init(sessionID: sessionID, values: current.merging(updates) { _, new in new }), in: db)
            guard task.archiveCallEnabled, task.archiveAutoSync else { return }
            for (tag, rule) in task.archiveEntries.sorted(by: { $0.key < $1.key }) where rule.enabled {
                guard let text = updates["\(task.name).\(tag)"] else { continue }
                let id = "xb:\(sessionID.uuidString):\(source.archiveNamespace):\(task.id.utf8.count):\(task.id):\(tag)"
                let position: StoryWorldBook.Position
                switch rule.position {
                case "before_char", "before_preset", "0": position = .beforePreset
                case "after_char", "after_preset", "1": position = .afterPreset
                case "an_bottom", "after_history", "at_depth", "3", "4": position = .afterHistory
                default: position = .init(rawValue: rule.position) ?? .beforeHistory
                }
                var row = StoryWorldBookRecord(id: id, sessionID: sessionID, keywords: [tag], content: text, constant: true,
                                               priority: rule.order, position: position, groupName: task.name)
                var triggers = StoryWorldBook.Triggers()
                triggers.probability = min(100, max(0, rule.probability))
                if ["at_depth", "atDepth", "4"].contains(rule.position) {
                    triggers.injectionDepth = max(0, rule.depth); triggers.injectionRole = rule.role
                }
                row.triggers = triggers
                try row.save(db)
            }
            try Task.checkCancellation()
        }
    }

    public func exportStoryVariables(sessionID: UUID) throws -> StoryVariableSnapshot {
        try queue.read { try Self.variables(sessionID, in: $0) }
    }

    public func importStoryVariables(_ snapshot: StoryVariableSnapshot) throws {
        try queue.write { try Self.saveVariables(snapshot, in: $0) }
    }

    public func deleteStoryVariables(sessionID: UUID) throws {
        try queue.write { try $0.execute(sql: "DELETE FROM storyVariableSnapshots WHERE sessionID = ?", arguments: [sessionID.uuidString]) }
    }

    func storyTavernConfiguration(for id: UUID, request: StoryTavernConfiguration) throws -> StoryTavernConfiguration {
        try queue.read { db in
            var config = request
            let entries = try Self.applicable(StoryWorldBookRecord.self, to: id, in: db)
            let rules = try Self.applicable(StoryRegexRecord.self, to: id, in: db)
            config.storedWorldBookEntries = entries
            config.worldBook.entries.removeAll { $0.sessionID != nil && $0.sessionID != id }
            config.worldBook.lastActivation.removeAll()
            if entries.contains(where: { ($0.triggers?.sticky ?? 0) > 0 || ($0.triggers?.cooldown ?? 0) > 0 }) {
                let activations = try Row.fetchAll(db, sql: """
                    SELECT a.entryID, MAX(t.sequence) AS started FROM storyTurns t
                    JOIN storyWorldBookActivations a ON a.turnID=t.id WHERE t.sessionID=? GROUP BY a.entryID
                    """, arguments: [id.uuidString])
                for row in activations {
                    let entryID: String = row["entryID"], sequence: Int = row["started"]
                    config.worldBook.lastActivation[entryID] = sequence
                }
            }
            config.regex = try request.regex.addingNativeRules(rules.map { try $0.rule() })
            let stored = try Self.variables(id, in: db)
            config.branchVariables[id, default: [:]].merge(stored.values) { _, committed in committed }
            return config
        }
    }
}
