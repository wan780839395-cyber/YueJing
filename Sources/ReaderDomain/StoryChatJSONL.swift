import Foundation
import GRDB

public enum StoryChatFileError: LocalizedError {
    case invalidLine(Int), noMessages, unreadable

    public var errorDescription: String? {
        switch self {
        case .invalidLine(let line): return "第 \(line) 行不是有效的酒馆聊天记录。请检查这一行的 JSON 和 mes 字段。"
        case .noMessages: return "没有找到可导入的聊天消息。"
        case .unreadable: return "无法读取所选聊天文件。请检查文件是否已下载。"
        }
    }
}

/// A local, inspectable payload. Raw metadata is inert. No URLs, embedded scripts,
/// extension settings or model choices in a chat file are executed on import.
public struct StoryChatImport: Sendable {
    struct Message: Sendable {
        let bytes: Data
        let name: String
        let text: String
        let kind: StoryMessageKind
        let hidden: Bool
        let swipes: [String]
        let selected: Int
        let info: [Data]
        let variables: [Data]?
        let carriesSwipeList: Bool
        let contexts: [Int: StoryChatSwipeContext]
        let model: String?
    }

    public let playerName: String
    public let characterName: String
    public let speakers: [String]
    public let alternateCount: Int
    public let linkedMediaCount: Int
    public let metadataKeys: [String]
    public var messageCount: Int { messages.count }
    public var firstText: String { messages.first?.text ?? "" }
    let header: Data?
    let messages: [Message]
    let variables: [String: String]
    public internal(set) var containsHearingArchive = false
    var hearingArchive: StoryChatHearingArchive?
    public internal(set) var hearingPreview: StoryChatHearingPreview?
}

public enum StoryChatJSONL {
    typealias Object = [String: Any]
    static let swipeFields = ["extra", "send_date", "gen_started", "gen_finished"]

