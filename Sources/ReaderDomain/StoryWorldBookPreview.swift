import Foundation

/// The inspector must resolve names, keywords and recursive origins against the
/// same definition set that produced the evidence, including on a reroll.
public struct StoryWorldBookTrial: Sendable {
    public let entries: [StoryWorldBookRecord]
    public let evidence: [StoryWorldBook.MatchEvidence]
    public let usesTurnPrefix: Bool
    public let reusesInput: Bool
    public let resolvedTokenBudget: Int?
    public let speakerName: String?
    public let presetName: String?
    public let scannedInput: String
    public let quickReplyEffects: [StoryGenerationQuickReply]
}

extension LibraryService {
    /// Read-only rehearsal: no model, web scripts or activation writes.
    public func previewStoryWorldBook(sessionID: UUID?, action: String, generationType: StoryGenerationType,
                                      tokenBudget: Int?) async throws -> [StoryWorldBook.MatchEvidence] {
        try await storyWorldBookTrial(sessionID: sessionID, action: action, generationType: generationType,
                                      tokenBudget: tokenBudget).evidence
    }

    public func storyWorldBookTrial(sessionID: UUID?, action: String, generationType: StoryGenerationType,
                                    tokenBudget: Int?, useModelDefaults: Bool = false,
                                    quickReplies: [StoryQuickAction] = []) async throws -> StoryWorldBookTrial {
        let history: [StoryTurn]
        let records: [StoryWorldBookRecord]
        let usesTurnPrefix: Bool
        var input = action.trimmingCharacters(in: .whitespacesAndNewlines)
        var reusesInput = false
        var budget = tokenBudget.map { max(0, $0) }
        var presetName: String?
        var speaker: String?
        var staged: StoryTavernHookWrite?
        var context: StoryWorldBook.ScanContext, book: StoryWorldBook
        if let sessionID {
            guard let session = try await store.storySessions().first(where: { $0.id == sessionID }) else {
                throw StoryTurnError.unavailableSession
            }
            let transcript = try await store.storyTurns(sessionID: sessionID)
            usesTurnPrefix = (generationType == .regenerate || generationType == .swipe)
                && transcript.last?.canContinueReply == true
            if generationType == .continue { input = "" }
            if usesTurnPrefix, input.isEmpty, let previous = transcript.last?.userText {
                input = previous
                reusesInput = true
            }
            let selected = session.selectingSpeaker(for: input, turns: transcript, generationType: generationType)
            if selected.speakerSelectionIssue != nil { throw StoryLaunchError.invalidRole }
            if generationType == .continue, let tip = transcript.last, !selected.hearsReplyDirectly(tip) {
                throw StoryGenerationError.unheardReply
            }
            let rawInput = input
            if usesTurnPrefix, let previous = transcript.last, previous.userText?.utf8.elementsEqual(input.utf8) == true {
                input = selected.heardTurn(previous).userText ?? ""
                reusesInput = true
            }
            let prefix = usesTurnPrefix ? Array(transcript.dropLast()) : transcript
            history = selected.heardTurns(prefix)
            var configuration = StoryTavernConfiguration()
            configuration.generationType = generationType
            configuration.setHearing(in: history)
            speaker = generationType == .impersonate ? selected.playerName : selected.characterName
            let activePreset: StoryPresetVersion?
            if let id = StoryPresetSelection.active(sessionPresetID: session.presetID) {
                let preset = try await store.storyPreset(id: id)
                presetName = preset.summary.name
                activePreset = preset
            } else { activePreset = nil }
            if budget == nil {
                var runtime = StoryModelRuntimeSettings()
                if useModelDefaults {
                    if let profile = selected.speakerProfileID {
                        runtime = (try? StoryModelVault.loadConfiguration(forProfileID: profile))?.runtime ?? runtime
                    } else {
                        runtime = (try? StoryModelVault.load())?.runtime ?? runtime
                    }
                }
                budget = try StoryRequestParameters(runtime: runtime, preset: activePreset).promptBudget
            }
            let activeActions = quickReplies.isEmpty ? [] : StoryQuickReplySetStore.load(for: selected).resolving(quickReplies)
            if generationType != .quiet && generationType != .impersonate,
               activeActions.contains(where: \.participatesInGeneration) {
                let frame = try await store.storyTavernHookWorkspace(for: selected, requestID: UUID(), turns: prefix,
                    rewindingLast: usesTurnPrefix ? transcript.last?.id : nil, action: rawInput, preset: activePreset,
                    quickReplies: activeActions, browserEvents: false)
                staged = try await frame.snapshot(sealing: true)
                input = staged?.pendingUser?.action ?? ""
                configuration.hookWrite = staged
            }
            let request = try await store.storyTavernConfiguration(for: sessionID, request: configuration,
                                                                    through: history.count, expectedCount: transcript.count)
            book = request.worldBook
            records = request.storedWorldBookEntries
            book.entries += records.map(\.entry)
            if staged == nil && !reusesInput {
                input = StoryPendingPlayer.sourced(input, session: selected, pipeline: request.regex,
                    variables: request.branchVariables[sessionID] ?? [:],
                    globals: request.activeGlobals,
                    preset: activePreset)
            }
            let presetEntries = activePreset?.entries.filter {
                $0.injectionTriggers.isEmpty || $0.injectionTriggers.contains(generationType.rawValue)
            } ?? []
            context = .init(session: selected, generationType: generationType, presetEntries: presetEntries)
        } else {
            history = []
            usesTurnPrefix = false
            records = try await store.storyWorldBookEntries(sessionID: nil)
            book = StoryWorldBook(entries: records.map(\.entry))
            context = .init()
            context.generationType = generationType
        }
        try Task.checkCancellation()
        let references = book.references(turns: history, action: input, context: context, tokenBudget: budget,
                                         captureOrigins: true)
        if var plan = staged {
            let ids = StoryFrozenWorldInfo(book: book, hits: references).automationIDs
            if !ids.isEmpty {
                let chat = history + [plan.pendingUser].compactMap { $0 }
                _ = try plan.runQuickReplies(activations: ids, turns: chat, input: input, canReplaceInput: false)
                staged = plan
            }
        }
        return .init(entries: records, evidence: references.evidence, usesTurnPrefix: usesTurnPrefix, reusesInput: reusesInput,
                     resolvedTokenBudget: budget, speakerName: speaker, presetName: presetName,
                     scannedInput: input, quickReplyEffects: staged?.generationReplies ?? [])
    }
}

public extension StoryWorldBook {
    /// A comma inside a regex (for example a repeat range) is part of that key. Existing
    /// literal keys with commas can be retained by saving their original array unchanged.
    static func splitKeywords(_ raw: String) -> [String] {
        var keys = [String](), current = "", regex = false, escaped = false, inClass = false
        func finish() {
            let token = current.trimmingCharacters(in: .whitespacesAndNewlines)
            if !token.isEmpty { keys.append(token) }
            current = ""
            regex = false
            escaped = false
            inClass = false
        }
        for character in raw {
            if character.isNewline { finish(); continue }
            if regex {
                if !escaped {
                    if character == "/" && !inClass { regex = false }
                    else if character == "[" { inClass = true }
                    else if character == "]" { inClass = false }
                }
                escaped = character == "\\" && !escaped
                current.append(character)
            } else if [",", "，", "、"].contains(character) {
                finish()
            } else {
                if character == "/" && current.trimmingCharacters(in: .whitespaces).isEmpty { regex = true }
                current.append(character)
            }
        }
        finish()
        return keys
    }
}
