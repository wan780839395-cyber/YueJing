import CoreFoundation
import Foundation
import CryptoKit
import ZIPFoundation
import zlib

public typealias StoryTavernWorldBookEntry = StoryWorldBook.Entry

extension StoryCardFields {
    /// Swift string equality folds canonically equivalent Unicode. Script
    /// identifiers and source literals can distinguish those byte sequences.
    static func sameHelperScripts(_ lhs: [StoryCardScript]?, _ rhs: [StoryCardScript]?) -> Bool {
        guard let lhs, let rhs else { return lhs == nil && rhs == nil }
        guard lhs.count == rhs.count else { return false }
        for (a, b) in zip(lhs, rhs) {
            guard a.enabled == b.enabled, a.id.utf8.elementsEqual(b.id.utf8),
                  a.name.utf8.elementsEqual(b.name.utf8), a.content.utf8.elementsEqual(b.content.utf8)
            else { return false }
            switch (a.helperScriptJSON, b.helperScriptJSON) {
            case (nil, nil): break
            case let (.some(first), .some(second)):
                if !first.utf8.elementsEqual(second.utf8) { return false }
            default: return false
            }
        }
        return true
    }
}

public struct StoryTavernCard: Sendable {
    public let name: String, description: String, personality: String, scenario: String
    public let firstMessage: String, mesExample: String
    public let worldBookEntries: [StoryTavernWorldBookEntry]
    public let systemPrompt: String
    public let postHistoryInstructions: String
    public let alternateGreetings: [String]
    public let regexRules: [StoryRegexRule]
    fileprivate var boundRegexCount: Int? = nil
    public let depthPrompt: StoryCardDepthPrompt?, helperScripts: [StoryCardScript]
    public fileprivate(set) var rekeyedHelperCount: Int = 0
    public fileprivate(set) var originalData: Data?
    public fileprivate(set) var sourceID: String?
    public fileprivate(set) var creator: String?
    public fileprivate(set) var creatorNotes: String?
    public fileprivate(set) var translatedNotes: [String: String]?
    public fileprivate(set) var characterVersion: String?
    public fileprivate(set) var nickname: String?
    public fileprivate(set) var groupOnlyGreetings: [String] = []
    public fileprivate(set) var tags: [String] = []
    fileprivate var embeddedWorldBook: Data?
    fileprivate var iconURI: String?

    public var fields: StoryCardFields {
        var value = StoryCardFields(name: name, description: description, personality: personality, scenario: scenario,
                                    firstMessage: firstMessage, mesExample: mesExample, systemPrompt: systemPrompt,
                                    postHistoryInstructions: postHistoryInstructions, alternateGreetings: alternateGreetings,
                                    regexRules: regexRules, depthPrompt: depthPrompt, helperScripts: helperScripts.isEmpty ? nil : helperScripts)
        value.creator = creator
        value.boundRegexCount = boundRegexCount
        value.creatorNotes = creatorNotes
        value.translatedNotes = translatedNotes
        value.characterVersion = characterVersion
        value.nickname = nickname
        value.sourceID = sourceID
        value.sourceCharacterName = sourceID == nil ? nil : name
        value.tags = tags.isEmpty ? nil : tags
        value.groupOnlyGreetings = groupOnlyGreetings.isEmpty ? nil : groupOnlyGreetings
        value.embeddedWorldBook = embeddedWorldBook
        return value
    }
    public var sessionProfile: StoryCharacterProfile { .init(tavernCard: fields) }

