import Foundation

/// Keep the domain's legacy UserDefaults projection on the same serialized path
/// as the SQLite transaction. Only this immutable reference crosses the actor:
/// UserDefaults is thread safe, and both projection stores serialize their own writes.
struct StoryAnalysisPublication: Sendable {
    struct Destination: @unchecked Sendable {
        let defaults: UserDefaults
    }
    let destination: Destination
    private let proposed: StoryContinuityLedgerDelta?
    private let changes: [StoryCharacterVisualStore.PreparedUpdate]
    private let baseline: StoryStageBaseline?
    let alteredCanon: [String]
    let canonHorizonSignal: String?
    let offstageUpdates: [StoryOffstageThread]
    let allowCanonSandbox: Bool

    init(destination: Destination, delta: StoryContinuityLedgerDelta?,
         visuals: [StoryCharacterVisualStore.PreparedUpdate], baseline: StoryStageBaseline? = nil,
         alteredCanon: [String] = [], canonHorizonSignal: String? = nil,
         offstageUpdates: [StoryOffstageThread] = [], allowCanonSandbox: Bool = false) {
        self.destination = destination
        self.proposed = delta
        self.changes = visuals
        self.baseline = baseline
        self.alteredCanon = alteredCanon
        self.canonHorizonSignal = canonHorizonSignal
        self.offstageUpdates = offstageUpdates
        self.allowCanonSandbox = allowCanonSandbox
    }

    // The SQLite writer is serialized with world publication. Check the
    // baseline here too, after a possible wait for that writer. The hidden
    // suffix uses these same accessors before copying accepted changes.
    var delta: StoryContinuityLedgerDelta? {
        guard let baseline, let proposed else { return proposed }
        return baseline.remaining(proposed, defaults:destination.defaults)
    }
    var visuals: [StoryCharacterVisualStore.PreparedUpdate] {
        guard let baseline, !changes.isEmpty else { return changes }
        return baseline.remaining(changes, defaults:destination.defaults)
    }

    func publish(sessionID: UUID, sequence: Int) {
        if let delta {
            StoryContinuityLedgerStore.merge(sessionID: sessionID, delta: delta, effectiveTurnIndex: sequence,
                                              defaults: destination.defaults)
        }
        let updates = visuals
        if !updates.isEmpty {
            StoryCharacterVisualStore.mergePrepared(sessionID: sessionID, updates: updates, effectiveTurnIndex: sequence,
                                                    defaults: destination.defaults)
        }
        if allowCanonSandbox && (!alteredCanon.isEmpty || canonHorizonSignal != nil || !offstageUpdates.isEmpty) {
            StoryDivergenceStore.update(sessionID: sessionID, defaults: destination.defaults) { profile in
                var changed = false
                if !alteredCanon.isEmpty {
                    changed = profile.recordAlteredCauses(alteredCanon) || changed
                }
                if !offstageUpdates.isEmpty {
                    changed = profile.mergeOffstageUpdates(offstageUpdates) || changed
                }
                if let signal = canonHorizonSignal {
                    var next = profile.effectiveHorizon
                    let trimmedSignal = signal.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    if !alteredCanon.isEmpty {
                        next.turnsWithoutCanonTouch = 0
                    }
                    // Turn commit already advanced/counted this turn once; only apply an explicit
                    // "advance" signal if this turn has not already advanced the horizon.
                    if trimmedSignal == "advance", !next.paused, next.pace != .silent, next.lastAdvancedTurn < sequence {
                        next.segmentIndex += 1
                        next.lastAdvancedTurn = sequence
                        next.turnsWithoutCanonTouch = 0
                    }
                    if profile.horizon != next {
                        profile.horizon = next
                        changed = true
                    }
                }
                return changed
            }
        }
    }
}

/// The model may suggest facts, never their branch or owning turn. An omitted id means insert;
/// an update must refer to a record actually offered in this analysis request.
struct StoryBranchAnalysis: Decodable, Sendable {
    struct Entry: Decodable, Sendable {
        let id: String?, content: String, keywords: [String]?
    }
    struct ContinuityItem: Decodable, Sendable {
        let kind: String?, subject: String, detail: String
    }
    struct VisualUpdateItem: Decodable, Sendable {
        let name: String
        let aliases: [String]?
        let isProtagonist: Bool?
        let appearance: String?
        let fields: [String: String]
        let known: Bool
        let outfit: String?
        let weapon: String?
        let changeReason: String?
        let roleTag: String?, notes: String?, favorabilityTier: StoryFavorabilityTier?
        let favorabilityImpression: String?, favorabilityReason: String?

