import Foundation
import GRDB

/// One source of truth for the native prompt, the browser and local tools.
/// A reroll reads the branch immediately before the tip. Globals are live.
struct StoryTavernInputs {
    let entries: [StoryWorldBookRecord]
    let rules: [StoryRegexRecord]
    let variables: [String: String]
    let pluginValues: [String: String]
    let prefix: StoryTimelineState?

    init(_ id: UUID, through cutoff: Int?, of count: Int?, in db: Database) throws {
        if let cutoff, let count, cutoff < count {
            let state = try StoryTimelineState.prefix(cutoff, of: count, sessionID: id, localRewind: true, in: db)
            let entryOrder = try StoryTimelineState.order(StoryWorldBookRecord.self, sessionID: nil, in: db)
                .merging(state.entryOrder) { _, local in local }
            let ruleOrder = try StoryTimelineState.order(StoryRegexRecord.self, sessionID: nil, in: db)
                .merging(state.ruleOrder) { _, local in local }
            entries = try (LibraryStore.applicable(StoryWorldBookRecord.self, to: nil, in: db) + state.entries)
                .sorted { ($0.priority, entryOrder[$0.id] ?? 0) < ($1.priority, entryOrder[$1.id] ?? 0) }
            rules = try (LibraryStore.applicable(StoryRegexRecord.self, to: nil, in: db) + state.rules)
                .sorted { ($0.priority, ruleOrder[$0.id] ?? 0) < ($1.priority, ruleOrder[$1.id] ?? 0) }
            variables = state.variables
            pluginValues = state.pluginValues
            prefix = state
        } else {
            entries = try LibraryStore.applicable(StoryWorldBookRecord.self, to: id, in: db)
            rules = try LibraryStore.applicable(StoryRegexRecord.self, to: id, in: db)
            variables = try LibraryStore.variables(id, in: db).values
            let data = try Data.fetchOne(db, sql: "SELECT pluginState FROM storySessions WHERE id=?", arguments: [id.uuidString])
            pluginValues = try data.map { try JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
            prefix = nil
        }
    }

    func browserView(for session: StorySession, through cutoff: Int?, hearingFrom: Int? = nil, in db: Database) throws -> StoryTavernHookView {
        let prompts: [StoryHostPromptInjection]
        let scriptData: Data?
        if let prefix {
            prompts = prefix.projection.prompts
            // A missing file at the fork point is a meaningful empty value.
            scriptData = prefix.projection.scriptData
        } else {
            prompts = StoryHostPromptInjectionStore.load(sessionID: session.id)
            scriptData = StoryTavernScriptState.snapshot(sessionID: session.id)
        }
        return .init(variables: variables, entries: entries.excludingAnalysis(from: hearingFrom).filter { $0.applies(to: session) },
                     rules: rules, prompts: prompts, scriptData: scriptData,
                     metadata: try StoryTavernChatMetadata.fetch(session.id, prefix: prefix, through: cutoff, in: db))
    }
}

struct StoryTavernHookView: Sendable, Equatable {
    var variables: [String: String]
    var entries: [StoryWorldBookRecord]
    let rules: [StoryRegexRecord]
    var prompts: [StoryHostPromptInjection]
    var scriptData: Data?
    var metadata: StoryTavernChatMetadata
}

/// Only values cross from the WKWebView actor to the store. The live page cannot
/// mutate a sealed write, the saved frame, or the archive of the outgoing candidate.
struct StoryTavernHookWrite: Sendable {
    let session: StorySession
    let requestID: UUID
    let revision: Int
    let count: Int
    let cutoff: Int
    let original: StoryTavernHookView
    var value: StoryTavernHookView
    let originalGlobals: [String: String]
    var globals: [String: String]
    var pendingUser: StoryTurn?
    var sourceAction: String?
    var hearingFrom: Int?
    var quickReplies: [StoryQuickAction] = []
    var generationReplies: [StoryGenerationQuickReply] = []
    var browserEvents = true
    var rewinding: Bool { cutoff < count }

    func matches(_ draft: StoryGenerationDraft) -> Bool {
        session.id == draft.session.id && requestID == draft.webHookRequestID && revision == draft.historyRevision
            && StoryWorldBook.ActiveIdentity(session) == StoryWorldBook.ActiveIdentity(draft.session)
            && draft.expectedCount + (draft.replacingTurnID == nil ? 0 : 1) == count
            && draft.expectedCount + (draft.continuation == nil ? 0 : 1) == cutoff
    }

