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
        try StoryPresetRows.protect {
            let inspected = try queue.read { db in try StoryPresetRows.inspected(id, in: db) }
            if let prior = inspected.prior {
                try queue.write { db in
                    try StoryPresetRows.rewriteCleanSnapshot(inspected.value, replacing: prior, in: db)
                }
            }
            return inspected.value
        }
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
                preset.entries[index].enabled = enabled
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

    private static func verifyOpening(_ expected: StorySession, in db: Database) throws {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM storySessions WHERE id=?",
                                         arguments: [expected.id.uuidString]),
              try Int.fetchOne(db, sql: "SELECT 1 FROM storyTurns WHERE sessionID=? LIMIT 1",
                               arguments: [expected.id.uuidString]) == nil
        else { throw StoryTurnError.staleCount }
        let current = try StoryRows.decode(row)
        guard current.isPureTavern == expected.isPureTavern,
              current.roleName == expected.roleName, current.profile == expected.profile,
              let raw = current.customOpening, let prior = expected.customOpening, raw.utf8.elementsEqual(prior.utf8)
        else { throw StoryTurnError.staleCount }
    }

    func verifyOpeningForIllustration(_ expected: StorySession) throws {
        try queue.read { try Self.verifyOpening(expected, in: $0) }
    }

    /// An asynchronous director may finish after an edit or after the first
    /// reply has landed. Commit only the original template's new annotations.
    public func attachOpeningIllustrations(_ result: StoryIllustrationDirector.Result,
                                           expected: StorySession) throws -> StorySession {
        let annotated = try result.annotatedGreeting(for: expected)
        let (updated, before): (StorySession, Int) = try queue.write { db in
            try Task.checkCancellation()
            try Self.verifyOpening(expected, in: db)
            guard let before = try Int.fetchOne(db, sql: "SELECT historyRevision FROM storySessions WHERE id=?",
                                                arguments: [expected.id.uuidString]) else {
                throw StoryTurnError.unavailableSession
            }
            try db.execute(sql: "UPDATE storySessions SET customOpening=? WHERE id=?",
                           arguments: [annotated, expected.id.uuidString])
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM storySessions WHERE id=?",
                                             arguments: [expected.id.uuidString]) else { throw StoryTurnError.unavailableSession }
            try Task.checkCancellation()
            return (try StoryRows.decode(row), before)
        }
        StoryWorldJournal.associateOpening(updated, with: expected, previousRevision: before)
        return updated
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

    public func storyCardConnections(for cardID: String) throws -> [StoryCharacterCardConnection] {
        try queue.read { try StoryRows.cardConnections(for: cardID, in: $0) }
    }

    public func storyBranchComparison(sessionID: UUID) throws -> StoryBranchComparison {
        try StoryTurnError.protect {
            try queue.read { db in try StoryBranchComparison.read(sessionID: sessionID, in: db) }
        }
    }

    public func importStoryChat(_ source: StoryChatImport, title: String, cast: StoryCast? = nil,
                                restoreHearing: Bool = false) throws -> StorySession {
        try StoryTurnError.protect {
            try queue.write { db in
                try StoryChatRows.create(source, title: title, cast: cast, restoreHearing: restoreHearing, in: db)
            }
        }
    }

    public func storyTavernMetadata(sessionID: UUID) throws -> StoryTavernChatMetadata {
        try StoryTurnError.protect {
            try queue.read { db in try StoryTavernChatMetadata.fetch(sessionID, in: db) }
        }
    }

    @discardableResult
    public func saveStoryTavernMetadata(_ json: Data, replacing expected: StoryTavernChatMetadata) throws -> StoryTavernChatMetadata {
        try StoryTurnError.protect {
            let next = try expected.replacing(with: json)
            return try queue.write { db in
                try Task.checkCancellation()
                guard try StoryTavernChatMetadata.fetch(expected.sessionID, in: db) == expected else {
                    throw StoryTurnError.staleCount
                }
                if next != expected {
                    try StoryTavernChatMetadata.store(next.json, sessionID: next.sessionID, in: db)
                }
                try Task.checkCancellation()
                return next
            }
        }
    }

    public func exportStoryChat(sessionID: UUID, mode: StoryChatExportMode = .complete,
                                display: StoryRegexPipeline = .init()) throws -> Data {
        try StoryTurnError.protect {
            try queue.read { db in try StoryChatRows.export(sessionID, mode: mode, display: display, in: db) }
        }
    }

    func pluginTranscriptSnapshot(_ session: StorySession) throws -> StoryPluginTranscriptSnapshot {
        try StoryTurnError.protect { try queue.read { db in
            try StoryPluginTranscriptSnapshot(session: session, in: db)
        } }
    }

    func commitPluginTranscript(_ review: StoryPluginTranscriptReview) throws -> StoryPluginTranscriptReceipt {
        let (receipt, correction) = try StoryTurnError.protect {
            try queue.write { db in try review.apply(in: db) }
        }
        correction?.publishCorrection(to: review.snapshot.speaker.id)
        if let previous = review.snapshot.turns.last, let saved = receipt.turns.last,
           previous.id == saved.id, !previous.narration.utf8.elementsEqual(saved.narration.utf8) {
            StoryImageGalleryArchive.reconcileAfterCommit(from: previous, to: saved, sessionID: review.snapshot.speaker.id)
        }
        return receipt
    }

    func writeStoryMessage(_ text: String, kind: StoryMessageKind, session: StorySession,
                           after expected: StoryTurn?) throws -> StoryTurn {
        try StoryTurnError.protect {
            try queue.write { db in
                try Self.checkLocalStory(session, after: expected, in: db)
                return try Self.appendLocalMessage(text, kind: kind, speaker: nil, session: session,
                                                   after: expected, in: db)
            }
        }
    }

    private static func checkLocalStory(_ session: StorySession, after expected: StoryTurn?, in db: Database) throws {
        try Task.checkCancellation()
        let id = session.id
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM storySessions WHERE id=?", arguments: [id.uuidString]),
              try StoryRows.decode(row) == session else { throw StoryTurnError.staleCount }
        let last = try String.fetchOne(db, sql: "SELECT id FROM storyTurns WHERE sessionID=? ORDER BY sequence DESC LIMIT 1",
                                       arguments: [id.uuidString])
        guard last == expected?.id.uuidString else { throw StoryTurnError.staleCount }
        if let expected, try savedTurn(sessionID: id, turnID: expected.id, in: db) != expected {
            throw StoryTurnError.staleCount
        }
    }

    private static func appendLocalMessage(_ text: String, kind: StoryMessageKind, speaker: String?,
                                            session: StorySession, after expected: StoryTurn?, in db: Database) throws -> StoryTurn {
        try Task.checkCancellation()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, kind != .pair else {
            throw StoryTurnError.invalidAction
        }
        let id = session.id
        let sequence = (expected?.sequence ?? 0) + 1
        let state = try StoryTimelineState.capture(id, in: db)
        try state.saveFrame(sequence, sessionID: id, in: db)
        let user = kind == .user || kind == .ooc
        let actor = kind == .narrator ? "旁白" : kind == .system ? "系统" : (speaker ?? session.characterName)
        let matches = session.profile?.cast?.members.filter {
            $0.card.name == actor || $0.card.promptName == actor
        } ?? []
        let speakerID = speaker == nil ? session.speakerID : (matches.count == 1 ? matches.first?.id : nil)
        let info = StoryMessageEnvelope(kind: kind, player: user ? session.playerName : nil,
                                         speaker: user ? nil : actor,
                                         speakerID: kind == .assistant ? speakerID : nil, timestamp: Date())
        let turn = StoryTurn(id: UUID(), sequence: sequence, action: user ? text : "",
                             narration: user ? "" : text, envelope: info)
        let archive = StoryReplyArchive(turn: turn, consequence: String(text.suffix(80)))
        let saved = try archive.insert(sessionID: id, turnID: turn.id, in: db)
        try Task.checkCancellation()
        return saved
    }

    func applyQuickReply(_ review: StoryQuickReplyReview) throws -> [StoryTurn] {
        guard review.plan.unsupported == nil else { throw StoryGenerationError.unsupported }
        let session = review.session
        let plan = review.plan
        let result = try StoryTurnError.protect {
            try queue.write { db -> [StoryTurn] in
                guard try Int.fetchOne(db, sql: "SELECT historyRevision FROM storySessions WHERE id=?",
                                       arguments: [session.id.uuidString]) == review.revision else {
                    throw StoryTurnError.staleCount
                }
                try Self.checkLocalStory(session, after: review.lastTurn, in: db)
                let current = try Self.storedVariables(session.id, in: db)
                guard current.values == review.local, StoryGlobalVariablesStore.load() == review.global else {
                    throw StoryTurnError.staleCount
                }
                var added: [StoryTurn] = []
                for message in plan.messages {
                    let turn = try Self.appendLocalMessage(message.text, kind: message.kind, speaker: message.name,
                                                           session: review.perspective, after: added.last ?? review.lastTurn, in: db)
                    added.append(turn)
                }
                if !plan.updates.isEmpty {
                    let merged = current.values.merging(plan.updates) { _, new in new }
                    try Self.saveStoredVariables(current.replacing(merged), in: db)
                }
                try Task.checkCancellation()
                return added
            }
        }
        if !plan.globals.isEmpty {
            let old = review.global.filter { plan.globals[$0.key] != nil }
            StoryGlobalVariablesStore.mergeIfUnchanged(plan.globals, original: old)
        }
        return result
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
        StoryTavernScriptState.restore(nil, sessionID: id)
        StoryDivergenceStore.clear(sessionID: id)
        StoryQuickReplySetStore.clear(sessionID: id)
        StoryCardExtensionAccess.clear(sessionID: id)
        StoryContinuityLedgerStore.clear(sessionID: id)
        StoryCustomScheduledTaskStore.save([], scope: .character(id))
        try? StoryImageGalleryArchive.clear(sessionID: id)
        StoryWorldVisualStore.clear(sessionID: id)
        StoryCharacterVisualStore.clear(sessionID: id)
        UserDefaults.standard.removeObject(forKey: StoryPeople.HandScope.preferenceKey(sessionID: id))
        StoryCinemaLocationStore.clear(sessionID: id)
        StoryWorldJournal.clear(id)
        Task { await StoryTaskScheduler.shared.clear(sessionID: id) }
    }

    func forkStory(sessionID: UUID, after sequence: Int, expectedCount: Int, transcript: StoryTranscriptPlan? = nil,
                   connection: StoryBookConnection? = nil) throws -> StorySession {
        try Task.checkCancellation()
        guard sequence >= 0, sequence <= expectedCount else { throw StoryTurnError.staleCount }
        let child = UUID()
        let fork: StorySession
        let projection: StorySceneProjection
        // Staging owns its own rollback. Never remove an existing directory on a failed reservation.
        let slots = try transcript?.suffix() ?? []
        var remapped: [Int: Int] = [:]
        for (index, slot) in slots.enumerated() where slot.reply { remapped[slot.turn.sequence] = sequence + index + 1 }
        var retainedTurns = transcript?.turns ?? []
        if transcript == nil {
            let owners = try StoryImageGalleryArchive.legacyTurnIDs(sessionID: sessionID, through: sequence)
            if !owners.isEmpty {
                retainedTurns = try queue.read { db in
                    try owners.compactMap { id -> StoryTurn? in
                        do { return try Self.savedTurn(sessionID: sessionID, turnID: id, in: db) }
                        catch StoryTurnError.staleCount { return nil }
                    }
                }
            }
        }
        try StoryImageGalleryArchive.fork(from: sessionID, to: child, through: sequence, remapped: remapped,
                                          retainedTurns: retainedTurns)
        do {
            try StoryWorldJournal.clone(from: sessionID, to: child, through: sequence)
            (fork, projection) = try StoryTurnError.protect {
                try queue.write { db in
                    if let transcript {
                        guard transcript.session.id == sessionID, transcript.prefix == sequence,
                              try Int.fetchOne(db, sql: "SELECT historyRevision FROM storySessions WHERE id=?",
                                               arguments: [sessionID.uuidString]) == transcript.revision
                        else { throw StoryTurnError.staleCount }
                    }
                    return try StoryForkRows.fork(sessionID: sessionID, after: sequence, expectedCount: expectedCount,
                                                  childID: child, transcript: transcript, slots: slots, connection: connection, in: db)
                }
            }
        } catch {
            StoryWorldJournal.clear(child)
            try? StoryImageGalleryArchive.clear(sessionID: child)
            throw error
        }
        StoryContinuityLedgerStore.clone(from: sessionID, to: fork.id, maxTurnIndex: sequence)
        StoryCustomScheduledTaskStore.cloneCharacterTasks(from: sessionID, to: fork.id)
        StoryQuickReplySetStore.clone(from: sessionID, to: fork.id)
        StoryCharacterVisualStore.clone(from: sessionID, to: fork.id, maxTurnIndex: sequence)
        StoryCinemaLocationStore.clone(from: sessionID, to: fork.id, maxTurnIndex: sequence)
        projection.publish(to: fork.id)
        return fork
    }

    public func storyCastSnapshot(_ sessionID: UUID) throws -> StorySession {
        try queue.read { db in try StoryWorldBookOwnership.session(sessionID, in: db) }
    }

    /// A notice may outlive an in-app persona switch. Only the owner of the
    /// current identity can confirm a body change or start its pending portrait.
    public func checkPortraitOwner(sessionID: UUID, person: StoryCharacterVisualSheet,
                                   requiresEnhancements: Bool, expectedProfile: StoryCharacterProfile? = nil) throws {
        let current = try storyCastSnapshot(sessionID)
        if requiresEnhancements && current.isPureTavern { throw CancellationError() }
        guard person.isProtagonist else { return }
        let saved = StoryCharacterVisualStore.load(sessionID: sessionID)
        guard person.id == StoryPeople.playerID(in: current, sheets: saved),
              person.isActivePortraitOwner(profile: current.profile) else { throw StoryPortraitIssue.stale }
        if let expectedProfile, person.majorPortraitFingerprint(profile: expectedProfile) !=
            person.majorPortraitFingerprint(profile: current.profile) { throw StoryPortraitIssue.stale }
    }

    func updateStoryCast(_ cast: StoryCast, expected: StorySession) throws -> StorySession {
        try queue.write { db in try StoryRows.updateCast(cast, expected: expected, in: db) }
    }

    func commitStory(_ session: StorySession, for book: LibraryBook?, initialEntries: [StoryWorldBookEntry] = []) throws {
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

    func storyReadingEPUBPosition(in package: EPUBPackage) throws -> EPUBReadingPosition? {
        try queue.read { db in
            guard let row = try Self.epubProgressRow(db, bookID: package.sourceSHA256) else { return nil }
            return try Self.checkedEPUBProgress(row, in: package)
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
    func saveStoryHearing(_ plan: StoryHearingPlan) throws -> [StoryTurn] {
        try StoryTurnError.protect { try queue.write { db in try plan.save(in: db) } }
    }

    public func storyTurns(sessionID: UUID) throws -> [StoryTurn] {
        try StoryTurnError.protect {
            try queue.read { db in try StoryTurnRows.list(sessionID: sessionID, in: db) }
        }
    }

    /// Forks retain the original gallery turn ID but have new database row IDs.
    /// Check the branch-local sequence and exact displayed prose even for an empty shot.
    public func isCurrentIllustrationSource(_ source: StoryIllustrationSource, sessionID: UUID) throws -> Bool {
        try queue.read { db in
            let text: String?
            if source.sequence == 0 {
                guard let row = try Row.fetchOne(db, sql: "SELECT * FROM storySessions WHERE id=?",
                                                 arguments: [sessionID.uuidString]) else { return false }
                let session = try StoryRows.decode(row)
                let opening = session.profile?.cast == nil ? session.customOpening : session.displayOpening
                text = opening?.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                guard let current = try Self.illustrationSource(sessionID, source.sequence, in: db) else { return false }
                return source.identifies(current) && source.contentDigest == current.contentDigest
            }
            guard let text, !text.isEmpty else { return false }
            return StoryIllustrationSource.digest(text) == source.contentDigest
        }
    }

    /// The gallery only needs the active version of answers shared by several
    /// candidate cards. Do not materialize a long transcript when opening it.
    public func currentIllustrationSources(sessionID: UUID, sequences: Set<Int>) throws -> [Int: StoryIllustrationSource] {
        try queue.read { db in
            var result = [Int: StoryIllustrationSource]()
            for number in sequences where number > 0 {
                try Task.checkCancellation()
                result[number] = try Self.illustrationSource(sessionID, number, in: db)
            }
            return result
        }
    }

    /// Resolve one saved answer, never a swipe's alternatives, plugin variables or a transcript.
    /// A fork owns its own row ID even when it shares its parent's illustration.
    private static func cinemaOpening(_ session: StorySession) -> StoryCinemaPage? {
        guard !session.isPureTavern else { return nil }
        let opening = session.profile?.cast == nil ? session.customOpening : session.displayOpening
        guard let text = opening?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        let player = session.profile?.cast?.renderGreeting("{{user}}", originalIdentities: true) ?? session.roleName
        return StoryCinemaPage(sessionID: session.id, text: text, turn: nil, player: player)
    }

    func precedingCinemaOpening(sessionID: UUID) throws -> StoryCinemaPage? {
        try queue.read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM storySessions WHERE id=?",
                                             arguments: [sessionID.uuidString]) else { return nil }
            return try Self.cinemaOpening(StoryRows.decode(row))
        }
    }

    func directCinemaPage(sessionID: UUID, source: StoryIllustrationSource) throws -> StoryCinemaPage? {
        try queue.read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM storySessions WHERE id=?",
                                             arguments: [sessionID.uuidString]) else { throw StoryCinemaIssue.stale }
            let session = try StoryRows.decode(row)
            guard !session.isPureTavern else { return nil }
            if source.sequence == 0 {
                guard let page = Self.cinemaOpening(session),
                      source.contentDigest == StoryIllustrationSource.digest(page.text) else { throw StoryCinemaIssue.stale }
                return page
            }
            guard let turn = try Self.illustrationTurn(sessionID, source.sequence, in: db) else { throw StoryCinemaIssue.stale }
            let current = StoryIllustrationSource(turn: turn)
            guard source.identifies(current), source.contentDigest == current.contentDigest else { throw StoryCinemaIssue.stale }
            guard turn.canContinueReply, !session.heardTurn(turn).isHearingProjection else { return nil }
            let player = turn.playerName ?? (session.profile?.cast == nil ? session.roleName : nil)
            return StoryCinemaPage(sessionID: sessionID, text: turn.narration, turn: turn, player: player)
        }
    }

    private static func illustrationSource(_ sessionID: UUID, _ sequence: Int, in db: Database) throws -> StoryIllustrationSource? {
        try illustrationTurn(sessionID, sequence, in: db).map { StoryIllustrationSource(turn: $0) }
    }

    private static func illustrationTurn(_ sessionID: UUID, _ sequence: Int, in db: Database) throws -> StoryTurn? {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT narration, id, sequence, action, messageJSON FROM storyTurns WHERE sessionID=? AND sequence=?
            """, arguments: [sessionID.uuidString, sequence]),
              let turnID = UUID(uuidString: row["id"]) else { return nil }
        let turn = StoryTurn(id: turnID, sequence: row["sequence"], action: row["action"],
                             narration: row["narration"], envelope: try StoryMessageEnvelope.decode(row["messageJSON"]))
        guard !turn.narration.isEmpty else { return nil }
        return turn
    }

    /// Fetch only the visible ending beats used by the standalone director. The hearing
    /// boundary can be found from message envelopes without materializing the whole novel.
    func storyIllustrationContext(session: StorySession, before sequence: Int, includeFacts: Bool) throws
        -> (history: [StoryTurn], firstRestricted: Int?) {
        guard sequence > 1 else { return ([], nil) }
        return try StoryTurnError.protect {
            try queue.read { db in
                let hearing = try session.firstRestrictedSequence(in: db)
                let first = hearing.flatMap { $0 < sequence ? $0 : nil }
                guard includeFacts else { return ([StoryTurn](), first) }
                let rows = try Row.fetchCursor(db, sql: """
                    SELECT id, sequence, action, narration, messageJSON
                    FROM storyTurns WHERE sessionID=? AND sequence<? ORDER BY sequence DESC
                    """, arguments: [session.id.uuidString, sequence])
                var endings: [StoryTurn] = []
                while endings.count < 2, let row = try rows.next() {
                    try Task.checkCancellation()
                    guard let id = UUID(uuidString: row["id"]) else { throw StoryTurnError.storage }
                    let turn = StoryTurn(id: id, sequence: row["sequence"], action: row["action"],
                                         narration: row["narration"], envelope: try StoryMessageEnvelope.decode(row["messageJSON"]))
                    let heard = session.heardTurn(turn)
                    if heard.canContinueReply { endings.append(heard) }
                }
                return (Array(endings.reversed()), first)
            }
        }
    }

    func canIllustrate(sessionID: UUID, expected: StoryTurn) throws -> Bool {
        try StoryTurnError.protect { try queue.read { db in
            guard try Self.savedTurn(sessionID: sessionID, turnID: expected.id, in: db) == expected else { throw StoryTurnError.staleCount }
            guard expected.canContinueReply else { return false }
            return try Int.fetchOne(db, sql: "SELECT 1 FROM storyRecallClips WHERE turnID=? LIMIT 1", arguments: [expected.id.uuidString]) == nil
        } }
    }

    /// A director annotation keeps the plot, branch frames, later analyses
    /// and manually verified facts. Never split a verbatim evidence span.
    func attachStoryIllustration(_ result: StoryIllustrationDirector.Result, sessionID: UUID,
                                 expected: StoryTurn) throws -> StoryTurn {
        guard expected.canContinueReply, result.belongs(to: expected.narration) else { throw StoryTurnError.staleCount }
        let saved: (StoryTurn, Int)? = try StoryTurnError.protect {
            try queue.write { db -> (StoryTurn, Int)? in
                try Task.checkCancellation()
                let turn = try Self.savedTurn(sessionID: sessionID, turnID: expected.id, in: db)
                guard turn == expected, result.belongs(to: turn.narration),
                      let before = try Int.fetchOne(db, sql: "SELECT historyRevision FROM storySessions WHERE id=?",
                                                    arguments: [sessionID.uuidString]) else { throw StoryTurnError.staleCount }
                let changed = try StoryAutomaticRows.updatingMetadata(sessionID: sessionID, from: turn.sequence,
                                                                       directorTurn: turn.id, in: db) {
                    try db.execute(sql: """
                        UPDATE storyTurns SET narration=? WHERE sessionID=? AND id=?
                            AND NOT EXISTS (SELECT 1 FROM storyRecallClips WHERE turnID=storyTurns.id)
                            AND NOT EXISTS (SELECT 1 FROM storyMemoryEvents WHERE turnID=storyTurns.id
                                AND instr(CAST(? AS BLOB),CAST(evidence AS BLOB))=0)
                        """, arguments: [result.text, sessionID.uuidString, turn.id.uuidString, result.text])
                }
                guard changed else { return nil }
                try Task.checkCancellation()
                return (try Self.savedTurn(sessionID: sessionID, turnID: turn.id, in: db), before)
            }
        }
        guard let (updated, before) = saved else { throw StoryIllustrationDirector.Failure.locked }
        StoryWorldJournal.associate(updated, with: expected, sessionID: sessionID, previousRevision: before)
        return updated
    }

    static func savedTurn(sessionID: UUID, turnID: UUID, in db: Database) throws -> StoryTurn {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT t.sequence, t.action, t.narration, t.messageJSON, o.modelName FROM storyTurns t
            LEFT JOIN storyModelOrigins o ON o.turnID=t.id WHERE t.sessionID=? AND t.id=?
            """, arguments: [sessionID.uuidString, turnID.uuidString]) else { throw StoryTurnError.staleCount }
        return StoryTurn(id: turnID, sequence: row["sequence"], action: row["action"],
                         narration: row["narration"], modelName: row["modelName"],
                         envelope: try StoryMessageEnvelope.decode(row["messageJSON"]))
    }

    public func editStoryTurn(sessionID: UUID, turnID: UUID, action: String?, narration: String?, expected: StoryTurn? = nil) async throws -> StoryTurn {
        try editTurn(sessionID: sessionID, turnID: turnID, action: action, narration: narration, expected: expected)
    }

    func replaceStoryMessageVariables(sessionID: UUID, expected: StoryTurn, isUser: Bool, variablesJSON: Data,
                                      expectedRevision: Int? = nil) throws -> StoryTurn {
        try StoryTurnError.protect {
            try queue.write { db in
                if let expectedRevision,
                   try Int.fetchOne(db, sql: "SELECT historyRevision FROM storySessions WHERE id=?",
                                    arguments: [sessionID.uuidString]) != expectedRevision { throw StoryTurnError.staleCount }
                return try StoryMessageVariableRows.replace(sessionID: sessionID, expected: expected, isUser: isUser,
                                                     bytes: variablesJSON, in: db)
            }
        }
    }

    public func updateStoryTurnNarration(sessionID: UUID, turnID: UUID, narration: String) throws {
        _ = try editTurn(sessionID: sessionID, turnID: turnID, action: nil, narration: narration)
    }

    public func storyReplyCandidates(sessionID: UUID, expected: StoryTurn) throws -> [StoryReplyCandidate] {
        try StoryTurnError.protect {
            try queue.read { db in try StoryReplyRows.candidates(for: expected, sessionID: sessionID, in: db) }
        }
    }

    func selectStoryReply(_ ordinal: Int, sessionID: UUID, expected: StoryTurn) throws -> StoryTurn {
        let (turn, projection) = try StoryTurnError.protect {
            try queue.write { db in try StoryReplyRows.select(ordinal, sessionID: sessionID, expected: expected, in: db) }
        }
        projection?.publish(to: sessionID)
        return turn
    }

    private func editTurn(sessionID: UUID, turnID: UUID, action: String?, narration: String?, expected: StoryTurn? = nil) throws -> StoryTurn {
        for case let text? in [action, narration] where text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw StoryTurnError.invalidAction
        }
        let (original, updated, projection) = try StoryTurnError.protect {
            try queue.write { db in
                let turn = try Self.savedTurn(sessionID: sessionID, turnID: turnID, in: db)
                if let expected, turn != expected { throw StoryTurnError.staleCount }
                if (action != nil && turn.userText == nil) || (narration != nil && turn.assistantText == nil) {
                    throw StoryTurnError.invalidAction
                }
                let (updated, projection) = try StoryReplyRows.revise(turn, sessionID: sessionID, action: action, narration: narration, in: db)
                return (turn, updated, projection)
            }
        }
        projection?.publishCorrection(to: sessionID)
        if !original.narration.utf8.elementsEqual(updated.narration.utf8) {
            // A failed image-index migration must never undo a completed text edit.
            StoryImageGalleryArchive.reconcileAfterCommit(from: original, to: updated, sessionID: sessionID)
        }
        if narration != nil, projection != nil, let session = try? storyCastSnapshot(sessionID), !session.isPureTavern,
           let current = try? worldTip(sessionID: sessionID, asReader: session), current.turn?.id == updated.id {
            // The edit is already durable. Re-derive only the corrected tip, never replay previous
            // plugin output, incur a new portrait charge, or copy later turns over a historical edit.
            _ = try? StoryWorldProcessor.record(session: session, turn: updated, raw: nil, variables: [:],
                excludedTags: [], settings: .load(), armPortraits: false)
        }
        return updated
    }

    public func popLastStoryTurn(sessionID: UUID, expectedCount: Int) async throws -> StoryTurn {
        try popTurn(sessionID: sessionID, expectedCount: expectedCount, expectedID: nil)
    }

    public func deleteLatestStoryTurn(sessionID: UUID, turnID: UUID, expectedCount: Int) throws {
        _ = try popTurn(sessionID: sessionID, expectedCount: expectedCount, expectedID: turnID)
    }

    private func popTurn(sessionID: UUID, expectedCount: Int, expectedID: UUID?) throws -> StoryTurn {
        let (removed, projection) = try StoryTurnError.protect {
            try queue.write { db in
                let key = sessionID.uuidString
                guard let id = try String.fetchOne(db, sql: """
                    SELECT id FROM storyTurns WHERE sessionID=? AND ?=(SELECT COUNT(*) FROM storyTurns WHERE sessionID=?)
                    ORDER BY sequence DESC LIMIT 1
                    """, arguments: [key, expectedCount, key]) else { throw StoryTurnError.staleCount }
                guard let turnID = UUID(uuidString: id) else { throw StoryTurnError.storage }
                if let expectedID, expectedID != turnID { throw StoryTurnError.staleCount }
                let turn = try Self.savedTurn(sessionID: sessionID, turnID: turnID, in: db)
                let state = try StoryTimelineState.prefix(turn.sequence - 1, of: turn.sequence, sessionID: sessionID, localRewind: true, in: db)
                try db.execute(sql: "DELETE FROM storyTurnFrames WHERE sessionID=? AND sequence=?", arguments: [key, turn.sequence])
                try StoryReplyRows.retire(turn, sessionID: sessionID, in: db)
                try state.restore(sessionID: sessionID, in: db)
                try Task.checkCancellation()
                return (turn, state.projection)
            }
        }
        projection.publish(to: sessionID)
        return removed
    }

    public func storyMemoryPending(sessionID: UUID) throws -> [StoryTurn] {
        try StoryTurnError.protect { try queue.read { try StoryMemoryRows.pending(sessionID, in: $0) } }
    }

    public func storyMemoryReview(sessionID: UUID) throws -> StoryMemoryReview {
        try StoryTurnError.protect { try queue.read { try StoryMemoryRows.review(sessionID,in:$0) } }
    }

    func memoryRepairJobs(_ id: UUID, turnID: UUID? = nil) throws -> [StoryMemoryJob] {
        try StoryTurnError.protect {
            try queue.read { try StoryMemoryRows.repairJobs(id, turnID:turnID, in:$0) }
        }
    }

    func checkMemoryRepair(_ job: StoryMemoryJob) throws {
        try StoryTurnError.protect { try queue.read { try StoryMemoryRows.check(job,in:$0) } }
    }

    func commitMemoryRepair(_ proof: StoryMemoryEvidence, for job: StoryMemoryJob) throws {
        try StoryTurnError.protect { try queue.write { try StoryMemoryRows.commit(proof,job:job,in:$0) } }
    }

    public func applyMemory(sessionID: UUID, turnID: UUID, narration: String, changes: [StoryMemoryFact]) throws {
        do {
            try queue.write { db in
                try StoryMemoryRows.apply(sessionID, turnID: turnID, narration: narration, changes: changes, in: db)
            }
        } catch is DatabaseError { throw StoryTurnError.storage }
    }

    func storyMemoryContext(sessionID: UUID, action: String, recentStart: Int, expectedTurns: Int? = nil,
                            through sequence: Int? = nil, revisionOnly: Bool = false) throws -> StorySceneMemory {
        do {
            return try queue.read { db in
                try StoryMemoryRows.context(sessionID, action: action, recentStart: recentStart,
                                            expectedTurns: expectedTurns, through: sequence, revisionOnly: revisionOnly, in: db)
            }
        } catch is DatabaseError { throw StoryTurnError.storage }
    }

    /// World-info listeners can observe the content before a draft exists.
    /// Recheck its owner and the exact prefix after retrieval suspended.
    func checkStoryWorldInfoDelivery(_ write: StoryTavernHookWrite, access: StoryWorldBookAccess?) throws {
        try Task.checkCancellation()
        try StoryTurnError.protect {
            try queue.read { db in
                guard try Int.fetchOne(db, sql: "SELECT historyRevision FROM storySessions WHERE id=?",
                                       arguments: [write.session.id.uuidString]) == write.revision else {
                    throw StoryTurnError.staleCount
                }
                try access?.projected(for: write.session).validate(for: write.session, in: db)
                try write.validateProjection(in: db)
            }
        }
    }

    func checkGenerationDraft(_ draft: StoryGenerationDraft) throws {
        try StoryTurnError.protect { try queue.read { db in try StoryGenerationRows.check(draft, in: db) } }
    }

    func commitStoryGeneration(_ draft: StoryGenerationDraft, text: String, variableUpdates: [String: String],
                               toolState: StoryBranchToolState, removedVariables: Set<String> = [],
                               worldBookActivations: Set<String> = [], rawSceneText: String? = nil) throws -> StoryTurn {
        let (saved, projection, archived) = try StoryTurnError.protect {
            try queue.write { db in
                let (turn, projection, previousHits, archived) = try StoryGenerationRows.commit(draft, text: text, in: db)
                try draft.hookWrite?.apply(in: db)
                if let values = draft.pluginValues {
                    try StoryTimelineState.writePluginValues(values, sessionID: draft.session.id, in: db)
                }
                for entryID in worldBookActivations.union(previousHits) {
                    guard try StoryWorldBookAccess.canActivate(entryID, for: draft.session, in: db) else { continue }
                    try db.execute(sql: """
                        INSERT INTO storyWorldBookActivations(turnID, entryID)
                        SELECT ?, id FROM storyWorldBookEntries WHERE id=? AND (sessionID IS NULL OR sessionID=?)
                        """, arguments: [turn.id.uuidString, entryID, draft.session.id.uuidString])
                }
                if !variableUpdates.isEmpty || !removedVariables.isEmpty {
                    // A snapshot import may have occurred since preview: merge into the current row.
                    let current = try Self.storedVariables(draft.session.id, in: db)
                    var values = current.values.merging(variableUpdates) { _, update in update }
                    for key in removedVariables { values.removeValue(forKey: key) }
                    try Self.saveStoredVariables(current.replacing(values), in: db)
                }
                for row in toolState.entryUpdates.values {
                    guard row.sessionID == draft.session.id.uuidString else { throw StoryTurnError.staleCount }
                    if let original = toolState.originals[row.id] {
                        guard try StoryWorldBookRecord.fetchOne(db, key: row.id) == original else { throw StoryTurnError.staleCount }
                        var changed = row
                        changed.analysisHistory = nil
                        try changed.update(db)
                    } else {
                        try row.insert(db)
                    }
                }
                try Task.checkCancellation()
                return (turn, projection, archived)
            }
        }
        if let hooks = draft.hookWrite { hooks.publish(restoring: projection) }
        else { projection?.publish(to: draft.session.id) }
        // The story is durable here. Never fail or resend it because a supplemental projection failed.
        if let archived, let prefix = draft.illustrationPrefix {
            StoryImageGalleryArchive.reconcileAfterCommit(from: archived, prefix: prefix,
                to: saved, sessionID: draft.session.id)
        }
        if draft.writesTurn, !draft.session.isPureTavern, draft.hearingFrom == nil {
            let settings = draft.automaticEnvironment.settings()
            if settings.enabled {
                let local = settings.extraction.pluginVariables ? (try? storedStoryVariables(sessionID: draft.session.id)) : nil
                let variables = local?.sceneValues(native: draft.pluginValues ?? [:], written: Set(variableUpdates.keys),
                                                  removed: removedVariables) ?? [:]
                _ = try? StoryWorldProcessor.record(session: draft.session, turn: saved, raw: rawSceneText,
                                                   variables: variables, excludedTags: draft.disabledSceneTags, settings: settings)
            }
        }
        return saved
    }

    /// Appends only if this live branch still has the caller's expected number of turns.
    public func playStoryTurn(sessionID: UUID, expectedCount: Int, action: String) async throws -> StoryTurn {
        let turn = try appendOfflineTurn(sessionID: sessionID, expectedCount: expectedCount, action: action)
        if let session = try? taskSession(sessionID) {
            let active = StoryPresetSelection.active(sessionPresetID: session.presetID)
            await runDuePresetTasks(session: session, presetID: active, turn: turn)
        }
        return turn
    }

    private func appendOfflineTurn(sessionID: UUID, expectedCount: Int, action: String) throws -> StoryTurn {
        try StoryTurnError.protect {
            try queue.write { db in
                let turn = try StoryTurnRows.play(sessionID: sessionID, expectedCount: expectedCount, action: action, in: db)
                let state = try StoryTimelineState.capture(sessionID, in: db)
                try state.saveFrame(turn.sequence, sessionID: sessionID, in: db)
                try Task.checkCancellation()
                return turn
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
    var analysisHistory: [StoryWorldBookChange]?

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
        value.name = triggers?.label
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
        try .init(stage, pattern: pattern, replacement: replacement, order: priority, enabled: enabled, name: name)
    }
}

extension LibraryStore {
    // nil lists global rows only; a session lists both global and local rows. Preserve insertion order on ties.
    static func applicable<R: FetchableRecord & TableRecord>(_ type: R.Type, to sessionID: UUID?, in db: Database) throws -> [R] {
        try R.fetchAll(db, sql: "SELECT * FROM \(R.databaseTableName) WHERE sessionID IS NULL OR sessionID = ? ORDER BY priority, tavernOrder, rowid",
                       arguments: [sessionID?.uuidString])
    }

    public func storyDataBank(for session: StorySession) throws -> StoryDataBankSnapshot {
        try queue.read { try StoryDataBankRows.snapshot(for: session, in: $0) }
    }

    public func setStoryDocumentCount(_ count: Int?, for session: StorySession) throws {
        try queue.write { db in try StoryDataBankRows.setCount(count, for: session, in: db) }
    }

    @discardableResult
    public func saveStoryDocument(_ text: String, title: String, mode: StoryDataBankMode,
                                  scope: StoryDataBankScope, blockSize: Int = 512,
                                  replacing expected: StoryDataBankItem? = nil,
                                  for session: StorySession) throws -> StoryDataBankItem {
        try queue.write { db in
            try StoryDataBankRows.save(text, title: title, mode: mode, scope: scope, blockSize: blockSize,
                                       expected: expected, for: session, in: db)
        }
    }

    public func storyDocumentText(_ item: StoryDataBankItem, for session: StorySession) throws -> String {
        try queue.read { db in
            guard try StoryDataBankRows.snapshot(for: session, in: db).items.contains(item) else {
                throw StoryDataBankError.changed
            }
            return try StoryDataBankRows.read(item, in: db)
        }
    }

    public func removeStoryDocument(_ item: StoryDataBankItem, for session: StorySession) throws {
        try queue.write { db in try StoryDataBankRows.remove(item, for: session, in: db) }
    }

    public func storyDocumentMatches(for session: StorySession, query: String) throws
        -> (snapshot: StoryDataBankSnapshot, excerpts: [StoryDataBankExcerpt]) {
        try queue.read { db in
            let snapshot = try StoryDataBankRows.snapshot(for: session, in: db)
            return (snapshot, try StoryDataBankRows.select(snapshot, query: query, in: db))
        }
    }

    func worldBookExportSource(sessionID: UUID?, groups: [String: String]) throws -> StoryWorldBookExportSource {
        try queue.read { db in try StoryWorldBookExportSource.read(sessionID: sessionID, groups: groups, in: db) }
    }

    public func storyWorldBookEntries(sessionID: UUID? = nil) throws -> [StoryWorldBookRecord] {
        try queue.read { try Self.applicable(StoryWorldBookRecord.self, to: sessionID, in: $0) }
    }

    /// Read the roster, entries and hearing rules in the same SQLite snapshot.
    /// A routed group speaker can differ from the manual one stored in this chat.
    public func applicableStoryWorldBookEntries(sessionID: UUID, for speaker: StorySession? = nil) throws -> [StoryWorldBookRecord] {
        try queue.read { db in
            let stored = try StoryWorldBookOwnership.session(sessionID, in: db)
            let session = speaker ?? stored
            guard session.isSameCast(as: stored) else { throw StoryTurnError.staleCount }
            let rows = try Self.applicable(StoryWorldBookRecord.self, to: sessionID, in: db).filter { $0.applies(to: session) }
            guard session.speakerID != nil, rows.contains(where: { $0.analysisHistory != nil }) else { return rows }
            let first = try session.firstRestrictedSequence(in: db)
            return rows.excludingAnalysis(from: first)
        }
    }

    public func saveOwnedStoryWorldBookEntry(_ row: StoryWorldBookRecord, replacing original: StoryWorldBookRecord?,
                                            in sessionID: UUID?) throws {
        try queue.write { db in try StoryWorldBookOwnership.save(row, replacing: original, in: sessionID, db: db) }
    }

    func commitPluginWorldbookBinding(_ review: StoryPluginWorldbookBinding) throws {
        try StoryTurnError.protect {
            try queue.write { db in
                let rows = try Self.applicable(StoryWorldBookRecord.self, to: review.session.id, in: db)
                try review.apply(rows: rows, in: db)
            }
        }
    }

    func commitPluginWorldbookDeletion(_ review: StoryPluginWorldbookDeletion, scriptDirectory: URL? = nil) throws {
        try StoryTurnError.protect { try review.commit(in: queue, directory: scriptDirectory) }
    }

    public func saveStoryWorldBookEntry(_ entry: StoryWorldBookRecord) throws {
        try queue.write { db in
            var row = entry
            row.analysisHistory = nil
            // Older editors reconstruct basic fields. An absent payload is not a request to clear it.
            if let saved = try StoryWorldBookRecord.fetchOne(db, key: row.id) {
                guard saved.sessionID == row.sessionID else { throw StoryTurnError.staleCount }
                if row.triggers == nil { row.triggers = saved.triggers }
                guard saved.worldBookOwner == row.worldBookOwner else { throw StoryTurnError.staleCount }
            }
            try row.save(db)
        }
    }

    /// Script-facing edits are a patch to one branch. An omitted row is not a deletion.
    /// The complete read set must still match, including group, flags and timer options.
    public func saveTavernWorldBookChanges(_ changes: [StoryWorldBookRecord],
                                           originals: [StoryWorldBookRecord], sessionID: UUID, for speaker: StorySession? = nil,
                                           deleting: [StoryTavernWorldbookBridge.Deletion] = []) throws {
        let key = sessionID.uuidString
        try StoryTurnError.protect {
            try queue.write { db in
                try Task.checkCancellation()
                let stored = try StoryWorldBookOwnership.session(sessionID, in: db)
                let current = speaker ?? stored
                guard current.isSameCast(as: stored),
                      Set(changes.map(\.id)).count == changes.count,
                      Set(originals.map(\.id)).count == originals.count else { throw StoryTurnError.staleCount }
                let before = Dictionary(uniqueKeysWithValues: originals.map { ($0.id, $0) })
                for row in originals {
                    guard row.sessionID == key, row.applies(to: current),
                          try StoryWorldBookRecord.fetchOne(db, key: row.id) == row else { throw StoryTurnError.staleCount }
                }
                if let name = deleting.first?.name {
                    let ids = Set(deleting.map { $0.original.id })
                    guard current.speakerID == stored.speakerID, ids.count == deleting.count,
                          ids.isDisjoint(with: changes.map(\.id)), Set(deleting.map(\.name)).count == 1 else {
                        throw StoryTurnError.staleCount
                    }
                    // A new row could reuse a reviewed UID, or turn the group
                    // into an ambiguous cross-owner name after the bridge read.
                    let live = try Self.applicable(StoryWorldBookRecord.self, to: sessionID, in: db)
                    for row in live where before[row.id] == nil && row.applies(to: current) {
                        let raw = row.groupName ?? row.triggers?.sourceBook ?? ""
                        let group = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard (group.isEmpty ? "default" : group) != name else { throw StoryTurnError.staleCount }
                    }
                    // Only a separately reviewed branch-local row may be
                    // removed. Never derive a delete set from missing JS rows.
                    for target in deleting {
                        try Task.checkCancellation()
                        let row = target.original
                        guard row.sessionID == key, row.worldBookOwner == .session, row.triggers?.sourceCard == nil,
                              before[row.id] == row, try StoryWorldBookRecord.deleteOne(db, key: row.id) else {
                            throw StoryTurnError.staleCount
                        }
                    }
                }
                for row in changes {
                    try Task.checkCancellation()
                    guard row.sessionID == key, row.applies(to: current) else { throw StoryTurnError.staleCount }
                    if let initial = before[row.id] {
                        guard initial.worldBookOwner == row.worldBookOwner else { throw StoryTurnError.staleCount }
                        var changed = row
                        changed.analysisHistory = nil
                        try changed.update(db)
                    } else {
                        guard UUID(uuidString: row.id) != nil,
                              try StoryWorldBookRecord.fetchOne(db, key: row.id) == nil else { throw StoryTurnError.staleCount }
                        try row.insert(db)
                    }
                }
                try Task.checkCancellation()
            }
        }
    }

    func insertStoryWorldBookEntries(_ records: [StoryWorldBookRecord]) throws {
        try queue.write { db in
            for row in records { try row.insert(db) }
        }
    }

    /// The last change of time, place or cast can be much earlier than the current turn.
    /// An explicitly adopted photo or a hand edit takes effect at the actual saved position.
    public func currentStorySequence(sessionID: UUID) throws -> Int {
        try queue.read { db in
            guard let sequence = try Int.fetchOne(db, sql: """
                SELECT COALESCE((SELECT MAX(t.sequence) FROM storyTurns t WHERE t.sessionID = s.id), 0)
                FROM storySessions s WHERE s.id = ?
                """, arguments: [sessionID.uuidString]) else { throw StoryTurnError.unavailableSession }
            return sequence
        }
    }

    func worldTip(sessionID: UUID, asReader session: StorySession? = nil) throws -> (turn: StoryTurn?, revision: Int) {
        try queue.read { db in
            if let session, try session.firstRestrictedSequence(in: db) != nil { throw StoryTaskProblem.notReady }
            guard let revision = try Int.fetchOne(db, sql: "SELECT historyRevision FROM storySessions WHERE id=?",
                                                   arguments: [sessionID.uuidString]) else { throw StoryTurnError.unavailableSession }
            let raw = try String.fetchOne(db, sql: "SELECT id FROM storyTurns WHERE sessionID=? ORDER BY sequence DESC LIMIT 1",
                                          arguments: [sessionID.uuidString])
            let turn = try raw.flatMap(UUID.init(uuidString:)).map { try Self.savedTurn(sessionID: sessionID, turnID: $0, in: db) }
            return (turn, revision)
        }
    }

    func storyAnalysisHistory(sessionID: UUID) throws -> (turns: [StoryTurn], revision: Int) {
        try StoryTurnError.protect {
            try queue.read { db in
                guard let revision = try Int.fetchOne(db, sql: "SELECT historyRevision FROM storySessions WHERE id=?",
                                                       arguments: [sessionID.uuidString]) else { throw StoryTurnError.unavailableSession }
                return (try StoryTurnRows.list(sessionID: sessionID, in: db), revision)
            }
        }
    }

    // A persona change can leave the turn ID and history revision untouched.
    // Check the same source both before spending a request and in the write transaction.
    private static func analysisRevision(owner: StorySession, count: Int, in db: Database) throws -> Int {
        guard owner.isSameCast(as: try StoryWorldBookOwnership.session(owner.id, in: db)),
              let revision = try Int.fetchOne(db, sql: """
                SELECT historyRevision FROM storySessions s
                WHERE id=? AND COALESCE((SELECT MAX(sequence) FROM storyTurns WHERE sessionID=s.id),0)=?
                """, arguments: [owner.id.uuidString, count])
        else { throw StoryTurnError.staleCount }
        return revision
    }

    private static func validateStoryAnalysis(owner: StorySession, revision: Int, count: Int, in db: Database) throws {
        guard try analysisRevision(owner: owner, count: count, in: db) == revision else { throw StoryTurnError.staleCount }
    }

    func validateStoryAnalysis(owner: StorySession, revision: Int, count: Int) throws {
        try queue.read { db in try Self.validateStoryAnalysis(owner: owner, revision: revision, count: count, in: db) }
    }

    func applyStoryAnalysis(_ entries: [StoryBranchAnalysis.Entry], originals: [StoryWorldBookRecord],
                            sessionID: UUID, summary: StorySummaryDraft?, expectedTurn: StoryTurn,
                            revision: Int, owner: StorySession, count: Int, publication: StoryAnalysisPublication,
                            settlement: StoryStageSettlement? = nil) throws {
        try queue.write { db in
            try Task.checkCancellation()
            try Self.validateStoryAnalysis(owner: owner, revision: revision, count: count, in: db)
            guard owner.id == sessionID,
                  try Self.savedTurn(sessionID: sessionID, turnID: expectedTurn.id, in: db) == expectedTurn,
                  summary.map({ $0.turnID == expectedTurn.id && $0.sessionID == sessionID }) ?? true
            else { throw StoryTurnError.staleCount }
            // Analysis selected the last visible turn. The revision check keeps
            // the following hidden rows identical to the ones skipped there.
            let hasHiddenSuffix = try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM storyTurns WHERE sessionID=? AND sequence>?)",
                                                     arguments: [sessionID.uuidString, expectedTurn.sequence]) == true
            var writes: [StoryAnalysisPublication.LoreWrite] = []
            for update in entries {
                try Task.checkCancellation()
                let text = update.content.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { throw StoryGenerationError.incomplete }
                if let id = update.id {
                    guard var row = originals.first(where: { $0.id == id && $0.sessionID == sessionID.uuidString }),
                          try StoryWorldBookRecord.fetchOne(db, key: id) == row else { throw StoryTurnError.staleCount }
                    let original = row
                    row.rememberAnalysis(at: expectedTurn.sequence, inserted: false)
                    row.content = text
                    if let keywords = update.keywords { row.keywords = keywords }
                    try row.update(db)
                    if hasHiddenSuffix { writes.append(.replace(original: original, saved: row)) }
                } else {
                    let keywords = update.keywords ?? []
                    var created = StoryWorldBookRecord(sessionID: sessionID, keywords: keywords, content: text, constant: keywords.isEmpty)
                    created.rememberAnalysis(at: expectedTurn.sequence, inserted: true)
                    try created.insert(db)
                    if hasHiddenSuffix {
                        let order = try Int64.fetchOne(db, sql: "SELECT tavernOrder FROM storyWorldBookEntries WHERE id=?",
                                                       arguments: [created.id])
                        writes.append(.insert(created, order: order))
                    }
                }
            }
            if hasHiddenSuffix {
                try StoryAnalysisInvalidation.updateHiddenSuffix(after: expectedTurn.sequence, sessionID: sessionID,
                                                                 publication: publication, writes: writes, in: db)
            }
            if let summary {
                try db.execute(sql: "INSERT INTO storyAnalysisSummaries(turnID, text) VALUES (?, ?)",
                               arguments: [summary.turnID.uuidString, summary.text])
            }
            try settlement?.finish(sessionID:sessionID, count:count, in:db)
            try Task.checkCancellation()
        }
        if settlement != nil { NotificationCenter.default.post(name:StoryTaskScheduler.didChange, object:sessionID) }
        // No suspension, cancellation gap or projection on a rolled-back transaction.
        publication.publish(sessionID: sessionID, sequence: expectedTurn.sequence)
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

    func checkStoryVectorSource(sessionID: UUID, revision: Int) throws {
        try StoryTurnError.protect {
            try queue.read { db in
                try Self.validateStoryVectorSource(sessionID, revision: revision, in: db)
            }
        }
    }

    private static func validateStoryVectorSource(_ sessionID: UUID, revision: Int, in db: Database) throws {
        guard try Int.fetchOne(db, sql: "SELECT historyRevision FROM storySessions WHERE id=?",
                               arguments: [sessionID.uuidString]) == revision else { throw StoryTurnError.staleCount }
    }

    func saveStoryVectors(_ rows: [StoryVectorRow], sessionID: UUID, space: String, revision: Int? = nil) throws {
        try StoryTurnError.protect {
            try queue.write { db in
                if let revision { try Self.validateStoryVectorSource(sessionID, revision: revision, in: db) }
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

    @discardableResult
    public func deleteStoryWorldBookEntries(ids: [String]) throws -> Int {
        var seen = Set<String>()
        let unique = ids.filter { !$0.isEmpty && seen.insert($0).inserted }
        guard !unique.isEmpty else { return 0 }
        return try queue.write { db in
            var deleted = 0
            let chunkSize = 400
            var offset = 0
            while offset < unique.count {
                let slice = Array(unique[offset..<min(offset + chunkSize, unique.count)])
                let placeholders = Array(repeating: "?", count: slice.count).joined(separator: ",")
                try db.execute(sql: "DELETE FROM storyWorldBookEntries WHERE id IN (\(placeholders))",
                               arguments: StatementArguments(slice))
                deleted += db.changesCount
                offset += chunkSize
            }
            return deleted
        }
    }

    @discardableResult
    public func setStoryWorldBookEntriesEnabled(ids: [String], enabled: Bool) throws -> Int {
        var seen = Set<String>()
        let unique = ids.filter { !$0.isEmpty && seen.insert($0).inserted }
        guard !unique.isEmpty else { return 0 }
        return try queue.write { db in
            var updated = 0
            let chunkSize = 400
            var offset = 0
            while offset < unique.count {
                let slice = Array(unique[offset..<min(offset + chunkSize, unique.count)])
                let placeholders = Array(repeating: "?", count: slice.count).joined(separator: ",")
                var arguments: [DatabaseValueConvertible] = [enabled ? 1 : 0]
                arguments.append(contentsOf: slice)
                try db.execute(sql: "UPDATE storyWorldBookEntries SET enabled=? WHERE id IN (\(placeholders))",
                               arguments: StatementArguments(arguments))
                updated += db.changesCount
                offset += chunkSize
            }
            return updated
        }
    }

    /// Move selected ordinary world book entries atomically between global scope (`sessionID == nil`)
    /// and a specific story session, issuing fresh IDs and preserving `tavernOrder`, triggers, keywords,
    /// content, enabled flag, and groupName (matching single-entry scope move semantics).
    @discardableResult
    public func moveStoryWorldBookEntriesScope(ids: [String], sessionID: UUID?) throws -> Int {
        var seen = Set<String>()
        let unique = ids.filter { !$0.isEmpty && seen.insert($0).inserted }
        guard !unique.isEmpty else { return 0 }
        let targetSession = sessionID?.uuidString
        return try queue.write { db in
            if let sessionID { _ = try StoryWorldBookOwnership.session(sessionID, in: db) }
            var movedCount = 0
            let chunkSize = 400
            var offset = 0
            while offset < unique.count {
                let slice = Array(unique[offset..<min(offset + chunkSize, unique.count)])
                let placeholders = Array(repeating: "?", count: slice.count).joined(separator: ",")
                let rows = try StoryWorldBookRecord.fetchAll(
                    db,
                    sql: "SELECT * FROM storyWorldBookEntries WHERE id IN (\(placeholders))",
                    arguments: StatementArguments(slice)
                )
                for record in rows {
                    guard !record.isIdentityBound, record.sessionID != targetSession else { continue }
                    var moved = StoryWorldBookRecord(
                        sessionID: sessionID,
                        keywords: record.keywords,
                        content: record.content,
                        constant: record.constant,
                        priority: record.priority,
                        scanDepth: record.scanDepth,
                        position: record.position,
                        enabled: record.enabled,
                        groupName: record.groupName,
                        spoilerGuard: record.spoilerGuard
                    )
                    moved.triggers = record.triggers
                    moved.triggers?.hostPrimaryBook = nil
                    moved.analysisHistory = nil
                    try moved.insert(db)
                    try db.execute(
                        sql: """
                        UPDATE storyWorldBookEntries SET tavernOrder=(
                            SELECT tavernOrder FROM storyWorldBookEntries WHERE id=?
                        ) WHERE id=?
                        """,
                        arguments: [record.id, moved.id]
                    )
                    _ = try StoryWorldBookRecord.deleteOne(db, key: record.id)
                    movedCount += 1
                }
                offset += chunkSize
            }
            return movedCount
        }
    }

    public func storyRegexRules(sessionID: UUID? = nil) throws -> [StoryRegexRecord] {
        try queue.read { try Self.applicable(StoryRegexRecord.self, to: sessionID, in: $0) }
    }

    public func saveStoryRegexRule(_ rule: StoryRegexRecord) throws {
        _ = try rule.rule() // Reject invalid expressions before publishing an unusable configuration.
        try queue.write { db in
            if let saved = try StoryRegexRecord.fetchOne(db, key: rule.id), saved.sessionID != rule.sessionID {
                throw StoryTurnError.staleCount
            }
            try rule.save(db)
        }
    }

    /// Replace just the reviewed branch rules. Never let a concurrent UI edit
    /// disappear, or change a global rule as a side effect of a local replacement.
    public func replaceTavernRegexes(_ changes: [StoryRegexRecord], originals: [StoryRegexRecord], sessionID: UUID) throws {
        let key = sessionID.uuidString
        guard Set(changes.map(\.id)).count == changes.count else { throw StoryTurnError.staleCount }
        for row in changes {
            try Task.checkCancellation()
            guard row.sessionID == key else { throw StoryTurnError.staleCount }
            _ = try row.rule()
        }
        try StoryTurnError.protect {
            try queue.write { db in
                let current = try Self.applicable(StoryRegexRecord.self, to: sessionID, in: db).filter { $0.sessionID == key }
                guard current == originals,
                      try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM storySessions WHERE id=?)",
                                        arguments: [key]) == true else { throw StoryTurnError.staleCount }
                let previous = Set(current.map(\.id))
                for rule in changes where !previous.contains(rule.id) {
                    guard UUID(uuidString: rule.id) != nil, try StoryRegexRecord.fetchOne(db, key: rule.id) == nil else {
                        throw StoryTurnError.staleCount
                    }
                }
                // Keep the slots among same-priority global rules while reordering local rules.
                let order = try StoryTimelineState.order(StoryRegexRecord.self, sessionID: sessionID, in: db)
                let slots = order.values.sorted()
                try db.execute(sql: "DELETE FROM storyRegexRules WHERE sessionID=?", arguments: [key])
                for (position, rule) in changes.enumerated() {
                    try Task.checkCancellation()
                    try rule.insert(db)
                    if slots.indices.contains(position) {
                        try db.execute(sql: "UPDATE storyRegexRules SET tavernOrder=? WHERE id=?", arguments: [slots[position], rule.id])
                    }
                }
                try Task.checkCancellation()
            }
        }
    }

    /// Replace global (`sessionID IS NULL`) regex rules atomically for scripts such as Twintail.
    public func replaceGlobalTavernRegexes(_ changes: [StoryRegexRecord], originals: [StoryRegexRecord]) throws {
        guard Set(changes.map(\.id)).count == changes.count else { throw StoryTurnError.staleCount }
        for row in changes {
            try Task.checkCancellation()
            guard row.sessionID == nil else { throw StoryTurnError.staleCount }
            _ = try row.rule()
        }
        try StoryTurnError.protect {
            try queue.write { db in
                let current = try Self.applicable(StoryRegexRecord.self, to: nil, in: db).filter { $0.sessionID == nil }
                guard current == originals else { throw StoryTurnError.staleCount }
                let previous = Set(current.map(\.id))
                for rule in changes where !previous.contains(rule.id) {
                    if let existing = try StoryRegexRecord.fetchOne(db, key: rule.id), existing.sessionID != nil {
                        throw StoryTurnError.staleCount
                    }
                }
                let order = try StoryTimelineState.order(StoryRegexRecord.self, sessionID: nil, in: db)
                let slots = order.values.sorted()
                try db.execute(sql: "DELETE FROM storyRegexRules WHERE sessionID IS NULL")
                for (position, rule) in changes.enumerated() {
                    try Task.checkCancellation()
                    try rule.insert(db)
                    if slots.indices.contains(position) {
                        try db.execute(sql: "UPDATE storyRegexRules SET tavernOrder=? WHERE id=?", arguments: [slots[position], rule.id])
                    }
                }
                try Task.checkCancellation()
            }
        }
    }

    public func deleteStoryRegexRule(id: String) throws {
        try queue.write { _ = try StoryRegexRecord.deleteOne($0, key: id) }
    }

    static func variables(_ id: UUID, in db: Database) throws -> StoryVariableSnapshot {
        try storedVariables(id, in: db).exported
    }

    func storedStoryVariables(sessionID: UUID) throws -> StoryStoredVariables {
        try queue.read { try Self.storedVariables(sessionID, in: $0) }
    }

    static func storedVariables(_ id: UUID, in db: Database) throws -> StoryStoredVariables {
        guard let data = try Data.fetchOne(db, sql: "SELECT snapshot FROM storyVariableSnapshots WHERE sessionID = ?", arguments: [id.uuidString])
        else { return .init(sessionID: id, values: [:]) }
        let snapshot = try JSONDecoder().decode(StoryStoredVariables.self, from: data)
        guard snapshot.sessionID == id else { throw StoryTurnError.storage }
        return snapshot
    }

    static func saveVariables(_ snapshot: StoryVariableSnapshot, in db: Database) throws {
        let old = try storedVariables(snapshot.sessionID, in: db)
        try saveStoredVariables(old.replacing(snapshot.values), in: db)
    }

    static func saveStoredVariables(_ snapshot: StoryStoredVariables, in db: Database) throws {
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
        if let profileID = task?.assignedProfileID { return try? StoryModelVault.loadConfiguration(forProfileID: profileID) }
        if task?.requiresModelBinding == true { return nil }
        return auxiliaryConfiguration(profileID: nil) ?? fallback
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
        guard let id = StoryPresetSelection.manual(panelID: fallbackPresetID, sessionPresetID: session.presetID) else {
            throw StoryPresetStorageError.unavailable
        }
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
            guard !tasks.isEmpty, !turn.isSystem, let all = try? storyTurns(sessionID: session.id),
                  all.last == turn else { return }
            let history = all.filter { !$0.isSystem }
            for task in tasks where !task.scaffold.isEmpty && !task.usesBrowserHost && task.isDue(after: history) {
                guard !Task.isCancelled, Self.areScheduledTasksEnabled(defaultsSuiteName: defaultsSuiteName) else { return }
                guard task.permitsScheduledModelCall else { continue }
                // An earlier task may have suspended while the user changed or
                // revoked this one. Check the saved source before fetching a transport.
                switch source {
                case .preset(let preset):
                    guard (try? storyPreset(id: preset.summary.id)) == preset else { return }
                case .custom(let scope):
                    guard Self.customScheduledTasks(scope: scope, defaultsSuiteName: defaultsSuiteName).contains(task) else { continue }
                }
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
        guard !task.disabled, !task.scaffold.isEmpty, expectedTurn == nil || task.permitsScheduledModelCall else {
            throw StoryGenerationError.unsupported
        }
        if task.requiresModelBinding || task.assignedProfileID != nil {
            guard let profile = task.assignedProfileID,
                  let target = try StoryModelVault.loadConfiguration(forProfileID: profile),
                  transport == nil || transport?.configuration == target else { throw StoryModelVaultError.configurationChanged }
        }
        if case .preset(let preset) = source, !preset.summary.canSelect { throw StoryGenerationError.unsupported }
        let history = try storyAnalysisHistory(sessionID: session.id)
        guard session.isSameCast(as: try taskSession(session.id)) else { throw StoryTurnError.staleCount }
        let turns = session.heardTurns(history.turns)
        let first = turns.first(where: \.isHearingProjection)?.sequence
        if let expectedTurn, turns.last?.id != expectedTurn { throw StoryTurnError.staleCount }
        let messages = StoryPresetTaskRunner.buildMessages(for: task, session: session, profile: session.profile ?? .init(),
            turns: turns.filter { !$0.isSystem },
            worldBookEntries: try storyWorldBookEntries(sessionID: session.id).excludingAnalysis(from: first).filter { $0.applies(to: session) },
            variables: try exportStoryVariables(sessionID: session.id).values)
        guard !messages.isEmpty else { throw StoryGenerationError.budget }
        let transport = try transport ?? Self.auxiliaryModelTransport(configuration: Self.resolveTaskConfiguration(for: task))
        let config = transport.configuration
        var payload: [String: Any] = ["model": config.model, "stream": config.runtime.streamEnabled,
                                      "messages": messages.map { ["role": $0.role, "content": $0.content] }]
        if case .preset(let preset) = source {
            payload.merge(try preset.inheritedSampling(for: config.runtime.protocolSettings.kind)) { _, value in value }
        }
        let body = try JSONSerialization.data(withJSONObject: payload)
        guard body.count <= StoryBuffer.maxBytes else { throw StoryGenerationError.budget }
        return try await StoryRequestMeasure.run(sessionID: session.id, role: .scheduledTask) {
            let reply = try await transport.fetch(config, body)
            guard reply.utf8.count <= StoryModelSSEParser.maxBytes else { throw StoryGenerationError.budget }
            let updates = StoryPresetTaskRunner.extractTaggedVariables(from: reply, task: task)
            if expectedTurn != nil, !Self.areScheduledTasksEnabled(defaultsSuiteName: defaultsSuiteName) {
                throw CancellationError()
            }
            if expectedTurn != nil, case .custom(let scope) = source,
               !Self.customScheduledTasks(scope: scope, defaultsSuiteName: defaultsSuiteName).contains(task) {
                throw StoryTurnError.staleCount
            }
            let changed = try self.publishTaskUpdates(updates, task:task, session:session, source:source,
                                                      latest:turns.last?.id, revision:history.revision, automatic:expectedTurn != nil)
            if expectedTurn != nil, let turn = turns.last, !changed.isEmpty {
                try? self.applyAutomaticVariables(changed, session:session, turn:turn, defaultsSuiteName:defaultsSuiteName)
            }
            return updates
        }
    }

    private func publishTaskUpdates(_ updates: [String: String], task: StoryPresetScheduledTask, session: StorySession,
                                    source: TaskSource, latest: UUID?, revision: Int, automatic: Bool) throws -> [String:String] {
        let sessionID = session.id
        return try queue.write { db in
            try Task.checkCancellation()
            guard session.isSameCast(as: try StoryWorldBookOwnership.session(sessionID, in: db)) else {
                throw StoryTurnError.staleCount
            }
            // The transport suspended: don't publish stale history or overwrite a changed task configuration.
            let newest = try String.fetchOne(db, sql: "SELECT id FROM storyTurns WHERE sessionID=? ORDER BY sequence DESC LIMIT 1",
                                             arguments: [sessionID.uuidString])
            if case .preset(let preset) = source, try !StoryPresetRows.read(preset.summary.id, in: db).scheduledTasks.contains(task) {
                throw StoryTurnError.staleCount
            }
            guard newest == latest?.uuidString,
                  try Int.fetchOne(db, sql: "SELECT historyRevision FROM storySessions WHERE id=?", arguments: [sessionID.uuidString]) == revision
            else { throw StoryTurnError.staleCount }
            guard !updates.isEmpty else { return [:] }
            let current = try Self.storedVariables(sessionID, in: db)
            let changed = updates.filter { current.values[$0.key] != $0.value }
            let merged = current.values.merging(updates) { _, new in new }
            let stored = current.replacing(merged, scheduled: automatic ? Set(changed.keys) : [])
            try Self.saveStoredVariables(stored, in: db)
            guard task.archiveCallEnabled, task.archiveAutoSync else { return changed }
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
                let old = try StoryWorldBookRecord.fetchOne(db, key: id)
                if let old {
                    guard old.sessionID == sessionID.uuidString, old.applies(to: session) else { continue }
                    row.enabled = old.enabled
                    row.spoilerGuard = old.spoilerGuard
                }
                var triggers = old?.triggers ?? StoryWorldBook.Triggers()
                triggers.probability = min(100, max(0, rule.probability))
                if ["at_depth", "atDepth", "4"].contains(rule.position) {
                    triggers.injectionDepth = max(0, rule.depth); triggers.injectionRole = rule.role
                } else {
                    triggers.injectionDepth = nil
                    triggers.injectionRole = nil
                }
                row.triggers = triggers
                try row.save(db)
            }
            try Task.checkCancellation()
            return changed
        }
    }

    public func exportStoryVariables(sessionID: UUID) throws -> StoryVariableSnapshot {
        try queue.read { try Self.variables(sessionID, in: $0) }
    }

    public func importStoryVariables(_ snapshot: StoryVariableSnapshot) throws {
        // Both WebKit hosts and script buttons save complete dictionaries here.
        // An unrelated edit must not turn an unchanged task value into a new scene.
        try queue.write { try Self.saveVariables(snapshot, in: $0) }
    }

    /// A host command and a Quick Reply can arrive together. Merge on the database queue so
    /// that changing one key never replaces a different key saved between two actor hops.
    public func updateStoryVariables(sessionID: UUID, mutate: @Sendable (inout [String: String]) throws -> Void) throws -> [String: String] {
        try queue.write { db in
            try Task.checkCancellation()
            let stored = try Self.storedVariables(sessionID, in: db)
            var values = stored.values
            try mutate(&values)
            try Self.saveStoredVariables(stored.replacing(values), in: db)
            try Task.checkCancellation()
            return values
        }
    }

    public func deleteStoryVariables(sessionID: UUID) throws {
        try queue.write { try $0.execute(sql: "DELETE FROM storyVariableSnapshots WHERE sessionID = ?", arguments: [sessionID.uuidString]) }
    }

    /// Freeze revision and transcript in the same read. A count alone cannot detect
    /// edits, persona changes or a different reply at the same sequence.
    func storyGenerationHistory(for session: StorySession) throws -> (turns: [StoryTurn], revision: Int) {
        try StoryTurnError.protect {
            try queue.read { db in try Self.generationHistory(for: session, in: db) }
        }
    }

    private static func generationHistory(for session: StorySession, in db: Database) throws -> (turns: [StoryTurn], revision: Int) {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM storySessions WHERE id=?",
                                         arguments: [session.id.uuidString]) else { throw StoryTurnError.unavailableSession }
        let stored = try StoryRows.decode(row)
        guard stored.roleName == session.roleName, session.isSameCast(as: stored),
              stored.customOpening == session.customOpening else { throw StoryTurnError.staleCount }
        return (try StoryTurnRows.list(sessionID: session.id, in: db), row["historyRevision"] as Int)
    }

    // Pin the browser projection to the very same read as the transcript revision.
    private func hookSnapshot(for session: StorySession, turns: [StoryTurn], lastID: UUID?, hearingFrom: Int?) throws
        -> (turns: [StoryTurn], revision: Int, input: StoryTavernHookView) {
        try queue.read { db in
            let history = try StoryTurnError.protect { try Self.generationHistory(for: session, in: db) }
            let total = history.turns.count
            guard turns.count == total - (lastID == nil ? 0 : 1),
                  lastID == nil || history.turns.last?.id == lastID,
                  history.turns.prefix(turns.count).elementsEqual(turns) else { throw StoryTurnError.staleCount }
            let input = try StoryTavernInputs(session.id, through: turns.count, of: total, in: db)
                .browserView(for: session, through: turns.count, hearingFrom: hearingFrom, in: db)
            return (history.turns, history.revision, input)
        }
    }

    public func storyTavernHookWorkspace(for session: StorySession, requestID: UUID,
                                         turns: [StoryTurn], rewindingLast lastID: UUID?, action: String? = nil,
                                         preset: StoryPresetVersion? = nil,
                                         runtime: StoryModelRuntimeSettings? = nil,
                                         quickReplies: [StoryQuickAction] = [],
                                         browserEvents: Bool = true,
                                          pluginContinuation: StoryPluginContinuation? = nil) async throws -> StoryTavernHookWorkspace {
        try Task.checkCancellation()
        let first = session.heardTurns(turns).first(where: \.isHearingProjection)?.sequence
        let history = try hookSnapshot(for: session, turns: turns, lastID: lastID, hearingFrom: first)
        let total = history.turns.count
        let input = history.input
        let globals = StoryGlobalVariablesStore.visible(StoryGlobalVariablesStore.load(), sessionID: session.id, rewinding: lastID != nil)
        var work = StoryTavernHookWrite(session: session, requestID: requestID, revision: history.revision,
                                       count: total, cutoff: turns.count, original: input, value: input,
                                       originalGlobals: globals, globals: globals, pendingUser: nil, sourceAction: action,
                                       hearingFrom: first, quickReplies: quickReplies, browserEvents: browserEvents)
        if let action {
            let preceding = lastID == nil ? nil : history.turns.last
            let replays = preceding?.userText?.utf8.elementsEqual(action.utf8) == true
            let presented = replays ? preceding.flatMap { session.heardTurn($0).userText } ?? "" : action
            let visible = try pluginContinuation?.projecting(turns, in: session) ?? turns
            let staged = try work.runQuickReplies(activations: nil, turns: visible, input: presented,
                                                  canReplaceInput: !replays && !action.isEmpty)
            work.pendingUser = try StoryPendingPlayer.make(action: replays ? action : staged, previous: preceding,
                requestID: requestID, sequence: turns.count + 1, session: session, view: work.value,
                globals: work.globals, preset: preset)
        }
        let limits = try runtime.map { try StoryTavernTokenLimits(runtime: $0, preset: preset) }
        return await StoryTavernHookWorkspace(work, tokenLimits: limits)
    }

    func storyTavernConfiguration(for id: UUID, request: StoryTavernConfiguration,
                                  through cutoff: Int? = nil, expectedCount: Int? = nil,
                                  replySequence: Int? = nil) throws -> StoryTavernConfiguration {
        try queue.read { db in
            var config = request
            let input = try StoryTavernInputs(id, through: cutoff, of: expectedCount, in: db)
            // The active reply is stored separately. Count the archived choices
            // on the same read without loading their texts or state snapshots.
            if let replySequence {
                let archived = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM storyReplyChoices WHERE sessionID=? AND sequence=?",
                                                arguments: [id.uuidString, replySequence]) ?? 0
                let selected = try StoryReplyRows.selected(replySequence, sessionID: id, in: db)
                config.replySelection = (archived + 1, selected + 1)
            }
            let entries = input.entries.excludingAnalysis(from: request.hearingFrom), rules = input.rules, local = input.variables
            let savedActivations = input.prefix?.activations ?? [:]
            if let hooks = request.hookWrite {
                guard hooks.session.id == id, hooks.hearingFrom == request.hearingFrom,
                      try input.browserView(for: hooks.session, through: cutoff, hearingFrom: request.hearingFrom, in: db) == hooks.original else {
                    throw StoryTurnError.staleCount
                }
            }
            config.captureGlobals(for: id, rewinding: input.prefix != nil)
            config.storedPluginValues = input.pluginValues
            config.projectedScene = input.prefix?.projection
            if let first = request.hearingFrom {
                var scene = input.prefix?.projection ?? StorySceneProjection.current(id)
                let baseline = try StoryTimelineState.before(first, sessionID: id, in: db)?.projection
                    ?? StorySceneProjection.current(id, through: first - 1)
                scene.invalidateAnalysis(from: first, baseline: baseline)
                config.projectedScene = scene
            }
            config.storedWorldBookEntries = entries
            config.worldBookAccess = try StoryWorldBookAccess(entries: entries, sessionID: id,
                rewinding: cutoff != nil && (cutoff ?? 0) < (expectedCount ?? 0), in: db)
            config.worldBook.entries.removeAll { $0.sessionID != nil && $0.sessionID != id }
            config.worldBook.lastActivation.removeAll()
            if entries.contains(where: { ($0.triggers?.sticky ?? 0) > 0 || ($0.triggers?.cooldown ?? 0) > 0 }) {
                let activations = try Row.fetchAll(db, sql: """
                    SELECT a.entryID, MAX(t.sequence) AS started FROM storyTurns t
                    JOIN storyWorldBookActivations a ON a.turnID=t.id
                    WHERE t.sessionID=? AND t.sequence<=COALESCE(?,t.sequence) GROUP BY a.entryID
                    """, arguments: [id.uuidString, cutoff])
                for row in activations {
                    let entryID: String = row["entryID"], sequence: Int = row["started"]
                    config.worldBook.lastActivation[entryID] = sequence
                }
            }
            config.worldBook.lastActivation.merge(savedActivations) { _, saved in saved }
            config.worldBook.lastActivation = config.worldBook.lastActivation.filter { !request.maskedActivations.contains($0.value) }
            config.regex = try request.regex.addingNativeRules(rules.map { try $0.rule() })
            config.branchVariables[id, default: [:]].merge(local) { _, committed in committed }
            return config
        }
    }
}

