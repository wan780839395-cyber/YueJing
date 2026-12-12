import Foundation

/// Originals stay byte-for-byte in the app's private catalog. Branches keep an editable copy
/// of known fields and a content identifier, never the import URL, PNG or entire ZIP.
public actor StoryCharacterCardArchive {
    public static let shared = StoryCharacterCardArchive()

    public struct Summary: Identifiable, Codable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let format: String
        public let creator: String
        public let importedAt: Date
    }

    private let root: URL?
    public init(root: URL? = nil) { self.root = root }

    private func directory() throws -> URL {
        let files = FileManager.default
        let folder: URL
        if let root { folder = root }
        else {
            let support = try files.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            folder = support.appendingPathComponent("StoryCharacterCards", isDirectory: true)
        }
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func file(id: String, kind: String) throws -> URL {
        guard StoryTavernCardParser.isDigest(id) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try directory().appendingPathComponent(id).appendingPathExtension(kind)
    }

    public func importCard(at url: URL) throws -> StoryTavernCard {
        try Task.checkCancellation()
        guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw CocoaError(.fileReadUnknown) }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return try importCard(data, fileExtension: url.pathExtension)
    }

    @discardableResult
    public func importCard(_ data: Data, fileExtension: String = "") throws -> StoryTavernCard {
        try Task.checkCancellation()
        let card = try StoryTavernCardParser.parse(data: data)
        guard let id = card.sourceID else { throw CocoaError(.fileReadCorruptFile) }
        let format: String
        if data.starts(with: [137, 80, 78, 71]) { format = fileExtension.lowercased() == "apng" ? "apng" : "png" }
        else if data.starts(with: [0x50, 0x4b, 0x03, 0x04]) { format = "charx" }
        else { format = "json" }
        let summary = Summary(id: id, name: card.name, format: format, creator: card.creator ?? "", importedAt: Date())
        let source = try file(id: id, kind: "source")
        let index = try file(id: id, kind: "summary")
        let encoded = try JSONEncoder().encode(summary)
        try Task.checkCancellation()
        try data.write(to: source, options: [.atomic, .completeFileProtection])
        try encoded.write(to: index, options: [.atomic, .completeFileProtection])
        return card
    }

    public func summaries() throws -> [Summary] {
        let urls = try FileManager.default.contentsOfDirectory(at: directory(), includingPropertiesForKeys: nil)
        var result: [Summary] = []
        for url in urls where url.pathExtension == "summary" {
            try Task.checkCancellation()
            let summary = try JSONDecoder().decode(Summary.self, from: Data(contentsOf: url))
            guard url.deletingPathExtension().lastPathComponent == summary.id else { throw CocoaError(.fileReadCorruptFile) }
            result.append(summary)
        }
        return result.sorted { $0.importedAt > $1.importedAt }
    }

    public func original(id: String) throws -> Data {
        try Task.checkCancellation()
        let data = try Data(contentsOf: file(id: id, kind: "source"))
        guard StoryTavernCardParser.digest(data) == id else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }

    public func load(id: String) throws -> StoryTavernCard {
        try StoryTavernCardParser.parse(data: original(id: id))
    }

    /// A reviewed build is always a separate catalog entry. Content-addressed
    /// duplicates also keep their old import date and any bound player templates.
    @discardableResult
    public func saveNewVersion(_ output: StoryCharacterCardPack.Output) throws -> StoryTavernCard {
        try Task.checkCancellation()
        guard (try? original(id: output.sourceID)) != nil else { throw StoryCharacterCardPack.Failure.changed }
        let fileData = output.file.fileData
        let newID = StoryTavernCardParser.digest(fileData)
        let source = try file(id: newID, kind: "source")
        let index = try file(id: newID, kind: "summary")
        guard newID != output.sourceID, !FileManager.default.fileExists(atPath: source.path),
              !FileManager.default.fileExists(atPath: index.path) else { throw StoryCharacterCardPack.Failure.duplicate }
        return try importCard(fileData)
    }

    public func localIcon(id: String) throws -> Data? {
        try StoryTavernCardParser.localIcon(load(id: id))
    }

    public func remove(id: String) throws {
        let source = try file(id: id, kind: "source")
        let index = try file(id: id, kind: "summary")
        let templates = try file(id: id, kind: "personas")
        let files = FileManager.default
        try setDefaultPlayer(nil, for: id)
        if files.fileExists(atPath: templates.path) { try files.removeItem(at: templates) }
        if files.fileExists(atPath: source.path) { try files.removeItem(at: source) }
        if files.fileExists(atPath: index.path) { try files.removeItem(at: index) }
    }

    /// Saving a manually created character is a separate, explicit operation. A fresh local
    /// card ID distinguishes independent characters with identical names and descriptions.
    public func saveCharacter(_ fields: StoryCardFields) throws -> StoryTavernCard {
        let name = fields.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw StoryLaunchError.invalidRole }
        var body: [String: Any] = [
            "name": name, "description": fields.description, "personality": fields.personality,
            "scenario": fields.scenario, "first_mes": fields.firstMessage, "mes_example": fields.mesExample,
            "system_prompt": fields.systemPrompt, "post_history_instructions": fields.postHistoryInstructions,
            "alternate_greetings": fields.alternateGreetings, "group_only_greetings": fields.groupOnlyGreetings ?? [],
            "creator": fields.creator ?? "", "creator_notes": fields.creatorNotes ?? "", "tags": fields.tags ?? [],
            "character_version": fields.characterVersion ?? "", "extensions": ["yuejing_card_id": UUID().uuidString]
        ]
        body["nickname"] = fields.nickname
        body["creator_notes_multilingual"] = fields.translatedNotes
        let json: [String: Any] = ["spec": "chara_card_v3", "spec_version": "3.0", "data": body]
        return try importCard(JSONSerialization.data(withJSONObject: json, options: .sortedKeys))
    }

    public func playerTemplates(for cardID: String) throws -> [StoryCardPersona] {
        let url = try file(id: cardID, kind: "personas")
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([StoryCardPersona].self, from: Data(contentsOf: url))
    }

    /// Preserve earlier identities even if the player edits the same branch persona and saves again.
    @discardableResult
    public func keepPlayer(_ player: StoryPersona, for cardID: String) throws -> [StoryCardPersona] {
        let name = player.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw StoryLaunchError.invalidRole }
        _ = try original(id: cardID)
        var rows = try playerTemplates(for: cardID)
        if rows.contains(where: { $0.name == name && $0.description == player.description }) { return rows }
        rows.insert(.init(id: UUID(), name: name, description: player.description, savedAt: Date()), at: 0)
        try writePlayerTemplates(rows, for: cardID)
        return rows
    }

    @discardableResult
    public func removePlayer(_ id: UUID, for cardID: String) throws -> [StoryCardPersona] {
        let rows = try playerTemplates(for: cardID).filter { $0.id != id }
        try writePlayerTemplates(rows, for: cardID)
        if try defaultPlayerID(for: cardID) == id { try setDefaultPlayer(nil, for: cardID) }
        return rows
    }

    private func writePlayerTemplates(_ rows: [StoryCardPersona], for cardID: String) throws {
        try Task.checkCancellation()
        let url = try file(id: cardID, kind: "personas")
        try JSONEncoder().encode(rows).write(to: url, options: [.atomic, .completeFileProtection])
    }

    public func personas() throws -> [StoryPersona] {
        let url = try directory().appendingPathComponent("personas.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        return try JSONDecoder().decode([StoryPersona].self, from: Data(contentsOf: url))
    }

    public func savePersona(_ persona: StoryPersona) throws {
        guard !persona.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw StoryLaunchError.invalidRole }
        var rows = try personas()
        rows.removeAll { $0.id == persona.id }
        // A template cannot link a future session to the current branch's private build.
        rows.insert(StoryPersona(id: persona.id, name: persona.name, description: persona.description), at: 0)
        try writePersonas(rows)
    }

    public func deletePersona(id: UUID) throws {
        try writePersonas(personas().filter { $0.id != id })
        if try defaultPlayerID() == id { try setDefaultPlayer(nil) }
    }

    private func writePersonas(_ values: [StoryPersona]) throws {
        try Task.checkCancellation()
        let url = try directory().appendingPathComponent("personas.json")
        try JSONEncoder().encode(values).write(to: url, options: [.atomic, .completeFileProtection])
    }

    private func preferenceFile(for cardID: String?) throws -> URL {
        if let cardID { return try file(id: cardID, kind: "player-default") }
        return try directory().appendingPathComponent("global.player-default")
    }

    /// An optional reference into the corresponding template file. A deleted template
    /// can never be resurrected from a cached copy of its name or description.
    public func defaultPlayerID(for cardID: String? = nil) throws -> UUID? {
        let url = try preferenceFile(for: cardID)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try JSONDecoder().decode(UUID.self, from: Data(contentsOf: url))
    }

    public func setDefaultPlayer(_ id: UUID?, for cardID: String? = nil) throws {
        try Task.checkCancellation()
        let url = try preferenceFile(for: cardID)
        guard let id else {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            return
        }
        if let cardID {
            guard try playerTemplates(for: cardID).contains(where: { $0.id == id }) else { throw StoryLaunchError.invalidRole }
        } else {
            guard try personas().contains(where: { $0.id == id }) else { throw StoryLaunchError.invalidRole }
        }
        try JSONEncoder().encode(id).write(to: url, options: [.atomic, .completeFileProtection])
    }

    /// Invoked by a fresh free-start form or by the explicit "load matching" button.
    /// Reopening, forking, or switching group speakers in a saved chat never calls this.
    public func suggestedPlayer(for cardID: String?) throws -> StoryPlayerSuggestion? {
        try Task.checkCancellation()
        if let cardID, let id = try defaultPlayerID(for: cardID),
           let player = try playerTemplates(for: cardID).first(where: { $0.id == id }) {
            return .init(cardID: cardID, name: player.name, description: player.description)
        }
        guard let id = try defaultPlayerID(), let player = try personas().first(where: { $0.id == id }) else { return nil }
        return .init(cardID: nil, name: player.name, description: player.description)
    }
}

