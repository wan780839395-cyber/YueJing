import Foundation

/// A branch-local set description. Keep dated revisions so a rebuilt temple in one branch
/// never changes earlier frames or the first appearance of the same place in another branch.
public struct StoryCinemaLocation: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var aliases: [String]
    public var features: String
    public var turn: Int
    fileprivate var removed: Bool

    public init(id: UUID = UUID(), name: String = "", aliases: [String] = [], features: String = "", turn: Int = 0) {
        self.id = id
        self.name = name
        self.aliases = aliases
        self.features = features
        self.turn = turn
        self.removed = false
    }

    public func appears(in scene: String) -> Bool {
        ([name] + aliases).contains { !$0.isEmpty && scene.localizedCaseInsensitiveContains($0) }
    }
}

public enum StoryCinemaLocationStore {
    private static let lock = NSLock()
    private static func key(_ id: UUID) -> String { "story.cinema.locations.v1." + id.uuidString }

    /// Swiping between replies can change a location at the very same sequence.
    /// Include tombstones and older revisions, so an old shot is still reproducible
    /// after switching away and back, even when the location is currently removed.
    struct History: Codable, Equatable, Sendable {
        let current: [StoryCinemaLocation]
        let earlier: [StoryCinemaLocation]
    }

    static func snapshot(sessionID: UUID, through cutoff: Int? = nil, defaults: UserDefaults = .standard) -> History {
        lock.withLock {
            let source = key(sessionID)
            guard let cutoff else {
                return History(current: StoryTurnHistory.read(source, defaults),
                               earlier: StoryTurnHistory.read(source + ".history", defaults))
            }
            let current = StoryTurnHistory.values(key: source, through: cutoff, turn: \StoryCinemaLocation.turn, defaults: defaults)
            let turns = Dictionary(current.map { ($0.id, $0.turn) }, uniquingKeysWith: max)
            let history: [StoryCinemaLocation] = StoryTurnHistory.read(source + ".history", defaults)
            return History(current: current, earlier: history.filter { $0.turn < (turns[$0.id] ?? Int.min) })
        }
    }

    static func restore(_ snapshot: History, sessionID: UUID, defaults: UserDefaults = .standard) {
        lock.withLock {
            let destination = key(sessionID)
            // Replacing a timeline is not another edit. Archiving the outgoing
            // reply here would carry its changes into the newly selected reply.
            if snapshot.current.isEmpty { defaults.removeObject(forKey: destination) }
            else { StoryTurnHistory.write(snapshot.current, destination, defaults) }
            let archive = destination + ".history"
            if snapshot.earlier.isEmpty { defaults.removeObject(forKey: archive) }
            else { StoryTurnHistory.write(snapshot.earlier, archive, defaults) }
        }
    }

    public static func load(sessionID: UUID, through turn: Int = .max,
                            defaults: UserDefaults = .standard) -> [StoryCinemaLocation] {
        lock.withLock {
            let rows: [StoryCinemaLocation]
            let source = key(sessionID)
            if turn == .max {
                rows = StoryTurnHistory.read(source, defaults)
            } else {
                rows = StoryTurnHistory.values(key: source, through: turn, turn: \StoryCinemaLocation.turn, defaults: defaults)
            }
            return rows.filter { !$0.removed }
        }
    }

    public static func upsert(_ location: StoryCinemaLocation, sessionID: UUID, defaults: UserDefaults = .standard) {
        var value = location
        value.name = value.name.trimmingCharacters(in: .whitespacesAndNewlines)
        value.features = value.features.trimmingCharacters(in: .whitespacesAndNewlines)
        value.aliases = value.aliases.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !value.name.isEmpty, !value.features.isEmpty, value.turn >= 0 else { return }
        lock.withLock {
            let storeKey = key(sessionID)
            var values: [StoryCinemaLocation] = StoryTurnHistory.read(storeKey, defaults)
            if let index = values.firstIndex(where: { $0.id == value.id }) {
                // A requested correction to an earlier beat must not erase a later renovation.
                if value.turn < values[index].turn {
                    let archive = storeKey + ".history"
                    var older: [StoryCinemaLocation] = StoryTurnHistory.read(archive, defaults)
                    older.removeAll { $0.id == value.id && $0.turn == value.turn }
                    older.append(value)
                    StoryTurnHistory.write(older, archive, defaults)
                    return
                }
                values[index] = value
            } else {
                values.append(value)
            }
            StoryTurnHistory.save(values, key: storeKey, turn: \.turn, defaults: defaults)
        }
    }

    public static func remove(_ location: StoryCinemaLocation, sessionID: UUID, at turn: Int, defaults: UserDefaults = .standard) {
        var value = location
        value.removed = true
        value.turn = max(location.turn, turn)
        upsert(value, sessionID: sessionID, defaults: defaults)
    }

    public static func clone(from source: UUID, to destination: UUID, maxTurnIndex: Int, defaults: UserDefaults = .standard) {
        lock.withLock {
            StoryTurnHistory.clone(from: key(source), to: key(destination), through: maxTurnIndex,
                                   turn: \StoryCinemaLocation.turn, defaults: defaults)
        }
    }

    public static func clear(sessionID: UUID, defaults: UserDefaults = .standard) {
        lock.withLock {
            defaults.removeObject(forKey: key(sessionID))
            defaults.removeObject(forKey: key(sessionID) + ".history")
        }
    }
}

public struct StoryCinemaLocationList: Sendable {
    public let sessionID: UUID
    public let turn: Int
    public let suggestedName: String
    public let locations: [StoryCinemaLocation]
    fileprivate let revision: Int
}

extension LibraryStore {
    /// A scene card may be disabled or unchanged for dozens of turns. Only the
    /// stored transcript determines the effective date of a player edit.
    public func cinemaLocations(sessionID: UUID) throws -> StoryCinemaLocationList {
        let tip = try worldTip(sessionID: sessionID)
        let sequence = tip.turn?.sequence ?? 0
        let anchor = StoryContinuityLedgerStore.loadStateAnchor(sessionID: sessionID)
        return StoryCinemaLocationList(sessionID: sessionID, turn: sequence,
            suggestedName: anchor.effectiveTurnIndex <= sequence ? anchor.currentLocation : "",
            locations: StoryCinemaLocationStore.load(sessionID: sessionID, through: sequence),
            revision: tip.revision)
    }

    public func saveCinemaLocation(_ location: StoryCinemaLocation, in expected: StoryCinemaLocationList,
                                   removing: Bool = false) throws {
        let id = expected.sessionID
        let current = try cinemaLocations(sessionID: id)
        let previous = expected.locations.first { $0.id == location.id }
        guard current.turn == expected.turn, current.revision == expected.revision,
              previous == current.locations.first(where: { $0.id == location.id }) else { throw StoryTurnError.staleCount }
        try Task.checkCancellation()
        if removing {
            guard let previous else { throw StoryTurnError.staleCount }
            StoryCinemaLocationStore.remove(previous, sessionID: id, at: current.turn)
        } else {
            guard (0...current.turn).contains(location.turn),
                  !location.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !location.features.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw StoryTurnError.invalidAction }
            StoryCinemaLocationStore.upsert(location, sessionID: id)
        }
    }
}
