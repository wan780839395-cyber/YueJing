import Combine
import Foundation

/// Process-local editor snapshots. A reopened scene replaces the previous writer,
/// so a late keystroke or completion from the old scene cannot overwrite it.
@MainActor
final class StorySessionDraftCache {
    static let shared = StorySessionDraftCache()

    fileprivate struct Entry {
        var writer = UUID()
        var text = ""
        var pendingTurnID: UUID?
        var interruption: (turnID: UUID, prose: String)?
    }

    fileprivate var entries: [UUID: Entry] = [:]

    func forget(_ sessionID: UUID) { entries[sessionID] = nil }

    /// An asynchronous shelf refresh can race with opening a new branch.
    /// Only clean up the exact editors represented before the database read.
    func snapshot() -> [UUID: UUID] { entries.mapValues(\.writer) }

    func discardDeleted(since snapshot: [UUID: UUID], keeping live: Set<UUID>) {
        for (sessionID, writer) in snapshot where !live.contains(sessionID) {
            if entries[sessionID]?.writer == writer { forget(sessionID) }
        }
    }
}

/// Provenance of a tap on the current inline card. The webpage can only
/// supply its own textarea contents. Native editor contents never go back.
struct StoryInlineDraftChoice: Equatable, Sendable {
    let sessionID: UUID
    let sourceID: UUID
    let previousInput: String
}

@MainActor
final class StoryActionDraftStore: ObservableObject {
    private let cache: StorySessionDraftCache
    private var editor: (sessionID: UUID, writer: UUID)?
    private var cardInsert: (source: UUID, prefix: String)?

    init(cache: StorySessionDraftCache = .shared) {
        self.cache = cache
    }

    @Published var text: String = "" {
        didSet {
            guard !text.utf8.elementsEqual(oldValue.utf8) else { return }
            cardInsert = nil
            guard let editor, isEditing(editor.sessionID) else { return }
            cache.entries[editor.sessionID]?.text = text
            if cache.entries[editor.sessionID]?.pendingTurnID != nil {
                cache.entries[editor.sessionID]?.pendingTurnID = nil
            }
        }
    }

    var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var needsCommitCheck: Bool {
        guard let editor, isEditing(editor.sessionID) else { return false }
        return cache.entries[editor.sessionID]?.pendingTurnID != nil
    }

    var hasInterruption: Bool {
        guard let editor, isEditing(editor.sessionID) else { return false }
        return cache.entries[editor.sessionID]?.interruption != nil
    }

    func isEditing(_ sessionID: UUID) -> Bool {
        guard let editor, editor.sessionID == sessionID else { return false }
        return cache.entries[sessionID]?.writer == editor.writer
    }

    func open(_ id: UUID) {
        if isEditing(id) { return }
        if let previous = editor?.sessionID { close(previous) }
        var entry = cache.entries[id] ?? .init()
        entry.writer = UUID()
        cache.entries[id] = entry
        // Restore without marking a new edit or dropping an interrupted send's receipt.
        text = entry.text
        editor = (id, entry.writer)
    }

    func close(_ id: UUID) {
        guard editor?.sessionID == id else { return }
        if isEditing(id), text.isEmpty, cache.entries[id]?.interruption == nil { cache.forget(id) }
        cardInsert = nil
        editor = nil
    }

    /// Like the action draft, the last partial reply belongs to this editor only.
    /// It is not a saved turn and must never enter context or trigger a retry.
    func rememberInterruption(turnID: UUID, prose: String) {
        guard let editor, isEditing(editor.sessionID),
              !prose.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        cache.entries[editor.sessionID]?.interruption = (turnID, prose)
    }

    func discardInterruption() {
        guard let editor, isEditing(editor.sessionID) else { return }
        cache.entries[editor.sessionID]?.interruption = nil
    }

    /// Call only with a fresh read after leaving the previous request. A commit
    /// can win the cancellation race even after the streaming view disappeared.
    func reconcileAfterInterruption(_ contains: (UUID) -> Bool) -> String? {
        guard let editor, isEditing(editor.sessionID) else { return nil }
        let id = editor.sessionID
        clearIfCommitted(contains)
        cache.entries[id]?.pendingTurnID = nil
        guard let partial = cache.entries[id]?.interruption else { return nil }
        if contains(partial.turnID) {
            discardInterruption()
            return nil
        }
        return partial.prose
    }

    /// A new choice can replace only the part this same mounted card supplied.
    /// A keystroke, restoring another editor or sending removes that privilege.
    @discardableResult
    func insertChoice(_ value: String, from choice: StoryInlineDraftChoice) -> Bool {
        guard isEditing(choice.sessionID), !needsCommitCheck,
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let prior = choice.previousInput
        var appending = false
        var inserted = value
        // In append mode the card sends "its old textarea + newline + choice".
        // After the player edits or sends, only the new suffix belongs in the editor.
        if !prior.isEmpty {
            let prefix = prior + (prior.hasSuffix("\n") ? "" : "\n")
            if value.utf8.starts(with: prefix.utf8) {
                inserted = String(value.dropFirst(prefix.count))
                appending = true
            }
        }
        guard !inserted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let prefix: String
        if !appending, let previous = cardInsert, previous.source == choice.sourceID {
            prefix = previous.prefix
        } else {
            if text.utf8.elementsEqual(inserted.utf8) { return true }
            prefix = text + (text.isEmpty || text.last?.isNewline == true ? "" : "\n")
        }
        let next = prefix + inserted
        if !text.utf8.elementsEqual(next.utf8) { text = next }
        cardInsert = (choice.sourceID, prefix)
        return true
    }

    func sending(_ action: String, as turnID: UUID) {
        guard let editor, isEditing(editor.sessionID), !action.isEmpty,
              trimmedText.utf8.elementsEqual(action.utf8) else { return }
        cardInsert = nil
        cache.entries[editor.sessionID]?.pendingTurnID = turnID
    }

    /// Locally authored lines get an ID inside the transaction. A successful
    /// return still consumes the matching draft if navigation closed the editor.
    func localMessageReceipt() -> @MainActor () -> Void {
        guard let editor, isEditing(editor.sessionID) else { return {} }
        let id = editor.sessionID
        let submitted = text
        return { [weak self, cache] in
            guard let current = cache.entries[id], current.writer == editor.writer,
                  current.text.utf8.elementsEqual(submitted.utf8) else { return }
            if let self, self.isEditing(id) { self.text = "" }
            else { cache.forget(id) }
        }
    }

    /// The writer may finish just before a view disappears or cancellation
    /// arrives. Never erase a newer edit, even one with the same trimmed text.
    func clearIfCommitted(_ contains: (UUID) -> Bool) {
        guard let editor, isEditing(editor.sessionID),
              let id = cache.entries[editor.sessionID]?.pendingTurnID, contains(id) else { return }
        text = ""
    }
}
