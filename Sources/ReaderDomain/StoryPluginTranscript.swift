import Foundation
import GRDB

/// State sent back to the theater and the page after one consistent database read.
/// Only the visible chat and the approved scope's settings cross the web bridge.
public struct StoryPluginTranscriptReceipt: Sendable {
    public let turns: [StoryTurn]
    public let editable: [UUID: StoryTurn]
    public let chatJSON: String
    public let metadata: StoryTavernChatMetadata
    public let variables: [String: String]
}

struct StoryPluginTranscriptSnapshot: Sendable {
    let speaker: StorySession
    let stored: StorySession
    let revision: Int
    let metadata: StoryTavernChatMetadata
    let turns: [StoryTurn]
    let variables: [String: String]

    init(session: StorySession, in db: Database) throws {
        try Task.checkCancellation()
        let id = session.id
        let stored = try StoryWorldBookOwnership.session(id, in: db)
        guard session.isSameCast(as: stored), session.customOpening == stored.customOpening,
              !session.isPlayerImpersonation, !session.isNarratorGeneration,
              let revision = try Int.fetchOne(db, sql: "SELECT historyRevision FROM storySessions WHERE id=?",
                                              arguments: [id.uuidString]) else { throw StoryTurnError.staleCount }
        self.speaker = session
        self.stored = stored
        self.revision = revision
        self.metadata = try StoryTavernChatMetadata.fetch(id, in: db)
        self.variables = try LibraryStore.variables(id, in: db).values
        self.turns = try StoryTurnRows.list(sessionID: id, in: db)
    }

    func check(_ expected: StoryTavernChatMetadata, editable: [UUID: StoryTurn], hearingScope: String?) throws {
        guard metadata == expected,
              StoryTavernChatProjection.scopeKey(session: speaker, turns: turns) == hearingScope,
              StoryTavernChatProjection.editableOriginals(turns, session: speaker) == editable else {
            throw StoryTurnError.staleCount
        }
    }

    func receipt() throws -> StoryPluginTranscriptReceipt {
        let visible = StoryTavernChatProjection.heardIncludingOpening(turns, session: speaker)
        let json = StoryTavernChatProjection.json(turns: visible, name1: speaker.playerName, name2: speaker.characterName)
        guard json != "[]" || StoryTavernChatProjection.lastMessageID(in: visible) < 0 else {
            throw StoryTurnError.storage
        }
        try Task.checkCancellation()
        return StoryPluginTranscriptReceipt(
            turns: turns, editable: StoryTavernChatProjection.editableOriginals(turns, session: speaker),
            chatJSON: json, metadata: metadata, variables: variables
        )
    }
}

/// The prompt, the proposed write, and its exact preconditions travel together.
/// A webpage cannot substitute a second payload when its confirmation returns.
public struct StoryPluginTranscriptReview: Sendable {
    public let message: String
    let snapshot: StoryPluginTranscriptSnapshot
    private let replacementMetadata: StoryTavernChatMetadata
    private let replacementVariables: [String: String]?
    private let change: Change

    public var changesVariables: Bool { replacementVariables != nil }

    fileprivate var invalidatesAnalyses: Bool {
        switch change {
        case .append: return false
        case .remove: return true
        case .revise(let turn, let line, _):
            let original = line.user ? turn.action : turn.narration
            return !original.utf8.elementsEqual(line.text.utf8)
        }
    }

    private enum Change: Sendable {
        case append([Line])
        case revise(StoryTurn, Line, StoryMessageEnvelope?)
        case remove(StoryTurn)
    }

    private struct Request: Decodable {
        enum Kind: String, Decodable { case append, revise, remove }
        let kind: Kind
        let metadata: String
        let turn: UUID?
        let user: Bool?
        let swipe: Int?
        let previous: String?
        let lines: [Line]
        let variables: [VariableEdit]?
    }

    /// These are individual edits to the current chat only. Never substitute
    /// a script-supplied dictionary for the native, previously loaded snapshot.
    private struct VariableEdit: Decodable {
        let key: String
        let remove: Bool
        let value: String?