    static func bytes(_ row: Object) throws -> Data {
        try JSONSerialization.data(withJSONObject: row, options: [.sortedKeys, .withoutEscapingSlashes])
    }
    static func object(_ data: Data?) throws -> Object {
        guard let data else { return [:] }
        guard let result = try JSONSerialization.jsonObject(with: data) as? Object else { throw StoryChatFileError.unreadable }
        return result
    }
    static func variableText(_ raw: Any) -> String? {
        if let text = raw as? String { return text }
        guard let data = try? JSONSerialization.data(withJSONObject: raw, options: [.fragmentsAllowed, .sortedKeys]) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
    private static func name(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed.lowercased() == "unused" ? nil : trimmed
    }

    public static func inspect(_ data: Data) throws -> StoryChatImport {
        var header: Object?
        var hearingField: Any?
        var hearingRows = [Data]()
        var messages: [StoryChatImport.Message] = []
        var speakers: [String] = [], seen = Set<String>()
        var media = 0, alternatives = 0
        let utf8 = data.dropFirst(data.starts(with: [0xef, 0xbb, 0xbf]) ? 3 : 0)
        let lines: [Data.SubSequence] = utf8.split(separator: UInt8(10), omittingEmptySubsequences: false)
        for (offset, raw) in lines.enumerated() {
            try Task.checkCancellation()
            if raw.allSatisfy({ $0 == 32 || $0 == 13 || $0 == 9 }) { continue }
            guard var item = try? JSONSerialization.jsonObject(with: Data(raw)) as? Object else {
                throw StoryChatFileError.invalidLine(offset + 1)
            }
            if header == nil, messages.isEmpty, item["mes"] == nil,
               item["chat_metadata"] != nil || item["user_name"] != nil || item["character_name"] != nil {
                // Never let this reserved field reach chatHeader, a browser, or
                // a regular export, even if the file fails its integrity check.
                hearingField = item.removeValue(forKey: StoryChatHearingArchive.key)
                header = item
                continue
            }
            if hearingField != nil {
                hearingRows.append(Data(raw.dropLast(raw.last == 13 ? 1 : 0)))
            }
            guard let text = item["mes"] as? String else { throw StoryChatFileError.invalidLine(offset + 1) }
            let author = item["name"] as? String ?? ""
            let user = item["is_user"] as? Bool == true
            let hidden = item["is_system"] as? Bool == true
            let extra = item["extra"] as? Object ?? [:]
            let type = extra["type"] as? String
            let kind: StoryMessageKind
            if user { kind = type == "ooc" ? .ooc : .user }
            else if hidden { kind = .system }
            else if type == "narrator" { kind = .narrator }
            else { kind = .assistant }
            if kind == .assistant, let actor = name(author), seen.insert(actor).inserted { speakers.append(actor) }
            if extra["image"] != nil || extra["file"] != nil || extra["media"] != nil || extra["attachments"] != nil
                || (extra["files"] as? [Any])?.isEmpty == false {
                media += 1
            }
            if !user, let list = item["swipes"], !(list is NSNull), !(list is [String]) {
                throw StoryChatFileError.invalidLine(offset + 1)
            }
            var swipes = item["swipes"] as? [String] ?? []
            let hasSwipes = !user && !swipes.isEmpty
            var info: [Data] = []
            // Tavern Helper stores an object per swipe under variables. Retain
            // malformed/unknown entries and excess slots without evaluating any.
            var variables = try (item["variables"] as? [Any])?.map {
                try JSONSerialization.data(withJSONObject: $0, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes])
            }
            if variables != nil, !user { item.removeValue(forKey: "variables") }
            var selected = 0
            if hasSwipes {
                if let list = item["swipe_info"], !(list is NSNull), !(list is [Any]) {
                    throw StoryChatFileError.invalidLine(offset + 1)
                }
                info = try (item["swipe_info"] as? [Any] ?? []).map {
                    try JSONSerialization.data(withJSONObject: $0, options: [.fragmentsAllowed, .sortedKeys])
                }
                if let active = item["swipe_id"] as? Int, swipes.indices.contains(active),
                   swipes[active].utf8.elementsEqual(text.utf8) {
                    selected = active
                } else if let match = swipes.firstIndex(where: { $0.utf8.elementsEqual(text.utf8) }) {
                    selected = match
                } else {
                    // A hand-edited mes may be newer than the whole swipe list.
                    // Preserve all candidates and their positional metadata.
                    selected = swipes.count
                    if info.indices.contains(selected) { info.insert(try bytes(["extra": extra]), at: selected) }
                    if variables?.indices.contains(selected) == true {
                        variables?.insert(Data("{}".utf8), at: selected)
                    }
                    swipes.append(text)
                }
                alternatives += swipes.count - 1
                item.removeValue(forKey: "swipes")
                item.removeValue(forKey: "swipe_info")
            } else { swipes = [text] }
            let contexts: [Int: StoryChatSwipeContext]
            if hasSwipes, !hidden || hearingField != nil {
                contexts = try StoryChatSwipeContext.decode(item[StoryChatSwipeContext.key], swipes: swipes, selected: selected)
                if !contexts.isEmpty { item.removeValue(forKey: StoryChatSwipeContext.key) }
                for index in contexts.keys.sorted() {
                    if let record = contexts[index], record.kind != .narrator, let extraActor = name(record.speaker),
                       seen.insert(extraActor).inserted { speakers.append(extraActor) }
                }
            } else { contexts = [:] }
            messages.append(.init(bytes: try bytes(item), name: author, text: text, kind: kind, hidden: hidden,
                                  swipes: swipes, selected: selected, info: info, variables: variables, carriesSwipeList: hasSwipes,
                                  contexts: contexts, model: extra["model"] as? String))
        }
        guard !messages.isEmpty else { throw StoryChatFileError.noMessages }
        let details = header?["chat_metadata"] as? Object ?? [:]
        let variables = (details["variables"] as? Object ?? [:]).compactMapValues(variableText)
        let player = name(header?["user_name"]) ?? name(messages.first { $0.kind == .user || $0.kind == .ooc }?.name) ?? "玩家"
        let character = name(header?["character_name"]) ?? speakers.first ?? "讲述者"
        var source = StoryChatImport(playerName: player, characterName: character, speakers: speakers,
                                     alternateCount: alternatives, linkedMediaCount: media,
                                     metadataKeys: details.keys.sorted(), header: try header.map(bytes),
                                     messages: messages, variables: variables)
        if let hearingField, let header {
            source.containsHearingArchive = true
            source.hearingArchive = try StoryChatHearingArchive.read(hearingField, header: header,
                                                                    rows: hearingRows, messages: messages)
            source.hearingPreview = source.hearingArchive?.preview
        }
        return source
    }
}

enum StoryChatRows {
    typealias Object = [String: Any]

