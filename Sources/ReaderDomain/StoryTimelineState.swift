import CryptoKit
import Foundation
import GRDB

/// Only branch-owned data belongs here. Global settings, credentials and device files
/// never become part of a swipe, a fork, or an exported chat.
struct StorySceneProjection: Codable, Equatable, Sendable {
    var facts: [StoryContinuityFact]
    var anchor: StoryStateAnchor
    var characters: [StoryCharacterVisualSheet]
    var world: StoryWorldVisualProfile
    var divergence: StoryDivergenceProfile
    var prompts: [StoryHostPromptInjection]
    var scriptData: Data?
    var worldCursor: StoryWorldCursor?
    var cinemaLocations: StoryCinemaLocationStore.History?

    static func current(_ id: UUID, through cutoff: Int? = nil) -> Self {
        let ledger = cutoff.map { StoryContinuityLedgerStore.snapshot(sessionID: id, through: $0) }
        return .init(
            facts: ledger?.0 ?? StoryContinuityLedgerStore.load(sessionID: id),
            anchor: ledger?.1 ?? StoryContinuityLedgerStore.loadStateAnchor(sessionID: id),
            characters: cutoff.map { StoryCharacterVisualStore.snapshot(sessionID: id, through: $0) }
                ?? StoryCharacterVisualStore.load(sessionID: id),
            world: StoryWorldVisualStore.load(sessionID: id),
            divergence: cutoff == nil ? StoryDivergenceStore.load(sessionID: id) : .init(),
            prompts: cutoff == nil ? StoryHostPromptInjectionStore.load(sessionID: id) : [],
            scriptData: cutoff == nil ? StoryTavernScriptState.snapshot(sessionID: id) : nil,
            worldCursor: cutoff == nil ? StoryWorldJournal.head(id) : StoryWorldJournal.latest(id, through: cutoff)?.cursor,
            cinemaLocations: StoryCinemaLocationStore.snapshot(sessionID: id, through: cutoff)
        )
    }

    /// A story rewind can change what happened, never what a player currently
    /// permits the model to read or write on their behalf.
    mutating func keepPlayerChoices(from current: StoryDivergenceProfile) {
        divergence.references = current.references
        divergence.agency = current.agency
    }

    // Always after commit. Keep the older anchor history, so a second rewind can go further.
    func publish(to id: UUID) {
        StoryContinuityLedgerStore.restore(facts, anchor: anchor, sessionID: id)
        StoryCharacterVisualStore.save(characters, sessionID: id)
        StoryWorldVisualStore.save(world, sessionID: id)
        StoryDivergenceStore.save(divergence, sessionID: id)
        StoryHostPromptInjectionStore.save(prompts, sessionID: id)
        StoryTavernScriptState.restore(scriptData, sessionID: id)
        if let cinemaLocations { StoryCinemaLocationStore.restore(cinemaLocations, sessionID: id) }
        StoryWorldJournal.publish(worldCursor, sessionID: id)
    }
}

struct StoryTimelineState: Codable, Equatable, Sendable {
    var variables: [String: String]
    var scheduledVariableKeys: [String]?
    var pluginValues: [String: String]
    var entries: [StoryWorldBookRecord]
    var rules: [StoryRegexRecord]
    var projection: StorySceneProjection
    var profileJSON: String?
    var roleName: String
    var activations: [String: Int]
    var entryOrder: [String: Int64]
    var ruleOrder: [String: Int64]
    var browserMetadata: Data?

    static func order<R: TableRecord>(_ type: R.Type, sessionID: UUID?, in db: Database) throws -> [String: Int64] {
        let rows = try Row.fetchAll(db, sql: "SELECT id,tavernOrder FROM \(R.databaseTableName) WHERE sessionID IS ?",
                                   arguments: [sessionID?.uuidString])
        var result: [String: Int64] = [:]
        for row in rows {
            let key: String = row["id"]
            if let order = row["tavernOrder"] as Int64? { result[key] = order }
        }
        return result
    }

    private static func localActivations(_ key: String, through cutoff: Int? = nil, in db: Database) throws -> [String: Int] {
        let rows = try Row.fetchAll(db, sql: """
            SELECT a.entryID,MAX(t.sequence) AS started FROM storyWorldBookActivations a
            JOIN storyTurns t ON t.id=a.turnID JOIN storyWorldBookEntries e ON e.id=a.entryID
            WHERE t.sessionID=? AND e.sessionID=t.sessionID AND t.sequence<=COALESCE(?,t.sequence)
            GROUP BY a.entryID
            """, arguments: [key, cutoff])
        var result: [String: Int] = [:]
        for row in rows {
            let entry: String = row["entryID"]
            result[entry] = row["started"] as Int
        }
        return result
    }