        private func checked(_ raw: String) throws -> String {
            var value: Any = raw
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if (text.first == "{" || text.first == "["),
               let object = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) {
                value = object
            }
            let fields = [key: value]
            guard try StoryChatJSONL.bytes(fields) == StoryChatJSONL.bytes(StoryTavernHostData.sanitized(fields))
            else { throw StoryTurnError.invalidAction }
            return raw
        }

        func apply(to variables: inout [String: String]) throws -> String {
            guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !["__proto__", "prototype", "constructor"].contains(key),
                  remove == (value == nil) else { throw StoryTurnError.invalidAction }
            let before = try variables[key].map(checked)
            let after = try value.map(checked)
            guard before != nil || after != nil else { throw StoryTurnError.invalidAction }
            variables[key] = after
            let old = before.map { "原值\n" + $0 } ?? "原来不存在"
            let new = after.map { "保存后\n" + $0 } ?? "将删除这个变量"
            return "本局变量 · " + key + "\n" + old + "\n" + new
        }
    }

    private struct Line: Decodable, Sendable {
        let name: String
        let text: String
        let user: Bool
        let extra: String
        let data: String
        let date: String?
        let numericDate: Double?

        func object(_ string: String) throws -> [String: Any] {
            let original = try JSONSerialization.jsonObject(with: Data(string.utf8))
            guard let fields = original as? [String: Any],
                  try StoryChatJSONL.bytes(fields) == StoryChatJSONL.bytes(StoryTavernHostData.sanitized(fields))
            else { throw StoryTurnError.invalidAction }
            return fields
        }

        func description(preserving previous: String? = nil) throws -> String {
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  StoryTurn.acceptsMessageText(text, replacing: previous),
                  date == nil || numericDate == nil else { throw StoryTurnError.invalidAction }
            var parts = [user ? "玩家 · " + name : "角色 · " + name, text]
            if let date { parts.append("发送时间\n" + date) }
            if let numericDate { parts.append("发送时间\n\(numericDate)") }
            if try !object(extra).isEmpty { parts.append("附加字段\n" + extra) }
            if try !object(data).isEmpty { parts.append("消息变量\n" + data) }
            return parts.joined(separator: "\n")
        }

        func applyingFields(to envelope: inout StoryMessageEnvelope) throws {
            var raw: [String: Any] = ["extra": try object(extra)]
            if let date { raw["send_date"] = date }
            if let numericDate { raw["send_date"] = numericDate }
            let bytes = try StoryChatJSONL.bytes(raw)
            let variables = try StoryChatJSONL.bytes(object(data))
            if user {
                envelope.originalUser = bytes
                envelope.userVariables = variables
            } else {
                envelope.originalReply = bytes
                envelope.replyVariables = variables
            }
        }

        func append(sequence: Int, session: StorySession, in db: Database) throws {
            try Task.checkCancellation()
            let state = try StoryTimelineState.capture(session.id, in: db)
            try state.saveFrame(sequence, sessionID: session.id, in: db)
            var envelope = StoryMessageEnvelope(
                kind: user ? .user : .assistant, player: user ? name : nil, speaker: user ? nil : name,
                speakerID: !user && name.utf8.elementsEqual(session.characterName.utf8) ? session.speakerID : nil,
                timestamp: Date(), pluginAuthored: true
            )
            try applyingFields(to: &envelope)
            let turn = StoryTurn(id: UUID(), sequence: sequence, action: user ? text : "",
                                 narration: user ? "" : text, envelope: envelope)
            let archive = StoryReplyArchive(turn: turn, consequence: String(text.suffix(80)))
            _ = try archive.insert(sessionID: session.id, turnID: turn.id, in: db)
        }
    }

    init(body: Data, snapshot: StoryPluginTranscriptSnapshot, expectedVariables: [String: String]? = nil) throws {
        guard let input = try? JSONDecoder().decode(Request.self, from: body) else { throw StoryTurnError.invalidAction }
        self.snapshot = snapshot
        let current = snapshot.metadata
        let next = try current.replacing(with: Data(input.metadata.utf8))
        let submitted = try StoryChatJSONL.object(Data(input.metadata.utf8))
        guard try StoryChatJSONL.bytes(submitted) == next.json else { throw StoryTurnError.invalidAction }
        replacementMetadata = next
        let session = snapshot.speaker
        var preview = ["当前讲者 · " + session.characterName]
        if let edits = input.variables {
            guard !edits.isEmpty, let expectedVariables,
                  expectedVariables == snapshot.variables else { throw StoryTurnError.staleCount }
            var values = snapshot.variables
            var seen = Set<String>()
            for edit in edits {
                guard seen.insert(edit.key).inserted else { throw StoryTurnError.invalidAction }
                preview.append(try edit.apply(to: &values))
            }
            replacementVariables = values
        } else {
            replacementVariables = nil
        }
        switch input.kind {
        case .append:
            guard !input.lines.isEmpty, input.turn == nil else { throw StoryTurnError.invalidAction }
            preview.append("在本局末尾新增 \(input.lines.count) 条消息")
            for line in input.lines {
                guard !line.user || line.name.utf8.elementsEqual(session.playerName.utf8) else {
                    throw StoryTurnError.invalidAction
                }
                preview.append(try line.description())
            }
            change = .append(input.lines)
        case .remove, .revise:
            guard let last = snapshot.turns.last, last.id == input.turn,
                  let user = input.user, let previous = input.previous,
                  !last.isSystem, !session.heardTurn(last).isHearingProjection,
                  user == (last.assistantText == nil),
                  let visible = user ? last.userText : last.assistantText,
                  visible.utf8.elementsEqual(previous.utf8),
                  input.swipe == (user ? 0 : last.envelope?.swipeIndex ?? 0) else { throw StoryTurnError.staleCount }
            let name = user ? last.playerName ?? session.playerName : last.speakerName ?? session.characterName
            if input.kind == .remove {
                guard input.lines.isEmpty, last.envelope?.pluginAuthored == true, last.modelName == nil,
                      last.messageKind == .user || last.messageKind == .assistant else {
                    throw StoryTurnError.invalidAction
                }
                preview.append("删除末尾的一条插件消息，连同其消息变量和附加字段。此操作无法撤销。")
                preview.append(name + "\n" + previous)
                change = .remove(last)
            } else {
                guard input.lines.count == 1, let line = input.lines.first, line.user == user,
                      line.name.utf8.elementsEqual(name.utf8) else { throw StoryTurnError.invalidAction }
                var updated = last.envelope
                if var owned = updated, owned.pluginAuthored == true, last.modelName == nil {
                    try line.applyingFields(to: &owned)
                    updated = owned
                } else {
                    // Keep imported, private and inactive swipe fields. The
                    // message-variable API handles variable edits separately.
                    guard try StoryChatJSONL.bytes(line.object(line.data)) ==
                            StoryChatJSONL.bytes(last.messageVariables(isUser: user)) else {
                        throw StoryTurnError.invalidAction
                    }
                    let fields = try StoryPluginReplyFields(turn: last, user: user, submitting: line.object(line.extra))
                    if let details = fields.review {
                        updated = try fields.applying(to: last)
                        preview.append(details)
                    }
                }
                preview.append("修改末尾消息，原来的内容\n" + name + "\n" + previous)
                preview.append("修改后\n" + (try line.description(preserving: previous)))
                change = .revise(last, line, updated)
            }
        }
        if next != current {
            preview.append("原聊天附加数据\n" + String(decoding: current.json, as: UTF8.self))
            preview.append("保存后的聊天附加数据\n" + String(decoding: next.json, as: UTF8.self))
        }
        message = preview.joined(separator: "\n\n")
    }

    func apply(in db: Database) throws -> (StoryPluginTranscriptReceipt, StorySceneProjection?) {
        let session = snapshot.speaker
        let id = session.id
        let current = try StoryPluginTranscriptSnapshot(session: session, in: db)
        guard current.revision == snapshot.revision, current.stored == snapshot.stored,
              current.metadata == snapshot.metadata, current.variables == snapshot.variables,
              current.turns == snapshot.turns else { throw StoryTurnError.staleCount }
        var correction: StorySceneProjection?
        switch change {
        case .append(let lines):
            var sequence = current.turns.last?.sequence ?? 0
            for line in lines {
                sequence += 1
                try line.append(sequence: sequence, session: session, in: db)
            }
        case .revise(let original, let line, let updated):
            let (edited, projection) = try StoryReplyRows.revise(original, sessionID: id,
                action: line.user ? line.text : nil, narration: line.user ? nil : line.text, in: db)
            correction = projection
            if let updated, updated != edited.envelope {
                let json = try JSONEncoder().encode(updated)
                let changed = try StoryAutomaticRows.updatingMetadata(sessionID:id, from:edited.sequence, in:db) {
                    try db.execute(sql: "UPDATE storyTurns SET messageJSON=? WHERE sessionID=? AND id=?",
                                   arguments: [json, id.uuidString, edited.id.uuidString])
                }
                guard changed else { throw StoryTurnError.staleCount }
            }
        case .remove(let original):
            guard try StoryReplyRows.alternatives(original.sequence, sessionID: id, in: db).isEmpty else {
                throw StoryTurnError.staleCount
            }
            // A plugin pop removes one independent line, not the user's
            // subsequent choices, book bindings or application settings.
            correction = try StoryAnalysisInvalidation.apply(from: original.sequence, actionChanged: true,
                                                              sessionID: id, in: db)
            try StoryReplyRows.retire(original, sessionID: id, in: db)
            try db.execute(sql: "DELETE FROM storyTurnFrames WHERE sessionID=? AND sequence=?",
                           arguments: [id.uuidString, original.sequence])
            guard db.changesCount == 1 else { throw StoryTurnError.staleCount }
        }
        if replacementMetadata != current.metadata {
            try StoryTavernChatMetadata.store(replacementMetadata.json, sessionID: id, in: db)
        }
        if let replacementVariables {
            try LibraryStore.saveVariables(.init(sessionID: id, values: replacementVariables), in: db)
        }
        try Task.checkCancellation()
        let saved = try StoryPluginTranscriptSnapshot(session: session, in: db)
        return (try saved.receipt(), correction)
    }
}

