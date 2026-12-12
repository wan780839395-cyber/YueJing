import Foundation
import ReaderDomain

/// An inline helper may be mounted alongside tasks with the same author ID.
/// Keep the actual source native and bind each request to this document's
/// exact item. Identifiers are not a security boundary between same-page JS.
@MainActor
final class StoryHelperGzipPage {
    private enum Owner {
        case card(StoryTavernHelperGzip.CardAccess, String)
        case plugin(UUID?, String, String)
    }

    private struct Entry {
        let id: String
        let scope: String
        let source: String
        let owner: Owner
    }

    private var entries = [String: Entry]()
    private var tasks = [String: (preset: String, task: StoryPresetScheduledTask, source: String)]()
    func reset() {
        entries.removeAll()
        tasks.removeAll()
    }

    func mount(_ entry: StoryTavernHostPlan.TaskEntry, preset: String, source: String) {
        let key = entry.scope + ":" + entry.task.id
        if tasks[key] == nil { tasks[key] = (preset, entry.task, source) }
    }

    func source(for task: StoryPresetScheduledTask?, scope: String, preset: String?) -> String? {
        guard let task, let mounted = tasks[scope + ":" + task.id],
              scope != "preset" || preset == mounted.preset, mounted.task.id.utf8.elementsEqual(task.id.utf8),
              mounted.task.commands.utf8.elementsEqual(task.commands.utf8) else { return nil }
        return mounted.source
    }

    /// Only called by the two native inline branches. Module bundles have
    /// their own import path and cannot acquire a fallback through this one.
    func register(id: String, source: String, original: String, helperID: String, metadata: String?,
                  card: StorySession? = nil, cardScope: String? = nil, rewinding: Bool = false) -> String? {
        guard source.contains("H4sI"), source.contains("DecompressionStream"), source.contains("gzip") else { return nil }
        let owner: Owner
        if let card {
            guard let cardScope, let access = StoryTavernHelperGzip.CardAccess(
                session: card, scriptID: helperID, original: original, rewinding: rewinding
            ) else { return nil }
            owner = .card(access, cardScope)
        } else {
            guard let metadata else { return nil }
            owner = .plugin(StoryDeclarativePluginSettings.installationIDs[id], original, metadata)
        }
        let token = UUID().uuidString
        entries[token] = .init(id: id, scope: card == nil ? "global" : "card", source: source, owner: owner)
        return token
    }

    private nonisolated static func matchesInstalled(_ id: String, original: String, metadata: String) async -> Bool {
        StoryDeclarativePluginStorage.matchesEnabledHelper(id: id, mountedSource: original, metadata: metadata)
    }

    private func permits(_ entry: Entry, service: LibraryService?) async -> Bool {
        switch entry.owner {
        case .card(let access, _):
            guard let service else { return false }
            return await access.permitted(using: service)
        case .plugin(let installation, let original, let metadata):
            guard installation == StoryDeclarativePluginSettings.installationIDs[entry.id] else { return false }
            return await Self.matchesInstalled(entry.id, original: original, metadata: metadata)
        }
    }

    func unpack(_ payload: String, token: String, id: String, scope: String, service: LibraryService?,
                current: @MainActor () -> Bool, cardScope: @MainActor () -> String?) async -> String {
        guard let entry = entries[token], entry.id.utf8.elementsEqual(id.utf8), entry.scope == scope else { return "null" }
        @MainActor func valid() -> Bool {
            guard !Task.isCancelled, entries[token] != nil, current() else { return false }
            switch entry.owner {
            case .card(_, let expected): return cardScope() == expected
            case .plugin(let stamp, _, _): return stamp == StoryDeclarativePluginSettings.installationIDs[id]
            }
        }
        guard valid(), await permits(entry, service: service), valid(),
              let reply = await Self.decode(payload, in: entry.source),
              valid(), await permits(entry, service: service), valid() else { return "null" }
        return reply
    }

    private nonisolated static func decode(_ payload: String, in source: String) async -> String? {
        guard let data = await StoryTavernHelperGzip.unpackEmbedded(payload, in: source) else { return nil }
        // Standard Base64 contains no JSON quotes, escapes or HTML delimiters.
        return #"{"data":"\#(data)"}"#
    }
}
