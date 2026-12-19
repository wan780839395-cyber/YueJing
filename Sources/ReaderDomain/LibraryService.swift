import CryptoKit
import Foundation
import TXTCore

public struct OpenedBook: Sendable {
    public let book: LibraryBook
    public let document: TXTDocument
    public let chapters: [TXTChapter]
    public let reading: ReadingStart
}

public actor LibraryService {
    public nonisolated let store: LibraryStore

    public func deleteStoryPreset(id: String) async throws {
        try await store.deleteStoryPreset(id: id)
    }

    public func inspectStoryChat(at url: URL) throws -> StoryChatImport {
        guard url.isFileURL else { throw StoryChatFileError.unreadable }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { throw StoryChatFileError.unreadable }
        return try StoryChatJSONL.inspect(data)
    }

    public func writeStoryMessage(_ text: String, kind: StoryMessageKind, session: StorySession,
                                  after expected: StoryTurn?) async throws -> StoryTurn {
        guard activeStoryGenerations.insert(session.id).inserted else { throw StoryGenerationError.busy }
        defer { activeStoryGenerations.remove(session.id) }
        return try await store.writeStoryMessage(text, kind: kind, session: session, after: expected)
    }

    public func editStoryTurn(sessionID: UUID, turnID: UUID, action: String?, narration: String?, expected: StoryTurn? = nil) async throws -> StoryTurn {
        let saved = try await store.editStoryTurn(sessionID: sessionID, turnID: turnID, action: action, narration: narration, expected: expected)
        storyPluginHost.invalidateAnalyses(sessionID: sessionID)
        return saved
    }

    public func selectStoryReply(_ ordinal: Int, sessionID: UUID, expected: StoryTurn) async throws -> StoryTurn {
        try Task.checkCancellation()
        guard activeStoryGenerations.insert(sessionID).inserted else { throw StoryGenerationError.busy }
        defer { activeStoryGenerations.remove(sessionID) }
        let selected = try await store.selectStoryReply(ordinal, sessionID: sessionID, expected: expected)
        storyPluginHost.invalidateAnalyses(sessionID: sessionID)
        return selected
    }

    public func popLastStoryTurn(sessionID: UUID, expectedCount: Int) async throws -> StoryTurn {
        let removed = try await store.popLastStoryTurn(sessionID: sessionID, expectedCount: expectedCount)
        storyPluginHost.invalidateAnalyses(sessionID: sessionID)
        return removed
    }

    public func updateStoryTurnNarration(sessionID: UUID, turnID: UUID, narration: String) async throws {
        try await store.updateStoryTurnNarration(sessionID: sessionID, turnID: turnID, narration: narration)
        storyPluginHost.invalidateAnalyses(sessionID: sessionID)
    }

    public func deleteLatestStoryTurn(sessionID: UUID, turnID: UUID, expectedCount: Int) async throws {
        try await store.deleteLatestStoryTurn(sessionID: sessionID, turnID: turnID, expectedCount: expectedCount)
        storyPluginHost.invalidateAnalyses(sessionID: sessionID)
    }

    private let processor = TXTProcessor()
    private let derivedStorage = DerivedBookStorage()
    private let epubImporter = EPUBImportService()
    private struct Pending { let bytes: Data; let title: String; let encodings: [TXTEncoding] }
    private var pending: [UUID: Pending] = [:]
    private var cancelled: Set<UUID> = []
    private var processed: ProcessedBookCache
    private var reuse = ProcessingReuseStatistics()
    private var readingReuse = ReadingRouteStatistics()
    private struct ReadingBuild: Sendable {
        let id: UUID
        let bookID: String
        let versionID: String
        let encoding: String
        let addedAt: Double
        let task: Task<DerivedBookMetadata, Error>
        var consumers: Set<UUID>
    }
    private var readingBuild: ReadingBuild?
    // Actor-isolated; a second confirmation for this branch must not issue another paid request.
    var activeStoryGenerations: Set<UUID> = []
    var runningWorldJobs: [StoryWorldRequest.Scope: UUID] = [:]
    var storyPluginHost = StoryPluginHost()

    let embeddingProvider: (any StoryEmbeddingProvider)?

    public init(store: LibraryStore, processingCacheLimit: Int = 64 * 1024 * 1024,
                embeddingProvider: (any StoryEmbeddingProvider)? = nil) {
        self.embeddingProvider = embeddingProvider
        self.store = store; processed = ProcessedBookCache(limit: processingCacheLimit)
    }

    /// Recall only from the action and scene prose, not unchosen suggestions or tips.
    func continuationBookSnippets(for session: StorySession, action: String, latestTurn: StoryTurn?,
                                  settings: StoryReferenceSettings = .init(),
                                  priorityEntities: [String] = [],
                                  knownCanonRoles: [String] = []) async throws -> [StoryBookSnippet] {
        try await continuationBookSnippets(
            for: session,
            action: action,
            latestTurn: latestTurn,
            settings: settings,
            priorityEntityGroups: priorityEntities.map { [$0] },
            knownCanonRoles: knownCanonRoles
        )
    }

    func continuationBookSnippets(for session: StorySession, action: String, latestTurn: StoryTurn?,
                                  settings: StoryReferenceSettings = .init(),
                                  priorityEntityGroups: [[String]],
                                  knownCanonRoles: [String] = [],
                                  deceasedNames: [String] = [],
                                  discoveryRoles: [String] = [],
                                  discoveryTurnSeed: Int = 0,
                                  allowDiscovery: Bool = false,
                                  horizonSegmentIndex: Int? = nil) async throws -> [StoryBookSnippet] {
        guard !session.isStandalone, !session.isPureTavern else { return [] }
        let scene = latestTurn?.narration ?? session.customOpening ?? ""
        let prose = StoryActionSuggestions.extractSmallBlock(from: scene).prose
        let keywords = StoryBookFactExtractor.extractKeywords(
            from: [action, prose],
            roleName: session.roleName,
            priorityEntityGroups: priorityEntityGroups
        )
        // A missing local source must not block a saved branch, but cancellation must still propagate.
        let snippets = (try? await storyBookTwoHopSnippets(
            for: session,
            keywords: keywords,
            settings: settings,
            knownCanonRoles: knownCanonRoles,
            deceasedNames: deceasedNames,
            discoveryRoles: discoveryRoles,
            discoveryTurnSeed: discoveryTurnSeed,
            allowDiscovery: allowDiscovery,
            horizonSegmentIndex: horizonSegmentIndex
        )) ?? []
        try Task.checkCancellation()
        return snippets
    }

    func tavernSummary(sessionID: UUID, turns: [StoryTurn]) async throws -> String {
        // The next story consumes only committed automatic summaries. Joining
        // their queue here would block a new turn or a regeneration on pause.
        let generation = storyPluginHost.analysisGeneration(sessionID: sessionID)
        let live = await pluginSummaryDrafts(sessionID: sessionID)
        let saved = try await store.savedStorySummaries(sessionID: sessionID)
        // An edit may also revoke the live results during the database read.
        if let generation, generation != storyPluginHost.analysisGeneration(sessionID: sessionID) { return "" }
        // A plugin and a saved analysis may independently return the same text.
        let grouped = Dictionary(grouping: saved + live, by: \.turnID)
        return turns.prefix { !$0.isHearingProjection }.flatMap { turn -> [String] in
            if turn.isSystem { return [] }
            var seen = Set<String>()
            return (grouped[turn.id] ?? []).map(\.text).filter { seen.insert($0).inserted }
        }.joined(separator: "\n")
    }

    public func runStoryHostRawGeneration(sessionID: UUID, prompt: String, systemPrompt: String? = nil,
                                          transport: StoryModelTransport? = nil) async throws -> String {
        try await store.runStoryHostRawGeneration(sessionID: sessionID, prompt: prompt, systemPrompt: systemPrompt, transport: transport)
    }

    public func runStoryHostRawGeneration(sessionID: UUID, prompt: String, systemPrompt: String? = nil,
                                          profileID: UUID?, transport: StoryModelTransport? = nil) async throws -> String {
        try await store.runStoryHostRawGeneration(sessionID: sessionID, prompt: prompt, systemPrompt: systemPrompt,
                                                  profileID: profileID, transport: transport)
    }

    public func updateStoryPresetEntryEnabled(presetID: String, identifier: String, enabled: Bool) async throws -> StoryPresetVersion {
        try await store.updateStoryPresetEntryEnabled(presetID: presetID, identifier: identifier, enabled: enabled)
    }

    public func retryAuxiliaryScheduledTask(_ failure: StoryAuxiliaryModelFailure) async throws -> [String: String] {
        try await store.retryAuxiliaryScheduledTask(failure)
    }

    public func runStoryCustomScheduledTask(sessionID: UUID, task: StoryPresetScheduledTask,
                                            transport: StoryModelTransport? = nil) async throws -> [String: String] {
        try await store.runStoryCustomScheduledTask(sessionID: sessionID, task: task, transport: transport)
    }

    public func runStoryPresetScheduledTask(sessionID: UUID, taskID: String,
                                            transport: StoryModelTransport? = nil) async throws -> [String: String] {
        try await store.runStoryPresetScheduledTask(sessionID: sessionID, taskID: taskID, transport: transport)
    }

    public func runStoryPresetScheduledTask(sessionID: UUID, taskID: String, fallbackPresetID: String?,
                                            transport: StoryModelTransport? = nil) async throws -> [String: String] {
        try await store.runStoryPresetScheduledTask(sessionID: sessionID, taskID: taskID, fallbackPresetID: fallbackPresetID,
                                                    transport: transport)
    }

    public func storyWorldBookEntries(sessionID: UUID? = nil) async throws -> [StoryWorldBookRecord] {
        try await store.storyWorldBookEntries(sessionID: sessionID)
    }

    public func saveStoryWorldBookEntry(_ entry: StoryWorldBookRecord) async throws {
        try await store.saveStoryWorldBookEntry(entry)
    }

    public func deleteStoryWorldBookEntry(id: String) async throws {
        try await store.deleteStoryWorldBookEntry(id: id)
    }

    @discardableResult
    public func deleteStoryWorldBookEntries(ids: [String]) async throws -> Int {
        try await store.deleteStoryWorldBookEntries(ids: ids)
    }

    @discardableResult
    public func setStoryWorldBookEntriesEnabled(ids: [String], enabled: Bool) async throws -> Int {
        try await store.setStoryWorldBookEntriesEnabled(ids: ids, enabled: enabled)
    }

    @discardableResult
    public func moveStoryWorldBookEntriesScope(ids: [String], sessionID: UUID?) async throws -> Int {
        try await store.moveStoryWorldBookEntriesScope(ids: ids, sessionID: sessionID)
    }

    public func storyRegexRules(sessionID: UUID? = nil) async throws -> [StoryRegexRecord] {
        try await store.storyRegexRules(sessionID: sessionID)
    }

    public func saveStoryRegexRule(_ rule: StoryRegexRecord) async throws {
        try await store.saveStoryRegexRule(rule)
    }

    public func deleteStoryRegexRule(id: String) async throws {
        try await store.deleteStoryRegexRule(id: id)
    }

    public func exportStoryVariables(sessionID: UUID) async throws -> StoryVariableSnapshot {
        try await store.exportStoryVariables(sessionID: sessionID)
    }

    public func importStoryVariables(_ snapshot: StoryVariableSnapshot) async throws {
        try await store.importStoryVariables(snapshot)
        NotificationCenter.default.post(name: StoryVariableSnapshot.didReplaceNotification, object: snapshot.sessionID)
    }

    public func deleteStoryVariables(sessionID: UUID) async throws {
        try await store.deleteStoryVariables(sessionID: sessionID)
        NotificationCenter.default.post(name: StoryVariableSnapshot.didReplaceNotification, object: sessionID)
    }

    /// Drops the service's reference and invalidates in-flight publishers. Active readers may retain theirs.
    public func releaseProcessingCache() { processed.invalidate(); readingBuild?.task.cancel() }

    /// Success means the catalog transaction committed. Managed unlinks can be deferred by leases or disk errors.
    public func deleteBook(_ book: LibraryBook) async throws {
        let generation = processed.generation
        let removals = try await store.deleteBook(book)
        if generation == processed.generation { processed.invalidate(bookID: book.id) }
        if let build = readingBuild, build.bookID == book.id, build.addedAt == book.addedAt { build.task.cancel() }
        await store.reclaim(removals)
    }

    func processingReuseStatistics() -> ProcessingReuseStatistics {
        var value = reuse; value.retainedBytes = processed.estimatedBytes; return value
    }

    public static func openDefault() async throws -> LibraryService {
        let folder = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                 appropriateFor: nil, create: true).appendingPathComponent("YueJing", isDirectory: true)
        let store = try LibraryStore(root: folder)
        await store.reclaim(try await store.pendingRemovals())
        return LibraryService(store: store)
    }

    public func prepareImport(url: URL, ticket: UUID, measure: ProcessingMeasurementObserver? = nil,
                              observe: ImportStageObserver? = nil) async throws -> ImportPreparation {
        try await prepareImportCore(url: url, ticket: ticket, derivedBudget: nil, measure: measure, observe: observe)
    }
    public func prepareReadingImport(url: URL, ticket: UUID, budget: DerivedBookBudget,
                                    measure: ProcessingMeasurementObserver? = nil,
                                    observe: ImportStageObserver? = nil) async throws -> ImportPreparation {
        if url.isFileURL, url.pathExtension.lowercased() == "epub" {
            return try await prepareEPUBImport(url: url, ticket: ticket, observe: observe)
        }
        return try await prepareImportCore(url: url, ticket: ticket, derivedBudget: budget, measure: measure, observe: observe)
    }
    private func prepareImportCore(url: URL, ticket: UUID, derivedBudget: DerivedBookBudget?,
                                  measure: ProcessingMeasurementObserver?, observe: ImportStageObserver?) async throws -> ImportPreparation {
        let generation = processed.begin()
        try await store.beginImport(ticket)
        let staging = await store.stagingURL(ticket: ticket)
        var keepForChoice = false
        defer { if !keepForChoice { Self.removeStaging(staging) } }
        try check(ticket)
        guard url.isFileURL, url.pathExtension.lowercased() == "txt" else { throw LibraryError.notTXT }
        try ProcessingMeasurement.timed(.privateCopy, observe: measure) {
            try Self.copyReadOnlySource(url, to: staging, observe: observe)
        }
        try check(ticket)
        observe?(.stagedReadStarted)
        let data = try ProcessingMeasurement.timed(.read, observe: measure) { try Data(contentsOf: staging, options: .mappedIfSafe) }
        observe?(.stagedReadCompleted)
        guard !data.isEmpty else { throw LibraryError.emptyFile }
        let identity = ProcessingMeasurement.timed(.hash, observe: measure) { Self.identity(data) }
        if let existing = try await store.book(id: identity) {
            try check(ticket)
            observe?(.duplicateFound)
            let receipt = try await store.commitTXT(ticket: ticket, proposed: existing, duplicateOnly: true)
            observe?(.committed)
            if let derivedBudget { await persistImported(receipt, document: nil, budget: derivedBudget, measure: measure) }
            return .completed(receipt)
        }
        let title = url.deletingPathExtension().lastPathComponent
        do {
            observe?(.decodingStarted)
            let document = try await decode(data, measure: measure)
            observe?(.decodingCompleted)
            guard document.utf16Count > 0 else { throw LibraryError.emptyFile }
            try check(ticket)
            let receipt = try await store.commitImport(ticket: ticket, proposed: Self.book(document, title: title))
            if derivedBudget == nil, !receipt.duplicate, !Task.isCancelled { processed.retain(document, chapters: nil, book: receipt.book, token: generation) }
            observe?(.committed)
            if let derivedBudget { await persistImported(receipt, document: document, budget: derivedBudget, measure: measure) }
            return .completed(receipt)
        } catch TXTError.ambiguousEncoding(let candidates) {
            observe?(.ambiguityDetected)
            let cards = try await previews(data, encodings: candidates.map(\.encoding), measure: measure)
            observe?(.previewsReady)
            try check(ticket)
            pending[ticket] = Pending(bytes: data, title: title, encodings: candidates.map(\.encoding))
            keepForChoice = true
            return .choose(EncodingChoice(id: ticket, cards: cards))
        }
    }

    public func confirmImport(ticket: UUID, encoding: TXTEncoding, measure: ProcessingMeasurementObserver? = nil,
                              observe: ImportStageObserver? = nil) async throws -> ImportReceipt {
        try await confirmImportCore(ticket: ticket, encoding: encoding, derivedBudget: nil, measure: measure, observe: observe)
    }
    public func confirmReadingImport(ticket: UUID, encoding: TXTEncoding, budget: DerivedBookBudget,
                                     measure: ProcessingMeasurementObserver? = nil,
                                     observe: ImportStageObserver? = nil) async throws -> ImportReceipt {
        try await confirmImportCore(ticket: ticket, encoding: encoding, derivedBudget: budget, measure: measure, observe: observe)
    }
    private func confirmImportCore(ticket: UUID, encoding: TXTEncoding, derivedBudget: DerivedBookBudget?,
                                  measure: ProcessingMeasurementObserver?, observe: ImportStageObserver?) async throws -> ImportReceipt {
        let generation = processed.begin()
        guard let candidate = pending.removeValue(forKey: ticket) else { throw CancellationError() }
        let staging = await store.stagingURL(ticket: ticket)
        defer { Self.removeStaging(staging) }
        try check(ticket)
        guard candidate.encodings.contains(encoding) else { throw LibraryError.invalidEncoding }
        observe?(.decodingStarted)
        let document = try await decode(candidate.bytes, using: encoding, measure: measure)
        observe?(.decodingCompleted)
        guard document.utf16Count > 0 else { throw LibraryError.emptyFile }
        try check(ticket)
        let receipt = try await store.commitImport(ticket: ticket, proposed: Self.book(document, title: candidate.title))
        if derivedBudget == nil, !receipt.duplicate, !Task.isCancelled { processed.retain(document, chapters: nil, book: receipt.book, token: generation) }
        observe?(.committed)
        if let derivedBudget { await persistImported(receipt, document: document, budget: derivedBudget, measure: measure) }
        return receipt
    }

    public func cancelImport(_ ticket: UUID) async -> ImportCancellation {
        processed.invalidate()
        cancelled.insert(ticket)
        pending.removeValue(forKey: ticket)
        let result = await store.cancelImport(ticket)
        let url = await store.stagingURL(ticket: ticket)
        Self.removeStaging(url)
        return result
    }

    public func openBook(id: String, measure: ProcessingMeasurementObserver? = nil) async throws -> OpenedBook {
        let generation = processed.begin(bookID: id)
        var completed = false
        defer { if !completed { processed.invalidate(ifCurrent: generation) } }
        guard let book = try await store.book(id: id) else { throw LibraryError.missingBook }
        guard let encoding = book.encoding else { throw LibraryError.invalidEncoding }
        let url = try await store.fileURL(bookID: id)
        guard FileManager.default.fileExists(atPath: url.path) else { throw LibraryError.missingFile }
        let data = try ProcessingMeasurement.timed(.read, observe: measure) { try Data(contentsOf: url, options: .mappedIfSafe) }
        // Always inspect actual bytes, including on a warm hit. Size/mtime cannot prove integrity.
        guard ProcessingMeasurement.timed(.hash, observe: measure, { Self.identity(data) }) == book.id else { throw LibraryError.changedFile }
        let cached = processed.lookup(book, token: generation)
        let document: TXTDocument
        if let cached { document = cached.document; reuse.documentHits += 1 }
        else {
            do { document = try await decode(data, using: encoding, measure: measure) }
            catch is CancellationError { throw CancellationError() }
            catch { throw LibraryError.changedFile }
        }
        guard document.documentID == book.id, document.versionID == book.versionID else { throw LibraryError.changedFile }
        let chapters: [TXTChapter]
        if let ready = cached?.chapters { chapters = ready; reuse.chapterHits += 1 }
        else {
            reuse.chapterCalls += 1
            let start = ContinuousClock().now
            defer { ProcessingMeasurement.finish(.chapters, since: start, observe: measure) }
            chapters = try await processor.chapters(in: document)
        }
        try Task.checkCancellation()
        let start = try await store.beginReading(bookID: id, versionID: document.versionID, addedAt: book.addedAt)
        do {
            try Task.checkCancellation()
            let valid = start.anchor.flatMap { anchor -> ReadingAnchor? in
                (try? document.offsets.utf16Offset(for: RawByteOffset(anchor.rawByteOffset))) != nil ? anchor : nil
            }
            let reading = ReadingStart(session: start.session, anchor: valid,
                                       ignoredIncompatibleProgress: start.ignoredIncompatibleProgress || (start.anchor != nil && valid == nil))
            if Task.isCancelled { processed.invalidate(ifCurrent: generation) }
            else { processed.retain(document, chapters: chapters, book: book, token: generation) }
            completed = true
            return OpenedBook(book: book, document: document, chapters: chapters, reading: reading)
        } catch {
            try? await store.finishReading(session: start.session, anchor: nil, sequence: 1)
            throw error
        }
    }

    private static func identity(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private func decode(_ bytes: Data, using encoding: TXTEncoding? = nil,
                        measure: ProcessingMeasurementObserver? = nil) async throws -> TXTDocument {
        reuse.decodeCalls += 1
        let start = ContinuousClock().now
        defer { ProcessingMeasurement.finish(.decode, since: start, observe: measure) }
        let observer: TXTDecodeObserver?
        if let measure { observer = { value in ProcessingMeasurement.decoder(value, observe: measure) } }
        else { observer = nil }
        return try await processor.decode(bytes, using: encoding, observe: observer)
    }

    private func previews(_ data: Data, encodings: [TXTEncoding], measure: ProcessingMeasurementObserver?) async throws -> [EncodingCard] {
        var documents: [TXTDocument] = []
        for encoding in encodings {
            try Task.checkCancellation()
            documents.append(try await decode(data, using: encoding, measure: measure))
        }
        guard let reference = documents.first else { throw LibraryError.invalidEncoding }
        var firstDifference = data.count
        for other in documents.dropFirst() {
            var left = reference.text.unicodeScalars.makeIterator(), right = other.text.unicodeScalars.makeIterator()
            var position = 0, checked = 0
            while let scalar = left.next() {
                if checked % 1024 == 0 { try Task.checkCancellation() }; checked += 1
                guard scalar == right.next() else {
                    firstDifference = min(firstDifference, try reference.offsets.rawByteOffset(for: UTF16Offset(position)).value)
                    break
                }
                position += scalar.value > 0xFFFF ? 2 : 1
            }
        }
        // Use one original-byte interval for every card, including differences beyond the first 80 graphemes.
        var start = max(0, min(data.count, firstDifference) - 80)
        while start > 0 && !documents.allSatisfy({ (try? $0.offsets.utf16Offset(for: RawByteOffset(start))) != nil }) { start -= 1 }
        var end = min(data.count, start + 240)
        while end < data.count && !documents.allSatisfy({ (try? $0.offsets.utf16Offset(for: RawByteOffset(end))) != nil }) { end += 1 }
        let interval = try RawByteRange(location: RawByteOffset(start), length: end - start)
        return try documents.map { document in
            let range = try document.offsets.utf16Range(for: interval)
            let snippet = (document.text as NSString).substring(with: range.nsRange)
            return EncodingCard(encoding: document.encoding, text: snippet)
        }
    }

    private func check(_ ticket: UUID) throws {
        try Task.checkCancellation()
        if cancelled.contains(ticket) { throw CancellationError() }
    }

    private static func book(_ document: TXTDocument, title: String) -> LibraryBook {
        LibraryBook(id: document.documentID, title: title, encodingRaw: document.encoding.rawValue,
                    versionID: document.versionID, byteCount: document.originalBytes.count, utf16Count: document.utf16Count)
    }

    private static func copyReadOnlySource(_ source: URL, to destination: URL, observe: ImportStageObserver?, maximumBytes: Int? = nil) throws {
        observe?(.scopeRequested)
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        observe?(access ? .scopeGranted : .scopeNotGranted)
        observe?(.sourceMetadataStarted)
        try Self.requireRegularFile(source)
        observe?(.sourceMetadataChecked)
        let coordinator = NSFileCoordinator()
        var coordinationError: NSError?, copyError: Error?
        observe?(.coordinationStarted)
        coordinator.coordinate(readingItemAt: source, options: .withoutChanges, error: &coordinationError) { readable in
            observe?(.accessorStarted)
            do {
                try Self.requireRegularFile(readable)
                observe?(.coordinatedMetadataChecked)
                if let maximumBytes { try EPUBImportService.copyBounded(readable, to: destination, maximumBytes: maximumBytes) }
                else { try FileManager.default.copyItem(at: readable, to: destination) }
                // copyItem must never leave an external symbolic link as the managed "copy".
                try Self.requireRegularFile(destination)
                observe?(.copyCompleted)
            }
            catch { copyError = error }
        }
        observe?(.coordinationFinished)
        if let coordinationError { throw coordinationError }
        if let copyError { throw copyError }
    }

    private static func requireRegularFile(_ url: URL) throws {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw LibraryError.notRegularFile }
    }

    private static func removeStaging(_ url: URL) {
        if FileManager.default.fileExists(atPath: url.path) { try? FileManager.default.removeItem(at: url) }
    }
}

