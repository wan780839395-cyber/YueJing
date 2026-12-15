import Foundation

/// All browser bridges share a zero-based message index. A stored turn can yield
/// zero, one or two messages. Local notes and hidden envelopes never cross it.
public struct StoryTavernChatProjection: Equatable, Sendable {
    public let name1: String
    public let name2: String
    /// Native page identity only. Never reveal other members' rules to JS.
    public let hearingScopeKey: String?
    public let allowsSharing: Bool
    private let turns: [StoryTurn]
    private let readOnlySequences: Set<Int>

    public init(turns: [StoryTurn], name1: String, name2: String, hearingScopeKey: String? = nil,
                allowsSharing: Bool = true) {
        self.turns = allowsSharing ? turns : []
        self.allowsSharing = allowsSharing
        self.name1 = name1
        self.name2 = name2
        self.hearingScopeKey = hearingScopeKey
        readOnlySequences = Set(turns.lazy.filter(\.isHearingProjection).map(\.sequence))
    }

    /// A card still renders the player's original HTML. Do not let a card
    /// sourced from an unheard or paraphrased line send that HTML to a member.
    public func allowsCardBridge(sequence: Int) -> Bool {
        allowsSharing && !readOnlySequences.contains(sequence)
    }

    public static func scopeKey(session: StorySession, turns: [StoryTurn]) -> String? {
        let rules = session.hearingScopeKey(in: turns)
        guard session.speakerID != nil || rules != nil else { return nil }
        return (session.speakerID?.uuidString ?? "") + ":" + (rules ?? "")
    }

    /// Keep the original projection below for player-facing JSONL exports.
    public static func heardIncludingOpening(_ turns: [StoryTurn], session: StorySession) -> [StoryTurn] {
        includingOpening(session.heardTurns(turns), session: session)
    }

    /// Never pass a synthetic copy to CAS or let scripts address an omitted
    /// side by guessing a UUID. The entire affected turn becomes read-only.
    public static func editableOriginals(_ turns: [StoryTurn], session: StorySession) -> [UUID: StoryTurn] {
        var result: [UUID: StoryTurn] = [:]
        for turn in turns where !turn.isSystem && !turn.isHearingProjection && turn.sequence > 0 {
            guard !session.heardTurn(turn).isHearingProjection else { continue }
            result[turn.id] = turn
        }
        return result
    }

    /// The session greeting occupies the same zero-based position in the
    /// browser, JSONL and the prompt. Never persist this synthetic turn.
    public static func includingOpening(_ turns: [StoryTurn], session: StorySession) -> [StoryTurn] {
        guard turns.first?.sequence != 0, let opening = session.displayOpening,
              opening.contains(where: { !$0.isWhitespace }) else { return turns }
        let envelope = StoryMessageEnvelope(kind: .assistant, speaker: session.openingSpeakerName,
                                            speakerID: session.profile?.cast?.openingSpeakerID, timestamp: session.createdAt)
        let greeting = StoryTurn(id: session.id, sequence: 0, action: "", narration: opening, envelope: envelope)
        return [greeting] + turns
    }

    public static func lastMessageID(in turns: [StoryTurn]) -> Int {
        messageCount(in: turns) - 1
    }

    // A missing side is nil. A present side can have only an attachment, or
    // blank text and swipe metadata. It still owns a slot in chat and macros.
    static func messageCount(in turns: some Sequence<StoryTurn>) -> Int {
        turns.reduce(0) { $0 + visibleCount($1) }
    }

    public static func messageID(for id: UUID, in turns: [StoryTurn], isUser: Bool) -> Int? {
        var next = 0
        for turn in turns where !turn.isSystem {
            if turn.id == id {
                if isUser { return turn.userText != nil ? next : nil }
                guard turn.assistantText != nil else { return nil }
                return turn.userText != nil ? next + 1 : next
            }
            next += visibleCount(turn)
        }
        return nil
    }

    public static func json(turns: [StoryTurn], name1: String, name2: String, rangeSpec: String? = nil) -> String {
        encode(turns: turns, name1: name1, name2: name2, rangeSpec: rangeSpec) { _, _ in }
    }

