import Foundation

public enum StoryGroupSpeakerMode: String, Codable, CaseIterable, Sendable {
    case manual, natural, ordered, roundRobin

    public var title: String {
        switch self {
        case .manual: return "手动"
        case .natural: return "点名"
        case .ordered: return "顺序"
        case .roundRobin: return "轮流"
        }
    }

    public var description: String {
        switch self {
        case .manual: return "由你指定讲者，直到再次切换。"
        case .natural: return "优先回应 @姓名 或昵称，其次看正文最早点名的人。没有点名时轮流发言。"
        case .ordered: return "从指定讲者开始，依名单顺序由下一位在场人物回应。"
        case .roundRobin: return "优先还没发言的在场人物，再由最久未发言的人回应。"
        }
    }
}

public struct StorySpeakerKnowledge: Identifiable, Equatable, Codable, Sendable {
    public let id: UUID
    public var text: String
    public var enabled: Bool

    public init(id: UUID = UUID(), text: String = "", enabled: Bool = true) {
        self.id = id
        self.text = text
        self.enabled = enabled
    }
}

public extension StorySession {
    var speakerID: UUID? { isNarratorGeneration || speakerSelectionIssue != nil ? nil : profile?.cast?.speaker?.id }
    /// Read old messages in their own speaker's voice, including an actor currently off stage.
    /// A missing actor or ambiguous legacy name falls back to the system default.
    func speechVoiceID(for turn: StoryTurn) -> String? {
        guard let members = profile?.cast?.members,
              let speaker = StorySpeakerRouting.identify(turn, in: members) else { return nil }
        return members.first { $0.id == speaker }?.speechVoiceID
    }

    var speakerProfileID: UUID? {
        guard speakerSelectionIssue == nil, !isPlayerImpersonation, !isNarratorGeneration else { return nil }
        return profile?.cast?.speaker?.modelProfileID
    }
    var speakerKnowledge: [String] {
        guard speakerSelectionIssue == nil, !isPlayerImpersonation, !isNarratorGeneration else { return [] }
        let entries = profile?.cast?.speaker?.privateKnowledge ?? []
        return entries.compactMap { item in
            guard item.enabled, !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return item.text
        }
    }

    /// A request may project an in-room speaker, but may not reuse edited cards, model bindings,
    /// private notes, script permissions or a superseded manual selection.
    func isSameCast(as stored: StorySession) -> Bool {
        guard id == stored.id, roleName == stored.roleName, speakerSelectionIssue == nil else { return false }
        var original = profile
        if let source = routingSourceSpeakerID {
            guard let cast = profile?.cast, cast.speakerID == cast.speaker?.id,
                  cast.speaker != nil, stored.profile?.cast?.speakerID == source else { return false }
            original?.cast?.speakerID = source
        }
        return original == stored.profile
    }

    /// Project a single, explicitly chosen participant. Even when chaining several projections
    /// their storage check must refer to the branch's original manual selection.
    func selectingGroupMember(_ id: UUID) -> StorySession? {
        guard var cast = profile?.cast, let source = routingSourceSpeakerID ?? cast.speakerID,
              cast.members.contains(where: { $0.id == id && $0.isPresent }) else { return nil }
        var result = self
        result.speakerSelectionIssue = nil
        result.isPlayerImpersonation = false
        result.isNarratorGeneration = false
        result.routingSourceSpeakerID = source
        cast.speakerID = id
        result.profile?.cast = cast
        return result
    }