extension LibraryService {
    /// Explicit construction also remains available as a regression/maintenance entry point.
    @discardableResult
    public func buildDerivedBook(id: String, budget: DerivedBookBudget) async throws -> DerivedBookMetadata {
        try await buildDerivedBook(id: id, budget: budget, inject: nil)
    }

    @discardableResult
    func buildDerivedBook(id: String, budget: DerivedBookBudget,
                          inject: DerivedBuildInjection?, imported: TXTDocument? = nil,
                          measure: ProcessingMeasurementObserver? = nil,
                          evictUnleased: Bool = false) async throws -> DerivedBookMetadata {
        let began = ContinuousClock().now
        defer { ProcessingMeasurement.finish(.derivedBuild, since: began, observe: measure) }
        let permit = try await store.reserveDerived(bookID: id, budget: budget, evictUnleased: evictUnleased)
        do {
            let book = permit.book
            guard let encoding = book.encoding else { throw LibraryError.invalidEncoding }
            let document: TXTDocument
            if let imported {
                document = imported; readingReuse.importedDocumentReuses += 1
            } else {
            let url = try await store.fileURL(bookID: id)
            guard FileManager.default.fileExists(atPath: url.path) else { throw LibraryError.missingFile }
            do { try DerivedBookFormat.regularFile(url) }
            catch DerivedStorageError.corruptArtifact { throw LibraryError.notRegularFile }
            // Initial construction is deliberately the old complete decode/chapters algorithm.
            guard book.byteCount > 0 else { throw LibraryError.changedFile }
            let input = try FileHandle(forReadingFrom: url)
            defer { try? input.close() }
            guard try input.seekToEnd() == UInt64(book.byteCount) else { throw LibraryError.changedFile }
            let bytes: Data
            do { bytes = try DerivedBookFormat.read(input, offset: 0, count: book.byteCount, maximumBytes: book.byteCount) }
            catch DerivedStorageError.corruptArtifact { throw LibraryError.changedFile }
            guard try input.seekToEnd() == UInt64(book.byteCount) else { throw LibraryError.changedFile }
            readingReuse.documentDecodes += 1
            do { document = try await processor.decode(bytes, using: encoding) }
            catch is CancellationError { throw CancellationError() }
            catch { throw LibraryError.changedFile }
            }
            guard document.documentID == book.id else { throw LibraryError.changedFile }
            guard document.versionID == book.versionID else { throw DerivedStorageError.versionMismatch }
            readingReuse.chapterBuilds += 1
            let chapterStart = ContinuousClock().now
            let chapters = try await processor.chapters(in: document)
            ProcessingMeasurement.finish(.chapters, since: chapterStart, observe: measure)
            let stage = try await store.derivedStagingURL(permit)
            let prepared = try await derivedStorage.stage(document: document, chapters: chapters, permit: permit,
                                                         url: stage, budget: budget, inject: inject)
            _ = try await store.publishDerived(prepared, permit: permit, inject: inject)
            return DerivedBookMetadata(bookID: id, versionID: book.versionID, encoding: encoding,
                bomByteCount: document.bomByteCount, byteCount: book.byteCount, utf16Count: book.utf16Count,
                chapterCount: chapters.count)
        } catch { await store.abandonDerived(permit); throw error }
    }