    func validate(for draft: StoryGenerationDraft, in db: Database) throws {
        guard matches(draft) else { throw StoryTurnError.staleCount }
        try validateProjection(in: db)
    }

    func validateProjection(in db: Database) throws {
        let latest = try StoryTavernInputs(session.id, through: cutoff, of: count, in: db)
        guard try latest.browserView(for: session, through: cutoff, hearingFrom: hearingFrom, in: db) == original else { throw StoryTurnError.staleCount }
    }

    func overlay(_ config: inout StoryTavernConfiguration, for current: StorySession,
                 revision: Int, through end: Int, of total: Int) throws {
        guard requestID == config.webHookRequestID, self.revision == revision, count == total, cutoff == end,
              session.id == current.id, StoryWorldBook.ActiveIdentity(session) == StoryWorldBook.ActiveIdentity(current)
        else { throw StoryTurnError.staleCount }
        config.branchVariables[current.id] = value.variables
        config.storedWorldBookEntries = value.entries
        var scene = config.projectedScene ?? StorySceneProjection.current(current.id)
        scene.prompts = value.prompts
        scene.scriptData = value.scriptData
        config.projectedScene = scene
    }

    /// The before-frame and the old candidate have already been saved. The
    /// branch is now at the correct prefix, even when the old and new tips differ.
    func apply(in db: Database) throws {
        if original.metadata != value.metadata {
            try StoryTavernChatMetadata.store(value.metadata.json, sessionID: session.id, in: db)
        }
        if original.variables != value.variables {
            try LibraryStore.saveVariables(.init(sessionID: session.id, values: value.variables), in: db)
        }
        if value.entries != original.entries {
            let previous = Dictionary(uniqueKeysWithValues: original.entries.map { ($0.id, $0) })
            for row in value.entries where previous[row.id] != row {
                try Task.checkCancellation()
                guard row.sessionID == session.id.uuidString, row.applies(to: session) else { throw StoryTurnError.staleCount }
                if let initial = previous[row.id] {
                    guard try StoryWorldBookRecord.fetchOne(db, key: row.id) == initial else { throw StoryTurnError.staleCount }
                    try row.update(db)
                } else {
                    try row.insert(db)
                }
            }
        }
    }

    func publish(restoring prefix: StorySceneProjection?) {
        if var scene = prefix {
            scene.prompts = value.prompts
            scene.scriptData = value.scriptData
            scene.publish(to: session.id)
        } else {
            if original.prompts != value.prompts {
                StoryHostPromptInjectionStore.save(value.prompts, sessionID: session.id)
            }
            if original.scriptData != value.scriptData {
                StoryTavernScriptState.restore(value.scriptData, sessionID: session.id)
            }
        }
    }
}

@MainActor
public final class StoryTavernHookWorkspace {
    public var requestTrace: StoryRequestTrace?
    public var requiresBrowserProcessing = false
    public private(set) var requestExtensionPrompts: [StoryBrowserExtensionPrompt] = []
    private var write: StoryTavernHookWrite
    private let initialPlayer: StoryTurn?
    public let tokenLimits: StoryTavernTokenLimits?
    private var cancelled = false
    private var playerTextFrozen = false
    private var preparationStarted = false
    private var worldInfoHandler: (@MainActor @Sendable (String) async throws -> Void)?
    public private(set) var isSealed = false
    public private(set) var committed = false
    public private(set) var committedMetadata: StoryTavernChatMetadata?
    public private(set) var needsGlobalRefresh = false

    init(_ input: StoryTavernHookWrite, tokenLimits: StoryTavernTokenLimits? = nil) {
        write = input
        initialPlayer = input.pendingUser
        self.tokenLimits = tokenLimits
    }
    public var sessionID: UUID { write.session.id }
    public var requestID: UUID { write.requestID }
    public var rewinding: Bool { write.rewinding }
    public var hasChanges: Bool { write.original != write.value || write.originalGlobals != write.globals || initialPlayer != pendingUser }
    public var globalVariables: [String: String] {
        get { write.globals }
        set {
            guard !isSealed else { return }
            write.globals = StoryGlobalVariablesStore.visible(newValue, sessionID: sessionID, rewinding: rewinding)
        }
    }
    public var pendingUser: StoryTurn? { write.pendingUser }
    public var sendsUserEvent: Bool { !rewinding && pendingUser != nil }