    private static func encode(turns: [StoryTurn], name1: String, name2: String, rangeSpec: String?,
                               assistantRow: (Int, Int) -> Void) -> String {
        let count = lastMessageID(in: turns) + 1
        guard let selected = range(rangeSpec, count: count) else { return "[]" }
        var rows = [[String: Any]]()
        let formatter = ISO8601DateFormatter()
        var next = 0
        for turn in turns where !turn.isSystem {
            if next > selected.upperBound { break }
            func append(_ text: String?, name: String, user: Bool) {
                guard let text else { return }
                defer { next += 1 }
                guard selected.contains(next) else { return }
                let readOnly = turn.isHearingProjection
                let envelope = readOnly ? nil : turn.envelope
                let raw = user ? envelope?.originalUser : envelope?.originalReply
                let fields = (try? StoryChatJSONL.object(raw)) ?? [:]
                var extra = StoryTavernHostData.sanitized(fields["extra"] as? [String: Any] ?? [:])
                if !readOnly, !user, let model = turn.modelName { extra["model"] = model }
                if turn.messageKind == .narrator { extra["type"] = "narrator" }
                if turn.messageKind == .ooc { extra["type"] = "ooc" }
                var row: [String: Any] = [
                    "id": next, "message_id": next, "turn_id": turn.id.uuidString, "sequence": turn.sequence,
                    "name": name, "role": user ? "user" : "assistant", "is_user": user, "is_system": false,
                    "mes": text, "message": text, "action": turn.userText ?? "",
                    "data": readOnly ? [String: Any]() : turn.messageVariables(isUser: user),
                    "swipe_id": user ? 0 : (envelope?.swipeIndex ?? 0),
                    "extra": extra
                ]
                if readOnly { row["is_hearing_projection"] = true }
                if !user, let speaker = envelope?.speakerID { row["original_avatar"] = speaker.uuidString + ".png" }
                if let date = fields["send_date"], date is String || date is NSNumber { row["send_date"] = date }
                else if let timestamp = envelope?.timestamp { row["send_date"] = formatter.string(from: timestamp) }
                if !user { assistantRow(turn.sequence, next) }
                rows.append(row)
            }
            append(turn.userText, name: turn.playerName ?? name1, user: true)
            append(turn.assistantText, name: turn.speakerName ?? name2, user: false)
        }
        guard let data = try? JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys]) else { return "[]" }
        return String(decoding: data, as: UTF8.self).replacingOccurrences(of: "<", with: "\\u003c")
    }

    /// One immutable, already filtered transcript can serve several inline
    /// pages. Index the actual assistant rows so omitted sides consume no ID.
    public struct PreparedContext: Sendable {
        fileprivate let name1: String
        fileprivate let name2: String
        fileprivate let messages: String
        fileprivate let assistantIDs: [Int: Int]

        public func contextJSON(sequence: Int) -> String {
            let info: [String: Any] = ["name1": name1, "name2": name2, "current": assistantIDs[sequence] ?? -1]
            guard let data = try? JSONSerialization.data(withJSONObject: info, options: [.sortedKeys]) else { return "{}" }
            let metadata = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "<", with: "\\u003c")
            return "\(metadata.dropLast()),\"chat\":\(messages)}"
        }
    }

    public func preparedContext() -> PreparedContext {
        var ids: [Int: Int] = [:]
        let messages = Self.encode(turns: turns, name1: name1, name2: name2, rangeSpec: nil) { sequence, index in
            if ids[sequence] == nil { ids[sequence] = index }
        }
        return PreparedContext(name1: name1, name2: name2, messages: messages, assistantIDs: ids)
    }

    public func contextJSON(sequence: Int) -> String {
        preparedContext().contextJSON(sequence: sequence)
    }

    private static func range(_ spec: String?, count: Int) -> ClosedRange<Int>? {
        guard count > 0 else { return nil }
        let input = spec?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if input.isEmpty || input == "*" { return 0...(count - 1) }
        func index(_ raw: String) -> Int? {
            let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if token.lowercased() == "last" { return count - 1 }
            guard let value = Int(token) else { return nil }
            return value < 0 ? count + value : value
        }
        if let exact = index(input) { return (0..<count).contains(exact) ? exact...exact : nil }
        guard let divider = input.dropFirst().firstIndex(of: "-"),
              let first = index(String(input[..<divider])), let last = index(String(input[input.index(after: divider)...])) else {
            return nil
        }
        let start = max(first, 0), end = min(last, count - 1)
        return start <= end ? start...end : nil
    }

    private static func visibleCount(_ turn: StoryTurn) -> Int {
        guard !turn.isSystem else { return 0 }
        return (turn.userText == nil ? 0 : 1) + (turn.assistantText == nil ? 0 : 1)
    }
}