        private enum CodingKeys: String, CodingKey {
            case name, aliases, isProtagonist, appearance, outfit, weapon, changeReason, roleTag, notes, favorabilityTier, favorabilityImpression, favorabilityReason
            case gender, age, apparentAge, species, face, hairColor, eyeColor, marks, hairstyle, fields, isKnown, playerKnows
        }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func text(_ key: CodingKeys) -> String? { try? c.decode(String.self, forKey: key) }
            name = try c.decode(String.self, forKey: .name)
            aliases = try? c.decode([String].self, forKey: .aliases)
            isProtagonist = try? c.decode(Bool.self, forKey: .isProtagonist)
            appearance = text(.appearance)
            known = (try? c.decode(Bool.self, forKey: .isKnown)) != false && (try? c.decode(Bool.self, forKey: .playerKnows)) != false
            var details = (try? c.decode([String: String].self, forKey: .fields)) ?? [:]
            for key in [CodingKeys.gender, .age, .apparentAge, .species, .face, .hairColor, .eyeColor, .marks, .hairstyle] {
                if let value = text(key) { details[key.rawValue] = value }
                else if let number = try? c.decode(Int.self, forKey: key) { details[key.rawValue] = String(number) }
            }
            fields = details
            outfit = text(.outfit)
            weapon = text(.weapon)
            changeReason = text(.changeReason)
            roleTag = text(.roleTag)
            notes = text(.notes)
            let tier = text(.favorabilityTier)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            favorabilityTier = StoryFavorabilityTier.allCases.first { $0.rawValue == tier || $0.displayTitle == tier }
            favorabilityImpression = text(.favorabilityImpression)
            favorabilityReason = text(.favorabilityReason)
        }
    }
    struct AnchorItem: Decodable, Sendable {
        let currentTime: String?, currentLocation: String?, presentCharacters: [String]?, keyItems: [String]?
        private enum CodingKeys: String, CodingKey { case currentTime, currentLocation, presentCharacters, keyItems }
        init(from decoder: Decoder) throws {
            let c = try? decoder.container(keyedBy: CodingKeys.self)
            currentTime = try? c?.decode(String.self, forKey: .currentTime)
            currentLocation = try? c?.decode(String.self, forKey: .currentLocation)
            presentCharacters = try? c?.decode([String].self, forKey: .presentCharacters)
            keyItems = try? c?.decode([String].self, forKey: .keyItems)
        }
    }
    struct OffstageThreadItem: Decodable, Sendable {
        let actorName: String
        let goal: String
        let progress: String?
        let revealThrough: String?
        let resolved: Bool?
    }
    let summary: String?
    let entries: [Entry]?
    let continuityFacts: [ContinuityItem]?
    let visualUpdates: [VisualUpdateItem]?
    let stateAnchor: AnchorItem?
    let alteredCanon: [String]?
    let canonHorizonSignal: String?
    let offstageUpdates: [OffstageThreadItem]?

    static func run(turn: StoryTurn, interval: Int, sessionID: UUID, store: LibraryStore,
                    customPromptTemplate: String?, configuration: StoryModelConfiguration,
                    defaults: UserDefaults = .standard,
                    automatic: Bool = false, owner expectedOwner: StorySession? = nil,
                    completion: @escaping StoryCompletion) async throws -> StorySummaryDraft? {
        try await StoryRequestMeasure.run(sessionID: sessionID, role: .stageSummary) {
            let prepared = try await prepare(turn:turn, interval:interval, sessionID:sessionID, store:store,
                                             customPromptTemplate:customPromptTemplate, defaults:defaults, owner:expectedOwner)
            let body = try prepared.body(configuration:configuration)
            let check: @Sendable () async throws -> Void = { try await prepared.validate(store:store) }
            return try await StoryTaskScheduler.shared.runPersisting(.memory, sessionID:sessionID, turn:turn.sequence,
                automatic:automatic, admissionCheck:check, operation:{
                    try await check()
                    return try await completion(configuration,body)
                }, save:{ raw in
                    let draft = try await prepared.apply(raw, store: store,
                        settlement: automatic ? nil : .manual(interval: interval, template: customPromptTemplate))
                    return (draft, nil)
                })
        }
    }
}

extension LibraryService {
    /// Explicitly run a stage summary and continuity fact extraction for the latest committed turn.
    /// Prefers the dedicated summary model profile when configured, falling back to the active chat model.
    public func runStoryStageSummary(
        sessionID: UUID,
        configuration: StoryModelConfiguration? = nil,
        interval: Int = 8,
        customPromptTemplate: String? = nil
    ) async throws -> StorySummaryDraft? {
        let turns = try await store.storyTurns(sessionID: sessionID)
        guard let latest = turns.last(where: { !$0.isSystem }) else { return nil }
        let resolvedConfig: StoryModelConfiguration
        if StoryFeatureModelRouting.profileID(for: .stageSummary) != nil {
            guard let selected = StoryModelVault.resolveFeatureConfiguration(for: .stageSummary) else { throw StoryModelVaultError.configurationChanged }; resolvedConfig = selected
        } else if let configuration {
            resolvedConfig = configuration
        } else if let summaryModel = try? StoryModelVault.loadSummaryConfiguration() {
            resolvedConfig = summaryModel
        } else if let chatModel = try StoryModelVault.load() {
            resolvedConfig = chatModel
        } else {
            throw StoryModelVaultError.configurationChanged
        }
        let result = try await StoryBranchAnalysis.run(
            turn: latest,
            interval: max(1, interval),
            sessionID: sessionID,
            store: store,
            customPromptTemplate: customPromptTemplate,
            configuration: resolvedConfig
        ) { config, bytes in
            try await StoryModelTransport.complete(configuration: config, body: bytes) { _ in }
        }
        await StoryAuxiliaryModelNoticeCenter.shared.clear(sessionID: sessionID, kind: .stageSummary)
        return result
    }
}
