import Combine
import Foundation
import ReaderDomain
import SwiftUI

/// No file decoding, Keychain reads or bulk archive updates on the UI actor.
enum StoryPortraitWork {
    typealias Sheet = StoryCharacterVisualSheet
    typealias Store = StoryCharacterVisualStore

    static func turn(_ sessionID: UUID, sheet: Sheet? = nil) async throws -> Int {
        if let store = await StoryCharacterAutoPortraitCoordinator.shared.store(for: sessionID) {
            let position = try await store.currentStorySequence(sessionID: sessionID)
            guard position >= (sheet?.effectiveTurnIndex ?? 0) else { throw StoryPortraitIssue.stale }
            return position
        }
        // A newly launched cast can be submitted before the theater has appeared.
        let anchor = StoryContinuityLedgerStore.loadStateAnchor(sessionID: sessionID).effectiveTurnIndex
        return max(anchor, sheet?.effectiveTurnIndex ?? 0)
    }

    static func saved(_ sessionID: UUID, id: UUID) async -> Sheet? {
        Store.load(sessionID: sessionID).first { $0.id == id && $0.dossier.isKnown }
    }

    static func studioSource(_ sessionID: UUID, id: UUID) async -> (person: Sheet?, hidden: Bool) {
        guard let sheet = Store.load(sessionID: sessionID).first(where: { $0.id == id }) else { return (nil, false) }
        return sheet.dossier.isKnown ? (sheet, false) : (nil, true)
    }

    static func visuals(_ sessionID: UUID, name: String, profile: StoryCharacterProfile?) async -> (StoryWorldVisualProfile, [Sheet]) {
        let saved = Store.load(sessionID: sessionID)
        return (StoryWorldVisualStore.load(sessionID: sessionID),
                visibleVisuals(saved, sessionID: sessionID, name: name, profile: profile))
    }

    static func visibleVisuals(_ saved: [Sheet], sessionID: UUID, name: String, profile: StoryCharacterProfile?) -> [Sheet] {
        let persona = profile?.cast?.activePersona
        let owner = persona.flatMap { $0.usesCharacterProfile ? nil : $0.id }
            ?? StoryPeople.primaryOwnerID(sessionID: sessionID, name: name, profile: profile, sheets: saved)
        return StoryPeople.visible(saved).filter { !$0.isProtagonist || $0.id == owner }
    }

    static func saveEdit(_ edited: Sheet, replacing old: Sheet?, sessionID: UUID,
                         projection: Sheet? = nil, sourceSession: StorySession? = nil) async throws -> Sheet {
        let currentTurn = try await turn(sessionID, sheet: old)
        var replacement = edited
        replacement.dossier.recordEdit(from: projection?.dossier ?? old?.dossier ?? .init(), turn: currentTurn, reason: "编辑形象档案")
        var referenced: [Sheet] = []
        if let sourceSession, sourceSession.id == sessionID, !edited.dossier.relations.isEmpty {
            let originals = Store.load(sessionID: sessionID)
            let existing = Set(originals.map(\.id))
            referenced = StoryPeople.project(session: sourceSession, sheets: originals).filter {
                !existing.contains($0.id) && edited.dossier.relations[$0.id] != nil
            }
        }
        return try Store.editPerson(sessionID: sessionID, expected: old, replacement: replacement, turn: currentTurn,
                                    referenced: referenced, initialProjection: projection)
    }

    static func firstNotice(_ sessionID: UUID) async -> Sheet? {
        let pending = Store.load(sessionID: sessionID).filter { $0.portraitNeedsConsent }
        guard !pending.isEmpty, let store = await StoryCharacterAutoPortraitCoordinator.shared.store(for: sessionID)
            else { return nil }
        for person in pending {
            do {
                try await store.checkPortraitOwner(sessionID: sessionID, person: person, requiresEnhancements: true)
                return person
            } catch is CancellationError { return nil }
            catch { continue }
        }
        return nil
    }

