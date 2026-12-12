import Combine
import Foundation
import ReaderDomain
import TXTCore

@MainActor
final class ReaderViewModel: ObservableObject {
    @Published private(set) var title = "正在打开"
    @Published private(set) var chapterTotal = 0
    @Published private(set) var window: ReadingWindow?
    @Published private(set) var selectedBodyFontID: String?
    private var bodyFont: TXTBodyFont?
    private let fontStore: EPUBUserFontStore
    private let fontDefaults: UserDefaults
    private var fontTask: Task<Void, Never>?
    private var fontRemoval: AnyCancellable?
    private var fontBookKey: String { "txt." + bookID }
    @Published var preferences = ReaderPreferences()
    @Published private(set) var loading = true
    @Published private(set) var exitSaveFailed = false
    @Published var message: String?
    @Published private(set) var openingPerformanceSummary: String?
    let viewport = ReaderViewportHandle()
    let directory = ReaderDirectoryViewModel()
    let bookmarks = ReaderBookmarksViewModel()
    let autoRead: AutoReadSession
    let speech: ReaderSpeechSession
    private struct BookmarkPanelContext {
        let presentation: UUID? // nil is a toolbar navigation lease, not a directory lease.
        let life: UUID
        let generation: UUID
        let positionRevision: UInt64
        let owner: OpenedReader
        let controller: ObjectIdentifier?
        let binding: UUID?
        let window: UUID?
    }
    private var bookmarkContext: BookmarkPanelContext?
    private var preparedJump: (window: UUID, context: BookmarkPanelContext, search: Bool)?
    private typealias SearchEffect = SearchReturn<ReadingAnchor>.Effect
    @Published private var searchReturn = SearchReturn<ReadingAnchor>()
    var canReturnFromSearch: Bool { searchReturn.origin != nil && !closing && !suspended && !exitSaveFailed }
    private var returnRequest: UUID?
    private var searchRequest = UUID()
    private var searchHitIDs: Set<UUID> = []
    enum BookmarkJumpError: Error { case stateChanged }
    private let bookID: String
    private let service: LibraryService
    private var reader: OpenedReader?
    private var anchor: ReadingAnchor?
    private var userPosition = false
    private var sequence: Int64 = 0
    private var preferencesSequence: Int64 = 0
    private var width = 0.0
    private var generation = UUID()
    private var lifecycle = UUID()
    private var positionRevision: UInt64 = 0
    @Published private(set) var layoutNeedsRefresh = false
    @Published private(set) var closing = false
    @Published private(set) var suspended = false
    @Published private(set) var readinessRevision: UInt64 = 0
    private var automaticRecoveryUsed = false
    private var navigationGate = ReadingNavigationGate()
    private var openTask: Task<OpenedReader, Error>?
    private var layoutTask: Task<Void, Never>?
    private var saveTask: Task<Void, Never>?
    private var steppingAutoRead = false
    private var queuedAutoProgress: (ReadingAnchor, Int64)?
    // A playback lease follows the opened book, not the scene/layout lifecycle (lock changes both).
    private struct PendingSpeechFollow {
        let window: UUID
        let previousAnchor: ReadingAnchor?
        let lease: @MainActor () -> Bool
        let token: UUID
    }
    private var speechID: UUID?
    private var speechSession: ReaderSpeechSession?
    private var activeSpeechSession: ReaderSpeechSession { speechSession ?? speech }
    private var pendingSpeechAnchor: ReadingAnchor?
    private var speechFollowTask: Task<Void, Never>?
    private var speechFollowID = UUID()
    private var speechFollowLease: (@MainActor () -> Bool)?
    private var pendingSpeechFollow: PendingSpeechFollow?
    private var speechFollowDeferred = false
    private var speechFollowDeliveries: UInt64 = 0
    private var speechStateObservers = Set<AnyCancellable>()
    var speechNavigation: UUID? { pendingSpeechAnchor == nil ? nil : navigationGate.navigation }
    private var settingsTask: Task<Void, Never>?
    private var openingStarted: ContinuousClock.Instant?
    private var openingMeasurements: [ProcessingMeasurement] = []

    init(bookID: String, service: LibraryService, fontStore: EPUBUserFontStore = .shared,
         fontDefaults: UserDefaults = .standard,
         autoRead: AutoReadSession? = nil, speech: ReaderSpeechSession? = nil) {
        self.bookID = bookID; self.service = service
        self.fontStore = fontStore; self.fontDefaults = fontDefaults
        self.autoRead = autoRead ?? AutoReadSession()
        self.speech = speech ?? ReaderSpeechSession()
        observeSpeechSession(self.speech)
        viewport.onUserScrollBegan = { [weak self] in self?.beginManualNavigation() }
        fontRemoval = EPUBUserFontPreference.removed.sink { [weak self] id in
            guard let self, self.selectedBodyFontID == id else { return }
            self.applyFont(nil, id: nil)
        }
    }

    func noteViewportReadiness() {
        readinessRevision &+= 1
    }

    private nonisolated static func readBodyFont(_ id: String, from store: EPUBUserFontStore) async throws -> TXTBodyFont {
        let data = try await store.data(for: id)
        try Task.checkCancellation()
        guard let font = TXTBodyFont(data: data) else { throw EPUBError.corruptResource }
        return font
    }

