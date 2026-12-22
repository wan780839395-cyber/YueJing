import Foundation
import GRDB

/// A deliberately saved, card-specific identity. No originating branch, model binding,
/// optional build, actor knowledge or script setting is part of the template.
public struct StoryCardPersona: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public let name: String
    public let description: String
    public let savedAt: Date

    public func makePlayer() -> StoryPersona {
        StoryPersona(name: name, description: description)
    }
}

/// Only facts observed in a current saved cast. A shared name does not establish identity.
/// This small value is the sole projection returned to the preview, never a full session.
public struct StoryCharacterCardConnection: Identifiable, Equatable, Sendable {
    public struct CoStar: Identifiable, Equatable, Sendable {
        public let id: UUID
        public let name: String
        public let present: Bool
    }
    public struct Relationship: Identifiable, Equatable, Sendable {
        public let id: UUID
        public let source: String
        public let target: String
        public let player: Bool
        public let note: String
    }
    public struct Chapter: Identifiable, Equatable, Sendable {
        public let id: UUID
        public let actor: String
        public let title: String
    }

    public let id: UUID
    public let title: String
    public let standalone: Bool
    public let createdAt: Date
    public let parentSessionID: UUID?
    public let forkSequence: Int?
    public let chapterTitle: String?
    public let chapterNumber: Int?
    public let openingSpeaker: Bool?
    public let names: [String]
    public let coStars: [CoStar]
    public let relationships: [Relationship]
    public let chapters: [Chapter]

    private struct Profile: Decodable {
        struct Card: Decodable {
            let sourceID: String?
            let name: String
            let nickname: String?
            var promptName: String {
                StoryCardFields.resolvedPromptName(name: name, nickname: nickname)
            }
        }
        struct Cast: Decodable {
            struct Player: Decodable {
                let id: UUID
                let name: String
            }
            struct Member: Decodable {
                let id: UUID
                let card: Card
                let isPresent: Bool
            }
            let members: [Member]
            let personas: [Player]?
            let relationships: [StoryCastRelationship]?
            let chapterBindings: [StoryCardChapterBinding]?
            let openingChapter: StoryOpeningChapter?
            let openingSpeakerID: UUID?
        }
        let cast: Cast?
        let tavernCard: Card?
    }

    fileprivate static func matching(_ cardID: String, in row: Row) throws -> Self? {
        let json: String = row["profileJSON"]
        let profile = try JSONDecoder().decode(Profile.self, from: Data(json.utf8))
        var names: [String] = []
        var others: [CoStar] = []
        var recorded: [Relationship] = []
        var chapters: [Chapter] = []
        var openingSpeaker: Bool?
        if let cast = profile.cast {
            for member in cast.members {
                let name = member.card.promptName
                if member.card.sourceID == cardID { names.append(name) }
                else { others.append(.init(id: member.id, name: name, present: member.isPresent)) }
            }
            guard !names.isEmpty else { return nil }
            var actors = [UUID: Profile.Cast.Member]()
            for actor in cast.members {
                guard actors.updateValue(actor, forKey: actor.id) == nil else { throw StoryLaunchError.unreadableSave }
            }
            if let openingID = cast.openingSpeakerID, let first = actors[openingID] {
                openingSpeaker = first.card.sourceID == cardID
            }
            for item in cast.chapterBindings ?? [] {
                guard let actor = actors[item.memberID], actor.card.sourceID == cardID else { continue }
                chapters.append(.init(id: item.id, actor: actor.card.promptName, title: item.chapterTitle))
            }
            var players = [UUID: String]()
            for player in cast.personas ?? [] {
                guard players.updateValue(player.name, forKey: player.id) == nil else { throw StoryLaunchError.unreadableSave }
            }
            for link in cast.relationships ?? [] {
                guard let actor = actors[link.source] else { continue }
                let target: String, player: Bool
                switch link.target {
                case .member(let id):
                    guard let other = actors[id], id != link.source,
                          actor.card.sourceID == cardID || other.card.sourceID == cardID else { continue }
                    target = other.card.promptName
                    player = false
                case .persona(let id):
                    guard actor.card.sourceID == cardID, let name = players[id] else { continue }
                    target = name
                    player = true
                }
                recorded.append(.init(id: link.id, source: actor.card.promptName, target: target,
                                      player: player, note: link.note))
            }
        } else if let card = profile.tavernCard, card.sourceID == cardID {
            names = [card.promptName]
        }
        guard !names.isEmpty else { return nil }
        guard let id = UUID(uuidString: row["id"]) else { throw StoryLaunchError.unreadableSave }
        let parent: String? = row["parentSessionID"]
        let book: String? = row["bookID"]
        let version: String? = row["versionID"]
        var title: String?, number: Int?
        if let choice = profile.cast?.openingChapter, let book, let version,
           choice.bookID == book, choice.versionID == version,
           choice.index >= 0, choice.index < Int.max {
            title = choice.title
            number = choice.index + 1
        }
        return .init(id: id, title: row["bookTitle"], standalone: book == nil,
                     createdAt: Date(timeIntervalSinceReferenceDate: row["createdAt"]),
                     parentSessionID: parent.flatMap(UUID.init(uuidString:)), forkSequence: row["forkSequence"],
                     chapterTitle: title, chapterNumber: number,
                     openingSpeaker: openingSpeaker, names: names, coStars: others,
                     relationships: recorded, chapters: chapters)
    }
}

extension StoryRows {
    static func cardConnections(for cardID: String, in db: Database) throws -> [StoryCharacterCardConnection] {
        try Task.checkCancellation()
        guard StoryTavernCardParser.isDigest(cardID) else { return [] }
        // The SQL prefilter is just an optimization. Decode and compare the actual sourceID
        // to reject coincidental occurrences in unrelated descriptions and other fields.
        let cursor = try Row.fetchCursor(db, sql: """
            SELECT s.id,s.bookID,s.versionID,s.bookTitle,s.createdAt,s.parentSessionID,s.forkSequence,s.profileJSON
            FROM storySessions s LEFT JOIN books b ON b.id=s.bookID AND b.versionID=s.versionID
            WHERE ((s.bookID IS NULL AND s.versionID IS NULL) OR b.id IS NOT NULL)
              AND s.profileJSON IS NOT NULL AND instr(s.profileJSON,?) > 0
            ORDER BY s.createdAt DESC, s.id
            """, arguments: [cardID])
        var result: [StoryCharacterCardConnection] = []
        while let row = try cursor.next() {
            try Task.checkCancellation()
            if let item = try StoryCharacterCardConnection.matching(cardID, in: row) { result.append(item) }
        }
        return result
    }
}

public extension LibraryService {
    /// Explicit, on-demand lookup. No text retrieval, search index, generation, or progress updates.
    func storyCardConnections(for cardID: String) async throws -> [StoryCharacterCardConnection] {
        try Task.checkCancellation()
        return try await store.storyCardConnections(for: cardID)
    }
}

public extension StoryCast {
    /// Selecting a template neither replaces an existing persona nor makes it a live shared reference.
    mutating func reusePlayer(_ snapshot: StoryPersona) {
        let copy = StoryPersona(name: snapshot.name, description: snapshot.description)
        personas.append(copy)
        personaID = copy.id
    }
}