    static func update(_ action: StoryPortraitAction, sheet: Sheet, sessionID: UUID) async throws -> Sheet {
        let currentTurn = try await turn(sessionID, sheet: sheet)
        switch action {
        case .offered, .approve, .decline:
            if let store = await StoryCharacterAutoPortraitCoordinator.shared.store(for: sessionID) {
                try await store.checkPortraitOwner(sessionID: sessionID, person: sheet, requiresEnhancements: true)
            }
        default: break
        }
        try Task.checkCancellation()
        return try Store.applyPortrait(action, to: sheet, sessionID: sessionID, turn: currentTurn)
    }

    static func status(_ sheet: Sheet) async -> (missingFile: Bool, configured: Bool) {
        let missing = sheet.portraitDisplayPath != nil && sheet.portraitReferencePath == nil
        return (missing, (try? StoryImageModelVault.load()) != nil)
    }

    static func availableRetry(for person: Sheet, profile: StoryCharacterProfile?) async -> StoryPortraitRetry? {
        guard let retry = person.portraitRetry, person.isActivePortraitOwner(profile: profile),
              person.canManuallyDrawPortrait(profile: profile), (try? StoryImageModelVault.load()) != nil else { return nil }
        if person.portrait.failedMethod?.usesReference == true,
           !StoryInlineImageGuidance.sendReferenceImages() || person.portraitReferencePath == nil { return nil }
        return retry
    }

    static func prepare(sessionID: UUID, name: String, profile: StoryCharacterProfile?, changedIDs: Set<UUID>,
                        initialCast: Bool, opening: StorySession?, restoringConfiguration: Bool) async throws -> [Sheet] {
        guard StoryImageRuntimeSettings.autoPortraitAllowed(sessionID: sessionID),
              opening?.isPureTavern != true, profile?.pureTavernPreference != true else { return [] }
        var targets = changedIDs
        if initialCast && opening == nil {
            let persona = profile?.cast?.activePersona
            targets.insert(persona.flatMap { $0.usesCharacterProfile ? nil : $0.id } ?? sessionID)
        }
        if !targets.isEmpty || opening != nil {
            let position = try await turn(sessionID)
            targets = try Store.prepareFirstPortraits(sessionID: sessionID, changedIDs: targets, turn: position,
                                                      openingSession: opening, newProtagonistName: name, profile: profile)
        }
        guard !targets.isEmpty || restoringConfiguration, try StoryImageModelVault.load() != nil else { return [] }
        // Reopening and browsing only refresh context. A settings restoration
        // can resume actual unsent first requests, never the whole archive.
        return Store.portraitCandidates(sessionID: sessionID, profile: profile, stylePreset: portraitStyle(),
                                        targetIDs: restoringConfiguration ? nil : targets)
    }

    static func portraitStyle() -> StoryImageStylePreset? {
        let style = StoryImageStyleStore.selectedPreset()
        return style.id == "style-reference" ? nil : style
    }

    static func worldPrompt(_ sessionID: UUID, genre: StoryWorldGenre) -> String {
        let language = StoryInlineImageGuidance.promptLanguage()
        return StoryWorldVisualStore.resolvedAnchorTokens(sessionGenre: genre, profile: StoryWorldVisualStore.load(sessionID: sessionID), language: language)
    }