    /// Compare one completed hook phase with its own starting point. These are
    /// value snapshots, so a read-only phase doesn't copy the history or JSON.
    public struct WriteCheckpoint: Equatable {
        fileprivate let view: StoryTavernHookView
        fileprivate let globals: [String: String]
        fileprivate let player: StoryTurn?
    }

    public var writeCheckpoint: WriteCheckpoint {
        .init(view: write.value, globals: write.globals, player: pendingUser)
    }

    public func setRequestExtensionPrompts(_ prompts: [StoryBrowserExtensionPrompt]) {
        guard !isSealed else { return }
        requestExtensionPrompts = prompts
    }

    public func setPendingText(_ text: String) throws {
        guard !isSealed, !playerTextFrozen, let prior = pendingUser, !prior.isHearingProjection else { throw StoryTurnError.staleCount }
        guard text.contains(where: { !$0.isWhitespace }) else { throw StoryTurnError.invalidAction }
        write.pendingUser = StoryTurn(id: prior.id, sequence: prior.sequence, action: text, narration: "", envelope: prior.envelope)
    }

    @discardableResult
    public func savePendingVariables(_ json: Data, replacing previous: Data) throws -> StoryTurn {
        guard !isSealed, let turn = pendingUser, !turn.isHearingProjection, turn.messageVariablesJSON(isUser: true) == previous else {
            throw StoryTurnError.staleCount
        }
        let result = try turn.replacingMessageVariables(isUser: true, bytes: json)
        write.pendingUser = result
        return result
    }

    /// Only a new projected player line participates in this implicit save.
    /// An existing player's extra belongs to all its swipes and still requires
    /// the explicit transcript editor. Never modify the input row on disk here.
    public func savePendingExtra(_ json: Data, replacing previous: Data, turnID: UUID) throws {
        guard !isSealed, sendsUserEvent, let turn = pendingUser, turn.id == turnID,
              !turn.isHearingProjection, turn.messageKind == .user else { throw StoryTurnError.staleCount }
        let fields = try StoryChatJSONL.object(turn.envelope?.originalUser)
        let visible = StoryTavernHostData.sanitized(fields["extra"] as? [String: Any] ?? [:])
        guard try StoryChatJSONL.bytes(visible) == StoryChatJSONL.bytes(StoryChatJSONL.object(previous)) else {
            throw StoryTurnError.staleCount
        }
        let edits = try StoryPluginReplyFields(turn: turn, user: true, submitting: StoryChatJSONL.object(json))
        let envelope = try edits.applying(to: turn)
        write.pendingUser = StoryTurn(id: turn.id, sequence: turn.sequence, action: turn.action,
                                      narration: turn.narration, envelope: envelope)
    }

    public func setWorldInfoHandler(_ handler: @escaping @MainActor @Sendable (String) async throws -> Void) {
        guard !isSealed else { return }
        worldInfoHandler = handler
    }

    public var quickReplyChangedInput: Bool {
        write.generationReplies.contains { $0.skipped == nil && $0.plan.draft != nil }
    }

    /// A world-info listener can start async work. Do not overwrite a browser
    /// save that reached the main actor during the local command evaluation.
    func adoptQuickReplyChanges(_ next: StoryTavernHookWrite, replacing before: StoryTavernHookWrite) throws {
        guard !isSealed, !cancelled, next.requestID == write.requestID, before.requestID == write.requestID,
              write.value == before.value, write.globals == before.globals, write.pendingUser == before.pendingUser,
              write.generationReplies.count == before.generationReplies.count else { throw StoryTurnError.staleCount }
        write.value.variables = next.value.variables
        write.globals = next.globals
        write.generationReplies = next.generationReplies
    }

    public func lockPlayerText() {
        playerTextFrozen = true
    }

    func freezePlayerInput() throws -> StoryTavernHookWrite {
        // One request owns one activation draw. A second attempt must start
        // from a new workspace, even while this draw awaits a browser listener.
        let current = try snapshot()
        guard !preparationStarted else { throw StoryTurnError.staleCount }
        preparationStarted = true
        lockPlayerText()
        return current
    }

    func notifyWorldInfo(_ json: String?) async throws -> StoryTavernHookWrite {
        let callback = worldInfoHandler
        worldInfoHandler = nil
        guard !isSealed else {
            requestTrace?.fail(.worldInfo, .workspaceChanged)
            throw StoryGenerationError.browserUnavailable
        }
        if let json, let callback {
            try Task.checkCancellation()
            try await callback(json)
            try Task.checkCancellation()
        }
        return try snapshot()
    }