    func selectBodyFont(_ record: EPUBUserFont?, isActive: @escaping @MainActor () -> Bool = { true }) {
        guard let owner = reader, isActive(), !closing, !suspended, !exitSaveFailed else { return }
        fontTask?.cancel()
        let id = record?.id
        guard id != selectedBodyFontID else { return }
        guard let id else {
            EPUBUserFontPreference.set(nil, bookID: fontBookKey, defaults: fontDefaults)
            applyFont(nil, id: nil); return
        }
        let life = lifecycle, selection = EPUBUserFontPreference.selectionValue(id, defaults: fontDefaults)
        fontTask = Task {
            do {
                let face = try await Self.readBodyFont(id, from: fontStore)
                guard !Task.isCancelled, isActive(), lifecycle == life, reader === owner, !closing, !suspended,
                      !exitSaveFailed, selection == EPUBUserFontPreference.selectionValue(id, defaults: fontDefaults) else { return }
                EPUBUserFontPreference.set(id, bookID: fontBookKey, defaults: fontDefaults)
                applyFont(face, id: id)
            } catch {
                if !Task.isCancelled, isActive(), lifecycle == life { message = "无法使用所选字体，已保留原排版。" }
            }
        }
    }

    private func applyFont(_ face: TXTBodyFont?, id: String?) {
        // After a reflow this returns the original semantic target, not the new line start.
        if navigationGate.navigation == nil, let visible = directoryAnchor() { anchor = visible }
        bodyFont = face; selectedBodyFontID = id
        requestWindow()
    }

    func load() async {
        guard reader == nil, openTask == nil, !closing, !suspended else { return }
        lifecycle = UUID(); let request = lifecycle
        loading = true; openingStarted = ContinuousClock().now
        openingMeasurements = []; openingPerformanceSummary = nil
        let timing = ProcessingTrace(); defer { timing.end() }
        do {
            let budget = try ReaderStoragePolicy.budget(), service = service, id = bookID
            let task = Task { try await service.openReader(id: id, budget: budget, measure: timing.observer) }
            openTask = task
            let opened = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
            guard lifecycle == request, !closing, !suspended, !Task.isCancelled else {
                try? await opened.close(); return
            }
            let measurements = await timing.finish()
            let savedFont = EPUBUserFontPreference.restored(bookID: fontBookKey, defaults: fontDefaults)
            var restoredFace: TXTBodyFont?
            if let savedFont { restoredFace = try? await Self.readBodyFont(savedFont, from: fontStore) }
            guard lifecycle == request, !closing, !suspended, !Task.isCancelled else {
                try? await opened.close(); return
            }
            bodyFont = nil; selectedBodyFontID = nil
            if let savedFont, EPUBUserFontPreference.restored(bookID: fontBookKey, defaults: fontDefaults) == savedFont {
                if let restoredFace { bodyFont = restoredFace; selectedBodyFontID = savedFont }
                else {
                    EPUBUserFontPreference.set(nil, bookID: fontBookKey, defaults: fontDefaults)
                    message = "所选字体不可用，已恢复默认字体。"
                }
            }
            openTask = nil; reader = opened; title = opened.book.title
            navigationGate.reset(); readinessRevision &+= 1
            preferences = opened.preferences
            automaticRecoveryUsed = automaticRecoveryUsed || opened.cacheDisposition == .rebuilt
            anchor = opened.reading.anchor ?? ReadingAnchor(bookID: bookID, versionID: opened.source.metadata.versionID,
                                                             rawByteOffset: opened.source.metadata.bomByteCount)
            userPosition = false; sequence = 0; preferencesSequence = 0
            chapterTotal = opened.source.metadata.chapterCount; directory.attach(opened)
            openingMeasurements = measurements
            if opened.reading.ignoredIncompatibleProgress {
                message = "旧位置与当前文字不匹配，已从开头显示；未覆盖旧记录。"
            }
            requestWindow()
        } catch {
            guard lifecycle == request else { return }
            openTask = nil; loading = false
            if !(error is CancellationError) { message = ReaderStoragePolicy.failureMessage(error) }
        }
    }

    func resized(_ fullWidth: Double) {
        let usable = fullWidth - 40
        guard usable >= 80, abs(usable - width) > 0.5 else { return }
        width = usable; requestWindow()
    }
    func retry() async {
        guard !closing, !exitSaveFailed else { return }
        if reader == nil { await load() } else { await restartReader() }
    }
    var autoReadingAvailable: Bool {
        reader != nil && window != nil && !loading && !closing && !suspended && !exitSaveFailed &&
            message == nil && navigationGate.navigation == nil && returnRequest == nil && bookmarkContext == nil
    }

    var speechAvailable: Bool {
        guard autoReadingAvailable, !layoutNeedsRefresh, viewport.interactionActive, !viewport.interacting,
              let id = window?.id, viewport.controller?.window?.id == id else { return false }
        return navigationGate.accepts(window: id)
    }

    func makeSpeechCursor() -> (cursor: TXTSpeechCursor, id: UUID)? {
        guard speechAvailable, let owner = reader, let origin = viewport.controller?.visibleNavigationAnchor(),
              speechAvailable, origin.bookID == owner.book.id, origin.versionID == owner.book.versionID else { return nil }
        cancelPendingSpeechFollow(revertWindow: false)
        let id = UUID()
        speechID = id
        return (TXTSpeechCursor(source: owner.source, origin: origin), id)
    }