    static func draw(sessionID: UUID, sheet: Sheet, profile: StoryCharacterProfile?, genre: StoryWorldGenre,
                     method: StoryPortraitMethod, styling: String, automatic: Bool, asCandidate: Bool,
                     allowFallback: Bool, trace: StoryRequestTrace, onSubmission: @escaping @Sendable () async -> Void) async throws -> Sheet {
        try Task.checkCancellation()
        if automatic {
            guard sheet.hasPortraitBasics(profile: profile) else { throw StoryPortraitIssue.incomplete }
        } else {
            guard sheet.canManuallyDrawPortrait(profile: profile) else { throw StoryPortraitIssue.incomplete }
        }
        guard let configuration = try StoryImageModelVault.load() else { throw StoryPortraitIssue.unconfigured }
        var activeSheet = sheet
        if automatic,
           let latest = Store.load(sessionID: sessionID).first(where: { $0.id == sheet.id }),
           latest.replacesQueuedPortrait(sheet, sessionID: sessionID, priorProfile: profile, profile: profile),
           latest.hasPortraitBasics(profile: profile) {
            activeSheet = latest
        }
        let queuedSheet = activeSheet
        let currentTurn = try await turn(sessionID, sheet: queuedSheet)
        let store = await StoryCharacterAutoPortraitCoordinator.shared.store(for: sessionID)
        let checkOwner: @Sendable () async throws -> Void = {
            if automatic, let latest = Store.load(sessionID: sessionID).first(where: { $0.id == queuedSheet.id }),
               latest.replacesQueuedPortrait(queuedSheet, sessionID: sessionID, priorProfile: profile, profile: profile) {
                throw StoryPortraitIssue.stale
            }
            guard let store, queuedSheet.isProtagonist || automatic || queuedSheet.isFirstPortraitForNewBody else { return }
            try await store.checkPortraitOwner(sessionID: sessionID, person: queuedSheet,
                                               requiresEnhancements: automatic || queuedSheet.isFirstPortraitForNewBody,
                                               expectedProfile: automatic ? profile : nil)
        }
        try await checkOwner()
        let target = automatic ? queuedSheet : try Store.prepareManualPortrait(queuedSheet, sessionID: sessionID, turn: currentTurn)
        let result = try await StoryImageGenerator.generateCharacterPortrait(
            for: target, stylePrompt: worldPrompt(sessionID, genre: genre), configuration: configuration,
            sessionID: sessionID, effectiveTurnIndex: currentTurn, directory: StoryPortraitFiles.directory,
            profile: profile, stylePreset: portraitStyle(), automatic: automatic, method: method,
            styling: styling, asCandidate: asCandidate, allowTextFallback: allowFallback && method.usesReference,
            allowSizeFallback: allowFallback && !method.usesReference, onSubmission: onSubmission, sourceCheck: checkOwner, trace: trace
        )
        return result.updatedSheet
    }

    static func message(_ error: Error) -> String {
        if let portrait = error as? StoryPortraitIssue { return portrait.localizedDescription }
        if let problem = error as? StoryTaskProblem { return problem.localizedDescription }
        if let problem = error as? StoryCharacterVisualStore.EditFailure {
            switch problem {
            case .changed: return "人物资料已更新，请返回查看后再编辑。"
            case .invalidName: return "请填写人物姓名。"
            case .unreadable: return "无法读取人物档案，原记录已保留。"
            }
        }
        return StoryAuxiliaryModelFailure.safeMessage(for: error)
    }
}

/// A session owns one drain. Repeated notifications replace waiting data
/// in place, without moving the person or replaying an active submission.
@MainActor
final class StoryFirstPortraitQueue {
    typealias Sheet = StoryCharacterVisualSheet
    private var order: [UUID] = []
    private var waiting: [UUID: Sheet] = [:]
    private var current: UUID?
    private var worker: Task<Void, Never>?

    func contains(_ id: UUID) -> Bool { waiting[id] != nil }

    @discardableResult
    func enqueue(_ candidates: [Sheet], draw: @escaping @MainActor (Sheet) async -> Void) -> Task<Void, Never> {
        // For equal turns prefer source positions. Keep insertion order
        // when the public story gives no further ordering evidence.
        order.reverse()
        for person in candidates where person.id != current {
            if waiting.updateValue(person, forKey: person.id) == nil { order.append(person.id) }
        }
        let roster = waiting
        order.sort { lhs, rhs in
            func first(_ id: UUID) -> (Int, Int) {
                guard let person = roster[id] else { return (.max, .max) }
                let turn = person.dossier.firstSeenTurn ?? (person.isProtagonist ? 0 : person.effectiveTurnIndex)
                return (turn, person.firstSeenOffset ?? .max)
            }
            return first(lhs) < first(rhs)
        }
        order.reverse()
        if let worker { return worker }
        let task = Task { @MainActor in
            defer { self.worker = nil }
            while !Task.isCancelled, let id = self.order.popLast() {
                guard let person = self.waiting.removeValue(forKey: id) else { continue }
                self.current = id
                await draw(person)
                self.current = nil
            }
        }
        worker = task
        return task
    }