    /// At most one rebuild on opening failure. Mid-read corruption invalidates that handle;
    /// callers may explicitly reopen with rebuildIfNeeded, never silently loop or move progress.
    public func openDerivedBook(id: String, budget: DerivedBookBudget,
                                rebuildIfNeeded: Bool = false) async throws -> DerivedBookSource {
        do { return try await openDerivedOnce(id: id, budget: budget) }
        catch let failure as DerivedStorageError {
            guard rebuildIfNeeded, [.missingArtifact, .corruptArtifact, .incompatibleFormat, .versionMismatch].contains(failure) else { throw failure }
            _ = try await buildDerivedBook(id: id, budget: budget)
            return try await openDerivedOnce(id: id, budget: budget)
        }
    }

    private func openDerivedOnce(id: String, budget: DerivedBookBudget,
                                 measure: ProcessingMeasurementObserver? = nil) async throws -> DerivedBookSource {
        guard let book = try await store.book(id: id) else { throw LibraryError.missingBook }
        let lease: DerivedLease?
        do { lease = try await store.leaseDerived(bookID: id) }
        catch DerivedStorageError.missingArtifact { lease = nil }
        do {
            // Even an absent/broken cache never masks a missing/changed original.
            let url = try await store.fileURL(bookID: id)
            guard FileManager.default.fileExists(atPath: url.path) else { throw LibraryError.missingFile }
            do { try DerivedBookFormat.regularFile(url) }
            catch DerivedStorageError.corruptArtifact { throw LibraryError.notRegularFile }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let verificationStart = ContinuousClock().now
            guard book.byteCount > 0, try file.seekToEnd() == UInt64(book.byteCount) else { throw LibraryError.changedFile }
            try file.seek(toOffset: 0)
            var hash = SHA256()
            var remaining = book.byteCount
            while remaining > 0 {
                try Task.checkCancellation()
                let count = min(64 * 1024, remaining)
                guard let block = try file.read(upToCount: count), !block.isEmpty, block.count <= count else { throw LibraryError.changedFile }
                hash.update(data: block); remaining -= block.count
            }
            // Size checks only reject obvious change; every expected byte still participates in SHA.
            let extra = try file.read(upToCount: 1)
            guard extra?.isEmpty != false, try file.seekToEnd() == UInt64(book.byteCount) else { throw LibraryError.changedFile }
            let identity = hash.finalize().map { String(format: "%02x", $0) }.joined()
            ProcessingMeasurement.finish(.sourceVerification, since: verificationStart, observe: measure)
            guard identity == book.id else { throw LibraryError.changedFile }
            guard let lease else { throw DerivedStorageError.missingArtifact }
            guard let current = try await store.book(id: id), current.versionID == book.versionID,
                  current.encodingRaw == book.encodingRaw, current.byteCount == book.byteCount,
                  current.utf16Count == book.utf16Count, current.addedAt == book.addedAt else { throw DerivedStorageError.versionMismatch }
            let artifact = try await store.derivedFileURL(lease)
            guard FileManager.default.fileExists(atPath: artifact.path) else { throw DerivedStorageError.missingArtifact }
            return try DerivedBookSource(url: artifact, lease: lease, book: book, budget: budget, store: store)
        } catch {
            if let lease {
                // Budget/caller cancellation does not make otherwise valid persistent data corrupt.
                if !(error is CancellationError), (error as? DerivedStorageError) != .budgetExceeded {
                    try? await store.invalidateDerived(lease.pointer)
                }
                await store.releaseDerivedLease(lease)
            }
            throw error
        }
    }
}

