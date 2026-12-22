import CryptoKit
import Foundation

public enum StoryChatExportMode: Sendable {
    case complete
    case visibleDialogue
    case withHearing
}

/// A normal swipe shares the user row. A rewritten action can differ from it.
/// The physical user and assistant rows always describe the selected candidate.
/// Older readers can ignore this optional field and still open the same chat.
struct StoryChatSwipeContext: Sendable {
    typealias Object = [String: Any]
    static let key = "yuejing_swipe_context_v1"
    let kind: StoryMessageKind
    let speaker: String
    let player: String?
    let action: String
    let originalUser: Data?
    let userVariables: Data?
    var swipeFields: Data?

    static func encode(_ candidates: [(Int, StoryTurn)], selected: Int, session: StorySession,
                       textOnly: Bool = false, separateFields: [Int: Object] = [:]) throws -> Object {
        guard let tip = candidates.first(where: { $0.0 == selected })?.1, textOnly || !tip.isSystem else { return [:] }
        var variants: Object = [:]
        for (index, element) in candidates.enumerated() {
            let (slot, turn) = element
            guard slot != selected, textOnly || !turn.isSystem,
                  turn.messageKind == .pair || turn.messageKind == .assistant || turn.messageKind == .narrator else { continue }
            let anotherPlayer = turn.userText != nil && !turn.sharesPlayerMessage(with: tip)
            let fields = textOnly ? nil : separateFields[index]
            guard fields != nil || anotherPlayer || turn.messageKind != tip.messageKind || turn.speakerName != tip.speakerName else { continue }
            var row: Object = [
                "kind": turn.messageKind.rawValue, "speaker": turn.speakerName ?? session.characterName,
                "sha256": fingerprint(turn.narration)
            ]
            row["swipe_fields"] = fields
            if let action = turn.userText {
                var user = try StoryChatJSONL.object(textOnly ? nil : turn.envelope?.originalUser)
                user["name"] = turn.playerName ?? session.playerName
                user["mes"] = action
                user["is_user"] = true
                user["is_system"] = false
                if !textOnly, let bytes = turn.envelope?.userVariables {
                    var values = user["variables"] as? [Any] ?? []
                    let first = try JSONSerialization.jsonObject(with: bytes, options: [.fragmentsAllowed])
                    if values.isEmpty { values.append(first) } else { values[0] = first }
                    user["variables"] = values
                }
                row["user"] = user
                if !anotherPlayer { row["shares_user"] = true }
            }
            variants[String(index)] = row
        }
        return variants
    }

    static func decode(_ raw: Any?, swipes: [String], selected: Int) throws -> [Int: Self] {
        guard let rows = raw as? Object else { return [:] }
        var result: [Int: Self] = [:]
        for (key, item) in rows {
            guard let index = Int(key), key == String(index), index != selected, swipes.indices.contains(index),
                  let row = item as? Object, row["sha256"] as? String == fingerprint(swipes[index]),
                  let name = row["speaker"] as? String, let type = row["kind"] as? String,
                  let kind = StoryMessageKind(rawValue: type) else { continue }
            if kind == .pair {
                guard let user = row["user"] as? Object, let player = user["name"] as? String,
                      let action = user["mes"] as? String else { continue }
                let raw = (user["variables"] as? [Any])?.first
                let variables = try raw.map { try JSONSerialization.data(withJSONObject: $0, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]) }
                let shares = row["shares_user"] as? Bool == true
                result[index] = .init(kind: .pair, speaker: name, player: player, action: action,
                                      originalUser: shares ? nil : try StoryChatJSONL.bytes(user), userVariables: variables)
            } else if kind == .assistant || kind == .narrator {
                result[index] = .init(kind: kind, speaker: name, player: nil, action: "", originalUser: nil, userVariables: nil)
            }
            if let fields = row["swipe_fields"] as? Object {
                result[index]?.swipeFields = try StoryChatJSONL.bytes(fields.filter { StoryChatJSONL.swipeFields.contains($0.key) })
            }
        }
        return result
    }

    private static func fingerprint(_ text: String) -> String {
        Data(SHA256.hash(data: Data(text.utf8))).base64EncodedString()
    }
}
