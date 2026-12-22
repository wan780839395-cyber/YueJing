import Foundation

/// Tracks only keys explicitly assigned by this page. Replacing a prompt
/// never exposes its former contents to the page. A late restoration cannot
/// remove a newer edit made by another page or by a different character.
@MainActor
public final class StoryExtensionPromptEdits {
    private typealias Row = StoryHostPromptInjection
    private struct Entry {
        let sessionID: UUID
        let scope: String?
        let transaction: UUID?
        let original: Row?
        var latest: Row?
    }

    private var entries: [String: Entry] = [:]

    public init() {}

    public func reset() { entries.removeAll() }

    @discardableResult
    public func apply(_ input: [String: Any], sessionID: UUID, scope: String?,
                      workspace: StoryTavernHookWorkspace? = nil, defaults: UserDefaults = .standard) -> Bool {
        guard workspace?.isSealed != true,
              let key = (input["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty,
              let action = input["action"] as? String, ["set", "restore", "delete"].contains(action)
        else { return false }
        let current: Row?
        if let workspace {
            current = workspace.prompt(id: key, scope: scope)
        } else {
            current = StoryHostPromptInjectionStore.load(sessionID: sessionID, defaults: defaults)
                .first { $0.scope == scope && $0.id == key }
        }
        var entry: Entry
        if let previous = entries[key], previous.sessionID == sessionID, previous.scope == scope,
           previous.transaction == workspace?.requestID {
            guard previous.latest == current,
                  previous.latest?.hostWriteRevision == current?.hostWriteRevision else { return false }
            entry = previous
        } else {
            guard action == "set" else { return false }
            entry = Entry(sessionID: sessionID, scope: scope, transaction: workspace?.requestID,
                          original: current, latest: current)
        }

        var replacement: Row?
        if action == "delete" {
            replacement = entry.original
        } else {
            guard let text = input["content"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let role = input["role"] as? String, ["system", "assistant", "user"].contains(role),
                  let position = input["position"] as? String, ["before_prompt", "in_chat", "after_prompt"].contains(position),
                  let depth = input["depth"] as? Int, depth >= 0 else { return false }
            var item = Row(id: key, role: role, content: text, position: position, depth: depth, scope: scope)
            if current == item { replacement = current }
            else if entry.original == item { replacement = entry.original }
            else {
                item.hostWriteRevision = UUID()
                replacement = item
            }
        }
        if current != replacement {
            if let workspace {
                if let replacement { workspace.upsertPrompts([replacement]) }
                else { workspace.removePrompts(ids: [key], scope: scope) }
            } else {
                guard StoryHostPromptInjectionStore.replacePrompt(id: key, scope: scope, sessionID: sessionID,
                                                                   expected: current, with: replacement,
                                                                   defaults: defaults) else { return false }
            }
            entry.latest = replacement
        }
        entries[key] = entry
        return true
    }
}
