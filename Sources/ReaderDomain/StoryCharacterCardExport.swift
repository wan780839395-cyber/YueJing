import Foundation

/// A detached JSON snapshot. The export path accepts one card, never a cast, model or session.
public struct StoryCharacterCardExport: Sendable {
    public let data: Data
    public let version: String
    public let usedOriginal: Bool
    public let includesOriginalBook: Bool
    public let includesHelperData: Bool
    public let removedCredentialFields: Bool
    public internal(set) var hasPNGSource = false
    public internal(set) var pngData: Data?
    public var fileData: Data { pngData ?? data }

    mutating func prepareImage(original: Data?, requested: Bool) throws {
        hasPNGSource = original?.starts(with: StoryCharacterCardPNG.signature) == true
        guard requested else { return }
        guard let original, hasPNGSource else { throw StoryCharacterCardExportError.sourceUnavailable }
        let result = try StoryCharacterCardPNG.embedding(data, version: version, in: original)
        let reloaded = try StoryTavernCardParser.sourceDocument(result).card
        let metadata = try StoryTavernCardParser.sourceDocument(data).card
        guard reloaded.fields == metadata.fields else { throw StoryCharacterCardExportError.invalidOutput }
        pngData = result
    }
}

public enum StoryCharacterCardExportError: LocalizedError, Equatable, Sendable {
    case invalidName, sourceUnavailable, incompatibleRules, invalidOutput

    public var errorDescription: String? {
        switch self {
        case .invalidName: return "请先填写角色名。"
        case .sourceUnavailable: return "无法读取或校验原卡。可以关闭「保留原卡扩展」，仅用当前人物资料导出。"
        case .incompatibleRules: return "本局正则和原卡无法逐条对应，未生成文件。原卡和本局都已保留。若只需要本局资料和规则，可以关闭「保留原卡扩展」再导出。"
        case .invalidOutput: return "导出内容无法重新读成相同的角色资料，未生成文件。"
        }
    }
}

public extension StoryCharacterCardArchive {
    /// This only reads the verified original. Deleting or corrupting it must never silently
    /// produce a lossy export; the caller can explicitly request a fields-only V3 instead.
    func exportEditedCard(_ fields: StoryCardFields, preservingOriginal: Bool = true,
                          includingHelperData: Bool = false, includingPNG: Bool = false) throws -> StoryCharacterCardExport {
        try Task.checkCancellation()
        guard !fields.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw StoryCharacterCardExportError.invalidName
        }
        let source: StoryTavernCardParser.SourceDocument?
        var originalData: Data?
        if preservingOriginal, let id = fields.sourceID {
            do {
                let data = try original(id: id)
                source = try StoryTavernCardParser.sourceDocument(data)
                originalData = data
            } catch is CancellationError { throw CancellationError() }
            catch { throw StoryCharacterCardExportError.sourceUnavailable }
        } else {
            source = nil
        }
        var writer = StoryCardJSONWriter(includeHelper: includingHelperData && source != nil)
        var output = try writer.write(fields, source: source)
        try output.prepareImage(original: originalData, requested: includingPNG)
        return output
    }
}

struct StoryCardJSONWriter {
    typealias Object = [String: Any]
    let includeHelper: Bool
    var hasHelper = false
    var removedCredentials = false