    /// Descendant frames record only the latest activation. When its player's
    /// action is replaced, the preceding frame also covers entries since deleted
    /// from the live book (and their cascaded timer rows).
    static func priorActivations(before sequence: Int, frame: Self?, sessionID id: UUID,
                                 in db: Database) throws -> [String: Int] {
        if let frame { return frame.activations }
        if let legacy = try legacyBaseline(sequence, sessionID: id, in: db) { return legacy.activations }
        return try localActivations(id.uuidString, through: sequence - 1, in: db)
    }

    func restoreActivations(sessionID id: UUID, in db: Database) throws {
        // The entry may have been deleted later and its old timers cascaded away.
        // Restore only if both the entry and the original turn still belong here.
        for (entry, sequence) in activations {
            try db.execute(sql: """
                INSERT INTO storyWorldBookActivations(turnID,entryID)
                SELECT t.id,e.id FROM storyTurns t JOIN storyWorldBookEntries e ON e.sessionID=t.sessionID
                WHERE t.sessionID=? AND t.sequence=? AND e.id=?
                ON CONFLICT(turnID,entryID) DO NOTHING
                """, arguments: [id.uuidString, sequence, entry])
        }
    }

    static func capture(_ id: UUID, in db: Database) throws -> Self {
        let key = id.uuidString
        guard let row = try Row.fetchOne(db, sql: "SELECT roleName,profileJSON,pluginState,browserMetadata FROM storySessions WHERE id=?",
                                         arguments: [key]) else { throw StoryTurnError.unavailableSession }
        let data: Data? = row["pluginState"]
        let pluginValues = try data.map { try JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        let stored = try LibraryStore.storedVariables(id, in: db)
        return .init(
            variables: stored.values, scheduledVariableKeys: stored.scheduledKeys,
            pluginValues: pluginValues,
            entries: try StoryWorldBookRecord.fetchAll(db, sql: "SELECT * FROM storyWorldBookEntries WHERE sessionID=? ORDER BY rowid", arguments: [key]),
            rules: try StoryRegexRecord.fetchAll(db, sql: "SELECT * FROM storyRegexRules WHERE sessionID=? ORDER BY rowid", arguments: [key]),
            projection: .current(id),
            profileJSON: row["profileJSON"], roleName: row["roleName"],
            activations: try localActivations(key, in: db),
            entryOrder: try order(StoryWorldBookRecord.self, sessionID: id, in: db),
            ruleOrder: try order(StoryRegexRecord.self, sessionID: id, in: db),
            browserMetadata: row["browserMetadata"]
        )
    }

    /// A frame is the state *before* that turn. A missing frame on an old save cannot
    /// establish past values of unversioned variables. Never guess them from the future.
    static func before(_ sequence: Int, sessionID id: UUID, in db: Database) throws -> Self? {
        guard let payload = try Data.fetchOne(db, sql: """
            SELECT b.payload FROM storyTurnFrames f JOIN storyBranchSnapshots b
                ON b.sessionID=f.sessionID AND b.digest=f.beforeDigest
            WHERE f.sessionID=? AND f.sequence=?
            """, arguments: [id.uuidString, sequence]) else { return nil }
        return try JSONDecoder().decode(Self.self, from: payload)
    }

    /// JSONL and old archives have no pre-turn history. On first rewriting their tip,
    /// preserve the shared local state for imported variants with no snapshot.
    static func legacyBaseline(_ sequence: Int, sessionID id: UUID, in db: Database) throws -> Self? {
        guard let payload = try Data.fetchOne(db, sql: """
            SELECT legacyBaseline FROM storyTurnFrames WHERE sessionID=? AND sequence=?
            """, arguments: [id.uuidString, sequence]) else { return nil }
        var baseline = try JSONDecoder().decode(Self.self, from: payload)
        baseline.rewindRecordedLore(from: sequence)
        if baseline.projection.cinemaLocations == nil {
            baseline.projection.cinemaLocations = StoryCinemaLocationStore.snapshot(sessionID: id, through: sequence - 1)
        }
        return baseline
    }

    /// Missing frames do not erase the sequence recorded by the analysis
    /// worker. A manual world-book edit has no automatic history to undo.
    private mutating func rewindRecordedLore(from sequence: Int) {
        entries = entries.excludingAnalysis(from: sequence)
        let retained = Set(entries.map(\.id))
        entryOrder = entryOrder.filter { retained.contains($0.key) }
        activations = activations.filter { retained.contains($0.key) && $0.value < sequence }
    }

    func saveLegacyBaseline(_ sequence: Int, sessionID id: UUID, in db: Database) throws {
        let payload = try JSONEncoder().encode(self)
        try db.execute(sql: """
            UPDATE storyTurnFrames SET legacyBaseline=?
            WHERE sessionID=? AND sequence=? AND beforeDigest IS NULL AND legacyBaseline IS NULL
            """, arguments: [payload, id.uuidString, sequence])
    }

    static func prefix(_ cutoff: Int, of total: Int, sessionID id: UUID, localRewind: Bool = false,
                       ownership: StoryWorldBookOwnership.LiveRows? = nil, in db: Database) throws -> Self {
        guard cutoff >= 0, cutoff <= total else { throw StoryTurnError.staleCount }
        if cutoff == total { return try capture(id, in: db) }
        if var saved = try before(cutoff + 1, sessionID: id, in: db) {
            let live = try ownership ?? StoryWorldBookOwnership.LiveRows(sessionID: id, in: db)
            live.reconcile(&saved)
            saved.projection.keepPlayerChoices(from: StoryDivergenceStore.load(sessionID: id))
            // The player may have corrected a location retroactively. Preserve the
            // selected branch's dated revisions up to the cut, never its discarded tail.
            saved.projection.cinemaLocations = StoryCinemaLocationStore.snapshot(sessionID: id, through: cutoff)
            return saved
        }
        // Pre-v24 had no temporal ledger for variables. Keep the user's local definitions
        // and old time-stamped facts, but do not attribute a later script write to the past.
        if localRewind, var baseline = try legacyBaseline(cutoff + 1, sessionID: id, in: db) {
            let live = try ownership ?? StoryWorldBookOwnership.LiveRows(sessionID: id, in: db)
            live.reconcile(&baseline)
            baseline.projection.keepPlayerChoices(from: StoryDivergenceStore.load(sessionID: id))
            baseline.projection.cinemaLocations = StoryCinemaLocationStore.snapshot(sessionID: id, through: cutoff)
            return baseline
        }
        var legacy = try capture(id, in: db)
        legacy.profileJSON = try StoryCast.omittingUnrecordedRelationships(from: legacy.profileJSON)
        legacy.activations = try localActivations(id.uuidString, through: cutoff, in: db)
        legacy.rewindRecordedLore(from: cutoff + 1)
        if localRewind {
            let known = StorySceneProjection.current(id, through: cutoff)
            legacy.projection.facts = known.facts
            legacy.projection.characters = known.characters
            legacy.projection.anchor = known.anchor
            legacy.projection.worldCursor = known.worldCursor
            legacy.projection.cinemaLocations = known.cinemaLocations
            return legacy
        }
        // nil inherits chatHeader, which describes the imported tip, not this
        // earlier prefix. Mark the browser's unrecorded fields explicitly empty.
        legacy.browserMetadata = Data("{}".utf8)
        legacy.variables = [:]
        legacy.scheduledVariableKeys = nil
        legacy.pluginValues = [:]
        let policy = legacy.projection.divergence
        legacy.projection = .current(id, through: cutoff)
        // Reference consent and player control are settings. A missing frame
        // must not expand reading access or revive later plot events.
        legacy.projection.keepPlayerChoices(from: policy)
        return legacy
    }

    func saveSnapshot(sessionID id: UUID, in db: Database) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(self)
        let digest = Data(SHA256.hash(data: bytes)).base64EncodedString()
        let key = id.uuidString
        try db.execute(sql: """
            INSERT INTO storyBranchSnapshots(sessionID,digest,payload) VALUES(?,?,?)
            ON CONFLICT(sessionID,digest) DO NOTHING
            """, arguments: [key, digest, bytes])
        return digest
    }