    static func create(_ source: StoryChatImport, title: String, cast supplied: StoryCast? = nil,
                       restoreHearing: Bool = false, in db: Database) throws -> StorySession {
        let archive = restoreHearing ? source.hearingArchive : nil
        guard !restoreHearing || (archive != nil && supplied == nil) else { throw StoryTurnError.invalidAction }
        var cast = archive?.cast(player: source.playerName) ?? supplied
            ?? StoryCast(playerName: source.playerName, characterName: source.characterName)
        let originalNames = [source.characterName] + source.speakers.filter { $0 != source.characterName }
        if supplied == nil && archive == nil {
            for name in originalNames.dropFirst() { cast.add(.init(name: name)) }
        }
        try cast.validate()
        // A player can bind a local card with a different name. The old byline belongs
        // to the message, and the selected member ID belongs to the new conversation.
        let originalIDs = Dictionary(zip(originalNames, cast.members.map(\.id)), uniquingKeysWith: { first, _ in first })
        let entries = try cast.applying(to: .init()).initialCardEntries()
        cast.rememberOpeningIdentities()
        cast.discardCreationBooks()
        let id = UUID()
        let label = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let session = StorySession(id: id, bookID: "", versionID: "", bookTitle: label.isEmpty ? source.characterName : label,
                                   roleKind: .original, roleName: cast.activePersona?.name ?? source.playerName,
                                   premise: "", opening: "", presetID: nil, createdAt: Date(),
                                   profile: cast.applying(to: .init()))
        try StoryRows.insert(session, for: nil, in: db)
        try db.execute(sql: "UPDATE storySessions SET chatHeader=? WHERE id=?", arguments: [source.header, id.uuidString])
        for entry in entries {
            try StoryWorldBookRecord(entry: entry, sessionID: id).insert(db)
        }
        let header = try StoryChatJSONL.object(source.header)
        let metadata = header["chat_metadata"] as? Object
        let firstInContext = (metadata?["lastInContextMessageId"] as? Int).flatMap { id -> Int? in
            guard source.messages.indices.contains(id) else { return nil }
            return source.messages.prefix(id).filter { !$0.hidden }.count
        }
        var index = 0, sequence = 0
        while index < source.messages.count {
            try Task.checkCancellation()
            let first = source.messages[index]
            index += 1
            sequence += 1
            let frame = archive?.frames[sequence - 1]
            let user = first.kind == .user || first.kind == .ooc
            var reply: StoryChatImport.Message? = user ? nil : first
            let pair = first.kind == .user && !first.hidden && index < source.messages.count
                && source.messages[index].kind == .assistant
            if frame.map({ $0.kind == .pair }) ?? pair {
                reply = source.messages[index]
                index += 1
            }
            let kind: StoryMessageKind = user && reply != nil ? .pair : first.kind
            let speaker = reply.flatMap { row in
                originalIDs[row.name] ?? cast.members.first { $0.card.name == row.name || $0.card.promptName == row.name }?.id
            }
            let selected = reply?.selected ?? 0
            let variants = reply?.swipes ?? [""]
            if reply?.carriesSwipeList == true {
                try db.execute(sql: "INSERT INTO storyTurnFrames(sessionID,sequence,selected) VALUES(?,?,?)",
                               arguments: [id.uuidString, sequence, selected])
            }
            let baseReply = reply?.carriesSwipeList == true ? try StoryChatJSONL.object(reply?.bytes) : [:]
            for (ordinal, text) in variants.enumerated() {
                var envelope = StoryMessageEnvelope(kind: kind, player: user ? first.name : nil,
                    speaker: reply?.name, speakerID: speaker, originalUser: user ? first.bytes : nil,
                    originalReply: reply?.bytes, hidden: first.hidden,
                    lastInContextMessageID: index == source.messages.count ? firstInContext : nil)
                var action = user ? first.text : ""
                if user { envelope.userVariables = first.variables?.first }
                if let alternate = reply?.contexts[ordinal] {
                    envelope.kind = alternate.kind
                    envelope.speaker = alternate.speaker
                    envelope.speakerID = alternate.kind == .narrator ? nil : originalIDs[alternate.speaker]
                    if alternate.kind != .pair || alternate.originalUser != nil || !user {
                        action = alternate.action
                        envelope.player = alternate.player
                        envelope.originalUser = alternate.originalUser
                        envelope.userVariables = alternate.userVariables
                    }
                }
                frame?.variants[ordinal].apply(to: &envelope, members: cast.members)
                if let list = reply?.variables {
                    if list.indices.contains(ordinal) { envelope.replyVariables = list[ordinal] }
                    if ordinal == 0 {
                        // A non-nil empty tail also records an explicit empty list.
                        envelope.trailingReplyVariables = Array(list.dropFirst(variants.count))
                    }
                }
                if let reply, reply.carriesSwipeList {
                    envelope.swipeIndex = ordinal
                    var object = baseReply
                    object["swipe_id"] = ordinal
                    object["mes"] = text
                    if ordinal != selected {
                        // The active row's image, reasoning and generation details
                        // do not belong to another swipe with missing metadata.
                        for key in StoryChatJSONL.swipeFields { object.removeValue(forKey: key) }
                    }
                    if reply.info.indices.contains(ordinal) {
                        envelope.originalSwipe = reply.info[ordinal]
                        let payload = try JSONSerialization.jsonObject(with: reply.info[ordinal], options: [.fragmentsAllowed])
                        if var details = payload as? Object {
                            // A later edit may only update mes/extra on the active line.
                            // Keep that state when this line becomes a background swipe,
                            // without discarding fields known only to the original swipe.
                            for key in StoryChatJSONL.swipeFields {
                                if ordinal == selected, let latest = object[key] {
                                    if key == "extra", let newer = latest as? Object, let older = details[key] as? Object {
                                        details[key] = older.merging(newer) { _, current in current }
                                    } else {
                                        details[key] = latest
                                    }
                                }
                                if let value = details[key] { object[key] = value }
                            }
                            if ordinal == selected { envelope.originalSwipe = try StoryChatJSONL.bytes(details) }
                        } else if ordinal != selected, let saved = reply.contexts[ordinal]?.swipeFields {
                            let fields = try StoryChatJSONL.object(saved)
                            for key in StoryChatJSONL.swipeFields { object[key] = fields[key] }
                        }
                    }
                    if ordinal == 0, reply.info.count > variants.count {
                        envelope.trailingSwipeInfo = Array(reply.info.dropFirst(variants.count))
                    }
                    envelope.originalReply = try StoryChatJSONL.bytes(object)
                }
                // Imported text has no native model origin or verified memory sidecar.
                let turn = StoryTurn(id: UUID(), sequence: sequence, action: action, narration: text, envelope: envelope)
                let archive = StoryReplyArchive(turn: turn, consequence: String((reply == nil ? first.text : text).suffix(80)))
                if ordinal == selected {
                    _ = try archive.insert(sessionID: id, turnID: turn.id, in: db)
                } else {
                    try archive.saveChoice(sessionID: id, ordinal: ordinal, in: db)
                }
            }
        }
        try LibraryStore.saveVariables(.init(sessionID: id, values: source.variables), in: db)
        try Task.checkCancellation()
        return session
    }

