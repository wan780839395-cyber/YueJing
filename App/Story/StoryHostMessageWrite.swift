import Foundation
import ReaderDomain

/// A page may use an index to look up a message. Once a write leaves the page,
/// the stable identity and the side's previous value are both required.
struct StoryHostMessageWrite: Sendable {
    let callID: String
    let turnID: UUID
    let isUser: Bool
    let previous: Data
    let next: Data

    init?(_ row: [String: Any]) {
        guard let callID = row["callId"] as? String, !callID.isEmpty,
              let rawID = row["turn_id"] as? String, let turnID = UUID(uuidString: rawID),
              let isUser = row["is_user"] as? Bool,
              let previous = Self.canonical(row["previous"]), let next = Self.canonical(row["variables"]) else { return nil }
        self.callID = callID
        self.turnID = turnID
        self.isUser = isUser
        self.previous = previous
        self.next = next
    }

    private static func canonical(_ value: Any?) -> Data? {
        guard let object = value as? [String: Any], JSONSerialization.isValidJSONObject(object) else { return nil }
        return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    private func valid(_ turn: StoryTurn) -> Bool {
        let text = isUser ? turn.userText : turn.assistantText
        return turn.id == turnID && turn.sequence > 0 && !turn.isSystem && !turn.isHearingProjection
            && text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    /// Called inside the surface's text-edit queue. Read the current expected
    /// turn there, after any earlier edit to the same turn's opposite side.
    func save(expected: StoryTurn, sessionID: UUID, service: LibraryService) async throws -> (turn: StoryTurn, saved: Bool) {
        try Task.checkCancellation()
        guard valid(expected) else { throw StoryTurnError.staleCount }
        let current = expected.messageVariablesJSON(isUser: isUser)
        if current == next { return (expected, true) }
        guard current == previous else { throw StoryTurnError.staleCount }
        do {
            let updated = try await service.replaceStoryMessageVariables(
                sessionID: sessionID, expected: expected, isUser: isUser, variablesJSON: next
            )
            return (updated, true)
        } catch StoryTurnError.staleCount {
            // A different surface committed first. Refresh this ID only, without
            // replaying the script's changes over the other writer.
            try Task.checkCancellation()
            let turns = try await service.store.storyTurns(sessionID: sessionID)
            guard let current = turns.first(where: valid) else { throw StoryTurnError.staleCount }
            return (current, false)
        }
    }

    func reply(current: StoryTurn?, saved: Bool) -> String {
        let data = current.flatMap { valid($0) ? $0.messageVariables(isUser: isUser) : nil } ?? [:]
        return StoryTavernBrowserRuntime.payload(["saved": saved, "data": data] as [String: Any])
    }
}

@MainActor
protocol StoryHostTurnConsumer: AnyObject {
    func receiveHostEdit(_ edit: StoryHostLiveBridgeState.Edit)
}
