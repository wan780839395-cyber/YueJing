import Foundation
import GRDB

/// All three edits create a new playable branch. Reading a past turn is a
/// navigation-only action and must never enter this path.
public enum StoryTurnBranchAction: String, Sendable, Equatable {
    case deleteOnly, deleteThroughLatest, continueFromHere
}

/// Edit the order of individual messages without mutating an existing timeline.
/// IDs refer to a turn and a side, never to caller-provided text or a speaker.
public struct StoryTranscriptPlan: Sendable {
    public struct Line: Identifiable, Equatable, Sendable {
        public struct ID: Hashable, Sendable {
            let turn: UUID
            let user: Bool
        }
        public let id: ID
        public let turn: StoryTurn
        public let isUser: Bool
        public var excluded: Bool

        public var text: String { isUser ? turn.action : turn.narration }
        public func byline(in session: StorySession) -> String {
            if isUser { return turn.playerName ?? session.playerName }
            if turn.messageKind == .system { return turn.speakerName ?? "本地备注" }
            if turn.messageKind == .narrator { return "旁白" }
            return turn.speakerName ?? session.characterName
        }
        init(_ turn: StoryTurn, user: Bool) {
            self.turn = turn
            self.id = ID(turn: turn.id, user: user)
            self.isUser = user
            self.excluded = turn.isSystem
        }
    }

    struct Slot {
        let turn: StoryTurn
        let user: Bool
        let reply: Bool
        let excluded: Bool
    }

    let session: StorySession
    let revision: Int
    let turns: [StoryTurn]
    let original: [Line]
    public var lines: [Line]
    private var retainedProseOnly = false

    init(session: StorySession, history: (turns: [StoryTurn], revision: Int)) {
        self.session = session
        self.revision = history.revision
        self.turns = history.turns
        var list: [Line] = []
        for turn in history.turns {
            if turn.userText != nil { list.append(Line(turn, user: true)) }
            if turn.assistantText != nil { list.append(Line(turn, user: false)) }
        }
        original = list
        lines = list
    }

    /// The confirmation belongs to a saved turn, including both sides of a pair.
    /// A swipe, same-length edit or a switch to another branch must invalidate it.
    init(applying action: StoryTurnBranchAction, to target: StoryTurn, in session: StorySession,
         expectedTurns: [StoryTurn], history: (turns: [StoryTurn], revision: Int)) throws {
        func matches(_ lhs: StoryTurn, _ rhs: StoryTurn) -> Bool {
            lhs == rhs && lhs.action.utf8.elementsEqual(rhs.action.utf8)
                && lhs.narration.utf8.elementsEqual(rhs.narration.utf8)
        }
        guard target.sequence > 0, target.sequence <= history.turns.count,
              matches(history.turns[target.sequence - 1], target),
              history.turns.elementsEqual(expectedTurns, by: matches) else { throw StoryTurnError.staleCount }
        self.init(session: session, history: history)
        switch action {
        case .deleteOnly:
            lines.removeAll { $0.turn.id == target.id }
            retainedProseOnly = true
        case .deleteThroughLatest:
            lines.removeAll { $0.turn.sequence >= target.sequence }
        case .continueFromHere:
            lines.removeAll { $0.turn.sequence > target.sequence }
        }
    }

    public var hasChanges: Bool { lines != original }
    public var excludedCount: Int { lines.filter(\.excluded).count }
    public var removedCount: Int { original.count - lines.count }
    public var prefix: Int {
        var next = 0
        for turn in turns {
            let count = turn.messageKind == .pair ? 2 : 1
            for _ in 0..<count {
                guard next < lines.count, lines[next] == original[next] else { return turn.sequence - 1 }
                next += 1
            }
        }
        return turns.count
    }
    public mutating func reset() { lines = original }

    /// Preserve pairs that were left together. Never pair two unrelated lines.
    func suffix() throws -> [Slot] {
        let start = prefix
        let source = Dictionary(uniqueKeysWithValues: original.map { ($0.id, $0.turn) })
        var used = Set<Line.ID>()
        for line in lines {
            guard used.insert(line.id).inserted, source[line.id] == line.turn else { throw StoryTurnError.staleCount }
        }
        var result: [Slot] = []
        var index = original.prefix { $0.turn.sequence <= start }.count
        while index < lines.count {
            let line = lines[index]
            index += 1
            let paired = line.isUser && index < lines.count && !lines[index].isUser
                && lines[index].turn.id == line.turn.id && lines[index].excluded == line.excluded
            if paired { index += 1 }
            result.append(Slot(turn: line.turn, user: line.isUser, reply: paired || !line.isUser, excluded: line.excluded))
        }
        return result
    }