    func saveFrame(_ sequence: Int, sessionID id: UUID, selected: Int = 0, in db: Database) throws {
        let digest = try saveSnapshot(sessionID: id, in: db)
        try Self.saveFrame(sequence, sessionID: id, selected: selected, digest: digest, in: db)
    }

    static func saveFrame(_ sequence: Int, sessionID id: UUID, selected: Int, digest: String, in db: Database) throws {
        let key = id.uuidString
        try db.execute(sql: """
            INSERT INTO storyTurnFrames(sessionID,sequence,beforeDigest,selected) VALUES(?,?,?,?)
            """, arguments: [key, sequence, digest, selected])
    }

    static func writePluginValues(_ values: [String: String], sessionID: UUID, in db: Database) throws {
        let data = try JSONEncoder().encode(values)
        try db.execute(sql: "UPDATE storySessions SET pluginState=? WHERE id=?", arguments: [data, sessionID.uuidString])
    }

    /// Reconcile by ID. Deleting and reinserting all local entries would cascade away
    /// activation timers belonging to earlier turns. Shared (NULL-scope) rows are untouched.
    func restore(sessionID id: UUID, includeIdentity: Bool = false, in db: Database) throws {
        let key = id.uuidString
        try LibraryStore.saveStoredVariables(.init(sessionID: id, values: variables,
                                                    scheduledKeys: scheduledVariableKeys), in: db)
        try Self.writePluginValues(pluginValues, sessionID: id, in: db)
        try StoryTavernChatMetadata.store(browserMetadata, sessionID: id, in: db)
        if includeIdentity {
            try db.execute(sql: "UPDATE storySessions SET profileJSON=?,roleName=? WHERE id=?",
                           arguments: [profileJSON, roleName, key])
        }
        var local = Set(try String.fetchAll(db, sql: "SELECT id FROM storyWorldBookEntries WHERE sessionID=?", arguments: [key]))
        for item in entries {
            guard item.sessionID == key else { throw StoryTurnError.storage }
            if local.remove(item.id) != nil { try item.update(db) } else { try item.insert(db) }
            if let order = entryOrder[item.id] {
                try db.execute(sql: "UPDATE storyWorldBookEntries SET tavernOrder=? WHERE id=?", arguments: [order, item.id])
            }
        }
        for obsolete in local {
            try db.execute(sql: "DELETE FROM storyWorldBookEntries WHERE id=? AND sessionID=?", arguments: [obsolete, key])
        }
        var existing = Set(try String.fetchAll(db, sql: "SELECT id FROM storyRegexRules WHERE sessionID=?", arguments: [key]))
        for rule in rules {
            guard rule.sessionID == key else { throw StoryTurnError.storage }
            if existing.remove(rule.id) != nil { try rule.update(db) } else { try rule.insert(db) }
            if let order = ruleOrder[rule.id] {
                try db.execute(sql: "UPDATE storyRegexRules SET tavernOrder=? WHERE id=?", arguments: [order, rule.id])
            }
        }
        for obsolete in existing {
            try db.execute(sql: "DELETE FROM storyRegexRules WHERE id=? AND sessionID=?", arguments: [obsolete, key])
        }
        if !includeIdentity { try restoreActivations(sessionID: id, in: db) }
    }
}