// MARK: - Post-commit automatic assistance

extension LibraryStore {
    func registerAutomaticWork(owner: StorySession, turn: StoryTurn, rules: [StoryStageRule],
                               settings: StoryWorldSettings?) throws -> StoryAutomaticBatch? {
        let id = owner.id
        let previous = try queue.read { db in try StoryAutomaticRows.load(id, in:db) }
        let due = rules.filter { $0.interval > 0 && $0.isCurrent() }
        let considerScene = settings.map {
            $0.enabled && $0.strategy != .lean && (($0.people && $0.automaticPeople) || ($0.world && $0.automaticWorld))
        } == true
        guard considerScene || due.contains(where: { turn.sequence.isMultiple(of:$0.interval) }) ||
                previous.contains(where: { $0.kind == .memory }) else { return nil }

        let tip = try worldTip(sessionID:id)
        guard tip.turn == turn else { throw StoryTurnError.staleCount }
        var jobs: [StoryWorldInference.Work] = []
        var absent = Set<String>(), archived = Set<String>()
        // Resolve a delayed introduction from current local facts, even when the person
        // has left the scene. Never revive a hidden or retired identity from a queue row.
        if considerScene, let settings, let scene = try? automaticScene(sessionID:id, after:turn,
            settings:settings, owner:owner, pending:Set(previous.compactMap(\.personID)),
            deferredWorld:previous.contains(where: { $0.kind == .world })) {
            jobs = scene.jobs
            let active = Set(jobs.flatMap(\.targets))
            for ticket in previous {
                if let person = ticket.personID, settings.people && settings.automaticPeople {
                    if !scene.waiting.contains(person) { archived.insert(ticket.slot) }
                    else if !active.contains(person) { absent.insert(ticket.slot) }
                }
                if ticket.kind == .world, settings.world, settings.automaticWorld,
                   !jobs.contains(where: { $0.purposes.contains(.world) }) { archived.insert(ticket.slot) }
            }
        }
        // A description without an identity belongs only to the originating
        // turn. Never retry it using a different scene's people or evidence.
        if previous.contains(where: { $0.slot == StoryAutomaticTicket.cast && $0.origin != turn.id.uuidString }) {
            archived.insert(StoryAutomaticTicket.cast)
        }
        let enabledSlots = Set(due.map(\.slot))
        for ticket in previous where ticket.kind == .memory && !enabledSlots.contains(ticket.slot) {
            archived.insert(ticket.slot)
        }
        let batch = StoryAutomaticBatch.plan(owner:owner, turn:turn, revision:tip.revision, settings:settings,
                                            rules:due, previous:previous.filter { !archived.contains($0.slot) }, work:jobs)
        guard !batch.tickets.isEmpty || !absent.isEmpty || !archived.isEmpty else { return nil }
        try queue.write { db in
            try Self.validateStoryAnalysis(owner:owner, revision:tip.revision, count:turn.sequence, in:db)
            try StoryAutomaticRows.register(batch, archived:archived, absent:absent, in:db)
        }
        NotificationCenter.default.post(name:StoryTaskScheduler.didChange, object:id)
        if previous.contains(where: \.isSceneFailure) {
            NotificationCenter.default.post(name:LibraryService.storyAssistanceDidChange, object:id)
        }
        return batch.tickets.isEmpty ? nil : batch
    }