    func restoreSpeech(_ heard: ReadingAnchor, lease: UUID) {
        guard speechID == lease, let owner = reader, heard.bookID == owner.book.id,
              heard.versionID == owner.book.versionID, !closing, !exitSaveFailed else { return }
        cancelPendingSpeechFollow(revertWindow: false)
        speechID = nil
        positionRevision &+= 1; searchReturn.cancelPending(); navigationGate.begin()
        pendingSpeechAnchor = heard; anchor = heard; readinessRevision &+= 1
        // If locked, resume() renders this target. Close/flush must not sample stale pixels.
        requestWindow()
    }

    func startSpeech() {
        startSpeech(speech)
    }

    func startSpeech(_ session: ReaderSpeechSession) {
        guard let (cursor, token) = makeSpeechCursor(), let owner = reader else { return }
        if speechSession !== session { observeSpeechSession(session) }
        speechSession = session
        session.start { [weak self, weak owner] in
            guard let self, let owner, speechID == token, reader === owner else { throw CancellationError() }
            let fragment = try await cursor.next()
            try Task.checkCancellation()
            guard speechID == token, reader === owner else { throw CancellationError() }
            guard let fragment else { return nil }
            let utf16 = try await owner.source.utf16Offset(for: RawByteOffset(fragment.anchor.rawByteOffset)).value
            try Task.checkCancellation()
            guard speechID == token, reader === owner else { throw CancellationError() }
            return ReaderSpeechChunk(text: fragment.text, follow: { [weak self] lease in
                self?.followSpeech(fragment.anchor, utf16: utf16, token: token, lease: lease)
            }, locate: { [weak self] in
                self?.restoreSpeech(fragment.anchor, lease: token)
            })
        }
    }

    func suspendSpeechFollowing() {
        activeSpeechSession.suspendFollowing()
        cancelPendingSpeechFollow(revertWindow: true)
    }

    func restoreSpeechFollowingIfReady() {
        guard canDeliverSpeechFollow() else { return }
        let session = activeSpeechSession
        let wasDeferred = speechFollowDeferred
        let before = speechFollowDeliveries
        speechFollowDeferred = false
        session.restoreWhenVisible()
        if wasDeferred && speechFollowDeliveries == before && canDeliverSpeechFollow() {
            session.retryFollowIfNeeded()
        }
    }

    private func observeSpeechSession(_ session: ReaderSpeechSession) {
        speechStateObservers.removeAll()
        session.$phase.dropFirst().sink { [weak self] nextPhase in
            self?.speechSessionStateChanged(phase: nextPhase, isFollowing: nil)
        }.store(in: &speechStateObservers)
        session.$isFollowing.dropFirst().sink { [weak self] nextFollowing in
            self?.speechSessionStateChanged(phase: nil, isFollowing: nextFollowing)
        }.store(in: &speechStateObservers)
    }

    private func speechSessionStateChanged(phase: ReaderSpeechSession.Phase?, isFollowing: Bool?) {
        if let lease = speechFollowLease, !lease() {
            speechFollowTask?.cancel(); speechFollowTask = nil
            speechFollowLease = nil; speechFollowID = UUID()
        }
        if let pending = pendingSpeechFollow, !pending.lease() {
            cancelPendingSpeechFollow(revertWindow: true)
        }
        if phase == .idle || isFollowing == false {
            speechFollowDeferred = false
        }
    }

    private func canDeliverSpeechFollow() -> Bool {
        guard !closing, !suspended, !exitSaveFailed, !loading, !layoutNeedsRefresh,
              navigationGate.navigation == nil, bookmarkContext == nil, returnRequest == nil,
              viewport.interactionActive, !viewport.interacting,
              let windowID = window?.id,
              let controller = viewport.controller,
              controller.viewIfLoaded?.window != nil,
              controller.window?.id == windowID,
              navigationGate.accepts(window: windowID) else { return false }
        return true
    }