extension LibraryService {
    func readingRouteStatistics() -> ReadingRouteStatistics { readingReuse }

    private func persistImported(_ receipt: ImportReceipt, document: TXTDocument?, budget: DerivedBookBudget,
                                 measure: ProcessingMeasurementObserver?) async {
        guard !Task.isCancelled else { measure?(ProcessingMeasurement(phase: .derivedDeferred, seconds: 0)); return }
        let reusable = document.flatMap { value -> TXTDocument? in
            value.documentID == receipt.book.id && value.versionID == receipt.book.versionID &&
                value.encoding.rawValue == receipt.book.encodingRaw ? value : nil
        }
        do {
            if reusable == nil {
                do {
                    let ready = try await openDerivedOnce(id: receipt.book.id, budget: budget, measure: measure)
                    await ready.close(); measure?(ProcessingMeasurement(phase: .diskHit, seconds: 0)); return
                } catch let error as DerivedStorageError {
                    guard Self.recoverableDerived(error) else { throw error }
                }
            }
            _ = try await buildForReading(id: receipt.book.id, budget: budget, imported: reusable, measure: measure)
        } catch { measure?(ProcessingMeasurement(phase: .derivedDeferred, seconds: 0)) }
        // ImportReceipt is already committed truth. No derived error or late cancellation escapes.
    }
    private static func recoverableDerived(_ error: DerivedStorageError) -> Bool {
        [.missingArtifact, .corruptArtifact, .incompatibleFormat, .versionMismatch].contains(error)
    }
    private func releaseReadingBuild(_ id: UUID, consumer: UUID) {
        guard var current = readingBuild, current.id == id else { return }
        guard current.consumers.remove(consumer) != nil else { return }
        readingBuild = current
        if current.consumers.isEmpty {
            current.task.cancel()
            let pending = current.task
            Task { _ = try? await pending.value; self.finishReadingBuild(id) }
        }
    }
    private func finishReadingBuild(_ id: UUID) {
        if readingBuild?.id == id { readingBuild = nil }
    }
    private func buildForReading(id: String, budget: DerivedBookBudget, imported: TXTDocument?,
                                 measure: ProcessingMeasurementObserver?,
                                 inject: ReaderOpenInjection? = nil) async throws -> DerivedBookMetadata {
        guard let book = try await store.book(id: id) else { throw LibraryError.missingBook }
        var rechecked = false
        let consumer = UUID()
        let operation: ReadingBuild
        while true {
            try Task.checkCancellation()
            if var previous = readingBuild {
                if previous.bookID == id, previous.versionID == book.versionID,
                   previous.addedAt == book.addedAt,
                   previous.encoding == book.encodingRaw, !previous.consumers.isEmpty, !previous.task.isCancelled {
                    previous.consumers.insert(consumer); readingBuild = previous; operation = previous
                    break
                }
                previous.task.cancel(); _ = try? await previous.task.value
                if readingBuild?.id == previous.id { readingBuild = nil }
                continue // Every suspension can install a different producer; match again.
            }
            if imported == nil, !rechecked {
                rechecked = true
                do {
                    let ready = try await openDerivedOnce(id: id, budget: budget, measure: measure)
                    let metadata = ready.metadata; await ready.close(); return metadata
                } catch let error as DerivedStorageError { guard Self.recoverableDerived(error) else { throw error } }
                continue
            }
            let token = UUID()
            let task = Task {
                try await inject?(.buildStarted)
                try Task.checkCancellation()
                try await self.store.recoverDerivedStorage()
                return try await self.buildDerivedBook(id: id, budget: budget, inject: nil, imported: imported,
                                                       measure: measure, evictUnleased: true)
            }
            operation = ReadingBuild(id: token, bookID: id, versionID: book.versionID, encoding: book.encodingRaw,
                                     addedAt: book.addedAt,
                                     task: task, consumers: [consumer]); readingBuild = operation
            break
        }
        defer { releaseReadingBuild(operation.id, consumer: consumer) }
        return try await withTaskCancellationHandler {
            try await inject?(.buildJoined)
            try Task.checkCancellation()
            let result = try await operation.task.value
            try Task.checkCancellation(); return result
        } onCancel: {
            Task { await self.releaseReadingBuild(operation.id, consumer: consumer) }
        }
    }
    public func openReader(id: String, budget: DerivedBookBudget,
                           measure: ProcessingMeasurementObserver? = nil) async throws -> OpenedReader {
        try await openReader(id: id, budget: budget, measure: measure, inject: nil)
    }
    func openReader(id: String, budget: DerivedBookBudget, measure: ProcessingMeasurementObserver? = nil,
                    inject: ReaderOpenInjection?) async throws -> OpenedReader {
        processed.invalidate() // The product path never retains the legacy full-document cache.
        let permit = try await store.reserveReaderOpen(bookID: id)
        var source: DerivedBookSource?, session: ReadingSession?
        do {
            let value: DerivedBookSource, disposition: ReaderCacheDisposition
            do {
                value = try await openDerivedOnce(id: id, budget: budget, measure: measure)
                disposition = .diskHit; readingReuse.diskHits += 1
                measure?(ProcessingMeasurement(phase: .diskHit, seconds: 0))
            } catch let error as DerivedStorageError {
                guard Self.recoverableDerived(error) else { throw error }
                try Task.checkCancellation(); try await store.recoverDerivedStorage()
                readingReuse.rebuilds += 1
                _ = try await buildForReading(id: id, budget: budget, imported: nil, measure: measure, inject: inject)
                try Task.checkCancellation()
                value = try await openDerivedOnce(id: id, budget: budget, measure: measure); disposition = .rebuilt
            }
            source = value; try Task.checkCancellation()
            try await inject?(.sourceReady); try Task.checkCancellation()
            let start = try await store.beginReader(permit, versionID: value.metadata.versionID)
            session = start.session
            try await inject?(.sessionStarted); try Task.checkCancellation()
            var valid = start.anchor
            if let anchor = valid {
                do { _ = try await value.utf16Offset(for: RawByteOffset(anchor.rawByteOffset)) }
                catch is TXTError { valid = nil }
            }
            try Task.checkCancellation()
            let preferences = try await store.preferences()
            try await inject?(.preferencesLoaded); try Task.checkCancellation()
            try await store.confirmReaderOpen(permit, session: start.session)
            guard let book = try await store.book(id: id), book.versionID == value.metadata.versionID else { throw DerivedStorageError.versionMismatch }
            try Task.checkCancellation(); try await store.confirmReaderOpen(permit, session: start.session)
            let reading = ReadingStart(session: start.session, anchor: valid,
                ignoredIncompatibleProgress: start.ignoredIncompatibleProgress || (start.anchor != nil && valid == nil))
            await store.endReaderOpen(permit)
            try Task.checkCancellation()
            return OpenedReader(book: book, source: value, reading: reading, preferences: preferences, disposition: disposition, store: store)
        } catch {
            if let session { try? await store.finishReading(session: session, anchor: nil, sequence: 1) }
            if let source { await source.close() }
            await store.endReaderOpen(permit); throw error
        }
    }
}