public struct StoryPlayerSuggestion: Equatable, Sendable {
    public let cardID: String?
    public let name: String
    public let description: String

    public func copy() -> StoryPersona { StoryPersona(name: name, description: description) }
}

/// Only the initial, untouched placeholder in a new chat may follow its starting speaker.
/// Once edited, even switching back to the same visible name counts as a manual choice.
public struct StoryPlayerPrefill: Equatable, Sendable {
    private var original: StoryPersona
    private var current: StoryPersona
    public private(set) var manual = false

    public init(placeholder: StoryPersona) {
        original = placeholder
        current = placeholder
    }

    public mutating func recordEdit(_ updated: StoryCast) {
        if updated.personas != [current] || updated.personaID != current.id ||
            updated.relationships?.contains(where: { $0.target == .persona(current.id) }) == true { manual = true }
    }

    @discardableResult
    public mutating func apply(_ suggestion: StoryPlayerSuggestion?, for cardID: String?, to cast: inout StoryCast) -> Bool {
        guard !manual, cast.personas == [current], cast.personaID == current.id,
              cast.speaker?.card.sourceID == cardID,
              suggestion?.cardID == nil || suggestion?.cardID == cardID else { return false }
        current = StoryPersona(id: original.id, name: suggestion?.name ?? original.name,
                               description: suggestion?.description ?? original.description)
        cast.personas = [current]
        return true
    }
}
