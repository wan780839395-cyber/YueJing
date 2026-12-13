import Combine
import Foundation
import ReaderDomain
import TXTCore

struct StoryImportEvent: Equatable {
    let id: UUID
    let book: LibraryBook
}

@MainActor
final class LibraryViewModel: ObservableObject {
    @Published private(set) var service: LibraryService?
    @Published private(set) var shelf = LibraryShelfIndex(books: [])
    var books: [LibraryBook] { shelf.books }
    @Published private var heroPosition: (book: LibraryBook, fraction: Double)?

    func heroShelfFraction(for book: LibraryBook) -> Double? {
        guard let heroPosition, heroPosition.book == book else { return nil }
        return heroPosition.fraction
    }
    @Published private(set) var importing = false
    @Published private(set) var deletingBook = false
    @Published var encodingChoice: EncodingChoice?
    @Published var message: String?
    @Published var notice: LibraryNotice?
    @Published private(set) var importPresentation = LibraryImportPresentation()
    @Published private(set) var importDiagnostics = ImportDiagnosticState()
    @Published private(set) var fileSelection: FileSelectionSession?
    @Published private(set) var lastStoryImport: StoryImportEvent?
    @Published private(set) var processingSummary: String?
    private var selectionReceivedAt: ContinuousClock.Instant?
    private var importMeasurements: [ProcessingMeasurement] = []
    private var ticket: UUID?
    private var importTask: Task<Void, Never>?
    private var stageSink: (id: UUID, continuation: AsyncStream<ImportStage>.Continuation)?
    private var starting = false
    private var reloadGeneration = UUID()
    private let makeService: @MainActor () async throws -> LibraryService

    init(makeService: @escaping @MainActor () async throws -> LibraryService = { try await LibraryService.openDefault() }) {
        self.makeService = makeService
    }

    func start() async {
        guard !starting else { return }
        starting = true
        defer { starting = false }
        guard service == nil else { await reload(); return }
        do { service = try await makeService(); await reload() }
        catch { message = "无法打开书架：\(ImportSafeFailure(error).summary)" }
    }

    func reload() async {
        guard let service else { return }
        reloadGeneration = UUID()
        let generation = reloadGeneration
        do {
            let result = try await service.store.books()
            guard generation == reloadGeneration else { return }
            let replacement = await LibraryShelfIndex.replacement(for: books, with: result)
            guard generation == reloadGeneration else { return }
            if let replacement { shelf = replacement }
            await updateHeroPosition(generation: generation, service: service)
        } catch {
            guard generation == reloadGeneration else { return }
            heroPosition = nil
            message = "读取书架失败：\(ImportSafeFailure(error).summary)"
        }
    }

    private func updateHeroPosition(generation: UUID, service: LibraryService) async {
        guard let lead = books.first, lead.lastReadAt != nil else {
            if heroPosition != nil { heroPosition = nil }
            return
        }
        let fraction = try? await service.store.shelfReadingFraction(for: lead)
        guard generation == reloadGeneration, books.first == lead else { return }
        if let fraction {
            if heroShelfFraction(for: lead) != fraction { heroPosition = (lead, fraction) }
        } else if heroPosition != nil {
            heroPosition = nil
        }
    }

    var canPresentLibraryFeedback: Bool { fileSelection?.dismissalConfirmed ?? true }
    var canBeginFileSelection: Bool { service != nil && !importing && !deletingBook && canPresentLibraryFeedback }

    func deleteBook(_ book: LibraryBook) {
        guard canBeginFileSelection, encodingChoice == nil, message == nil, let service,
              books.contains(where: { $0.id == book.id && $0.addedAt == book.addedAt && $0.versionID == book.versionID }) else { return }
        deletingBook = true
        Task {
            defer { deletingBook = false }
            do {
                try await service.deleteBook(book)
                ReadingTimeLedger.shared.forget(book: book.id)
                // Discard any older shelf snapshot still in flight.
                reloadGeneration = UUID()
                shelf = LibraryShelfIndex(books: books.filter { $0.id != book.id })
                await updateHeroPosition(generation: reloadGeneration, service: service)
                EPUBUserFontPreference.set(nil, bookID: book.format == .txt ? "txt." + book.id : book.id)
                notice = nil
            } catch LibraryError.bookInUse {
                message = "这本书正在使用，请关闭后再删除。"
            } catch {
                message = "未能完成删除，请刷新书架后重试。"
                await reload()
            }
        }
    }

    func beginFileSelection() {
        guard canBeginFileSelection else { return }
        let id = UUID()
        notice = nil
        selectionReceivedAt = nil; importMeasurements = []; processingSummary = nil
        importDiagnostics.begin(id)
        fileSelection = FileSelectionSession(id: id,
            selected: { [weak self] id, urls in self?.documentPickerSelected(id, urls: urls) },
            cancelled: { [weak self] id in self?.documentPickerCancelled(id) })
    }

