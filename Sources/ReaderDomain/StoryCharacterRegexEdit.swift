import CryptoKit
import Foundation

/// A reviewable copy of one cast member's regex_scripts. The speaker shown to
/// the page may be a temporary routing choice, not the branch's manual choice.
public struct StoryCharacterRegexEdit: Sendable {
    private typealias Failure = StoryTavernRegexBridge.Failure
    private let session: StorySession
    private let memberID: UUID
    private let boundCount: Int
    private let identifiers: [String]
    public let revision: String
    public let originals: [StoryRegexRule]
    public let memberNumber: Int
    public let name: String

    private struct Snapshot: Encodable {
        let session: UUID
        let member: UUID
        let source: String?
        let bindings: Int
        let rules: [StoryRegexRule]
    }

    public var avatar: String { memberID.uuidString + ".png" }

    /// Old archives predate the split. Use a verified original only if its
    /// rules still match in order, apart from the local enable switches.
    public static func capture(_ session: StorySession,
                               archive: StoryCharacterCardArchive = .shared) async -> Self? {
        guard !session.isPlayerImpersonation, !session.isNarratorGeneration, session.speakerSelectionIssue == nil,
              let id = session.speakerID, let cast = session.profile?.cast, cast.speakerID == id,
              let index = cast.members.firstIndex(where: { $0.id == id && $0.isPresent }) else { return nil }
        let card = cast.members[index].card
        var count = card.boundRegexCount
        if count == nil, let source = card.sourceID {
            guard let original = try? await archive.load(id: source),
                  original.regexRules.count == card.regexRules.count,
                  zip(original.regexRules, card.regexRules).allSatisfy({
                      StoryCardJSONWriter.sameRuleIgnoringSwitch($0.0, $0.1, legacy: true)
                  }) else { return nil }
            count = original.fields.boundRegexCount
        }
        guard !Task.isCancelled else { return nil }
        return Self(session: session, memberID: id, index: index, card: card, boundCount: count ?? 0)
    }

    private init?(session: StorySession, memberID: UUID, index: Int, card: StoryCardFields, boundCount: Int) {
        guard (0...card.regexRules.count).contains(boundCount) else { return nil }
        self.session = session
        self.memberID = memberID
        self.memberNumber = index + 1
        self.name = card.promptName
        self.boundCount = boundCount
        self.originals = Array(card.regexRules.dropLast(boundCount))
        identifiers = Self.rowIDs(originals)
        let snapshot = Snapshot(session: session.id, member: memberID, source: card.sourceID,
                                bindings: boundCount, rules: card.regexRules)
        guard let digest = try? Self.digest(snapshot) else { return nil }
        revision = digest
    }