    mutating func write(_ fields: StoryCardFields, source: StoryTavernCardParser.SourceDocument?) throws
    -> StoryCharacterCardExport {
        var root = source?.root ?? [:]
        let base = source?.card.fields
        var body: Object
        if let nested = root["data"] as? Object {
            body = nested
            // Some mixed V1/V2 files expose these only on the root. Readers that inspect
            // data alone should see the same original arrays and book as our import.
            for key in ["nickname", "tags", "alternate_greetings", "group_only_greetings",
                        "creator_notes_multilingual", "character_book"] {
                if body[key] == nil || body[key] is NSNull, let value = root[key], !(value is NSNull) {
                    body[key] = value
                }
            }
        } else {
            // V1 and flat legacy aliases become the data payload of a complete V3 card.
            body = root
            root = [:]
        }
        let v2 = root["spec"] as? String == "chara_card_v2"
        let spec = v2 ? "chara_card_v2" : "chara_card_v3"
        if root["spec"] as? String != spec || !(root["spec_version"] is String) {
            root["spec_version"] = v2 ? "2.0" : "3.0"
        }
        root["spec"] = spec
        // Do not normalize untouched arrays, aliases, author translations or extension metadata.
        // Update a legacy mirror only when the corresponding field was explicitly edited.
        func patch(_ key: String, _ value: Any?, changed: Bool, alias: String? = nil, required: Bool = true) {
            if changed || (required && (body[key] == nil || body[key] is NSNull)) {
                body[key] = value
            }
            guard changed else { return }
            if root[key] != nil { root[key] = value }
            if let alias {
                if root[alias] != nil { root[alias] = value }
                if body[alias] != nil { body[alias] = value }
            }
        }
        patch("name", fields.name, changed: base?.name != fields.name, alias: "char_name")
        patch("nickname", fields.nickname, changed: base?.nickname != fields.nickname, required: false)
        patch("description", fields.description, changed: base?.description != fields.description, alias: "char_persona")
        patch("personality", fields.personality, changed: base?.personality != fields.personality)
        patch("scenario", fields.scenario, changed: base?.scenario != fields.scenario, alias: "world_scenario")
        patch("first_mes", fields.firstMessage, changed: base?.firstMessage != fields.firstMessage, alias: "char_greeting")
        patch("mes_example", fields.mesExample, changed: base?.mesExample != fields.mesExample, alias: "example_dialogue")
        patch("system_prompt", fields.systemPrompt, changed: base?.systemPrompt != fields.systemPrompt)
        patch("post_history_instructions", fields.postHistoryInstructions,
              changed: base?.postHistoryInstructions != fields.postHistoryInstructions)
        patch("alternate_greetings", fields.alternateGreetings, changed: base?.alternateGreetings != fields.alternateGreetings)
        patch("group_only_greetings", fields.groupOnlyGreetings ?? [],
              changed: base?.groupOnlyGreetings != fields.groupOnlyGreetings, required: !v2)
        patch("creator", fields.creator ?? "", changed: base?.creator != fields.creator)
        patch("creator_notes", fields.creatorNotes ?? "", changed: base?.creatorNotes != fields.creatorNotes,
              alias: "creatorcomment")
        patch("character_version", fields.characterVersion ?? "", changed: base?.characterVersion != fields.characterVersion)
        patch("tags", fields.tags ?? [], changed: base?.tags != fields.tags)
        if base == nil { body["creator_notes_multilingual"] = fields.translatedNotes }

        var outer = root["extensions"] as? Object ?? [:]
        var inner = body["extensions"] as? Object ?? [:]
        if let base {
            // An older import could skip an entire mixed binding. A later
            // regular rule can have the same ID, name and body as its first row.
            if let bound = fields.boundRegexCount, bound != base.boundRegexCount {
                throw StoryCharacterCardExportError.incompatibleRules
            }
            try updateSwitches(fields.regexRules, legacy: fields.boundRegexCount == nil, outer: &outer, inner: &inner)
            if root["extensions"] is Object { root["extensions"] = outer }
            // ST reads data.extensions. Older cards also put some fields only at the root.
            inner = outer.merging(inner) { old, new in new is NSNull ? old : new }
        } else {
            if let depth = fields.depthPrompt {
                inner["depth_prompt"] = ["prompt": depth.prompt, "role": depth.role, "depth": depth.depth] as Object
            }
            if !fields.regexRules.isEmpty { inner["regex_scripts"] = fields.regexRules.map(Self.portableRule) }
        }
        body["extensions"] = inner
        for key in ["assets", "avatar", "avatar_url"] {
            root.removeValue(forKey: key)
            body.removeValue(forKey: key)
        }
        root["data"] = body
        try Task.checkCancellation()
        let safe = try filtered(root)
        let data = try JSONSerialization.data(withJSONObject: safe, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        try Task.checkCancellation()
        let roundTrip = try StoryTavernCardParser.parse(data: data)
        guard roundTrip.name == fields.name, roundTrip.nickname == fields.nickname,
              roundTrip.description == fields.description, roundTrip.personality == fields.personality,
              roundTrip.scenario == fields.scenario, roundTrip.mesExample == fields.mesExample,
              roundTrip.firstMessage == fields.firstMessage, roundTrip.alternateGreetings == fields.alternateGreetings,
              roundTrip.groupOnlyGreetings == (fields.groupOnlyGreetings ?? []),
              roundTrip.systemPrompt == fields.systemPrompt,
              roundTrip.postHistoryInstructions == fields.postHistoryInstructions,
              roundTrip.regexRules.map(\.enabled) == fields.regexRules.map(\.enabled),
              includeHelper || roundTrip.helperScripts.isEmpty else {
            throw StoryCharacterCardExportError.invalidOutput
        }
        return .init(data: data, version: v2 ? "V2" : "V3", usedOriginal: source != nil,
                     includesOriginalBook: roundTrip.fields.hasEmbeddedBook,
                     includesHelperData: hasHelper, removedCredentialFields: removedCredentials)
    }

    /// Match the parser's two lists in order, skipping exactly the same unreadable rows.
    /// Duplicate names and script IDs are possible, so a lookup by either could toggle the wrong rule.
    private func updateSwitches(_ rules: [StoryRegexRule], legacy: Bool, outer: inout Object, inner: inout Object) throws {
        var next = 0
        func patched(_ rows: [Any]) throws -> [Any] {
            try rows.map { row in
                guard var copy = row as? Object, let parsed = StoryTavernCardParser.regexRule(copy) else { return row }
                guard rules.indices.contains(next) else { throw StoryCharacterCardExportError.incompatibleRules }
                let edited = rules[next]
                next += 1
                guard Self.sameRuleIgnoringSwitch(parsed, edited, legacy: legacy) else {
                    throw StoryCharacterCardExportError.incompatibleRules
                }
                guard parsed.enabled != edited.enabled else { return row }
                copy["disabled"] = !edited.enabled
                return copy
            }
        }
        for key in ["regex_scripts", "SPreset"] {
            let atRoot = inner[key] == nil || inner[key] is NSNull
            let value = atRoot ? outer[key] : inner[key]
            let updated: Any
            if key == "regex_scripts", let rows = value as? [Any] {
                updated = try patched(rows)
            } else if key == "SPreset", var settings = value as? Object,
                      var binding = settings["RegexBinding"] as? Object, let rows = binding["regexes"] as? [Any] {
                binding["regexes"] = try patched(rows)
                settings["RegexBinding"] = binding
                updated = settings
            } else { continue }
            if atRoot { outer[key] = updated } else { inner[key] = updated }
        }
        guard next == rules.count else { throw StoryCharacterCardExportError.incompatibleRules }
    }

    /// Never silently export the original when a scoped save changed a depth,
    /// placement, name or template. A fields-only export can represent that edit.
    static func sameRuleIgnoringSwitch(_ parsed: StoryRegexRule, _ edited: StoryRegexRule, legacy: Bool) -> Bool {
        var copy = portableRule(parsed)
        copy["disabled"] = !edited.enabled
        // Even snapshots that already know the bound tail can predate the
        // distinction between [] and omission. Keep the verified source row.
        if parsed.explicitEmptyPlacement == true, edited.explicitEmptyPlacement == nil, edited.placement.isEmpty {
            copy.removeValue(forKey: "placement")
        }
        if legacy && edited.scriptID == nil { copy.removeValue(forKey: "id") }
        if legacy && edited.runOnEdit == nil { copy.removeValue(forKey: "runOnEdit") }
        guard let expected = try? JSONSerialization.data(withJSONObject: copy, options: .sortedKeys),
              let actual = try? JSONSerialization.data(withJSONObject: portableRule(edited), options: .sortedKeys) else {
            return false
        }
        return expected == actual
    }

    static func portableRule(_ rule: StoryRegexRule) -> Object {
        var result: Object = [
            "scriptName": rule.name, "findRegex": rule.pattern, "replaceString": rule.replacement,
            "trimStrings": rule.trimStrings, "substituteRegex": rule.substituteRegex,
            "disabled": !rule.enabled,
            "promptOnly": rule.stages.contains(.promptHistory), "markdownOnly": rule.stages.contains(.display)
        ]
        if !rule.placement.isEmpty || rule.explicitEmptyPlacement == true { result["placement"] = rule.placement }
        result["id"] = rule.scriptID
        result["runOnEdit"] = rule.runOnEdit
        result["minDepth"] = rule.minDepth
        result["maxDepth"] = rule.maxDepth
        return result
    }

    // Only well-known structured keys are recognizable. Free text, links and opaque plugin
    // payloads remain the user's responsibility to review before sharing an extended card.
    private mutating func filtered(_ value: Any) throws -> Any {
        if let object = value as? Object {
            try Task.checkCancellation()
            var output: Object = [:]
            for (key, child) in object {
                let normalized = key.lowercased().filter { $0.isLetter || $0.isNumber }
                switch normalized {
                case "yuejingcardid", "helperscriptsallowed", "mutedscriptids":
                    continue
                case "tavernhelper", "tavernhelperdata":
                    guard includeHelper else { continue }
                    hasHelper = true
                case "password", "authorization", "proxyauthorization", "apikey", "xapikey", "token",
                     "accesstoken", "refreshtoken", "authtoken", "secret", "clientsecret", "cookie",
                     "credentials", "bearer", "reverseproxypassword":
                    removedCredentials = true
                    continue
                default:
                    if normalized.hasSuffix("apikey") {
                        removedCredentials = true
                        continue
                    }
                }
                output[key] = try filtered(child)
            }
            return output
        }
        if let array = value as? [Any] { return try array.map { try filtered($0) } }
        return value
    }
}