    private func followSpeech(_ heard: ReadingAnchor, utf16: Int, token: UUID,
                              lease: @escaping @MainActor () -> Bool) {
        speechFollowDeliveries &+= 1
        guard lease(), speechID == token, let owner = reader,
              heard.bookID == owner.book.id, heard.versionID == owner.book.versionID,
              !closing, !exitSaveFailed else { return }
        guard canDeliverSpeechFollow(), let controller = viewport.controller, let displayed = controller.window else {
            if activeSpeechSession.phase == .playing && activeSpeechSession.isFollowing {
                speechFollowDeferred = true
            }
            return
        }
        speechFollowDeferred = false
        cancelPendingSpeechFollow(revertWindow: false)
        switch controller.revealSpeechTarget(heard, utf16: utf16) {
        case .alreadyVisible:
            return
        case .revealed:
            if let visible = controller.restorableAnchor() { anchor = visible }
            return
        case .unavailable:
            if activeSpeechSession.phase == .playing && activeSpeechSession.isFollowing {
                speechFollowDeferred = true
            }
            return
        case .outsideWindow:
            break
        }
        let currentWidth = width
        guard currentWidth >= 80 else {
            if activeSpeechSession.phase == .playing && activeSpeechSession.isFollowing {
                speechFollowDeferred = true
            }
            return
        }
        // Cross-window follow renders a bounded window around `heard` without consuming `speechID`.
        let followRequest = UUID()
        speechFollowID = followRequest
        speechFollowLease = lease
        let life = lifecycle, reqGen = generation, revision = positionRevision
        let settings = preferences, font = bodyFont, fontID = selectedBodyFontID
        let displayedID = displayed.id
        speechFollowTask = Task { [weak self, weak owner, weak controller] in
            do {
                guard let owner else { return }
                let rendered = try await owner.window(around: heard, width: currentWidth,
                                                      preferences: settings, bodyFont: font)
                try Task.checkCancellation()
                guard let self, let controller, speechFollowID == followRequest else { return }
                speechFollowTask = nil
                speechFollowLease = nil
                guard lease(), speechID == token, reader === owner,
                      lifecycle == life, generation == reqGen, positionRevision == revision,
                      width == currentWidth, preferences == settings, selectedBodyFontID == fontID,
                      canDeliverSpeechFollow(), viewport.controller === controller,
                      controller.window?.id == displayedID else {
                    if lease(), activeSpeechSession.phase == .playing, activeSpeechSession.isFollowing {
                        speechFollowDeferred = true
                    }
                    return
                }
                pendingSpeechFollow = PendingSpeechFollow(window: rendered.id, previousAnchor: anchor,
                                                          lease: lease, token: token)
                anchor = rendered.anchor
                viewport.onNextRestoreIsNavigation = false
                window = rendered
                loading = false
            } catch is CancellationError {
                guard let self, speechFollowID == followRequest else { return }
                speechFollowTask = nil
                speechFollowLease = nil
            } catch {
                guard let self, speechFollowID == followRequest else { return }
                speechFollowTask = nil
                speechFollowLease = nil
            }
        }
    }

    private func cancelPendingSpeechFollow(revertWindow: Bool) {
        speechFollowTask?.cancel(); speechFollowTask = nil
        speechFollowLease = nil
        speechFollowID = UUID()
        speechFollowDeferred = false
        guard let pending = pendingSpeechFollow else { return }
        pendingSpeechFollow = nil
        guard revertWindow, window?.id == pending.window,
              let displayed = viewport.controller?.window, displayed.id != pending.window else { return }
        anchor = viewport.anchor() ?? pending.previousAnchor ?? displayed.anchor
        window = displayed
        readinessRevision &+= 1
    }

    private func detachSpeechFollow() {
        activeSpeechSession.detachFollow()
        cancelPendingSpeechFollow(revertWindow: true)
    }

    func startAutoReading() {
        guard autoReadingAvailable, !speech.isActive, viewport.interactionActive,
              let controller = viewport.controller else { return }
        controller.beginAutoReading()
        autoRead.start(mode: .scroll) { [weak self, weak controller] distance in
            guard let self, let controller else { return .stop }
            return self.advanceAutoReading(by: distance, in: controller)
        }
    }

    private func stopSpeech(restore: Bool) {
        cancelPendingSpeechFollow(revertWindow: false)
        activeSpeechSession.stop(restorePosition: restore)
        speechID = nil; speechSession = nil
        observeSpeechSession(speech)
    }

    /// Explicit input detaches speech follow without stopping playback and revokes unapplied speech layouts.
    func beginManualNavigation() {
        detachSpeechFollow()
        guard pendingSpeechAnchor != nil, let displayed = viewport.controller?.window else { return }
        pendingSpeechAnchor = nil; layoutTask?.cancel(); generation = UUID()
        navigationGate.reset(); navigationGate.applied(window: displayed.id)
        viewport.onNextRestoreIsNavigation = false; layoutNeedsRefresh = false
        anchor = viewport.anchor(); window = displayed; readinessRevision &+= 1
    }

    func advanceAutoReading(by distance: CGFloat, in controller: ReaderViewController) -> AutoReadStep {
        guard autoReadingAvailable, viewport.controller === controller, viewport.interactionActive,
              let id = window?.id else { return .stop }
        // A running step must not change positionRevision underneath a pending reflow.
        guard !layoutNeedsRefresh, controller.window?.id == id, navigationGate.accepts(window: id) else { return .waiting }
        steppingAutoRead = true
        defer { steppingAutoRead = false }
        return controller.advanceAutoReading(by: distance)
    }