extension LibraryService {
    private func prepareEPUBImport(url: URL, ticket: UUID, observe: ImportStageObserver?) async throws -> ImportPreparation {
        try await store.beginImport(ticket)
        let staging = await store.epubStagingURL(ticket: ticket)
        let work = await store.epubWorkURL(id: ticket)
        defer { Self.removeStaging(staging); Self.removeStaging(work) }
        try check(ticket)
        try Self.copyReadOnlySource(url, to: staging, observe: observe, maximumBytes: EPUBLimits().compressedBytes)
        let preparationObserver: EPUBPreparationObserver = { sample in observe?(sample.stage.importStage) }
        let publication = try await epubImporter.prepare(archiveURL: staging, destination: work, observe: preparationObserver)
        try check(ticket)
        var cover: Data?
        if let path = publication.package.coverPath, publication.package.resource(at: path) != nil {
            // Integrity errors are fatal; only image decoding itself is optional.
            let data = try EPUBResourceStore.data(path: path, publication: publication)
            cover = await EPUBCoverProcessor.shared.thumbnail(data)
        }
        try check(ticket)
        let package = publication.package
        let size = try staging.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        let book = LibraryBook(id: package.sourceSHA256, title: package.title, encodingRaw: "epub",
                               versionID: package.versionID, byteCount: size, utf16Count: 0, format: .epub)
        let readyRoot = await store.epubReadyURL()
        let staged = try await EPUBContentPool.shared.stageReady(publication: publication, root: readyRoot, observe: preparationObserver)
        do {
            try check(ticket)
            let receipt = try await store.commitEPUB(ticket: ticket, proposed: book, package: staged.publication.package, cover: cover)
            if !receipt.duplicate, let reference = staged.publication.package.ready {
                await EPUBContentPool.shared.commitReady(directory: reference.directory, root: readyRoot)
            }
            await staged.release()
            observe?(.committed)
            return .completed(receipt)
        } catch {
            await staged.release()
            throw error
        }
    }