    func documentPickerDismissed(_ id: UUID) {
        guard let session = fileSelection, session.id == id, session.confirmDismissal() else { return }
        importDiagnostics.pickerClosed(for: id)
        handlePickerResult(session)
    }

    private func documentPickerSelected(_ id: UUID, urls: [URL]) {
        guard let session = fileSelection, session.id == id, session.receiveSelection(urls) else { return }
        selectionReceivedAt = ContinuousClock().now
        importDiagnostics.record(urls.isEmpty ? .delegateEmpty : .delegateSelected, for: id)
        importDiagnostics.selected(for: id, hasFile: !urls.isEmpty)
        session.requestDismissal()
        handlePickerResult(session)
    }

    private func documentPickerCancelled(_ id: UUID) {
        guard let session = fileSelection, session.id == id, session.receiveCancellation() else { return }
        importDiagnostics.delegateCancelled(for: id)
        session.requestDismissal()
        handlePickerResult(session)
    }

    private func handlePickerResult(_ session: FileSelectionSession) {
        guard fileSelection?.id == session.id, let result = session.takeReady() else { return }
        switch result {
        case .selected(let url): importFile(url, id: session.id)
        case .empty: showImportMessage("选择器返回了空结果，请重试。", id: session.id)
        case .cancelled: notice = .selectionCancelled
        case .missingSelectedURL:
            importDiagnostics.record(.pickerHandoffMissing, for: session.id)
            showImportMessage("已收到选择回调，但待处理文件缺失，请重试。", id: session.id)
        }
    }

    private func importFile(_ url: URL, id: UUID) {
        guard let service else {
            importDiagnostics.record(.rejectedUnavailable, for: id)
            showImportMessage("书架尚未就绪，暂未接受导入。", id: id)
            return
        }
        guard !importing else {
            importDiagnostics.record(.rejectedBusy, for: id)
            showImportMessage("已有导入正在处理，暂未接受这次请求。", id: id)
            return
        }
        ticket = id; importing = true
        importPresentation.begin(id)
        importDiagnostics.record(.accepted, for: id)
        importTask = Task {
            let observation = stageObservation(id: id)
            let timing = ProcessingTrace()
            defer { timing.end() }
            do {
                let result = try await service.prepareReadingImport(url: url, ticket: id, budget: ReaderStoragePolicy.budget(), measure: timing.observer,
                    observe: { _ = observation.continuation.yield($0) })
                observation.continuation.finish()
                await observation.task.value
                await collectTiming(timing, id: id)
                if stageSink?.id == id { stageSink = nil }
                guard ticket == id else { _ = await service.cancelImport(id); return }
                switch result {
                case .completed(let receipt): await finish(receipt, id: id)
                case .choose(let choice):
                    encodingChoice = choice
                    importDiagnostics.record(.encodingSheetRequested, for: id)
                }
            } catch {
                observation.continuation.finish()
                await observation.task.value
                await collectTiming(timing, id: id)
                if stageSink?.id == id { stageSink = nil }
                await failed(error, id: id)
            }
        }
    }

    func choose(_ encoding: TXTEncoding, for choice: EncodingChoice) {
        guard let service, ticket == choice.id, encodingChoice?.id == choice.id,
              !importPresentation.stopRequested else { return }
        encodingChoice = nil
        importTask = Task {
            let observation = stageObservation(id: choice.id)
            let timing = ProcessingTrace()
            defer { timing.end() }
            do {
                let receipt = try await service.confirmReadingImport(ticket: choice.id, encoding: encoding, budget: ReaderStoragePolicy.budget(), measure: timing.observer,
                    observe: { _ = observation.continuation.yield($0) })
                observation.continuation.finish()
                await observation.task.value
                await collectTiming(timing, id: choice.id)
                if stageSink?.id == choice.id { stageSink = nil }
                await finish(receipt, id: choice.id)
            } catch {
                observation.continuation.finish()
                await observation.task.value
                await collectTiming(timing, id: choice.id)
                if stageSink?.id == choice.id { stageSink = nil }
                await failed(error, id: choice.id)
            }
        }
    }

    func cancelImport() async {
        guard let id = ticket, let service else { return }
        guard importPresentation.requestStop(for: id) else { return }
        if let stageSink, stageSink.id == id { _ = stageSink.continuation.yield(.cancelRequested) }
        else { importDiagnostics.record(.cancelRequested, for: id) }
        importTask?.cancel()
        let result = await service.cancelImport(id)
        guard ticket == id else { return }
        switch result {
        case .alreadyCommitted(let receipt): await finish(receipt, id: id)
        case .cancelled:
            ticket = nil; importing = false; encodingChoice = nil
            importPresentation.finish(id)
            importDiagnostics.record(.cancelled, for: id)
            notice = .cancelledBeforeCommit
            await reload()
        }
    }

