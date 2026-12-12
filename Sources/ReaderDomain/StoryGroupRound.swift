import Foundation

/// One explicit, finite speaking order. A step consumes the player's text only
/// on the first request. It advances only after the expected new turn is durable.
public struct StoryGroupRound: Identifiable, Sendable {
    public struct Step: Equatable, Sendable {
        public let roundID: UUID
        public let speaker: UUID
        public let name: String
        public let position: Int
        public let total: Int
        public let playerAction: String?
    }

    public let id = UUID()
    private let room: StorySession
    private let order: [UUID]
    private let action: String?
    private var previousID: UUID?
    private var count: Int
    private var completed = 0
    public private(set) var automatic: Bool
    public var isComplete: Bool { completed == order.count }

    public init(session: StorySession, turns: [StoryTurn], order: [UUID], firstAction: String?, automatic: Bool) throws {
        guard !order.isEmpty, Set(order).count == order.count, let members = session.profile?.cast?.presentMembers else { throw StoryLaunchError.invalidRole }
        let available = Set(members.map(\.id))
        guard order.allSatisfy(available.contains) else { throw StoryLaunchError.invalidRole }
        let trimmed = firstAction?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.room = session
        self.order = order
        self.action = trimmed?.isEmpty == false ? trimmed : nil
        self.previousID = turns.last?.id
        self.count = turns.count
        self.automatic = automatic && members.allSatisfy { !order.contains($0.id) || $0.modelProfileID == nil }
    }

    public var next: Step? {
        guard !isComplete, let member = room.profile?.cast?.presentMembers.first(where: { $0.id == order[completed] }) else {
            return nil
        }
        return Step(roundID: id, speaker: member.id, name: member.card.promptName,
                    position: completed + 1, total: order.count, playerAction: completed == 0 ? action : nil)
    }

    public func canStart(in session: StorySession, turns: [StoryTurn], draft: String) -> Bool {
        guard let next, session == room, count == turns.count, previousID == turns.last?.id else { return false }
        if let text = next.playerAction { return draft.trimmingCharacters(in: .whitespacesAndNewlines) == text }
        return true
    }

    public mutating func pause() { automatic = false }

    public mutating func accept(_ step: Step, insertedID: UUID, in session: StorySession, turns: [StoryTurn]) throws {
        guard next == step, session == room, turns.count == count + 1, let spoken = turns.last,
              turns.dropLast().last?.id == previousID, spoken.id == insertedID, spoken.speakerID == step.speaker,
              spoken.canContinueReply, (spoken.userText != nil) == (step.playerAction != nil) else {
            throw StoryTurnError.staleCount
        }
        count += 1
        previousID = spoken.id
        completed += 1
    }
}