    func visibleChanged(_ value: ReadingAnchor, windowID: UUID) {
        guard !closing, !suspended, !exitSaveFailed, let reader,
              navigationGate.accepts(window: windowID),
              value.bookID == reader.reading.session.bookID, value.versionID == reader.reading.session.versionID else { return }
        // Duplicate UIKit callbacks must not revoke an otherwise unchanged capture.
        if anchor != value {
            bookmarks.invalidatePosition(); preparedJump = nil
            positionRevision &+= 1
        }
        anchor = value; userPosition = true; sequence += 1
        let serial = sequence, request = lifecycle
        // Sampled playback anchors share one pending checkpoint. A pause between
        // samples delivers its final exact anchor through the normal save path.
        let auto = steppingAutoRead, alreadyQueued = queuedAutoProgress != nil
        queuedAutoProgress = auto ? (value, serial) : nil
        if auto && alreadyQueued { return }
        saveTask?.cancel()
        saveTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(auto ? 3000 : 700)); try Task.checkCancellation()
                let progress = queuedAutoProgress ?? (value, serial)
                queuedAutoProgress = nil
                _ = try await reader.saveProgress(progress.0, sequence: progress.1)
            } catch is CancellationError { }
            catch { if lifecycle == request, !closing { message = "位置暂未保存，原记录已保留。" } }
        }
    }
    func extendWindow(_ visible: ReadingAnchor, windowID: UUID) {
        guard !closing, !suspended, !exitSaveFailed, navigationGate.accepts(window: windowID) else { return }
        anchor = visible; requestWindow()
    }
    func scrollingEnded(_ visible: ReadingAnchor, windowID: UUID) -> Bool {
        if navigationGate.navigation != nil, navigationGate.isDisplayed(window: windowID),
           !closing, !suspended, !exitSaveFailed {
            if layoutNeedsRefresh, !viewport.interacting { requestWindow() }
            return true // Reschedule the jump, never adopt the old scroll position.
        }
        guard !closing, !suspended, layoutNeedsRefresh, !exitSaveFailed, navigationGate.accepts(window: windowID) else { return false }
        anchor = visible; requestWindow(); return true
    }
    func go(to chapter: TXTChapter) {
        guard let reader, !closing, !suspended, !exitSaveFailed,
              chapter.documentVersion == reader.reading.session.versionID else { return }
        beginManualNavigation()
        positionRevision &+= 1
        searchReturn.cancelPending()
        navigationGate.begin(); readinessRevision &+= 1
        anchor = ReadingAnchor(bookID: bookID, versionID: chapter.documentVersion, rawByteOffset: chapter.rawByteRange.location.value)
        requestWindow()
    }
    func directoryAnchor() -> ReadingAnchor? {
        guard let reader, !closing, !suspended, !exitSaveFailed,
              let id = viewport.controller?.window?.id, navigationGate.isDisplayed(window: id),
              let value = viewport.anchor(), value.bookID == reader.reading.session.bookID,
              value.versionID == reader.reading.session.versionID else { return nil }
        return value
    }
    func settingsChanged() {
        guard let reader, !closing, !suspended, !exitSaveFailed else { return }
        requestWindow(); settingsTask?.cancel(); preferencesSequence += 1
        let value = preferences.validated, serial = preferencesSequence, request = lifecycle
        settingsTask = Task {
            do {
                try await Task.sleep(for: .milliseconds(350)); try Task.checkCancellation()
                _ = try await reader.savePreferences(value, sequence: serial)
            } catch is CancellationError { }
            catch { if lifecycle == request, !closing { message = "阅读设置暂未保存。" } }
        }
    }
    func flush() async {
        guard !closing, let reader else { return }
        let request = lifecycle
        let reliable = pendingSpeechAnchor ?? (userPosition ? viewport.anchor() : nil)
        if let reliable, navigationGate.navigation == nil { anchor = reliable }
        saveTask?.cancel(); settingsTask?.cancel()
        queuedAutoProgress = nil
        sequence += 1; preferencesSequence += 1
        let serial = sequence, settingsSerial = preferencesSequence, settings = preferences.validated
        do {
            if let reliable { _ = try await reader.saveProgress(reliable, sequence: serial) }
            guard lifecycle == request, !closing else { return }
            _ = try await reader.savePreferences(settings, sequence: settingsSerial)
        } catch { if lifecycle == request, !closing { message = "保存未完成，已保存记录仍保留。" } }
    }
    func suspend() async {
        guard !closing else { return }
        autoRead.stop()
        suspendSpeechFollowing()
        suspended = true; lifecycle = UUID(); generation = UUID()
        searchReturn.cancelPending()
        endBookmarkPanel()
        let request = lifecycle, owner = reader
        openTask?.cancel(); openTask = nil
        layoutTask?.cancel(); directory.cancel()
        await flush()
        guard lifecycle == request, suspended, !closing else { return }
        await owner?.releasePageCache()
    }
    func resume() async {
        guard !closing else { return }
        suspended = false
        if reader == nil { await load() } else { requestWindow() }
    }
    func releaseReaderMemory() async {
        let request = lifecycle, owner = reader
        await service.releaseProcessingCache()
        guard lifecycle == request else { return }
        await owner?.releasePageCache()
    }
    func close() async -> Bool {
        guard !closing else { return false }
        autoRead.stop()
        stopSpeech(restore: true)
        closing = true; lifecycle = UUID(); generation = UUID()
        searchReturn = .init()
        endBookmarkPanel()
        openTask?.cancel(); openTask = nil; layoutTask?.cancel(); directory.dismiss()
        saveTask?.cancel(); settingsTask?.cancel()
        queuedAutoProgress = nil
        let reliable = pendingSpeechAnchor ?? (userPosition ? viewport.anchor() : nil)
        if let reliable { anchor = reliable }
        sequence += 1; preferencesSequence += 1
        let old = reader
        do {
            if let old { try await old.close(anchor: reliable, sequence: sequence,
                                              preferences: preferences.validated, preferencesSequence: preferencesSequence) }
            reader = nil; window = nil; chapterTotal = 0; directory.detach()
            return true
        } catch {
            closing = false; exitSaveFailed = true
            message = "最后保存失败。可重试，或保留已保存的位置返回书架。"
            return false
        }
    }
    func leaveKeepingSavedPosition() async {
        autoRead.stop()
        stopSpeech(restore: false)
        closing = true; lifecycle = UUID(); generation = UUID()
        searchReturn = .init()
        endBookmarkPanel()
        openTask?.cancel(); openTask = nil; layoutTask?.cancel(); directory.dismiss()
        saveTask?.cancel(); settingsTask?.cancel()
        queuedAutoProgress = nil
        if let reader { try? await reader.close(sequence: sequence + 1) }
        reader = nil; window = nil; chapterTotal = 0; directory.detach()
    }
    private func restartReader() async {
        guard !closing, !suspended, !exitSaveFailed else { return }
        autoRead.stop()
        stopSpeech(restore: false)
        lifecycle = UUID(); generation = UUID()
        searchReturn = .init()
        endBookmarkPanel()
        let request = lifecycle, old = reader
        openTask?.cancel(); openTask = nil; directory.dismiss()
        layoutTask = nil; saveTask?.cancel(); settingsTask?.cancel()
        queuedAutoProgress = nil
        let reliable = pendingSpeechAnchor ?? (userPosition ? viewport.anchor() : nil)
        sequence += 1; preferencesSequence += 1; loading = true
        do {
            if let old { try await old.close(anchor: reliable, sequence: sequence,
                                              preferences: preferences.validated, preferencesSequence: preferencesSequence) }
            guard lifecycle == request, !closing, !suspended else { return }
            reader = nil; window = nil; chapterTotal = 0; directory.detach(); userPosition = false
            pendingSpeechAnchor = nil
            await load()
        } catch {
            guard lifecycle == request else { return }
            loading = false; exitSaveFailed = true; message = "恢复前保存失败，未建立新会话或覆盖原位置。"
        }
    }
    private func readFailed(_ error: Error, owner: OpenedReader) async {
        guard reader === owner, !closing, !suspended, !exitSaveFailed else { return }
        if let failure = error as? DerivedStorageError,
           [.corruptArtifact, .missingArtifact, .closed].contains(failure), !automaticRecoveryUsed {
            automaticRecoveryUsed = true
            await restartReader()
        } else { message = ReaderStoragePolicy.failureMessage(error); loading = false }
    }
    private func requestWindow() {
        // Reflow between playback samples must start at the current pixels. Never
        // substitute a displayed anchor for an explicit navigation destination.
        if navigationGate.navigation == nil { viewport.controller?.flushAutoReadAnchor() }
        let shouldRetrySpeechFollow = navigationGate.navigation == nil &&
            activeSpeechSession.phase == .playing && activeSpeechSession.isFollowing
        cancelPendingSpeechFollow(revertWindow: false)
        if shouldRetrySpeechFollow { speechFollowDeferred = true }
        guard let reader, let anchor, !closing, !suspended, !exitSaveFailed, width >= 80 else { return }
        bookmarks.invalidatePosition(); preparedJump = nil
        layoutTask?.cancel(); generation = UUID(); layoutNeedsRefresh = true
        let request = generation, life = lifecycle, settings = preferences, currentWidth = width, revision = positionRevision
        let navigation = navigationGate.navigation
        let timing = openingStarted == nil ? nil : ProcessingTrace()
        layoutTask = Task {
            defer { timing?.end() }
            do {
                let rendered = try await reader.window(around: anchor, width: currentWidth, preferences: settings,
                                                       bodyFont: bodyFont, measure: timing?.observer)
                let measurements = await timing?.finish() ?? []
                try Task.checkCancellation()
                guard request == generation, life == lifecycle, !closing, !suspended, self.reader === reader else { return }
                guard revision == positionRevision, !viewport.interacting else {
                    if !viewport.interacting { requestWindow() }; return
                }
                layoutNeedsRefresh = false; openingMeasurements.append(contentsOf: measurements)
                let isNavigation = navigation != nil && navigationGate.navigation == navigation
                if isNavigation, let navigation { navigationGate.expect(window: rendered.id, navigation: navigation) }
                // The gate still owns a speech jump, but UIKit must preserve its exact semantic
                // anchor, not adopt the clamped top line (especially on the last screen).
                viewport.onNextRestoreIsNavigation = isNavigation && pendingSpeechAnchor == nil
                window = rendered; loading = false
            } catch is CancellationError { }
            catch {
                guard request == generation, life == lifecycle, !closing else { return }
                layoutNeedsRefresh = false; await readFailed(error, owner: reader)
            }
        }
    }
    /// UIKit application completion is not a displayed-pixels/first-paint timestamp.
    func windowApplied(_ id: UUID) {
        guard !closing, !suspended, window?.id == id else { return }
        guard viewport.controller?.window?.id == id else {
            // A callback from the old controller can arrive before its replacement has a window.
            // Revoke only the displaced panel. The same owner's reflow still awaits UIKit.
            if let context = bookmarkContext, let presentation = context.presentation,
               !bookmarkViewportIsCurrent(context) {
                endBookmarkPanel(presentation, notify: false, resumeSpeechFollow: false)
            }
            return
        }
        if pendingSpeechFollow?.window == id { pendingSpeechFollow = nil }
        if let context = bookmarkContext, !bookmarkOwnerIsCurrent(context) {
            endBookmarkPanel(context.presentation, notify: false)
        }
        let navigation = navigationGate.navigation
        let navigationApplied = navigationGate.applied(window: id)
        if navigationApplied { pendingSpeechAnchor = nil }
        if let visible = directoryAnchor() {
            if navigationApplied, let navigation, searchReturn.pendingNavigation == navigation {
                guard viewport.interactionActive, viewport.controller?.navigationTargetVisible == true else {
                    searchReturn.cancelPending(); return
                }
                searchReturn.confirm(navigation: navigation)
            }
            if navigationApplied { visibleChanged(visible, windowID: id) }
            directory.displayed(visible)
        }
        let request = lifecycle
        let summary: String?
        if navigationGate.navigation == nil, let started = openingStarted {
            openingStarted = nil
            let elapsed = started.duration(to: ContinuousClock().now).components
            let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
            summary = String(format: "打开请求→窗口已应用 %.3fs\n", seconds)
                + ProcessingMeasurement.summary(openingMeasurements) + "\n进程重启/正文首绘未测；仅本地摘要。"
        } else {
            summary = nil
        }
        Task { @MainActor [weak self] in
            guard let self, self.lifecycle == request, !self.closing else { return }
            if let summary { self.openingPerformanceSummary = summary }
            self.readinessRevision &+= 1
            if self.window?.id == id { self.restoreSpeechFollowingIfReady() }
        }
    }
}

