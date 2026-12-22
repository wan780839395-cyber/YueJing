import Combine
import Foundation
import ReaderDomain
import SwiftUI
import UIKit

private struct StoryIllustrationSourceKey: EnvironmentKey {
    static let defaultValue: StoryIllustrationSource? = nil
}

private struct StoryIllustrationOrdinalKey: EnvironmentKey {
    static let defaultValue = 0
}

private struct StoryIllustrationCountsKey: EnvironmentKey {
    static let defaultValue: [String: Int] = [:]
}

private struct StoryIllustrationSegmentKey: EnvironmentKey {
    static let defaultValue = 0
}

extension EnvironmentValues {
    var storyIllustrationSource: StoryIllustrationSource? {
        get { self[StoryIllustrationSourceKey.self] }
        set { self[StoryIllustrationSourceKey.self] = newValue }
    }
    var storyIllustrationOrdinal: Int {
        get { self[StoryIllustrationOrdinalKey.self] }
        set { self[StoryIllustrationOrdinalKey.self] = newValue }
    }
    var storyIllustrationCounts: [String: Int] {
        get { self[StoryIllustrationCountsKey.self] }
        set { self[StoryIllustrationCountsKey.self] = newValue }
    }
    var storyIllustrationSegment: Int {
        get { self[StoryIllustrationSegmentKey.self] }
        set { self[StoryIllustrationSegmentKey.self] = newValue }
    }
}

/// Missing links are local bookkeeping. An unreadable recovery index has no
/// trustworthy turn numbers, so only in that case is the whole branch paused.
enum StoryGalleryLinkIssue: Equatable, Sendable {
    case turns(Set<Int>)
    case unreadable

    func includes(_ number: Int?) -> Bool {
        guard let number, case .turns(let values) = self else { return true }
        return values.contains(number)
    }

    func adding(_ number: Int) -> Self {
        guard case .turns(var values) = self else { return self }
        values.insert(number)
        return .turns(values)
    }

    var explanation: String {
        switch self {
        case .turns(let values):
            let affected: String
            if values.count == 1, let turn = values.first { affected = "第 \(turn) 幕" }
            else { affected = "共 \(values.count) 幕" }
            return "正文已保存，\(affected)的旧图待关联。修复只读取本地画廊，不会重新生图。"
        case .unreadable:
            return "暂时读不到旧图关联记录。本局已暂停自动绘图，正文和原图仍保留。"
        }
    }
}

