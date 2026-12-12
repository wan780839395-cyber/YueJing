import CryptoKit
import Foundation

/// Browser scripts may only inspect sets the player has explicitly shared in
/// this chat. Grants are tied to this ordered version, never to a name alone.
public enum StoryQuickReplySharing {
    private struct Version: Encodable {
        let id: UUID
        let definition: StoryQuickReplyDefinition
        let label: String
    }

    private static func key(_ id: UUID) -> String { "story.tavern.quickReply.host." + id.uuidString }

    private static func grants(_ id: UUID, _ defaults: UserDefaults) -> [String: String] {
        defaults.dictionary(forKey: key(id)) as? [String: String] ?? [:]
    }

    private static func digest(_ items: [StoryQuickAction]) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let values = items.compactMap { action in
            action.quickReply.map { Version(id: action.id, definition: $0, label: $0.label ?? action.title) }
        }
        guard !values.isEmpty else { throw StoryGenerationError.unsupported }
        return Data(SHA256.hash(data: try encoder.encode(values))).base64EncodedString()
    }

    public static func shared(_ library: [StoryQuickAction], sessionID: UUID,
                              defaults: UserDefaults = .standard) -> Set<String> {
        let allowed = grants(sessionID, defaults)
        guard !allowed.isEmpty else { return [] }
        let groups = Dictionary(grouping: library, by: { $0.quickReply?.setName })
        return Set(allowed.compactMap { name, hash in
            guard let items = groups[name], (try? digest(items)) == hash else { return nil }
            return name
        })
    }

    @MainActor
    public static func set(_ name: String, enabled: Bool, sessionID: UUID, reviewed: [StoryQuickAction],
                           current: [StoryQuickAction], defaults: UserDefaults = .standard) throws {
        var values = grants(sessionID, defaults)
        if enabled {
            let stamp = try digest(reviewed.filter { $0.quickReply?.setName == name })
            guard stamp == (try? digest(current.filter { $0.quickReply?.setName == name })) else {
                throw StoryTurnError.staleCount
            }
            values[name] = stamp
        } else { values[name] = nil }
        if values.isEmpty { clear(sessionID: sessionID, defaults: defaults) }
        else { defaults.set(values, forKey: key(sessionID)) }
    }

    static func clear(sessionID: UUID, defaults: UserDefaults) {
        defaults.removeObject(forKey: key(sessionID))
    }

    /// Do not send unknown source fields, raw JSON, consent preferences or
    /// inactive sets. Addressing keeps original /qr slots, including gaps.
    public static func catalog(for session: StorySession, library: [StoryQuickAction],
                               defaults: UserDefaults = .standard) throws -> Data {
        let names = shared(library, sessionID: session.id, defaults: defaults)
        guard !names.isEmpty else { return Data("[]".utf8) }
        let active = StoryQuickReplySetStore.load(for: session, defaults: defaults).resolving(library)
            .filter { $0.isActive && $0.quickReply != nil }
        let groups = Dictionary(grouping: active, by: { $0.quickReply?.setName })
        var labels = Set<String>(), offset = 0, seen = Set<String>()
        var rows: [[String: Any]] = []
        for item in active {
            guard let name = item.quickReply?.setName, seen.insert(name).inserted, let buttons = groups[name] else { continue }
            let scopes = item.activeSetScopes ?? []
            let indexed = scopes.contains(.global) || scopes.contains(.chat)
            let ids: [Int]
            if names.contains(name) {
                let archive = try StoryQuickAction.exportQuickReplySet(name, from: buttons, as: "host")
                let fields = try StoryChatJSONL.object(archive.data)
                guard let exported = fields["qrList"] as? [[String: Any]] else { throw StoryGenerationError.unsupported }
                ids = exported.compactMap { $0["id"] as? Int }
                guard ids.count == buttons.count else { throw StoryGenerationError.unsupported }
            } else { ids = [] }
            for (index, action) in buttons.enumerated() {
                defer { if indexed { offset += 1 } }
                guard let qr = action.quickReply else { continue }
                let label = qr.label ?? action.title
                let first = labels.insert(label).inserted
                guard names.contains(name) else { continue }
                var row: [String: Any] = [
                    "id": ids[index], "label": label, "message": qr.message, "isHidden": qr.hidden,
                    "set": name, "scopes": scopes.map(\.rawValue), "preferred": first,
                    "disableSend": qr.disableSend, "injectInput": qr.injectInput, "placeBeforeInput": qr.placeBeforeInput
                ]
                if indexed { row["index"] = offset }
                rows.append(row)
            }
        }
        return try JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys])
    }
}