extension LibraryService {
    public func reviewPluginTranscript(body: Data, session: StorySession, expected: StoryTavernChatMetadata,
                                       editable: [UUID: StoryTurn], hearingScope: String?,
                                       expectedVariables: [String: String]? = nil) async throws -> StoryPluginTranscriptReview {
        guard !activeStoryGenerations.contains(session.id) else { throw StoryGenerationError.busy }
        let snapshot = try await store.pluginTranscriptSnapshot(session)
        try snapshot.check(expected, editable: editable, hearingScope: hearingScope)
        return try StoryTurnError.protect {
            try StoryPluginTranscriptReview(body: body, snapshot: snapshot, expectedVariables: expectedVariables)
        }
    }

    public func commitPluginTranscript(_ review: StoryPluginTranscriptReview) async throws -> StoryPluginTranscriptReceipt {
        let id = review.snapshot.speaker.id
        guard activeStoryGenerations.insert(id).inserted else { throw StoryGenerationError.busy }
        defer { activeStoryGenerations.remove(id) }
        let saved = try await store.commitPluginTranscript(review)
        if review.invalidatesAnalyses { storyPluginHost.invalidateAnalyses(sessionID: id) }
        if review.changesVariables {
            NotificationCenter.default.post(name: StoryVariableSnapshot.didReplaceNotification, object: id)
        }
        return saved
    }

    public func readPluginTranscript(session: StorySession, expected: StoryTavernChatMetadata,
                                     editable: [UUID: StoryTurn], hearingScope: String?) async throws -> StoryPluginTranscriptReceipt {
        guard !activeStoryGenerations.contains(session.id) else { throw StoryGenerationError.busy }
        let snapshot = try await store.pluginTranscriptSnapshot(session)
        try snapshot.check(expected, editable: editable, hearingScope: hearingScope)
        return try snapshot.receipt()
    }
}