    func currentAutomaticWork(_ batch: StoryAutomaticBatch) throws -> Set<String> {
        try queue.read { db in
            let revision = try Self.analysisRevision(owner: batch.owner, count: batch.turn.sequence, in: db)
            let slots = try StoryAutomaticRows.current(batch, in: db)
            if revision == batch.revision { return slots }
            let tip = try Self.savedTurn(sessionID: batch.sessionID, turnID: batch.turn.id, in: db)
            guard let frame = StoryWorldJournal.latest(batch.sessionID),
                  StoryWorldJournal.isDirectorAnnotation(tip, in: frame, sessionID: batch.sessionID,
                                                         from: batch.revision, to: revision)
            else { throw StoryTurnError.staleCount }
            return slots.subtracting(batch.rules.map(\.slot))
        }
    }

    func cancelAutomaticWork(_ batch: StoryAutomaticBatch, slots: Set<String>) throws {
        try queue.write { db in try StoryAutomaticRows.cancel(batch, slots:slots, in:db) }
        NotificationCenter.default.post(name:StoryTaskScheduler.didChange, object:batch.sessionID)
        NotificationCenter.default.post(name:LibraryService.storyAssistanceDidChange, object:batch.sessionID)
    }

    func retireAutomaticScene(_ request: StoryWorldRequest, changed: Set<UUID>) throws {
        guard !request.automatic else { return }
        var slots = changed.intersection(request.targets).map(StoryAutomaticTicket.person)
        if request.includesWorld { slots.append("world") }
        guard !slots.isEmpty else { return }
        try queue.write { db in
            for slot in slots {
                try db.execute(sql: "DELETE FROM storyAutomaticWork WHERE sessionID=? AND slot=?",
                               arguments:[request.sessionID.uuidString, slot])
            }
        }
        NotificationCenter.default.post(name:StoryTaskScheduler.didChange, object:request.sessionID)
        NotificationCenter.default.post(name:LibraryService.storyAssistanceDidChange, object:request.sessionID)
    }

