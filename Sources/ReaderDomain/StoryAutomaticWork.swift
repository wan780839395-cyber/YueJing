import CryptoKit
import Foundation
import GRDB

/// Persisted user preference for background recurring story analysis (`StoryRecurringTaskPlugin`).
/// Defaults to disabled so no extra model request is ever sent without explicit opt-in.
public enum StoryRecurringAnalysisSettings {
    public static let enabledKey = "story.recurringAnalysis.enabled"
    public static let intervalKey = "story.recurringAnalysis.interval"
    public static let customPromptKey = "story.recurringAnalysis.customPrompt"
    public static let intervalOptions = [3, 5, 10]
    public static let defaultInterval = 5

    public static func normalizedInterval(_ value: Int) -> Int {
        intervalOptions.contains(value) ? value : defaultInterval
    }

    public static func customPrompt(defaults: UserDefaults = .standard) -> String? {
        let raw = defaults.string(forKey: customPromptKey) ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public static func makePlugin(defaults: UserDefaults = .standard) -> StoryRecurringTaskPlugin {
        let enabled = defaults.bool(forKey: enabledKey)
        let storedInterval = defaults.integer(forKey: intervalKey)
        let interval = normalizedInterval(storedInterval)
        let customTemplate = customPrompt(defaults: defaults)
        return StoryRecurringTaskPlugin(
            every: interval,
            enabled: enabled,
            customPromptTemplate: customTemplate,
            followsPreferences: true
        )
    }
}

/// A configured rule, not a callback to rerun the preset or the native plugin.
struct StoryStageRule: Equatable, Sendable {
    let interval: Int
    let template: String?
    let followsPreferences: Bool

    init(interval: Int, template: String? = nil, followsPreferences: Bool = false) {
        self.interval = interval
        let trimmed = template?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.template = trimmed?.isEmpty == false ? (followsPreferences ? trimmed : template) : nil
        self.followsPreferences = followsPreferences
    }

    var slot: String {
        let bytes = Data((template ?? "").utf8)
        return "stage.\(interval)." + SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    func isCurrent(defaults: UserDefaults = .standard) -> Bool {
        guard followsPreferences else { return true }
        let active = StoryRecurringAnalysisSettings.makePlugin(defaults:defaults)
        return active.enabled && active.interval == interval && active.customPromptTemplate == template
    }
}

/// Retire a stage in the same transaction that saves its verified output.
enum StoryStageSettlement: Sendable {
    case automatic(slot: String, review: UUID)
    case manual(interval: Int, template: String?)

    func finish(sessionID: UUID, count: Int, in db: Database) throws {
        switch self {
        case let .automatic(slot, review):
            try db.execute(sql: "DELETE FROM storyAutomaticWork WHERE sessionID=? AND slot=? AND review=?",
                           arguments:[sessionID.uuidString, slot, review.uuidString])
            guard db.changesCount == 1 else { throw StoryTurnError.staleCount }
        case let .manual(interval, template):
            let coveredAfter = count - min(count, max(1, interval))
            for reminder in try StoryAutomaticRows.load(sessionID, in:db) where reminder.kind == .memory {
                let parts = reminder.slot.split(separator:".")
                guard parts.count == 3, let span = Int(parts[1]), span > 0,
                      reminder.since - min(reminder.since, span) >= coveredAfter,
                      StoryStageRule(interval:span, template:template).slot == reminder.slot else { continue }
                try db.execute(sql: "DELETE FROM storyAutomaticWork WHERE sessionID=? AND slot=?",
                               arguments:[sessionID.uuidString, reminder.slot])
            }
        }
    }
}

public struct StoryPendingAssistance: Identifiable, Equatable, Sendable {
    public var id: String { kind.rawValue }
    public let kind: StoryTaskKind
    public let sinceTurn: Int
    public let detail: String

    struct Stage: Equatable, Sendable {
        let sessionID: UUID
        let slot, origin, review: String
    }
    let blockedStage: Stage?
    public var canSkipStage: Bool { blockedStage != nil }

    /// The visible row groups a single purpose. Only the failed slots from
    /// that review may be retried, never neighbouring queued introductions.
    struct Retry: Equatable, Sendable {
        let sessionID: UUID
        let review: UUID
        let tickets: [StoryAutomaticTicket]
    }
    var retry: Retry?
    public var canRetry: Bool { retry != nil }
    public var retryID: String? { retry.map { kind.rawValue + "." + $0.review.uuidString } }
}

enum StoryAutomaticStatus: String, Sendable {
    case queued, budget, configuration, context, partial, interrupted, absent, paused, changed

    var isFailure: Bool {
        switch self {
        case .partial, .interrupted, .configuration: true
        case .queued, .budget, .context, .absent, .paused, .changed: false
        }
    }