    static func export(_ id: UUID, mode: StoryChatExportMode, display: StoryRegexPipeline, in db: Database) throws -> Data {
        guard let row = try Row.fetchOne(db, sql: "SELECT * FROM storySessions WHERE id=?", arguments: [id.uuidString])
        else { throw StoryTurnError.unavailableSession }
        let session = try StoryRows.decode(row)
        let date = ISO8601DateFormatter()
        let turns = try StoryTurnRows.list(sessionID: id, in: db)
        if mode == .withHearing {
            return try StoryChatHearingArchive.export(session, turns: turns, in: db)
        }
        if mode == .visibleDialogue {
            return try dialogue(session, turns: turns, display: display)
        }
        var header = try StoryChatJSONL.object(row["chatHeader"] as Data?)
        header.removeValue(forKey: StoryChatHearingArchive.key)
        if header["user_name"] == nil { header["user_name"] = session.playerName }
        if header["character_name"] == nil { header["character_name"] = session.characterName }
        if header["create_date"] == nil { header["create_date"] = date.string(from: session.createdAt) }
        var metadata = try StoryTavernChatMetadata.exporting(header["chat_metadata"] as? Object ?? [:],
                                                             updates: row["browserMetadata"])
        if let visibleID = turns.reversed().first(where: {
            !$0.isSystem && $0.modelName != nil && $0.envelope?.lastInContextMessageID != nil
        })?.envelope?.lastInContextMessageID {
            // JSONL indices also include is_system rows. Map the visible ID back
            // without updating or dropping unrelated metadata in the file header.
            var physical = 0, visible = 0
            for turn in StoryTavernChatProjection.includingOpening(turns, session: session) {
                let count = turn.messageKind == .pair ? 2 : 1
                if !turn.isSystem {
                    if visibleID < visible + count {
                        metadata["lastInContextMessageId"] = physical + visibleID - visible
                        break
                    }
                    visible += count
                }
                physical += count
            }
        }
        let variables = try LibraryStore.variables(id, in: db).values
        if metadata["variables"] != nil || !variables.isEmpty {
            let original = metadata["variables"] as? Object ?? [:]
            var merged: Object = [:]
            for (key, value) in variables {
                if let raw = original[key], StoryChatJSONL.variableText(raw) == value { merged[key] = raw }
                else { merged[key] = value }
            }
            metadata["variables"] = merged
        }
        if let selected = StoryQuickReplySetStore.load(for: session).chat {
            metadata["quickReply"] = selected.merging(into: metadata["quickReply"])
        }
        header["chat_metadata"] = metadata
        var data = try StoryChatJSONL.bytes(header)
        func emit(_ row: Object) throws {
            data.append(10)
            data.append(try StoryChatJSONL.bytes(row))
        }
        func message(_ original: Data?, user: Bool, hidden: Bool, name: String, text: String, timestamp: Date?) throws -> Object {
            var row = try StoryChatJSONL.object(original)
            row["name"] = name
            row["is_user"] = user
            row["is_system"] = hidden
            row["mes"] = text
            if row["send_date"] == nil { row["send_date"] = date.string(from: timestamp ?? session.createdAt) }
            if row["extra"] == nil { row["extra"] = Object() }
            return row
        }
        if let greeting = session.displayOpening, !greeting.isEmpty {
            try emit(message(nil, user: false, hidden: false, name: session.openingSpeakerName, text: greeting, timestamp: session.createdAt))
        }
        for turn in turns {
            try Task.checkCancellation()
            let info = turn.envelope
            if let action = turn.userText {
                var user = try message(info?.originalUser, user: true, hidden: turn.isSystem,
                                       name: turn.playerName ?? session.playerName, text: action, timestamp: info?.timestamp)
                if turn.messageKind == .ooc {
                    var extra = user["extra"] as? Object ?? [:]
                    extra["type"] = "ooc"
                    user["extra"] = extra
                }
                if let bytes = info?.userVariables {
                    var variables = user["variables"] as? [Any] ?? []
                    let edited = try JSONSerialization.jsonObject(with: bytes, options: [.fragmentsAllowed])
                    if variables.isEmpty { variables.append(edited) } else { variables[0] = edited }
                    user["variables"] = variables
                }
                try emit(user)
            }
            guard let text = turn.assistantText else { continue }
            var reply = try message(info?.originalReply, user: false, hidden: turn.isSystem,
                                    name: turn.speakerName ?? session.characterName, text: text, timestamp: info?.timestamp)
            var extra = reply["extra"] as? Object ?? [:]
            if turn.messageKind == .narrator { extra["type"] = "narrator" }
            else if extra["type"] as? String == "narrator", turn.messageKind != .system { extra.removeValue(forKey: "type") }
            if let model = turn.modelName { extra["model"] = model }
            reply["extra"] = extra
            let choices = try StoryReplyRows.alternatives(turn.sequence, sessionID: id, in: db)
            // A lone swipe_id is not a candidate list. Leave its opaque fields
            // in the original row until there really are multiple replies.
            let hasSwipes = !choices.isEmpty || info?.originalSwipe != nil || info?.swipeIndex != nil
            let selected = hasSwipes ? try StoryReplyRows.selected(turn.sequence, sessionID: id, in: db) : 0
            var all = choices.map { ($0.0, $0.1.turn) }
            all.append((selected, turn))
            all.sort { $0.0 < $1.0 }
            let tail = all.compactMap { $0.1.envelope?.trailingReplyVariables }.first
            if tail != nil || all.contains(where: { $0.1.envelope?.replyVariables != nil }) {
                var slots = all.map { $0.1.envelope?.replyVariables }
                if tail?.isEmpty != false {
                    while let last = slots.last, last == nil { slots.removeLast() }
                }
                let values = slots.map { $0 ?? Data("{}".utf8) } + (tail ?? [])
                reply["variables"] = try values.map {
                    try JSONSerialization.jsonObject(with: $0, options: [.fragmentsAllowed])
                }
            }
            if hasSwipes {
                reply["swipe_id"] = all.firstIndex { $0.0 == selected } ?? 0
                reply["swipes"] = all.map { $0.1.narration }
                var separateFields: [Int: Object] = [:]
                var metadata = try all.enumerated().map { index, candidate -> Any in
                    let (slot, item) = candidate
                    let itemRow = try StoryChatJSONL.object(item.envelope?.originalReply)
                    var original: Object = [:]
                    if let bytes = item.envelope?.originalSwipe {
                        let raw = try JSONSerialization.jsonObject(with: bytes, options: [.fragmentsAllowed])
                        guard let fields = raw as? Object else {
                            // An opaque slot cannot carry a dictionary as well. Keep
                            // the author's value and bind the inactive row's own
                            // fields to the same verified swipe as its action.
                            if slot != selected {
                                let fields = itemRow.filter { StoryChatJSONL.swipeFields.contains($0.key) }
                                if !fields.isEmpty { separateFields[index] = fields }
                            }
                            return raw
                        }
                        original = fields
                    }
                    for key in StoryChatJSONL.swipeFields where original[key] == nil { original[key] = itemRow[key] }
                    if original["send_date"] == nil { original["send_date"] = date.string(from: item.envelope?.timestamp ?? session.createdAt) }
                    if original["extra"] == nil { original["extra"] = Object() }
                    if let model = item.modelName, var extra = original["extra"] as? Object {
                        extra["model"] = model
                        original["extra"] = extra
                    }
                    return original
                }
                for data in all.compactMap({ $0.1.envelope?.trailingSwipeInfo }).first ?? [] {
                    metadata.append(try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]))
                }
                reply["swipe_info"] = metadata
                let contexts = try StoryChatSwipeContext.encode(all, selected: selected, session: session, separateFields: separateFields)
                if !contexts.isEmpty, reply[StoryChatSwipeContext.key] == nil {
                    reply[StoryChatSwipeContext.key] = contexts
                }
            }
            try emit(reply)
        }
        return data
    }

    /// Reconstruct just the visible rows from the transcript. Never start with
    /// the full archive and try to enumerate all known private extension keys.
    private static func dialogue(_ session: StorySession, turns: [StoryTurn], display: StoryRegexPipeline) throws -> Data {
        let header: Object = ["user_name": session.playerName, "character_name": session.characterName,
                              "create_date": ISO8601DateFormatter().string(from: session.createdAt), "chat_metadata": Object()]
        var data = try StoryChatJSONL.bytes(header)
        let depths = StoryRegexPipeline.visibleMessageDepths(in: turns)
        for turn in StoryTavernChatProjection.includingOpening(turns, session: session) where !turn.isSystem {
            try Task.checkCancellation()
            let display = display.forHistory(turn)
            let depth = turns.count - turn.sequence
            if let raw = turn.userText {
                let rendered = display.apply(.display, to: raw, placement: .action, depth: depth,
                                             visibleMessageDepth: depths[turn.sequence].action)
                let user = StoryFrontendBlockParser.narrativeProse(in: rendered)
                if !user.isEmpty {
                    let extra = turn.messageKind == .ooc ? ["type": "ooc"] : [:]
                    data.append(10)
                    data.append(try StoryChatJSONL.bytes(["name": turn.playerName ?? session.playerName,
                        "is_user": true, "is_system": false, "mes": user, "extra": extra]))
                }
            }
            if let raw = turn.assistantText {
                let prose = StoryThinkingExtractor.extract(from: raw, allowUnclosed: true).prose
                let level = turn.sequence == 0 ? depths.opening : depths[turn.sequence].narration
                let rendered = display.displayText(prose, depth: depth, visibleMessageDepth: level)
                let text = StoryFrontendBlockParser.narrativeProse(in: rendered)
                guard !text.isEmpty else { continue }
                let extra = turn.messageKind == .narrator ? ["type": "narrator"] : [:]
                data.append(10)
                data.append(try StoryChatJSONL.bytes(["name": turn.speakerName ?? session.characterName,
                    "is_user": false, "is_system": false, "mes": text, "extra": extra]))
            }
        }
        guard data.contains(10) else { throw StoryChatFileError.noMessages }
        return data
    }
}