    private static func digest<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return Data(SHA256.hash(data: try encoder.encode(value))).base64EncodedString()
    }

    // Reserve real IDs before generating page-local aliases for missing or
    // duplicate IDs. An alias never replaces the source ID on an unchanged row.
    private static func rowIDs(_ rules: [StoryRegexRule]) -> [String] {
        let declared = Set(rules.compactMap(\.scriptID))
        var used = Set<String>()
        return rules.enumerated().map { index, row in
            if let id = row.scriptID, !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               used.insert(id).inserted { return id }
            var id = "character:\(index)"
            while declared.contains(id) || used.contains(id) { id += "_" }
            used.insert(id)
            return id
        }
    }

    /// Avoid repeating every pattern and template in the browser catalog.
    /// The projected list has the same order as cardRegexes, minus its bound tail.
    public var access: [String: Any] {
        ["avatar": avatar, "revision": revision, "ids": identifiers,
         "hasRunOnEdit": originals.map { $0.runOnEdit != nil }]
    }

    private struct Script: Decodable {
        let id: String?
        let scriptName: String
        let findRegex: String
        let replaceString: String
        let placement: [Int]
        let trimStrings: [String]?
        let substituteRegex: Int?
        let disabled: Bool?
        let markdownOnly: Bool?
        let promptOnly: Bool?
        let runOnEdit: Bool?
        let minDepth: Int?
        let maxDepth: Int?
        static let allowed: Set<String> = [
            "id", "scriptName", "findRegex", "replaceString", "placement", "trimStrings", "substituteRegex",
            "disabled", "markdownOnly", "promptOnly", "runOnEdit", "minDepth", "maxDepth"
        ]
    }

    /// Validate the ST schema without coercing booleans to placement numbers
    /// or silently dropping unfamiliar settings from an incoming definition.
    func replacement(_ rows: [[String: Any]], avatar: String, revision: String) throws -> [StoryRegexRule] {
        guard JSONSerialization.isValidJSONObject(rows),
              let data = try? JSONSerialization.data(withJSONObject: rows) else { throw Failure.invalid }
        return try decode(data, avatar: avatar, revision: revision)
    }

    /// Keep pattern validation and JSCore construction off the UI actor.
    public func replacement(data: Data, avatar: String, revision: String) async throws -> [StoryRegexRule] {
        try decode(data, avatar: avatar, revision: revision)
    }

    private func decode(_ data: Data, avatar: String, revision: String) throws -> [StoryRegexRule] {
        guard avatar == self.avatar, revision == self.revision else { throw Failure.stale }
        guard let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { throw Failure.invalid }
        guard rows.allSatisfy({ Set($0.keys).isSubset(of: Script.allowed) }) else { throw Failure.unsupported }
        guard let scripts = try? JSONDecoder().decode([Script].self, from: data) else { throw Failure.invalid }
        let lookup = Dictionary(uniqueKeysWithValues: zip(identifiers, originals))
        let reserved = Set(scripts.compactMap(\.id))
        var seen = Set<String>()
        var result = [StoryRegexRule](), changed = [StoryRegexRule]()
        for (index, script) in scripts.enumerated() {
            try Task.checkCancellation()
            let supplied = script.id ?? ""
            let anonymous = supplied.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let id = anonymous ? UUID().uuidString : supplied
            guard seen.insert(id).inserted, !script.findRegex.isEmpty else { throw Failure.invalid }
            let previous = lookup[id]
            var stages = [StoryRegexRule.Stage]()
            if script.promptOnly == true { stages.append(.promptHistory) }
            if script.markdownOnly == true { stages.append(.display) }
            if stages.isEmpty { stages = [.source] }
            let name = script.scriptName.trimmingCharacters(in: .whitespacesAndNewlines)
            // The page always sends a placement array. Match the original
            // row before deciding whether [] came from an old default.
            func definition(matching prior: StoryRegexRule?) -> StoryRegexRule {
                .init(name: name.isEmpty ? "角色卡正则" : name, pattern: script.findRegex, replacement: script.replaceString,
                      trimStrings: script.trimStrings ?? [], substituteRegex: script.substituteRegex ?? 0,
                      enabled: script.disabled != true, stages: stages, placement: script.placement,
                      minDepth: script.minDepth, maxDepth: script.maxDepth, runOnEdit: script.runOnEdit,
                      scriptID: prior == nil ? id : prior?.scriptID,
                      explicitEmptyPlacement: prior?.explicitEmptyPlacement)
            }
            // A script may rebuild the same anonymous definitions each time it boots.
            // Reuse only byte-identical rows at the same position, never a name match.
            if anonymous, originals.indices.contains(index), !reserved.contains(identifiers[index]),
               try Self.digest(originals[index]) == Self.digest(definition(matching: originals[index])) {
                result.append(originals[index])
                continue
            }
            let rule = definition(matching: previous)
            if let previous, try Self.digest(previous) == Self.digest(rule) {
                result.append(previous)
                continue
            }
            guard (0...2).contains(rule.substituteRegex), !rule.placement.isEmpty,
                  rule.placement.allSatisfy({ [1, 2, 3, 5, 6].contains($0) }),
                  stages != [.source] || rule.isScript else { throw Failure.unsupported }
            if let min = rule.minDepth, let max = rule.maxDepth, min >= 0, max >= 0, min > max {
                throw Failure.invalid
            }
            if rule.enabled { changed.append(rule) }
            result.append(rule)
        }
        let compiled = StoryRegexPipeline().addingPresetRules(changed, origin: .card)
        guard Set(compiled.rules.compactMap(\.sourceIndex)).count == changed.count else { throw Failure.invalid }
        return result
    }

    public func differs(_ rules: [StoryRegexRule]) throws -> Bool {
        try Self.digest(rules) != Self.digest(originals)
    }

    public func review(_ rules: [StoryRegexRule]) throws -> String {
        func describe(_ list: [StoryRegexRule]) throws -> String {
            let data = try JSONSerialization.data(withJSONObject: list.map(StoryCardJSONWriter.portableRule),
                                                  options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            return String(decoding: data, as: UTF8.self)
        }
        return """
        本局第 \(memberNumber) 位角色「\(name)」的角色正则将从 \(originals.count) 条变为 \(rules.count) 条。
        此操作会改变该角色的原文处理、提示或显示。仅修改本局副本，保留独立绑定和原卡文件，不授权助手脚本。

        原列表
        \(try describe(originals))

        保存后
        \(try describe(rules))
        """
    }

    public func checkCurrent(using service: LibraryService) async throws {
        let live = try await service.store.storyCastSnapshot(session.id)
        guard session.isSameCast(as: live), session.bookID == live.bookID, session.versionID == live.versionID else {
            throw Failure.stale
        }
    }

    /// updateStoryCast rechecks the whole live profile in the write transaction
    /// and rejects edits during a generation. Preserve the manual speaker in DB.
    public func save(_ rules: [StoryRegexRule], using service: LibraryService) async throws -> StorySession {
        var expected = session
        if let source = session.routingSourceSpeakerID {
            expected.profile?.cast?.speakerID = source
            expected.routingSourceSpeakerID = nil
        }
        guard var cast = expected.profile?.cast,
              let index = cast.members.firstIndex(where: { $0.id == memberID && $0.isPresent }) else { throw Failure.stale }
        let bound = cast.members[index].card.regexRules.suffix(boundCount)
        cast.members[index].card.regexRules = rules + Array(bound)
        cast.members[index].card.boundRegexCount = boundCount
        return try await service.updateStoryCast(cast, expected: expected)
    }

    public func projected(_ saved: StorySession) -> StorySession? {
        guard saved.id == session.id else { return nil }
        return session.routingSourceSpeakerID == nil ? saved : saved.selectingGroupMember(memberID)
    }
}
