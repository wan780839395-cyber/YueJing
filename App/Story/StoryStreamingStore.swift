import Combine
import Foundation
import ReaderDomain

/// The display projection is independent of the raw text used for recovery.
struct StoryStreamingPreview: Sendable, Equatable {
    let thinking: String?
    let isStreamingThinking: Bool
    /// The prologue preserves the original line breaks; the theater renders individual paragraphs.
    let prose: String
    let formatted: StorySessionTheaterView.FormattedProse?

    static func prepare(_ raw: String) async -> StoryStreamingPreview? {
        guard !raw.isEmpty, !Task.isCancelled else { return nil }
        let split = StoryThinkingExtractor.extract(from: raw, allowUnclosed: true)
        let prose = StoryProseControls.cleaned(sanitizeStreamingDisplayText(split.prose))
        guard !Task.isCancelled else { return nil }
        return Self(thinking: split.thinking, isStreamingThinking: split.isStreamingThinking, prose: prose,
                    formatted: prose.isEmpty ? nil : StorySessionTheaterView.formatProse(prose))
    }

    private static let completedPatterns = [
        #"(?is)<small\b[^>]*>.*?</small>"#,
        #"(?is)<YJ_MEMORY_V1\b[^>]*>.*?</YJ_MEMORY_V1>"#,
        #"(?is)<YJ_RECALL_V1\b[^>]*>.*?</YJ_RECALL_V1>"#,
        #"(?is)\[img:[^\]]*\]"#
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    private static func sanitizeStreamingDisplayText(_ raw: String) -> String {
        guard raw.contains("<") || raw.contains("[") else {
            return raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var text = raw
        for regex in completedPatterns {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
        }

        // Work in the original string's indices even if case folding changes its length.
        let openers = ["<small", "[img:", "<yj_memory_v1", "<yj_recall_v1"]
        if let cut = openers.compactMap({ text.range(of: $0, options: [.backwards, .caseInsensitive])?.lowerBound }).min() {
            text.removeSubrange(cut...)
        }
        // Hide a split tag until the following network event resolves it.
        let tags = ["<small", "[img:", "<yj_memory_v1>", "<yj_recall_v1>"]
        let tail = text.suffix(tags.map(\.count).max() ?? 0)
        if let start = tail.firstIndex(where: { $0 == "<" || $0 == "[" }) {
            for index in tail[start...].indices where tail[index] == "<" || tail[index] == "[" {
                let prefix = tail[index...].lowercased()
                if tags.contains(where: { $0.hasPrefix(prefix) }) {
                    text.removeSubrange(index...)
                    break
                }
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Lightweight status object for progress strips so 60 ms streaming preview updates
/// never force 16.6 Hz SwiftUI diffing of the composer chrome or `TimelineView`.
@MainActor
final class StoryStreamingStatusStore: ObservableObject {
    @Published fileprivate(set) var hasPreview = false
    @Published fileprivate(set) var startedAt: Date?
}

/// Thread-safe accumulator so SSE chunks coalesce off the main actor without
/// hopping to `@MainActor` or performing O(N^2) string equality on every token.
private final class StoryStreamingBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var activeRunID: UUID?
    private var latest = ""
    private var scheduled = false

    func begin(runID: UUID) {
        lock.lock()
        activeRunID = runID
        latest = ""
        scheduled = false
        lock.unlock()
    }

    func reset() {
        lock.lock()
        activeRunID = nil
        latest = ""
        scheduled = false
        lock.unlock()
    }

    func currentNarration() -> String {
        lock.lock()
        defer { lock.unlock() }
        return latest
    }

    /// Returns `true` only when the caller should wake the `@MainActor` drain worker.
    func enqueue(_ narration: String, runID: UUID?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let active = activeRunID else { return false }
        if let runID, runID != active { return false }
        if narration.utf8.count == latest.utf8.count && narration == latest { return false }
        latest = narration
        if scheduled { return false }
        scheduled = true
        return true
    }

    func takeLatest() -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard activeRunID != nil else {
            scheduled = false
            return nil
        }
        return latest
    }

    /// Completes the current drain cycle if nothing newer arrived while preparing.
    func finishIfUnchanged(_ processed: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard activeRunID != nil else {
            scheduled = false
            return true
        }
        if processed.utf8.count == latest.utf8.count && processed == latest {
            scheduled = false
            return true
        }
        return false
    }
}

/// A single worker samples the newest cumulative text at the existing 60 ms
/// cadence. The first fragment starts immediately. End or replace the session
/// without waiting for text parsing and never let its late result publish.
@MainActor
final class StoryStreamingStore: ObservableObject {
    @Published private(set) var actionText = ""
    @Published private(set) var preview: StoryStreamingPreview?
    @Published private(set) var startedAt: Date?
    let status = StoryStreamingStatusStore()
    var latestNarration: String { buffer.currentNarration() }
    private(set) var recoverableTurnID: UUID?
    private let buffer = StoryStreamingBuffer()
    private var refreshTask: Task<Void, Never>?
    private var nextRefresh: ContinuousClock.Instant?

    func begin(actionText: String, recoverableTurnID: UUID? = nil, runID: UUID = UUID()) {
        reset()
        buffer.begin(runID: runID)
        self.recoverableTurnID = recoverableTurnID
        self.actionText = actionText
        let now = Date()
        startedAt = now
        status.startedAt = now
    }

    nonisolated func enqueue(narration: String, runID: UUID? = nil) {
        guard buffer.enqueue(narration, runID: runID) else { return }
        Task { @MainActor [weak self] in
            self?.startDrainLoopIfNeeded()
        }
    }

    func update(narration: String) {
        guard startedAt != nil else { return }
        guard buffer.enqueue(narration, runID: nil) else { return }
        startDrainLoopIfNeeded()
    }

    private func startDrainLoopIfNeeded() {
        guard startedAt != nil, refreshTask == nil else { return }
        refreshTask = Task { @MainActor [weak self] in
            let clock = ContinuousClock()
            while !Task.isCancelled {
                if let deadline = self?.nextRefresh, clock.now < deadline {
                    do { try await clock.sleep(until: deadline) } catch { return }
                }
                guard let self, !Task.isCancelled, let raw = self.buffer.takeLatest() else { return }
                let next = clock.now.advanced(by: .milliseconds(60))
                let projected = await StoryStreamingPreview.prepare(raw)
                guard !Task.isCancelled else { return }
                self.nextRefresh = next
                if self.preview != projected {
                    self.preview = projected
                }
                let hasAny = projected != nil
                if self.status.hasPreview != hasAny { self.status.hasPreview = hasAny }
                if self.buffer.finishIfUnchanged(raw) {
                    self.refreshTask = nil
                    return
                }
            }
        }
    }

    func reset() {
        buffer.reset()
        refreshTask?.cancel()
        refreshTask = nil
        nextRefresh = nil
        recoverableTurnID = nil
        if preview != nil { preview = nil }
        if !actionText.isEmpty { actionText = "" }
        if startedAt != nil { startedAt = nil }
        if status.hasPreview { status.hasPreview = false }
        if status.startedAt != nil { status.startedAt = nil }
    }
}
