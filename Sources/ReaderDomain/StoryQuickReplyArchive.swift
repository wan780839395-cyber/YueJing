import Foundation

public struct StoryQuickReplySetExport: Sendable {
    public let data: Data
    public let count: Int
    public let automatic: Int
    public let repairedIDs: Int
    public let mixedSettings: Bool
}

extension StoryQuickAction {
    typealias ReplyObject = [String: Any]

    static func normalizedReplySet(_ raw: ReplyObject) throws -> ReplyObject {
        if raw["qrList"] is [ReplyObject] { return raw }
        guard let legacy = raw["quickReplySlots"] as? [ReplyObject] else { throw StoryGenerationError.unsupported }
        let flags = [
            "hidden": "isHidden", "autoExecute_appStartup": "executeOnStartup",
            "autoExecute_userMessage": "executeOnUser", "autoExecute_botMessage": "executeOnAi",
            "autoExecute_chatLoad": "executeOnChatChange", "autoExecute_groupMemberDraft": "executeOnGroupMemberDraft",
            "autoExecute_newChat": "executeOnNewChat", "autoExecute_beforeGeneration": "executeBeforeGeneration"
        ]
        var result = raw
        result.removeValue(forKey: "quickReplySlots")
        result["version"] = 2
        for (old, new) in [("quickActionEnabled", "disableSend"), ("placeBeforeInputEnabled", "placeBeforeInput"),
                           ("AutoInputInject", "injectInput")] {
            let value = result.removeValue(forKey: old) as? Bool ?? false
            result[new] = value
        }
        result["qrList"] = legacy.enumerated().map { index, value -> ReplyObject in
            var row = value
            row["id"] = index + 1
            let message = row.removeValue(forKey: "mes") as? String ?? ""
            row["message"] = message
            for (old, new) in flags {
                let flag = row.removeValue(forKey: old) as? Bool ?? false
                row[new] = flag
            }
            return row
        }
        return result
    }

    /// Consume a previous occurrence only once. Two intentional blanks in a
    /// single file still occupy two slots and /qr indices remain unchanged.
    public static func mergingQuickReplies(_ actions: [Self], into installed: [Self]) -> [Self] {
        var available = [StoryQuickReplyDefinition: Int]()
        for source in installed.compactMap(\.quickReply) { available[source, default: 0] += 1 }
        var merged = installed
        for action in actions {
            guard let source = action.quickReply else { continue }
            if let count = available[source], count > 0 { available[source] = count - 1 }
            else { merged.append(action) }
        }
        return merged
    }

    /// The complete library is not a set. Select one name and serialize only
    /// that source's button order, never the current speaker, grants or states.
    public static func exportQuickReplySet(_ name: String, from library: [Self], as outputName: String,
                                           includingExtensions: Bool = false) throws -> StoryQuickReplySetExport {
        let buttons = library.compactMap(\.quickReply).filter { $0.setName == name }
        guard let first = buttons.first, outputName.contains(where: { !$0.isWhitespace }) else {
            throw StoryGenerationError.unsupported
        }
        let localOnly: Set<String> = [
            "offersEventPreviews", "showInComposer", "autoApplyLocalVariables", "activeSetScopes", "quickReply"
        ]
        func exportable(_ object: ReplyObject, known: Set<String>) -> ReplyObject {
            StoryTavernHostData.sanitized(object.filter { !localOnly.contains($0.key) && (includingExtensions || known.contains($0.key)) })
        }
        let set = try StoryChatJSONL.object(first.setAttributes)
        var result = exportable(set, known: ["color", "onlyBorderColor", "idIndex"])
        result["version"] = 2
        result["name"] = outputName
        result["disableSend"] = first.disableSend
        result["placeBeforeInput"] = first.placeBeforeInput
        result["injectInput"] = first.injectInput
        let flags = StoryQuickReplyEvent.allCases.map(\.rawValue)
        let fields = Set(["id", "icon", "showLabel", "label", "title", "message", "contextList", "preventAutoExecute",
                          "isHidden", "automationId"] + flags)
        let input = try buttons.map { try StoryChatJSONL.object($0.source) }
        let reserved = Set(input.compactMap { $0["id"] as? Int })
        var used = Set<Int>(), next = 1, repaired = 0
        var rows: [ReplyObject] = []
        for (button, original) in zip(buttons, input) {
            var row = exportable(original, known: fields)
            if let id = original["id"] as? Int, id > 0, used.insert(id).inserted {
                row["id"] = id
            } else {
                while reserved.contains(next) || used.contains(next) { next += 1 }
                row["id"] = next
                used.insert(next)
                repaired += 1
            }
            if row["label"] == nil { row["label"] = "" }
            row["message"] = button.message
            row["isHidden"] = button.hidden
            rows.append(row)
        }
        result["qrList"] = rows
        result["idIndex"] = max(used.max() ?? 0, set["idIndex"] as? Int ?? 0)
        let mixed = buttons.contains {
            $0.disableSend != first.disableSend || $0.placeBeforeInput != first.placeBeforeInput ||
            $0.injectInput != first.injectInput || $0.setAttributes != first.setAttributes
        }
        let triggers = buttons.filter { !$0.events.isEmpty || $0.beforeGeneration || $0.automationID != nil }.count
        let bytes = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
        return .init(data: bytes, count: rows.count, automatic: triggers, repairedIDs: repaired, mixedSettings: mixed)
    }
}
