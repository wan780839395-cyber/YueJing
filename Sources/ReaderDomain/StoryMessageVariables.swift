import Foundation
import GRDB

extension StoryTurn {
    /// The player's side is shared. Only the selected, visible reply owns a swipe.
    public func messageSwipeIndex(isUser: Bool) -> Int {
        isUser || isHearingProjection ? 0 : (envelope?.swipeIndex ?? 0)
    }

    /// JSON bytes cross actor boundaries. The decoded dictionary is a local
    /// snapshot for a web host or the inspector, never a reference to live state.
    public func messageVariablesJSON(isUser: Bool) -> Data {
        guard !isSystem, let envelope,
              let bytes = isUser ? envelope.userVariables : envelope.replyVariables,
              (try? JSONSerialization.jsonObject(with: bytes)) is [String: Any] else {
            return Data("{}".utf8)
        }
        return bytes
    }

    public func messageVariables(isUser: Bool) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: messageVariablesJSON(isUser: isUser))) as? [String: Any] ?? [:]
    }

    /// Alternate replies to the same physical user row share its dictionary.
    /// Rewritten actions belong to distinct rows even at the same sequence.
    func sharesPlayerMessage(with other: StoryTurn) -> Bool {
        guard messageKind == .pair, other.messageKind == .pair, sequence == other.sequence,
              action.utf8.elementsEqual(other.action.utf8),
              envelope?.originalUser == other.envelope?.originalUser else { return false }
        return playerName == other.playerName || playerName == nil || other.playerName == nil
    }

    func replacingMessageVariables(isUser: Bool, bytes: Data) throws -> Self {
        guard !isSystem, sequence > 0, (isUser ? userText : assistantText) != nil,
              let object = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any]
        else { throw StoryTurnError.invalidAction }
        let canonical = try StoryChatJSONL.bytes(object)
        guard canonical != messageVariablesJSON(isUser: isUser) else { return self }
        var info = envelope ?? StoryMessageEnvelope(kind: messageKind)
        if isUser { info.userVariables = canonical } else { info.replyVariables = canonical }
        return Self(id: id, sequence: sequence, action: action, narration: narration, modelName: modelName, envelope: info)
    }
}

enum StoryMessageVariableRows {
    /// An edit does not change any candidate's reply text or evidence.
    /// The normal history trigger invalidates older previews.
    static func replace(sessionID: UUID, expected: StoryTurn, isUser: Bool, bytes: Data, in db: Database) throws -> StoryTurn {
        let live = try LibraryStore.savedTurn(sessionID: sessionID, turnID: expected.id, in: db)
        guard live == expected else { throw StoryTurnError.staleCount }
        let updated = try live.replacingMessageVariables(isUser: isUser, bytes: bytes)
        if updated == live { return live }
        guard let envelope = updated.envelope else { throw StoryTurnError.storage }
        let data = try JSONEncoder().encode(envelope)
        let changed = try StoryAutomaticRows.updatingMetadata(sessionID:sessionID, from:live.sequence, in:db) {
            try db.execute(sql: """
                UPDATE storyTurns SET messageJSON=? WHERE sessionID=? AND id=? AND sequence=?
                """, arguments: [data, sessionID.uuidString, live.id.uuidString, live.sequence])
        }
        guard changed else { throw StoryTurnError.staleCount }
        if isUser { try sharePlayerVariables(bytes, from: live, sessionID: sessionID, in: db) }
        try Task.checkCancellation()
        return updated
    }

    /// Run within the writer transaction, after a rerolled tip has joined the
    /// inactive choices. A rewritten action at this sequence owns its own data.
    static func sharePlayerVariables(_ bytes: Data, from live: StoryTurn, sessionID: UUID, in db: Database) throws {
        guard live.messageKind == .pair else { return }
        for (slot, original) in try StoryReplyRows.alternatives(live.sequence, sessionID: sessionID, in: db)
            where live.sharesPlayerMessage(with: original.turn) {
            try Task.checkCancellation()
            var archive = original
            archive.turn = try archive.turn.replacingMessageVariables(isUser: true, bytes: bytes)
            guard archive.turn != original.turn else { continue }
            let payload = try JSONEncoder().encode(archive)
            try db.execute(sql: "UPDATE storyReplyChoices SET payload=? WHERE sessionID=? AND sequence=? AND ordinal=?",
                           arguments: [payload, sessionID.uuidString, live.sequence, slot])
            guard db.changesCount == 1 else { throw StoryTurnError.staleCount }
        }
    }
}

public extension LibraryService {
    func replaceStoryMessageVariables(sessionID: UUID, expected: StoryTurn, isUser: Bool,
                                      variablesJSON: Data) async throws -> StoryTurn {
        try Task.checkCancellation()
        return try await store.replaceStoryMessageVariables(sessionID: sessionID, expected: expected, isUser: isUser,
                                                             variablesJSON: variablesJSON)
    }
}
