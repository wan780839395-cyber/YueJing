import Foundation
import zlib

public typealias StoryTavernWorldBookEntry = StoryWorldBook.Entry

public struct StoryTavernCard: Sendable {
    public let name: String, description: String, personality: String, scenario: String
    public let firstMessage: String, mesExample: String
    public let worldBookEntries: [StoryTavernWorldBookEntry]
    public let systemPrompt: String
    public let postHistoryInstructions: String
    public let alternateGreetings: [String]
    public let regexRules: [StoryRegexRule]
    public let depthPrompt: StoryCardDepthPrompt?, helperScripts: [StoryCardScript]

    public var sessionProfile: StoryCharacterProfile {
        .init(tavernCard: .init(name: name, description: description, personality: personality, scenario: scenario,
                                firstMessage: firstMessage, mesExample: mesExample, systemPrompt: systemPrompt,
                                postHistoryInstructions: postHistoryInstructions, alternateGreetings: alternateGreetings,
                                regexRules: regexRules, depthPrompt: depthPrompt, helperScripts: helperScripts.isEmpty ? nil : helperScripts))
    }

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
    private static let pngSignature: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
    private static func invalid(_ message: String) -> DecodingError {
        .dataCorrupted(.init(codingPath: [], debugDescription: message))
    }

    public static func parse(data: Data) throws -> StoryTavernCard {
        if data.starts(with: pngSignature) { return try pngCard(data) }
        return try jsonCard(data)
    }

    public static func parseStandaloneWorldBook(data: Data) throws -> [StoryTavernWorldBookEntry] {
        try StoryWorldBookEntry.importSillyTavernJSON(data)
    }

    fileprivate static func importEntries(data: Data) throws -> [StoryTavernWorldBookEntry] {
        if data.starts(with: pngSignature) { return try pngCard(data).worldBookEntries }
        // The existing importer handles both standalone JSON and character_book envelopes.
        return try parseStandaloneWorldBook(data: data)
    }