    var detail: String {
        switch self {
        case .queued: "已登记，等待合适的剧情和执行条件。"
        case .budget: "本幕额度不足，下一幕会先核对是否仍需要。"
        case .configuration: "请检查辅助模型与直发授权，已保留待办。"
        case .context: "资料超过当前请求容量，已保留待办。"
        case .partial: "未能核实全部结果，已保留有效部分。"
        case .interrupted: "请求未完成，已保留待办。"
        case .absent: "等人物再次登场时核对缺失资料。"
        case .paused: "自动辅助已关闭。"
        case .changed: "剧情或设置有变化，下一幕会重新核对。"
        }
    }
}

struct StoryAutomaticTicket: Equatable, Sendable {
    let slot: String
    let origin: String
    let since: Int
    var status: StoryAutomaticStatus
    var lastAttempt: Int?
    var review: String?

    var isSceneFailure: Bool {
        (kind == .world || kind == .people) && status.isFailure
    }

    // The current scene can have public mentions before it has a person
    // ID. Its evidence expires with the scene, unlike a known person's gaps.
    static let cast = "scene.cast"
    static func person(_ id: UUID) -> String { "person." + id.uuidString }
    var personID: UUID? { slot.hasPrefix("person.") ? UUID(uuidString: String(slot.dropFirst(7))) : nil }
    var kind: StoryTaskKind { slot == "world" ? .world : (slot == Self.cast || personID != nil ? .people : .memory) }

    // A fresh, unattempted need gets a turn ahead of a previously attempted one.
    // A failure cannot indefinitely consume the next allowance ahead of older work.
    var priority: (Int, Int, Int, String) {
        (lastAttempt ?? (since - 1), lastAttempt == nil ? 0 : 1, since, slot)
    }
}

/// Rebuild the candidate set from current local facts each time. Stored rows are
/// reminders only. They do not grant access to a person, a branch or a model.
struct StoryAutomaticBatch: Sendable {
    let owner: StorySession
    let turn: StoryTurn
    let revision: Int
    let review: UUID
    let settings: StoryWorldSettings?
    let rules: [StoryStageRule]
    let work: [StoryWorldInference.Work]
    let tickets: [StoryAutomaticTicket]

    var sessionID: UUID { owner.id }

    /// If introductions and world work require separate inputs, give an
    /// equally old stage a chance to share with either, before spending a slot.
    func lead(in open: Set<String>) -> StoryAutomaticTicket? {
        guard let oldest = tickets.first(where: { open.contains($0.slot) }) else { return nil }
        guard settings?.strategy == .balanced, work.count > 1,
              let stage = tickets.first(where: { $0.kind == .memory && open.contains($0.slot) }),
              stage.lastAttempt == oldest.lastAttempt && stage.since == oldest.since,
              rules.contains(where: { $0.slot == stage.slot && $0.template == nil }) else { return oldest }
        return stage
    }

    static func plan(owner: StorySession, turn: StoryTurn, revision: Int,
                     settings: StoryWorldSettings?, rules: [StoryStageRule], previous: [StoryAutomaticTicket],
                     work: [StoryWorldInference.Work]) -> Self {
        let old = Dictionary(uniqueKeysWithValues: previous.map { ($0.slot, $0) })
        var wanted = Set<String>()
        var due: [StoryStageRule] = []
        for rule in rules where rule.interval > 0 {
            let slot = rule.slot
            guard old[slot] != nil || turn.sequence.isMultiple(of: rule.interval) else { continue }
            if wanted.insert(slot).inserted { due.append(rule) }
        }
        for job in work {
            if job.purposes.contains(.world) { wanted.insert("world") }
            if job.reviewCast { wanted.insert(StoryAutomaticTicket.cast) }
            wanted.formUnion(job.targets.map(StoryAutomaticTicket.person))
        }
        let tickets = wanted.map { slot in
            old[slot] ?? .init(slot:slot, origin:turn.id.uuidString, since:turn.sequence, status:.queued)
        }.sorted { $0.priority < $1.priority }
        return .init(owner:owner, turn:turn, revision:revision, review:UUID(), settings:settings,
                     rules:due, work:work, tickets:tickets)
    }
}

enum StoryAutomaticRows {
    static func load(_ id: UUID, in db: Database) throws -> [StoryAutomaticTicket] {
        let rows = try Row.fetchAll(db, sql: """
            SELECT w.slot, w.status, w.lastAttempt, t.sequence, w.turnID, w.review FROM storyAutomaticWork w
            JOIN storyTurns t ON w.turnID=t.id AND w.sessionID=t.sessionID
            WHERE w.sessionID=? ORDER BY t.sequence,w.slot
            """, arguments: [id.uuidString])
        return rows.map { row in
            .init(slot:row["slot"], origin:row["turnID"], since:row["sequence"],
                  status:StoryAutomaticStatus(rawValue:row["status"]) ?? .queued,
                  lastAttempt:row["lastAttempt"], review:row["review"])
        }
    }