    public func openEPUB(id: String, observe: EPUBPreparationObserver? = nil) async throws -> OpenedEPUBReader {
        let catalogStarted = ContinuousClock.now
        guard let book = try await store.book(id: id), book.format == .epub else { throw LibraryError.missingBook }
        let permit = try await store.reserveReaderOpen(bookID: id)
        var lease: EPUBContentLease?
        do {
            let source = try await store.epubFileURL(bookID: id)
            let readyRoot = await store.epubReadyURL()
            let references = try await store.referencedEPUBReadyDirectories()
            try await EPUBContentPool.shared.reconcileReady(root: readyRoot, referenced: references)
            let decoded = await EPUBContentPool.shared.reusableMetadata(bookID: id, root: readyRoot)
            var snapshot = try await store.storedEPUBSnapshot(bookID: id, reusing: decoded)
            guard EPUBFormat.supportsAuthorStyleRevision(snapshot.package.authorStyleRevision) else {
                throw EPUBError.unsupportedContent
            }
            var preparedOnce = false
            if snapshot.package.ready == nil || snapshot.package.needsAuthorStyleUpgrade {
                snapshot = try await publishReadyForOpen(bookID: id, source: source, root: readyRoot, previous: snapshot, observe: observe)
                preparedOnce = true
            }
            let catalogFinished = ContinuousClock.now
            let prepared: (lease: EPUBContentLease, reused: Bool, timings: EPUBOpeningTimings)
            do {
                prepared = try await EPUBContentPool.shared.acquireReady(archive: source, snapshot: snapshot, root: readyRoot)
            } catch is CancellationError { throw CancellationError() }
            catch LibraryError.changedFile { throw LibraryError.changedFile }
            catch {
                // One exact-source repair, not an unbounded retry or a reason to accept modified metadata.
                let repairStarted = ContinuousClock.now
                snapshot = try await publishReadyForOpen(bookID: id, source: source, root: readyRoot, previous: snapshot, observe: observe)
                let repairFinished = ContinuousClock.now
                let restored = try await EPUBContentPool.shared.acquireReady(archive: source, snapshot: snapshot, root: readyRoot)
                var recoveryTimings = restored.timings
                recoveryTimings.record(.rebuild, since: repairStarted, until: repairFinished)
                recoveryTimings.contentCacheOutcome = .rebuiltAfterInvalidation
                prepared = (restored.lease, false, recoveryTimings)
                preparedOnce = true
            }
            lease = prepared.lease
            let publication = prepared.lease.publication
            var timings = prepared.timings
            timings.metadataDecodeReused = snapshot.decodeReused
            timings.metadataReuseReason = snapshot.reuseReason
            timings.readyPreparationOccurred = preparedOnce
            timings.chapterIndexedMetadata = snapshot.package.ready != nil
            timings.record(.catalog, since: catalogStarted, until: catalogFinished)
            // The pool, not this service/reader, owns the stable version directory.
            try Task.checkCancellation()
            let sessionStarted = ContinuousClock.now
            var sessionBreakdown = EPUBSessionBreakdown()
            let preferencesStarted = ContinuousClock.now
            let preferences = try await store.preferences()
            sessionBreakdown.record(.preferencesCall, since: preferencesStarted)
            let beginStarted = ContinuousClock.now
            let measured = try await store.beginEPUBMeasured(permit, snapshot: snapshot, requestedAt: beginStarted)
            let beginReturned = ContinuousClock.now
            sessionBreakdown.merge(measured.details)
            sessionBreakdown.record(.beginCall, since: beginStarted, until: beginReturned)
            sessionBreakdown.record(.returnResume, since: measured.finishedAt, until: beginReturned)
            let start = measured.start
            do {
                guard let firstPath = start.position?.path ?? publication.package.spine.first,
                      try publication.package.nodes(at: firstPath) != nil else { throw EPUBError.corruptResource }
                let confirmationStarted = ContinuousClock.now
                try await store.confirmReaderOpen(permit, session: start.session)
                sessionBreakdown.record(.confirmCall, since: confirmationStarted)
                try Task.checkCancellation()
                let releaseStarted = ContinuousClock.now
                await store.endReaderOpen(permit)
                sessionBreakdown.record(.releaseCall, since: releaseStarted)
                try Task.checkCancellation()
            } catch {
                try? await store.abandonEPUB(session: start.session)
                throw error
            }
            timings.record(.session, since: sessionStarted)
            timings.sessionBreakdown = sessionBreakdown
            return OpenedEPUBReader(book: book, publication: publication, reading: start, preferences: preferences,
                                    store: store, contentLease: prepared.lease, reusedResources: prepared.reused && !preparedOnce,
                                    openingTimings: timings)
        } catch {
            await lease?.release()
            await store.endReaderOpen(permit)
            throw error
        }
    }