    public var variables: [String: String] {
        get { write.value.variables }
        set { if !isSealed { write.value.variables = newValue } }
    }
    public var entries: [StoryWorldBookRecord] { write.value.entries }
    public var rules: [StoryRegexRecord] { write.value.rules }
    public var metadata: StoryTavernChatMetadata { write.value.metadata }
    @discardableResult
    public func saveMetadata(_ json: Data, replacing expected: StoryTavernChatMetadata) throws -> StoryTavernChatMetadata {
        guard !isSealed, metadata == expected else { throw StoryTurnError.staleCount }
        let next = try expected.replacing(with: json)
        write.value.metadata = next
        return next
    }

    public var scriptData: Data? { write.value.scriptData }
    public var scriptState: [String: [String: Any]] {
        (try? StoryTavernScriptState.decodedState(scriptData)) ?? [:]
    }

    public func saveScriptData(_ values: [String: Any], key: String) throws {
        guard !isSealed, !key.isEmpty else { throw StoryTurnError.staleCount }
        var result = try StoryTavernScriptState.decodedState(scriptData)
        result[key] = StoryTavernHostData.sanitized(values)
        write.value.scriptData = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
    }

    public func saveEntries(_ changes: [StoryWorldBookRecord], originals: [StoryWorldBookRecord]) throws {
        guard !isSealed, Set(changes.map(\.id)).count == changes.count,
              Set(originals.map(\.id)).count == originals.count else { throw StoryTurnError.staleCount }
        let key = sessionID.uuidString
        let indices = Dictionary(uniqueKeysWithValues: entries.enumerated().map { ($0.element.id, $0.offset) })
        let before = Dictionary(uniqueKeysWithValues: originals.map { ($0.id, $0) })
        for row in originals {
            guard row.sessionID == key, let index = indices[row.id], entries[index] == row else {
                throw StoryTurnError.staleCount
            }
        }
        var result = entries
        for var row in changes {
            guard row.sessionID == key, row.applies(to: write.session) else { throw StoryTurnError.staleCount }
            row.analysisHistory = nil
            if let index = indices[row.id] {
                guard before[row.id]?.worldBookOwner == row.worldBookOwner else { throw StoryTurnError.staleCount }
                result[index] = row
            } else {
                guard UUID(uuidString: row.id) != nil else { throw StoryTurnError.staleCount }
                result.append(row)
            }
        }
        // Stable sort preserves the original insertion order on ties.
        write.value.entries = result.sorted { $0.priority < $1.priority }
    }

    func prompt(id: String, scope: String?) -> StoryHostPromptInjection? {
        write.value.prompts.first { $0.id == id && $0.scope == scope }
    }

    public func upsertPrompts(_ items: [StoryHostPromptInjection]) {
        guard !isSealed else { return }
        for item in items {
            if let index = write.value.prompts.firstIndex(where: { $0.scope == item.scope && $0.id == item.id }) {
                write.value.prompts[index] = item
            } else { write.value.prompts.append(item) }
        }
    }

    public func removePrompts(ids: [String], scope: String?) {
        guard !isSealed else { return }
        let remove = Set(ids)
        write.value.prompts.removeAll { $0.scope == scope && (remove.isEmpty || remove.contains($0.id)) }
    }

    public func cancel() {
        guard !isSealed else { return }
        cancelled = true
        worldInfoHandler = nil
        isSealed = true
    }

    func snapshot(sealing: Bool = false) throws -> StoryTavernHookWrite {
        if cancelled {
            // A retired page can invalidate an otherwise live preview.
            // User cancellation still propagates as cancellation.
            if !Task.isCancelled, let requestTrace {
                requestTrace.fail(sealing ? .commit : .handoff, .workspaceChanged)
                throw StoryGenerationError.browserUnavailable
            }
            throw CancellationError()
        }
        guard !isSealed else { throw StoryTurnError.staleCount }
        if sealing { isSealed = true }
        return write
    }

    func didCommit(turnID: UUID) {
        committedMetadata = .init(sessionID: sessionID, tipID: turnID, json: write.value.metadata.json)
        committed = true
        let live = StoryGlobalVariablesStore.load()
        needsGlobalRefresh = write.globals != StoryGlobalVariablesStore.visible(live, sessionID: sessionID, rewinding: rewinding)
    }
}