    /// Restore scene reviews only for director insertions on their own source row.
    /// Stage analysis reads raw history. Variables and transcript edits can change
    /// the input, so they continue to invalidate all affected reviews.
    static func updatingMetadata(sessionID: UUID, from sequence: Int, directorTurn: UUID? = nil, in db: Database,
                                 update: () throws -> Void) throws -> Bool {
        let held = try load(sessionID, in:db).filter { $0.since >= sequence }
        try update()
        guard db.changesCount == 1 else { return false }
        guard !held.isEmpty else { return true }
        let fresh = UUID().uuidString
        for item in held {
            let sameScene = item.kind != .memory && directorTurn?.uuidString == item.origin
            try db.execute(sql: """
                INSERT OR IGNORE INTO storyAutomaticWork(sessionID,slot,turnID,status,lastAttempt,review)
                VALUES(?,?,?,?,?,?)
                """, arguments:[sessionID.uuidString, item.slot, item.origin,
                                (sameScene ? item.status : .changed).rawValue,
                                item.lastAttempt, sameScene ? item.review : fresh])
        }
        return true
    }

    static func register(_ batch: StoryAutomaticBatch, archived: Set<String>, absent: Set<String>, in db: Database) throws {
        let session = batch.sessionID.uuidString, token = batch.review.uuidString
        for slot in archived {
            try db.execute(sql: "DELETE FROM storyAutomaticWork WHERE sessionID=? AND slot=?", arguments: [session, slot])
        }
        for slot in absent {
            try db.execute(sql: """
                UPDATE storyAutomaticWork SET review=?,status=? WHERE sessionID=? AND slot=?
                """, arguments: [token, StoryAutomaticStatus.absent.rawValue, session, slot])
        }
        for ticket in batch.tickets {
            try db.execute(sql: """
                INSERT INTO storyAutomaticWork(sessionID,slot,turnID,status,review) VALUES(?,?,?,?,?)
                ON CONFLICT(sessionID,slot) DO UPDATE SET review=excluded.review,status=excluded.status
                """, arguments: [session, ticket.slot, batch.turn.id.uuidString, StoryAutomaticStatus.queued.rawValue, token])
        }
    }

    static func current(_ batch: StoryAutomaticBatch, in db: Database) throws -> Set<String> {
        Set(try String.fetchAll(db, sql: """
            SELECT slot FROM storyAutomaticWork WHERE sessionID=? AND review=?
            """, arguments: [batch.sessionID.uuidString, batch.review.uuidString]))
    }

    /// A deliberate skip from a capacity warning addresses only the shown
    /// review. A new review may already have found a fitting context.
    static func skip(_ stage: StoryPendingAssistance.Stage, in db: Database) throws {
        try db.execute(sql: """
            DELETE FROM storyAutomaticWork WHERE status=? AND sessionID=? AND slot=? AND turnID=? AND review=?
            """, arguments:[StoryAutomaticStatus.context.rawValue, stage.sessionID.uuidString,
                             stage.slot, stage.origin, stage.review])
        guard db.changesCount == 1 else { throw StoryTaskProblem.changed }
    }

    /// Explicit withdrawal follows the original need across a newer review,
    /// but it cannot cancel a new introduction that reused a sequence number.
    static func cancel(_ batch: StoryAutomaticBatch, slots: Set<String>, in db: Database) throws {
        for ticket in batch.tickets where slots.contains(ticket.slot) {
            try db.execute(sql: """
                DELETE FROM storyAutomaticWork WHERE sessionID=? AND slot=? AND turnID=?
                """, arguments: [batch.sessionID.uuidString, ticket.slot, ticket.origin])
        }
    }

    /// Older completions must never erase or relabel work already reconsidered by a newer turn.
    static func settle(_ batch: StoryAutomaticBatch, slots: Set<String>, status: StoryAutomaticStatus?,
                       attempted: Bool, in db: Database) throws {
        let session = batch.sessionID.uuidString, token = batch.review.uuidString
        for slot in slots {
            if let status {
                let sequence: Int? = attempted ? batch.turn.sequence : nil
                try db.execute(sql: """
                    UPDATE storyAutomaticWork SET status=?,lastAttempt=COALESCE(?,lastAttempt)
                    WHERE sessionID=? AND slot=? AND review=?
                    """, arguments: [status.rawValue, sequence, session, slot, token])
            } else {
                try db.execute(sql: """
                    DELETE FROM storyAutomaticWork WHERE sessionID=? AND slot=? AND review=?
                    """, arguments: [session, slot, token])
            }
        }
    }
}

extension LibraryService {
    /// A filtered signal for the theater. It never carries actor names,
    /// request bodies, private events, credentials or error descriptions.
    public nonisolated static var storyAssistanceDidChange: Notification.Name {
        Notification.Name("YueJing.storyAssistanceDidChange")
    }

    public func failedStoryAssistance(sessionID: UUID) async throws -> [StoryPendingAssistance] {
        try await store.pendingStoryAssistance(sessionID:sessionID, failuresOnly:true)
    }

    public func skipDeferredStage(_ item: StoryPendingAssistance, sessionID: UUID) async throws {
        guard let stage = item.blockedStage, stage.sessionID == sessionID else { throw StoryTaskProblem.changed }
        try await store.skipDeferredStage(stage)
    }

    public func pendingStoryAssistance(sessionID: UUID) async throws -> [StoryPendingAssistance] {
        try await store.pendingStoryAssistance(sessionID:sessionID)
    }
}