    private func publishReadyForOpen(bookID: String, source: URL, root: URL,
                                     previous: EPUBMetadataSnapshot, observe: EPUBPreparationObserver?) async throws -> EPUBMetadataSnapshot {
        let pool = EPUBContentPool.shared
        let staged: EPUBContentLease
        if previous.package.needsAuthorStyleUpgrade {
            let work = await store.epubWorkURL(id: UUID())
            staged = try await pool.upgradeAuthorStyles(archive: source, expected: previous.package, root: root, work: work, observe: observe)
        } else if previous.package.ready == nil {
            let legacyRoot = await store.epubContentPoolURL()
            let legacy = try await pool.acquire(bookID: bookID, archive: source, snapshot: previous, root: legacyRoot)
            do {
                staged = try await pool.stageReady(publication: legacy.lease.publication, root: root, observe: observe)
                await legacy.lease.release()
            } catch { await legacy.lease.release(); throw error }
        } else {
            let work = await store.epubWorkURL(id: UUID())
            staged = try await pool.rebuildReady(archive: source, expected: previous.package, root: root, work: work, observe: observe)
        }
        do {
            try await store.publishEPUBReady(bookID: bookID, previous: previous, lease: staged)
            if let reference = staged.publication.package.ready {
                await pool.commitReady(directory: reference.directory, root: root, replacing: previous.package.ready?.directory)
            }
            await staged.release()
            return try await store.storedEPUBSnapshot(bookID: bookID)
        } catch { await staged.release(); throw error }
    }
}
