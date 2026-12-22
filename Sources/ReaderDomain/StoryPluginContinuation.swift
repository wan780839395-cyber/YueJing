import Foundation

/// A page may supply a revised last reply (for example, an inline dice
/// result). The original stays in the database through review and transport.
/// The revised text becomes part of the selected reply only at the same
/// commit as the generated suffix.
public struct StoryPluginContinuation: Sendable {
    let sessionID: UUID
    let original: StoryTurn
    public let projected: StoryTurn
    public let review: String?

    public init(session: StorySession, last: StoryTurn, proposed: String?) throws {
        guard last.canContinueReply, !last.isHearingProjection,
              !session.heardTurn(last).isHearingProjection,
              last.speakerID == nil || last.speakerID == session.speakerID else {
            throw StoryTurnError.staleCount
        }
        sessionID = session.id
        original = last
        guard let proposed else {
            projected = last
            review = nil
            return
        }
        struct Edit: Decodable {
            let turn: UUID
            let swipe: Int
            let previous: String
            let text: String
            let extra: String
        }
        let edit = try JSONDecoder().decode(Edit.self, from: Data(proposed.utf8))
        guard edit.turn == last.id, edit.swipe == (last.envelope?.swipeIndex ?? 0),
              edit.previous.utf8.elementsEqual(last.narration.utf8) else { throw StoryTurnError.staleCount }
        guard !edit.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw StoryTurnError.invalidAction }
        let update = try StoryChatJSONL.object(Data(edit.extra.utf8))
        let change = try StoryPluginReplyFields(turn: last, user: false, submitting: update)
        var envelope = try change.applying(to: last)
        envelope.pluginAuthored = nil
        projected = StoryTurn(id: last.id, sequence: last.sequence, action: last.action, narration: edit.text,
                              modelName: last.modelName, envelope: envelope)
        var sections: [String] = []
        if !edit.text.utf8.elementsEqual(last.narration.utf8) {
            sections.append("原句\n" + last.narration + "\n\n将从这里续写\n" + edit.text)
        }
        if let details = change.review { sections.append(details) }
        review = sections.isEmpty ? nil : sections.joined(separator: "\n\n")
    }

    public func projecting(_ turns: [StoryTurn], in session: StorySession) throws -> [StoryTurn] {
        guard session.id == sessionID, turns.last == original,
              !session.heardTurn(original).isHearingProjection,
              original.speakerID == nil || original.speakerID == session.speakerID else { throw StoryTurnError.staleCount }
        var result = turns
        result[result.count - 1] = projected
        return result
    }
}

/// Merge only the speaker-visible fields that actually changed. Preserve
/// private imported subtrees, the role, origin and per-swipe metadata.
struct StoryPluginReplyFields {
    private typealias Object = [String: Any]
    private let user: Bool
    private let upserts: Object
    private let removals: Set<String>
    let review: String?

    init(turn: StoryTurn, user: Bool, submitting proposed: [String: Any]) throws {
        guard !turn.isSystem, !turn.isHearingProjection else { throw StoryTurnError.staleCount }
        let json = StoryTavernChatProjection.json(turns: [turn], name1: "", name2: "")
        guard let visible = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [Object],
              let row = visible.last(where: { ($0["is_user"] as? Bool) == user }),
              let old = row["extra"] as? Object,
              try StoryChatJSONL.bytes(proposed) == StoryChatJSONL.bytes(StoryTavernHostData.sanitized(proposed)) else {
            throw StoryTurnError.invalidAction
        }
        self.user = user
        var changed: Object = [:]
        var before: Object = [:]
        var removed = Set<String>()
        for key in Set(old.keys).union(proposed.keys) {
            if let a = old[key], let b = proposed[key],
               try StoryChatJSONL.bytes(["item": a]) == StoryChatJSONL.bytes(["item": b]) { continue }
            guard key != "model", key != "type" else { throw StoryTurnError.invalidAction }
            before[key] = old[key]
            if let new = proposed[key] { changed[key] = new }
            else { removed.insert(key) }
        }
        upserts = changed
        removals = removed
        if changed.isEmpty && removed.isEmpty {
            review = nil
        } else {
            let a = String(decoding: try StoryChatJSONL.bytes(before), as: UTF8.self)
            let b = String(decoding: try StoryChatJSONL.bytes(changed), as: UTF8.self)
            review = "附加字段变更前\n" + a + "\n\n变更后\n" + b
        }
    }

    private func replacing(in bytes: Data?, preservingOpaqueSlot: Bool = false) throws -> Data? {
        guard review != nil else { return bytes }
        var raw: Object
        if preservingOpaqueSlot, let bytes {
            // A valid non-object swipe_info item belongs to the author. The
            // active reply holds the edit. Corrupt JSON still fails the edit.
            guard let row = try JSONSerialization.jsonObject(with: bytes, options: [.fragmentsAllowed]) as? Object
            else { return bytes }
            raw = row
        } else {
            raw = try StoryChatJSONL.object(bytes)
        }
        guard raw["extra"] == nil || raw["extra"] is Object else { throw StoryTurnError.invalidAction }
        var fields = raw["extra"] as? Object ?? [:]
        let publicFields = StoryTavernHostData.sanitized(fields)
        for key in Set(upserts.keys).union(removals) {
            // An extension cannot replace a dictionary that contains a
            // credential or other field deliberately absent from its view.
            if let original = fields[key] {
                guard let visible = publicFields[key],
                      try StoryChatJSONL.bytes(["item": original]) == StoryChatJSONL.bytes(["item": visible]) else {
                    throw StoryTurnError.invalidAction
                }
            }
            fields[key] = upserts[key]
        }
        raw["extra"] = fields
        return try StoryChatJSONL.bytes(raw)
    }

    func applying(to turn: StoryTurn) throws -> StoryMessageEnvelope {
        var envelope = turn.envelope ?? StoryMessageEnvelope(kind: turn.messageKind)
        if user {
            envelope.originalUser = try replacing(in: envelope.originalUser)
        } else {
            envelope.originalReply = try replacing(in: envelope.originalReply)
            if let swipe = envelope.originalSwipe {
                envelope.originalSwipe = try replacing(in: swipe, preservingOpaqueSlot: true)
            }
        }
        return envelope
    }
}