    /// Pure local selection. Does not rewrite the branch, contact a model, or send extra turns.
    /// For rerolls the caller supplies the full history before dropping the replaced turn.
    func selectingSpeaker(for action: String, turns: [StoryTurn],
                          generationType: StoryGenerationType = .normal) -> StorySession {
        var result = self
        result.speakerSelectionIssue = nil
        result.isPlayerImpersonation = generationType == .impersonate
        let replacing = [.regenerate, .swipe, .continue].contains(generationType)
        let tip = turns.last
        result.isNarratorGeneration = replacing && tip?.messageKind == .narrator && tip?.isSystem == false
        result.routingSourceSpeakerID = nil
        guard var cast = profile?.cast else { return result }
        if let source = routingSourceSpeakerID { cast.speakerID = source }
        let originalID = cast.speakerID
        let present = cast.presentMembers
        if replacing {
            // Never skip a narrator or a hidden row to borrow an earlier actor's permissions.
            if let last = tip, last.canContinueReply, !result.isNarratorGeneration {
                // A name-only legacy message must be unambiguous across the whole roster.
                // An actor leaving the scene cannot transfer a same-named actor's speech.
                let selected = StorySpeakerRouting.identify(last, in: cast.members)
                if let selected, present.contains(where: { $0.id == selected }) {
                    cast.speakerID = selected
                } else if selected != nil || last.speakerID != nil {
                    result.speakerSelectionIssue = "原讲者已不在场。请先在「玩家与群聊角色」中恢复原讲者，或发送一条新消息。"
                } else if StorySpeakerRouting.ambiguous(last, members: cast.members) {
                    result.speakerSelectionIssue = "旧消息只有署名，多位角色使用了相同的名字或昵称。请核对人物资料，或指定讲者发送一条新消息。"
                }
            }
        } else if generationType == .normal, present.count > 1 {
            switch cast.speakerMode {
            case .manual: break
            case .natural:
                cast.speakerID = StorySpeakerRouting.mentioned(in: action, members: present, preferred: originalID)
                    ?? StorySpeakerRouting.leastRecent(turns, roster: cast.members, present: present, first: originalID)
            case .ordered:
                for turn in turns.reversed() where !turn.isSystem {
                    guard let last = StorySpeakerRouting.identify(turn, in: cast.members),
                          let index = present.firstIndex(where: { $0.id == last }) else { continue }
                    cast.speakerID = present[(index + 1) % present.count].id
                    break
                }
            case .roundRobin:
                cast.speakerID = StorySpeakerRouting.leastRecent(turns, roster: cast.members, present: present, first: originalID)
            }
        }
        if cast.speakerID != originalID { result.routingSourceSpeakerID = originalID }
        result.profile?.cast = cast
        return result
    }
}

private enum StorySpeakerRouting {
    private static func aliases(_ member: StoryCastMember) -> [String] {
        let name = member.card.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let nickname = member.card.promptName
        return (name == nickname ? [name] : [name, nickname]).filter { !$0.isEmpty }
    }

    private static func named(_ name: String, member: StoryCastMember) -> Bool {
        aliases(member).contains { $0.caseInsensitiveCompare(name) == .orderedSame }
    }

    static func identify(_ turn: StoryTurn, in members: [StoryCastMember]) -> UUID? {
        guard !turn.isSystem, turn.messageKind == .pair || turn.messageKind == .assistant else { return nil }
        if let id = turn.speakerID { return members.first { $0.id == id }?.id }
        guard let name = turn.speakerName else { return nil }
        let matches = members.filter { named(name, member: $0) }
        return matches.count == 1 ? matches.first?.id : nil
    }

    static func ambiguous(_ turn: StoryTurn, members: [StoryCastMember]) -> Bool {
        guard turn.speakerID == nil, let name = turn.speakerName else { return false }
        return members.lazy.filter { named(name, member: $0) }.prefix(2).count > 1
    }

    static func leastRecent(_ turns: [StoryTurn], roster: [StoryCastMember],
                            present: [StoryCastMember], first: UUID?) -> UUID? {
        let eligible = Set(present.map(\.id))
        var last: [UUID: Int] = [:]
        for turn in turns.reversed() {
            guard let id = identify(turn, in: roster), eligible.contains(id), last[id] == nil else { continue }
            last[id] = turn.sequence
            if last.count == present.count { break }
        }
        let start = present.firstIndex { $0.id == first } ?? 0
        let ordered = present[start...] + present[..<start]
        return ordered.min { (last[$0.id] ?? 0) < (last[$1.id] ?? 0) }?.id
    }

    private struct Candidate {
        let id: UUID
        let explicit: Bool
        let index: String.Index
        let length: Int
        let preferred: Bool

        func precedes(_ other: Candidate) -> Bool {
            if explicit != other.explicit { return explicit }
            if index != other.index { return index < other.index }
            if length != other.length { return length > other.length }
            return preferred && !other.preferred
        }
    }

    static func mentioned(in action: String, members: [StoryCastMember], preferred: UUID?) -> UUID? {
        func word(_ value: Character?) -> Bool {
            guard let value else { return false }
            return value.isASCII && (value.isLetter || value.isNumber || value == "_")
        }
        var winner: Candidate?
        for member in members {
            for alias in aliases(member) {
                var cursor = action.startIndex
                while cursor < action.endIndex,
                      let range = action.range(of: alias, options: .caseInsensitive, range: cursor..<action.endIndex) {
                    guard range.upperBound > cursor else { break }
                    cursor = range.upperBound
                    let previous = range.lowerBound > action.startIndex ? action[action.index(before: range.lowerBound)] : nil
                    let next = range.upperBound < action.endIndex ? action[range.upperBound] : nil
                    if word(alias.first) && word(previous) || word(alias.last) && word(next) { continue }
                    let candidate = Candidate(id: member.id, explicit: previous == "@" || previous == "＠",
                                              index: range.lowerBound, length: alias.count, preferred: member.id == preferred)
                    if let winner, !candidate.precedes(winner) { continue }
                    winner = candidate
                    if candidate.explicit { break }
                }
            }
        }
        return winner?.id
    }
}
