import Foundation
import GRDB

/// A browser can own arbitrary JSON fields on a chat. The raw input header
/// and the extension's current view have different lifetimes. A nil override
/// inherits the imported fields; an explicit {} means the fields were cleared.
public struct StoryTavernChatMetadata: Sendable, Equatable {
    public let sessionID: UUID
    public let tipID: UUID?
    public let json: Data

    private typealias Object = [String: Any]

    private static func visible(_ values: Object) -> Object {
        // Variables, book bindings and the first included message have dedicated
        // owners. The original header is carried through JSONL separately.
        let managed: Set<String> = ["variables", "world_info", "lastInContextMessageId", "integrity",
                                    "__proto__", "constructor", "prototype"]
        return StoryTavernHostData.sanitized(values.filter { !managed.contains($0.key) })
    }

    func replacing(with bytes: Data) throws -> Self {
        guard let object = try? JSONSerialization.jsonObject(with: bytes) as? Object else { throw StoryTurnError.invalidAction }
        let data = try StoryChatJSONL.bytes(Self.visible(object))
        return Self(sessionID: sessionID, tipID: tipID, json: data)
    }

    static func fetch(_ id: UUID, prefix: StoryTimelineState? = nil, through cutoff: Int? = nil,
                      in db: Database) throws -> Self {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT chatHeader,browserMetadata,(SELECT t.id FROM storyTurns t
                WHERE t.sessionID=s.id AND t.sequence<=COALESCE(?,t.sequence)
                ORDER BY t.sequence DESC LIMIT 1) AS tipID
            FROM storySessions s WHERE s.id=?
            """, arguments: [cutoff, id.uuidString]) else { throw StoryTurnError.unavailableSession }
        let tip: String? = row["tipID"]
        let snapshot: Data?
        if let prefix { snapshot = prefix.browserMetadata }
        else { snapshot = row["browserMetadata"] }
        let json: Data
        if let snapshot {
            json = snapshot
        } else {
            let header = try StoryChatJSONL.object(row["chatHeader"] as Data?)
            json = try StoryChatJSONL.bytes(visible(header["chat_metadata"] as? Object ?? [:]))
        }
        return .init(sessionID: id, tipID: tip.flatMap { UUID(uuidString: $0) }, json: json)
    }

    static func store(_ snapshot: Data?, sessionID: UUID, in db: Database) throws {
        try db.execute(sql: "UPDATE storySessions SET browserMetadata=? WHERE id=?",
                       arguments: [snapshot, sessionID.uuidString])
        guard db.changesCount == 1 else { throw StoryTurnError.unavailableSession }
    }

    /// Preserve unexposed header keys and unchanged data types. In particular a
    /// save of note_prompt may not rewrite an unrecognized author's extension.
    static func exporting(_ original: [String: Any], updates: Data?) throws -> [String: Any] {
        guard let updates else { return original }
        let current = visible(try StoryChatJSONL.object(updates))
        func merge(_ raw: Object, previous: Object, latest: Object) -> Object {
            var result = raw
            for key in previous.keys where latest[key] == nil { result.removeValue(forKey: key) }
            for (key, value) in latest {
                if let stored = raw[key] as? Object, let before = previous[key] as? Object, let next = value as? Object {
                    result[key] = merge(stored, previous: before, latest: next)
                } else if let prior = previous[key], StoryChatJSONL.variableText(prior) == StoryChatJSONL.variableText(value),
                          (prior is String) == (value is String) {
                    continue
                } else { result[key] = value }
            }
            return result
        }
        return merge(original, previous: visible(original), latest: current)
    }
}