    /// An alternate is a fallback, not additional history. Preserve the selected text's formatting.
    public var sessionOpening: String? {
        ([firstMessage] + alternateGreetings).first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    public init(
        name: String,
        description: String,
        personality: String,
        scenario: String,
        firstMessage: String,
        mesExample: String,
        worldBookEntries: [StoryTavernWorldBookEntry],
        systemPrompt: String = "",
        postHistoryInstructions: String = "",
        alternateGreetings: [String] = [],
        regexRules: [StoryRegexRule] = [], depthPrompt: StoryCardDepthPrompt? = nil, helperScripts: [StoryCardScript] = []
    ) {
        self.name = name
        self.description = description
        self.personality = personality
        self.scenario = scenario
        self.firstMessage = firstMessage
        self.mesExample = mesExample
        self.worldBookEntries = worldBookEntries
        self.systemPrompt = systemPrompt
        self.postHistoryInstructions = postHistoryInstructions
        self.alternateGreetings = alternateGreetings
        self.regexRules = regexRules; self.depthPrompt = depthPrompt; self.helperScripts = helperScripts
    }
}
public enum StoryTavernCardParser {
    private static let pngSignature = StoryCharacterCardPNG.signature
    private static func invalid(_ message: String) -> DecodingError {
        .dataCorrupted(.init(codingPath: [], debugDescription: message))
    }

    public static func parse(data: Data) throws -> StoryTavernCard {
        var card = try sourceDocument(data).card
        // Keep the whole carrier, including unknown fields, PNG artwork and CHARX assets, off the prompt path.
        card.originalData = data
        card.sourceID = digest(data)
        return card
    }

    /// An edited export must use exactly the metadata selected at import (including ccv3 precedence).
    /// Keep this non-Sendable JSON tree inside the synchronous parser / archive operation.
    typealias SourceDocument = (card: StoryTavernCard, root: [String: Any])

