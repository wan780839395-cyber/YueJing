import CryptoKit
import Foundation
import GRDB

/// A preview deliberately excludes report text, member UUIDs and message bodies.
public struct StoryChatHearingPreview: Sendable {
    public let names: [String]
    public let absent: Int
    public let reports: Int
    public let unassigned: Int
}

/// Positions in this file's roster are the only portable identities. Never infer
/// who heard a line from a byline, a character-card alias or a device identifier.
struct StoryChatHearingArchive: Codable, Sendable {
    typealias Object = StoryChatJSONL.Object
    static let key = "yuejing_hearing_v1"

    struct Member: Codable, Sendable {
        let name: String
        let present: Bool
    }

    struct Rule: Codable, Sendable {
        let member: Int
        // An absent report is an explicit "not heard". Omitted members heard directly.
        let report: String?
    }

    struct Variant: Codable, Sendable {
        let kind: StoryMessageKind
        let speaker: Int?
        let user: [Rule]
        let reply: [Rule]

        var speaks: Bool { kind == .assistant || kind == .pair }

        func apply(to envelope: inout StoryMessageEnvelope, members: [StoryCastMember]) {
            func rules(_ items: [Rule]) -> [String: StoryHearing]? {
                guard !items.isEmpty else { return nil }
                var result = [String: StoryHearing]()
                for item in items {
                    result[members[item.member].id.uuidString] = item.report.map(StoryHearing.report) ?? .absent
                }
                return result
            }
            envelope.kind = kind
            envelope.speakerID = speaker.map { members[$0].id }
            envelope.userHearing = rules(user)
            envelope.replyHearing = rules(reply)
        }
    }

    struct Frame: Codable, Sendable {
        let selected: Int
        let variants: [Variant]
        var kind: StoryMessageKind { variants[selected].kind }
    }

    let members: [Member]
    let current: Int?
    let frames: [Frame]

    var preview: StoryChatHearingPreview {
        var absent = 0, reports = 0, unassigned = 0
        for frame in frames {
            for choice in frame.variants {
                if choice.speaks && choice.speaker == nil { unassigned += 1 }
                for rule in choice.user + choice.reply {
                    if rule.report == nil { absent += 1 } else { reports += 1 }
                }
            }
        }
        return .init(names: members.map(\.name), absent: absent, reports: reports, unassigned: unassigned)
    }

    func cast(player: String) -> StoryCast {
        var result = StoryCast(playerName: player)
        result.members = members.map { entry in
            var member = StoryCastMember(name: entry.name)
            member.isPresent = entry.present
            return member
        }
        result.speakerID = current.map { result.members[$0].id }
        return result
    }

    /// The digest detects a changed header, reordered lines, different active
    /// replies or edited reports. It does not authenticate the file's author.
    private static func digest(header: Object, manifest: Object, rows: [Data]) throws -> String {
        var hash = SHA256()
        hash.update(data: try StoryChatJSONL.bytes(["header": header, "manifest": manifest]))
        for row in rows {
            try Task.checkCancellation()
            hash.update(data: Data([10]))
            hash.update(data: row)
        }
        return Data(hash.finalize()).base64EncodedString()
    }

    static func read(_ field: Any, header: Object, rows: [Data], messages: [StoryChatImport.Message]) throws -> Self? {
        guard let payload = field as? Object, let manifest = payload["manifest"] as? Object,
              let fingerprint = payload["sha256"] as? String,
              try digest(header: header, manifest: manifest, rows: rows) == fingerprint,
              let archive = try? JSONDecoder().decode(Self.self, from: StoryChatJSONL.bytes(manifest)),
              try archive.matches(messages) else { return nil }
        return archive
    }

