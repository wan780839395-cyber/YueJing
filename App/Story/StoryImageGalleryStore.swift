import Foundation
import ReaderDomain
import SwiftUI
import UIKit

private struct StoryIllustrationSourceKey: EnvironmentKey {
    static let defaultValue: StoryIllustrationSource? = nil
}

private struct StoryIllustrationSegmentKey: EnvironmentKey {
    static let defaultValue = 0
}

extension EnvironmentValues {
    var storyIllustrationSource: StoryIllustrationSource? {
        get { self[StoryIllustrationSourceKey.self] }
        set { self[StoryIllustrationSourceKey.self] = newValue }
    }
    var storyIllustrationSegment: Int {
        get { self[StoryIllustrationSegmentKey.self] }
        set { self[StoryIllustrationSegmentKey.self] = newValue }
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
    }
    private var generation = 0

    private func snapshot(_ records: [StoryImageGalleryRecord]) -> Snapshot {
        generation += 1
        var urls: [UUID: URL] = [:]
        var keys: [UUID: String] = [:]
        for row in records {
            urls[row.id] = try? StoryImageGalleryArchive.imageURL(for: row)
            keys[row.id] = row.scene?.key
        }
        return Snapshot(generation: generation, records: records, urls: urls, keys: keys)
    }

    func isDeleted(_ sessionID: UUID) -> Bool {
        StoryImageGalleryArchive.isDeleted(sessionID: sessionID)
    }

    func load(_ sessionID: UUID) throws -> Snapshot {
        try snapshot(StoryImageGalleryArchive.records(sessionID: sessionID))
    }

    func append(_ data: Data, sessionID: UUID?, scene: StoryIllustrationScene, prompt: String,
                basePrompt: String, styleID: String, previousID: UUID?) throws -> Snapshot {
        try Task.checkCancellation()
        guard UIImage(data: data) != nil else { throw StoryGenerationError.incomplete }
        let records = try StoryImageGalleryArchive.append(sessionID: sessionID, scene: scene, prompt: prompt,
                                                          basePrompt: basePrompt, styleID: styleID,
                                                          image: data, previousID: previousID)
        return snapshot(records)
    }

