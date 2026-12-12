import Foundation
import GRDB

public extension StoryWorldBook {
    /// A roster UUID belongs to one branch. A source ID identifies an imported card
    /// across rosters, irrespective of its editable display name or nickname.
    enum Owner: Hashable, Sendable {
        case global
        case session
        case speaker(UUID)
        case persona(UUID)
        case card(String)
        case sharedCard(String)
        case invalid

        public var isGlobal: Bool {
            switch self {
            case .global, .sharedCard: return true
            default: return false
            }
        }

        public var isIdentityBound: Bool {
            self != .global && self != .session
        }

        fileprivate func isSelectable(in session: StorySession?) -> Bool {
            switch self {
            case .global: return true
            case .session: return session != nil
            case .speaker(let id): return session?.profile?.cast?.members.contains { $0.id == id } == true
            case .persona(let id): return session?.profile?.cast?.personas.contains { $0.id == id } == true
            case .card(let source), .sharedCard(let source):
                guard !source.isEmpty, let profile = session?.profile else { return false }
                if let cast = profile.cast { return cast.members.contains { $0.card.sourceID == source } }
                return profile.tavernCard?.sourceID == source
            case .invalid: return false
            }
        }
    }
}

extension StoryWorldBook {
    struct ActiveIdentity: Equatable, Sendable {
        let sessionID: UUID
        let speakerID: UUID?
        let personaID: UUID?
        let sourceID: String?

        init(_ session: StorySession, includesSpeaker: Bool = true) {
            let cast = session.profile?.cast
            let hasSpeaker = includesSpeaker && !session.isPlayerImpersonation
                && !session.isNarratorGeneration && session.speakerSelectionIssue == nil
            sessionID = session.id
            speakerID = hasSpeaker ? cast?.speaker?.id : nil
            personaID = cast?.activePersona?.id
            sourceID = hasSpeaker ? session.speakerCard?.sourceID : nil
        }

        func accepts(_ owner: Owner) -> Bool {
            switch owner {
            case .global, .session: return true
            case .speaker(let id): return speakerID == id
            case .persona(let id): return personaID == id
            case .card(let source), .sharedCard(let source): return !source.isEmpty && sourceID == source
            case .invalid: return false
            }
        }
    }

    static func owner(_ triggers: Triggers?, global: Bool) -> Owner {
        // Unrecognized combinations must not silently widen private material.
        switch (triggers?.speakerID, triggers?.personaID, triggers?.speakerCardID) {
        case (nil, nil, nil): return global ? .global : .session
        case (let id?, nil, nil) where !global: return .speaker(id)
        case (nil, let id?, nil) where !global: return .persona(id)
        case (nil, nil, let id?) where !id.isEmpty: return global ? .sharedCard(id) : .card(id)
        default: return .invalid
        }
    }
}

/// A request-only read set. The projected definition decides which entries a caller
/// can see, while the live row at preview time is the baseline for concurrent edits.
/// These can legitimately differ on a reroll. Never compare a pre-turn body to the
/// tip's current text, or assume a historical row still exists at the tip.
struct StoryWorldBookAccess: Sendable, Equatable {
    private struct Permission: Sendable, Equatable {
        let owner: StoryWorldBook.Owner
        let enabled: Bool
        let spoilerGuard: Bool
        let privateRow: StoryWorldBookRecord?

        init(_ row: StoryWorldBookRecord) {
            owner = row.worldBookOwner
            enabled = row.enabled
            spoilerGuard = row.spoilerGuard
            privateRow = row.isIdentityBound ? row : nil
        }
    }

    private struct Observed: Sendable, Equatable {
        let owner: StoryWorldBook.Owner
        let live: Permission?
    }

    private let sessionID: UUID
    private var identity: StoryWorldBook.ActiveIdentity?
    private var observed: [String: Observed] = [:]

    init(entries: [StoryWorldBookRecord], sessionID: UUID, rewinding: Bool, in db: Database) throws {
        self.sessionID = sessionID
        let live: [String: Permission]
        if rewinding {
            live = try Self.permissions(for: sessionID, keys: Set(entries.map(\.id)), in: db)
        } else { live = [:] }
        let key = sessionID.uuidString
        for entry in entries where entry.sessionID == nil || entry.sessionID == key {
            let current = rewinding ? live[entry.id] : Permission(entry)
            observed[entry.id] = Observed(owner: entry.worldBookOwner, live: current)
        }
    }

    /// Include even a nonmatching keyword: the plugin and tool views can read it.
    /// A different speaker's excluded records and unrelated additions are not inputs.
    func projected(for session: StorySession) -> Self {
        var copy = self
        let current = StoryWorldBook.ActiveIdentity(session)
        copy.identity = current
        copy.observed = observed.filter { current.accepts($0.value.owner) }
        return copy
    }