    func cancel() {
        worker?.cancel()
        waiting.removeAll()
        order.removeAll()
    }
}

@MainActor
final class StoryCharacterAutoPortraitCoordinator: ObservableObject {
    static let shared = StoryCharacterAutoPortraitCoordinator()
    typealias Sheet = StoryCharacterVisualSheet

    enum Progress { case waiting, drawing }
    private struct Key: Hashable, Sendable { let sessionID: UUID, personID: UUID }
    private struct Active {
        let name: String
        let automatic: Bool
        var progress = Progress.waiting
    }
    private struct Context: Sendable {
        let name: String
        let profile: StoryCharacterProfile?
        let genre: StoryWorldGenre
    }
    private struct Changes {
        var ids = Set<UUID>()
        var initialCast = false
        var opening: StorySession?
        var restoringConfiguration = false
    }

    @Published private(set) var lastUpdatedToken = 0
    @Published private(set) var failureMessageBySession: [UUID: String] = [:]
    @Published private var active: [Key: Active] = [:]
    @Published private(set) var retryBySession: [UUID: StoryPortraitRetry] = [:]
    private var lastFailure: [UUID: UUID] = [:]
    private var plans: [UUID: Task<Void, Never>] = [:]
    private var queues: [UUID: StoryFirstPortraitQueue] = [:]
    private var changes: [UUID: Changes] = [:]
    private var contexts: [UUID: Context] = [:]
    private struct StoreLink { weak var store: LibraryStore? }
    private var stores: [UUID: StoreLink] = [:]

    func attach(_ store: LibraryStore, sessionID: UUID) { stores[sessionID] = StoreLink(store: store) }
    func store(for id: UUID) -> LibraryStore? { stores[id]?.store }

    private var personChanges: AnyCancellable?

