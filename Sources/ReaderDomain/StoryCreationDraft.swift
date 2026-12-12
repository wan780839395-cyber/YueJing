import Foundation

/// In-memory edits for one visit to the creation wizard. Book and difficulty changes
/// switch drafts, so returning to a world never needs to reconstruct its ticket ledger.
public struct StoryCreationDraft: Sendable {
    public struct BookKey: Hashable, Sendable {
        public let id: String
        public let version: String
        public let addedAt: Double

        public init(_ book: LibraryBook) {
            id = book.id
            version = book.versionID
            addedAt = book.addedAt
        }
    }

    public struct Build: Sendable {
        public let difficulty: StoryCharacterDifficulty
        public var attributes: StoryCharacterAttributes
        public var pickedTraits: [StoryCharacterTrait] = []
        public var rolledTraits: [StoryCharacterTrait] = []
        public var pickedKeepsakes: [StoryCharacterKeepsake] = []
        public var rolledKeepsakes: [StoryCharacterKeepsake] = []
        public var rollTicketsSpent = 0
        public var misfortuneCompensation = 0
        public var realm: StoryCharacterRealmOption?
        public var opening = ""
        public var dossier: String?

        fileprivate init(_ difficulty: StoryCharacterDifficulty) {
            self.difficulty = difficulty
            attributes = difficulty.defaultAttributes
        }

        public mutating func replaceOpening(_ text: String, dossier: String? = nil) {
            opening = text
            self.dossier = dossier
        }

        public var ledger: StoryCharacterBuildLedger {
            StoryCharacterBuildLedger.compute(
                difficulty: difficulty, attributes: attributes, pickedTraits: pickedTraits,
                rolledTraits: rolledTraits, pickedKeepsakes: pickedKeepsakes, rolledKeepsakes: rolledKeepsakes,
                rollTicketsSpent: rollTicketsSpent, misfortuneCompensation: misfortuneCompensation,
                realmSpent: realm?.cost ?? 0
            )
        }
    }

    public struct World: Sendable {
        public var race = ""
        public var origin = ""
        public var build: Build
        private var otherBuilds: [StoryCharacterDifficulty: Build] = [:]

        fileprivate init(_ difficulty: StoryCharacterDifficulty) { build = Build(difficulty) }

        public mutating func selectDifficulty(_ difficulty: StoryCharacterDifficulty) {
            guard difficulty != build.difficulty else { return }
            otherBuilds[build.difficulty] = build
            build = otherBuilds.removeValue(forKey: difficulty) ?? Build(difficulty)
        }
    }

    public private(set) var book: BookKey?
    public var world = World(.normal)
    private var otherWorlds: [BookKey: World] = [:]

    public init() {}

    public mutating func selectBook(_ next: BookKey?) {
        guard book != next else { return }
        if let book {
            otherWorlds[book] = world
            world = World(world.build.difficulty)
        }
        if let next, let restored = otherWorlds.removeValue(forKey: next) { world = restored }
        book = next
    }
}

/// Only opaque save IDs and explicit choices are stored outside the story database.
public enum StorySessionPreferences {
    private static let lastPlayed = "story.lastPlayedID"
    private static func skipKey(_ id: UUID) -> String { "story.skipOpening." + id.uuidString }

    public static func markPlayed(_ id: UUID, defaults: UserDefaults = .standard) {
        defaults.set(id.uuidString, forKey: lastPlayed)
    }

    public static func resumeFirst(_ sessions: [StorySession], defaults: UserDefaults = .standard) -> [StorySession] {
        guard let id = defaults.string(forKey: lastPlayed),
              let index = sessions.firstIndex(where: { $0.id.uuidString == id }), index != 0 else { return sessions }
        var ordered = sessions
        let current = ordered.remove(at: index)
        ordered.insert(current, at: 0)
        return ordered
    }

    public static func skipOpening(_ id: UUID, defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: skipKey(id))
    }

    public static func didSkipOpening(_ id: UUID, defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: skipKey(id))
    }

    public static func forget(_ id: UUID, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: skipKey(id))
        if defaults.string(forKey: lastPlayed) == id.uuidString { defaults.removeObject(forKey: lastPlayed) }
    }
}