extension ReaderViewModel {
    /// Called synchronously from the directory-button action, before the sheet appears.
    func beginBookmarkPanel(_ presentation: UUID) {
        endBookmarkPanel(resumeSpeechFollow: false)
        guard let owner = reader, !closing, !suspended, !exitSaveFailed else { return }
        // Sampling may finish pending UIKit layout and synchronously publish an anchor callback.
        // Build the lease afterwards, then validate it against the now-current window.
        let visible = viewport.controller?.bookmarkAnchor()
        let context = navigationContext(owner: owner, presentation: presentation)
        bookmarkContext = context; readinessRevision &+= 1
        let captured = bookmarkPositionIsCurrent(context) ? visible : nil
        bookmarks.present(reader: owner, anchor: captured, presentation: presentation,
            current: { [weak self] in self?.bookmarkOwnerIsCurrent(context) ?? false },
            positionValid: { [weak self] in self?.bookmarkPositionIsCurrent(context) ?? false })
    }
    /// Refresh only on explicit tab selection; never revive a replaced owner or an in-flight operation.
    func refreshBookmarkCapture(_ presentation: UUID) {
        guard let context = bookmarkContext, context.presentation == presentation,
              bookmarkOwnerIsCurrent(context), !bookmarks.isBusy else { return }
        beginBookmarkPanel(presentation)
    }
    func endBookmarkPanel(_ presentation: UUID? = nil, notify: Bool = true, resumeSpeechFollow: Bool = true) {
        if let presentation, bookmarkContext?.presentation != presentation { return }
        bookmarks.dismiss(presentation: presentation)
        searchRequest = UUID(); searchHitIDs = []
        bookmarkContext = nil; preparedJump = nil; returnRequest = nil
        if notify { readinessRevision &+= 1 }
        if resumeSpeechFollow && speechFollowDeferred { restoreSpeechFollowingIfReady() }
    }
    func prepareBookmarkWindow(id: String, presentation: UUID,
                               request: BookmarkRequest) async throws -> ReadingWindow {
        guard let panel = bookmarkContext, panel.presentation == presentation,
              bookmarkOwnerIsCurrent(panel) else { throw LibraryError.invalidAnchor }
        // The add-position snapshot is not a navigation lease. Capture a fresh lease at click time.
        beginManualNavigation()
        let context = navigationContext(owner: panel.owner, presentation: presentation)
        preparedJump = nil
        guard bookmarkPositionIsCurrent(context) else { throw BookmarkJumpError.stateChanged }
        let target = try await context.owner.bookmarkAnchor(id: id, request: request)
        try request.check()
        guard bookmarkPositionIsCurrent(context) else { throw BookmarkJumpError.stateChanged }
        let rendered = try await context.owner.window(around: target, width: width, preferences: preferences, bodyFont: bodyFont)
        try request.check()
        guard bookmarkPositionIsCurrent(context) else { throw BookmarkJumpError.stateChanged }
        preparedJump = (rendered.id, context, false)
        return rendered
    }
    /// No progress write until the existing windowApplied -> visibleChanged navigation path.
    func applyBookmarkWindow(_ rendered: ReadingWindow, presentation: UUID) -> Bool {
        guard let jump = preparedJump, jump.window == rendered.id,
              jump.context.presentation == presentation, bookmarkPositionIsCurrent(jump.context),
              rendered.anchor.bookID == jump.context.owner.book.id,
              rendered.anchor.versionID == jump.context.owner.book.versionID else { return false }
        var effect: SearchEffect?
        if jump.search, searchReturn.origin == nil {
            // Sample at admission, not when the sheet opened or the query began. Layout can
            // deliver synchronous callbacks, so validate the lease again after sampling.
            let metadata = jump.context.owner.source.metadata
            guard let visible = viewport.controller?.visibleNavigationAnchor(),
                  visible.bookID == rendered.anchor.bookID, visible.versionID == rendered.anchor.versionID,
                  visible.rawByteOffset >= metadata.bomByteCount, visible.rawByteOffset < metadata.byteCount,
                  bookmarkPositionIsCurrent(jump.context) else { return false }
            effect = .remember(visible)
        }
        detachSpeechFollow()
        preparedJump = nil
        applyNavigationWindow(rendered, effect: effect)
        return true
    }
    private func applyNavigationWindow(_ rendered: ReadingWindow, effect: SearchEffect?) {
        cancelPendingSpeechFollow(revertWindow: false)
        layoutTask?.cancel(); generation = UUID(); positionRevision &+= 1
        navigationGate.begin(); readinessRevision &+= 1
        guard let navigation = navigationGate.navigation else { return }
        searchReturn.stage(effect, navigation: navigation)
        navigationGate.expect(window: rendered.id, navigation: navigation)
        anchor = rendered.anchor; layoutNeedsRefresh = false
        viewport.onNextRestoreIsNavigation = true; window = rendered; loading = false
    }
    private func navigationContext(owner: OpenedReader, presentation: UUID?) -> BookmarkPanelContext {
        BookmarkPanelContext(presentation: presentation, life: lifecycle, generation: generation,
            positionRevision: positionRevision, owner: owner, controller: viewport.controller.map(ObjectIdentifier.init),
            binding: viewport.controller?.sceneBindingID, window: window?.id)
    }
    private func bookmarkOwnerIsCurrent(_ context: BookmarkPanelContext) -> Bool {
        bookmarkContext?.presentation == context.presentation && lifecycle == context.life &&
            reader === context.owner && !closing && !suspended && !exitSaveFailed &&
            viewport.interactionActive && bookmarkViewportIsCurrent(context)
    }
    private func bookmarkViewportIsCurrent(_ context: BookmarkPanelContext) -> Bool {
        viewport.controller.map(ObjectIdentifier.init) == context.controller &&
            viewport.controller?.sceneBindingID == context.binding
    }
    private func bookmarkPositionIsCurrent(_ context: BookmarkPanelContext) -> Bool {
        guard bookmarkOwnerIsCurrent(context), !loading, !layoutNeedsRefresh,
              navigationGate.navigation == nil, !viewport.interacting,
              generation == context.generation, positionRevision == context.positionRevision,
              let id = context.window, window?.id == id,
              viewport.controller?.window?.id == id, navigationGate.isDisplayed(window: id) else { return false }
        return true
    }
}