    /// Called before releasing the request, and inside the writer before any rewind,
    /// timer, tool, plugin or transcript mutation.
    func validate(for session: StorySession, in db: Database) throws {
        guard session.id == sessionID, identity == StoryWorldBook.ActiveIdentity(session) else {
            throw StoryTurnError.staleCount
        }
        if observed.values.contains(where: { $0.owner.isIdentityBound }) {
            let stored = try StoryWorldBookOwnership.session(sessionID, in: db)
            guard session.isSameCast(as: stored) else { throw StoryTurnError.staleCount }
        }
        let current = try Self.permissions(for: sessionID, keys: Set(observed.keys), in: db)
        // A transfer between global and local issues a new ID. Losing the old row
        // must invalidate the draft even when the original scope was public.
        for (id, prior) in observed where current[id] != prior.live { throw StoryTurnError.staleCount }
    }

    /// A reroll may have restored a frame between validation and activation. Check
    /// the actual target again, including timers inherited from a continued reply.
    static func canActivate(_ entryID: String, for session: StorySession, in db: Database) throws -> Bool {
        guard let row = try StoryWorldBookRecord.fetchOne(db, key: entryID) else { return false }
        return row.enabled && row.applies(to: session)
    }

    private static func permissions(for id: UUID, keys: Set<String>, in db: Database) throws -> [String: Permission] {
        guard !keys.isEmpty else { return [:] }
        let cursor = try Row.fetchCursor(db, sql: """
            SELECT * FROM storyWorldBookEntries WHERE sessionID IS NULL OR sessionID=?
            """, arguments: [id.uuidString])
        var result: [String: Permission] = [:]
        while let row = try cursor.next() {
            try Task.checkCancellation()
            let key: String = row["id"]
            guard keys.contains(key) else { continue }
            result[key] = Permission(try StoryWorldBookRecord(row: row))
        }
        return result
    }
}

public extension StoryWorldBook.Triggers {
    mutating func assignOwner(_ owner: StoryWorldBook.Owner) {
        guard owner != .invalid else { return }
        if let speakerID, owner != .speaker(speakerID) { hostPrimaryBook = nil }
        speakerID = nil
        personaID = nil
        speakerCardID = nil
        switch owner {
        case .speaker(let id): speakerID = id
        case .persona(let id): personaID = id
        case .card(let id), .sharedCard(let id): speakerCardID = id
        default: break
        }
    }
}

public extension StoryWorldBook.Entry {
    var worldBookOwner: StoryWorldBook.Owner {
        StoryWorldBook.owner(triggers, global: sessionID == nil)
    }

    var isIdentityBound: Bool { worldBookOwner.isIdentityBound }

    func applies(to session: StorySession) -> Bool {
        matchesOwner(.init(session))
    }

    internal func matchesOwner(_ identity: StoryWorldBook.ActiveIdentity?) -> Bool {
        guard let identity else { return !isIdentityBound }
        return (sessionID == nil || sessionID == identity.sessionID) && identity.accepts(worldBookOwner)
    }
}

public extension StoryWorldBookRecord {
    var worldBookOwner: StoryWorldBook.Owner {
        StoryWorldBook.owner(triggers, global: sessionID == nil)
    }

    var isIdentityBound: Bool { worldBookOwner.isIdentityBound }

    /// Scope only. The manager still needs to show disabled records, and the scanner
    /// applies enabled flags, group switches and ST filters separately.
    func applies(to session: StorySession) -> Bool {
        guard sessionID == nil || sessionID == session.id.uuidString else { return false }
        let owner = worldBookOwner
        return !owner.isIdentityBound || StoryWorldBook.ActiveIdentity(session).accepts(owner)
    }
}

enum StoryWorldBookOwnership {
    /// Read once in the same transaction as a rewind or fork. Only an explicit
    /// transfer of a still-existing local row overrides its recorded history.
    /// Never infer a transfer by matching content, names, or global book IDs.
    struct LiveRows {
        private let sessionKey: String
        private var records: [String: StoryWorldBookRecord] = [:]
        private var order: [String: Int64] = [:]

        init(sessionID: UUID, in db: Database) throws {
            sessionKey = sessionID.uuidString
            let cursor = try Row.fetchCursor(db, sql: "SELECT * FROM storyWorldBookEntries WHERE sessionID=?",
                                             arguments: [sessionKey])
            while let row = try cursor.next() {
                try Task.checkCancellation()
                let record = try StoryWorldBookRecord(row: row)
                records[record.id] = record
                if let value = row["tavernOrder"] as Int64? { order[record.id] = value }
            }
        }