    private func matches(_ messages: [StoryChatImport.Message]) throws -> Bool {
        guard !members.isEmpty, members.allSatisfy({ !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        else { return false }
        if let current {
            guard members.indices.contains(current), members[current].present else { return false }
        } else if members.contains(where: \.present) { return false }
        func valid(_ rules: [Rule]) -> Bool {
            var seen = Set<Int>()
            for rule in rules {
                guard members.indices.contains(rule.member), seen.insert(rule.member).inserted else { return false }
                if let report = rule.report, report.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
            }
            return true
        }
        var row = 0
        for frame in frames {
            try Task.checkCancellation()
            guard frame.variants.indices.contains(frame.selected), messages.indices.contains(row) else { return false }
            let first = messages[row]
            row += 1
            let playerOnly = first.kind == .user || first.kind == .ooc
            let active = frame.kind
            let response: StoryChatImport.Message?
            if active == .pair {
                guard first.kind == .user, messages.indices.contains(row),
                      messages[row].hidden == first.hidden,
                      messages[row].kind == (first.hidden ? .system : .assistant) else { return false }
                response = messages[row]
                row += 1
            } else {
                guard active == first.kind || (first.kind == .system && (active == .assistant || active == .narrator))
                else { return false }
                response = playerOnly ? nil : first
            }
            guard frame.selected == (response?.selected ?? 0),
                  frame.variants.count == (response?.swipes.count ?? 1) else { return false }
            for (index, variant) in frame.variants.enumerated() {
                let expectedKind = response?.contexts[index]?.kind ?? active
                guard variant.kind == expectedKind, valid(variant.user), valid(variant.reply),
                      variant.user.isEmpty || [StoryMessageKind.user, .ooc, .pair].contains(variant.kind),
                      variant.reply.isEmpty || response != nil else { return false }
                if let speaker = variant.speaker {
                    guard variant.speaks, members.indices.contains(speaker) else { return false }
                } else if variant.speaks, !variant.user.isEmpty || !variant.reply.isEmpty { return false }
            }
        }
        return row == messages.count
    }

    /// Construct a small, explicit wire format. Do not clone imported metadata,
    /// original swipe objects, script fields, dictionaries or model settings.
    static func export(_ session: StorySession, turns: [StoryTurn], in db: Database) throws -> Data {
        guard let cast = session.profile?.cast, !cast.members.isEmpty else { throw StoryTurnError.invalidAction }
        try cast.validate()
        let slots = Dictionary(uniqueKeysWithValues: cast.members.enumerated().map { ($0.element.id, $0.offset) })
        func rules(_ source: [String: StoryHearing]?) throws -> [Rule] {
            var items = [Rule]()
            for (key, value) in source ?? [:] where value != .direct {
                guard let id = UUID(uuidString: key), let index = slots[id] else { throw StoryTurnError.invalidAction }
                switch value {
                case .direct: continue
                case .absent: items.append(.init(member: index, report: nil))
                case .report(let text):
                    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw StoryTurnError.invalidAction }
                    items.append(.init(member: index, report: text))
                }
            }
            return items.sorted { $0.member < $1.member }
        }
        var rows = [Data](), frames = [Frame]()
        for turn in StoryTavernChatProjection.includingOpening(turns, session: session) {
            try Task.checkCancellation()
            let selected = try StoryReplyRows.selected(turn.sequence, sessionID: session.id, in: db)
            var choices = try StoryReplyRows.alternatives(turn.sequence, sessionID: session.id, in: db).map { ($0.0, $0.1.turn) }
            choices.append((selected, turn))
            choices.sort { $0.0 < $1.0 }
            guard let position = choices.firstIndex(where: { $0.0 == selected }) else { throw StoryTurnError.storage }
            let variants = try choices.map { _, item -> Variant in
                let actor = item.messageKind == .assistant || item.messageKind == .pair
                let speaker = actor ? item.speakerID.flatMap { slots[$0] } : nil
                let user = try rules(item.envelope?.userHearing)
                let reply = try rules(item.envelope?.replyHearing)
                guard item.isSystem == turn.isSystem, !actor || speaker != nil || (user.isEmpty && reply.isEmpty)
                else { throw StoryTurnError.invalidAction }
                return .init(kind: item.messageKind, speaker: speaker, user: user, reply: reply)
            }
            frames.append(.init(selected: position, variants: variants))
            if let text = turn.userText {
                var user: Object = ["name": turn.playerName ?? session.playerName, "is_user": true,
                                    "is_system": turn.isSystem, "mes": text]
                if turn.messageKind == .ooc { user["extra"] = ["type": "ooc"] }
                rows.append(try StoryChatJSONL.bytes(user))
            }
            if let text = turn.assistantText {
                var reply: Object = ["name": turn.speakerName ?? session.characterName, "is_user": false,
                                     "is_system": turn.isSystem, "mes": text]
                if turn.messageKind == .narrator { reply["extra"] = ["type": "narrator"] }
                if choices.count > 1 {
                    reply["swipe_id"] = position
                    reply["swipes"] = choices.map { $0.1.narration }
                    let contexts = try StoryChatSwipeContext.encode(choices, selected: selected, session: session, textOnly: true)
                    if !contexts.isEmpty { reply[StoryChatSwipeContext.key] = contexts }
                }
                rows.append(try StoryChatJSONL.bytes(reply))
            }
        }
        guard !rows.isEmpty else { throw StoryTurnError.invalidAction }
        let archive = Self(members: cast.members.map { .init(name: $0.card.name, present: $0.isPresent) },
                           current: cast.speakerID.flatMap { slots[$0] }, frames: frames)
        let manifest = try StoryChatJSONL.object(JSONEncoder().encode(archive))
        var header: Object = ["user_name": session.playerName, "character_name": session.characterName]
        let signature = try digest(header: header, manifest: manifest, rows: rows)
        header[key] = ["sha256": signature, "manifest": manifest] as Object
        var data = try StoryChatJSONL.bytes(header)
        for row in rows {
            try Task.checkCancellation()
            data.append(10)
            data.append(row)
        }
        return data
    }
}
