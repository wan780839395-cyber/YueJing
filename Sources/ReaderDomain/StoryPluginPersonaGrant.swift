import Foundation

/// Explicitly selected rows for one open extension panel. Stable persona
/// identifiers and the session snapshot never enter the browser payload.
public struct StoryPluginPersonaGrant: Sendable {
    public enum Failure: Error, Sendable { case changed, unavailable }

    public struct Change: Sendable {
        public let cast: StoryCast
        public let previous: StoryPersona
        public let target: StoryPersona
        public let position: Int
    }

    private struct User: Encodable, Sendable {
        let avatar: String
        let name: String
        let description: String
    }

    private struct Projection: Encodable, Sendable {
        let grant: String
        let active: String
        let users: [User]
    }

    public let id = UUID()
    public let expected: StorySession
    private let aliases: [UUID: String]

    public init?(session: StorySession, selecting ids: Set<UUID>) {
        guard let cast = session.profile?.cast, cast.isValid, ids.contains(cast.personaID),
              ids.isSubset(of: Set(cast.personas.map(\.id))) else { return nil }
        expected = session
        aliases = Dictionary(uniqueKeysWithValues: ids.map { ($0, UUID().uuidString + ".png") })
    }

    public var selected: Set<UUID> { Set(aliases.keys) }

    public func projection() throws -> String {
        guard let cast = expected.profile?.cast, let active = aliases[cast.personaID] else { throw Failure.changed }
        let users = cast.personas.compactMap { persona -> User? in
            guard let avatar = aliases[persona.id] else { return nil }
            return User(avatar: avatar, name: persona.name.trimmingCharacters(in: .whitespacesAndNewlines),
                        description: persona.description)
        }
        let projected = Projection(grant: id.uuidString, active: active, users: users)
        return String(decoding: try JSONEncoder().encode(projected), as: UTF8.self)
    }

    public func change(avatar: String, grant: String) throws -> Change {
        guard grant == id.uuidString, var cast = expected.profile?.cast,
              let previous = cast.activePersona,
              let index = cast.personas.firstIndex(where: { aliases[$0.id] == avatar }),
              cast.personas[index].id != previous.id else { throw Failure.unavailable }
        let target = cast.personas[index]
        cast.personaID = target.id
        return Change(cast: cast, previous: previous, target: target, position: index + 1)
    }

    public func validate(in service: LibraryService) async throws {
        try Task.checkCancellation()
        let current = try await service.store.storyCastSnapshot(expected.id)
        guard current.id == expected.id, current.profile == expected.profile, current.roleName == expected.roleName,
              current.bookID == expected.bookID, current.versionID == expected.versionID,
              current.presetID == expected.presetID else { throw Failure.changed }
        try Task.checkCancellation()
    }
}