    private static func jsonCard(_ data: Data) throws -> StoryTavernCard {
        let cleaned = data.starts(with: [0xEF, 0xBB, 0xBF]) ? Data(data.dropFirst(3)) : data
        guard let root = try JSONSerialization.jsonObject(with: cleaned) as? [String: Any] else {
            throw invalid("Expected a character card object.")
        }
        // V2 and V3 share these fields; unknown extension fields do not affect import.
        let card = root["data"] as? [String: Any] ?? root
        guard let name = card["name"] as? String else { throw invalid("Missing character name.") }
        var entries: [StoryTavernWorldBookEntry] = []
        if let book = (card["character_book"] ?? root["character_book"]) as? [String: Any], book["entries"] != nil {
            entries = try parseStandaloneWorldBook(data: JSONSerialization.data(withJSONObject: book))
        }
        let altGreetings = card["alternate_greetings"] as? [String] ?? []
        let extObj = (card["extensions"] as? [String: Any]) ?? (root["extensions"] as? [String: Any])
        let binding = (extObj?["SPreset"] as? [String: Any])?["RegexBinding"] as? [String: Any]
        let rawRegex = (extObj?["regex_scripts"] as? [[String: Any]] ?? []) + (binding?["regexes"] as? [[String: Any]] ?? [])
        let depthPrompt = (extObj?["depth_prompt"] as? [String: Any]).flatMap { row -> StoryCardDepthPrompt? in
            guard let prompt = row["prompt"] as? String, !prompt.isEmpty else { return nil }
            let role = row["role"] as? String ?? "system"
            guard ["system", "assistant", "user"].contains(role) else { return nil }
            return .init(prompt: prompt, depth: max(0, row["depth"] as? Int ?? 4), role: role)
        }
        let helper = extObj?["tavern_helper"] as? [String: Any]
        let scripts = (helper?["scripts"] as? [[String: Any]] ?? []).enumerated().compactMap { index, row -> StoryCardScript? in
            guard let content = row["content"] as? String, !content.isEmpty else { return nil }
            let id = row["id"] as? String ?? "card-script-\(index + 1)"
            return .init(id: id, name: row["name"] as? String ?? id, content: content, enabled: row["enabled"] as? Bool ?? true)
        }
        let regexRules: [StoryRegexRule] = rawRegex.compactMap { row in
            guard let pattern = row["findRegex"] as? String, !pattern.isEmpty,
                  let replacement = row["replaceString"] as? String else { return nil }
            var stages: [StoryRegexRule.Stage] = []
            if row["promptOnly"] as? Bool == true { stages.append(.promptHistory) }
            if row["markdownOnly"] as? Bool == true { stages.append(.display) }
            if stages.isEmpty { stages.append(.source) }
            let placement = row["placement"] as? [Int] ?? []
            let rawName = (row["scriptName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return StoryRegexRule(
                name: rawName.isEmpty ? "角色卡正则" : rawName,
                pattern: pattern,
                replacement: replacement,
                trimStrings: row["trimStrings"] as? [String] ?? [], substituteRegex: row["substituteRegex"] as? Int ?? 0,
                enabled: row["disabled"] as? Bool != true,
                stages: stages,
                placement: placement,
                minDepth: row["minDepth"] as? Int,
                maxDepth: row["maxDepth"] as? Int
            )
        }
        return .init(name: name, description: card["description"] as? String ?? "",
                     personality: card["personality"] as? String ?? "", scenario: card["scenario"] as? String ?? "",
                     firstMessage: card["first_mes"] as? String ?? "", mesExample: card["mes_example"] as? String ?? "",
                     worldBookEntries: entries,
                     systemPrompt: card["system_prompt"] as? String ?? "",
                     postHistoryInstructions: card["post_history_instructions"] as? String ?? "",
                     alternateGreetings: altGreetings,
                     regexRules: regexRules, depthPrompt: depthPrompt, helperScripts: scripts)
    }
    // Inspect chunk boundaries without decoding pixels. Prefer a usable ccv3 over its
    // backwards-compatible chara copy when the PNG carries both versions.
    private static func pngCard(_ data: Data) throws -> StoryTavernCard {
        var cursor = data.startIndex + pngSignature.count
        var fallback: StoryTavernCard?
        while cursor < data.endIndex {
            guard data.endIndex - cursor >= 12 else { throw invalid("Truncated PNG chunk.") }
            let length = data[cursor..<cursor + 4].reduce(0) { ($0 << 8) | Int($1) }
            guard length <= data.endIndex - cursor - 12 else { throw invalid("Invalid PNG chunk length.") }
            let type = String(decoding: data[cursor + 4..<cursor + 8], as: UTF8.self)
            let payload = data[cursor + 8..<cursor + 8 + length]
            cursor += 12 + length // length, type, data, CRC
            if type == "IEND" { break }
            guard type == "tEXt" || type == "iTXt", let nul = payload.firstIndex(of: 0) else { continue }
            let key = payload[..<nul]
            let v3 = key.elementsEqual("ccv3".utf8)
            guard v3 || key.elementsEqual("chara".utf8) else { continue }
            let body = payload[(nul + 1)...]
            guard let encoded = (type == "iTXt" ? internationalText(body) : body),
                  let json = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters),
                  let card = try? jsonCard(json) else { continue }
            if v3 { return card }
            if fallback == nil { fallback = card }
        }
        guard let fallback else { throw invalid("No usable chara or ccv3 metadata in PNG.") }
        return fallback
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
    /// Append a standalone world book or a card's embedded book without replacing existing rows.
    @discardableResult
    func importTavernWorldBook(data: Data, sessionID: UUID? = nil) async throws -> Int {
        let entries = try StoryTavernCardParser.importEntries(data: data)
        let records = entries.map { StoryWorldBookRecord(entry: $0, sessionID: sessionID) }
        try await store.insertStoryWorldBookEntries(records)
        return records.count
    }
}
