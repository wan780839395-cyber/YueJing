import Foundation
import ReaderDomain

/// A page may use an index to look up a message. Once a write leaves the page,
/// the stable identity and the side's previous value are both required.
struct StoryHostMessageWrite: Equatable, Sendable {
    let callID: String
    let turnID: UUID
    let isUser: Bool
    let swipe: Int
    let previous: Data
    let next: Data

    init?(_ row: [String: Any], callID: String? = nil) {
        guard let callID = callID ?? (row["callId"] as? String), !callID.isEmpty,
              let rawID = row["turn_id"] as? String, let turnID = UUID(uuidString: rawID),
              let isUser = row["is_user"] as? Bool,
              let swipe = row["swipe_id"] as? Int,
              let previous = Self.canonical(row["previous"]), let next = Self.canonical(row["variables"]) else { return nil }
        self.callID = callID
        self.turnID = turnID
        self.isUser = isUser
        self.swipe = swipe
        self.previous = previous
        self.next = next
    }

    private static func canonical(_ value: Any?) -> Data? {
        guard let object = value as? [String: Any], JSONSerialization.isValidJSONObject(object) else { return nil }
        return try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    fileprivate func valid(_ turn: StoryTurn) -> Bool {
        let text = isUser ? turn.userText : turn.assistantText
        return turn.id == turnID && turn.sequence > 0 && !turn.isSystem && !turn.isHearingProjection
            && text != nil && swipe == turn.messageSwipeIndex(isUser: isUser)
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

/// A reply can contain HTML even when no extension has been installed.
/// Its bridge may propose a change, but cannot silently edit saved history.
struct StoryInlineMessageChange: Equatable, Sendable {
    let sessionID: UUID
    let write: StoryHostMessageWrite

    init?(_ form: [String: Any], sessionID: UUID, mount: String) {
        guard form["mount"] as? String == mount,
              let write = StoryHostMessageWrite(form, callID: mount) else { return nil }
        self.sessionID = sessionID
        self.write = write
    }

    func original(in turns: [StoryTurn], session: StorySession) -> StoryTurn? {
        guard session.id == sessionID, let turn = turns.first(where: { $0.id == write.turnID }),
              write.valid(turn), !session.heardTurn(turn).isHearingProjection,
              turn.messageVariablesJSON(isUser: write.isUser) == write.previous else { return nil }
        return turn
    }

    @MainActor
    func reviewAndSave(service: LibraryService, liveOriginal: () -> StoryTurn?) async throws -> Bool {
        guard let original = liveOriginal() else { throw StoryTurnError.staleCount }
        if write.previous == write.next { return true }
        guard await confirm(original) else { return false }
        try Task.checkCancellation()
        guard liveOriginal() == original else { throw StoryTurnError.staleCount }
        let result = try await write.save(expected: original, sessionID: sessionID, service: service)
        if liveOriginal() == original {
            StoryHostLiveBridgeState.shared.publish(sessionID: sessionID, original: original, updated: result.turn)
        }
        guard result.saved else { throw StoryTurnError.staleCount }
        return true
    }

    @MainActor
    private func confirm(_ original: StoryTurn) async -> Bool {
        if StoryTavernOpenPermissions.isEnabled() {
            return !Task.isCancelled
        }
        let ticket = UUID()
        let side = write.isUser ? "玩家发言（同一发言的候选共用）" : "当前回复"
        let before = String(decoding: write.previous, as: UTF8.self)
        let after = String(decoding: write.next, as: UTF8.self)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(returning: false); return }
                StoryHostPopupCenter.shared.enqueue(.init(
                    id: ticket, sessionID: sessionID, presentWhenInteractive: false,
                    title: "允许卡片修改楼层变量？",
                    message: "第 \(original.sequence) 幕 · \(side)\n只改这条消息的变量，保留正文和本局变量。\n\n原值\n\(before)\n\n改为\n\(after)",
                    kind: .transcript, defaultInput: "", okTitle: "允许本次修改", cancelTitle: "不修改"
                ) { accepted, _ in continuation.resume(returning: accepted) })
            }
        } onCancel: {
            Task { @MainActor in StoryHostPopupCenter.shared.cancelRequest(ticket) }
        }
    }
}

@MainActor
protocol StoryHostTurnConsumer: AnyObject {
    func receiveHostEdit(_ edit: StoryHostLiveBridgeState.Edit)
}