    func settleAutomaticWork(_ batch: StoryAutomaticBatch, slots: Set<String>,
                             status: StoryAutomaticStatus?, attempted: Bool) throws {
        guard !slots.isEmpty else { return }
        try queue.write { db in
            try StoryAutomaticRows.settle(batch, slots:slots, status:status, attempted:attempted, in:db)
        }
        NotificationCenter.default.post(name:StoryTaskScheduler.didChange, object:batch.sessionID)
        // Avoid a second cast projection in every active theater on routine deferrals.
        if batch.tickets.contains(where: { ticket in
            slots.contains(ticket.slot) && (ticket.kind == .people || ticket.kind == .world) &&
                (ticket.status.isFailure || status?.isFailure == true)
        }) {
            NotificationCenter.default.post(name:LibraryService.storyAssistanceDidChange, object:batch.sessionID)
        }
    }

    func skipDeferredStage(_ stage: StoryPendingAssistance.Stage) throws {
        try queue.write { db in
            let owner = try StoryWorldBookOwnership.session(stage.sessionID, in:db)
            guard try owner.firstRestrictedSequence(in:db) == nil else { throw StoryTaskProblem.changed }
            try StoryAutomaticRows.skip(stage, in:db)
        }
        NotificationCenter.default.post(name:StoryTaskScheduler.didChange, object:stage.sessionID)
    }

