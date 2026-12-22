import Foundation

/// A user-selected timeline label at the time of registration. Event prose, notes and
/// the original novel are not copied. The event ID disambiguates identical labels.
public struct StoryCardChapterBinding: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let memberID: UUID
    public let eventID: UUID
    public let chapterTitle: String
}

/// An explicit, directional annotation in one branch. No link is inferred from a name,
/// an imported character description, the player's free text or appearances in a book.
public struct StoryCastRelationship: Identifiable, Codable, Equatable, Sendable {
    public enum Target: Hashable, Codable, Sendable {
        case member(UUID)
        case persona(UUID)
    }

    public let id: UUID
    public let source: UUID
    public let target: Target
    public let note: String

    public init(id: UUID = UUID(), source: UUID, target: Target, note: String) {
        self.id = id
        self.source = source
        self.target = target
        self.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public extension StoryCast {
    func relationshipName(_ target: StoryCastRelationship.Target) -> String? {
        switch target {
        case .member(let id): return members.first { $0.id == id }?.card.promptName
        case .persona(let id): return personas.first { $0.id == id }?.name
        }
    }

    internal var relationshipsAreValid: Bool {
        let relationships = self.relationships ?? []
        let chapters = chapterBindings ?? []
        guard !relationships.isEmpty || !chapters.isEmpty else { return true }
        let actors = Set(members.map(\.id))
        let players = Set(personas.map(\.id))
        var ids = Set<UUID>()
        for chapter in chapters {
            guard ids.insert(chapter.id).inserted, actors.contains(chapter.memberID),
                  !chapter.chapterTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        }
        for link in relationships {
            guard ids.insert(link.id).inserted, actors.contains(link.source),
                  !link.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            switch link.target {
            case .member(let other): guard actors.contains(other), other != link.source else { return false }
            case .persona(let id): guard players.contains(id) else { return false }
            }
        }
        return true
    }

    mutating func saveRelationship(_ link: StoryCastRelationship) throws {
        var updated = self
        var items = relationships ?? []
        if let i = items.firstIndex(where: { $0.id == link.id }) { items[i] = link }
        else { items.append(link) }
        updated.relationships = items
        guard updated.relationshipsAreValid else { throw StoryLaunchError.invalidRole }
        relationships = items
    }

    mutating func removeRelationship(_ id: UUID) {
        relationships?.removeAll { $0.id == id }
    }

    mutating func bindChapter(_ event: StoryCanonEventAnchor, to memberID: UUID) throws {
        let title = event.chapterTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, members.contains(where: { $0.id == memberID }) else { throw StoryLaunchError.invalidRole }
        var links = chapterBindings ?? []
        if let i = links.firstIndex(where: { $0.memberID == memberID && $0.eventID == event.id }) {
            let id = links[i].id
            links[i] = .init(id: id, memberID: memberID, eventID: event.id, chapterTitle: title)
        } else {
            links.append(.init(id: UUID(), memberID: memberID, eventID: event.id, chapterTitle: title))
        }
        chapterBindings = links
    }

    mutating func removeChapterBinding(_ id: UUID) {
        chapterBindings?.removeAll { $0.id == id }
    }

    /// Used solely for legacy rewind without a reliable before-turn snapshot. Keep unknown
    /// profile/card fields intact. A future local annotation cannot establish a past link.
    internal static func omittingUnrecordedRelationships(from profileJSON: String?) throws -> String? {
        guard let profileJSON else { return nil }
        guard var profile = try JSONSerialization.jsonObject(with: Data(profileJSON.utf8)) as? [String: Any] else {
            throw StoryLaunchError.unreadableSave
        }
        guard var cast = profile["cast"] as? [String: Any],
              cast["relationships"] != nil || cast["chapterBindings"] != nil else { return profileJSON }
        cast.removeValue(forKey: "relationships")
        cast.removeValue(forKey: "chapterBindings")
        profile["cast"] = cast
        let data = try JSONSerialization.data(withJSONObject: profile, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }
}