extension ReaderViewModel {
    func searchBook(_ query: String) async throws -> BookSearchResults {
        try Task.checkCancellation()
        guard let panel = bookmarkContext, bookmarkOwnerIsCurrent(panel) else { throw BookmarkJumpError.stateChanged }
        let request = UUID(); searchRequest = request; searchHitIDs = []
        preparedJump = nil
        let results = try await panel.owner.searchBook(query)
        try Task.checkCancellation()
        guard searchRequest == request, bookmarkOwnerIsCurrent(panel) else { throw BookmarkJumpError.stateChanged }
        searchHitIDs = Set(results.hits.map(\.id))
        return results
    }

    func prepareSearchWindow(_ hit: BookSearchHit) async throws -> ReadingWindow {
        try Task.checkCancellation()
        guard let panel = bookmarkContext, bookmarkOwnerIsCurrent(panel),
              searchHitIDs.contains(hit.id) else { throw BookmarkJumpError.stateChanged }
        beginManualNavigation()
        let request = UUID(); searchRequest = request // A later selection revokes this preparation.
        let context = navigationContext(owner: panel.owner, presentation: panel.presentation)
        preparedJump = nil
        guard bookmarkPositionIsCurrent(context) else { throw BookmarkJumpError.stateChanged }
        let rendered = try await panel.owner.prepareSearchWindow(hit, width: width, preferences: preferences, bodyFont: bodyFont)
        try Task.checkCancellation()
        guard searchRequest == request, bookmarkPositionIsCurrent(context) else { throw BookmarkJumpError.stateChanged }
        preparedJump = (rendered.id, context, true)
        return rendered
    }

    func returnFromSearch() async {
        guard !Task.isCancelled, canReturnFromSearch, returnRequest == nil, let origin = searchReturn.origin,
              let reader, bookmarkContext == nil else { return }
        beginManualNavigation()
        let context = navigationContext(owner: reader, presentation: nil)
        let intent = viewport.controller?.toolIntent?()
        guard bookmarkPositionIsCurrent(context) else { return }
        let request = UUID(); returnRequest = request; readinessRevision &+= 1
        defer { if returnRequest == request { returnRequest = nil; readinessRevision &+= 1 } }
        @MainActor func isCurrent() -> Bool {
            !Task.isCancelled && returnRequest == request && searchReturn.origin == origin &&
                bookmarkPositionIsCurrent(context) && viewport.controller?.toolIntent?() == intent
        }
        do {
            let rendered = try await reader.prepareSearchReturnWindow(around: origin, width: width, preferences: preferences, bodyFont: bodyFont)
            guard isCurrent() else { return }
            applyNavigationWindow(rendered, effect: .returned)
        } catch is CancellationError { }
        catch { if isCurrent() { message = "未能返回搜索前的位置，可重试。" } }
    }
}