    private init() {
        // A saved auxiliary result can arrive while the player is already
        // back at the menu. Follow that event, not a scan on the next open.
        personChanges = NotificationCenter.default.publisher(for: StoryCharacterVisualStore.peopleDidChange)
            // Combine runs this transform synchronously on the posting worker.
            // Only the extracted IDs cross to the main queue for scheduling.
            .compactMap { @Sendable note -> (UUID, Set<UUID>)? in
                guard let id = note.object as? UUID, let ids = note.userInfo?["portraitIDs"] as? Set<UUID>,
                      !ids.isEmpty else { return nil }
                return (id, ids)
            }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] event in
                guard let self, let context = contexts[event.0], store(for: event.0) != nil else { return }
                enqueueAutoPortraits(sessionID: event.0, protagonistName: context.name, profile: context.profile,
                                     worldGenre: context.genre, changedIDs: event.1)
            }
    }

    var activeSessionID: UUID? { active.first { $0.value.automatic && $0.value.progress == .drawing }?.key.sessionID }
    var activeCharacterName: String? { active.first { $0.value.automatic && $0.value.progress == .drawing }?.value.name }

    func progress(sessionID: UUID, id: UUID) -> Progress? {
        active[Key(sessionID: sessionID, personID: id)]?.progress ?? (queues[sessionID]?.contains(id) == true ? .waiting : nil)
    }

    func profile(sessionID: UUID) -> StoryCharacterProfile? { contexts[sessionID]?.profile }
    func primaryName(sessionID: UUID) -> String? { contexts[sessionID]?.name }
    func genre(sessionID: UUID) -> StoryWorldGenre { contexts[sessionID]?.genre ?? .general }
    func updated() { lastUpdatedToken &+= 1 }

    func setPureTavern(_ pure: Bool, sessionID: UUID) {
        StoryImageRuntimeSettings.setPureTavern(pure, sessionID: sessionID)
        if pure { cancel(sessionID: sessionID, deleting: false) }
    }

    func enqueueAutoPortraits(sessionID: UUID, protagonistName: String, profile: StoryCharacterProfile?,
                              worldGenre: StoryWorldGenre = .general, changedIDs: Set<UUID> = [],
                              initialCast: Bool = false, openingSession: StorySession? = nil,
                              restoringConfiguration: Bool = false) {
        guard openingSession?.isPureTavern != true, profile?.pureTavernPreference != true else {
            setPureTavern(true, sessionID: sessionID)
            return
        }
        let existing = contexts[sessionID]
        // Keep the selected persona ID for the scan. The portrait engine only
        // projects the original profile onto the persona that owns it.
        let hero = profile ?? existing?.profile
        if let existing, existing.profile?.cast?.activePersona?.id != hero?.cast?.activePersona?.id {
            clearFailure(sessionID: sessionID)
            StoryAuxiliaryModelNoticeCenter.shared.dismissPortraitFailures(sessionID: sessionID)
        }
        let name = protagonistName.isEmpty ? (existing?.name ?? "") : protagonistName
        contexts[sessionID] = Context(name: name, profile: hero, genre: worldGenre)
        guard !changedIDs.isEmpty || initialCast || openingSession != nil || restoringConfiguration else { return }
        var input = changes[sessionID] ?? Changes()
        input.restoringConfiguration = input.restoringConfiguration || restoringConfiguration
        input.ids.formUnion(changedIDs)
        input.initialCast = input.initialCast || initialCast
        input.opening = openingSession ?? input.opening
        changes[sessionID] = input
        guard plans[sessionID] == nil else { return }
        plans[sessionID] = Task { @MainActor in
            defer { if !Task.isCancelled { plans[sessionID] = nil } }
            while !Task.isCancelled, let current = changes.removeValue(forKey: sessionID), let context = contexts[sessionID] {
                do {
                    let candidates = try await StoryPortraitWork.prepare(
                        sessionID: sessionID, name: context.name, profile: context.profile,
                        changedIDs: current.ids, initialCast: current.initialCast, opening: current.opening,
                        restoringConfiguration: current.restoringConfiguration
                    )
                    try Task.checkCancellation()
                    defer { updated() }
                    if var next = changes[sessionID] {
                        next.ids.formUnion(current.ids)
                        next.ids.formUnion(candidates.map(\.id))
                        next.initialCast = next.initialCast || current.initialCast
                        next.restoringConfiguration = next.restoringConfiguration || current.restoringConfiguration
                        changes[sessionID] = next
                        continue
                    }
                    guard !candidates.isEmpty else { continue }
                    let queue = queues[sessionID] ?? StoryFirstPortraitQueue()
                    queues[sessionID] = queue
                    queue.enqueue(candidates) { [weak self] sheet in
                        await self?.drawAutomatic(sessionID: sessionID, sheet: sheet)
                    }
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    clearFailure(sessionID: sessionID)
                    failureMessageBySession[sessionID] = StoryPortraitWork.message(error)
                }
            }
        }
    }

    func resumePending(sessionID: UUID) {
        guard let context = contexts[sessionID] else { return }
        enqueueAutoPortraits(sessionID: sessionID, protagonistName: context.name, profile: context.profile,
                             worldGenre: context.genre, restoringConfiguration: true)
    }

    private func drawAutomatic(sessionID: UUID, sheet: Sheet) async {
        let key = Key(sessionID: sessionID, personID: sheet.id)
        guard let context = contexts[sessionID], active[key] == nil else { return }
        do {
            _ = try await draw(sessionID: sessionID, sheet: sheet, profile: sheet.isProtagonist ? context.profile : nil,
                               genre: context.genre, method: .redesign, automatic: true, asCandidate: false)
        } catch StoryPortraitIssue.stale {
            // An edit notification can arrive while the old reservation still owns the slot.
            // Resume only that person's revised, never-submitted intent after releasing it.
            guard !Task.isCancelled, let latest = await StoryPortraitWork.saved(sessionID, id: sheet.id),
                  !Task.isCancelled, let now = contexts[sessionID],
                  latest.replacesQueuedPortrait(sheet, sessionID: sessionID,
                                               priorProfile: context.profile, profile: now.profile) else { return }
            enqueueAutoPortraits(sessionID: sessionID, protagonistName: now.name, profile: now.profile,
                                 worldGenre: now.genre, changedIDs: [sheet.id])
        } catch {
            // Manual cancellation, transport failures and completed submissions never auto-replay.
        }
    }

    /// Only called by the explicit one-image action. Re-entry and restored approvals
    /// never replay this action, even if the provider becomes available later.
    func drawApprovedBody(sessionID: UUID, sheet: Sheet, genre: StoryWorldGenre? = nil) async throws -> Sheet {
        guard sheet.isFirstPortraitForNewBody, sheet.portraitDecision != .approved else { throw StoryPortraitIssue.stale }
        return try await draw(sessionID: sessionID, sheet: sheet, profile: nil,
                              genre: genre ?? self.genre(sessionID: sessionID), method: .redesign, asCandidate: false,
                              approvingBody: true)
    }

    @discardableResult
    func draw(sessionID: UUID, sheet: Sheet, profile: StoryCharacterProfile?, genre: StoryWorldGenre,
              method: StoryPortraitMethod, styling: String = "", automatic: Bool = false,
              asCandidate: Bool = true, allowFallback: Bool = false,
              approvingBody: Bool = false) async throws -> Sheet {
        try Task.checkCancellation()
        let key = Key(sessionID: sessionID, personID: sheet.id)
        guard active[key] == nil else { throw StoryPortraitIssue.alreadyDrawing }
        active[key] = Active(name: sheet.name, automatic: automatic)
        let lifecycle = StoryActiveRequestLifecycle.shared.begin(reason: "story.portrait")
        let trace = StoryRequestTrace()
        trace.step(.portraitPrepare)
        let start = ProcessInfo.processInfo.systemUptime
        func duration() -> Int { Int((ProcessInfo.processInfo.systemUptime - start) * 1000) }
        defer {
            StoryActiveRequestLifecycle.shared.end(lifecycle)
            active[key] = nil
            updated()
        }
        do {
            // Reserve this person's slot before recording consent. A previous portrait in
            // flight must not consume the only approval for a replacement body.
            let subject: Sheet
            if approvingBody {
                subject = try await StoryPortraitWork.update(.approve, sheet: sheet, sessionID: sessionID)
                guard subject.portraitDecision == .approved else { throw StoryPortraitIssue.stale }
            } else { subject = sheet }
            let result = try await StoryPortraitWork.draw(
                sessionID: sessionID, sheet: subject, profile: profile, genre: genre,
                method: method, styling: styling, automatic: automatic,
                asCandidate: asCandidate, allowFallback: allowFallback, trace: trace
            ) {
                await MainActor.run { StoryCharacterAutoPortraitCoordinator.shared.active[key]?.progress = .drawing }
            }
            if lastFailure[sessionID] == sheet.id { clearFailure(sessionID: sessionID) }
            StoryAuxiliaryModelNoticeCenter.shared.dismissPortraitFailures(sessionID: sessionID, for: sheet.id)
            StoryRequestLogCenter.shared.recordSuccess(sessionID: sessionID, role: .portrait, durationMs: duration(), trace: trace)
            return result
        } catch is CancellationError {
            StoryRequestLogCenter.shared.recordCancelled(sessionID: sessionID, role: .portrait, durationMs: duration(), trace: trace)
            throw CancellationError()
        } catch {
            guard !Task.isCancelled, error as? StoryPortraitIssue != .stale,
                  let current = await StoryPortraitWork.saved(sessionID, id: sheet.id),
                  current.bodyIdentity == sheet.bodyIdentity else {
                StoryRequestLogCenter.shared.recordCancelled(sessionID: sessionID, role: .portrait, durationMs: duration(), trace: trace)
                throw error
            }
            let contextProfile = contexts[sessionID]?.profile ?? profile
            let retry = await StoryPortraitWork.availableRetry(for: current, profile: contextProfile)
            guard !Task.isCancelled, current.isActivePortraitOwner(profile: contexts[sessionID]?.profile ?? profile),
                  (!automatic && !approvingBody) || contexts[sessionID] != nil else { throw error }
            lastFailure[sessionID] = sheet.id
            retryBySession[sessionID] = retry
            failureMessageBySession[sessionID] = "「\(current.name)」定妆未完成。\(StoryPortraitWork.message(error))"
            StoryRequestLogCenter.shared.recordFailure(sessionID: sessionID, role: .portrait, error: error, durationMs: duration(), trace: trace)
            if automatic || approvingBody {
                let center = StoryAuxiliaryModelNoticeCenter.shared
                center.dismissPortraitFailures(sessionID: sessionID, for: sheet.id)
                center.report(.init(kind: .portrait, sessionID: sessionID, taskID: sheet.id.uuidString,
                                    taskName: approvingBody ? "新身体定妆照" : "角色定妆照",
                                    modelName: nil, error: error, portraitRetry: retry))
            }
            throw error
        }
    }

    func clearFailure(sessionID: UUID) {
        lastFailure[sessionID] = nil
        retryBySession[sessionID] = nil
        failureMessageBySession[sessionID] = nil
    }

    /// A tap always targets just one known person, never a rescan of every failure.
    func retryFailedPortraits(sessionID: UUID, retry: StoryPortraitRetry, unavailable: (() -> Void)? = nil) {
        Task { @MainActor in
            guard let sheet = await StoryPortraitWork.saved(sessionID, id: retry.characterID),
                  sheet.portraitRetry == retry, progress(sessionID: sessionID, id: sheet.id) == nil,
                  await StoryPortraitWork.availableRetry(for: sheet, profile: contexts[sessionID]?.profile) == retry else {
                if retryBySession[sessionID] == retry {
                    clearFailure(sessionID: sessionID)
                    failureMessageBySession[sessionID] = "上次定妆条件已改变，请在定妆室核对后操作。"
                }
                unavailable?()
                return
            }
            let context = contexts[sessionID]
            // A retry never inherits a previous fallback permission or silently changes modes.
            let method = sheet.portraitFailure == nil ? .redesign : sheet.portrait.failedMethod ?? .redesign
            let styling = sheet.portraitFailure == nil ? "" : sheet.portrait.failedStyling ?? ""
            do {
                _ = try await draw(sessionID: sessionID, sheet: sheet, profile: sheet.isProtagonist ? context?.profile : nil,
                                   genre: context?.genre ?? .general, method: method, styling: styling,
                                   asCandidate: sheet.portraitDisplayPath != nil || sheet.bodyIdentity != nil)
            } catch {
                if error is CancellationError || error as? StoryPortraitIssue == .stale ||
                    error as? StoryPortraitIssue == .alreadyDrawing { unavailable?() }
            }
        }
    }

    func cancel(sessionID: UUID, deleting: Bool = true) {
        if deleting { stores[sessionID] = nil }
        changes[sessionID] = nil
        contexts[sessionID] = nil
        plans.removeValue(forKey: sessionID)?.cancel()
        queues.removeValue(forKey: sessionID)?.cancel()
        clearFailure(sessionID: sessionID)
    }
}
