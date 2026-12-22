import Foundation

/// World Info is a portable list of definitions, separate from the branch ledger.
/// Only entry-local extension fields can accompany an export. A book header may
/// describe unrelated entries, a full card or a plugin, and is never copied.
enum StoryWorldBookJSON {
    typealias Object = [String: Any]
    static let extensionKey = "yuejing_world_info_v1"

    private static let modeled: Set<String> = [
        "uid", "id", "displayindex", "key", "keys", "keysecondary", "secondarykeys", "name", "comment",
        "content", "enabled", "disable", "constant", "selective", "selectivelogic", "order", "insertionorder",
        "position", "role", "depth", "scandepth", "casesensitive", "matchwholewords", "includenames",
        "probability", "useprobability", "preventrecursion", "excluderecursion", "delayuntilrecursion",
        "recursive", "recursivescanning", "sticky", "cooldown", "delay", "group", "groupweight",
        "groupoverride", "usegroupscoring", "ignorebudget", "outletname", "automationid", "triggers", "generationtypes",
        "characterfilter", "matchpersonadescription", "matchcharacterdescription", "matchcharacterpersonality",
        "matchscenario", "matchcharacterdepthprompt", "matchcreatornotes", "extensions", "yuejingworldinfov1"
    ]

    // Unknown data is opt-in even after filtering. Do not let an obsolete alias
    // override an edit on another reader, or copy a second hidden book.
    static func authorFields(in row: Object) -> Data? {
        func canonical(_ key: String) -> String {
            key.lowercased().filter { $0.isLetter || $0.isNumber }
        }
        func unmodeled(_ fields: Object) -> Object {
            fields.filter { !modeled.contains(canonical($0.key)) }
        }
        func filterValue(_ value: Any) -> Any? {
            if let fields = value as? Object {
                var result = Object()
                for (key, item) in fields {
                    let name = canonical(key)
                    guard !["key", "url", "api", "host", "endpoint", "connection", "proxy", "credentials", "auth",
                            "profile", "source", "headers", "owner", "private", "code", "js", "html", "book",
                            "entries", "characterbook", "originaldata", "history", "data", "metadata", "variables",
                            "commentary", "automationid", "sessionid", "speakerid", "speakercardid", "personaid",
                            "sourcecard", "sourcebook", "sourceentryid", "sourceid"].contains(name),
                          !["script", "secret", "password", "token", "apikey", "cookie", "webhook",
                            "authorization", "endpoint", "privatekey"].contains(where: { name.contains($0) }),
                          !name.hasSuffix("url"), !key.contains("://") else { continue }
                    result[key] = filterValue(item)
                }
                return result
            }
            if let values = value as? [Any] { return values.compactMap(filterValue) }
            if let text = value as? String {
                let lower = text.lowercased()
                if lower.contains("://") || lower.contains("javascript:") || lower.contains("<script")
                    || lower.contains("bearer ") || lower.hasPrefix("sk-") { return nil }
            }
            return value
        }
        var extras = unmodeled(row)
        if let ext = row["extensions"] as? Object {
            let other = unmodeled(ext)
            if !other.isEmpty { extras["extensions"] = other }
        }
        guard !extras.isEmpty,
              var filtered = filterValue(StoryTavernHostData.sanitized(extras)) as? Object else { return nil }
        if let ext = filtered["extensions"] as? Object, ext.isEmpty { filtered.removeValue(forKey: "extensions") }
        guard !filtered.isEmpty else { return nil }
        return try? JSONSerialization.data(withJSONObject: filtered, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    private static func position(_ row: StoryWorldBookRecord, _ t: StoryWorldBook.Triggers) -> Int {
        if t.outletName != nil { return 7 }
        if t.injectionDepth != nil { return 4 }
        switch row.position {
        case .beforePreset: return t.originalPlacement == 5 ? 5 : 0
        case .afterPreset: return 1
        case .beforeHistory: return 2
        case .afterHistory: return t.originalPlacement == 6 ? 6 : 3
        }
    }

    static func encode(_ row: StoryWorldBookRecord, uid: Int, displayIndex: Int, extras: Bool) throws -> Object {
        let t = row.triggers ?? .init()
        var output = Object()
        if extras, let data = t.authorFields {
            // Re-apply the same filter when reading a persisted snapshot.
            let fields = try JSONSerialization.jsonObject(with: data) as? Object
            if let fields, let filtered = authorFields(in: fields) {
                output = try JSONSerialization.jsonObject(with: filtered) as? Object ?? [:]
            }
        }
        let native = t.messageDepth != true
        output["uid"] = uid
        output["displayIndex"] = displayIndex
        output["comment"] = t.label ?? ""
        output["key"] = row.keywords
        output["keysecondary"] = t.secondaryKeywords
        output["content"] = row.content
        output["constant"] = row.constant
        output["disable"] = !row.enabled
        output["selective"] = t.selective
        output["selectiveLogic"] = t.selectiveLogic
        output["order"] = row.priority
        output["position"] = position(row, t)
        output["scanDepth"] = row.scanDepth
        output["depth"] = t.injectionDepth ?? 4
        output["role"] = t.injectionRole == "assistant" ? 2 : t.injectionRole == "user" ? 1 : 0
        output["outletName"] = t.outletName ?? ""
        output["automationId"] = t.automationID
        output["caseSensitive"] = t.caseSensitive
        output["matchWholeWords"] = t.matchWholeWords
        output["includeNames"] = t.includeNames
        output["useProbability"] = t.useProbability ?? true
        output["probability"] = t.probability
        output["sticky"] = t.sticky
        output["cooldown"] = t.cooldown
        output["delay"] = t.delay
        output["preventRecursion"] = native ? t.excludeRecursion == true : t.preventRecursion
        output["excludeRecursion"] = native ? t.preventRecursion : t.excludeRecursion == true
        output["recursive"] = t.recursive
        if t.delayUntilRecursion == true, let level = t.recursionLevel, level > 0 {
            output["delayUntilRecursion"] = level
        } else {
            output["delayUntilRecursion"] = t.delayUntilRecursion == true
        }
        output["group"] = t.effectiveScoringGroups.joined(separator: ", ")
        output["useGroupScoring"] = t.useGroupScoring ?? native
        output["groupWeight"] = t.groupWeight ?? 100
        output["groupOverride"] = t.groupOverride == true
        output["ignoreBudget"] = t.ignoreBudget == true
        output["triggers"] = t.generationTypes ?? []
        if t.filterNames != nil || t.filterTags != nil || t.excludeFilter != nil {
            let filter: Object = ["names": t.filterNames ?? [], "tags": t.filterTags ?? [], "isExclude": t.excludeFilter == true]
            output["characterFilter"] = filter
        }
        output["matchPersonaDescription"] = t.matchPersona == true
        output["matchCharacterDescription"] = t.matchDescription == true
        output["matchCharacterPersonality"] = t.matchPersonality == true
        output["matchScenario"] = t.matchScenario == true
        output["matchCharacterDepthPrompt"] = t.matchNote == true
        output["matchCreatorNotes"] = t.matchCreatorNotes == true

        var local: Object = ["group": row.groupName ?? ""]
        if t.injectionDepth != nil || t.outletName != nil { local["relativePosition"] = row.position.rawValue }
        if native { local["scanByTurn"] = true }
        if row.spoilerGuard { local["spoilerGuard"] = true }
        if row.isIdentityBound { local["privateOrigin"] = true }
        local["tokenBudget"] = t.bookTokenBudget
        var extensions = output["extensions"] as? Object ?? [:]
        extensions[extensionKey] = local
        output["extensions"] = extensions
        return output
    }

    static func encode(_ rows: [StoryWorldBookRecord], extras: Bool) throws -> Data {
        guard !rows.isEmpty else { throw StoryWorldBookExportError.empty }
        // Keep valid numeric World Info IDs where possible. Multiple source
        // books can each have a uid 0. Give collisions and values outside
        // JavaScript's Number.MAX_SAFE_INTEGER their own unused numeric ID.
        let ids = rows.map { row -> Int? in
            guard let raw = row.triggers?.sourceEntryID, let value = Int(raw),
                  value >= 0, value <= 9_007_199_254_740_991 else { return nil }
            return value
        }
        let reserved = Set(ids.compactMap { $0 })
        var entries = Object(), next = 0
        for (index, row) in rows.enumerated() {
            try Task.checkCancellation()
            let uid: Int
            if let original = ids[index], entries[String(original)] == nil { uid = original }
            else {
                while reserved.contains(next) || entries[String(next)] != nil { next += 1 }
                uid = next
                next += 1
            }
            entries[String(uid)] = try encode(row, uid: uid, displayIndex: index, extras: extras)
        }
        var root: Object = ["entries": entries]
        if let name = rows.first?.groupName, rows.allSatisfy({ $0.groupName == name }) { root["name"] = name }
        if let budget = rows.first?.triggers?.bookTokenBudget,
           rows.allSatisfy({ $0.triggers?.bookTokenBudget == budget }) { root["token_budget"] = budget }
        return try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }
}