        /// Reuse the complete live row. Assigning today's owner to an older
        /// private body could disclose the former owner's text to the new one.
        @discardableResult
        func reconcile(_ state: inout StoryTimelineState) -> Set<String> {
            var changed = Set<String>()
            for index in state.entries.indices {
                let old = state.entries[index]
                guard old.sessionID == sessionKey, let current = records[old.id],
                      old.worldBookOwner != current.worldBookOwner else { continue }
                state.entries[index] = current
                state.entryOrder[old.id] = order[old.id]
                state.activations[old.id] = nil
                changed.insert(old.id)
            }
            return changed
        }

        /// A candidate also has its own turn-level timers, outside the frame.
        func reconcile(_ archive: inout StoryReplyArchive) {
            guard var state = archive.state else { return }
            let changed = reconcile(&state)
            guard !changed.isEmpty else { return }
            archive.state = state
            archive.activations.removeAll { changed.contains($0) }
        }
    }

    static func session(_ id: UUID, in db: Database) throws -> StorySession {
        guard let row = try Row.fetchOne(db, sql: """
            SELECT s.* FROM storySessions AS s LEFT JOIN books AS b ON b.id=s.bookID AND b.versionID=s.versionID
            WHERE s.id=? AND ((s.bookID IS NULL AND s.versionID IS NULL) OR b.id IS NOT NULL)
            """, arguments: [id.uuidString]) else { throw StoryTurnError.unavailableSession }
        return try StoryRows.decode(row)
    }

    /// Only explicit native decisions can transfer a row between scopes.
    /// Compare the entire row in the writer; stale editors cannot widen a newer scope.
    static func save(_ proposed: StoryWorldBookRecord, replacing original: StoryWorldBookRecord?,
                     in sessionID: UUID?, db: Database, asPrimary: Bool = false) throws {
        try Task.checkCancellation()
        let current = try sessionID.map { try session($0, in: db) }
        let allowed = sessionID?.uuidString
        guard proposed.sessionID == nil || proposed.sessionID == allowed,
              original?.sessionID == nil || original?.sessionID == allowed,
              original == nil || original?.id == proposed.id,
              try StoryWorldBookRecord.fetchOne(db, key: proposed.id) == original,
              proposed.worldBookOwner != .invalid else { throw StoryTurnError.staleCount }
        let ownershipChanged = proposed.worldBookOwner != original?.worldBookOwner
        if ownershipChanged && !proposed.worldBookOwner.isSelectable(in: current) { throw StoryTurnError.staleCount }
        var row = proposed
        row.analysisHistory = nil
        if ownershipChanged { row.triggers?.hostPrimaryBook = nil }
        if asPrimary {
            guard let id = current?.speakerID, row.worldBookOwner == .speaker(id),
                  original?.sessionID == row.sessionID else { throw StoryTurnError.staleCount }
            row.triggers?.hostPrimaryBook = true
        }
        if let original, original.sessionID != row.sessionID {
            // Timeline frames may still refer to the old branch ID. Never reuse it for a
            // global entry or carry a previous scope's cooldown into the destination.
            var moved = StoryWorldBookRecord(sessionID: row.sessionID.flatMap(UUID.init(uuidString:)),
                keywords: row.keywords, content: row.content, constant: row.constant, priority: row.priority,
                scanDepth: row.scanDepth, position: row.position, enabled: row.enabled, groupName: row.groupName,
                spoilerGuard: row.spoilerGuard)
            moved.triggers = row.triggers
            try moved.insert(db)
            try db.execute(sql: """
                UPDATE storyWorldBookEntries SET tavernOrder=(
                    SELECT tavernOrder FROM storyWorldBookEntries WHERE id=?
                ) WHERE id=?
                """, arguments: [original.id, moved.id])
            guard try StoryWorldBookRecord.deleteOne(db, key: original.id) else { throw StoryTurnError.staleCount }
        } else if original != nil {
            if ownershipChanged {
                try db.execute(sql: "DELETE FROM storyWorldBookActivations WHERE entryID=?", arguments: [row.id])
            }
            try row.update(db)
        } else {
            try row.insert(db)
        }
        try Task.checkCancellation()
    }
}

public extension LibraryService {
    func applicableStoryWorldBookEntries(sessionID: UUID) async throws -> [StoryWorldBookRecord] {
        try await store.applicableStoryWorldBookEntries(sessionID: sessionID)
    }

    func saveOwnedStoryWorldBookEntry(_ row: StoryWorldBookRecord, replacing original: StoryWorldBookRecord?,
                                      in sessionID: UUID?) async throws {
        try await store.saveOwnedStoryWorldBookEntry(row, replacing: original, in: sessionID)
    }
}