    func validateAssistanceTickets(_ retry: StoryPendingAssistance.Retry) throws {
        let rows = try queue.read { db in try StoryAutomaticRows.load(retry.sessionID, in:db) }
        let bySlot = Dictionary(uniqueKeysWithValues:rows.map { ($0.slot, $0) })
        guard !retry.tickets.isEmpty, retry.tickets.allSatisfy({ $0.isSceneFailure && bySlot[$0.slot] == $0 }) else {
            throw StoryTaskProblem.changed
        }
    }

    func pendingStoryAssistance(sessionID id: UUID, failuresOnly: Bool = false) throws -> [StoryPendingAssistance] {
        let rows = try queue.read { db -> [StoryAutomaticTicket] in
            var all = try StoryAutomaticRows.load(id, in:db)
            // A local message or a turn with automation off need not register
            // another batch. Never preview its text under an old cast ticket.
            if all.contains(where: { $0.slot == StoryAutomaticTicket.cast }) {
                let tip = try String.fetchOne(db, sql: "SELECT id FROM storyTurns WHERE sessionID=? ORDER BY sequence DESC LIMIT 1",
                                              arguments: [id.uuidString])
                all.removeAll { $0.slot == StoryAutomaticTicket.cast && $0.origin != tip }
            }
            if failuresOnly && !all.contains(where:\.isSceneFailure) { return [] }
            let owner = try StoryWorldBookOwnership.session(id, in:db)
            guard try owner.firstRestrictedSequence(in:db) == nil else { return [] }
            if owner.isPureTavern { return failuresOnly ? [] : all.filter { $0.kind == .memory } }
            return failuresOnly ? all.filter(\.isSceneFailure) : all
        }
        guard !rows.isEmpty else { return [] }
        let pending = Set(rows.compactMap(\.personID))
        var visible = Set<UUID>()
        if !pending.isEmpty {
            let owner = try storyCastSnapshot(id)
            let people = StoryPeople.project(session:owner, sheets:StoryCharacterVisualStore.load(sessionID:id))
            visible = StoryWorldInference.waitingPeople(people, ids:pending)
        }
        let known = rows.filter { row in row.personID.map(visible.contains) ?? true }
        let groups = Dictionary(grouping:known, by:\.kind)
        var seen = Set<StoryTaskKind>()
        return known.compactMap { first in
            guard seen.insert(first.kind).inserted else { return nil }
            let failed = groups[first.kind, default:[]].filter(\.isSceneFailure)
            let row = failed.first ?? first
            var blocked: StoryPendingAssistance.Stage?
            if row.kind == .memory, row.status == .context, let review = row.review {
                blocked = .init(sessionID:id, slot:row.slot, origin:row.origin, review:review)
            }
            var item = StoryPendingAssistance(kind:row.kind, sinceTurn:row.since,
                                              detail:row.status.detail, blockedStage:blocked)
            if row.isSceneFailure, let token = row.review, let review = UUID(uuidString:token) {
                item.retry = .init(sessionID:id, review:review, tickets:failed.filter { $0.review == token })
            }
            return item
        }
    }
}