    private func finish(_ receipt: ImportReceipt, id: UUID) async {
        guard ticket == id else { return }
        let stopped = importPresentation.stopRequested
        let deferred = importMeasurements.contains { $0.phase == .derivedDeferred }
        importPresentation.finish(id)
        ticket = nil; importing = false; encodingChoice = nil
        notice = .committed(duplicate: receipt.duplicate, stopRequested: stopped, preparationDeferred: deferred)
        await reload()
        if fileSelection?.id == id, let current = books.first(where: {
            $0.id == receipt.book.id && $0.versionID == receipt.book.versionID && $0.addedAt == receipt.book.addedAt
        }) {
            lastStoryImport = StoryImportEvent(id: id, book: current)
        }
        if importDiagnostics.attempt == id, let start = selectionReceivedAt {
            let elapsed = start.duration(to: ContinuousClock().now).components
            let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
            processingSummary = String(format: "选中回调→入架 %.3fs（含等待）\n", seconds)
                + ProcessingMeasurement.summary(importMeasurements)
                + "\n系统选择/下载阶段未测；仅本地摘要。"
        }
    }

    var coverLoader: (@Sendable (String) async -> Data?)? {
        guard let store = service?.store else { return nil }
        return { bookID in
            try? await store.epubCover(bookID: bookID)
        }
    }

    func releaseProcessingCache() async {
        LibraryCoverMemoryCache.shared.clear()
        await service?.releaseProcessingCache()
        await EPUBCoverProcessor.shared.clear()
    }

    private func collectTiming(_ trace: ProcessingTrace, id: UUID) async {
        let values = await trace.finish()
        guard ticket == id else { return }
        importMeasurements.append(contentsOf: values)
        processingSummary = ProcessingMeasurement.summary(importMeasurements)
    }

    private func failed(_ error: Error, id: UUID) async {
        guard ticket == id else { return }
        // Ask the commit authority before reporting cancellation; a late cancel may lose to commit.
        if let service, case .alreadyCommitted(let receipt) = await service.cancelImport(id) {
            await finish(receipt, id: id); return
        }
        ticket = nil; importing = false; encodingChoice = nil
        importPresentation.finish(id)
        importDiagnostics.fail(error, for: id)
        showImportMessage("未能导入：\(Self.safeImportFailureSummary(error, failedAfter: importDiagnostics.failedAfter))", id: id)
        await reload()
    }

    /// A single consumer preserves service event order; drain it before publishing a result or sheet.
    private func stageObservation(id: UUID) -> (continuation: AsyncStream<ImportStage>.Continuation, task: Task<Void, Never>) {
        let pair = AsyncStream<ImportStage>.makeStream(bufferingPolicy: .bufferingOldest(32))
        stageSink = (id, pair.continuation)
        let task = Task { [weak self] in
            for await stage in pair.stream {
                guard let self, self.ticket == id else { continue }
                self.importDiagnostics.record(stage, for: id)
                self.importPresentation.receive(stage, for: id)
            }
        }
        return (pair.continuation, task)
    }

    private func showImportMessage(_ value: String, id: UUID) {
        guard importDiagnostics.attempt == id else { return }
        importDiagnostics.record(.alertRequested, for: id)
        notice = nil
        message = value
    }

    static func safeImportFailureSummary(_ error: Error, failedAfter: ImportStage? = nil) -> String {
        if let epubError = error as? EPUBError {
            let reason: String
            switch epubError {
            case .invalidArchive:
                reason = "EPUB 归档结构无效或已损坏（归档异常）"
            case .unsafePath:
                reason = "EPUB 包含不安全的资源路径，已拒绝导入（路径安全）"
            case .limitExceeded:
                reason = "EPUB 文件体积或条目数量超出安全限制（体积超限）"
            case .invalidPackage:
                reason = "EPUB 元数据、目录或章节列表不完整（结构异常）"
            case .unsupportedContent:
                reason = "暂不支持该 EPUB 内容（如 DRM 加密、固定版式、脚本或外部资源）"
            case .corruptResource:
                reason = "EPUB 正文、字体或插图资源校验未通过（资源损坏）"
            case .invalidPosition:
                reason = "EPUB 阅读位置坐标无效"
            case .staleSession:
                reason = "EPUB 阅读会话已过期"
            }
            if let stage = failedAfter,
               stage == .epubArchive || stage == .epubChapters || stage == .epubNavigation || stage == .epubReady {
                return "\(reason)（阶段：\(stage.label)）"
            }
            return reason
        }
        return ImportSafeFailure(error).summary
    }
}