    /// Only text-local evidence travels with a reordered reply. The previous
    /// sequence's summaries, audience state, tool output and timers stay on the parent.
    private func copy(_ original: StoryReplyArchive, into slot: Slot, sequence: Int,
                      state: StoryTimelineState) -> StoryReplyArchive {
        var result = original
        let source = original.turn
        if retainedProseOnly {
            // Delete-only keeps each surviving candidate intact. A swipe can
            // have its own player action even when the selected reply has none.
            // An unknown speaker in a legacy pair must also stay unknown.
            let retained = source.envelope.map { original in
                StoryMessageEnvelope(kind: original.kind, player: original.player,
                    speaker: original.speaker, speakerID: original.speakerID,
                    hidden: original.hidden, timestamp: original.timestamp, swipeIndex: original.swipeIndex,
                    userHearing: original.userHearing, replyHearing: original.replyHearing)
            }
            result.turn = StoryTurn(id: UUID(), sequence: sequence, action: source.action,
                                    narration: source.narration, modelName: source.modelName, envelope: retained)
        } else {
            var envelope = source.envelope ?? .init(kind: source.messageKind, player: session.playerName,
                                                      speaker: session.characterName, speakerID: session.speakerID)
            if !slot.user {
                envelope.originalUser = nil
                envelope.userVariables = nil
                envelope.userHearing = nil
                envelope.player = nil
                if envelope.kind == .pair { envelope.kind = .assistant }
                if envelope.kind == .system && !slot.excluded {
                    envelope.kind = envelope.originalReply == nil ? .narrator : .assistant
                }
            } else if !slot.reply {
                envelope.kind = source.messageKind == .ooc ? .ooc : .user
                envelope.originalReply = nil
                envelope.originalSwipe = nil
                envelope.replyVariables = nil
                envelope.replyHearing = nil
                envelope.trailingReplyVariables = nil
                envelope.trailingSwipeInfo = nil
                envelope.speaker = nil
                envelope.speakerID = nil
            }
            envelope.hidden = slot.excluded
            envelope.lastInContextMessageID = nil
            result.turn = StoryTurn(id: UUID(), sequence: sequence, action: slot.user ? source.action : "",
                                    narration: slot.reply ? source.narration : "",
                                    modelName: slot.reply ? source.modelName : nil, envelope: envelope)
        }
        result.consequence = String((result.turn.assistantText ?? result.turn.action).suffix(80))
        if result.sourceTurn == nil {
            result.sourceTurn = source.id.uuidString
            result.sourceSession = session.id.uuidString
        }
        result.activations = []
        result.summaries = []
        result.vector = nil
        result.state = state
        if retainedProseOnly || slot.excluded || !slot.reply {
            result.facts = []
            result.clips = []
            result.job = nil
        }
        return result
    }

    func append(_ slots: [Slot], to child: UUID, state: StoryTimelineState, in db: Database) throws {
        guard !slots.isEmpty else { return }
        let start = prefix
        // No plugins or models are replayed while moving the surviving text.
        // All of its frames share one immutable snapshot, even in a long story.
        let digest = try state.saveSnapshot(sessionID: child, in: db)
        for (offset, slot) in slots.enumerated() {
            try Task.checkCancellation()
            let sequence = start + offset + 1
            let source = try StoryReplyArchive.capture(slot.turn, sessionID: session.id, includeState: false,
                                                       textOnly: retainedProseOnly, in: db)
            let selected = slot.reply ? try StoryReplyRows.selected(slot.turn.sequence, sessionID: session.id, in: db) : 0
            try StoryTimelineState.saveFrame(sequence, sessionID: child, selected: selected, digest: digest, in: db)
            let active = copy(source, into: slot, sequence: sequence, state: state)
            _ = try active.insert(sessionID: child, turnID: active.turn.id, in: db)
            if slot.reply {
                for (ordinal, old) in try StoryReplyRows.alternatives(slot.turn.sequence, sessionID: session.id, in: db) {
                    let other = copy(old, into: slot, sequence: sequence, state: state)
                    try other.saveChoice(sessionID: child, ordinal: ordinal, in: db)
                }
            }
        }
    }
}

extension LibraryService {
    /// Reserve the source across both actor hops. The writer checks the same
    /// transcript revision again after the gallery and world files are staged.
    public func forkStory(applying action: StoryTurnBranchAction, to target: StoryTurn, in session: StorySession,
                          expectedTurns: [StoryTurn]) async throws -> StorySession {
        try Task.checkCancellation()
        guard activeStoryGenerations.insert(session.id).inserted else { throw StoryGenerationError.busy }
        defer { activeStoryGenerations.remove(session.id) }
        let history = try await store.storyGenerationHistory(for: session)
        let plan = try StoryTranscriptPlan(applying: action, to: target, in: session,
                                           expectedTurns: expectedTurns, history: history)
        return try await store.forkStory(sessionID: session.id, after: plan.prefix, expectedCount: expectedTurns.count,
                                         transcript: plan)
    }

    public func storyTranscriptPlan(for session: StorySession) async throws -> StoryTranscriptPlan {
        let history = try await store.storyGenerationHistory(for: session)
        return StoryTranscriptPlan(session: session, history: history)
    }

    public func forkStory(reordering plan: StoryTranscriptPlan) async throws -> StorySession {
        try Task.checkCancellation()
        guard plan.hasChanges else { throw StoryTurnError.staleCount }
        let id = plan.session.id
        guard activeStoryGenerations.insert(id).inserted else { throw StoryGenerationError.busy }
        defer { activeStoryGenerations.remove(id) }
        return try await store.forkStory(sessionID: id, after: plan.prefix, expectedCount: plan.turns.count, transcript: plan)
    }
}