/// Historical and current states use the same map. Global activation IDs are preserved.
struct StoryForkMapping {
    let child: UUID
    private(set) var entries: [String: String] = [:]
    private var rules: [String: String] = [:]
    private let connection: StoryBookConnection?
    init(child: UUID, connection: StoryBookConnection? = nil) {
        self.child = child
        self.connection = connection
    }

    mutating func copy(_ input: StoryTimelineState) throws -> StoryTimelineState {
        var output = input
        try connection?.adapt(&output)
        output.entries = input.entries.map { row in
            let source = "xb:\(row.sessionID ?? ""):"
            let id: String
            if let mapped = entries[row.id] { id = mapped }
            else if row.id.hasPrefix(source) {
                // Scheduled archives use a deterministic key when updating a topic.
                id = "xb:\(child.uuidString):" + String(row.id.dropFirst(source.count))
            } else { id = UUID().uuidString }
            entries[row.id] = id
            var copy = StoryWorldBookRecord(id: id, sessionID: child, keywords: row.keywords,
                content: row.content, constant: row.constant, priority: row.priority, scanDepth: row.scanDepth,
                position: row.position, enabled: row.enabled, groupName: row.groupName, spoilerGuard: row.spoilerGuard)
            copy.triggers = row.triggers
            copy.analysisHistory = row.analysisHistory
            return copy
        }
        output.rules = input.rules.map { row in
            let id = rules[row.id] ?? UUID().uuidString
            rules[row.id] = id
            return StoryRegexRecord(id: id, sessionID: child, name: row.name, pattern: row.pattern,
                replacement: row.replacement, stage: row.stage, priority: row.priority, enabled: row.enabled)
        }
        output.activations = [:]
        output.entryOrder = [:]
        output.ruleOrder = [:]
        for (source, seq) in input.activations {
            if let dest = entries[source] { output.activations[dest] = seq }
        }
        for (source, order) in input.entryOrder {
            if let dest = entries[source] { output.entryOrder[dest] = order }
        }
        for (source, order) in input.ruleOrder {
            if let dest = rules[source] { output.ruleOrder[dest] = order }
        }
        return output
    }
}
