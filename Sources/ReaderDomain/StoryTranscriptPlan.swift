import Foundation
import GRDB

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
        result.consequence = String((slot.reply ? source.narration : source.action).suffix(80))
        if result.sourceTurn == nil {
            result.sourceTurn = source.id.uuidString
            result.sourceSession = session.id.uuidString
        }
        result.activations = []
        result.summaries = []
        result.vector = nil
        result.state = state
        if slot.excluded || !slot.reply {
            result.facts = []
            result.clips = []
            result.job = nil
        }
        return result
    }

    func append(_ slots: [Slot], to child: UUID, state: StoryTimelineState, in db: Database) throws {
        let start = prefix
        for (offset, slot) in slots.enumerated() {
            try Task.checkCancellation()
            let sequence = start + offset + 1
            let source = try StoryReplyArchive.capture(slot.turn, sessionID: session.id, includeState: false, in: db)
            let selected = slot.reply ? try StoryReplyRows.selected(slot.turn.sequence, sessionID: session.id, in: db) : 0
            try state.saveFrame(sequence, sessionID: child, selected: selected, in: db)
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