    func select(_ id: UUID, sessionID: UUID?) throws -> Snapshot {
        try snapshot(StoryImageGalleryArchive.select(id, sessionID: sessionID))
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
        var scene: StoryIllustrationScene? { record.scene }
        var updatedAt: Date { record.updatedAt }

        @MainActor func image() async -> UIImage? {
            if let preview { return preview }
            guard let url else { return nil }
            return await StoryLocalImageCache.shared.loadFullImage(path: url.path)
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
        case queued, generating
        case failed(String)
    }

    static let shared = StoryGeneratedImageGalleryStore()
    @Published private(set) var items: [Item] = []
    @Published private(set) var batches: [GenerationKey: BatchProgress] = [:]
    @Published private(set) var generationStatuses: [GenerationKey: GenerationStatus] = [:]
    @Published private(set) var loadedSessionIDs: Set<UUID> = []
    @Published private(set) var errors: [UUID: String] = [:]

    private let io = StoryImageGalleryIO()
    private var appliedVersions: [UUID?: Int] = [:]
    private var loadingSessionIDs: Set<UUID> = []
    private var activeGenerationTasks: [GenerationKey: (id: UUID, task: Task<Void, Never>)] = [:]

    func items(for sessionID: UUID) -> [Item] {
        items.filter { $0.sessionID == sessionID }
    }

    func variants(sessionID: UUID?, scene: StoryIllustrationScene) -> [Item] {
        let key = scene.key
        return items.filter { $0.sessionID == sessionID && $0.sceneKey == key }
    }

    func cachedItem(for sessionID: UUID?, scene: StoryIllustrationScene, prompt: String) -> Item? {
        if let sessionID { ensureLoaded(for: sessionID) }
        let candidates = variants(sessionID: sessionID, scene: scene)
        if let current = candidates.first(where: { $0.record.isSelected }) ?? candidates.first { return current }
        let target = Self.normalizedPrompt(prompt)
        guard !target.isEmpty else { return nil }
        // Read legacy records using the old lookup, never mix newly located scenes.
        return items.first {
            guard $0.sessionID == sessionID, $0.record.isSelected,
                  !$0.record.isPluginImageCopy, $0.scene?.source == nil else { return false }
            return Self.normalizedPrompt($0.scene?.originalPrompt ?? $0.prompt) == target
        }
    }

    private static func normalizedPrompt(_ raw: String) -> String {
        raw.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    func ensureLoaded(for sessionID: UUID) {
        guard !loadedSessionIDs.contains(sessionID), loadingSessionIDs.insert(sessionID).inserted else { return }
        Task {
            defer { loadingSessionIDs.remove(sessionID) }
            do {
                let snapshot = try await io.load(sessionID)
                publish(snapshot, for: sessionID)
            } catch {
                errors[sessionID] = "图片索引读取失败，已保留原文件并暂停自动绘图。"
            }
        }
    }

    private func publish(_ snapshot: StoryImageGalleryIO.Snapshot, for sessionID: UUID?) {
        guard snapshot.generation > (appliedVersions[sessionID] ?? 0) else { return }
        appliedVersions[sessionID] = snapshot.generation
        let fresh = snapshot.records.map { Item(record: $0, url: snapshot.urls[$0.id], sceneKey: snapshot.keys[$0.id]) }
        items = fresh + items.filter { $0.sessionID != sessionID }
        if let sessionID {
            errors[sessionID] = nil
            loadedSessionIDs.insert(sessionID)
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    func seedPreviewFixture(sessionID: UUID, prompt: String, image: UIImage) {
        loadedSessionIDs.insert(sessionID)
        let record = StoryImageGalleryRecord(sessionID: sessionID, prompt: prompt, fileName: "", updatedAt: Date())
        items.append(Item(record: record, url: nil, sceneKey: nil, preview: image))
    }
    #endif

    func select(_ item: Item) async throws {
        let snapshot = try await io.select(item.id, sessionID: item.sessionID)
        publish(snapshot, for: item.sessionID)
    }

    @discardableResult
    func append(_ data: Data, sessionID: UUID?, scene: StoryIllustrationScene, prompt: String, basePrompt: String,
                styleID: String, previousID: UUID?) async throws -> UUID {
        let result = try await io.append(data, sessionID: sessionID, scene: scene, prompt: prompt, basePrompt: basePrompt,
                                         styleID: styleID, previousID: previousID)
        publish(result, for: sessionID)
        guard let id = result.records.first?.id else { throw StoryImageGalleryArchive.Failure.missingItem }
        return id
    }

    func generationStatus(for sessionID: UUID?, scene: StoryIllustrationScene) -> GenerationStatus? {
        generationStatuses[.init(sessionID: sessionID, sceneKey: scene.key)]
    }

    func cancelManagedGeneration(sessionID: UUID?, scene: StoryIllustrationScene) {
        let key = GenerationKey(sessionID: sessionID, sceneKey: scene.key)
        activeGenerationTasks.removeValue(forKey: key)?.task.cancel()
        generationStatuses.removeValue(forKey: key)
        batches.removeValue(forKey: key)
    }

    func enqueueManagedGeneration(
        sessionID: UUID?, scene: StoryIllustrationScene, styleID: String,
        promptToUse: String, effectivePrompt: String, visualSheets: [StoryCharacterVisualSheet],
        existingGalleryItemID: UUID?, configuration: StoryImageModelConfiguration,
        forceRestart: Bool = false, count: Int = 1
    ) {
        let key = GenerationKey(sessionID: sessionID, sceneKey: scene.key)
        guard count > 0, !Self.normalizedPrompt(promptToUse).isEmpty else { return }
        if !forceRestart, activeGenerationTasks[key] != nil ||
            cachedItem(for: sessionID, scene: scene, prompt: promptToUse) != nil { return }
        if forceRestart { activeGenerationTasks.removeValue(forKey: key)?.task.cancel() }
        let runID = UUID()
        generationStatuses[key] = .generating
        batches[key] = count > 1 ? .init(completed: 0, count: count) : nil
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            let lifecycleToken = StoryActiveRequestLifecycle.shared.begin(reason: "story.inlineImage")
            defer {
                StoryActiveRequestLifecycle.shared.end(lifecycleToken)
                if self.activeGenerationTasks[key]?.id == runID {
                    self.batches.removeValue(forKey: key)
                    self.activeGenerationTasks.removeValue(forKey: key)
                }
            }
            let references = StoryIllustrationDirector.referencePaths(forPrompt: effectivePrompt, sheets: visualSheets)
            var refData: [Data] = []
            if references.isEmpty, StoryInlineImageGuidance.batchMode() == .sequential,
               StoryInlineImageGuidance.reuseSceneReference(), let sid = sessionID, let sequence = scene.source?.sequence {
                // Reference only an earlier selected scene, never another branch or a future turn.
                let previous = self.items(for: sid).filter { item in
                    guard let number = item.scene?.source?.sequence else { return false }
                    return item.record.isSelected && number < sequence
                }.max { ($0.scene?.source?.sequence ?? -1) < ($1.scene?.source?.sequence ?? -1) }
                if let image = await previous?.image(), let data = image.jpegData(compressionQuality: 0.78) { refData = [data] }
            }
            let updateQueue: @MainActor @Sendable (Bool) -> Void = { [weak self] queued in
                guard let self, self.activeGenerationTasks[key]?.id == runID else { return }
                self.generationStatuses[key] = queued ? .queued : .generating
            }
            var completed = 0, started = ProcessInfo.processInfo.systemUptime
            do {
                for _ in 0..<count {
                    try Task.checkCancellation()
                    if let sessionID, await self.io.isDeleted(sessionID) { throw CancellationError() }
                    guard self.activeGenerationTasks[key]?.id == runID else { return }
                    started = ProcessInfo.processInfo.systemUptime
                    let data = try await StoryImageGenerator.generate(
                        prompt: promptToUse, referenceImagePaths: references, referenceImageData: refData,
                        configuration: configuration, onQueueStateChange: { queued in await updateQueue(queued) }
                    )
                    try Task.checkCancellation()
                    guard self.activeGenerationTasks[key]?.id == runID else { return }
                    try await self.append(data, sessionID: sessionID, scene: scene, prompt: promptToUse,
                                          basePrompt: effectivePrompt, styleID: styleID, previousID: existingGalleryItemID)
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
                let reason = StoryAuxiliaryModelFailure.safeMessage(for: error)
                self.generationStatuses[key] = .failed(kept + "绘制或保存失败，\(reason)")
            }
        }
        activeGenerationTasks[key] = (id: runID, task: task)
    }
}