@MainActor
struct StoryGalleryLinkNotice: View {
    let sessionID: UUID
    let issue: StoryGalleryLinkIssue
    let appearance: LibraryAppearance
    @State private var retrying = false
    @State private var failed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(issue.explanation)
                .font(.footnote).foregroundStyle(appearance.foreground)
                .fixedSize(horizontal: false, vertical: true)
            if failed {
                Text("还没能恢复。可以稍后再试，或先继续阅读。")
                    .font(.footnote).foregroundStyle(appearance.secondary)
            }
            Button {
                retrying = true
                failed = false
                Task {
                    let store = StoryGeneratedImageGalleryStore.shared
                    await store.prepareGallery(sessionID: sessionID)
                    failed = store.linkIssues[sessionID] != nil || store.errors[sessionID] != nil
                    retrying = false
                }
            } label: {
                Label(retrying ? "正在恢复…" : "恢复旧图关联", systemImage: "arrow.triangle.2.circlepath")
                    .font(.subheadline.weight(.semibold))
                    .frame(minHeight: 44)
            }
            .buttonStyle(.plain)
            .foregroundStyle(appearance.accent)
            .disabled(retrying)
            .accessibilityIdentifier("story.gallery.retryLinks")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 4)
        .background(appearance.accentSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

/// Serialize index mutations and number the responses so an older read cannot
/// replace a newer choice when two MainActor tasks resume in a different order.
private actor StoryImageGalleryIO {
    struct Snapshot: Sendable {
        let generation: Int
        let records: [StoryImageGalleryRecord]
        let urls: [UUID: URL]
        let keys: [UUID: String]
        let index: StoryImageGalleryIndex
    }
    private var generation = 0
    private var displayedAnswers: (sessionID: UUID, sources: [Int: StoryIllustrationSource])?

    private func snapshot(_ records: [StoryImageGalleryRecord]) -> Snapshot {
        generation += 1
        let visible: [StoryImageGalleryRecord]
        if let displayedAnswers, records.first?.sessionID == displayedAnswers.sessionID {
            visible = records.map { $0.presented(using: displayedAnswers.sources) }
        } else { visible = records }
        var urls: [UUID: URL] = [:]
        var keys: [UUID: String] = [:]
        for row in visible {
            urls[row.id] = try? StoryImageGalleryArchive.imageURL(for: row)
            keys[row.id] = row.displayScene?.key
        }
        return Snapshot(generation: generation, records: visible, urls: urls, keys: keys,
                        index: StoryImageGalleryIndex(records, sessionID: records.first?.sessionID))
    }

    func configuration() throws -> StoryImageModelConfiguration {
        guard let model = try StoryImageModelVault.load() else { throw StoryCinemaIssue.missingModel }
        return model
    }

    func isDeleted(_ sessionID: UUID) -> Bool {
        StoryImageGalleryArchive.isDeleted(sessionID: sessionID)
    }

    func restoreLinks(_ id: UUID) -> StoryGalleryLinkIssue? {
        do {
            _ = try StoryImageGalleryArchive.retryReconciliation(sessionID: id)
            return nil
        } catch StoryImageGalleryArchive.Failure.deletedSession {
            return nil
        } catch {
            return outstandingLinks(id) ?? .unreadable
        }
    }

    func outstandingLinks(_ id: UUID) -> StoryGalleryLinkIssue? {
        do {
            let turns = try StoryImageGalleryArchive.pendingReconciliationSequences(sessionID: id)
            return turns.isEmpty ? nil : .turns(turns)
        } catch { return .unreadable }
    }

    func load(_ sessionID: UUID) throws -> Snapshot {
        try snapshot(StoryImageGalleryArchive.records(sessionID: sessionID))
    }

    func prepareGallery(_ id: UUID, library: LibraryStore?) async throws -> Snapshot {
        let rows = try StoryImageGalleryArchive.records(sessionID: id)
        let relevant = Set(rows.compactMap(\.continuedSequence))
        guard !relevant.isEmpty, let library else {
            displayedAnswers = nil
            return snapshot(rows)
        }
        let before = generation
        let answers = try await library.currentIllustrationSources(sessionID: id, sequences: relevant)
        try Task.checkCancellation()
        displayedAnswers = (id, answers)
        if before == generation { return snapshot(rows) }
        return try load(id)
    }

    func continuation(_ prefix: StoryTurn, to saved: StoryTurn) -> StoryAutomaticIllustrations.Continuation? {
        .init(prefix: prefix, saved: saved)
    }

    func append(_ data: Data, sessionID: UUID?, scene: StoryIllustrationScene, prompt: String,
                basePrompt: String, styleID: String, previousID: UUID?, take: StoryCinemaTake?,
                ticket: StoryImageGalleryArchive.RenderTicket?) throws -> Snapshot {
        try Task.checkCancellation()
        guard UIImage(data: data) != nil else { throw StoryGenerationError.incomplete }
        let records = try StoryImageGalleryArchive.append(sessionID: sessionID, scene: scene, prompt: prompt,
                                                          basePrompt: basePrompt, styleID: styleID,
                                                          image: data, previousID: previousID, take: take, ticket: ticket)
        return snapshot(records)
    }

    func chooseStyleReference(_ id: UUID?, sessionID: UUID, scene: StoryIllustrationScene?) throws -> Snapshot {
        try snapshot(StoryImageGalleryArchive.chooseStyleReference(id, sessionID: sessionID, for: scene))
    }

    func select(_ id: UUID, sessionID: UUID?, scene: StoryIllustrationScene?) throws -> Snapshot {
        try snapshot(StoryImageGalleryArchive.select(id, sessionID: sessionID, for: scene))
    }
}

@MainActor
final class StoryGeneratedImageGalleryStore: ObservableObject {
    struct Item: Identifiable {
        let record: StoryImageGalleryRecord
        let url: URL?
        let sceneKey: String?
        var preview: UIImage?
        var id: UUID { record.id }
        var sessionID: UUID? { record.sessionID }
        var prompt: String { record.prompt }
        var scene: StoryIllustrationScene? { record.displayScene }
        var updatedAt: Date { record.updatedAt }

        @MainActor func image() async -> UIImage? {
            if let preview { return preview }
            guard let url else { return nil }
            return await StoryLocalImageCache.shared.loadFullImage(path: url.path)
        }

        @MainActor func cachedThumbnail(maxPixelSize: Int) -> UIImage? {
            if let preview { return preview }
            guard let url else { return nil }
            return StoryLocalImageCache.shared.cachedImage(forPath: url.path, maxPixelSize: maxPixelSize)
        }

        @MainActor func thumbnailImage(maxPixelSize: Int) async -> UIImage? {
            if let preview { return preview }
            guard let url else { return nil }
            return await StoryLocalImageCache.shared.loadDownsampled(path: url.path, maxPixelSize: maxPixelSize)
        }
    }

    struct GenerationKey: Hashable, Sendable {
        let sessionID: UUID?
        let sceneKey: String
    }

    struct BatchProgress: Equatable {
        let completed: Int
        let count: Int
    }

    enum GenerationStatus: Equatable {
        case queued, generating, cancelled
        case failed(String)
    }

    static let shared = StoryGeneratedImageGalleryStore()
    weak var library: LibraryStore? {
        didSet {
            if library != nil, oldValue == nil {
                for id in Array(automaticImages.keys) { automaticChanges.send(id) }
            }
        }
    }
    @Published private(set) var items: [Item] = []
    @Published private(set) var batches: [GenerationKey: BatchProgress] = [:]
    @Published private(set) var generationStatuses: [GenerationKey: GenerationStatus] = [:]
    @Published private(set) var loadedSessionIDs: Set<UUID> = []
    @Published private(set) var errors: [UUID: String] = [:]
    @Published private(set) var linkIssues: [UUID: StoryGalleryLinkIssue] = [:]

    private let io = StoryImageGalleryIO()
    private var indexes: [UUID?: StoryImageGalleryIndex] = [:]
    private var byID: [UUID?: [UUID: Item]] = [:]
    private var automaticImages: [UUID: StoryAutomaticIllustrations] = [:]
    // Version proof is independent of the one-time permission for automatic drawing.
    private var cinemaOrigins = [UUID: [Int: StoryFilmOrigin]]()
    private var editObserver: AnyCancellable?
    private var deferredObserver: AnyCancellable?
    private var latestDeferredEdit: [UUID: UUID] = [:]
    let automaticChanges = PassthroughSubject<UUID, Never>()
    private var appliedVersions: [UUID?: Int] = [:]
    private var loading: [UUID: Task<Void, Never>] = [:]
    private(set) var requestedSizes: [GenerationKey: String] = [:]
    private typealias RenderTask = (id: UUID, task: Task<Void, Never>)
    private var activeGenerationTasks: [GenerationKey: RenderTask] = [:]
    // Each sequential render waits on its immediate predecessor. Keeping every preceding
    // task in every new closure grows quadratically when many illustrations mount together.
    private var sequentialTail: [UUID?: RenderTask] = [:]

    // Keep a supplied endpoint and transport together. A local gallery can
    // exercise the entire job and writer without touching the player's vault.
    private let transport: (configuration: StoryImageModelConfiguration, fetch: StoryImageGenerator.Fetch)?

    init(transport: (configuration: StoryImageModelConfiguration, fetch: StoryImageGenerator.Fetch)? = nil) {
        self.transport = transport
        // Edits are published by the storage worker. Hop to the UI actor only
        // after converting the notification to the immutable edit descriptor.
        deferredObserver = NotificationCenter.default.publisher(for: StoryImageGalleryArchive.didDeferReconciliation)
            .compactMap { @Sendable notice in notice.object as? StoryImageGalleryArchive.Edit }
            .sink { @Sendable [weak self] edit in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let id = edit.sessionID
                    let stamp = UUID()
                    self.latestDeferredEdit[id] = stamp
                    self.linkIssues[id] = (self.linkIssues[id] ?? .turns([])).adding(edit.current.sequence)
                    // The latest event owns a full read. This also picks up older
                    // pending turns if the initial gallery load is still in flight.
                    let actual = await self.io.outstandingLinks(id)
                    guard self.latestDeferredEdit[id] == stamp else { return }
                    if self.linkIssues[id] != actual { self.linkIssues[id] = actual }
                    if actual == nil { self.latestDeferredEdit[id] = nil }
                }
            }
        editObserver = NotificationCenter.default.publisher(for: StoryImageGalleryArchive.didReconcileEdit)
            .compactMap { @Sendable notice in notice.object as? StoryImageGalleryArchive.Edit }
            .sink { @Sendable [weak self] edit in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let id = edit.sessionID
                    guard self.loadedSessionIDs.contains(id) || self.loading[id] != nil
                        || self.automaticImages[id] != nil else { return }
                    // Apply the retained indexes before making any yet-unstarted
                    // shots of this same reply eligible under its new digest.
                    do {
                        let snapshot = try await self.io.load(id)
                        self.publish(snapshot, for: id)
                        self.automaticImages[id]?.followEdit(edit)
                        self.automaticChanges.send(id)
                    } catch {
                        self.errors[id] = "画廊更新失败，已暂停自动绘图。"
                    }
                }
            }
    }

    func allowAutomaticImages(for source: StoryIllustrationSource, sessionID: UUID,
                              creator: StoryFilmOrigin.Kind? = nil) {
        if let creator {
            cinemaOrigins[sessionID, default: [:]][source.sequence] = .init(kind: creator, sessionID: sessionID, source: source)
        } else {
            cinemaOrigins[sessionID]?[source.sequence] = nil
        }
        guard StoryImageRuntimeSettings.autoGenerateEnabled() else { return }
        automaticImages[sessionID, default: .init()].allow(source)
        automaticChanges.send(sessionID)
    }

    func allowAutomaticImages(for saved: StoryTurn, draft: StoryGenerationDraft, sessionID: UUID) {
        let source = StoryIllustrationSource(turn: saved)
        guard draft.generationType == .continue else {
            allowAutomaticImages(for: source, sessionID: sessionID, creator: draft.usesInlineCinema ? .inline : nil)
            return
        }
        guard StoryImageRuntimeSettings.autoGenerateEnabled(), let prefix = draft.illustrationPrefix else { return }
        automaticImages[sessionID, default: .init()].allow(source, awaitingPrefix: true)
        Task { [weak self] in
            guard let self, let plan = await self.io.continuation(prefix, to: saved),
                  self.automaticImages[sessionID]?.resume(plan) == true else { return }
            self.automaticChanges.send(sessionID)
        }
    }

    func prepareGallery(sessionID: UUID) async {
        if let first = loading[sessionID] { await first.value }
        guard !Task.isCancelled else { return }
        if loadedSessionIDs.contains(sessionID), errors[sessionID] == nil, linkIssues[sessionID] == nil,
           indexes[sessionID]?.hasSharedCards == false { return }
        await readGallery(sessionID, resolveAnswers: true).value
    }

    /// A first load or explicit gallery visit can repair a deferred edit. Recycled
    /// cells only consult the published snapshot. Never mint a new render grant.
    private func readGallery(_ id: UUID, resolveAnswers: Bool) -> Task<Void, Never> {
        if let active = loading[id] { return active }
        let read = Task { @MainActor in
            defer { loading[id] = nil }
            let stamp = latestDeferredEdit[id]
            let issue = await io.restoreLinks(id)
            do {
                let snapshot: StoryImageGalleryIO.Snapshot
                if resolveAnswers { snapshot = try await io.prepareGallery(id, library: library) }
                else { snapshot = try await io.load(id) }
                // Do not clear a newer failure from an edit committed during the read.
                if stamp == latestDeferredEdit[id] {
                    if linkIssues[id] != issue { linkIssues[id] = issue }
                    if issue == nil { latestDeferredEdit[id] = nil }
                }
                publish(snapshot, for: id)
            } catch {
                if let issue, stamp == latestDeferredEdit[id] { linkIssues[id] = issue }
                errors[id] = "图片索引读取失败，已保留原文件并暂停自动绘图。"
            }
        }
        loading[id] = read
        return read
    }

    func endAutomaticImages(sessionID: UUID) {
        cinemaOrigins[sessionID] = nil
        automaticImages[sessionID] = nil
    }

    func items(for sessionID: UUID) -> [Item] {
        items.filter { $0.sessionID == sessionID }
    }

    func variants(sessionID: UUID?, scene: StoryIllustrationScene) -> [Item] {
        guard let match = indexes[sessionID]?.match(scene), let items = byID[sessionID] else { return [] }
        return match.records.compactMap { row in
            guard let item = items[row.id] else { return nil }
            return Item(record: row, url: item.url, sceneKey: row.displayScene?.key, preview: item.preview)
        }
    }

    func cachedItem(for sessionID: UUID?, scene: StoryIllustrationScene, prompt: String) -> Item? {
        if let sessionID { ensureLoaded(for: sessionID) }
        guard let selected = indexes[sessionID]?.match(scene, composedPrompt: prompt).selected else { return nil }
        return byID[sessionID]?[selected]
    }

    func needsImageChoice(sessionID: UUID?, scene: StoryIllustrationScene, prompt: String) -> Bool {
        indexes[sessionID]?.match(scene, composedPrompt: prompt).ambiguous == true
    }

    @discardableResult
    func enterSession(_ id: UUID) -> Task<Void, Never>? {
        guard !loadedSessionIDs.contains(id) || linkIssues[id] != nil || errors[id] != nil else { return nil }
        return readGallery(id, resolveAnswers: false)
    }

    func ensureLoaded(for sessionID: UUID) {
        guard !loadedSessionIDs.contains(sessionID), loading[sessionID] == nil, errors[sessionID] == nil else { return }
        _ = readGallery(sessionID, resolveAnswers: false)
    }

    private func publish(_ snapshot: StoryImageGalleryIO.Snapshot, for sessionID: UUID?) {
        guard snapshot.generation > (appliedVersions[sessionID] ?? 0) else { return }
        appliedVersions[sessionID] = snapshot.generation
        let fresh = snapshot.records.map { Item(record: $0, url: snapshot.urls[$0.id], sceneKey: snapshot.keys[$0.id]) }
        indexes[sessionID] = snapshot.index
        byID[sessionID] = Dictionary(uniqueKeysWithValues: fresh.map { ($0.id, $0) })
        items = fresh + items.filter { $0.sessionID != sessionID }
        if let sessionID {
            if errors[sessionID] != nil { errors[sessionID] = nil }
            if !loadedSessionIDs.contains(sessionID) { loadedSessionIDs.insert(sessionID) }
        }
    }

    /// Release gallery indexes and cached records for inactive sessions to bound RAM across long multi-story runs.
    /// Keeps the active session and any session that still has an in-flight image generation job.
    func evictInactiveSessions(keeping activeSessionID: UUID) {
        let busySessions = Set(activeGenerationTasks.keys.compactMap(\.sessionID))
        let keep: Set<UUID> = busySessions.union([activeSessionID])
        let removable = Set(indexes.keys.compactMap { $0 }).subtracting(keep)
        guard !removable.isEmpty else { return }
        for sid in removable {
            indexes.removeValue(forKey: sid)
            byID.removeValue(forKey: sid)
            appliedVersions.removeValue(forKey: sid)
            loadedSessionIDs.remove(sid)
            errors.removeValue(forKey: sid)
            linkIssues.removeValue(forKey: sid)
            loading.removeValue(forKey: sid)?.cancel()
        }
        items.removeAll { item in
            guard let sid = item.sessionID else { return false }
            return removable.contains(sid)
        }
        generationStatuses = generationStatuses.filter { key, _ in
            guard let sid = key.sessionID else { return true }
            return !removable.contains(sid)
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    func seedPreviewFixture(sessionID: UUID, prompt: String, image: UIImage, scene: StoryIllustrationScene? = nil,
                            take: StoryCinemaTake? = nil, styleID: String? = nil) {
        let record = StoryImageGalleryRecord(sessionID: sessionID, prompt: prompt, fileName: "", updatedAt: Date(),
                                             scene: scene, selected: scene == nil ? nil : true, basePrompt: scene?.originalPrompt,
                                             styleID: styleID, take: take)
        let item = Item(record: record, url: nil, sceneKey: scene?.key, preview: image)
        indexes[sessionID] = StoryImageGalleryIndex([record], sessionID: sessionID)
        byID[sessionID] = [item.id: item]
        items.append(item)
        loadedSessionIDs.insert(sessionID)
    }
    #endif

    func toggleStyleReference(_ item: Item) async throws {
        guard let sessionID = item.sessionID else { throw StoryImageGalleryArchive.Failure.missingItem }
        let id = item.record.styleReference == true ? nil : item.id
        let snapshot = try await io.chooseStyleReference(id, sessionID: sessionID, scene: item.scene)
        publish(snapshot, for: sessionID)
    }

    func select(_ item: Item) async throws {
        let snapshot = try await io.select(item.id, sessionID: item.sessionID, scene: item.scene)
        publish(snapshot, for: item.sessionID)
    }

    @discardableResult
    func append(_ data: Data, sessionID: UUID?, scene: StoryIllustrationScene, prompt: String, basePrompt: String,
                styleID: String, previousID: UUID?, take: StoryCinemaTake? = nil,
                ticket: StoryImageGalleryArchive.RenderTicket? = nil) async throws -> UUID {
        let result = try await io.append(data, sessionID: sessionID, scene: scene, prompt: prompt, basePrompt: basePrompt,
                                         styleID: styleID, previousID: previousID, take: take, ticket: ticket)
        publish(result, for: sessionID)
        guard let id = result.records.first?.id else { throw StoryImageGalleryArchive.Failure.missingItem }
        return id
    }

    func generationStatus(for sessionID: UUID?, scene: StoryIllustrationScene) -> GenerationStatus? {
        generationStatuses[.init(sessionID: sessionID, sceneKey: scene.key)]
    }

    func waitForGeneration(sessionID: UUID?, scene: StoryIllustrationScene) async {
        await activeGenerationTasks[.init(sessionID: sessionID, sceneKey: scene.key)]?.task.value
    }

    func cancelManagedGeneration(sessionID: UUID?, scene: StoryIllustrationScene) {
        let key = GenerationKey(sessionID: sessionID, sceneKey: scene.key)
        activeGenerationTasks.removeValue(forKey: key)?.task.cancel()
        // An explicit cancellation survives cell recycling. Manual redraw can replace it.
        generationStatuses[key] = .cancelled
        requestedSizes.removeValue(forKey: key)
        batches.removeValue(forKey: key)
    }

    @discardableResult
    func enqueueManagedGeneration(
        sessionID: UUID?, scene: StoryIllustrationScene, style: StoryImageStylePreset,
        genre: StoryWorldGenre, promptToUse: String, effectivePrompt: String,
        existingGalleryItemID: UUID?,
        retake: StoryCinemaRetake = .init(), automatic: Bool = false, display: StoryCinemaDisplay? = nil,
        forceRestart: Bool = false, count: Int = 1, onSuccess: (@MainActor (UUID) -> Void)? = nil
    ) -> Bool {
        let key = GenerationKey(sessionID: sessionID, sceneKey: scene.key)
        guard count > 0, !promptToUse.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              activeGenerationTasks[key] == nil else { return false }
        let match = indexes[sessionID]?.match(scene, composedPrompt: promptToUse)
        if automatic {
            guard let sessionID, let match, loadedSessionIDs.contains(sessionID), errors[sessionID] == nil,
                  linkIssues[sessionID]?.includes(scene.source?.sequence) != true,
                  library != nil, !forceRestart, count == 1, StoryImageRuntimeSettings.autoGenerateEnabled(),
                  automaticImages[sessionID]?.claim(scene, existing: match, hasJob: generationStatuses[key] != nil) == true
            else { return false }
        } else {
            guard forceRestart || match?.hasPriorWork != true else { return false }
            // A manual action, including a subsequently cancelled batch, also
            // consumes the automatic opportunity for this frame.
            if let sessionID, let match {
                _ = automaticImages[sessionID]?.claim(scene, existing: match, hasJob: true)
            }
        }
        let runID = UUID()
        let origin: StoryFilmOrigin?
        if let sessionID, let source = scene.source {
            let current = cinemaOrigins[sessionID]?[source.sequence]
            let saved = existingGalleryItemID.flatMap { byID[sessionID]?[$0]?.record.take?.film?.origin }
            origin = current?.matches(sessionID: sessionID, source: source) == true ? current : saved
        } else { origin = nil }
        let ticket = StoryImageGalleryArchive.RenderTicket(sessionID: sessionID, scene: scene)
        let sequential = StoryInlineImageGuidance.batchMode() == .sequential
        let predecessors: [Task<Void, Never>]
        if sequential, let previous = sequentialTail[sessionID] {
            predecessors = [previous.task]
        } else if sequential {
            // Switching from parallel rendering creates one join for the in-flight shots.
            predecessors = activeGenerationTasks.compactMap { $0.key.sessionID == sessionID ? $0.value.task : nil }
        } else {
            sequentialTail[sessionID] = nil
            predecessors = []
        }
        // Publish the actual image size before moving this job from preparation into rendering.
        generationStatuses[key] = .queued
        batches[key] = count > 1 ? .init(completed: 0, count: count) : nil
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.sequentialTail[sessionID]?.id == runID { self.sequentialTail[sessionID] = nil }
            }
            for predecessor in predecessors { await predecessor.value }
            guard !Task.isCancelled, self.activeGenerationTasks[key]?.id == runID else { return }
            let lifecycleToken = StoryActiveRequestLifecycle.shared.begin(reason: "story.inlineImage")
            defer {
                StoryActiveRequestLifecycle.shared.end(lifecycleToken)
                if self.activeGenerationTasks[key]?.id == runID {
                    self.batches.removeValue(forKey: key)
                    self.requestedSizes.removeValue(forKey: key)
                    self.activeGenerationTasks.removeValue(forKey: key)
                }
            }
            // Resolve the preceding selected setting after earlier renders have committed.
            // Only an earlier shot of this revision or an earlier turn of this branch qualifies.
            let library = self.library
            let priorSetting: String?
            let priorSource: StoryIllustrationSource?
            if sequential, StoryInlineImageGuidance.reuseSceneReference(), let sid = sessionID,
               let source = scene.source {
                let sequence = source.sequence
                let previous = self.items(for: sid).filter { item in
                    guard item.record.isSelected, !item.record.isPluginImageCopy, let other = item.record.scene, let origin = other.source else { return false }
                    let number = origin.sequence
                    if number < sequence { return true }
                    guard number == sequence, origin.contentDigest == source.contentDigest,
                          origin.speakerDigest == nil || origin.speakerDigest == source.speakerDigest,
                          origin.candidate == nil || origin.candidate == source.candidate,
                          let old = other.imageIndex, let current = scene.imageIndex else { return false }
                    return old < current && (item.record.take?.offset ?? 0) <= retake.offset
                }.max { a, b in
                    let left = a.scene?.source?.sequence ?? -1
                    let right = b.scene?.source?.sequence ?? -1
                    if left != right { return left < right }
                    return (a.scene?.imageIndex ?? -1) < (b.scene?.imageIndex ?? -1)
                }
                priorSource = previous?.record.scene?.source
                if let priorSource, let library, (try? await library.isCurrentIllustrationSource(priorSource, sessionID: sid)) == true {
                    priorSetting = previous?.url?.path
                } else { priorSetting = nil }
            } else {
                priorSetting = nil
                priorSource = nil
            }
            let editBase = self.items.first {
                $0.sessionID == sessionID && $0.id == existingGalleryItemID &&
                    ($0.sceneKey == scene.key || match?.versions.contains($0.id) == true || $0.scene?.source == nil)
            }?.url?.path
            let updateQueue: @MainActor @Sendable (Bool) -> Void = { [weak self] queued in
                guard let self, self.activeGenerationTasks[key]?.id == runID else { return }
                self.generationStatuses[key] = queued ? .queued : .generating
            }
            var completed = 0, started = ProcessInfo.processInfo.systemUptime
            do {
                let configuration: StoryImageModelConfiguration
                if let transport = self.transport { configuration = transport.configuration }
                else { configuration = try await self.io.configuration() }
                guard !Task.isCancelled, self.activeGenerationTasks[key]?.id == runID else { return }
                self.requestedSizes[key] = StoryCinemaSettings.load().imageSize(for: effectivePrompt, action: retake.action,
                                                                              fallback: configuration.size)
                self.generationStatuses[key] = .generating
                for _ in 0..<count {
                    try Task.checkCancellation()
                    if let sessionID, await self.io.isDeleted(sessionID) { throw CancellationError() }
                    if automatic, let sessionID, self.linkIssues[sessionID]?.includes(scene.source?.sequence) == true {
                        throw CancellationError()
                    }
                    guard self.activeGenerationTasks[key]?.id == runID else { return }
                    started = ProcessInfo.processInfo.systemUptime
                    let render = try await StoryCinemaShot.render(
                        sessionID: sessionID, scene: scene, base: effectivePrompt, style: style, genre: genre,
                        retake: retake, configuration: configuration, automatic: automatic,
                        priorSetting: priorSetting, editBase: editBase, store: library, priorSource: priorSource, display: display, origin: origin,
                        onQueueStateChange: { queued in await updateQueue(queued) }, fetch: self.transport?.fetch
                    )
                    try Task.checkCancellation()
                    guard self.activeGenerationTasks[key]?.id == runID else { return }
                    let newID = try await self.append(render.imageData, sessionID: sessionID, scene: scene, prompt: render.prompt,
                                                       basePrompt: render.basePrompt, styleID: style.id, previousID: existingGalleryItemID,
                                                       take: render.take, ticket: ticket)
                    guard self.activeGenerationTasks[key]?.id == runID else { return }
                    if self.byID[sessionID]?[newID]?.record.isSelected == true { onSuccess?(newID) }
                    completed += 1
                    if count > 1, self.activeGenerationTasks[key]?.id == runID {
                        self.batches[key] = .init(completed: completed, count: count)
                    }
                    let ms = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
                    StoryRequestLogCenter.shared.recordSuccess(sessionID: sessionID, role: .illustration, durationMs: ms)
                }
                if self.activeGenerationTasks[key]?.id == runID { self.generationStatuses[key] = nil }
            } catch is CancellationError {
                let ms = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
                StoryRequestLogCenter.shared.recordCancelled(sessionID: sessionID, role: .illustration, durationMs: ms)
                if self.activeGenerationTasks[key]?.id == runID { self.generationStatuses[key] = nil }
            } catch {
                guard !Task.isCancelled, self.activeGenerationTasks[key]?.id == runID else { return }
                let ms = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
                StoryRequestLogCenter.shared.recordFailure(sessionID: sessionID, role: .illustration, error: error, durationMs: ms)
                if let sid = sessionID {
                    StoryAuxiliaryModelNoticeCenter.shared.report(
                        StoryAuxiliaryModelFailure(kind: .illustration, sessionID: sid, taskName: "正文配图", modelName: nil, error: error)
                    )
                }
                let kept = completed > 0 ? "已保留 \(completed) 张。" : ""
                let reason = (error as? StoryCinemaIssue)?.errorDescription
                    ?? (error as? StoryPortraitIssue)?.errorDescription
                    ?? (error as? StoryTaskProblem)?.errorDescription
                    ?? StoryAuxiliaryModelFailure.safeMessage(for: error)
                self.generationStatuses[key] = .failed(kept + "绘制或保存失败，\(reason)")
            }
        }
        activeGenerationTasks[key] = (id: runID, task: task)
        if sequential { sequentialTail[sessionID] = (id: runID, task: task) }
        return true
    }
}