    static func sourceDocument(_ data: Data) throws -> SourceDocument {
        if data.starts(with: pngSignature) {
            return try pngCard(data)
        } else if data.starts(with: [0x50, 0x4b, 0x03, 0x04]) {
            return try charxCard(data)
        }
        return try jsonCard(data)
    }

    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func isDigest(_ id: String) -> Bool {
        id.utf8.count == 64 && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    private static func charxCard(_ data: Data) throws -> SourceDocument {
        guard let json = try charxEntry(data, path: "card.json") else { throw invalid("Missing CHARX card.json.") }
        return try jsonCard(json)
    }

    /// Select only the declared main icon, never fetch a URL or resolve an external file.
    static func localIcon(_ card: StoryTavernCard) throws -> Data? {
        guard let source = card.originalData else { return nil }
        if let uri = card.iconURI {
            if uri.hasPrefix("embeded://"), source.starts(with: [0x50, 0x4b, 0x03, 0x04]) {
                let path = String(uri.dropFirst("embeded://".count))
                guard !path.isEmpty, !path.contains("\\"),
                      path.split(separator: "/", omittingEmptySubsequences: false).allSatisfy({
                          !$0.isEmpty && $0 != "." && $0 != ".."
                      }) else { return nil }
                return try charxEntry(source, path: path)
            }
            if uri.hasPrefix("data:image/"), let comma = uri.firstIndex(of: ","),
               uri[..<comma].hasSuffix(";base64") {
                return Data(base64Encoded: String(uri[uri.index(after: comma)...]))
            }
            guard uri == "ccdefault:" else { return nil }
        }
        return source.starts(with: pngSignature) ? source : nil
    }

    private static func charxEntry(_ data: Data, path: String) throws -> Data? {
        let archive = try Archive(data: data, accessMode: .read)
        var body: Data?
        for entry in archive where entry.path == path {
            guard body == nil, entry.type == .file, entry.uncompressedSize <= UInt64(StoryBuffer.maxBytes) else {
                throw invalid("Invalid CHARX entry.")
            }
            var value = Data()
            let crc = try archive.extract(entry, skipCRC32: false) { chunk in
                try Task.checkCancellation()
                guard chunk.count <= StoryBuffer.maxBytes - value.count else { throw invalid("Expanded CHARX entry exceeds memory budget.") }
                value.append(chunk)
            }
            guard UInt64(value.count) == entry.uncompressedSize, crc == entry.checksum else {
                throw invalid("Damaged CHARX entry.")
            }
            body = value
        }
        return body
    }

    public static func parseStandaloneWorldBook(data: Data) throws -> [StoryTavernWorldBookEntry] {
        // The standalone picker may receive a JSON character card by mistake. Never copy its
        // embedded book into a global or already-running session via this path.
        let bytes = data.starts(with: [0xEF, 0xBB, 0xBF]) ? Data(data.dropFirst(3)) : data
        guard let root = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              root["entries"] != nil, root["character_book"] == nil,
              (root["data"] as? [String: Any])?["character_book"] == nil else {
            throw invalid("Select a standalone world book.")
        }
        return try StoryWorldBookEntry.importSillyTavernJSON(data)
    }

    private static func jsonCard(_ data: Data) throws -> SourceDocument {
        let cleaned = data.starts(with: [0xEF, 0xBB, 0xBF]) ? Data(data.dropFirst(3)) : data
        guard let root = try JSONSerialization.jsonObject(with: cleaned) as? [String: Any] else {
            throw invalid("Expected a character card object.")
        }
        // V2 and V3 share these fields; unknown extension fields do not affect import.
        let nested = root["data"] as? [String: Any] ?? [:]
        let card = root.merging(nested) { old, new in new is NSNull ? old : new }
        guard let name = card["name"] as? String ?? card["char_name"] as? String else { throw invalid("Missing character name.") }
        var entries: [StoryTavernWorldBookEntry] = []
        var embeddedBook: Data?
        if let book = (card["character_book"] ?? root["character_book"]) as? [String: Any], book["entries"] != nil {
            let data = try JSONSerialization.data(withJSONObject: book, options: .sortedKeys)
            entries = try parseStandaloneWorldBook(data: data)
            for index in entries.indices { entries[index].triggers.sourceCard = name }
            embeddedBook = data
        }
        let altGreetings = (card["alternate_greetings"] as? [Any] ?? []).compactMap { $0 as? String }
        let extObj = (root["extensions"] as? [String: Any] ?? [:])
            .merging(nested["extensions"] as? [String: Any] ?? [:]) { old, new in new is NSNull ? old : new }
        let binding = (extObj["SPreset"] as? [String: Any])?["RegexBinding"] as? [String: Any]
        func rules(_ value: Any?) -> [StoryRegexRule] {
            (value as? [Any] ?? []).compactMap { ($0 as? [String: Any]).flatMap(regexRule) }
        }
        let regular = rules(extObj["regex_scripts"])
        let bound = rules(binding?["regexes"])
        let depthPrompt = (extObj["depth_prompt"] as? [String: Any]).flatMap { row -> StoryCardDepthPrompt? in
            guard let prompt = row["prompt"] as? String, !prompt.isEmpty else { return nil }
            let role = row["role"] as? String ?? "system"
            guard ["system", "assistant", "user"].contains(role) else { return nil }
            return .init(prompt: prompt, depth: max(0, row["depth"] as? Int ?? 4), role: role)
        }
        let helper = extObj["tavern_helper"] as? [String: Any]
        let scripts = helperScripts(helper?["scripts"] as? [Any] ?? [])
        let regexRules = regular + bound
        var result = StoryTavernCard(name: name, description: card["description"] as? String ?? card["char_persona"] as? String ?? "",
                     personality: card["personality"] as? String ?? "", scenario: card["scenario"] as? String ?? card["world_scenario"] as? String ?? "",
                     firstMessage: card["first_mes"] as? String ?? card["char_greeting"] as? String ?? "",
                     mesExample: card["mes_example"] as? String ?? card["example_dialogue"] as? String ?? "",
                     worldBookEntries: entries,
                     systemPrompt: card["system_prompt"] as? String ?? "",
                     postHistoryInstructions: card["post_history_instructions"] as? String ?? "",
                     alternateGreetings: altGreetings,
                     regexRules: regexRules, depthPrompt: depthPrompt, helperScripts: scripts.items)
        result.rekeyedHelperCount = scripts.rekeyed
        result.boundRegexCount = bound.count
        result.creator = card["creator"] as? String
        result.creatorNotes = card["creator_notes"] as? String ?? card["creatorcomment"] as? String
        if let notes = card["creator_notes_multilingual"] as? [String: Any] {
            var translated = notes.compactMapValues { $0 as? String }
            if translated["en"] == nil { translated["en"] = result.creatorNotes }
            result.translatedNotes = translated
        }
        let icons = (card["assets"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
            .filter { $0["type"] as? String == "icon" }
        result.iconURI = (icons.first { $0["name"] as? String == "main" } ?? icons.first)?["uri"] as? String
        result.characterVersion = card["character_version"] as? String
        result.nickname = card["nickname"] as? String
        result.tags = (card["tags"] as? [Any] ?? []).compactMap { $0 as? String }
        result.groupOnlyGreetings = (card["group_only_greetings"] as? [Any] ?? []).compactMap { $0 as? String }
        result.embeddedWorldBook = embeddedBook
        return (result, root)
    }

    static func regexRule(_ row: [String: Any]) -> StoryRegexRule? {
        guard let pattern = row["findRegex"] as? String, !pattern.isEmpty,
              let replacement = row["replaceString"] as? String else { return nil }
        var stages: [StoryRegexRule.Stage] = []
        if row["promptOnly"] as? Bool == true { stages.append(.promptHistory) }
        if row["markdownOnly"] as? Bool == true { stages.append(.display) }
        if stages.isEmpty { stages.append(.source) }
        let rawName = (row["scriptName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // A mixed array still restricts the script to its numeric placements.
        // JSON booleans must not bridge to placement 1 (player input).
        let positions = (row["placement"] as? [Any])?.compactMap { value -> Int? in
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            return number as? Int
        }
        return StoryRegexRule(
            name: rawName.isEmpty ? "角色卡正则" : rawName,
            pattern: pattern, replacement: replacement,
            trimStrings: (row["trimStrings"] as? [Any] ?? []).compactMap { $0 as? String },
            substituteRegex: row["substituteRegex"] as? Int ?? 0,
            enabled: row["disabled"] as? Bool != true, stages: stages, placement: positions ?? [],
            minDepth: row["minDepth"] as? Int, maxDepth: row["maxDepth"] as? Int,
            runOnEdit: row["runOnEdit"] as? Bool, scriptID: row["id"] as? String,
            explicitEmptyPlacement: positions?.isEmpty
        )
    }

    /// Folders and empty placeholders do not run, but their physical IDs
    /// cannot become synthetic IDs or be reused when appending a new script.
    static func helperIDs(in rows: [Any], reservedOnly: Bool = false) -> Set<String> {
        var result = Set<String>()
        func visit(_ items: [Any]) {
            for item in items {
                guard let row = item as? [String: Any] else { continue }
                let children = row["scripts"] as? [Any] ?? row["children"] as? [Any]
                if !reservedOnly || children != nil || (row["content"] as? String)?.isEmpty != false,
                   let id = (row["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !id.isEmpty {
                    result.insert(id)
                }
                if let children { visit(children) }
            }
        }
        visit(rows)
        return result
    }

    /// Flatten helper folders in source order. A disabled parent wins over child settings.
    private static func helperScripts(_ values: [Any]) -> (items: [StoryCardScript], rekeyed: Int) {
        var scripts: [StoryCardScript] = []
        let declared = helperIDs(in: values)
        var rekeyed = 0
        var ids = Set<String>()
        var suffixes: [String: Int] = [:]
        func visit(_ items: [Any], enabled: Bool) {
            for item in items {
                guard var row = item as? [String: Any] else { continue }
                let active = enabled && (row["enabled"] as? Bool ?? row["enable"] as? Bool ?? true)
                if let nested = row["scripts"] as? [Any] ?? row["children"] as? [Any] {
                    visit(nested, enabled: active)
                    continue
                }
                guard let content = row["content"] as? String, !content.isEmpty else { continue }
                let supplied = (row["id"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let base = supplied.isEmpty ? "card-script-\(scripts.count + 1)" : supplied
                var id = base
                // Never give a generated ID to an earlier row when the author
                // explicitly claimed it later (e.g. "a", "a", "a-2").
                while ids.contains(id) || (id != supplied && declared.contains(id)) {
                    suffixes[base, default: 1] += 1
                    id = "\(base)-\(suffixes[base, default: 1])"
                }
                ids.insert(id)
                if id != supplied { rekeyed += 1 }
                row["id"] = id
                row["enabled"] = active
                let name = row["name"] as? String ?? id
                scripts.append(.init(id: id, name: name.isEmpty ? id : name, content: content, enabled: active,
                                     helperScriptJSON: StoryTavernHostData.helperJSON(row)))
            }
        }
        visit(values, enabled: true)
        return (scripts, rekeyed)
    }
    // Inspect chunk boundaries without decoding pixels. Prefer a usable ccv3 over its
    // backwards-compatible chara copy when the PNG carries both versions.
    private static func pngCard(_ data: Data) throws -> SourceDocument {
        // Index both copies before parsing. Large paired exports often contain
        // identical metadata, so avoid building two complete books and script lists.
        typealias Candidate = (type: String, range: Range<Int>)
        var preferred: [Candidate] = [], fallback: [Candidate] = []
        try StoryCharacterCardPNG.inspect(data) { chunk in
            guard StoryCharacterCardPNG.textTypes.contains(chunk.type) else { return }
            let payload = data[chunk.payload]
            guard let nul = payload.firstIndex(of: 0) else { return }
            let key = payload[..<nul]
            let candidate: Candidate = (chunk.type, (nul + 1)..<chunk.payload.upperBound)
            if key.elementsEqual("ccv3".utf8) { preferred.append(candidate) }
            else if key.elementsEqual("chara".utf8) { fallback.append(candidate) }
        }
        for candidate in preferred + fallback {
            try Task.checkCancellation()
            let body = data[candidate.range]
            let payloadText: Data?
            switch candidate.type {
            case "iTXt": payloadText = internationalText(body)
            case "zTXt": payloadText = body.first == 0 ? inflateText(body.dropFirst()) : nil
            default: payloadText = body
            }
            guard let encoded = payloadText,
                  let json = encoded.first == 123 ? encoded : Data(base64Encoded: encoded, options: .ignoreUnknownCharacters),
                  let card = try? jsonCard(json) else { continue }
            return card
        }
        throw invalid("No usable chara or ccv3 metadata in PNG.")
    }

    private static func internationalText(_ fields: Data) -> Data? {
        let start = fields.startIndex
        guard fields.count >= 2, fields[start + 1] == 0,
              let languageEnd = fields[(start + 2)...].firstIndex(of: 0),
              let translationEnd = fields[(languageEnd + 1)...].firstIndex(of: 0) else { return nil }
        let text = fields[(translationEnd + 1)...]
        switch fields[start] {
        case 0: return text
        case 1: return inflateText(text)
        default: return nil
        }
    }

    private static func inflateText(_ data: Data) -> Data? {
        guard !data.isEmpty else { return nil }
        var stream = z_stream()
        guard inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
        defer { inflateEnd(&stream) }
        return data.withUnsafeBytes { input -> Data? in
            stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(input.count) // contained in one UInt32-length PNG chunk
            var result = Data(), buffer = [UInt8](repeating: 0, count: 32 * 1024)
            while true {
                let status = buffer.withUnsafeMutableBytes { output in
                    stream.next_out = output.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(output.count)
                    return inflate(&stream, Z_NO_FLUSH)
                }
                guard status == Z_OK || status == Z_STREAM_END else { return nil }
                let produced = buffer.count - Int(stream.avail_out)
                // Reuse the existing memory backstop for untrusted compressed expansion.
                guard produced <= StoryBuffer.maxBytes - result.count else { return nil }
                result.append(contentsOf: buffer.prefix(produced))
                if status == Z_STREAM_END { return result }
            }
        }
    }
}

public extension LibraryService {
    /// Append only a deliberately selected standalone world book. Card lore belongs to startStory.
    @discardableResult
    func importTavernWorldBook(data: Data, sessionID: UUID? = nil) async throws -> Int {
        let entries = try StoryTavernCardParser.parseStandaloneWorldBook(data: data)
        guard !entries.contains(where: { $0.triggers.wasIdentityBound == true }) else { throw StoryWorldBookExportError.requiresScopeConfirmation }
        let records = entries.map { StoryWorldBookRecord(entry: $0, sessionID: sessionID) }
        try await store.insertStoryWorldBookEntries(records)
        return records.count
    }
}
