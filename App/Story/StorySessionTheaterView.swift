import Combine
import Foundation
import ReaderDomain
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@MainActor
final class StoryDirectorActivity: ObservableObject {
    static let shared = StoryDirectorActivity()
    @Published private(set) var latestSkipBySession: [UUID: String] = [:]
    func recordSkip(_ reason: String, sessionID: UUID) {
        latestSkipBySession[sessionID] = reason
    }
}

/// Native iOS 16.6 SwiftUI Story Theater for an active `StorySession`.
/// Presents book-first long-form typography with clear chapter/prose hierarchy.
/// New turns are exclusively generated via user-confirmed BYOK model requests;
/// persisted legacy offline turns remain readable with honest source attribution.
@MainActor
struct StorySessionTheaterView: View {
    struct FormattedProse: Equatable {
        let chapterHeading: String?
        let paragraphs: [String]
    }

    private struct ActionSuggestionScope: Equatable {
        let sessionID: UUID
        let turnID: UUID?
        let turnSequence: Int
    }

    private struct ForkTarget: Identifiable, Equatable {
        let id = UUID()
        let sessionID: UUID
        let afterSequence: Int
        let expectedCount: Int
    }

    static func forkBadgeLabel(for forkSequence: Int?) -> String? {
        guard let forkSequence else { return nil }
        if forkSequence == 0 { return "开篇分支" }
        if forkSequence > 0 { return "第 \(forkSequence) 幕后分支" }
        return "故事分支"
    }

    /// Strips completed and unclosed trailing control/media tags (`<small`, `[img:`,
    /// `<YJ_MEMORY_V1>`, `<YJ_RECALL_V1>`) during live streaming so raw markup never flickers
    /// at the tail before the turn finishes and renders full interactive cards.
    static func sanitizeStreamingDisplayText(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        var text = raw

        // 1. Strip completed blocks during streaming.
        let completedPatterns = [
            #"(?is)<small\b[^>]*>.*?</small>"#,
            #"(?is)<YJ_MEMORY_V1\b[^>]*>.*?</YJ_MEMORY_V1>"#,
            #"(?is)<YJ_RECALL_V1\b[^>]*>.*?</YJ_RECALL_V1>"#,
            #"(?is)\[img:[^\]]*\]"#
        ]
        for pattern in completedPatterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(text.startIndex..<text.endIndex, in: text)
                text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
            }
        }

        // 2. Strip any unclosed trailing tag block.
        let unclosedOpeners = [
            "<small",
            "[img:",
            "<yj_memory_v1",
            "<yj_recall_v1"
        ]
        let lowered = text.lowercased()
        var earliestCut: String.Index?
        for opener in unclosedOpeners {
            if let range = lowered.range(of: opener, options: .backwards) {
                let offset = lowered.distance(from: lowered.startIndex, to: range.lowerBound)
                if let idx = text.index(text.startIndex, offsetBy: offset, limitedBy: text.endIndex) {
                    if earliestCut == nil || idx < earliestCut! {
                        earliestCut = idx
                    }
                }
            }
        }
        if let cut = earliestCut {
            text = String(text[..<cut])
        }

        // 3. Strip partial tag prefixes at the very end (e.g. "<", "<sm", "<YJ_", "[im").
        let partialTargets = ["<small", "[img:", "<yj_memory_v1>", "<yj_recall_v1>"]
        let trimmedTail = text.lowercased()
        let maxPrefix = 14
        let tailCount = min(trimmedTail.count, maxPrefix)
        if tailCount > 0 {
            let tailStart = trimmedTail.index(trimmedTail.endIndex, offsetBy: -tailCount)
            let tail = String(trimmedTail[tailStart...])
            for length in stride(from: tail.count, through: 1, by: -1) {
                let suffix = String(tail.suffix(length))
                if partialTargets.contains(where: { $0.hasPrefix(suffix) }) {
                    let cutIndex = text.index(text.endIndex, offsetBy: -length)
                    text = String(text[..<cutIndex])
                    break
                }
            }
        }

        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func isToolCallingUnsupportedError(_ error: Error) -> Bool {
        if let transportError = error as? StoryModelTransportError,
           transportError == .toolCallingUnsupported {
            return true
        }
        let description = error.localizedDescription
        if let expected = StoryModelTransportError.toolCallingUnsupported.errorDescription,
           description.contains(expected) {
            return true
        }
        return description.contains("不支持工具调用")
    }

    let session: StorySession
    @ObservedObject var model: LibraryViewModel
    let appearance: LibraryAppearance
    let isRouteActive: Bool
    var isDeletingSession: Bool = false
    var externalErrorMessage: String? = nil
    var onDismissExternalError: () -> Void = {}
    let onBackToHub: () -> Void
    let onNewStory: (String) -> Void
    var onRequestDelete: (() -> Void)? = nil
    var onForkedSession: ((StorySession) -> Void)? = nil
    var onResolvedRecipeChange: ((StoryWorldTheme) -> Void)? = nil
    @State private var turns: [StoryTurn] = []
    @State private var hasLoadedTurns = false
    @StateObject private var scrollAnchorHolder = StoryScrollAnchorHolder()
    @State private var hasRestoredInitialAnchor = false
    @State private var anchorSettleTask: Task<Void, Never>?
    @State private var isPresentingCharacterDeck = false
    @State private var floatingDeckCharacterCount = 1
    @State private var isLoadingTurns = false
    @State private var loadErrorMessage: String?
    @State private var submitBannerMessage: String?
    @State private var submitBannerRetryTitle: String?
    @State private var submitBannerRetryAction: (() -> Void)?
    @State private var lastShownAuxiliaryFailureID: UUID?
    @State private var queuedFailureCount: Int = 0
    @State private var isPresentingRequestLog = false
    @AppStorage(StoryFateDiceSettings.enabledKey) private var fateDiceEnabled = false
    @AppStorage(StoryFateDiceSettings.showRollBadgeKey) private var fateDiceShowBadge = true
    private struct DicePresentation {
        let sessionID: UUID
        let requestID: UUID
        let result: StoryFateDiceRollResult
    }
    @Environment(\.scenePhase) private var scenePhase
    @State private var dicePresentation: DicePresentation?
    @State private var justCommittedID: UUID?
    @State private var sealTask: Task<Void, Never>?
    @State private var fateDiceBadgesByTurnID: [UUID: String] = [:]
    @State private var auxiliaryTaskRetryTask: Task<Void, Never>?
    @State private var renderPrewarmTask: Task<Void, Never>?
    @State private var recoveredPartialProse: String? = nil
    @State private var toolCallingUnsupportedAlertMessage: String?
    @StateObject private var actionDraftHolder = StoryActionDraftHolder()
    @StateObject private var settingsPresentationHolder = StorySettingsPresentationHolder()
    @ObservedObject private var hostLiveState = StoryHostLiveBridgeState.shared
    @ObservedObject private var hostPopupCenter = StoryHostPopupCenter.shared
    @State private var settingsBadgeTask: Task<Void, Never>?
    @State private var deferredSheetTask: Task<Void, Never>?
    @State private var isOpeningExpanded = true
    @State private var isImmersiveReading = false
    @State private var isImmersiveChromeVisible = false
    @State private var isChromeVisible = true
    @State private var isBranchVariablesExpanded = true
    @State private var isPresentingPresetPicker = false
    @State private var activePresetName: String?
    @State private var isPresentingModelConfig = false
    @State private var isPresentingStyleSheet = false
    @State private var sessionTheme: StoryWorldTheme?
    @State private var themeSessionID: UUID?
    private var currentTheme: StoryWorldTheme {
        if themeSessionID == session.id, let sessionTheme { return sessionTheme }
        return StoryWorldTheme.resolve(session: effectiveSession)
    }
    private var activeRecipe: StoryVisualRecipe { currentTheme.recipe }
    @State private var modelConfig: StoryModelConfiguration?
    @State private var pendingDraft: StoryGenerationDraft?
    private struct GenerationIntent {
        let requestID = UUID()
        let sessionID: UUID
        let presetID: String?
        let action: String
        let type: StoryGenerationType
        let replacingTurnID: UUID?
        let speakerOnly: Bool
        let rewrite: Bool
        let speakerOverride: UUID?
        let roundStep: StoryGroupRound.Step?
        let pluginTurn: StoryPluginTurnRequest?
    }
    @State private var stagedGroup: StoryGroupRound?
    @State private var groupRound: StoryGroupRound?
    @State private var groupModel: StoryModelConfiguration?
    @State private var groupDraftRemainder = ""
    @State private var pendingIntent: GenerationIntent?
    @State private var failedIntents: [UUID: GenerationIntent] = [:]
    @State private var isCheckingCommit = false
    @State private var isShowingProgressDetails = false
    @State private var awayFromBottom = false
    @State private var composerScrollRequest = false
    @State private var scrollViewportHeight: CGFloat = 0
    @State private var pendingDraftPreparedConfig: StoryModelConfiguration?
    @State private var isPreparingDraft = false
    @State private var pendingRetrieval: String?
    @State private var isGeneratingRemote = false
    @StateObject private var streamingHolder = StoryStreamingStoreHolder()
    @StateObject private var turnRenderCacheHolder = StoryTurnRenderCacheHolder()
    @State private var atmospherePulse = 0
    @State private var pendingMemoryTurns: [StoryTurn] = []
    @State private var isLoadingPendingMemory = false
    @State private var isPresentingMemorySheet = false
    @State private var highlightedMemoryTurnID: UUID?
    @State private var pendingMemoryDraft: StoryMemoryRepairDraft?
    @State private var preparingMemoryTurnID: UUID?
    @State private var isRepairingMemory = false
    @State private var repairingMemorySequence: Int?
    @State private var memoryStatusMessage: String?
    @State private var latestStageSummaryText: String?
    @State private var isRunningStageSummary = false
    @State private var isBatchRepairingMemory = false
    @State private var batchMemoryProgressText: String?
    @State private var activeStageSummaryID: UUID?
    @State private var activeBatchMemoryID: UUID?
    @State private var stageSummaryTask: Task<Void, Never>?
    @State private var batchMemoryTask: Task<Void, Never>?
    @State private var currentSuggestions: [String] = []
    @State private var currentSuggestionTips: String?
    @State private var currentSuggestionScope: ActionSuggestionScope?
    @State private var blockedSuggestionChoice: String?
    @State private var blockedSuggestionScope: ActionSuggestionScope?
    @State private var pendingForkTarget: ForkTarget?
    @State private var isForkingSession = false
    @State private var isViewActive = false
    @State private var loadGeneration = UUID()
    @State private var memoryPendingGeneration = UUID()
    @State private var activePrepareID: UUID?
    @State private var activeGenerateID: UUID?
    @State private var activeMemoryPrepareID: UUID?
    @State private var activeMemoryRepairID: UUID?
    @State private var activeForkID: UUID?
    @State private var loadTask: Task<Void, Never>?
    @State private var memoryPendingTask: Task<Void, Never>?
    @State private var prepareTask: Task<Void, Never>?
    @State private var generateTask: Task<Void, Never>?
    @State private var memoryPrepareTask: Task<Void, Never>?
    @State private var memoryRepairTask: Task<Void, Never>?
    @State private var forkTask: Task<Void, Never>?
    @State private var branchVariables: [String: String] = [:]
    @State private var isVariablesExpanded = false
    @State private var displayRegexPipeline = StoryRegexPipeline()
    @State private var displayRegexFingerprint: String = StoryRegexPipeline().cacheFingerprint
    @State private var nativeDisplayRegex = StoryRegexPipeline()
    @State private var displayVariablesTask: Task<Void, Never>?
    @State private var displayVariablesReadID = UUID()
    @State private var displayRulesPending = false
    @State private var tavernLoadTask: Task<Void, Never>?
    @State private var chatChangedHookTask: Task<Void, Never>?
    @State private var chatChangedHookID = UUID()
    @State private var postReplyHookTask: Task<Void, Never>?
    @State private var postReplyHookID = UUID()
    private struct DirectorJob {
        let sessionID: UUID
        let turnID: UUID
        let draft: StoryGenerationDraft?
        let hook: Task<Void, Never>?
    }
    @State private var directorQueue: [DirectorJob] = []
    @State private var directorTask: Task<Void, Never>?
    @State private var directorRunID = UUID()
    @State private var activeDirectorTarget: UUID?
    @State private var illustratingTurnID: UUID?
    @State private var isIllustratingOpening = false
    @State private var autoIllustratedOpeningSignatures: Set<String> = []
    @State private var installedQuickActions: [StoryQuickAction] = StoryQuickActionSettings.loadAll()
    private var quickActions: [StoryQuickAction] { replies(for: effectiveSession) }
    private func replies(for target: StorySession) -> [StoryQuickAction] {
        StoryQuickReplySetStore.load(for: target).resolving(installedQuickActions)
    }
    @State private var quickActionVarTask: Task<Void, Never>?
    @AppStorage(StoryXiaoBaiXRuntimeSettings.variablePanelEnabledKey) private var xiaoBaiXVariablePanelEnabled = true
    @AppStorage("story.globalPresetID") private var globalPresetID = ""
    @AppStorage("story.globalPresetDisabled") private var globalPresetDisabled = false
    @AppStorage(StoryReadingDensity.storageKey) private var readingDensityRaw = StoryReadingDensity.comfortable.rawValue
    @AppStorage("story.reading.dialogueLayering") private var dialogueLayeringEnabled = true
    @ObservedObject private var typographyStore = StoryTypographyObservableStore.shared
    @State private var activeCustomOpening: String?
    @State private var hasSyncedCustomOpening = false
    @State private var syncedSession: StorySession?
    @State private var isPresentingOpeningEditor = false
    @State private var isPresentingBranchGraph = false
    @State private var isPresentingRecapSheet = false
    @State private var pendingRecap: StoryRecapTarget?
    @State private var recapJump: StoryRecapTarget?
    @State private var locatedTurnID: UUID?
    @State private var expandedTurnIDs: Set<UUID> = []
    @State private var isPresentingImageGallery = false
    @State private var isPresentingTavernWorkshop = false
    @State private var isPresentingConfigCenter = false
    @State private var isPresentingWorldBookManager = false
    @State private var isPresentingCharacterProfile = false
    @State private var isPresentingCharacterVisuals = false
    @State private var isPresentingActionTemplates = false
    @State private var isPresentingDraftEditor = false
    @State private var isPresentingExtensionsHub = false
    @AppStorage(StoryXiaoBaiXRuntimeSettings.interactiveBridgeEnabledKey) private var shareInlineChat = true
    @AppStorage(StoryActionSuggestions.Presentation.key) private var actionPresentation = StoryActionSuggestions.Presentation.automatic
    @AppStorage(StoryXiaoBaiXRuntimeSettings.blockRenderEnabledKey) private var displayWebPanels = true
    @State private var activePresetVersion: StoryPresetVersion?
    @State private var editingTurn: StoryTurn?
    @State private var tracingTurn: StoryTurn?
    @State private var stateTurn: StoryTurn?
    @State private var stateChoice: (StoryTurn, String)?
    @State private var creativeSheet: StoryCreativeSheet?
    @State private var editedBranch: StorySession?
    @State private var proposal: StoryDraftProposal?
    @State private var quickReview: StoryQuickReplyReview?
    @State private var quickDecision: StoryQuickReplyDecision?
    @State private var pendingOffers: [StoryQuickOffer] = []
    @State private var chatExport: StoryChatExportDocument?
    @State private var isExportingChat = false
    @State private var localTurnTask: Task<Void, Never>?
    @State private var candidateLoadTask: Task<Void, Never>?
    @State private var hostPrewarmTask: Task<Void, Never>?
    @State private var swipeCandidates: [StoryReplyCandidate] = []
    @State private var swipeTurnSequence: Int?
    @State private var swipeActiveIndex: Int = 0
    @State private var isRegeneratingTurn = false
    @State private var isOnboardingDismissed = false
    @State private var stateAnchor = StoryStateAnchor()
    @State private var favorabilityShifts: [StoryFavorabilityShiftSignal] = []
    @State private var isStateAnchorExpanded = false
    @State private var isEditingStateAnchor = false
    @State private var draftAnchorTime = ""
    @State private var draftAnchorLocation = ""
    @State private var draftAnchorCharacters = ""
    @State private var draftAnchorItems = ""
    @FocusState private var isActionFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicType

    private var trimmedAction: String {
        actionDraftHolder.store.trimmedText
    }

    private var isMemoryWorkBusy: Bool {
        preparingMemoryTurnID != nil
            || isRepairingMemory
            || isBatchRepairingMemory
            || isRunningStageSummary
            || pendingMemoryDraft != nil
    }

    private var isOtherNetworkBusyForMemory: Bool {
        isPreparingDraft
            || isGeneratingRemote
            || isForkingSession
            || isDeletingSession
            || pendingDraft != nil
            || pendingForkTarget != nil
    }

    private var pendingMemoryTurnIDs: Set<UUID> {
        Set(pendingMemoryTurns.map(\.id))
    }

    private var isBusyWithTurn: Bool {
        isPreparingDraft || isGeneratingRemote || isForkingSession || isDeletingSession || isMemoryWorkBusy
            || isRegeneratingTurn || localTurnTask != nil || quickActionVarTask != nil
    }

    private var canForkStory: Bool {
        onForkedSession != nil
            && isRouteActive
            && isViewActive
            && model.service != nil
            && hasLoadedTurns
            && !isLoadingTurns
            && loadErrorMessage == nil
            && !isBusyWithTurn
            && pendingDraft == nil
            && pendingMemoryDraft == nil
            && pendingForkTarget == nil
    }

    private var canDeleteInTheater: Bool {
        onRequestDelete != nil
            && !isPreparingDraft
            && !isGeneratingRemote
            && !isMemoryWorkBusy
            && !isForkingSession
            && localTurnTask == nil && quickActionVarTask == nil
            && pendingDraft == nil
            && pendingForkTarget == nil
            && !isDeletingSession
            && isRouteActive
    }
    private var hasSpeakerModel: Bool {
        effectiveSession.profile?.cast?.members.contains { $0.isPresent && $0.modelProfileID != nil } == true
    }

    private var canSubmitBaseWithoutDraft: Bool {
        isRouteActive
            && model.service != nil
            && hasLoadedTurns
            && (modelConfig != nil || hasSpeakerModel)
            && loadErrorMessage == nil
            && !isLoadingTurns
            && !isBusyWithTurn
    }

    private var isAtmospherePaused: Bool { isGeneratingRemote || blocksDicePresentation }

    private var blocksDicePresentation: Bool {
        !isViewActive
            || !isRouteActive
            || scenePhase != .active
            || isDeletingSession
            || isPresentingCharacterDeck
            || isShowingProgressDetails
            || isPresentingRequestLog
            || hostPopupCenter.activePopup != nil
            || shouldShowOnboardingOverlay
            || isPresentingPresetPicker
            || isPresentingModelConfig
            || isPresentingStyleSheet
            || isPresentingMemorySheet
            || isPresentingOpeningEditor
            || isPresentingBranchGraph
            || isPresentingRecapSheet
            || isPresentingImageGallery
            || isPresentingTavernWorkshop
            || isPresentingConfigCenter
            || isPresentingWorldBookManager
            || isPresentingCharacterProfile
            || isPresentingCharacterVisuals
            || isPresentingActionTemplates || isPresentingDraftEditor
            || isPresentingExtensionsHub
            || pendingDraft != nil
            || pendingForkTarget != nil
            || editingTurn != nil || tracingTurn != nil || stateTurn != nil
            || creativeSheet != nil || proposal != nil || quickReview != nil || isExportingChat
            || isEditingStateAnchor
            || toolCallingUnsupportedAlertMessage != nil
    }

    private var resolvedStyle: StoryResolvedStyle {
        StoryResolvedStyle.resolve(
            world: currentTheme,
            base: appearance,
            readingTypography: typographyStore.settings,
            customFontName: typographyStore.resolvedCustomPostScriptName,
            readingDensity: StoryReadingDensity.resolved(from: readingDensityRaw),
            dialogueLayeringEnabled: dialogueLayeringEnabled
        )
    }

    private var primaryButtonForeground: Color {
        resolvedStyle.primaryButtonForeground
    }

    private var formattedOpening: FormattedProse {
        Self.formatProse(session.opening)
    }

    private var projectedChatTurns: [StoryTurn] {
        StoryTavernChatProjection.heardIncludingOpening(turns, session: effectiveSession)
    }

    private var effectiveSession: StorySession {
        if let syncedSession, syncedSession.id == session.id {
            return syncedSession
        }
        return session
    }

    private var displayedCustomOpening: String? {
        if effectiveSession.profile?.cast != nil { return Self.normalizedOptionalText(effectiveSession.displayOpening) }
        return hasSyncedCustomOpening
            ? activeCustomOpening
            : Self.normalizedOptionalText(session.customOpening)
    }


    private static func normalizedOptionalText(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private var expectedActionSuggestionScope: ActionSuggestionScope? {
        guard hasLoadedTurns, !isLoadingTurns, loadErrorMessage == nil else { return nil }
        switch StoryActionSuggestions.source(in: turns) {
        case .waiting: return nil
        case .opening: return ActionSuggestionScope(sessionID: session.id, turnID: nil, turnSequence: 0)
        case let .reply(lastTurn):
            return ActionSuggestionScope(
                sessionID: session.id,
                turnID: lastTurn.id,
                turnSequence: lastTurn.sequence
            )
        }
    }

    private var visibleActionSuggestions: (scope: ActionSuggestionScope, choices: [String])? {
        guard !isGeneratingRemote,
              let expected = expectedActionSuggestionScope,
              currentSuggestionScope == expected,
              !currentSuggestions.isEmpty else {
            return nil
        }
        return (expected, currentSuggestions)
    }

    private var visibleBlockedSuggestionChoice: String? {
        guard let choice = blockedSuggestionChoice,
              let expected = expectedActionSuggestionScope,
              blockedSuggestionScope == expected,
              currentSuggestionScope == expected,
              currentSuggestions.contains(choice) else {
            return nil
        }
        return choice
    }
    var body: some View {
        let style = resolvedStyle
        return withDialogsAndLifecycle(
            withEnhancementSheets(
                withSecondarySheets(
                    withPrimarySheets(
                        theaterStage(style: style)
                            .safeAreaInset(edge: .top, spacing: 0) {
                                if let service = model.service {
                                    StoryPresetSwitchBar(sessionID: session.id, service: service)
                                }
                            }
                            .simultaneousGesture(edgeBackGesture)
                            .tint(style.accent)
                            .navigationBarBackButtonHidden(true)
                            .toolbar(.hidden, for: .navigationBar)
                            .accessibilityElement(children: .contain)
                            .accessibilityIdentifier("story.session.screen")
                    )
                )
            )
        )
        // Navigation bars are hidden in the theater; let the presentation drive status bar contrast.
        // Leave system-following appearances unpinned so switching schemes still propagates.
        .preferredColorScheme(theaterScheme(style))
    }

    private func theaterScheme(_ style: StoryResolvedStyle) -> ColorScheme? {
        guard isRouteActive else { return nil }
        if isPresentingCharacterDeck { return .dark }
        if !style.isAutoWorldTheme, style.colorSchemeOverride != nil { return style.isDark ? .dark : .light }
        return appearance.appAppearance == .ink ? .dark : nil
    }

    private var edgeBackGesture: some Gesture {
        DragGesture(minimumDistance: 20, coordinateSpace: .local)
            .onEnded { value in
                guard !shouldShowOnboardingOverlay, !isDeletingSession else { return }
                guard value.startLocation.x < 28 else { return }
                let horizontal = value.translation.width
                let vertical = abs(value.translation.height)
                guard horizontal > 72, horizontal > vertical * 1.5 else { return }
                isActionFocused = false
                StoryHaptics.selection()
                onBackToHub()
            }
    }

    private var shouldShowOnboardingOverlay: Bool {
        !effectiveSession.isStandalone && effectiveSession.profile?.cast == nil
            && ProcessInfo.processInfo.environment["YUEJING_UI_TEST_V1"] == nil
            && ProcessInfo.processInfo.environment["YUEJING_UI_TEST_SESSION"] == nil
            && turns.isEmpty && displayedCustomOpening == nil && !isOnboardingDismissed && hasLoadedTurns
    }

    private var isChromeForcedVisible: Bool {
        isActionFocused
            || isGeneratingRemote
            || isPreparingDraft
            || externalErrorMessage != nil
            || submitBannerMessage != nil
            || recoveredPartialProse != nil
            || loadErrorMessage != nil
    }

    private var isNormalChromeVisible: Bool {
        isChromeVisible || isChromeForcedVisible
    }

    private var isFloatingStatusBarVisible: Bool {
        isImmersiveReading ? isImmersiveChromeVisible : isNormalChromeVisible
    }

    private var floatingVariableSummary: String? {
        guard xiaoBaiXVariablePanelEnabled && !branchVariables.isEmpty else { return nil }
        let sorted = branchVariables.sorted { $0.key < $1.key }
        if let first = sorted.first {
            let trimmed = first.value.trimmingCharacters(in: .whitespacesAndNewlines)
            let shortVal = trimmed.count > 8 ? String(trimmed.prefix(8)) + "…" : trimmed
            if sorted.count == 1 {
                return "\(first.key): \(shortVal)"
            }
            return "\(first.key): \(shortVal) +\(sorted.count - 1)"
        }
        return "\(branchVariables.count) 项变量"
    }

    private var floatingPresetOrModelLabel: String? {
        if let preset = activePresetName, !preset.isEmpty {
            return preset
        }
        if let modelName = modelConfig?.model, !modelName.isEmpty {
            return modelName
        }
        return nil
    }

    private func theaterStage(style: StoryResolvedStyle) -> some View {
        ZStack {
            VStack(spacing: 0) {
                theaterScrollColumn(style: style)
                    .overlay {
                        if !shouldShowOnboardingOverlay && !isDeletingSession {
                            theaterQuickMenu(style: style)
                        }
                    }
                if !isImmersiveReading && isNormalChromeVisible {
                    theaterBottomComposer(style: style)
                }
            }
            .background {
                theaterBackdrop(style: style)
                    .ignoresSafeArea()
            }
            .overlay(alignment: .top) {
                // The scroll viewport clips at the safe edge. Only the backdrop extends behind the status bar.
                LinearGradient(colors: [style.pageBackground, style.pageBackground.opacity(0.85), .clear],
                               startPoint: .top, endPoint: .bottom)
                    .frame(height: isFloatingStatusBarVisible ? 64 : 16)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .overlay(alignment: .top) {
                if isFloatingStatusBarVisible && !shouldShowOnboardingOverlay {
                    StoryTheaterFloatingStatusBar(
                        roleName: effectiveSession.playerName,
                        actLabel: turns.isEmpty ? "序幕" : "第 \(turns.count) 幕",
                        variableSummary: floatingVariableSummary,
                        isVariablesExpanded: isBranchVariablesExpanded,
                        statusBadge: floatingPresetOrModelLabel,
                        isDeletingSession: isDeletingSession,
                        style: style,
                        onBack: {
                            isActionFocused = false
                            StoryHaptics.selection()
                            onBackToHub()
                        },
                        onOpenRecap: {
                            dismissKeyboard()
                            StoryHaptics.selection()
                            isPresentingRecapSheet = true
                        },
                        onToggleVariables: {
                            StoryHaptics.selection()
                            toggleBranchVariablesInspector()
                        },
                        onOpenSettings: {
                            isActionFocused = false
                            StoryHaptics.selection()
                            settingsPresentationHolder.store.isPresented = true
                        }
                    )
                    .padding(.horizontal, 12)
                    .padding(.top, 6)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }
            }
            .overlay(alignment: .bottom) {
                if isImmersiveReading && !shouldShowOnboardingOverlay {
                    immersiveFloatingDock(style: style)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }

            if let dice = dicePresentation, !blocksDicePresentation,
               dice.sessionID == session.id, activeGenerateID == dice.requestID {
                StoryFateDiceRollOverlay(result: dice.result, style: style) {
                    if dicePresentation?.requestID == dice.requestID { dicePresentation = nil }
                }
                .id(dice.requestID)
                .zIndex(15)
            }
            if !shouldShowOnboardingOverlay && !isDeletingSession {
                if isPresentingCharacterDeck {
                    StoryHandFanCharacterDeckOverlay(session: effectiveSession, appearance: appearance, style: style,
                        turns: turns,
                        onCallCharacter: { name in isPresentingCharacterDeck = false; callCharacter(name) },
                        onOpenProfileEditor: { isPresentingCharacterDeck = false; isPresentingCharacterProfile = true },
                        onOpenVisualManager: { isPresentingCharacterDeck = false; isPresentingCharacterVisuals = true },
                        onDismiss: { isPresentingCharacterDeck = false })
                        .zIndex(19)
                }
            }
            if shouldShowOnboardingOverlay {
                StoryOnboardingOverlayView(
                    session: effectiveSession,
                    model: model,
                    style: style,
                    globalPresetID: effectiveGlobalPresetID,
                    onOpeningReady: { updatedSession in
                        let applyUpdate = {
                            syncedSession = updatedSession
                            activeCustomOpening = Self.normalizedOptionalText(updatedSession.customOpening)
                            hasSyncedCustomOpening = true
                            isOpeningExpanded = false
                        }
                        if reduceMotion {
                            applyUpdate()
                        } else {
                            withAnimation(.spring(response: 0.4, dampingFraction: 0.88)) {
                                applyUpdate()
                            }
                        }
                        refreshActionSuggestions()
                        StoryHaptics.success()
                        if let opening = Self.normalizedOptionalText(updatedSession.customOpening) {
                            triggerAutoIllustrateOpeningIfNeeded(opening)
                        }
                    },
                    onSkip: {
                        StorySessionPreferences.skipOpening(session.id)
                        if reduceMotion {
                            isOnboardingDismissed = true
                        } else {
                            withAnimation(.spring(response: 0.36, dampingFraction: 0.88)) {
                                isOnboardingDismissed = true
                            }
                        }
                    }
                )
                .zIndex(20)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 1.02)))
            }
        }
    }

    private func theaterBackdrop(style: StoryResolvedStyle) -> some View {
        StoryStyledAtmosphereCanvas(style: style, pulseToken: atmospherePulse, isPaused: isAtmospherePaused)
            .ignoresSafeArea()
    }

    private var theaterTopInset: CGFloat {
        isFloatingStatusBarVisible ? (dynamicType.isAccessibilitySize ? 108 : 84) : 24
    }

    private var theaterBottomInset: CGFloat {
        isImmersiveReading
            ? ((externalErrorMessage != nil || submitBannerMessage != nil) ? 132 : 80)
            : 16
    }

    private func theaterQuickMenu(style: StoryResolvedStyle) -> some View {
        StoryTheaterFloatingQuickOrb(
            style: style, characterCount: floatingDeckCharacterCount,
            hasVariables: !branchVariables.isEmpty,
            isVariablesExpanded: isBranchVariablesExpanded && isVariablesExpanded,
            isBusy: isBusyWithTurn, isComposing: isActionFocused,
            scriptButtons: hostLiveState.scriptButtonsBySession[session.id] ?? [],
            onOpenMenu: { if isActionFocused { dismissKeyboard() } },
            onOpenCharacterDeck: { dismissKeyboard(); isPresentingCharacterDeck = true },
            onOpenExtensionsAndTasks: { dismissKeyboard(); isPresentingExtensionsHub = true },
            onToggleVariables: { toggleBranchVariablesInspector() },
            onTriggerScriptButton: { title in
                StoryHaptics.selection()
                StoryPersistentWebHostPool.shared.triggerScriptButton(sessionID: session.id, name: title)
            })
        .padding(.top, theaterTopInset)
        .padding(.bottom, theaterBottomInset)
    }

    private func theaterScrollColumn(style: StoryResolvedStyle) -> some View {
        let bottomSpacerHeight = theaterBottomInset
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    bookMasthead
                    stateAnchorAndTransitionStrip(style: style)
                    if xiaoBaiXVariablePanelEnabled && !branchVariables.isEmpty && isBranchVariablesExpanded {
                        branchVariablesCard(style: style)
                            .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                    }
                    StoryTheaterRenderPreferences { prefs in openingReadingSection(prefs) }
                    StoryTheaterRenderPreferences { prefs in turnsSection(prefs) }
                    if let suggestionState = visibleActionSuggestions {
                        StoryActionSuggestionsDraftWrapper(
                            draftStore: actionDraftHolder.store,
                            actLabel: suggestionState.scope.turnSequence > 0
                                ? "第 \(suggestionState.scope.turnSequence) 幕后 · 行动参考"
                                : "开篇后 · 行动参考",
                            choices: suggestionState.choices,
                            tips: currentSuggestionTips,
                            blockedChoice: visibleBlockedSuggestionChoice,
                            isDisabled: isBusyWithTurn,
                            style: style,
                            reduceMotion: reduceMotion,
                            onSelectChoice: { choice in
                                handleSuggestionSelected(choice, scope: suggestionState.scope)
                            },
                            onAppendBlockedChoice: { choice in
                                appendSuggestionToDraft(choice, scope: suggestionState.scope)
                            },
                            onDismissBlockedChoice: {
                                clearBlockedSuggestion()
                            }
                        )
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    }
                    if !isImmersiveReading {
                        footerActionsRow
                    }
                    Color.clear
                        .frame(height: bottomSpacerHeight)
                        .id("story.theater.bottom")
                        .background {
                            GeometryReader { geo in
                                Color.clear.preference(key: TheaterBottomKey.self,
                                    value: scrollViewportHeight > 0 ? geo.frame(in: .named("story.theater.viewport")).maxY > scrollViewportHeight + 60 : nil)
                            }
                        }
                }
                .padding(.horizontal, style.proseHorizontalInset)
                .padding(.top, theaterTopInset)
                .padding(.bottom, 16)
            }
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture {
                if isActionFocused {
                    dismissKeyboard()
                    return
                }
                let toggleChrome = {
                    if isImmersiveReading {
                        isImmersiveChromeVisible.toggle()
                    } else if !turns.isEmpty && !isChromeForcedVisible {
                        isChromeVisible.toggle()
                    }
                }
                if reduceMotion {
                    toggleChrome()
                } else {
                    withAnimation(.spring(response: 0.25, dampingFraction: 0.9)) {
                        toggleChrome()
                    }
                }
            }
            .coordinateSpace(name: "story.theater.viewport")
            .background {
                GeometryReader { geo in
                    Color.clear.onAppear { scrollViewportHeight = geo.size.height }
                        .onChange(of: geo.size.height) { scrollViewportHeight = $0 }
                }
            }
            .onPreferenceChange(TheaterBottomKey.self) { value in
                guard let away = value else { return }
                Task { @MainActor in
                    guard awayFromBottom != away else { return }
                    awayFromBottom = away
                    if !away && hasRestoredInitialAnchor && locatedTurnID == nil { persistLastAnchor("bottom") }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { _ in
                if locatedTurnID != nil { locatedTurnID = nil }
                if let settling = anchorSettleTask {
                    settling.cancel(); anchorSettleTask = nil; hasRestoredInitialAnchor = true
                }
            })
            .onChange(of: composerScrollRequest) { _ in
                scrollToBottom(proxy: proxy)
                persistLastAnchor("bottom")
            }
            .onChange(of: recapJump) { target in
                guard let target else { return }
                recapJump = nil
                jumpToRecap(target, proxy: proxy)
            }
            .onChange(of: turns.count) { _ in
                triggerLoadTavernState()
                refreshStateAnchorAndShifts()
            }
            .task(id: hasLoadedTurns && isRouteActive) { @MainActor in
                guard hasLoadedTurns, isRouteActive, !hasRestoredInitialAnchor else { return }
                if turns.isEmpty {
                    scrollAnchorHolder.store.setWithoutPersisting("bottom")
                    hasRestoredInitialAnchor = true
                    return
                }
                let saved = loadSavedAnchor()
                let position = saved.flatMap(UUID.init(uuidString:)).flatMap { id in turns.firstIndex { $0.id == id } }
                let limit = UserDefaults.standard.object(forKey: StoryTurnFoldPolicy.storageKey) as? Int ?? StoryTurnFoldPolicy.defaultLimit
                let target = position.flatMap { idx -> UUID? in
                    guard idx < turns.count - 2, !StoryTurnFoldPolicy.shouldFold(turnPosition: idx, totalCount: turns.count, keepRecentCount: limit, isManuallyExpanded: false) else { return nil }
                    return turns[idx].id
                }
                anchorSettleTask?.cancel()
                anchorSettleTask = Task { @MainActor in
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    if let target {
                        scrollAnchorHolder.store.setWithoutPersisting(target.uuidString)
                        proxy.scrollTo(target, anchor: .top)
                    } else {
                        scrollAnchorHolder.store.setWithoutPersisting("bottom")
                        proxy.scrollTo("story.theater.bottom", anchor: .bottom)
                        try? await Task.sleep(nanoseconds: 320_000_000)
                        guard !Task.isCancelled else { return }
                        proxy.scrollTo("story.theater.bottom", anchor: .bottom)
                        persistLastAnchor("bottom")
                    }
                    hasRestoredInitialAnchor = true
                    anchorSettleTask = nil
                }
            }
            .overlay(alignment: .bottom) {
                StoryJumpToBottomButton(
                    shouldShow: awayFromBottom && hasRestoredInitialAnchor && !showsComposerTools,
                    style: style,
                    reduceMotion: reduceMotion
                ) {
                    scrollToBottom(proxy: proxy)
                    persistLastAnchor("bottom")
                }
                .padding(.bottom, isImmersiveReading ? bottomSpacerHeight : 0)
            }
        }
    }

    private func dismissKeyboard() {
        isActionFocused = false
        StoryKeyboard.dismiss()
    }

    private func theaterBottomComposer(style: StoryResolvedStyle) -> some View {
        VStack(spacing: 0) {
            LinearGradient(
                colors: [style.pageBackground.opacity(0), style.surface],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 16)
            .allowsHitTesting(false)
            .accessibilityHidden(true)

            actionComposerBar
        }
        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
    }

    private func withPrimarySheets<Content: View>(_ content: Content) -> some View {
        content
            .sheet(isPresented: $isPresentingPresetPicker, onDismiss: {
                handleLiveSettingsDidChange(clearPendingDraft: true)
            }) {
                StoryPresetWorkshopView(
                    model: model,
                    appearance: appearance,
                    mode: .pick(selectedID: effectiveActivePresetID) { chosen in
                        if let chosen {
                            globalPresetDisabled = false
                            globalPresetID = chosen.id
                            activePresetName = chosen.name
                            submitBannerMessage = "已切换全局预设为「\(chosen.name)」，下一轮续写立即生效。"
                        } else {
                            globalPresetDisabled = true
                            globalPresetID = ""
                            activePresetName = nil
                            submitBannerMessage = "已切换为不使用预设，下一轮续写立即生效。"
                        }
                        NotificationCenter.default.post(name: .storyTavernSettingsDidChange, object: nil)
                    }
                )
                .preferredColorScheme(appearance.controlColorScheme)
            }
        .sheet(isPresented: $isPresentingModelConfig) {
            StoryModelConfigSheet(appearance: appearance) { updated in
                modelConfig = updated
                if updated != nil {
                    submitBannerMessage = nil
                }
            }
            .preferredColorScheme(appearance.controlColorScheme)
        }
        .sheet(item: $pendingDraft, onDismiss: {
            // Interactive dismissal has no cancel button callback.
            if pendingDraft == nil, pendingIntent != nil { discardPreview() }
        }) { draft in
            StoryGenerationConfirmSheet(
                draft: draft,
                appearance: appearance,
                onConfirm: { confirmed in
                    guard pendingDraft?.id == confirmed.id, let intent = pendingIntent else { return }
                    let preparedConfig = pendingDraftPreparedConfig
                    pendingIntent = nil
                    pendingDraftPreparedConfig = nil
                    pendingDraft = nil
                    startRemoteGeneration(
                        draft: confirmed,
                        intent: intent,
                        requireDirectApproval: false,
                        preparedConfig: preparedConfig
                    )
                },
                onCancel: {
                    guard pendingDraft?.id == draft.id else { return }
                    discardPreview()
                    submitBannerMessage = "已取消本轮对话生成。已发起的检索或判定可能仍会计费。"
                }
            )
            .preferredColorScheme(appearance.controlColorScheme)
        }
    }

    private func withCreativeSheets<Content: View>(_ content: Content) -> some View {
        content
            .sheet(item: $creativeSheet, onDismiss: finishCreativeSheet) { sheet in
                if let service = model.service {
                    switch sheet {
                    case .cardData:
                        StoryCardExtensionSheet(session: effectiveSession,
                            locked: isBusyWithTurn || pendingDraft != nil || quickReview != nil || proposal != nil
                                || pendingMemoryDraft != nil || isLoadingTurns || postReplyHookTask != nil
                                || chatChangedHookTask != nil || !isViewActive || !isRouteActive) {
                            StoryPersistentWebHostPool.shared.release(sessionID: session.id)
                            refreshHostPermissions()
                            triggerChatChangedHooksIfNeeded()
                        }
                        .id(session.id)
                        .tint(appearance.accent)
                        .preferredColorScheme(appearance.controlColorScheme)
                    case .pluginCommands:
                        StoryPluginCommandsSheet(session: effectiveSession, presetID: effectiveActivePresetID,
                            appearance: appearance,
                            locked: isBusyWithTurn || pendingDraft != nil || quickReview != nil || proposal != nil
                                || pendingMemoryDraft != nil || !hasLoadedTurns || isLoadingTurns || loadErrorMessage != nil
                                || postReplyHookTask != nil || chatChangedHookTask != nil || !isViewActive || !isRouteActive)
                            .id(session.id)
                            .preferredColorScheme(appearance.controlColorScheme)
                    case .cast:
                        StoryCastManagerView(service: service, session: effectiveSession) { saved in
                            guard session.id == saved.id, isViewActive, isRouteActive else { return }
                            let changedSpeaker = effectiveSession.speakerID != saved.speakerID
                            if changedSpeaker { StoryPersistentWebHostPool.shared.hearingDidChange(sessionID: saved.id) }
                            syncedSession = saved
                            refreshHostPermissions()
                            syncCustomOpeningFromSession(collapseCanonIfCustomPresent: true)
                            restoreRecipeForCurrentSession()
                            triggerLoadTavernState()
                            refreshActionSuggestions()
                            triggerChatChangedHooksIfNeeded()
                            if changedSpeaker { queueQuickReplies([.member]) }
                        }
                    case .hearing:
                        StoryHearingEditor(service: service, session: effectiveSession, routeActive: isRouteActive) { saved in
                            guard isViewActive, isRouteActive else { return }
                            StoryPersistentWebHostPool.shared.hearingDidChange(sessionID: session.id)
                            turns = saved
                            refreshAfterHistoryChange()
                            triggerChatChangedHooksIfNeeded()
                        }
                        .tint(appearance.accent)
                        .preferredColorScheme(appearance.controlColorScheme)
                    case .group:
                        StoryGroupRoundSheet(session: effectiveSession, turns: turns, draft: trimmedAction,
                                             directModel: modelConfig) { round in
                            stagedGroup = round
                            groupModel = modelConfig
                            groupDraftRemainder = round.next?.playerAction == nil ? trimmedAction : ""
                        }
                        .tint(appearance.accent)
                        .preferredColorScheme(appearance.controlColorScheme)
                    case .connectBook:
                        StoryBookConnectionView(service: service, session: effectiveSession, turns: turns,
                                                routeActive: isRouteActive) { child in
                            guard child.parentSessionID == session.id, isViewActive, isRouteActive else { return }
                            editedBranch = child
                        }
                        .tint(appearance.accent)
                        .preferredColorScheme(appearance.controlColorScheme)
                    case .documents:
                        StoryDataBankView(service: service, session: effectiveSession,
                                          initialQuery: actionDraftHolder.store.text, appearance: appearance)
                    case .compare:
                        StoryReplyChooser(choices: swipeCandidates, choose: selectReply)
                    case .timeline:
                        StoryCanonTimelineEditor(session: effectiveSession)
                    case .compareBranches:
                        StoryBranchComparisonView(service: service, session: effectiveSession)
                    case .readAloud:
                        StorySpeechQueueSheet(session: effectiveSession, turns: turns, pipeline: displayRegexPipeline,
                                              routeActive: isRouteActive).id(effectiveSession.id)
                    case .reorder:
                        StoryTranscriptEditor(service: service, session: effectiveSession, routeActive: isRouteActive) { child in
                            guard child.parentSessionID == session.id, isViewActive, isRouteActive else { return }
                            editedBranch = child
                        }
                    }
                }
            }
            .sheet(item: $quickReview, onDismiss: applyQuickDecision) { item in
                StoryQuickReplyReviewView(review: item) { decision in quickDecision = decision }
            }
            .sheet(item: $stateTurn, onDismiss: finishStateReview) { turn in
                if let service = model.service {
                    StoryMessageStateView(session: effectiveSession, turn: turn, service: service,
                        appearance: appearance, canChoose: !isBusyWithTurn && turns.last(where: { !$0.isSystem }) == turn,
                        onChoice: { text in stateChoice = (turn, text) },
                        onSave: { updated in
                            guard let index = turns.firstIndex(of: turn) else { triggerLoadTurns(); return }
                            turns[index] = updated
                            hostLiveState.publish(sessionID: session.id, original: turn, updated: updated)
                            refreshAfterHistoryChange()
                        })
                }
            }
            .sheet(item: $tracingTurn) { turn in
                StoryRegexTraceView(turn: turn, pipeline: displayRegexPipeline.forHistory(turn),
                                    depth: max(0, (turns.last?.sequence ?? turn.sequence) - turn.sequence), appearance: appearance,
                                    messageDepth: StoryRegexPipeline.visibleMessageDepths(in: turns)[turn.sequence])
            }
            .sheet(item: $proposal, onDismiss: presentPendingHostDraft) { item in
                let current = actionDraftHolder.store.text
                StoryDraftProposalView(proposal: item, existing: current) { text, action in
                    guard actionDraftHolder.store.isEditing(session.id),
                          actionDraftHolder.store.text.utf8.elementsEqual(current.utf8) else {
                        setSubmitBanner("草稿已经变化，请重新核对。")
                        return
                    }
                    applyProposal(text, quickAction: action)
                }
            }
            .fileExporter(isPresented: $isExportingChat, document: chatExport, contentType: .data,
                          defaultFilename: chatExport?.filename ?? "chat.jsonl") { result in
                chatExport = nil
                if case .failure = result { submitBannerMessage = "聊天文件未导出，原会话保持不变。" }
            }
            .onReceive(hostLiveState.$editedTurn.dropFirst()) { edit in
                guard let edit, edit.sessionID == session.id, isViewActive, isRouteActive,
                      let index = turns.firstIndex(of: edit.original) else { return }
                turns[index] = edit.updated
                refreshSwipeCandidates()
                refreshActionSuggestions()
            }
            .onReceive(StoryPluginTurnRequest.offers) { request in
            claimPluginTurn(request)
        }
        .onReceive(StoryPluginTranscriptHost.changes) { change in
                guard change.sessionID == session.id, isViewActive, isRouteActive else { return }
                guard let updated = change.turns, !isLoadingTurns, change.previousTip == turns.last?.id else {
                    triggerLoadTurns()
                    return
                }
                turns = updated
                refreshAfterHistoryChange()
            }
            .onChange(of: hostLiveState.draftBySession[session.id]) { _ in presentPendingHostDraft() }
            .onChange(of: isBusyWithTurn) { _ in presentPendingHostDraft() }
            .onChange(of: pendingDraft?.id) { _ in presentPendingHostDraft() }
            .onChange(of: isPresentingTavernWorkshop) { _ in presentPendingHostDraft() }
            .onChange(of: actionPresentation) { _ in refreshActionSuggestions() }
            .onChange(of: shareInlineChat) { _ in refreshActionSuggestions() }
            .onChange(of: displayWebPanels) { _ in refreshActionSuggestions() }
    }

    private func finishStateReview() {
        defer { stateChoice = nil }
        guard let (turn, text) = stateChoice else { presentPendingHostDraft(); return }
        guard turns.last(where: { !$0.isSystem }) == turn, !isBusyWithTurn else {
            submitBannerMessage = "剧情有变化，请重新选择行动。"
            return
        }
        let choice = StoryActionSuggestions.personalized([text], player: effectiveSession.playerName,
                                                         character: turn.speakerName ?? effectiveSession.characterName)
        if let draft = choice.first { proposeInput(draft, title: "行动选项") }
    }

    private func presentPendingHostDraft() {
        guard isViewActive, isRouteActive, !isBusyWithTurn, !blocksDicePresentation, quickDecision == nil,
              chatChangedHookTask == nil, postReplyHookTask == nil, quickReview == nil,
              !settingsPresentationHolder.store.isPresented else { return }
        while !pendingOffers.isEmpty {
            let offer = pendingOffers.removeFirst()
            guard let action = replies(for: offer.perspective).first(where: { $0.id == offer.actionID }),
                  action.isActive, action.offersEventPreviews == true, offer.lastTurn == turns.last else { continue }
            previewQuickReply(action, event: offer.event, actingAs: offer.perspective)
            return
        }
        guard let text = hostLiveState.consumeDraft(for: session.id), !text.isEmpty else { return }
        proposeInput(text, title: "插件提供的草稿", requiresReview: true)
    }

    private func finishCreativeSheet() {
        if let round = stagedGroup {
            stagedGroup = nil
            guard isViewActive, isRouteActive else { return }
            groupRound = round
            beginGroupStep()
        } else if let branch = editedBranch {
            editedBranch = nil
            guard isRouteActive, isViewActive, branch.parentSessionID == session.id else { return }
            onForkedSession?(branch)
        } else { presentPendingHostDraft() }
    }

    private func beginGroupStep() {
        guard let round = groupRound, let step = round.next else { return }
        guard !isBusyWithTurn, !blocksDicePresentation, !isLoadingTurns, !isActionFocused,
              postReplyHookTask == nil, pendingOffers.isEmpty, quickDecision == nil,
              !settingsPresentationHolder.store.isPresented else {
            groupRound?.pause()
            return
        }
        guard round.canStart(in: effectiveSession, turns: turns, draft: trimmedAction) else {
            groupRound = nil
            setSubmitBanner("发言顺序或行动已变化，请重新安排。")
            return
        }
        let direct = round.automatic && groupModel?.directStorySend == true && Self.resolveChatModel(nil) == groupModel
        if !direct { groupRound?.pause() }
        triggerPrepareRemoteGeneration(forcePreview: !direct, speakerOnly: step.playerAction == nil,
                                       speakerOverride: step.speaker, roundStep: step)
    }

    private func finishGroupStep(_ step: StoryGroupRound.Step, insertedID: UUID) {
        guard var round = groupRound, round.id == step.roundID else { return }
        do {
            try round.accept(step, insertedID: insertedID, in: effectiveSession, turns: turns)
        } catch {
            groupRound = nil
            setSubmitBanner("剧情有变化，已结束排队。已保存的回复仍在。")
            return
        }
        groupRound = round.isComplete ? nil : round
        if round.isComplete { groupModel = nil; return }
        if round.automatic {
            if trimmedAction != groupDraftRemainder || directorTask != nil || !directorQueue.isEmpty {
                groupRound?.pause()
            } else {
                beginGroupStep()
            }
        }
    }

    private func groupStrip(_ step: StoryGroupRound.Step, style: StoryResolvedStyle) -> some View {
        HStack(spacing: 8) {
            Text("第 \(step.position)/\(step.total) 位 · \(step.name)")
                .lineLimit(1).foregroundStyle(style.foreground)
            Spacer()
            if !isBusyWithTurn {
                Button("预览发言") {
                    groupRound?.pause()
                    isActionFocused = false
                    beginGroupStep()
                }
                .disabled(postReplyHookTask != nil)
            }
            Button("结束排队") {
                groupRound = nil
                groupModel = nil
                setSubmitBanner(isBusyWithTurn ? "已取消后续排队。当前请求可单独停止。" : "已结束排队。")
            }
            .foregroundStyle(style.secondary)
        }
        .font(.caption.weight(.medium))
        .buttonStyle(.borderless)
        .frame(minHeight: LibraryAppearance.minimumControlHeight)
        .accessibilityIdentifier("story.group.progress")
    }

    private func chooseCreativeAction(_ action: StoryCreativeAction) {
        guard isViewActive, isRouteActive, !isBusyWithTurn else { return }
        isActionFocused = false
        StoryHaptics.selection()
        switch action {
        case .editor:
            groupRound?.pause()
            isPresentingDraftEditor = true
        case .templates: isPresentingActionTemplates = true
        case .cardData:
            groupRound?.pause()
            creativeSheet = .cardData
        case .pluginCommands:
            groupRound?.pause()
            creativeSheet = .pluginCommands
        case .cast: creativeSheet = .cast
        case .compare: creativeSheet = .compare
        case .timeline: creativeSheet = .timeline
        case .compareBranches: creativeSheet = .compareBranches
        case .readAloud: creativeSheet = .readAloud
        case .documents: creativeSheet = .documents
        case .connectBook:
            guard canForkStory, effectiveSession.isStandalone else { return }
            creativeSheet = .connectBook
        case .hearing: groupRound = nil; creativeSheet = .hearing
        case .group: groupRound = nil; creativeSheet = .group
        case .reorder:
            guard canForkStory, !turns.isEmpty else { return }
            creativeSheet = .reorder
        case .speak:
            triggerPrepareRemoteGeneration(forcePreview: true, speakerOnly: true)
        case .rewrite:
            guard let tip = turns.last, tip.canContinueReply, !trimmedAction.isEmpty else { return }
            triggerPrepareRemoteGeneration(forcePreview: true, generationType: .swipe, replacingTurnID: tip.id, rewrite: true)
        case .generate(let type):
            let replacing = type == .swipe || type == .regenerate || type == .continue
            if replacing && turns.last?.canContinueReply != true { return }
            triggerPrepareRemoteGeneration(forcePreview: true, generationType: type,
                                           replacingTurnID: replacing ? turns.last?.id : nil)
        case .write(let kind):
            writeLocalMessage(kind)
        case .export(let mode):
            guard let service = model.service else { return }
            let id = session.id
            localTurnTask = Task { @MainActor in
                defer { if !Task.isCancelled, session.id == id { localTurnTask = nil } }
                do {
                    let data = try await service.store.exportStoryChat(sessionID: id, mode: mode, display: displayRegexPipeline)
                    guard !Task.isCancelled, isViewActive, isRouteActive, session.id == id else { return }
                    chatExport = StoryChatExportDocument(data, mode: mode)
                    isExportingChat = true
                } catch StoryTurnError.invalidAction where mode == .withHearing {
                    guard !Task.isCancelled, session.id == id else { return }
                    submitBannerMessage = "无法核对知情规则对应的成员、讲者或候选。未导出文件。普通酒馆 JSONL 不含知情设置。"
                } catch {
                    guard !Task.isCancelled, session.id == id else { return }
                    submitBannerMessage = "导出聊天失败，原会话保持不变。"
                }
            }
        }
    }

    private func writeLocalMessage(_ kind: StoryMessageKind) {
        guard let service = model.service, hasLoadedTurns, !isLoadingTurns, loadErrorMessage == nil,
              !trimmedAction.isEmpty else { return }
        let target = effectiveSession
        let previous = turns.last
        let text = actionDraftHolder.store.text
        let didSaveDraft = actionDraftHolder.store.localMessageReceipt()
        localTurnTask = Task { @MainActor in
            defer { if !Task.isCancelled, session.id == target.id { localTurnTask = nil } }
            do {
                let result = try await service.writeStoryMessage(text, kind: kind, session: target, after: previous)
                didSaveDraft()
                guard !Task.isCancelled, isViewActive, isRouteActive, session.id == target.id else { return }
                guard turns.last == previous else { triggerLoadTurns(); return }
                turns.append(result)
                if !result.isSystem { queueQuickReplies(result.userText != nil ? [.user] : [.assistant]) }
                markCommitted(result.id)
                refreshSwipeCandidates()
                refreshActionSuggestions()
                refreshStateAnchorAndShifts()
                triggerLoadPendingMemory()
                refreshSettingsBadgeSnapshot(debounced: true)
                if !result.isSystem, let index = StoryTavernChatProjection.messageID(for: result.id, in: projectedChatTurns,
                                                                                   isUser: result.userText != nil) {
                    StoryPersistentWebHostPool.shared.broadcastHostEvent(
                        sessionID: target.id, eventName: result.userText != nil ? "message_sent" : "message_received",
                        payloadJSON: "\(index)", turns: turns, session: effectiveSession)
                }
            } catch {
                guard !Task.isCancelled, session.id == target.id else { return }
                if error as? StoryTurnError == .staleCount { triggerLoadTurns() }
                submitBannerMessage = "消息未保存，草稿已保留。\(error.localizedDescription)"
            }
        }
    }

    private func withSecondarySheets<Content: View>(_ content: Content) -> some View {
        withCreativeSheets(content)
        .sheet(isPresented: $isPresentingStyleSheet) {
            StoryStyleCompareSheet(
                recipe: Binding(
                    get: { activeRecipe },
                    set: { applyExplicitRecipe($0) }
                ),
                appearance: appearance,
                automaticLabel: resolvedStyle.isAutoWorldTheme ? resolvedStyle.shortLabel : nil,
                onRestoreAutomatic: {
                    StoryTheaterRecipeStore.restoreAutomatic(sessionID: session.id)
                    restoreRecipeForCurrentSession()
                }
            )
            .preferredColorScheme(appearance.controlColorScheme)
        }
        .sheet(isPresented: $isPresentingMemorySheet) {
            StoryMemoryRepairSheet(
                sessionID: session.id,
                bookTitle: session.bookTitle,
                pendingTurns: pendingMemoryTurns,
                highlightedTurnID: highlightedMemoryTurnID,
                hasModelConfig: modelConfig != nil,
                isLoadingPending: isLoadingPendingMemory,
                preparingTurnID: preparingMemoryTurnID,
                isRepairing: isRepairingMemory,
                repairingSequence: repairingMemorySequence,
                isBatchRepairing: isBatchRepairingMemory,
                batchRepairProgressText: batchMemoryProgressText,
                latestStageSummary: latestStageSummaryText,
                isRunningStageSummary: isRunningStageSummary,
                isOtherNetworkBusy: isOtherNetworkBusyForMemory,
                statusMessage: memoryStatusMessage,
                appearance: appearance,
                pendingDraft: $pendingMemoryDraft,
                onRefreshPending: {
                    triggerLoadPendingMemory()
                },
                onPrepareRepair: { turn in
                    prepareMemoryRepair(turn: turn)
                },
                onConfirmRepair: { confirmed in
                    pendingMemoryDraft = nil
                    startMemoryRepair(draft: confirmed)
                },
                onCancelDraft: {
                    pendingMemoryDraft = nil
                    let msg = "已取消发送补记请求，正文与待补记项均已保留。"
                    memoryStatusMessage = msg
                    submitBannerMessage = msg
                },
                onCancelRepair: {
                    cancelMemoryRepair(showBanner: true)
                },
                onBatchRepairAll: {
                    startBatchMemoryRepair()
                },
                onCancelBatchRepair: {
                    cancelBatchMemoryRepair(showBanner: true)
                },
                onRunStageSummary: {
                    runManualStageSummary()
                },
                onOpenModelConfig: {
                    isPresentingMemorySheet = false
                    Task { @MainActor in
                        await Task.yield()
                        if isViewActive && isRouteActive && !isBusyWithTurn {
                            isPresentingModelConfig = true
                        }
                    }
                }
            )
            .preferredColorScheme(appearance.controlColorScheme)
        }
        .sheet(isPresented: $isPresentingOpeningEditor) {
            StoryOpeningEditorSheet(
                session: effectiveSession,
                initialOpening: displayedCustomOpening ?? "",
                model: model,
                appearance: appearance,
                style: resolvedStyle,
                hasModelConfig: modelConfig != nil,
                onSaved: { updatedSession in
                    syncedSession = updatedSession
                    let normalized = Self.normalizedOptionalText(updatedSession.customOpening)
                    activeCustomOpening = normalized
                    hasSyncedCustomOpening = true
                    if normalized == nil {
                        isOpeningExpanded = true
                    }
                    refreshActionSuggestions()
                    submitBannerMessage = normalized == nil
                        ? "已清空自定义序幕，本局将沿用原著开篇。"
                        : "已更新并保存本局沉浸开场白。"
                },
                onOpenModelConfig: {
                    isPresentingOpeningEditor = false
                    Task { @MainActor in
                        await Task.yield()
                        if isViewActive && isRouteActive && !isBusyWithTurn {
                            isPresentingModelConfig = true
                        }
                    }
                }
            )
            .preferredColorScheme(appearance.controlColorScheme)
        }
        .background {
            StorySettingsSheetHost(
                store: settingsPresentationHolder.store,
                appearance: appearance,
                style: resolvedStyle,
                currentSequence: turns.last?.sequence ?? 0,
                activePresetName: activePresetName,
                modelName: modelConfig?.model,
                pendingMemoryCount: pendingMemoryTurns.count,
                queuedFailureCount: queuedFailureCount,
                hasCustomOpening: displayedCustomOpening != nil,
                isImmersiveReading: isImmersiveReading,
                canDelete: canDeleteInTheater && onRequestDelete != nil,
                isBusyWithTurn: isBusyWithTurn,
                onOpenConfigCenter: {
                    presentSheetAfterSettingsDismiss {
                        isPresentingConfigCenter = true
                    }
                },
                onSelectPreset: {
                    presentSheetAfterSettingsDismiss {
                        isPresentingPresetPicker = true
                    }
                },
                onOpenModelConfig: {
                    presentSheetAfterSettingsDismiss {
                        isPresentingModelConfig = true
                    }
                },
                onOpenExtensionsHub: {
                    presentSheetAfterSettingsDismiss {
                        isPresentingExtensionsHub = true
                    }
                },
                onOpenVisualStyle: {
                    presentSheetAfterSettingsDismiss {
                        isPresentingStyleSheet = true
                    }
                },
                onRefreshTurns: {
                    settingsPresentationHolder.store.isPresented = false
                    triggerLoadTurns()
                },
                onToggleImmersive: {
                    settingsPresentationHolder.store.isPresented = false
                    toggleImmersiveReading()
                },
                onOpenMemory: {
                    presentSheetAfterSettingsDismiss {
                        openMemorySheet(highlighting: nil)
                    }
                },
                onOpenRecap: {
                    presentSheetAfterSettingsDismiss {
                        isPresentingRecapSheet = true
                    }
                },
                onOpenBranchGraph: {
                    presentSheetAfterSettingsDismiss {
                        isPresentingBranchGraph = true
                    }
                },
                onOpenImageGallery: {
                    presentSheetAfterSettingsDismiss {
                        isPresentingImageGallery = true
                    }
                },
                onOpenOpeningEditor: {
                    presentSheetAfterSettingsDismiss {
                        isPresentingOpeningEditor = true
                    }
                },
                onOpenCharacterVisuals: {
                    presentSheetAfterSettingsDismiss {
                        isPresentingCharacterVisuals = true
                    }
                },
                onOpenRequestLog: {
                    presentSheetAfterSettingsDismiss {
                        isPresentingRequestLog = true
                    }
                },
                onDeleteSession: onRequestDelete.map { handler in
                    {
                        presentSheetAfterSettingsDismiss {
                            handler()
                        }
                    }
                }
            )
        }
        .sheet(isPresented: $isPresentingRequestLog) {
            StoryRequestLogSheet(
                appearance: appearance,
                sessionID: session.id,
                onRetryFailure: { failure in
                    isPresentingRequestLog = false
                    retryFailureFromQueue(failure)
                }
            )
            .preferredColorScheme(appearance.controlColorScheme)
        }
        .sheet(isPresented: $isPresentingRecapSheet, onDismiss: {
            if let pendingRecap { recapJump = pendingRecap }
            pendingRecap = nil
        }) {
            StoryRecapTimelineSheet(
                appearance: appearance, session: effectiveSession, turns: turns,
                pipeline: displayRegexPipeline, regexFingerprint: displayRegexFingerprint,
                onSelect: { pendingRecap = $0 }
            )
            .preferredColorScheme(appearance.controlColorScheme)
        }
        .sheet(isPresented: $isPresentingWorldBookManager, onDismiss: {
            handleLiveSettingsDidChange(clearPendingDraft: true)
        }) {
            StoryWorldBookManagerSheet(
                appearance: appearance,
                service: model.service,
                sessionID: session.id,
                sessionTitle: effectiveSession.playerName,
                preferredBookID: session.bookID
            )
            .preferredColorScheme(appearance.controlColorScheme)
        }
        .sheet(item: $editingTurn) { turn in
            StoryTurnEditSheet(
                appearance: appearance,
                turn: turn,
                onSave: { newAction, newNarration in
                    await saveEditedTurn(turn, action: newAction, narration: newNarration)
                }
            )
            .preferredColorScheme(appearance.controlColorScheme)
        }
        .sheet(isPresented: $isPresentingBranchGraph) {
            StoryBranchGraphSheet(
                currentSession: session,
                currentTurns: turns,
                model: model,
                appearance: appearance,
                isBusyWithTurn: isBusyWithTurn,
                onSwitchBranch: { targetSession in
                    onForkedSession?(targetSession)
                }
            )
            .preferredColorScheme(appearance.controlColorScheme)
        }
        .sheet(isPresented: $isPresentingImageGallery) {
            StoryImageGallerySheet(
                sessionID: session.id,
                appearance: appearance,
                defaultWorldGenre: resolvedWorldGenre
            )
            .preferredColorScheme(appearance.controlColorScheme)
        }
        .environment(\.storyCurrentSessionID, session.id)
        .environment(\.storyWebChat, StoryTavernChatProjection(turns: projectedChatTurns,
                                                                name1: effectiveSession.playerName,
                                                                name2: effectiveSession.characterName,
                                                                hearingScopeKey: StoryTavernChatProjection.scopeKey(
                                                                    session: effectiveSession, turns: turns),
                                                                allowsSharing: shareInlineChat))
        .environment(\.storyWorldGenre, resolvedWorldGenre)
        .sheet(isPresented: $isPresentingTavernWorkshop, onDismiss: {
            handleLiveSettingsDidChange(clearPendingDraft: true)
        }) {
            StoryTavernWorkshopView(
                model: model,
                appearance: appearance,
                sessionID: session.id,
                activePresetName: activePresetName
            )
            .preferredColorScheme(appearance.controlColorScheme)
        }
        .sheet(isPresented: $isPresentingConfigCenter, onDismiss: {
            handleLiveSettingsDidChange(clearPendingDraft: true)
        }) {
            StoryConfigCenterView(
                model: model,
                appearance: appearance,
                sessionID: session.id,
                onModelConfigUpdated: { updated in
                    modelConfig = updated
                    if updated != nil {
                        submitBannerMessage = nil
                    }
                },
                onPresetChanged: {
                    handleLiveSettingsDidChange(clearPendingDraft: true)
                }
            )
            .preferredColorScheme(appearance.controlColorScheme)
        }
    }

    private var resolvedWorldGenre: StoryWorldGenre {
        StoryWorldGenre.resolve(
            profileGenre: effectiveSession.profile?.worldGenre,
            bookTitle: effectiveSession.bookTitle,
            excerpt: effectiveSession.opening,
            premise: effectiveSession.premise
        )
    }

    private func withEnhancementSheets<Content: View>(_ content: Content) -> some View {
        content
        .sheet(isPresented: $isPresentingCharacterProfile, onDismiss: {
            if let action = settingsPresentationHolder.store.pendingProfileDismissAction {
                settingsPresentationHolder.store.pendingProfileDismissAction = nil
                action()
            }
        }) {
            StoryCharacterProfileSheet(
                session: effectiveSession,
                appearance: appearance,
                turns: turns,
                onCallCharacter: callCharacter,
                onOpenVisuals: {
                    let targetSessionID = session.id
                    settingsPresentationHolder.store.pendingProfileDismissAction = {
                        guard isViewActive, isRouteActive, session.id == targetSessionID else { return }
                        isPresentingCharacterVisuals = true
                    }
                }
            ) { updatedProfile in
                guard let service = model.service else {
                    throw StoryTurnError.staleCount
                }
                let updated = try await service.updateStoryProfile(
                    sessionID: session.id,
                    profile: updatedProfile
                )
                syncedSession = updated
                submitBannerMessage = "已更新「\(updated.roleName)」角色卡册，后续回合将立即生效。"
            }
            .preferredColorScheme(appearance.controlColorScheme)
        }
        .sheet(isPresented: $isPresentingCharacterVisuals) {
            StoryCharacterVisualManagerSheet(
                sessionID: session.id,
                protagonistName: effectiveSession.roleName,
                appearance: appearance,
                defaultWorldGenre: resolvedWorldGenre,
                protagonistProfile: effectiveSession.profile
            )
            .preferredColorScheme(appearance.controlColorScheme)
        }
        .sheet(isPresented: $isPresentingDraftEditor) {
            StoryDraftEditor(draft: actionDraftHolder.store, sessionID: session.id, style: resolvedStyle,
                             speaker: effectiveSession.characterName, busy: isBusyWithTurn)
                .id(session.id)
        }
        .sheet(isPresented: $isPresentingActionTemplates) {
            StoryActionTemplatesSheet(
                currentDraft: actionDraftHolder.store.text,
                appearance: appearance
            ) { templateText, mode in
                clearBlockedSuggestion()
                actionDraftHolder.store.text = StoryActionTemplateStore.insert(templateText, into: actionDraftHolder.store.text, mode: mode)
                focusComposerForDraftEdit()
            }
            .preferredColorScheme(appearance.controlColorScheme)
        }
        .sheet(isPresented: $isPresentingExtensionsHub) {
            StoryExtensionsAndStateHubSheet(
                sessionID: session.id,
                presetID: effectiveActivePresetID,
                protagonistName: effectiveSession.roleName,
                defaultWorldGenre: resolvedWorldGenre,
                latestStageSummary: latestStageSummaryText,
                hasModelConfig: modelConfig != nil,
                isRunningStageSummary: isRunningStageSummary,
                isOtherBusy: isOtherNetworkBusyForMemory,
                service: model.service,
                appearance: appearance,
                onRunStageSummary: {
                    runManualStageSummary()
                }
            )
            .preferredColorScheme(appearance.controlColorScheme)
        }
    }
    private func withDialogsAndLifecycle<Content: View>(_ content: Content) -> some View {
        withObservers(withHostOverlayAndLifecycle(withForkAndToolAlerts(content)))
    }

    private func withForkAndToolAlerts<Content: View>(_ content: Content) -> some View {
        content
        .confirmationDialog(
            pendingForkTarget.map { target in
                target.afterSequence == 0 ? "从开篇后另走一路？" : "从第 \(target.afterSequence) 幕后另走一路？"
            } ?? "从此处另走一路？",
            isPresented: Binding<Bool>(
                get: { pendingForkTarget != nil },
                set: { presented in
                    if !presented { pendingForkTarget = nil }
                }
            ),
            titleVisibility: .visible,
            presenting: pendingForkTarget
        ) { target in
            Button("创建分支并切入") {
                confirmForkStory(target)
            }
            .accessibilityIdentifier("story.fork.confirm")
            Button("取消", role: .cancel) {
                pendingForkTarget = nil
            }
            .accessibilityIdentifier("story.fork.cancel")
        } message: { target in
            if target.afterSequence == 0 {
                Text("将基于当前开篇创建一条新分支，不包含已有回合。\n\n当前原路与已保存内容会完整保留不变；本操作仅在本地保存，不会发起网络请求，也不会带入未发送草稿。")
            } else {
                Text("将保留第 1 至第 \(target.afterSequence) 幕并创建一条新分支。\n\n当前原路及后续回合会完整保留不变；本操作仅在本地保存，不会发起网络请求，也不会带入未发送草稿。")
            }
        }
        .alert(
            "当前渠道不支持工具调用",
            isPresented: Binding<Bool>(
                get: { toolCallingUnsupportedAlertMessage != nil },
                set: { presented in
                    if !presented { toolCallingUnsupportedAlertMessage = nil }
                }
            )
        ) {
            Button("前往模型配置") {
                toolCallingUnsupportedAlertMessage = nil
                isPresentingModelConfig = true
            }
            .accessibilityIdentifier("story.toolUnsupported.openConfig")
            Button("知道了", role: .cancel) {
                toolCallingUnsupportedAlertMessage = nil
            }
            .accessibilityIdentifier("story.toolUnsupported.dismiss")
        } message: {
            Text(toolCallingUnsupportedAlertMessage ?? "当前模型渠道不支持工具调用，建议关闭工具模式或更换支持工具调用的渠道。")
        }
    }

    private func withHostOverlayAndLifecycle<Content: View>(_ content: Content) -> some View {
        content
        .onChange(of: isPresentingMemorySheet) { presented in
            if !presented {
                highlightedMemoryTurnID = nil
                activeMemoryPrepareID = nil
                memoryPrepareTask?.cancel()
                memoryPrepareTask = nil
                preparingMemoryTurnID = nil
                pendingMemoryDraft = nil
            }
        }
        .onChange(of: effectiveSession.profile?.worldGenre) { _ in
            restoreRecipeForCurrentSession()
        }
        .onReceive(actionDraftHolder.store.$text) { _ in
            if blockedSuggestionChoice != nil || blockedSuggestionScope != nil {
                clearBlockedSuggestion()
            }
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("收起键盘") {
                    dismissKeyboard()
                }
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(resolvedStyle.accent)
                .accessibilityIdentifier("story.keyboard.done")
            }
        }
        .overlay(alignment: .topLeading) {
            StoryPersistentWebHostMountView(sessionID: session.id)
                .frame(width: 1, height: 1)
                .opacity(0.001)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .sheet(item: Binding<StoryHostPopupRequest?>(
            get: {
                guard creativeSheet != .pluginCommands, let req = hostPopupCenter.activePopup,
                      req.sessionID == session.id,
                      !req.presentWhenInteractive else { return nil }
                return req
            },
            // The sheet resolves its own ID on disappearance. A delayed nil
            // from the previous sheet must never dismiss the next model request.
            set: { _ in }
        )) { req in
            StoryHostPopupModalSheet(request: req, appearance: appearance)
                .preferredColorScheme(appearance.controlColorScheme)
                .presentationDetents([.medium, .large])
        }
        .onAppear {
            isViewActive = true
            actionDraftHolder.store.open(session.id)
            isOnboardingDismissed = StorySessionPreferences.didSkipOpening(session.id)
            StoryPersistentWebHostPool.shared.ensureBridgeRegistered()
            StoryLiveWKWebViewPool.shared.prewarmIfNeeded()
            installedQuickActions = StoryQuickActionSettings.loadAll()
            restoreRecipeForCurrentSession()
            syncCustomOpeningFromSession(collapseCanonIfCustomPresent: true)
            refreshModelConfig()
            refreshActivePresetName()
            refreshStateAnchorAndShifts()
            triggerLoadTurns()
            refreshHostPermissions()
            StoryGeneratedImageGalleryStore.shared.ensureLoaded(for: session.id)
            refreshSettingsBadgeSnapshot()
        }
        .onDisappear {
            isViewActive = false
            actionDraftHolder.store.close(session.id)
            cancelAllAsyncWork()
            StoryPersistentWebHostPool.shared.release(sessionID: session.id)
            StoryLiveWKWebViewPool.shared.clear()
        }
    }

    private func withObservers<Content: View>(_ content: Content) -> some View {
        content
        .onReceive(StoryCharacterAutoPortraitCoordinator.shared.$lastUpdatedToken.dropFirst()) { _ in refreshSettingsBadgeSnapshot() }
        .onChange(of: blocksDicePresentation) { blocked in
            if blocked { dicePresentation = nil } else { presentPendingHostDraft() }
        }
        .onReceive(settingsPresentationHolder.store.$isPresented) { presented in
            if presented { dicePresentation = nil }
        }
        .onChange(of: effectiveActivePresetID) { selected in
            hostPrewarmTask?.cancel()
            chatChangedHookTask?.cancel()
            postReplyHookTask?.cancel()
            StoryPersistentWebHostPool.shared.presetDidChange(sessionID: session.id, selected: selected)
            guard isViewActive, isRouteActive else { return }
            handleLiveSettingsDidChange(clearPendingDraft: true)
            triggerChatChangedHooksIfNeeded()
        }
        .onChange(of: isPresentingExtensionsHub) { presented in
            if !presented {
                handleLiveSettingsDidChange(clearPendingDraft: false)
                refreshStateAnchorAndShifts()
            }
        }
        .onChange(of: session.id) { _ in
            resetForSessionChange()
            refreshModelConfig()
            refreshStateAnchorAndShifts()
            triggerLoadTurns()
            StoryGeneratedImageGalleryStore.shared.ensureLoaded(for: session.id)
            refreshSettingsBadgeSnapshot()
        }
        .onChange(of: session.customOpening) { newOpening in
            if syncedSession?.id != session.id {
                activeCustomOpening = Self.normalizedOptionalText(newOpening)
                hasSyncedCustomOpening = true
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active { groupRound?.pause() }
        }
        .onChange(of: isRouteActive) { active in
            if !active {
                isActionFocused = false
                actionDraftHolder.store.close(session.id)
                cancelAllAsyncWork()
            } else if isViewActive {
                actionDraftHolder.store.open(session.id)
                installedQuickActions = StoryQuickActionSettings.loadAll()
                refreshModelConfig()
                if (!hasLoadedTurns || actionDraftHolder.store.needsCommitCheck) && !isLoadingTurns {
                    triggerLoadTurns()
                } else if hasLoadedTurns {
                    refreshActionSuggestions()
                    triggerLoadPendingMemory()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: StoryQuickActionSettings.didChangeNotification)) { _ in
            installedQuickActions = StoryQuickActionSettings.loadAll()
        }
        .onReceive(NotificationCenter.default.publisher(for: .storyModelConfigurationDidChange)) { _ in
            guard isViewActive, isRouteActive else { return }
            handleLiveSettingsDidChange(clearPendingDraft: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: StoryHostPersonaReview.didChange)) { event in
            guard let updated = event.object as? StorySession, updated.id == session.id else { return }
            syncedSession = updated
            guard isViewActive, isRouteActive else { return }
            syncCustomOpeningFromSession(collapseCanonIfCustomPresent: true)
            restoreRecipeForCurrentSession()
            handleLiveSettingsDidChange(clearPendingDraft: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: StoryTavernRegexHost.cardDidChange)) { event in
            guard let updated = event.object as? StorySession, updated.id == session.id else { return }
            syncedSession = updated
            displayRulesPending = true
            guard isViewActive, isRouteActive else { return }
            if displayVariablesTask == nil, tavernLoadTask == nil { rebuildDisplayRegex() }
            handleLiveSettingsDidChange(clearPendingDraft: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: .storyTavernSettingsDidChange)) { _ in
            guard isViewActive, isRouteActive else { return }
            handleLiveSettingsDidChange(clearPendingDraft: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: StoryGlobalVariablesStore.didChangeNotification)
            .receive(on: DispatchQueue.main)) { _ in
            guard isViewActive, isRouteActive else { return }
            displayRulesPending = true
            if displayVariablesTask == nil, tavernLoadTask == nil { rebuildDisplayRegex() }
        }
        .onReceive(NotificationCenter.default.publisher(for: StoryVariableSnapshot.didReplaceNotification)
            .receive(on: DispatchQueue.main)) { event in
            guard let id = event.object as? UUID, id == session.id, tavernLoadTask == nil else { return }
            refreshDisplayVariables(for: id)
        }
        .onChange(of: submitBannerMessage) { newValue in
            if newValue == nil {
                submitBannerRetryTitle = nil
                submitBannerRetryAction = nil
            }
        }
        .onChange(of: isPresentingRequestLog) { presented in
            if presented { isShowingProgressDetails = false }
        }
        .onReceive(StoryAuxiliaryModelNoticeCenter.shared.$queuedFailuresBySession) { failuresBySession in
            let list = failuresBySession[session.id] ?? []
            let ids = Set(list.map(\.id))
            if failedIntents.keys.contains(where: { !ids.contains($0) }) {
                failedIntents = failedIntents.filter { ids.contains($0.key) }
            }
            if queuedFailureCount != list.count {
                queuedFailureCount = list.count
            }
            guard isViewActive,
                  isRouteActive,
                  let failure = list.last,
                  lastShownAuxiliaryFailureID != failure.id else { return }
            lastShownAuxiliaryFailureID = failure.id
            presentAuxiliaryFailureBanner(failure)
        }
    }

    // MARK: - Editorial Masthead

    private var bookMasthead: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 14) {
                StoryLivingSigilView(
                    roleKind: session.roleKind,
                    roleName: effectiveSession.playerName,
                    appearance: appearance,
                    size: dynamicType.isAccessibilitySize ? 38 : 48
                )

                VStack(alignment: .leading, spacing: 5) {
                    Text("《\(session.bookTitle)》")
                        .font(resolvedStyle.bookTitleFont)
                        .foregroundStyle(resolvedStyle.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityAddTraits(.isHeader)

                    HStack(spacing: 6) {
                        roleBadge(session.roleKind)
                        Text(effectiveSession.playerName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(resolvedStyle.foreground)
                            .lineLimit(1)
                        if !turns.isEmpty {
                            Text("· \(turns.count) 幕")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(resolvedStyle.secondary)
                        }
                    }

                    if let forkLabel = Self.forkBadgeLabel(for: session.forkSequence) {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.triangle.branch")
                                .font(.caption2.weight(.semibold))
                                .accessibilityHidden(true)
                            Text(forkLabel)
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(resolvedStyle.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(resolvedStyle.accentSoft, in: Capsule())
                        .accessibilityIdentifier("story.session.forkBadge")
                    }
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("story.session.role")

            if !effectiveSession.activePremise.isEmpty {
                HStack(alignment: .top, spacing: 10) {
                    RoundedRectangle(cornerRadius: 1, style: .continuous)
                        .fill(resolvedStyle.accent.opacity(0.65))
                        .frame(width: 2)
                        .accessibilityHidden(true)
                    Text(effectiveSession.activePremise)
                        .font(.footnote)
                        .lineSpacing(4)
                        .foregroundStyle(resolvedStyle.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !isImmersiveReading {
                // Compact utility pills aligned with V1: style compare / AI director, model status, global preset
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        styleControlPill
                        modelStatusPill
                        globalPresetPill
                        extensionsHubPill
                        Spacer(minLength: 0)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            styleControlPill
                            modelStatusPill
                        }
                        HStack(spacing: 8) {
                            globalPresetPill
                            extensionsHubPill
                        }
                    }
                }
                .transition(.opacity)
            }

            if isRepairingMemory {
                HStack(spacing: 8) {
                    ProgressView()
                        .tint(resolvedStyle.accent)
                        .scaleEffect(0.85)
                    Text(repairingMemorySequence.map { "正在补记第 \($0) 幕本局记忆…" } ?? "正在补记本局记忆…")
                        .font(.caption)
                        .foregroundStyle(resolvedStyle.secondary)
                    Spacer(minLength: 4)
                    Button("取消") {
                        cancelMemoryRepair(showBanner: true)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(resolvedStyle.sealAccent)
                    .accessibilityLabel("取消本次本局记忆补记")
                    .accessibilityIdentifier("story.memory.inlineCancel")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(resolvedStyle.surface.opacity(0.88), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityIdentifier("story.memory.repairingBanner")
            }

            if isForkingSession {
                HStack(spacing: 8) {
                    ProgressView()
                        .tint(resolvedStyle.accent)
                        .scaleEffect(0.85)
                    Text("正在本地创建新分支，当前原路保持不变…")
                        .font(.caption)
                        .foregroundStyle(resolvedStyle.secondary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(resolvedStyle.surface.opacity(0.88), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .accessibilityIdentifier("story.fork.progressBanner")
            }
        }
        .padding(.vertical, 6)
    }

    private var styleControlPill: some View {
        Button {
            isActionFocused = false
            isPresentingStyleSheet = true
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "wand.and.stars")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
                Text(resolvedStyle.shortLabel)
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
            }
            .foregroundStyle(resolvedStyle.accent)
            .padding(.horizontal, 10)
            .padding(.vertical, 5.5)
            .frame(minHeight: 32)
            .background(resolvedStyle.accentSoft.opacity(0.78), in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(resolvedStyle.accent.opacity(0.28), lineWidth: 0.65)
                    .allowsHitTesting(false)
            }
        }
        .buttonStyle(.plain)
        .disabled(isDeletingSession)
        .accessibilityLabel("排版字体与视觉风格，当前 \(resolvedStyle.shortLabel)")
        .accessibilityIdentifier("story.session.styleControl")
    }

    private var modelStatusPill: some View {
        let bySpeaker = hasSpeakerModel
        let isDirect = modelConfig?.directStorySend == true && !bySpeaker
        let isUnconfigured = modelConfig == nil && !bySpeaker
        return Button {
            isActionFocused = false
            isPresentingModelConfig = true
        } label: {
            HStack(spacing: 5) {
                Image(systemName: isUnconfigured ? "key" : (isDirect ? "bolt.fill" : "sparkles"))
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
                Text(bySpeaker ? "按讲者选择模型" : (modelConfig.map { isDirect ? "\($0.model) · 直发" : $0.model } ?? "未配置模型"))
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .foregroundStyle(isUnconfigured ? resolvedStyle.sealAccent : resolvedStyle.accent)
            .padding(.horizontal, 10)
            .padding(.vertical, 5.5)
            .frame(minHeight: 32)
            .background(
                (isUnconfigured ? resolvedStyle.sealSoft.opacity(0.85) : resolvedStyle.accentSoft.opacity(0.78)),
                in: Capsule()
            )
            .overlay {
                Capsule()
                    .strokeBorder(
                        (isUnconfigured ? resolvedStyle.sealAccent : resolvedStyle.accent).opacity(0.28),
                        lineWidth: 0.65
                    )
                    .allowsHitTesting(false)
            }
        }
        .buttonStyle(.plain)
        .disabled(isBusyWithTurn)
        .accessibilityLabel(isUnconfigured ? "配置自带密钥模型接口" : (isDirect ? "管理模型接口，当前已开启直接发送" : "管理已配置的模型接口"))
        .accessibilityIdentifier("story.session.modelConfig")
    }

    private var effectiveGlobalPresetID: String? {
        StoryPresetSelection.active(sessionPresetID: nil, globalID: globalPresetID, disabled: globalPresetDisabled)
    }

    private var effectiveActivePresetID: String? {
        StoryPresetSelection.active(sessionPresetID: effectiveSession.presetID, globalID: globalPresetID, disabled: globalPresetDisabled)
    }

    private func refreshActivePresetName() {
        guard let presetID = effectiveActivePresetID, let store = model.service?.store else {
            activePresetName = nil
            return
        }
        let target = session.id
        Task { @MainActor in
            let version = try? await store.storyPreset(id: presetID)
            guard target == session.id, presetID == effectiveActivePresetID else { return }
            activePresetName = version?.summary.name
        }
    }

    private func refreshHostPermissions() {
        hostPrewarmTask?.cancel()
        guard let service = model.service, isViewActive, isRouteActive else { return }
        let current = effectiveSession
        let preset = effectiveActivePresetID
        hostPrewarmTask = Task { @MainActor in
            guard !Task.isCancelled, session.id == current.id else { return }
            await StoryPersistentWebHostPool.shared.prewarmIfNeeded(session: current, presetID: preset, service: service)
        }
    }

    private func handleLiveSettingsDidChange(clearPendingDraft: Bool) {
        groupRound?.pause()
        refreshHostPermissions()
        refreshModelConfig()
        refreshActivePresetName()
        installedQuickActions = StoryQuickActionSettings.loadAll()
        turnRenderCacheHolder.cache.clear()
        triggerLoadTavernState()
        refreshActionSuggestions()
        refreshSettingsBadgeSnapshot(debounced: true)
        if clearPendingDraft {
            if isPreparingDraft {
                activePrepareID = nil
                prepareTask?.cancel()
                prepareTask = nil
                isPreparingDraft = false
                setSubmitBanner("配置已更改，已停止准备旧请求。请重新发送。")
            }
            discardPreview()
        }
    }


    private var globalPresetPill: some View {
        let hasPreset = activePresetName != nil
        return Button {
            isActionFocused = false
            isPresentingPresetPicker = true
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "slider.horizontal.3")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
                Text(activePresetName.map { "预设 · \($0)" } ?? "切换预设")
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
            }
            .foregroundStyle(hasPreset ? resolvedStyle.accent : resolvedStyle.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5.5)
            .frame(minHeight: 32)
            .background(
                hasPreset ? resolvedStyle.accentSoft.opacity(0.78) : resolvedStyle.subtleSurface.opacity(0.78),
                in: Capsule()
            )
            .overlay {
                Capsule()
                    .strokeBorder(
                        hasPreset ? resolvedStyle.accent.opacity(0.28) : resolvedStyle.edge.opacity(0.55),
                        lineWidth: 0.65
                    )
                    .allowsHitTesting(false)
            }
        }
        .buttonStyle(.plain)
        .disabled(isBusyWithTurn)
        .accessibilityLabel("切换全局叙事预设")
        .accessibilityHint("选择或更换全局叙事预设，下一轮续写立即生效")
        .accessibilityIdentifier("story.session.globalPreset")
    }

    private var extensionsHubPill: some View {
        Button {
            isActionFocused = false
            StoryHaptics.selection()
            isPresentingExtensionsHub = true
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "square.stack.3d.up")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
                Text("扩展与状态")
                    .font(.caption.weight(.medium))
                    .lineLimit(1)
            }
            .foregroundStyle(resolvedStyle.accent)
            .padding(.horizontal, 10)
            .padding(.vertical, 5.5)
            .frame(minHeight: 32)
            .background(resolvedStyle.accentSoft.opacity(0.78), in: Capsule())
            .overlay {
                Capsule()
                    .strokeBorder(resolvedStyle.accent.opacity(0.28), lineWidth: 0.65)
                    .allowsHitTesting(false)
            }
        }
        .buttonStyle(.plain)
        .disabled(isBusyWithTurn)
        .accessibilityLabel("扩展与状态中心")
        .accessibilityIdentifier("story.session.extensionsHub")
    }

    // MARK: - Book-First Opening Reading Section

    private func openingReadingSection(_ prefs: StoryTurnRenderPreferences) -> some View {
        let style = resolvedStyle
        return VStack(alignment: .leading, spacing: 14) {
            if let customOpening = displayedCustomOpening {
                StoryImmersiveOpeningCard(
                    openingText: customOpening,
                    roleName: effectiveSession.roleName,
                    profile: effectiveSession.profile,
                    style: style,
                    showThinkingChain: prefs.showThinking,
                    displayRegexPipeline: displayRegexPipeline.forOpening,
                    openingDepth: turns.count,
                    openingMessageDepth: displayRegexPipeline.hasDisplayDepthFilter ? StoryTavernChatProjection.lastMessageID(in: turns) + 1 : nil,
                    blockRenderEnabled: prefs.renderHTML,
                    interactiveBridgeEnabled: prefs.bridge,
                    branchVariables: branchVariables,
                    canEdit: !isBusyWithTurn,
                    isIllustrating: isIllustratingOpening,
                    onIllustrate: {
                        triggerManualIllustrateOpening(customOpening)
                    },
                    onEdit: {
                        isActionFocused = false
                        StoryHaptics.selection()
                        isPresentingOpeningEditor = true
                    },
                    onBridgeCommand: { request in
                        await handleSTscriptBridgeRequest(request)
                    }
                )
                .environment(\.storyIllustrationSource, StoryIllustrationSource(opening: customOpening,
                    chapterTitle: effectiveSession.profile?.cast?.openingChapter?.title))
            }

            if !effectiveSession.isStandalone {
                canonOpeningCard(style: style)
            } else if displayedCustomOpening == nil, turns.isEmpty {
                Text("从一句台词开始，或点输入框左边的加号，先写一段旁白。")
                    .foregroundStyle(style.secondary).font(.callout)
            }
        }
    }

    private func canonOpeningCard(style: StoryResolvedStyle) -> some View {
        let prose = formattedOpening
        let hasCustomOpening = displayedCustomOpening != nil
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 8) {
                Label("本书原文", systemImage: "book.closed")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(style.secondary)
                Spacer(minLength: 8)
                if !turns.isEmpty || !isOpeningExpanded || hasCustomOpening {
                    Button {
                        if reduceMotion {
                            isOpeningExpanded.toggle()
                        } else {
                            withAnimation(.easeInOut(duration: 0.22)) {
                                isOpeningExpanded.toggle()
                            }
                        }
                    } label: {
                        Text(isOpeningExpanded ? "收起原文" : "展开原文")
                            .font(.caption.weight(.semibold)).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                            .foregroundStyle(style.accent)
                            .padding(.horizontal, 8)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("story.session.toggleOpening")
                }
            }

            if isOpeningExpanded {
                VStack(alignment: .leading, spacing: 14) {
                    if let heading = prose.chapterHeading {
                        VStack(alignment: .center, spacing: 8) {
                            Text(heading)
                                .font(style.chapterHeadingFont)
                                .foregroundStyle(style.foreground)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityAddTraits(.isHeader)

                            HStack(spacing: 8) {
                                Rectangle()
                                    .fill(style.accent.opacity(0.38))
                                    .frame(width: 28, height: 0.75)
                                Circle()
                                    .fill(style.accent.opacity(0.8))
                                    .frame(width: 4, height: 4)
                                Rectangle()
                                    .fill(style.accent.opacity(0.38))
                                    .frame(width: 28, height: 0.75)
                            }
                            .accessibilityHidden(true)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                    }

                    VStack(alignment: .leading, spacing: 13) {
                        ForEach(Array(prose.paragraphs.enumerated()), id: \.offset) { _, paragraph in
                            Text(paragraph)
                                .font(style.proseFont)
                                .lineSpacing(style.proseLineSpacing)
                                .foregroundStyle(style.foreground)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                    }
                }
                .accessibilityIdentifier("story.session.opening")
            } else {
                Text(prose.chapterHeading ?? prose.paragraphs.first ?? session.opening)
                    .font(style.proseFont)
                    .lineSpacing(5)
                    .lineLimit(2)
                    .foregroundStyle(style.secondary)
                    .accessibilityIdentifier("story.session.opening")
            }

        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(style.subtleSurface.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Story Turns Feed

    private func turnsSection(_ prefs: StoryTurnRenderPreferences) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            if isLoadingTurns && turns.isEmpty {
                HStack(spacing: 10) {
                    ProgressView()
                        .tint(appearance.accent)
                    Text("正在恢复本局已保存的剧情…")
                        .font(.subheadline)
                        .foregroundStyle(appearance.secondary)
                    Spacer(minLength: 0)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(appearance.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .accessibilityIdentifier("story.turns.loading")
            }

            if let loadErrorMessage {
                VStack(alignment: .leading, spacing: 10) {
                    Text("未能读取已保存的剧情回合")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                    Text(loadErrorMessage)
                        .font(.footnote)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button {
                        triggerLoadTurns()
                    } label: {
                        Label("重新读取存档", systemImage: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 14)
                            .frame(minHeight: 38)
                    }
                    .buttonStyle(AppControlButtonStyle(
                        foreground: appearance.accent,
                        surface: appearance.accentSoft,
                        border: appearance.accent.opacity(0.28),
                        cornerRadius: 12
                    ))
                    .accessibilityIdentifier("story.turns.retry")
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(appearance.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(appearance.sealAccent.opacity(0.45), lineWidth: 0.75)
                        .allowsHitTesting(false)
                }
                .accessibilityIdentifier("story.turns.error")
            }

            if !turns.isEmpty {
                let depths = displayRegexPipeline.hasDisplayDepthFilter ? StoryRegexPipeline.visibleMessageDepths(in: turns) : nil
                StoryTheaterTurnsSectionView(turns: turns, appearance: appearance, expanded: $expandedTurnIDs,
                                            topInset: isFloatingStatusBarVisible ? (dynamicType.isAccessibilitySize ? 108 : 84) : 12,
                                            onRowAppear: { turn in
                    if hasRestoredInitialAnchor && anchorSettleTask == nil && locatedTurnID == nil {
                        persistLastAnchor(turn.id.uuidString)
                    }
                }, foldedAction: { turn in
                    displayRegexPipeline.foldedPlayerText(turn,
                        depth: max(0, (turns.last?.sequence ?? turn.sequence) - turn.sequence),
                        visibleMessageDepth: depths?[turn.sequence].action)
                }, row: { turn in turnRow(turn, prefs: prefs, messageDepth: depths?[turn.sequence]) })
                .id(session.id)
                .accessibilityIdentifier("story.turns.list")
            }

            if isGeneratingRemote {
                StoryStreamingDraftCard(
                    store: streamingHolder.store,
                    roleName: effectiveSession.playerName,
                    style: resolvedStyle,
                    showThinkingChain: prefs.showThinking
                )
                .transition(.opacity)
            }
        }
    }

    private func turnRow(_ turn: StoryTurn, prefs: StoryTurnRenderPreferences, messageDepth: StoryRegexPipeline.MessageDepth?) -> some View {
        let remoteModel = turn.modelName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let isRemoteModel = (remoteModel?.isEmpty == false)
        let depth = max(0, (turns.last?.sequence ?? turn.sequence) - turn.sequence)
        let authorRegex = displayRegexPipeline.forHistory(turn)
        let cached = turnRenderCacheHolder.cache.render(
            turnID: turn.id,
            narration: turn.narration,
            depth: depth,
            messageDepth: messageDepth?.narration,
            playerText: turn.isSystem ? nil : turn.userText,
            playerDepth: messageDepth?.action,
            pipeline: authorRegex,
            regexFingerprint: displayRegexFingerprint
        )
        let thinkingSplit = cached.thinkingSplit
        let proseNarration = cached.proseNarration
        let isMemoryPending = pendingMemoryTurnIDs.contains(turn.id)
        let style = resolvedStyle
        let latestFloor = max(turns.count, turns.last?.sequence ?? turns.count)
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text("第 \(turn.sequence) 幕")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(style.accent)
                StoryCommitRule(active: justCommittedID == turn.id || locatedTurnID == turn.id, style: style)
            }
            .padding(.vertical, 4)
            .accessibilityAddTraits(.isHeader)

            if let userText = turn.userText {
                let actor = turn.playerName ?? effectiveSession.playerName
                let byline = turn.isSystem ? "本地注释" : (turn.messageKind == .ooc ? "\(actor) · 场外" : actor)
                let displayed = cached.displayedPlayerText ?? userText
                if displayed.contains(where: { !$0.isWhitespace }) {
                    playerActionBlock(text: displayed, subtitle: byline)
                        .accessibilityIdentifier("story.turn.action.\(turn.sequence)")
                } else if turn.assistantText == nil, userText.contains(where: { !$0.isWhitespace }) {
                    Label("\(byline) · 显示正则已隐藏这条行动", systemImage: "eye.slash")
                        .font(.caption).foregroundStyle(style.secondary)
                }
            }

            if fateDiceShowBadge, let diceBadge = fateDiceBadgesByTurnID[turn.id] {
                Text(diceBadge)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(style.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(style.accentSoft.opacity(0.88), in: Capsule())
                    .accessibilityIdentifier("story.turn.fateDice.\(turn.sequence)")
            }

            if turn.isSystem || turn.assistantText == nil {
                if let text = turn.assistantText {
                    DisclosureGroup("本地注释 · 未发送给模型") {
                        Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }.font(.callout).foregroundStyle(style.secondary)
                }
                turnFooterActionRow(turn: turn, isLatest: turn.id == turns.last?.id, style: style)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        HStack(spacing: 4) {
                            Image(systemName: isRemoteModel ? "sparkles" : "archivebox")
                                .font(.system(size: 10, weight: .semibold))
                                .accessibilityHidden(true)
                            let artist = turn.speakerName ?? (isRemoteModel ? "AI 演绎" : "历史离线记录")
                            Text(isRemoteModel ? "\(artist) · \(remoteModel ?? "")" : artist)
                                .font(.caption2.weight(.medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(style.secondary)
                        Spacer(minLength: 4)
                        stateButton(turn)
                        Button { tracingTurn = turn } label: {
                            Image(systemName: "text.magnifyingglass").frame(minWidth: 36, minHeight: 36)
                        }.accessibilityLabel("查看原文与正则处理过程")
                            .accessibilityIdentifier("story.turn.regexTrace.\(turn.sequence)")
                        StoryTurnSpeechButton(turn: turn, session: effectiveSession, text: proseNarration)
                        if isMemoryPending {
                            Button {
                                openMemorySheet(highlighting: turn.id)
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: "clock.arrow.circlepath")
                                        .font(.caption2.weight(.semibold))
                                        .accessibilityHidden(true)
                                    Text(isRepairingMemory && repairingMemorySequence == turn.sequence ? "补记中" : "待补记")
                                        .font(.caption2.weight(.semibold))
                                }
                                .foregroundStyle(style.sealAccent)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .frame(minHeight: 28)
                                .background(style.sealSoft, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .disabled(isDeletingSession)
                            .accessibilityLabel("第 \(turn.sequence) 幕正文已保存，本局记忆待补记")
                            .accessibilityHint("点按查看待补记项并选择是否预览后补记")
                            .accessibilityIdentifier("story.turn.memoryPending.\(turn.sequence)")
                        }
                    }

                    if let thinking = thinkingSplit.thinking, !thinking.isEmpty {
                        StoryThinkingChainCard(
                            thinking: thinking,
                            isStreaming: false,
                            defaultExpanded: prefs.showThinking,
                            style: style,
                            toggleAccessibilityID: "story.turn.thinking.\(turn.sequence)",
                            presetPanel: StoryPresetThoughtPanel(
                                source: turn.narration, pipeline: authorRegex, depth: depth,
                                messageDepth: messageDepth?.narration, sequence: turn.sequence,
                                latestFloor: latestFloor, floorLimit: prefs.floor, style: style,
                                enabled: prefs.renderHTML,
                                interactive: prefs.bridge && !effectiveSession.heardTurn(turn).isHearingProjection,
                                variables: branchVariables,
                                onBridgeCommand: { request in await handleSTscriptBridgeRequest(request) })
                        )
                    }

                    StoryTurnNarrationContentView(
                        renderedNarration: proseNarration,
                        turnSequence: turn.sequence,
                        latestFloor: latestFloor,
                        style: style,
                        blockRenderEnabled: prefs.renderHTML,
                        floorLimit: prefs.floor,
                        interactiveBridgeEnabled: prefs.bridge,
                        immersiveTemplateEnabled: prefs.template,
                        immersiveTemplateHTML: prefs.html,
                        immersiveTemplatePattern: prefs.pattern,
                        branchVariables: branchVariables,
                        precomputedSegments: cached.segments,
                        precomputedHasStructuredSegment: cached.hasStructuredSegment,
                        onBridgeCommand: { request in
                            await handleSTscriptBridgeRequest(request)
                        }
                    )
                    .environment(\.storyIllustrationSource, StoryIllustrationSource(turn: turn))
                    turnFooterActionRow(turn: turn, isLatest: turn.id == turns.last?.id, style: style)
                }
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityIdentifier("story.turn.narration.\(turn.sequence)")
            }
        }
    }

    private func toggleBranchVariablesInspector() {
        let apply = {
            if !isBranchVariablesExpanded {
                isBranchVariablesExpanded = true
                isVariablesExpanded = true
            } else {
                isVariablesExpanded.toggle()
            }
        }
        if reduceMotion {
            apply()
        } else {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                apply()
            }
        }
    }

    private func stateButton(_ turn: StoryTurn) -> some View {
        Button { stateTurn = turn } label: {
            Image(systemName: "list.bullet.rectangle").frame(minWidth: 36, minHeight: 36)
        }
        .accessibilityLabel("行动选项与楼层变量")
        .accessibilityIdentifier("story.turn.state.\(turn.sequence)")
    }

    private func turnFooterActionRow(turn: StoryTurn, isLatest: Bool, style: StoryResolvedStyle) -> some View {
        let hasSwipes = isLatest && swipeTurnSequence == turn.sequence && swipeCandidates.count > 1
        let buttonsCluster = HStack(spacing: 8) {
            if !turn.isSystem && turn.assistantText == nil { stateButton(turn) }
            if turn.canContinueReply {
                Button {
                    triggerManualIllustrate(turn)
                } label: {
                    HStack(spacing: 4) {
                        if illustratingTurnID == turn.id {
                            ProgressView()
                                .tint(style.accent)
                                .scaleEffect(0.65)
                        } else {
                            Image(systemName: StorySafeSymbol.resolved("photo.on.rectangle.angled", fallback: "photo"))
                                .font(.system(size: 10, weight: .semibold))
                                .accessibilityHidden(true)
                        }
                        Text(illustratingTurnID == turn.id ? "配图中…" : "为此幕配图")
                            .font(.caption2.weight(.medium))
                    }
                    .foregroundStyle(style.accent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .frame(minHeight: 28)
                    .background(style.accentSoft.opacity(0.75), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isBusyWithTurn || isRegeneratingTurn || isDeletingSession || illustratingTurnID != nil)
                .accessibilityIdentifier("story.turn.illustrate.\(turn.sequence)")

                if isLatest {
                    Button {
                        triggerSwipeRegenerate(turn)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 10, weight: .semibold))
                                .accessibilityHidden(true)
                            Text(isRegeneratingTurn ? "重摇中…" : "重新生成")
                                .font(.caption2.weight(.medium))
                        }
                        .foregroundStyle(style.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .frame(minHeight: 28)
                        .background(style.subtleSurface.opacity(0.65), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusyWithTurn || isRegeneratingTurn || isDeletingSession)
                    .accessibilityIdentifier("story.turn.regenerate.\(turn.sequence)")
                }
            }

            Button {
                editingTurn = turn
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "pencil")
                        .font(.system(size: 10, weight: .semibold))
                        .accessibilityHidden(true)
                    Text("编辑")
                        .font(.caption2.weight(.medium))
                }
                .foregroundStyle(style.secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .frame(minHeight: 28)
                .background(style.subtleSurface.opacity(0.65), in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(isBusyWithTurn || isRegeneratingTurn || isDeletingSession)
            .accessibilityIdentifier("story.turn.edit.\(turn.sequence)")
        }

        let swipeCluster = Group {
            if hasSwipes {
                HStack(spacing: 4) {
                    Button {
                        switchSwipeCandidate(for: turn, delta: -1)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.caption2.weight(.semibold))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .disabled(swipeActiveIndex <= 0 || isBusyWithTurn || isRegeneratingTurn)
                    .accessibilityLabel("上一候选版本")

                    Button { creativeSheet = .compare } label: {
                        Text("\(swipeActiveIndex + 1)/\(swipeCandidates.count)")
                            .font(.caption2.weight(.medium).monospacedDigit())
                            .foregroundStyle(style.secondary)
                    }
                    .accessibilityLabel("对照候选结果")
                    .disabled(isBusyWithTurn)

                    Button {
                        switchSwipeCandidate(for: turn, delta: 1)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.plain)
                    .disabled(swipeActiveIndex >= swipeCandidates.count - 1 || isBusyWithTurn || isRegeneratingTurn)
                    .accessibilityLabel("下一候选版本")
                }
                .foregroundStyle(style.accent)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(style.subtleSurface.opacity(0.75), in: Capsule())
            }
        }

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                swipeCluster
                Spacer(minLength: 4)
                buttonsCluster
            }
            VStack(alignment: .trailing, spacing: 6) {
                if hasSwipes {
                    HStack {
                        swipeCluster
                        Spacer(minLength: 0)
                    }
                }
                buttonsCluster
            }
        }
        .padding(.top, 4)
    }

    private func triggerManualIllustrate(_ turn: StoryTurn) {
        guard !isBusyWithTurn, !isRegeneratingTurn else { return }
        enqueueDirector(turn: turn, draft: nil, hook: nil)
    }

    private func enqueueDirector(turn: StoryTurn, draft: StoryGenerationDraft?, hook: Task<Void, Never>?) {
        guard isViewActive, isRouteActive, activeDirectorTarget != turn.id,
              !directorQueue.contains(where: { $0.turnID == turn.id }) else { return }
        if let draft, let reason = StoryIllustrationDirector.skipReason(for: draft) {
            StoryDirectorActivity.shared.recordSkip(reason, sessionID: session.id)
            return
        }
        directorQueue.append(.init(sessionID: session.id, turnID: turn.id, draft: draft, hook: hook))
        startNextDirectorJob()
    }

    private func startNextDirectorJob() {
        guard directorTask == nil, !directorQueue.isEmpty, isViewActive, isRouteActive,
              let service = model.service else { return }
        let job = directorQueue.removeFirst()
        let runID = UUID()
        directorRunID = runID
        activeDirectorTarget = job.turnID
        directorTask = Task { @MainActor in
            let token = StoryActiveRequestLifecycle.shared.begin(reason: "story.director.turn")
            defer {
                StoryActiveRequestLifecycle.shared.end(token)
                if directorRunID == runID {
                    activeDirectorTarget = nil
                    illustratingTurnID = nil
                    directorTask = nil
                    startNextDirectorJob()
                }
            }
            await job.hook?.value
            guard !Task.isCancelled, directorRunID == runID, isViewActive, isRouteActive,
                  session.id == job.sessionID, let turn = turns.first(where: { $0.id == job.turnID }) else { return }
            guard StoryIllustrationDirector.canIllustrateProse(turn.narration) else {
                StoryDirectorActivity.shared.recordSkip("已有插图或没有可配图段落", sessionID: job.sessionID)
                return
            }
            illustratingTurnID = turn.id
            do {
                let updated: StoryTurn
                if let draft = job.draft {
                    // The domain rechecks the saved turn and its recall lock before making a request.
                    guard let result = try await StoryIllustrationDirector.run(draft: draft, turn: turn, service: service) else {
                        guard !Task.isCancelled, directorRunID == runID else { return }
                        let reason = StoryIllustrationDirector.skipReason(for: draft) ?? "本幕已锁定或已无可配图段落"
                        StoryDirectorActivity.shared.recordSkip(reason, sessionID: job.sessionID)
                        return
                    }
                    updated = result
                } else {
                    updated = try await StoryIllustrationDirector.runManual(session: effectiveSession, turn: turn, service: service)
                }
                guard !Task.isCancelled, directorRunID == runID, isViewActive, isRouteActive,
                      session.id == job.sessionID, turns.contains(where: { $0.id == turn.id }) else { return }
                guard turns.contains(turn) else { triggerLoadTurns(); return }
                applyHookUpdatedTurns([updated], basedOn: [turn])
                hostLiveState.publish(sessionID: job.sessionID, original: turn, updated: updated)
                if job.draft == nil {
                    StoryHaptics.success()
                    setSubmitBanner("第 \(turn.sequence) 幕已插入插图卡片。")
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, directorRunID == runID, isViewActive, isRouteActive,
                      session.id == job.sessionID, turns.contains(where: { $0.id == turn.id }) else { return }
                let reason = (error as? StoryIllustrationDirector.Failure)?.errorDescription ?? StoryAuxiliaryModelFailure.safeMessage(for: error)
                StoryDirectorActivity.shared.recordSkip(reason, sessionID: job.sessionID)
                guard !isBusyWithTurn, submitBannerRetryAction == nil else { return }
                setSubmitBanner("第 \(turn.sequence) 幕配图未完成：\(reason)", retryTitle: "重试配图") { triggerManualIllustrate(turn) }
            }
        }
    }

    private func triggerAutoIllustrateOpeningIfNeeded(_ openingText: String) {
        guard !effectiveSession.isPureTavern else { return }
        guard isViewActive,
              isRouteActive,
              hasLoadedTurns,
              turns.isEmpty,
              !isBusyWithTurn,
              !isIllustratingOpening,
              StoryInlineImageGuidance.mode() == .directorAPI,
              StoryInlineImageGuidance.autoIllustrate(),
              (try? StoryImageModelVault.load()) != nil,
              StoryIllustrationDirector.hasConfiguredModel(),
              StoryIllustrationDirector.canIllustrateProse(openingText) else {
            return
        }
        runOpeningIllustration(openingText, automatic: true)
    }

    private func triggerManualIllustrateOpening(_ openingText: String) {
        runOpeningIllustration(openingText, automatic: false)
    }

    private func runOpeningIllustration(_ openingText: String, automatic: Bool) {
        guard !isBusyWithTurn, directorTask == nil, !isIllustratingOpening, turns.isEmpty,
              isViewActive, isRouteActive, displayedCustomOpening == openingText,
              let service = model.service else { return }
        let signature = "\(session.id.uuidString):\(openingText.count):\(openingText.prefix(64)):\(openingText.suffix(64))"
        if automatic, !autoIllustratedOpeningSignatures.insert(signature).inserted { return }
        let currentSession = effectiveSession
        let targetSessionID = session.id
        let runID = UUID()
        directorRunID = runID
        isIllustratingOpening = true
        if !automatic { clearSubmitBanner() }
        directorTask = Task { @MainActor in
            let lifecycleToken = StoryActiveRequestLifecycle.shared.begin(reason: automatic ? "story.director.opening.auto" : "story.director.opening")
            var saved = false
            defer {
                StoryActiveRequestLifecycle.shared.end(lifecycleToken)
                if directorRunID == runID {
                    if !saved { autoIllustratedOpeningSignatures.remove(signature) }
                    isIllustratingOpening = false
                    directorTask = nil
                    startNextDirectorJob()
                }
            }
            do {
                let result = try await StoryIllustrationDirector.runForProse(
                    openingText,
                    session: currentSession,
                    service: service
                )
                guard !Task.isCancelled,
                      directorRunID == runID,
                      isViewActive,
                      isRouteActive,
                      !isPreparingDraft,
                      !isGeneratingRemote,
                      turns.isEmpty,
                      session.id == targetSessionID else { return }
                guard displayedCustomOpening == openingText else { return }
                let updatedSession = try await service.updateStoryOpening(
                    sessionID: targetSessionID,
                    customOpening: result.text
                )
                saved = true
                guard !Task.isCancelled,
                      directorRunID == runID,
                      isViewActive,
                      isRouteActive,
                      session.id == targetSessionID else { return }
                syncedSession = updatedSession
                activeCustomOpening = Self.normalizedOptionalText(updatedSession.customOpening)
                hasSyncedCustomOpening = true
                if !automatic {
                    StoryHaptics.success()
                    submitBannerMessage = "已为序幕在对应段落下方插入 \(result.prompts.count) 张插图卡片。"
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled,
                      directorRunID == runID,
                      isViewActive,
                      isRouteActive,
                      session.id == targetSessionID else { return }
                setSubmitBanner(
                    "导演模型为序幕配图失败：\(StoryAuxiliaryModelFailure.safeMessage(for: error))",
                    retryTitle: "重试配图",
                    retryAction: { triggerManualIllustrateOpening(openingText) }
                )
            }
        }
    }

    private func saveEditedTurn(_ turn: StoryTurn, action: String, narration: String) async {
        guard let service = model.service, !isBusyWithTurn else { return }
        let target = session.id
        do {
            let lastID = StoryTavernChatProjection.lastMessageID(in: turns)
            let authorRegex = displayRegexPipeline.forHistory(turn)
            func edited(_ original: String?, _ text: String, isUser: Bool) -> String? {
                guard let original, !text.utf8.elementsEqual(original.utf8) else { return nil }
                guard let index = StoryTavernChatProjection.messageID(for: turn.id, in: turns, isUser: isUser) else { return text }
                return authorRegex.editedSource(text, placement: isUser ? .action : .narration,
                    depth: max(0, (turns.last?.sequence ?? turn.sequence) - turn.sequence), visibleMessageDepth: lastID - index)
            }
            let changedAction = edited(turn.userText, action, isUser: true)
            let changedReply = edited(turn.assistantText, narration, isUser: false)
            guard changedAction != nil || changedReply != nil else { return }
            let updated = try await service.editStoryTurn(
                sessionID: target, turnID: turn.id,
                action: changedAction, narration: changedReply, expected: turn
            )
            guard isViewActive, isRouteActive, session.id == target else { return }
            guard let idx = turns.firstIndex(of: turn) else { triggerLoadTurns(); return }
            turns[idx] = updated
            hostLiveState.publish(sessionID: target, original: turn, updated: updated)
            refreshAfterHistoryChange()
            for isUser in [true, false] where (isUser ? updated.action != turn.action : updated.narration != turn.narration) {
                if let index = StoryTavernChatProjection.messageID(for: turn.id, in: projectedChatTurns, isUser: isUser) {
                    StoryPersistentWebHostPool.shared.broadcastHostEvent(
                        sessionID: target, eventName: "message_edited",
                        payloadJSON: "\(index)", turns: turns, session: effectiveSession)
                }
            }
            StoryHaptics.success()
        } catch {
            guard isViewActive, session.id == target else { return }
            if error as? StoryTurnError == .staleCount { triggerLoadTurns() }
            submitBannerMessage = "保存编辑失败：\(error.localizedDescription)"
        }
    }

    private func refreshAfterHistoryChange() {
        postReplyHookID = UUID()
        postReplyHookTask?.cancel()
        postReplyHookTask = nil
        refreshSwipeCandidates()
        refreshStateAnchorAndShifts()
        triggerLoadTavernState()
        refreshActionSuggestions()
        triggerLoadPendingMemory()
        refreshSettingsBadgeSnapshot(debounced: true)
    }

    private func refreshSwipeCandidates() {
        candidateLoadTask?.cancel()
        swipeCandidates = []
        swipeTurnSequence = nil
        swipeActiveIndex = 0
        guard let service = model.service, let tip = turns.last, tip.canContinueReply else { return }
        let target = session.id
        candidateLoadTask = Task { @MainActor in
            defer { if !Task.isCancelled, session.id == target { candidateLoadTask = nil } }
            do {
                let choices = try await service.store.storyReplyCandidates(sessionID: target, expected: tip)
                guard !Task.isCancelled, isViewActive, isRouteActive, session.id == target,
                      turns.last == tip, let index = choices.firstIndex(where: \.selected) else { return }
                swipeCandidates = choices
                swipeTurnSequence = tip.sequence
                swipeActiveIndex = index
            } catch {
                guard !Task.isCancelled, session.id == target, turns.last == tip else { return }
                submitBannerMessage = "暂时无法读取候选版本，当前正文仍可阅读。"
            }
        }
    }

    private func triggerSwipeRegenerate(_ turn: StoryTurn) {
        guard !isBusyWithTurn, turn == turns.last, turn.canContinueReply else { return }
        triggerPrepareRemoteGeneration(generationType: .regenerate, replacingTurnID: turn.id)
    }

    private func switchSwipeCandidate(for turn: StoryTurn, delta: Int) {
        let next = swipeActiveIndex + delta
        guard turn == turns.last, swipeTurnSequence == turn.sequence, swipeCandidates.indices.contains(next) else { return }
        selectReply(swipeCandidates[next].id)
    }

    private func selectReply(_ ordinal: Int) {
        guard !isBusyWithTurn, let service = model.service, let tip = turns.last,
              swipeTurnSequence == tip.sequence,
              swipeCandidates.contains(where: { $0.id == ordinal && !$0.selected }) else { return }
        let target = session.id
        isRegeneratingTurn = true
        localTurnTask = Task { @MainActor in
            defer {
                if !Task.isCancelled, session.id == target {
                    localTurnTask = nil
                    isRegeneratingTurn = false
                }
            }
            do {
                let result = try await service.selectStoryReply(ordinal, sessionID: target, expected: tip)
                guard !Task.isCancelled, isViewActive, isRouteActive, session.id == target else { return }
                guard turns.last == tip else { triggerLoadTurns(); return }
                let scopeChanged = effectiveSession.hearingScopeKey(in: [tip]) != effectiveSession.hearingScopeKey(in: [result])
                if scopeChanged { StoryPersistentWebHostPool.shared.hearingDidChange(sessionID: target) }
                turns[turns.count - 1] = result
                fateDiceBadgesByTurnID[tip.id] = nil
                refreshAfterHistoryChange()
                StoryHaptics.selection()
                if scopeChanged { triggerChatChangedHooksIfNeeded() }
                if let index = StoryTavernChatProjection.messageID(for: result.id, in: projectedChatTurns, isUser: false) {
                    StoryPersistentWebHostPool.shared.broadcastHostEvent(
                        sessionID: target, eventName: "message_swiped", payloadJSON: "\(index)",
                        turns: turns, session: effectiveSession)
                }
            } catch {
                guard !Task.isCancelled, session.id == target else { return }
                if error as? StoryTurnError == .staleCount { triggerLoadTurns() }
                submitBannerMessage = "切换候选版本失败：\(error.localizedDescription)"
            }
        }
    }

    private func forkAnchorActionRow(afterSequence: Int, style: StoryResolvedStyle) -> some View {
        VStack(spacing: 8) {
            Rectangle()
                .fill(style.edge.opacity(0.45))
                .frame(height: 0.5)
                .accessibilityHidden(true)

            HStack {
                Spacer(minLength: 0)
                Button {
                    requestForkStory(afterSequence: afterSequence)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.caption2.weight(.semibold))
                            .accessibilityHidden(true)
                        Text("从此处另走一路")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(canForkStory ? style.accent : style.secondary.opacity(0.45))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .frame(minHeight: 30)
                    .background(
                        (canForkStory ? style.accentSoft.opacity(0.7) : style.subtleSurface.opacity(0.5)),
                        in: Capsule()
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canForkStory)
                .accessibilityLabel(afterSequence == 0 ? "从开篇后另走一路" : "从第 \(afterSequence) 幕后另走一路")
                .accessibilityHint("保留当前原路不变，在本地创建新分支并切入")
                .accessibilityIdentifier(afterSequence == 0 ? "story.fork.opening" : "story.fork.turn.\(afterSequence)")
            }
        }
        .padding(.top, 4)
    }
    private func playerActionBlock(text: String, subtitle: String) -> some View {
        let style = resolvedStyle
        let cornerRadius = max(10, style.cardCornerRadius - 4)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "pencil.line")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(style.accent)
                    .accessibilityHidden(true)
                Text(subtitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(style.accent)
                Spacer(minLength: 4)
                Text("你的行动")
                    .font(.caption2)
                    .foregroundStyle(style.secondary.opacity(0.75))
            }
            Text(text)
                .font(style.proseFont)
                .lineSpacing(5)
                .foregroundStyle(style.foreground.opacity(0.95))
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .background(style.accentSoft.opacity(0.26), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(alignment: .leading) {
            Capsule()
                .fill(style.accent)
                .frame(width: 2)
                .padding(.vertical, 6)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }

    private func immersiveFloatingDock(style: StoryResolvedStyle) -> some View {
        VStack(spacing: 10) {
            if externalErrorMessage != nil || submitBannerMessage != nil || recoveredPartialProse != nil || queuedFailureCount > 0 || isPreparingDraft || isGeneratingRemote || directorTask != nil {
                progressStrip(style: style)
                    .padding(.horizontal, LibraryAppearance.horizontalInset)
            }

            HStack(spacing: 10) {
                if isGeneratingRemote {
                    Button {
                        cancelRemoteGeneration(showBanner: true)
                    } label: {
                        Label("取消生成", systemImage: "stop.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(style.sealAccent)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .frame(minHeight: LibraryAppearance.minimumControlHeight)
                            .background(style.surface.opacity(0.95), in: Capsule())
                            .overlay {
                                Capsule()
                                    .strokeBorder(style.sealAccent.opacity(0.45), lineWidth: 0.9)
                                    .allowsHitTesting(false)
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("story.immersive.cancel")
                } else {
                    Button {
                        exitImmersiveAndCompose()
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "pencil.and.outline")
                                .font(.subheadline.weight(.semibold))
                                .accessibilityHidden(true)
                            StoryImmersiveComposeButtonLabel(draftStore: actionDraftHolder.store)
                        }
                        .foregroundStyle(primaryButtonForeground)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .frame(minHeight: LibraryAppearance.minimumControlHeight)
                        .background(style.accent, in: Capsule())
                        .shadow(color: style.accent.opacity(style.isDark ? 0.34 : 0.22), radius: 12, x: 0, y: 4)
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusyWithTurn)
                    .accessibilityLabel("展开底部行动输入栏并继续输入")
                    .accessibilityIdentifier("story.immersive.compose")
                }
            }
        }
        .padding(.bottom, 14)
    }

    private func toggleImmersiveReading() {
        StoryHaptics.selection()
        isActionFocused = false
        if reduceMotion {
            isImmersiveReading.toggle()
            isImmersiveChromeVisible = false
        } else {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.9)) {
                isImmersiveReading.toggle()
                isImmersiveChromeVisible = false
            }
        }
    }

    private func exitImmersiveAndCompose() {
        StoryHaptics.selection()
        if reduceMotion {
            isImmersiveReading = false
            isImmersiveChromeVisible = false
        } else {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.9)) {
                isImmersiveReading = false
                isImmersiveChromeVisible = false
            }
        }
        Task { @MainActor in
            await Task.yield()
            if isViewActive && isRouteActive && !isImmersiveReading && !isBusyWithTurn {
                isActionFocused = true
            }
        }
    }

    private func focusComposerForDraftEdit() {
        if isImmersiveReading {
            exitImmersiveAndCompose()
        } else if !isBusyWithTurn {
            isActionFocused = true
        }
    }

    private func clearBlockedSuggestion() {
        blockedSuggestionChoice = nil
        blockedSuggestionScope = nil
    }

    private func refreshActionSuggestions() {
        guard actionPresentation != .hidden, let expected = expectedActionSuggestionScope else {
            currentSuggestions = []
            currentSuggestionTips = nil
            currentSuggestionScope = nil
            clearBlockedSuggestion()
            return
        }
        let rawChoices: [String]
        let extractedTips: String?
        var character = effectiveSession.characterName
        if case let .reply(lastTurn) = StoryActionSuggestions.source(in: turns) {
            let messageDepth = StoryRegexPipeline.visibleMessageDepths(in: turns)[lastTurn.sequence]
            let cached = turnRenderCacheHolder.cache.render(
                turnID: lastTurn.id,
                narration: lastTurn.narration,
                depth: max(0, turns.count - lastTurn.sequence),
                messageDepth: messageDepth.narration,
                playerText: lastTurn.isSystem ? nil : lastTurn.userText,
                playerDepth: messageDepth.action,
                pipeline: displayRegexPipeline.forHistory(lastTurn),
                regexFingerprint: displayRegexFingerprint
            )
            character = lastTurn.speakerName ?? character
            if !actionPresentation.showsNative(in: cached.renderedNarration, rendersWeb: displayWebPanels, allowsInteractions: shareInlineChat) {
                rawChoices = []
                extractedTips = nil
            } else if !cached.smallBlock.choices.isEmpty {
                rawChoices = cached.smallBlock.choices
                extractedTips = cached.smallBlock.tips
            } else {
                let original = StoryActionSuggestions.extractSmallBlock(from: cached.thinkingSplit.prose)
                rawChoices = original.choices.isEmpty
                    ? StoryActionSuggestions.choices(for: cached.thinkingSplit.prose, player: effectiveSession.playerName)
                    : original.choices
                extractedTips = original.tips
            }
        } else if let customOpening = displayedCustomOpening {
            let split = StoryThinkingExtractor.extract(from: customOpening, allowUnclosed: false)
            let displayed = displayRegexPipeline.forOpening.displayText(split.prose, depth: turns.count,
                visibleMessageDepth: StoryTavernChatProjection.lastMessageID(in: turns) + 1)
            if !actionPresentation.showsNative(in: displayed, rendersWeb: displayWebPanels, allowsInteractions: shareInlineChat) {
                rawChoices = []
                extractedTips = nil
            } else {
                let smallBlock = StoryActionSuggestions.extractSmallBlock(from: displayed)
                let source = smallBlock.choices.isEmpty ? StoryActionSuggestions.extractSmallBlock(from: split.prose) : smallBlock
                rawChoices = source.choices.isEmpty ? StoryActionSuggestions.openingChoices(for: effectiveSession) : source.choices
                extractedTips = source.tips
            }
        } else {
            rawChoices = StoryActionSuggestions.openingChoices(for: effectiveSession)
            extractedTips = nil
        }
        let extracted = StoryActionSuggestions.personalized(rawChoices, player: effectiveSession.playerName, character: character)
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        currentSuggestions = extracted
        currentSuggestionTips = extractedTips
        currentSuggestionScope = expected
        if blockedSuggestionScope != expected
            || blockedSuggestionChoice.map({ !extracted.contains($0) }) == true {
            clearBlockedSuggestion()
        }
    }

    private func handleSuggestionSelected(_ choice: String, scope: ActionSuggestionScope) {
        guard isViewActive,
              isRouteActive,
              !isBusyWithTurn,
              !isGeneratingRemote,
              scope == expectedActionSuggestionScope,
              currentSuggestionScope == scope,
              currentSuggestions.contains(choice) else { return }

        applySuggestionDecision(
            StoryDraftChoiceEdit.decide(draft: actionDraftHolder.store.text, choice: choice, appendConfirmed: false),
            choice: choice,
            scope: scope
        )
    }

    private func appendSuggestionToDraft(_ choice: String, scope: ActionSuggestionScope) {
        guard isViewActive,
              isRouteActive,
              !isBusyWithTurn,
              !isGeneratingRemote,
              scope == expectedActionSuggestionScope,
              currentSuggestionScope == scope,
              currentSuggestions.contains(choice),
              blockedSuggestionChoice == choice,
              blockedSuggestionScope == scope else { return }

        applySuggestionDecision(
            StoryDraftChoiceEdit.decide(draft: actionDraftHolder.store.text, choice: choice, appendConfirmed: true),
            choice: choice,
            scope: scope
        )
    }

    private func applySuggestionDecision(
        _ decision: StoryDraftChoiceEdit,
        choice: String,
        scope: ActionSuggestionScope
    ) {
        switch decision {
        case .fill(let updatedDraft):
            StoryHaptics.selection()
            clearBlockedSuggestion()
            actionDraftHolder.store.text = updatedDraft
            focusComposerForDraftEdit()
        case .focus:
            StoryHaptics.selection()
            clearBlockedSuggestion()
            focusComposerForDraftEdit()
        case .offerAppend:
            StoryHaptics.selection()
            blockedSuggestionChoice = choice
            blockedSuggestionScope = scope
        case .ignore:
            clearBlockedSuggestion()
        }
    }

    private var footerActionsRow: some View {
        backToHubButton
            .padding(.top, 4)
    }

    private var backToHubButton: some View {
        let style = resolvedStyle
        return Button {
            isActionFocused = false
            onBackToHub()
        } label: {
            Text("返回故事列表")
                .font(.subheadline.weight(.medium)).foregroundStyle(style.secondary)
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(style.subtleSurface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(style.edge, lineWidth: 0.5).allowsHitTesting(false)
                }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("story.session.backToHub")
    }

    // MARK: - Clean Single-Track Action Composer

    private func statusBanners(style: StoryResolvedStyle) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let externalErrorMessage {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(style.sealAccent)
                        .accessibilityHidden(true)
                    Text("未能删除本局故事：\(externalErrorMessage)")
                        .font(.caption)
                        .foregroundStyle(style.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button {
                        onDismissExternalError()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(style.secondary)
                            .frame(minWidth: 28, minHeight: 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭删除错误提示")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(style.sealSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .background(style.surface.opacity(0.96), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(style.sealAccent.opacity(0.32), lineWidth: 0.7)
                        .allowsHitTesting(false)
                }
                .accessibilityIdentifier("story.session.deleteError")
            }

            if let submitBannerMessage {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .font(.caption)
                        .foregroundStyle(style.sealAccent)
                        .accessibilityHidden(true)
                    Text(submitBannerMessage)
                        .font(.caption)
                        .foregroundStyle(style.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if let retryTitle = submitBannerRetryTitle, let retryAction = submitBannerRetryAction {
                        Button {
                            StoryHaptics.selection()
                            isShowingProgressDetails = false
                            clearSubmitBanner()
                            retryAction()
                        } label: {
                            Label(retryTitle, systemImage: "arrow.clockwise")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(primaryButtonForeground)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(style.accent, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(retryTitle)
                        .accessibilityIdentifier("story.session.banner.retry")
                    }
                    if queuedFailureCount > 0 {
                        Button {
                            StoryHaptics.selection()
                            isPresentingRequestLog = true
                        } label: {
                            Text("队列 \(queuedFailureCount)")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .foregroundStyle(style.sealAccent)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(style.surface.opacity(0.92), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("查看失败队列与请求日志")
                        .accessibilityIdentifier("story.session.banner.queue")
                    }
                    Button {
                        triggerLoadTurns()
                        clearSubmitBanner()
                    } label: {
                        Text("刷新")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(style.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(style.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("刷新最新回合")
                    .accessibilityIdentifier("story.session.banner.refresh")

                    Button {
                        clearSubmitBanner()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(style.secondary)
                            .frame(minWidth: 28, minHeight: 28)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("关闭提示")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(style.sealSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .background(style.surface.opacity(0.96), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(style.sealAccent.opacity(0.32), lineWidth: 0.7)
                        .allowsHitTesting(false)
                }
                .accessibilityIdentifier("story.action.banner")
            } else if queuedFailureCount > 0 {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(style.sealAccent)
                        .accessibilityHidden(true)
                    Text("有 \(queuedFailureCount) 条未处理后台失败（已排队保存，互不覆盖）")
                        .font(.caption)
                        .foregroundStyle(style.foreground)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button {
                        StoryHaptics.selection()
                        isPresentingRequestLog = true
                    } label: {
                        Text("查看队列")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(style.accent)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(style.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("story.session.banner.openQueue")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(style.sealSoft.opacity(0.85), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .background(style.surface.opacity(0.96), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(style.sealAccent.opacity(0.28), lineWidth: 0.7)
                        .allowsHitTesting(false)
                }
                .accessibilityIdentifier("story.action.queueBanner")
            }

            if let partial = recoveredPartialProse, !partial.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.text.magnifyingglass")
                            .font(.caption)
                            .foregroundStyle(style.accent)
                            .accessibilityHidden(true)
                        Text("已保留中断前流出的部分正文（\(partial.count) 字）")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(style.foreground)
                        Spacer(minLength: 4)
                    }
                    HStack(spacing: 8) {
                        Button {
                            UIPasteboard.general.string = partial
                            submitBannerMessage = "已复制中断前流出的正文。"
                        } label: {
                            Text("复制已流出正文")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(style.accent)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(style.accentSoft, in: Capsule())
                        }
                        .buttonStyle(.plain)

                        Button {
                            actionDraftHolder.store.text = partial
                            recoveredPartialProse = nil
                        } label: {
                            Text("填入续写草稿")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(style.foreground)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(style.surface, in: Capsule())
                        }
                        .buttonStyle(.plain)

                        Spacer(minLength: 4)

                        Button {
                            recoveredPartialProse = nil
                        } label: {
                            Text("清除")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(style.secondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(style.accentSoft.opacity(0.6), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .background(style.surface.opacity(0.96), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(style.accent.opacity(0.32), lineWidth: 0.7)
                        .allowsHitTesting(false)
                }
                .accessibilityIdentifier("story.action.recoveredPartialBanner")
            }
        }
    }

    private func progressStrip(style: StoryResolvedStyle) -> some View {
        StoryTurnProgressStrip(
            store: streamingHolder.store, style: style, sessionID: session.id,
            preparing: isPreparingDraft, generating: isGeneratingRemote, checking: isCheckingCommit,
            directorRunning: illustratingTurnID != nil || isIllustratingOpening,
            directorQueued: directorTask != nil || !directorQueue.isEmpty,
            notice: externalErrorMessage ?? submitBannerMessage ?? (isPreparingDraft ? pendingRetrieval : nil),
            hasFragment: recoveredPartialProse != nil, failureCount: queuedFailureCount,
            retryTitle: submitBannerRetryTitle,
            onRetry: {
                let retry = submitBannerRetryAction
                clearSubmitBanner()
                retry?()
            },
            onDetails: { isShowingProgressDetails = true },
            onCancel: { cancelRemoteGeneration(showBanner: true) }
        )
        .sheet(isPresented: $isShowingProgressDetails) {
            NavigationStack {
                ScrollView {
                    statusBanners(style: style).padding()
                    if let partial = recoveredPartialProse {
                        Text(partial).font(style.proseFont).foregroundStyle(style.foreground)
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding()
                    }
                }
                .background(style.pageBackground)
                .navigationTitle("本局进度")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { isShowingProgressDetails = false }
                    }
                }
                .presentationDetents([.medium, .large])
            }
            .preferredColorScheme(style.isDark ? .dark : .light)
        }
    }

    private var showsComposerTools: Bool {
        isActionFocused && !isBusyWithTurn && !isImmersiveReading && isNormalChromeVisible
    }

    private var actionComposerBar: some View {
        let style = resolvedStyle
        return VStack(alignment: .leading, spacing: 5) {
            progressStrip(style: style)
                .padding(.horizontal, LibraryAppearance.horizontalInset)
            if let step = groupRound?.next {
                groupStrip(step, style: style).padding(.horizontal, LibraryAppearance.horizontalInset)
            }
            if quickActions.contains(where: \.isVisible) && !isPreparingDraft && !isGeneratingRemote {
                quickActionsBar(style: style)
            }
            configuredInputRow
                .padding(.horizontal, LibraryAppearance.horizontalInset)
            if showsComposerTools {
                HStack(spacing: 12) {
                    Button { chooseCreativeAction(.editor) } label: {
                        Label("展开写", systemImage: "arrow.up.left.and.arrow.down.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(style.accent)
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(YuePressStyle())
                    .accessibilityIdentifier("story.action.expandDraft")
                    Spacer(minLength: 0)
                    Text("本局暂存，重启后清空")
                        .font(.caption2)
                        .foregroundStyle(style.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if awayFromBottom && hasRestoredInitialAnchor {
                        Button { composerScrollRequest.toggle() } label: {
                            Label("回到底部", systemImage: "arrow.down.to.line")
                                .labelStyle(.iconOnly)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(style.accent)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(YuePressStyle())
                        .accessibilityIdentifier("story.theater.jumpToBottom")
                    }
                }
                .padding(.horizontal, LibraryAppearance.horizontalInset)
                .yueRevealTransition()
            }
        }
        .padding(.top, 9)
        .padding(.bottom, isActionFocused ? 2 : 10)
        .background(style.surface)
        .overlay(alignment: .top) {
            LinearGradient(colors: [.clear, style.edge.opacity(0.84), .clear],
                           startPoint: .leading, endPoint: .trailing)
                .frame(height: 0.7)
                .allowsHitTesting(false)
        }
    }

    private func quickActionsBar(style: StoryResolvedStyle) -> some View {
        let isDisabled = isBusyWithTurn
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 9) {
                ForEach(Array(quickActions.filter(\.isVisible).enumerated()), id: \.element.id) { index, action in
                    let hasDraft = !(action.draftText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                    let hasVars = !action.variableUpdates.isEmpty
                    Button {
                        applyQuickAction(action)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: hasDraft ? "pencil.line" : "slider.horizontal.3")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(hasVars && !hasDraft ? style.sealAccent : style.accent)
                                .accessibilityHidden(true)
                            Text(action.title)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(style.foreground)
                                .lineLimit(1)
                            if hasDraft && hasVars {
                                Circle()
                                    .fill(style.sealAccent)
                                    .frame(width: 4.5, height: 4.5)
                                    .accessibilityHidden(true)
                            }
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .frame(minHeight: 32)
                        .background(style.subtleSurface, in: Capsule())
                        .overlay {
                            Capsule()
                                .strokeBorder(style.edge.opacity(0.65), lineWidth: 0.6)
                                .allowsHitTesting(false)
                        }
                        .frame(minHeight: 44)
                    }
                    .buttonStyle(YuePressStyle())
                    .disabled(isDisabled)
                    .accessibilityLabel("快捷动作 \(action.title)")
                    .accessibilityHint("仅填入草稿或更新当前分支变量，不会自动发送")
                    .accessibilityIdentifier("story.theater.quickAction.\(index)")
                }
            }
            .padding(.horizontal, LibraryAppearance.horizontalInset)
        }
        .accessibilityIdentifier("story.theater.quickActions.bar")
    }

    private func applyQuickAction(_ action: StoryQuickAction) {
        guard isViewActive, isRouteActive, !isBusyWithTurn else { return }
        StoryHaptics.selection()
        if action.quickReply != nil {
            previewQuickReply(action, event: nil)
        } else {
            proposeInput(action.draftText ?? "", title: action.title, quickAction: action)
        }
    }

    private func queueQuickReplies(_ events: Set<StoryQuickReplyEvent>, actingAs speaker: StorySession? = nil) {
        let perspective = speaker ?? effectiveSession
        for action in replies(for: perspective) where action.isActive && action.offersEventPreviews == true {
            // A reply marked both startup and chat change is offered once for that transition.
            guard let event = action.quickReply?.events.first(where: events.contains) else { continue }
            pendingOffers.append(.init(actionID: action.id, event: event, lastTurn: turns.last, perspective: perspective))
        }
        presentPendingHostDraft()
    }

    private func previewQuickReply(_ action: StoryQuickAction, event: StoryQuickReplyEvent?, actingAs speaker: StorySession? = nil) {
        guard let service = model.service, !isBusyWithTurn, quickReview == nil, hasLoadedTurns else { return }
        let target = effectiveSession
        let input = actionDraftHolder.store.text
        let history = turns
        let perspective = speaker ?? target
        let library = replies(for: perspective)
        isActionFocused = false
        quickActionVarTask = Task { @MainActor in
            defer { if !Task.isCancelled, session.id == target.id { quickActionVarTask = nil } }
            do {
                let item = try await service.previewQuickReply(action, session: target, turns: history,
                                                                input: input, event: event, library: library, actingAs: perspective)
                guard !Task.isCancelled, isViewActive, isRouteActive, effectiveSession == target,
                      input == actionDraftHolder.store.text, history == turns,
                      replies(for: perspective) == library, library.contains(action) else { return }
                if item.permitsAutomaticLocalWrite {
                    _ = try await service.applyQuickReply(item)
                    guard !Task.isCancelled, isViewActive, isRouteActive, session.id == target.id else { return }
                    refreshDisplayVariables(for: target.id)
                    submitBannerMessage = "「\(action.title)」已更新本局变量。"
                } else {
                    quickReview = item
                }
            } catch {
                guard !Task.isCancelled, session.id == target.id else { return }
                submitBannerMessage = "未能解析这条快捷回复，原稿和消息已保留。"
            }
        }
    }

    private func applyQuickDecision() {
        guard let decision = quickDecision else { presentPendingHostDraft(); return }
        quickDecision = nil
        let review = decision.review
        guard isViewActive, isRouteActive, !isBusyWithTurn, effectiveSession == review.session,
              turns.last == review.lastTurn, actionDraftHolder.store.text == review.baseDraft,
              review.library == replies(for: review.perspective),
              let service = model.service else {
            submitBannerMessage = "当前会话或草稿有变化，请重新预览快捷回复。"
            return
        }
        if !decision.applyChanges {
            applyProposal(decision.text, quickAction: nil)
            return
        }
        let target = session.id
        quickActionVarTask = Task { @MainActor in
            do {
                let saved = try await service.applyQuickReply(review)
                guard !Task.isCancelled, isViewActive, isRouteActive, session.id == target else { return }
                quickActionVarTask = nil
                if !saved.isEmpty {
                    guard turns.last == review.lastTurn else { triggerLoadTurns(); return }
                    turns.append(contentsOf: saved)
                    refreshAfterHistoryChange()
                    for last in saved where !last.isSystem {
                        guard let index = StoryTavernChatProjection.messageID(for: last.id, in: projectedChatTurns,
                                                                             isUser: last.userText != nil) else { continue }
                        StoryPersistentWebHostPool.shared.broadcastHostEvent(
                            sessionID: target, eventName: last.userText != nil ? "message_sent" : "message_received",
                            payloadJSON: "\(index)",
                            turns: turns, session: effectiveSession)
                    }
                }
                if saved.isEmpty, !review.plan.updates.isEmpty { refreshDisplayVariables(for: target) }
                if review.plan.draft != nil, actionDraftHolder.store.text == review.baseDraft {
                    actionDraftHolder.store.text = decision.text
                }
                if decision.previewModel {
                    triggerPrepareRemoteGeneration(forcePreview: true, speakerOnly: review.plan.draft == nil || trimmedAction.isEmpty)
                } else {
                    submitBannerMessage = "已应用快捷回复。"
                }
            } catch {
                guard !Task.isCancelled, session.id == target else { return }
                quickActionVarTask = nil
                submitBannerMessage = "快捷回复未应用，请重新核对。\n\(error.localizedDescription)"
            }
        }
    }

    private func proposeInput(_ text: String, title: String, quickAction: StoryQuickAction? = nil,
                              requiresReview: Bool = false) {
        guard proposal == nil, isViewActive, isRouteActive, !isBusyWithTurn else { return }
        let changesVariables = quickAction?.variableUpdates.isEmpty == false
        guard !text.isEmpty || changesVariables else { return }
        if requiresReview || changesVariables || !actionDraftHolder.store.text.isEmpty {
            isActionFocused = false
            proposal = StoryDraftProposal(title: title, text: text, quickAction: quickAction)
        } else {
            applyProposal(text, quickAction: quickAction)
        }
    }

    private func applyProposal(_ text: String, quickAction: StoryQuickAction?) {
        guard isViewActive, isRouteActive, !isBusyWithTurn else { return }
        guard let action = quickAction, !action.variableUpdates.isEmpty else {
            clearBlockedSuggestion()
            actionDraftHolder.store.text = text
            focusComposerForDraftEdit()
            return
        }
        guard let service = model.service else { return }
        let target = session.id
        let existing = actionDraftHolder.store.text
        let updates = action.variableUpdates
        quickActionVarTask = Task { @MainActor in
            defer { if !Task.isCancelled, session.id == target { quickActionVarTask = nil } }
            do {
                _ = try await service.store.updateStoryVariables(sessionID: target) { values in
                    values.merge(updates) { _, new in new }
                }
                guard !Task.isCancelled, isViewActive, isRouteActive, session.id == target else { return }
                refreshDisplayVariables(for: target)
                if actionDraftHolder.store.text == existing, existing != text {
                    clearBlockedSuggestion()
                    actionDraftHolder.store.text = text
                    focusComposerForDraftEdit()
                }
                submitBannerMessage = "已应用「\(action.title)」的本局变量，未发送消息。"
            } catch {
                guard !Task.isCancelled, isViewActive, session.id == target else { return }
                submitBannerMessage = "更新分支变量失败，草稿已保留。\(error.localizedDescription)"
            }
        }
    }

    private var configuredInputRow: some View {
        StoryActionComposerInputRow(
            draftStore: actionDraftHolder.store,
            style: resolvedStyle,
            isActionFocused: $isActionFocused,
            isBusyWithTurn: isBusyWithTurn,
            isPreparingDraft: isPreparingDraft,
            isGeneratingRemote: isGeneratingRemote,
            hasModelConfig: modelConfig != nil || hasSpeakerModel,
            isDirectSend: modelConfig?.directStorySend == true && !hasSpeakerModel,
            canSubmitBaseWithoutDraft: canSubmitBaseWithoutDraft,
            reduceMotion: reduceMotion,
            hasReply: turns.last?.canContinueReply == true,
            hasChoices: swipeCandidates.count > 1 && swipeTurnSequence == turns.last?.sequence,
            hasParent: effectiveSession.parentSessionID != nil,
            canReorder: canForkStory && !turns.isEmpty,
            canConnectBook: canForkStory && effectiveSession.isStandalone,
            canArrange: !(effectiveSession.profile?.cast?.presentMembers.isEmpty ?? true),
            canEditHearing: !turns.isEmpty && !(effectiveSession.profile?.cast?.members.isEmpty ?? true),
            speaker: effectiveSession.characterName,
            onCreativeAction: chooseCreativeAction,
            onOpenModelConfig: {
                isActionFocused = false
                isPresentingModelConfig = true
            },
            onPreviewRequest: {
                triggerPrepareRemoteGeneration(forcePreview: true)
            },
            onSend: {
                triggerPrepareRemoteGeneration(forcePreview: false)
            }
        )
    }

    // MARK: - Formatting & Helpers

    static func formatProse(_ raw: String) -> FormattedProse {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let lines = normalized
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        guard !lines.isEmpty else {
            return FormattedProse(chapterHeading: nil, paragraphs: [raw])
        }

        if lines.count >= 2, looksLikeChapterHeading(lines[0]) {
            return FormattedProse(
                chapterHeading: lines[0],
                paragraphs: Array(lines.dropFirst())
            )
        }
        return FormattedProse(chapterHeading: nil, paragraphs: lines)
    }

    private static func looksLikeChapterHeading(_ line: String) -> Bool {
        guard !StoryProseInlineParser.isSceneBreak(line) else { return false }
        if line.hasPrefix("`") || line.hasPrefix("*") {
            return false
        }
        let lower = line.lowercased()
        if lower.hasPrefix("<thought>") || lower.hasPrefix("<inner>") {
            return false
        }
        let count = line.count
        guard count >= 2, count <= 36 else { return false }
        // Exclude dialogue or full prose sentences ending in terminal punctuation
        if line.hasSuffix("。") || line.hasSuffix("！") || line.hasSuffix("？")
            || line.hasSuffix("”") || line.hasSuffix("」") || line.hasSuffix("\"") {
            return false
        }
        if line.hasPrefix("第") && (line.contains("章") || line.contains("回") || line.contains("节") || line.contains("卷")) {
            return true
        }
        if line.hasPrefix("序章") || line.hasPrefix("楔子") || line.hasPrefix("尾声") || line.hasPrefix("引子") {
            return true
        }
        if lower.hasPrefix("chapter ") || lower.hasPrefix("prologue") {
            return true
        }
        return count <= 18 && !line.contains("，") && !line.contains("。")
    }

    private func roleBadge(_ kind: StoryRoleKind) -> some View {
        let isCanon = kind == .canon
        return Text(isCanon ? "原著" : "原创")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(isCanon ? appearance.accent : appearance.sealAccent)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(isCanon ? appearance.accentSoft : appearance.sealSoft, in: Capsule())
    }

    private func jumpToRecap(_ target: StoryRecapTarget, proxy: ScrollViewProxy) {
        guard isRouteActive, target.isPresent(in: session.id, turns: turns) else { return }
        anchorSettleTask?.cancel()
        hasRestoredInitialAnchor = true
        locatedTurnID = target.turnID
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { _ = expandedTurnIDs.insert(target.turnID) }
        anchorSettleTask = Task { @MainActor in
            defer { if !Task.isCancelled { anchorSettleTask = nil } }
            // A folded row changes height. Resolve the lazy stack once, then
            // align with its final position unless the reader starts dragging.
            await Task.yield()
            guard !Task.isCancelled, isRouteActive, target.isPresent(in: session.id, turns: turns) else { return }
            proxy.scrollTo(target.turnID, anchor: .top)
            persistLastAnchor(target.turnID.uuidString)
            try? await Task.sleep(nanoseconds: 210_000_000)
            guard !Task.isCancelled, isRouteActive, locatedTurnID == target.turnID,
                  target.isPresent(in: session.id, turns: turns) else { return }
            proxy.scrollTo(target.turnID, anchor: .top)
        }
    }

    private func scrollToBottom(proxy: ScrollViewProxy) {
        anchorSettleTask?.cancel()
        anchorSettleTask = nil
        locatedTurnID = nil
        if reduceMotion {
            proxy.scrollTo("story.theater.bottom", anchor: .bottom)
        } else {
            withAnimation(.easeOut(duration: 0.28)) {
                proxy.scrollTo("story.theater.bottom", anchor: .bottom)
            }
        }
    }

    private var lastAnchorDefaultsKey: String {
        "story.theater.lastAnchor.\(session.id.uuidString)"
    }

    private func callCharacter(_ characterName: String) {
        let trimmed = characterName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        clearBlockedSuggestion()
        let mention = "@\(trimmed) "
        let current = actionDraftHolder.store.text
        if current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            actionDraftHolder.store.text = mention
        } else if !current.contains("@\(trimmed)") {
            actionDraftHolder.store.text = "\(mention)\(current)"
        }
        focusComposerForDraftEdit()
        submitBannerMessage = "已将「@\(trimmed)」呼入本幕草稿，可继续补充行动后发送。"
    }

    private func persistLastAnchor(_ anchor: String) {
        scrollAnchorHolder.store.updateAndPersist(anchor, defaultsKey: lastAnchorDefaultsKey)
    }

    private func loadSavedAnchor() -> String? {
        UserDefaults.standard.string(forKey: lastAnchorDefaultsKey)
    }

    // MARK: - Async Store & BYOK Generation Lifecycle

    private func resetForSessionChange() {
        cancelAllAsyncWork()
        isActionFocused = false
        turnRenderCacheHolder.cache.clear()
        isOnboardingDismissed = StorySessionPreferences.didSkipOpening(session.id)
        turns = []
        hasLoadedTurns = false
        hasRestoredInitialAnchor = false
        pendingRecap = nil
        recapJump = nil
        locatedTurnID = nil
        expandedTurnIDs.removeAll()
        isPresentingRecapSheet = false
        isPresentingCharacterDeck = false; floatingDeckCharacterCount = 1
        scrollAnchorHolder.store.reset()
        loadErrorMessage = nil
        clearSubmitBanner()
        lastShownAuxiliaryFailureID = nil
        pendingMemoryTurns = []
        isPresentingPresetPicker = false
        isPresentingModelConfig = false
        isPresentingConfigCenter = false
        isPresentingStyleSheet = false
        isPresentingMemorySheet = false
        isPresentingOpeningEditor = false
        isPresentingCharacterProfile = false
        isPresentingCharacterVisuals = false
        isPresentingActionTemplates = false
        isPresentingDraftEditor = false
        isPresentingExtensionsHub = false
        highlightedMemoryTurnID = nil
        memoryStatusMessage = nil
        latestStageSummaryText = nil
        batchMemoryProgressText = nil
        currentSuggestionScope = nil
        clearBlockedSuggestion()
        pendingForkTarget = nil
        syncedSession = nil
        restoreRecipeForCurrentSession()
        isImmersiveReading = false
        actionDraftHolder.store.open(session.id)
        settingsPresentationHolder.store.isPresented = false
        settingsPresentationHolder.store.badgeSnapshot = StorySettingsBadgeSnapshot()
        syncCustomOpeningFromSession(collapseCanonIfCustomPresent: true)
        isStateAnchorExpanded = false
        isEditingStateAnchor = false
        refreshStateAnchorAndShifts()
    }

    private func restoreRecipeForCurrentSession() {
        let resolved = StoryWorldTheme.resolve(session: effectiveSession)
        themeSessionID = session.id
        sessionTheme = resolved
        onResolvedRecipeChange?(resolved)
    }

    private func applyExplicitRecipe(_ recipe: StoryVisualRecipe) {
        StoryTheaterRecipeStore.save(recipe, sessionID: session.id)
        restoreRecipeForCurrentSession()
    }

    private func cancelAllAsyncWork() {
        StorySpeechPlayback.shared.stop(sessionID: session.id)
        editedBranch = nil
        candidateLoadTask?.cancel()
        candidateLoadTask = nil
        hostPrewarmTask?.cancel()
        hostPrewarmTask = nil
        localTurnTask?.cancel()
        localTurnTask = nil
        isRegeneratingTurn = false
        swipeCandidates = []
        swipeTurnSequence = nil
        swipeActiveIndex = 0
        creativeSheet = nil
        groupRound = nil
        stagedGroup = nil
        groupModel = nil
        groupDraftRemainder = ""
        tracingTurn = nil
        stateTurn = nil
        stateChoice = nil
        proposal = nil
        quickReview = nil
        quickDecision = nil
        pendingOffers.removeAll()
        isExportingChat = false
        chatExport = nil
        dicePresentation = nil
        sealTask?.cancel()
        sealTask = nil
        justCommittedID = nil
        anchorSettleTask?.cancel(); anchorSettleTask = nil
        loadGeneration = UUID()
        memoryPendingGeneration = UUID()
        activePrepareID = nil
        activeGenerateID = nil
        activeMemoryPrepareID = nil
        activeMemoryRepairID = nil
        activeForkID = nil
        activeStageSummaryID = nil
        activeBatchMemoryID = nil
        loadTask?.cancel()
        loadTask = nil
        memoryPendingTask?.cancel()
        memoryPendingTask = nil
        prepareTask?.cancel()
        prepareTask = nil
        generateTask?.cancel()
        generateTask = nil
        memoryPrepareTask?.cancel()
        memoryPrepareTask = nil
        memoryRepairTask?.cancel()
        memoryRepairTask = nil
        stageSummaryTask?.cancel()
        stageSummaryTask = nil
        batchMemoryTask?.cancel()
        batchMemoryTask = nil
        forkTask?.cancel()
        forkTask = nil
        quickActionVarTask?.cancel()
        quickActionVarTask = nil
        settingsBadgeTask?.cancel()
        settingsBadgeTask = nil
        deferredSheetTask?.cancel()
        deferredSheetTask = nil
        renderPrewarmTask?.cancel()
        renderPrewarmTask = nil
        settingsPresentationHolder.store.pendingDismissAction = nil
        settingsPresentationHolder.store.pendingProfileDismissAction = nil
        auxiliaryTaskRetryTask?.cancel()
        auxiliaryTaskRetryTask = nil
        scrollAnchorHolder.store.cancelPendingPersist()
        tavernLoadTask?.cancel()
        tavernLoadTask = nil
        displayVariablesTask?.cancel()
        displayVariablesTask = nil
        displayVariablesReadID = UUID()
        chatChangedHookID = UUID()
        chatChangedHookTask?.cancel()
        chatChangedHookTask = nil
        postReplyHookID = UUID()
        postReplyHookTask?.cancel()
        postReplyHookTask = nil
        directorRunID = UUID()
        directorTask?.cancel()
        directorTask = nil
        directorQueue.removeAll()
        activeDirectorTarget = nil
        isShowingProgressDetails = false
        autoIllustratedOpeningSignatures.removeAll()
        illustratingTurnID = nil
        isIllustratingOpening = false
        isCheckingCommit = false
        discardPreview()
        pendingMemoryDraft = nil
        pendingForkTarget = nil
        streamingHolder.store.reset()
        isLoadingTurns = false
        isLoadingPendingMemory = false
        isPreparingDraft = false
        isGeneratingRemote = false
        preparingMemoryTurnID = nil
        isRepairingMemory = false
        repairingMemorySequence = nil
        isRunningStageSummary = false
        isBatchRepairingMemory = false
        batchMemoryProgressText = nil
        isForkingSession = false
        clearBlockedSuggestion()
    }

    private func presentSheetAfterSettingsDismiss(_ action: @escaping @MainActor () -> Void) {
        deferredSheetTask?.cancel()
        deferredSheetTask = nil
        let targetSessionID = session.id
        settingsPresentationHolder.store.pendingDismissAction = {
            guard isViewActive, isRouteActive, session.id == targetSessionID else { return }
            action()
        }
        settingsPresentationHolder.store.isPresented = false
    }

    private func refreshSettingsBadgeSnapshot(debounced: Bool = true) {
        let targetSessionID = session.id
        let turnsSnapshot = turns
        settingsBadgeTask?.cancel()
        settingsBadgeTask = Task {
            if debounced {
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard !Task.isCancelled else { return }
            }
            let computed: (imageModelName: String?, recapCount: Int, visualCount: Int, deckCount: Int) = await Task.detached(priority: .utility) {
                let imageModelName = (try? StoryImageModelVault.load())?.model
                let recapCount = turnsSnapshot.reduce(0) { $0 + ($1.isSystem || $1.messageKind == .ooc ? 0 : 1) }
                let sheets = StoryCharacterVisualStore.load(sessionID: targetSessionID)
                return (imageModelName, recapCount, sheets.count, 1 + sheets.filter { !$0.isProtagonist }.count)
            }.value
            await MainActor.run {
                guard !Task.isCancelled, isViewActive, session.id == targetSessionID else { return }
                if floatingDeckCharacterCount != computed.deckCount { floatingDeckCharacterCount = computed.deckCount }
                let next = StorySettingsBadgeSnapshot(
                    imageModelName: computed.imageModelName,
                    recapEntryCount: computed.recapCount,
                    generatedImageCount: StoryGeneratedImageGalleryStore.shared.items(for: targetSessionID).count,
                    characterVisualCount: computed.visualCount
                )
                if settingsPresentationHolder.store.badgeSnapshot != next {
                    settingsPresentationHolder.store.badgeSnapshot = next
                }
            }
        }
    }

    private func requestForkStory(afterSequence: Int) {
        guard canForkStory else { return }
        isActionFocused = false
        StoryHaptics.selection()
        pendingForkTarget = ForkTarget(
            sessionID: session.id,
            afterSequence: afterSequence,
            expectedCount: turns.count
        )
    }

    private func confirmForkStory(_ target: ForkTarget) {
        pendingForkTarget = nil
        guard isViewActive,
              isRouteActive,
              target.sessionID == session.id,
              target.expectedCount == turns.count,
              canForkStory,
              let service = model.service else {
            if target.sessionID == session.id && target.expectedCount != turns.count {
                submitBannerMessage = "当前回合数已变化，未创建分支，原路已保留。"
            }
            return
        }

        let reqID = UUID()
        activeForkID = reqID
        isForkingSession = true
        submitBannerMessage = nil
        isActionFocused = false
        clearBlockedSuggestion()
        forkTask?.cancel()

        forkTask = Task { @MainActor in
            defer {
                if activeForkID == reqID {
                    isForkingSession = false
                    activeForkID = nil
                    forkTask = nil
                }
            }
            do {
                let forked = try await service.forkStory(
                    sessionID: target.sessionID,
                    after: target.afterSequence,
                    expectedCount: target.expectedCount
                )
                guard !Task.isCancelled,
                      activeForkID == reqID,
                      isViewActive,
                      isRouteActive,
                      session.id == target.sessionID else { return }
                isForkingSession = false
                activeForkID = nil
                forkTask = nil
                StoryHaptics.success()
                onForkedSession?(forked)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled,
                      activeForkID == reqID,
                      isViewActive,
                      isRouteActive,
                      session.id == target.sessionID else { return }
                if let store = model.service?.store {
                    let refreshed = try? await store.storyTurns(sessionID: target.sessionID)
                    guard !Task.isCancelled,
                          activeForkID == reqID,
                          isViewActive,
                          isRouteActive,
                          session.id == target.sessionID else { return }
                    if let refreshed {
                        let sorted = refreshed.sorted { $0.sequence < $1.sequence }
                        if sorted.count != turns.count {
                            turns = sorted
                            refreshActionSuggestions()
                            triggerLoadPendingMemory()
                            submitBannerMessage = "存档已更新，已同步最新回合；原路已保留，请重新选择分支起点。"
                            return
                        }
                    }
                }
                submitBannerMessage = "未能创建新分支（已保留当前原路与草稿）：\(error.localizedDescription)"
            }
        }
    }
    private func openMemorySheet(highlighting turnID: UUID?) {
        isActionFocused = false
        highlightedMemoryTurnID = turnID
        memoryStatusMessage = nil
        refreshModelConfig()
        isPresentingMemorySheet = true
        triggerLoadPendingMemory()
    }

    private func triggerLoadPendingMemory() {
        guard isViewActive, isRouteActive, let store = model.service?.store else { return }
        let generation = UUID()
        let targetSessionID = session.id
        memoryPendingGeneration = generation
        memoryPendingTask?.cancel()
        isLoadingPendingMemory = true

        memoryPendingTask = Task { @MainActor in
            defer {
                if memoryPendingGeneration == generation {
                    isLoadingPendingMemory = false
                    memoryPendingTask = nil
                }
            }
            do {
                let pending = try await store.storyMemoryPending(sessionID: targetSessionID)
                let summaries = (try? await model.service?.savedStorySummaries(sessionID: targetSessionID)) ?? []
                guard !Task.isCancelled,
                      memoryPendingGeneration == generation,
                      isViewActive,
                      isRouteActive,
                      session.id == targetSessionID else { return }
                pendingMemoryTurns = pending.sorted { $0.sequence < $1.sequence }
                let latestSummary = summaries.last?.text.trimmingCharacters(in: .whitespacesAndNewlines)
                latestStageSummaryText = (latestSummary?.isEmpty == false) ? latestSummary : nil
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled,
                      memoryPendingGeneration == generation,
                      isViewActive,
                      isRouteActive,
                      session.id == targetSessionID else { return }
                memoryStatusMessage = "正文已保存，但暂时未能检查本局待补记状态：\(error.localizedDescription)"
            }
        }
    }

    private func cancelMemoryRepair(showBanner: Bool) {
        activeMemoryRepairID = nil
        memoryRepairTask?.cancel()
        memoryRepairTask = nil
        isRepairingMemory = false
        repairingMemorySequence = nil
        if showBanner {
            let msg = "已取消本局记忆补记，已保存的正文与待补记项均已保留，不会自动重试。"
            memoryStatusMessage = msg
            submitBannerMessage = msg
        }
        triggerLoadPendingMemory()
    }

    private func prepareMemoryRepair(turn: StoryTurn) {
        guard isViewActive,
              isRouteActive,
              !isOtherNetworkBusyForMemory,
              !isMemoryWorkBusy,
              let service = model.service else { return }
        guard let config = try? StoryModelVault.load() else {
            modelConfig = nil
            memoryStatusMessage = "请先配置 OpenAI 兼容模型接口，再预览并补记本局记忆。"
            return
        }
        modelConfig = config

        let targetSessionID = session.id
        let reqID = UUID()
        activeMemoryPrepareID = reqID
        preparingMemoryTurnID = turn.id
        memoryStatusMessage = nil
        memoryPrepareTask?.cancel()

        memoryPrepareTask = Task { @MainActor in
            defer {
                if activeMemoryPrepareID == reqID {
                    preparingMemoryTurnID = nil
                    activeMemoryPrepareID = nil
                    memoryPrepareTask = nil
                }
            }
            do {
                let draft = try await service.prepareStoryMemoryRepair(
                    sessionID: targetSessionID,
                    turnID: turn.id,
                    configuration: config
                )
                guard !Task.isCancelled,
                      activeMemoryPrepareID == reqID,
                      isViewActive,
                      isRouteActive,
                      isPresentingMemorySheet,
                      session.id == targetSessionID,
                      draft.sessionID == targetSessionID else { return }
                pendingMemoryDraft = draft
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled,
                      activeMemoryPrepareID == reqID,
                      isViewActive,
                      isRouteActive,
                      session.id == targetSessionID else { return }
                memoryStatusMessage = "未能准备第 \(turn.sequence) 幕记忆补记（已保存正文未受影响）：\(error.localizedDescription)"
                triggerLoadPendingMemory()
            }
        }
    }

    private func startMemoryRepair(draft: StoryMemoryRepairDraft) {
        guard isViewActive,
              isRouteActive,
              draft.sessionID == session.id,
              !isOtherNetworkBusyForMemory,
              !isRepairingMemory,
              let service = model.service else { return }
        let targetSessionID = session.id
        let reqID = UUID()

        activeMemoryRepairID = reqID
        isRepairingMemory = true
        repairingMemorySequence = draft.sequence
        memoryStatusMessage = nil
        submitBannerMessage = nil
        memoryRepairTask?.cancel()

        memoryRepairTask = Task { @MainActor in
            let lifecycleToken = StoryActiveRequestLifecycle.shared.begin(reason: "story.memoryRepair")
            defer {
                StoryActiveRequestLifecycle.shared.end(lifecycleToken)
                if activeMemoryRepairID == reqID {
                    isRepairingMemory = false
                    repairingMemorySequence = nil
                    activeMemoryRepairID = nil
                    memoryRepairTask = nil
                }
            }
            do {
                try await service.repairStoryMemory(draft)
                guard !Task.isCancelled,
                      activeMemoryRepairID == reqID,
                      isViewActive,
                      isRouteActive,
                      session.id == targetSessionID else { return }
                StoryHaptics.success()
                let msg = "第 \(draft.sequence) 幕本局记忆已补记完成。"
                memoryStatusMessage = msg
                submitBannerMessage = msg
                triggerLoadPendingMemory()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled,
                      activeMemoryRepairID == reqID,
                      isViewActive,
                      isRouteActive,
                      session.id == targetSessionID else { return }
                let msg = "第 \(draft.sequence) 幕记忆补记未完成（已保存正文未受影响，不自动重试，可手动再试）：\(error.localizedDescription)"
                memoryStatusMessage = msg
                submitBannerMessage = msg
                triggerLoadPendingMemory()
            }
        }
    }

    private func cancelBatchMemoryRepair(showBanner: Bool) {
        activeBatchMemoryID = nil
        batchMemoryTask?.cancel()
        batchMemoryTask = nil
        isBatchRepairingMemory = false
        batchMemoryProgressText = nil
        if showBanner {
            let msg = "已停止批量记忆整理，已完成项已保存，其余待补记幕次均保留。"
            memoryStatusMessage = msg
            submitBannerMessage = msg
        }
        triggerLoadPendingMemory()
    }

    private func startBatchMemoryRepair() {
        guard isViewActive,
              isRouteActive,
              !isOtherNetworkBusyForMemory,
              !isMemoryWorkBusy,
              let service = model.service else { return }
        guard let config = (try? StoryModelVault.loadSummaryConfiguration()) ?? (try? StoryModelVault.load()) else {
            modelConfig = nil
            memoryStatusMessage = "请先配置 OpenAI 兼容模型接口，再执行一键批量整理。"
            return
        }
        let targetSessionID = session.id
        let reqID = UUID()
        activeBatchMemoryID = reqID
        isBatchRepairingMemory = true
        batchMemoryProgressText = "正在本地免费校验可恢复条目…"
        memoryStatusMessage = nil
        submitBannerMessage = nil
        batchMemoryTask?.cancel()

        batchMemoryTask = Task { @MainActor in
            let lifecycleToken = StoryActiveRequestLifecycle.shared.begin(reason: "story.batchMemoryRepair")
            defer {
                StoryActiveRequestLifecycle.shared.end(lifecycleToken)
                if activeBatchMemoryID == reqID {
                    isBatchRepairingMemory = false
                    batchMemoryProgressText = nil
                    activeBatchMemoryID = nil
                    batchMemoryTask = nil
                }
            }
            do {
                let result = try await service.batchRepairPendingMemories(
                    sessionID: targetSessionID,
                    configuration: config
                ) { current, total, sequence in
                    await MainActor.run {
                        guard !Task.isCancelled, activeBatchMemoryID == reqID else { return }
                        batchMemoryProgressText = "正在补记第 \(sequence) 幕（\(current)/\(total)）…"
                    }
                }
                guard !Task.isCancelled,
                      activeBatchMemoryID == reqID,
                      isViewActive,
                      isRouteActive,
                      session.id == targetSessionID else { return }
                StoryHaptics.success()
                var parts: [String] = []
                if result.localRecoveredCount > 0 {
                    parts.append("本地恢复 \(result.localRecoveredCount) 幕")
                }
                if result.remoteRepairedCount > 0 {
                    parts.append("模型补记 \(result.remoteRepairedCount) 幕")
                }
                if !result.failedSequences.isEmpty {
                    let failedText = result.failedSequences.map(String.init).joined(separator: "、")
                    parts.append("第 \(failedText) 幕未能补齐，可稍后重试")
                }
                let summary = parts.isEmpty
                    ? "当前暂无需要补记的幕次。"
                    : "批量整理完成：\(parts.joined(separator: "，"))。"
                memoryStatusMessage = summary
                submitBannerMessage = summary
                triggerLoadPendingMemory()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled,
                      activeBatchMemoryID == reqID,
                      isViewActive,
                      isRouteActive,
                      session.id == targetSessionID else { return }
                let msg = "批量整理未能完成（已保存正文不受影响）：\(error.localizedDescription)"
                memoryStatusMessage = msg
                submitBannerMessage = msg
                triggerLoadPendingMemory()
            }
        }
    }

    private func runManualStageSummary() {
        guard isViewActive,
              isRouteActive,
              !isOtherNetworkBusyForMemory,
              !isMemoryWorkBusy,
              let service = model.service else { return }
        guard !turns.isEmpty else {
            memoryStatusMessage = "当前尚未产生剧情幕次，无法整理阶段摘要。"
            return
        }
        let targetSessionID = session.id
        let reqID = UUID()
        activeStageSummaryID = reqID
        isRunningStageSummary = true
        memoryStatusMessage = nil
        stageSummaryTask?.cancel()

        stageSummaryTask = Task { @MainActor in
            let lifecycleToken = StoryActiveRequestLifecycle.shared.begin(reason: "story.stageSummary")
            defer {
                StoryActiveRequestLifecycle.shared.end(lifecycleToken)
                if activeStageSummaryID == reqID {
                    isRunningStageSummary = false
                    activeStageSummaryID = nil
                    stageSummaryTask = nil
                }
            }
            do {
                let interval = StoryRecurringAnalysisSettings.normalizedInterval(
                    UserDefaults.standard.integer(forKey: StoryRecurringAnalysisSettings.intervalKey)
                )
                let draft = try await service.runStoryStageSummary(
                    sessionID: targetSessionID,
                    interval: interval,
                    customPromptTemplate: StoryRecurringAnalysisSettings.customPrompt()
                )
                guard !Task.isCancelled,
                      activeStageSummaryID == reqID,
                      isViewActive,
                      isRouteActive,
                      session.id == targetSessionID else { return }
                if let text = draft?.text.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                    latestStageSummaryText = text
                } else if let latest = (try? await service.savedStorySummaries(sessionID: targetSessionID))?.last?.text {
                    latestStageSummaryText = latest
                }
                StoryHaptics.success()
                let msg = "阶段剧情摘要与防吃书事实账本已更新，后续续写将自动参考。"
                memoryStatusMessage = msg
                submitBannerMessage = msg
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled,
                      activeStageSummaryID == reqID,
                      isViewActive,
                      isRouteActive,
                      session.id == targetSessionID else { return }
                let errMsg = "摘要模型阶段摘要未完成：\(StoryAuxiliaryModelFailure.safeMessage(for: error))"
                memoryStatusMessage = errMsg
                setSubmitBanner(
                    errMsg,
                    retryTitle: "重试摘要",
                    retryAction: { runManualStageSummary() }
                )
            }
        }
    }

    private func setSubmitBanner(
        _ message: String?,
        retryTitle: String? = nil,
        retryAction: (() -> Void)? = nil
    ) {
        submitBannerMessage = message
        if message != nil, let retryTitle, let retryAction {
            submitBannerRetryTitle = retryTitle
            submitBannerRetryAction = retryAction
        } else {
            submitBannerRetryTitle = nil
            submitBannerRetryAction = nil
        }
    }

    private func clearSubmitBanner() {
        submitBannerMessage = nil
        submitBannerRetryTitle = nil
        submitBannerRetryAction = nil
    }

    private func presentAuxiliaryFailureBanner(_ failure: StoryAuxiliaryModelFailure) {
        let modelSuffix = failure.modelName.map { "（\($0)）" } ?? ""
        switch failure.kind {
        case .stageSummary:
            let message = "摘要模型\(modelSuffix)后台整理失败：\(failure.message)"
            memoryStatusMessage = message
            let needsApproval = failure.message.contains("尚未开启")
                || failure.message.contains("直接发送")
                || failure.message.contains("授权")
            setSubmitBanner(
                message,
                retryTitle: needsApproval ? "前往模型设置" : "重试摘要",
                retryAction: {
                    StoryAuxiliaryModelNoticeCenter.shared.dismissFailure(id: failure.id, sessionID: session.id)
                    if needsApproval {
                        isPresentingModelConfig = true
                    } else {
                        runManualStageSummary()
                    }
                }
            )
        case .scheduledTask:
            let message = "辅助模型\(modelSuffix)周期任务「\(failure.taskName)」失败：\(failure.message)"
            let needsApproval = failure.message.contains("尚未开启")
                || failure.message.contains("直接发送")
                || failure.message.contains("授权")
            setSubmitBanner(
                message,
                retryTitle: needsApproval ? "前往模型设置" : "重试任务",
                retryAction: {
                    if needsApproval {
                        StoryAuxiliaryModelNoticeCenter.shared.dismissFailure(id: failure.id, sessionID: session.id)
                        isPresentingModelConfig = true
                    } else {
                        retryAuxiliaryScheduledTask(failure)
                    }
                }
            )
        case .portrait:
            setSubmitBanner(
                "角色定妆照生成失败：\(failure.message)",
                retryTitle: "重试定妆照",
                retryAction: {
                    StoryAuxiliaryModelNoticeCenter.shared.dismissFailure(id: failure.id, sessionID: session.id)
                    StoryCharacterAutoPortraitCoordinator.shared.retryFailedPortraits(sessionID: session.id)
                }
            )
        case .chat:
            let canRetry = failedIntents[failure.id] != nil
            setSubmitBanner(
                "主对话续写失败：\(failure.message)",
                retryTitle: canRetry ? "重试发送" : nil,
                retryAction: canRetry ? { retryFailureFromQueue(failure) } : nil
            )
        case .illustration, .deconstruction, .opening, .advisor, .script, .catalog:
            setSubmitBanner(
                "\(failure.kind.title)未完成：\(failure.message)",
                retryTitle: "查看队列",
                retryAction: {
                    isPresentingRequestLog = true
                }
            )
        }
    }

    private func retryFailureFromQueue(_ failure: StoryAuxiliaryModelFailure) {
        switch failure.kind {
        case .stageSummary:
            StoryAuxiliaryModelNoticeCenter.shared.dismissFailure(id: failure.id, sessionID: failure.sessionID)
            runManualStageSummary()
        case .scheduledTask:
            retryAuxiliaryScheduledTask(failure)
        case .portrait:
            StoryAuxiliaryModelNoticeCenter.shared.dismissFailure(id: failure.id, sessionID: failure.sessionID)
            StoryCharacterAutoPortraitCoordinator.shared.retryFailedPortraits(sessionID: session.id)
        case .chat:
            guard let intent = failedIntents[failure.id], intent.sessionID == session.id else {
                setSubmitBanner("原请求已失效，请核对行动后重新发送。")
                return
            }
            guard canSubmitBaseWithoutDraft, pendingDraft == nil else { return }
            if let target = intent.replacingTurnID, turns.last?.id != target {
                setSubmitBanner("最后一幕已变化，请从最新一幕重新选择生成。")
                return
            }
            if !intent.speakerOnly && (intent.replacingTurnID == nil || intent.rewrite) {
                guard trimmedAction.isEmpty || trimmedAction == intent.action else {
                    setSubmitBanner("输入框已有新行动。请先保留或清空草稿，再从失败队列重试。")
                    return
                }
                actionDraftHolder.store.text = intent.action
            }
            failedIntents.removeValue(forKey: failure.id)
            StoryAuxiliaryModelNoticeCenter.shared.dismissFailure(id: failure.id, sessionID: session.id)
            triggerPrepareRemoteGeneration(forcePreview: true, generationType: intent.type,
                                           replacingTurnID: intent.replacingTurnID, speakerOnly: intent.speakerOnly,
                                           rewrite: intent.rewrite, speakerOverride: intent.speakerOverride)
        case .illustration, .deconstruction, .opening, .advisor, .script, .catalog:
            StoryAuxiliaryModelNoticeCenter.shared.dismissFailure(id: failure.id, sessionID: failure.sessionID)
        }
    }

    private func retryAuxiliaryScheduledTask(_ failure: StoryAuxiliaryModelFailure) {
        guard isViewActive, isRouteActive, let service = model.service else { return }
        let targetSessionID = session.id
        auxiliaryTaskRetryTask?.cancel()
        auxiliaryTaskRetryTask = Task { @MainActor in
            let lifecycleToken = StoryActiveRequestLifecycle.shared.begin(reason: "story.auxiliaryTask")
            defer {
                StoryActiveRequestLifecycle.shared.end(lifecycleToken)
                auxiliaryTaskRetryTask = nil
            }
            do {
                _ = try await service.retryAuxiliaryScheduledTask(failure)
                guard !Task.isCancelled, isViewActive, isRouteActive, session.id == targetSessionID else { return }
                refreshDisplayVariables(for: targetSessionID)
                StoryAuxiliaryModelNoticeCenter.shared.dismissFailure(id: failure.id, sessionID: targetSessionID)
                StoryHaptics.success()
                setSubmitBanner("辅助周期任务「\(failure.taskName)」已重试完成。")
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isViewActive, isRouteActive, session.id == targetSessionID else { return }
                let modelSuffix = failure.modelName.map { "（\($0)）" } ?? ""
                setSubmitBanner(
                    "辅助模型\(modelSuffix)周期任务「\(failure.taskName)」重试失败：\(StoryAuxiliaryModelFailure.safeMessage(for: error))",
                    retryTitle: "重试任务",
                    retryAction: {
                        retryAuxiliaryScheduledTask(failure)
                    }
                )
            }
        }
    }

    private func refreshModelConfig() {
        modelConfig = try? StoryModelVault.load()
    }

    private func markCommitted(_ turnID: UUID) {
        sealTask?.cancel()
        justCommittedID = turnID
        StoryHaptics.commitSuccess()
        sealTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(850))
            guard !Task.isCancelled, justCommittedID == turnID else { return }
            justCommittedID = nil
        }
    }

    private func cancelRemoteGeneration(showBanner: Bool) {
        guard activeGenerateID != nil, !isCheckingCommit else { return }
        groupRound = nil
        dicePresentation = nil
        isCheckingCommit = true
        generateTask?.cancel()
        if showBanner { setSubmitBanner("正在停止并核对存档…") }
    }

    /// A scheduled task can still be running after the writer committed the turn. Read from a
    /// fresh task, not the cancelled generation task, before deciding whether replay is safe.
    private func resolveInterruptedGeneration(
        service: LibraryService, draftID: UUID, requestID: UUID, intent: GenerationIntent, error: Error
    ) async {
        guard activeGenerateID == requestID, isViewActive, isRouteActive, session.id == intent.sessionID else { return }
        isCheckingCommit = true
        if dicePresentation?.requestID == requestID { dicePresentation = nil }
        groupRound = nil
        let partial = streamingHolder.store.latestNarration.trimmingCharacters(in: .whitespacesAndNewlines)
        let target = intent.sessionID
        let saved = await Task { try? await service.store.storyTurns(sessionID: target) }.value
        guard activeGenerateID == requestID, isViewActive, isRouteActive, session.id == target else { return }
        clearBlockedSuggestion()
        guard let saved else {
            if intent.pluginTurn == nil { recoveredPartialProse = partial.isEmpty ? nil : partial }
            setSubmitBanner("暂时无法核对存档，请先刷新回合，避免重复发送。")
            return
        }
        let sorted = saved.sorted { $0.sequence < $1.sequence }
        if sorted != turns { turns = sorted }
        refreshSwipeCandidates()
        refreshActionSuggestions()
        if let committed = sorted.first(where: { $0.id == draftID }) {
            if intent.pluginTurn == nil {
                actionDraftHolder.store.clearIfCommitted { $0 == committed.id }
                recoveredPartialProse = nil
            }
            markCommitted(committed.id)
            triggerLoadPendingMemory()
            setSubmitBanner("第 \(committed.sequence) 幕正文已保存，后续处理已停止。")
            return
        }
        if intent.pluginTurn == nil { recoveredPartialProse = partial.isEmpty ? nil : partial }
        if error is CancellationError || Task.isCancelled {
            setSubmitBanner("已停止生成，存档中没有本次回合。")
            return
        }
        if Self.isToolCallingUnsupportedError(error) {
            toolCallingUnsupportedAlertMessage = "当前模型渠道不支持工具调用，本次续写未保存。请关闭工具模式或更换模型后重试。"
        }
        let failure = StoryAuxiliaryModelFailure(kind: .chat, sessionID: target, taskName: "主对话续写", modelName: nil, error: error)
        if intent.pluginTurn != nil {
            setSubmitBanner("插件发言未保存，请在原面板重新发起：\(failure.message)")
            return
        }
        failedIntents[failure.id] = intent
        StoryAuxiliaryModelNoticeCenter.shared.report(failure)
        setSubmitBanner("本次生成未保存：\(failure.message)", retryTitle: "重试发送") { retryFailureFromQueue(failure) }
    }

    private static func resolveChatModel(_ profileID: UUID?) -> StoryModelConfiguration? {
        if let profileID { return try? StoryModelVault.loadConfiguration(forProfileID: profileID) }
        return try? StoryModelVault.load()
    }

    private func discardPreview() {
        if let intent = pendingIntent {
            StoryPersistentWebHostPool.shared.finishGeneration(sessionID: intent.sessionID, requestID: intent.requestID)
        }
        pendingIntent = nil
        pendingDraft = nil
        pendingDraftPreparedConfig = nil
        groupRound = nil
        groupModel = nil
    }

    private func claimPluginTurn(_ request: StoryPluginTurnRequest) {
        guard request.session.id == session.id, isViewActive, isRouteActive, scenePhase == .active,
              !isBusyWithTurn, hasLoadedTurns, !isLoadingTurns, loadErrorMessage == nil,
              pendingDraft == nil, quickDecision == nil, quickReview == nil, proposal == nil,
              groupRound == nil, stagedGroup == nil, postReplyHookTask == nil, !isCheckingCommit,
              request.claim(effectiveSession, turns: turns) else { return }
        let input = request.input
        let newLine = input.type == .normal
        triggerPrepareRemoteGeneration(
            forcePreview: true, generationType: input.type,
            replacingTurnID: newLine ? nil : input.tipID,
            speakerOnly: newLine && input.action.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            pluginTurn: request
        )
    }

    private func triggerPrepareRemoteGeneration(
        forcePreview: Bool = false,
        generationType: StoryGenerationType = .normal,
        replacingTurnID: UUID? = nil,
        speakerOnly: Bool = false,
        rewrite: Bool = false,
        speakerOverride: UUID? = nil,
        roundStep: StoryGroupRound.Step? = nil,
        pluginTurn: StoryPluginTurnRequest? = nil
    ) {
        var began = false
        defer { if !began { pluginTurn?.end() } }
        guard isViewActive, isRouteActive, !isBusyWithTurn, hasLoadedTurns, !isLoadingTurns, loadErrorMessage == nil,
              pendingDraft == nil, let service = model.service else { return }
        if let replacingTurnID {
            guard let last = turns.last, last.id == replacingTurnID, last.canContinueReply else { return }
        }
        let generationType: StoryGenerationType = generationType == .normal && replacingTurnID != nil
            ? .regenerate : generationType
        let actionText: String
        if speakerOnly || generationType == .continue {
            actionText = ""
        } else if replacingTurnID != nil && !rewrite {
            actionText = turns.last?.userText ?? ""
        } else {
            actionText = pluginTurn?.input.action ?? trimmedAction
            guard !actionText.isEmpty || generationType == .impersonate else { return }
        }
        if roundStep == nil { groupRound = nil }
        let currentSession: StorySession
        if let pluginTurn {
            currentSession = pluginTurn.session
        } else if let speakerOverride {
            guard let requested = effectiveSession.selectingGroupMember(speakerOverride) else {
                groupRound = nil
                setSubmitBanner("所选人物已不在场。")
                return
            }
            currentSession = requested
        } else {
            currentSession = effectiveSession.selectingSpeaker(for: actionText, turns: turns, generationType: generationType)
        }
        if let issue = currentSession.speakerSelectionIssue { submitBannerMessage = issue; return }
        let profileID = currentSession.speakerProfileID
        guard let config = Self.resolveChatModel(profileID) else {
            if profileID != nil {
                submitBannerMessage = "「\(currentSession.characterName)」绑定的模型已不可用，请在玩家与群聊角色中重新选择。"
            } else {
                modelConfig = nil
                if pluginTurn == nil { isPresentingModelConfig = true }
                submitBannerMessage = "请先配置对话模型。"
            }
            return
        }
        if profileID == nil { modelConfig = config }
        let intent = GenerationIntent(sessionID: session.id, presetID: effectiveActivePresetID, action: actionText, type: generationType,
                                      replacingTurnID: replacingTurnID, speakerOnly: speakerOnly, rewrite: rewrite,
                                      speakerOverride: speakerOverride, roundStep: roundStep, pluginTurn: pluginTurn)
        let expectedCount = turns.count
        let usesHistoryOnly = generationType == .impersonate || generationType == .quiet
        let reqID = intent.requestID

        activePrepareID = reqID
        pendingRetrieval = nil
        isPreparingDraft = true
        submitBannerMessage = nil
        clearBlockedSuggestion()
        isActionFocused = false
        if isIllustratingOpening {
            autoIllustratedOpeningSignatures.removeAll()
            directorRunID = UUID()
            directorTask?.cancel()
            directorTask = nil
            isIllustratingOpening = false
        }
        prepareTask?.cancel()

        prepareTask = Task { @MainActor in
            let lifecycleToken = StoryActiveRequestLifecycle.shared.begin(reason: "story.prepare")
            var handedOff = false
            defer {
                StoryActiveRequestLifecycle.shared.end(lifecycleToken)
                if !handedOff {
                    pluginTurn?.end()
                    StoryPersistentWebHostPool.shared.finishGeneration(sessionID: currentSession.id, requestID: reqID)
                    if let roundStep, groupRound?.next == roundStep { groupRound?.pause() }
                }
                if activePrepareID == reqID {
                    isPreparingDraft = false
                    activePrepareID = nil
                    prepareTask = nil
                }
            }
            do {
                // A fast next send must not revoke the previous page's write
                // eligibility before MESSAGE_RECEIVED or CHAT_CHANGED finishes.
                await postReplyHookTask?.value
                await chatChangedHookTask?.value
                guard !Task.isCancelled, activePrepareID == reqID, isViewActive, isRouteActive,
                      session.id == currentSession.id else { return }
                guard expectedCount == turns.count, replacingTurnID == nil || turns.last?.id == replacingTurnID,
                      pluginTurn.map({ !$0.finished && $0.expected == turns && $0.session == effectiveSession }) ?? true else {
                    throw StoryTurnError.staleCount
                }
                if replacingTurnID != nil, !rewrite, generationType != .continue,
                   !(turns.last?.userText ?? "").utf8.elementsEqual(actionText.utf8) {
                    submitBannerMessage = "上一条玩家发言已经更新，请核对后重抽。"
                    return
                }
                let turnsForHooks = replacingTurnID != nil && generationType != .continue ? Array(turns.dropLast()) : turns
                var tavern = StoryTavernConfiguration()
                tavern.pluginContinuation = pluginTurn?.continuation
                tavern.characterName = currentSession.characterName
                tavern.generationType = generationType
                tavern.requestSpeakerOnly = speakerOnly
                if !StoryXiaoBaiXRuntimeSettings.variableSystemEnabled() {
                    tavern.plugins.removeAll { $0 is StoryVariablePlugin }
                }
                if !usesHistoryOnly && !currentSession.isPureTavern {
                    tavern.plugins.append(StoryRecurringAnalysisSettings.makePlugin())
                }
                tavern.toolModeEnabled = StoryTavernToolModeSettings.isEnabled()
                let allowRemoteRecall = !forcePreview && config.directStorySend && profileID == nil
                    && !currentSession.isPureTavern && !usesHistoryOnly && !speakerOnly
                    && generationType == .normal && replacingTurnID == nil && !turnsForHooks.isEmpty
                tavern.vectorMemory = try await StoryVectorMemorySettings.makeConfig(for: config, allowRemote: allowRemoteRecall)
                try Task.checkCancellation()
                let enabledPlugins = StoryDeclarativePluginSettings.enabledPlugins()
                tavern.declarativePlugins = enabledPlugins.compactMap(\.nativeDeclarations)
                var resolvedPreset: StoryPresetVersion?
                if let activeID = intent.presetID {
                    resolvedPreset = try await service.store.storyPreset(id: activeID)
                } else {
                    resolvedPreset = nil
                }
                let hasBackgroundPresetHooks = StoryTavernHostPlan.hasWork(preset: resolvedPreset, sessionID: currentSession.id)
                let hasEnabledPluginScripts = enabledPlugins.contains(where: {
                    !($0.scriptSource?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                }) || !(currentSession.speakerCard?.enabledHelperScripts ?? []).isEmpty
                guard !Task.isCancelled, activePrepareID == reqID else { return }
                let usesHooks = !usesHistoryOnly && (hasBackgroundPresetHooks || hasEnabledPluginScripts)
                StoryPersistentWebHostPool.shared.prepareGeneration(session: currentSession, requestID: reqID, usesHooks: usesHooks)
                let selection = self.replies(for: currentSession)
                let replies = !usesHistoryOnly && selection.contains(where: \.participatesInGeneration) ? selection : []
                if usesHooks || !replies.isEmpty {
                    let workspace = try await service.store.storyTavernHookWorkspace(
                        for: currentSession, requestID: reqID, turns: turnsForHooks,
                        rewindingLast: generationType == .continue ? nil : replacingTurnID,
                        action: actionText, preset: resolvedPreset, runtime: config.runtime,
                        quickReplies: replies, browserEvents: usesHooks, pluginContinuation: tavern.pluginContinuation
                    )
                    guard !Task.isCancelled, activePrepareID == reqID else { return }
                    tavern.hookWorkspace = workspace
                    if !workspace.rewinding { tavern.worldBookGroupNames = StoryWorldBookGroupSettings.loadMap() }
                    tavern.webHookRequestID = reqID
                    tavern.requiresBrowserProcessing = hasBackgroundPresetHooks
                        && resolvedPreset?.needsBrowserProcessing(allowTools: tavern.toolModeEnabled) == true
                        && config.runtime.protocolSettings.kind == .chat && StoryPluginBridgeSettings.isVirtualFetchBridgeActive()
                    if usesHooks {
                        resolvedPreset = await StoryPresetScriptHookRunner.applyPreGenerationHooks(
                            requestID: reqID,
                            session: currentSession,
                            preset: resolvedPreset,
                            turns: try tavern.pluginContinuation?.projecting(turnsForHooks, in: currentSession) ?? turnsForHooks,
                            modelName: config.model,
                            generationType: generationType,
                            service: service,
                            workspace: workspace
                        )
                    }
                    guard !Task.isCancelled, activePrepareID == reqID else { return }
                    guard !workspace.isSealed, resolvedPreset?.summary.id == intent.presetID else {
                        workspace.cancel()
                        throw StoryGenerationError.browserUnavailable
                    }
                    if workspace.quickReplyChangedInput { tavern.vectorMemory.remote = nil }
                }
                guard !Task.isCancelled, activePrepareID == reqID else { return }
                tavern.hookWorkspace?.lockPlayerText()
                let judgedInput: String
                if let workspace = tavern.hookWorkspace {
                    judgedInput = workspace.pendingUser?.action ?? ""
                } else if let replacingTurnID, let tip = turns.last, tip.id == replacingTurnID,
                          tip.userText?.utf8.elementsEqual(actionText.utf8) == true {
                    judgedInput = currentSession.heardTurn(tip).userText ?? ""
                } else { judgedInput = actionText }
                var diceRuling: StoryFateDiceRollResult? = nil
                if pluginTurn == nil, fateDiceEnabled, !currentSession.isPureTavern, !usesHistoryOnly, !judgedInput.isEmpty,
                   tavern.hookWorkspace?.quickReplyChangedInput != true {
                    if StoryFateDiceSettings.executionMode() == .inlineSingleRequest {
                        diceRuling = StoryFateDiceJudge.inlineRuling(profile: currentSession.profile)
                    } else {
                        submitBannerMessage = "正在判定局势…"
                        let history = currentSession.heardTurns(turnsForHooks)
                        let previous = history.last(where: { !$0.isSystem && $0.assistantText != nil })
                        let previousEnding = String((previous?.assistantText ?? currentSession.displayOpening ?? "").suffix(400))
                        diceRuling = await StoryFateDiceJudge.judge(
                            previousEnding: previousEnding,
                            action: judgedInput,
                            profile: currentSession.profile
                        )
                        guard !Task.isCancelled,
                              activePrepareID == reqID,
                              isViewActive,
                              isRouteActive,
                              session.id == currentSession.id else { return }
                        if submitBannerMessage == "正在判定局势…" {
                            submitBannerMessage = nil
                        }
                    }
                }
                if tavern.vectorMemory.remote != nil {
                    pendingRetrieval = "正在检索 · " + tavern.vectorMemory.retrievalSummary
                }
                let draft = try await service.prepareStoryGeneration(
                    session: currentSession,
                    expectedCount: expectedCount,
                    action: actionText,
                    configuration: config,
                    preset: resolvedPreset,
                    tavern: tavern,
                    diceRuling: diceRuling,
                    replacingLatestTurnID: replacingTurnID
                )
                guard !Task.isCancelled,
                      activePrepareID == reqID,
                      isViewActive,
                      isRouteActive,
                      session.id == currentSession.id else { return }

                guard intent.presetID == effectiveActivePresetID else {
                    submitBannerMessage = "已切换预设，请用当前预设重新预览。"
                    return
                }
                let latestConfig = Self.resolveChatModel(profileID)
                if profileID == nil { modelConfig = latestConfig }
                guard let latestConfig else {
                    submitBannerMessage = "模型配置已删除或不可用，请重新配置后再发送。"
                    return
                }
                let isSameConfig = (latestConfig == config)
                let isTimeoutOnlyChange = !isSameConfig && Self.isTimeoutOnlyConfigurationChange(from: config, to: latestConfig)
                guard isSameConfig || isTimeoutOnlyChange else {
                    submitBannerMessage = "模型配置已发生变化，请重新预览后再发送。"
                    return
                }
                let effectiveDraft = isSameConfig ? draft : draft.withUpdatedRuntime(latestConfig.runtime)
                if let roundStep {
                    guard let round = groupRound, round.next == roundStep else { return }
                    guard round.canStart(in: effectiveSession, turns: turns, draft: trimmedAction) else {
                        groupRound = nil
                        setSubmitBanner("发言顺序或行动已变化，请重新安排。")
                        return
                    }
                }
                if let pluginTurn {
                    guard scenePhase == .active, turns == pluginTurn.expected, effectiveSession == pluginTurn.session,
                          await pluginTurn.review(effectiveDraft), !Task.isCancelled, !pluginTurn.finished,
                          activePrepareID == reqID, isViewActive, isRouteActive, scenePhase == .active,
                          turns == pluginTurn.expected, effectiveSession == pluginTurn.session else { return }
                    handedOff = true
                    isPreparingDraft = false
                    activePrepareID = nil
                    prepareTask = nil
                    startRemoteGeneration(draft: effectiveDraft, intent: intent,
                                          requireDirectApproval: false, preparedConfig: latestConfig)
                    return
                }
                let roundMaySend = roundStep == nil || (groupRound?.automatic == true && scenePhase == .active
                    && (roundStep?.playerAction != nil || trimmedAction == groupDraftRemainder)
                    && groupModel == latestConfig && !blocksDicePresentation && !isActionFocused)
                handedOff = true
                if !forcePreview, roundMaySend, profileID == nil, effectiveDraft.writesTurn,
                   !effectiveDraft.contextReport.exceedsEstimate, !effectiveDraft.requiresQuickReplyReview,
                   effectiveDraft.browserNotice == nil || effectiveDraft.requiresBrowserProcessing,
                   latestConfig.directStorySend {
                    isPreparingDraft = false
                    activePrepareID = nil
                    prepareTask = nil
                    startRemoteGeneration(
                        draft: effectiveDraft,
                        intent: intent,
                        requireDirectApproval: true,
                        preparedConfig: latestConfig
                    )
                } else {
                    groupRound?.pause()
                    pendingIntent = intent
                    pendingDraftPreparedConfig = latestConfig
                    pendingDraft = effectiveDraft
                }
            } catch is CancellationError {
                return
            } catch let turnError as StoryTurnError where turnError == .staleCount {
                guard !Task.isCancelled,
                      activePrepareID == reqID,
                      isViewActive,
                      isRouteActive,
                      session.id == currentSession.id else { return }
                if let store = model.service?.store,
                   let refreshed = try? await store.storyTurns(sessionID: currentSession.id) {
                    guard !Task.isCancelled,
                          activePrepareID == reqID,
                          isViewActive,
                          isRouteActive,
                          session.id == currentSession.id else { return }
                    let sorted = refreshed.sorted { $0.sequence < $1.sequence }
                    let changed = sorted != turns
                    if changed {
                        turns = sorted
                        hasLoadedTurns = true
                        refreshActionSuggestions()
                        triggerLoadPendingMemory()
                        submitBannerMessage = "已自动同步最新回合（共 \(sorted.count) 幕），请再次发送。"
                    } else {
                        submitBannerMessage = "回合状态校验不一致（当前与存档均为 \(turns.count) 幕），请尝试刷新回合或重新进入本局后再试。"
                    }
                } else {
                    submitBannerMessage = "未能同步最新回合状态，请稍后刷新回合后再试。"
                }
            } catch {
                guard !Task.isCancelled,
                      activePrepareID == reqID,
                      isViewActive,
                      isRouteActive,
                      session.id == currentSession.id else { return }
                if let store = model.service?.store {
                    let refreshed = try? await store.storyTurns(sessionID: currentSession.id)
                    guard !Task.isCancelled,
                          activePrepareID == reqID,
                          isViewActive,
                          isRouteActive,
                          session.id == currentSession.id else { return }
                    if let refreshed {
                        let sorted = refreshed.sorted { $0.sequence < $1.sequence }
                        if sorted != turns {
                            turns = sorted
                            refreshActionSuggestions()
                            submitBannerMessage = "已自动同步最新回合，请再次发送。"
                            return
                        }
                    }
                }
                submitBannerMessage = "未能准备模型请求：\(error.localizedDescription)"
            }
        }
        began = true
        pluginTurn?.track(prepareTask)
    }

    private static func isTimeoutOnlyConfigurationChange(
        from base: StoryModelConfiguration,
        to latest: StoryModelConfiguration
    ) -> Bool {
        var normalizedLatest = latest
        normalizedLatest.runtime.firstTokenTimeoutSeconds = base.runtime.firstTokenTimeoutSeconds
        normalizedLatest.runtime.totalTimeoutSeconds = base.runtime.totalTimeoutSeconds
        return normalizedLatest == base
    }

    private func startRemoteGeneration(
        draft: StoryGenerationDraft,
        intent: GenerationIntent,
        requireDirectApproval: Bool,
        preparedConfig: StoryModelConfiguration? = nil
    ) {
        var started = false
        defer {
            if !started {
                intent.pluginTurn?.end()
                StoryPersistentWebHostPool.shared.finishGeneration(sessionID: intent.sessionID, requestID: intent.requestID)
                if let step = intent.roundStep, groupRound?.next == step { groupRound?.pause() }
            }
        }
        guard intent.sessionID == session.id, isViewActive,
              isRouteActive,
              !isGeneratingRemote,
              !isMemoryWorkBusy,
              !isDeletingSession,
              let service = model.service else { return }

        guard intent.presetID == effectiveActivePresetID else {
            submitBannerMessage = "已切换预设，请用当前预设重新预览。"
            return
        }
        let latestReplies = StoryQuickReplySetStore.load(for: draft.speakingSession).resolving(StoryQuickActionSettings.loadAll())
        guard draft.matchesQuickReplies(latestReplies) else {
            submitBannerMessage = "快捷回复集合或触发设置已变更，请按当前设置重新预览。"
            return
        }
        guard let latestConfig = Self.resolveChatModel(draft.speakerProfileID) else {
            if draft.speakerProfileID == nil { modelConfig = nil }
            submitBannerMessage = "模型配置已删除或不可用，请重新配置后再发送。"
            return
        }
        if draft.speakerProfileID == nil { modelConfig = latestConfig }
        let effectiveDraft: StoryGenerationDraft
        if let preparedConfig {
            if latestConfig == preparedConfig {
                effectiveDraft = draft
            } else if Self.isTimeoutOnlyConfigurationChange(from: preparedConfig, to: latestConfig) {
                effectiveDraft = draft.withUpdatedRuntime(latestConfig.runtime)
            } else {
                submitBannerMessage = "模型配置已发生变化，请重新预览后再发送。"
                return
            }
        } else if draft.matchesFrozenConfiguration(latestConfig) {
            effectiveDraft = draft
        } else {
            submitBannerMessage = "模型配置已发生变化，请重新预览后再发送。"
            return
        }

        let targetSessionID = session.id
        let reqID = UUID()

        activeGenerateID = reqID
        isGeneratingRemote = true
        if intent.pluginTurn == nil, effectiveDraft.writesTurn, !intent.speakerOnly, intent.type == .normal || intent.rewrite {
            actionDraftHolder.store.sending(intent.action, as: effectiveDraft.id)
        }
        isCheckingCommit = false
        streamingHolder.store.begin(actionText: effectiveDraft.currentPlayerInput)
        submitBannerMessage = nil
        clearBlockedSuggestion()
        atmospherePulse &+= 1
        generateTask?.cancel()
        dicePresentation = nil

        started = true
        generateTask = Task { @MainActor in
            var handedToHooks = false
            defer {
                if !handedToHooks { intent.pluginTurn?.end() }
                StoryPersistentWebHostPool.shared.finishGeneration(sessionID: targetSessionID, requestID: intent.requestID)
            }
            guard activeGenerateID == reqID, session.id == targetSessionID else { return }
            let lifecycleToken = StoryActiveRequestLifecycle.shared.begin(reason: "story.generate")
            let startedAt = ProcessInfo.processInfo.systemUptime
            defer {
                StoryActiveRequestLifecycle.shared.end(lifecycleToken)
                if dicePresentation?.requestID == reqID { dicePresentation = nil }
                if activeGenerateID == reqID {
                    isCheckingCommit = false
                    isGeneratingRemote = false
                    activeGenerateID = nil
                    generateTask = nil
                    streamingHolder.store.reset()
                }
            }
            do {
                try Task.checkCancellation()
                if let result = effectiveDraft.diceRuling, fateDiceEnabled,
                   StoryFateDiceSettings.displayMode() == .overlay, !blocksDicePresentation,
                   !settingsPresentationHolder.store.isPresented {
                    dicePresentation = DicePresentation(sessionID: targetSessionID, requestID: reqID, result: result)
                } else {
                    StoryHaptics.impact(.medium)
                }
                let onPartial: @Sendable (String) async -> Void = { cumulativeText in
                    await MainActor.run {
                        guard !Task.isCancelled,
                              activeGenerateID == reqID,
                              isViewActive,
                              isRouteActive,
                              session.id == targetSessionID else { return }
                        if !cumulativeText.isEmpty, dicePresentation?.requestID == reqID { dicePresentation = nil }
                        streamingHolder.store.update(narration: cumulativeText)
                    }
                }
                let newTurn: StoryTurn
                if requireDirectApproval {
                    newTurn = try await service.generateStoryTurn(
                        effectiveDraft,
                        requireDirectApproval: true,
                        onPartial: onPartial
                    )
                } else {
                    newTurn = try await service.generateStoryTurn(
                        effectiveDraft,
                        onPartial: onPartial
                    )
                }
                let durationMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)
                StoryRequestLogCenter.shared.recordSuccess(sessionID: targetSessionID, role: .chat, durationMs: durationMs)
                if Task.isCancelled {
                    await resolveInterruptedGeneration(service: service, draftID: effectiveDraft.id, requestID: reqID,
                                                       intent: intent, error: CancellationError())
                    return
                }
                guard activeGenerateID == reqID, isViewActive, isRouteActive, session.id == targetSessionID else { return }

                // Atomically swap out the streaming draft card and insert the committed turn
                // in one MainActor transaction to avoid flicker and scroll jumping.
                if activeGenerateID == reqID {
                    isCheckingCommit = false
                    isGeneratingRemote = false
                    activeGenerateID = nil
                    generateTask = nil
                    streamingHolder.store.reset()
                }
                if !effectiveDraft.writesTurn {
                    isActionFocused = false
                    proposal = StoryDraftProposal(title: effectiveDraft.generationType == .quiet ? "场外答复" : "拟一条玩家消息",
                                                  text: newTurn.narration)
                    return
                }
                if let idx = turns.firstIndex(where: { $0.sequence == newTurn.sequence || $0.id == effectiveDraft.replacingTurnID || $0.id == newTurn.id }) {
                    turns[idx] = newTurn
                } else {
                    turns.append(newTurn)
                    turns.sort { $0.sequence < $1.sequence }
                }
                if let badge = effectiveDraft.diceRuling?.badgeText {
                    fateDiceBadgesByTurnID[newTurn.id] = badge
                }
                refreshSwipeCandidates()
                refreshStateAnchorAndShifts()
                triggerLoadTavernState()
                if intent.pluginTurn == nil {
                    actionDraftHolder.store.clearIfCommitted { $0 == newTurn.id }
                    recoveredPartialProse = nil
                }
                atmospherePulse &+= 1
                markCommitted(newTurn.id)
                refreshActionSuggestions()
                triggerLoadPendingMemory()
                refreshSettingsBadgeSnapshot()
                let sentUserMessage = intent.replacingTurnID == nil && newTurn.userText != nil
                let postReplySession = effectiveDraft.speakingSession
                let postReplyTurns = turns
                let postReplyText = newTurn.narration
                StoryPersistentWebHostPool.shared.finishGeneration(sessionID: targetSessionID, requestID: intent.requestID)
                let postReplyPresetID = intent.presetID
                let hookID = UUID()
                postReplyHookID = hookID
                postReplyHookTask?.cancel()
                handedToHooks = true
                postReplyHookTask = Task { @MainActor in
                    var deliveredText: String?
                    defer {
                        intent.pluginTurn?.end(result: deliveredText)
                        if postReplyHookID == hookID {
                            postReplyHookTask = nil
                        }
                    }
                    var postReplyPreset: StoryPresetVersion?
                    if let postReplyPresetID {
                        postReplyPreset = try? await service.store.storyPreset(id: postReplyPresetID)
                    }
                    guard !Task.isCancelled,
                          postReplyHookID == hookID,
                          isViewActive,
                          isRouteActive,
                          session.id == postReplySession.id, postReplyPresetID == effectiveActivePresetID,
                          postReplyPreset?.summary.id == postReplyPresetID else { return }
                    let updatedTurns = await StoryPresetScriptHookRunner.applyPostReplyHooks(
                        session: postReplySession,
                        preset: postReplyPreset,
                        turns: postReplyTurns,
                        replyText: postReplyText,
                        sentUserMessage: sentUserMessage && !effectiveDraft.projectedPlayerMessage,
                        modelName: effectiveDraft.model,
                        service: service
                    )
                    guard !Task.isCancelled,
                          postReplyHookID == hookID,
                          isViewActive,
                          isRouteActive,
                          session.id == postReplySession.id else { return }
                    applyHookUpdatedTurns(updatedTurns, basedOn: postReplyTurns)
                    triggerLoadTavernState()
                    postReplyHookTask = nil
                    if intent.pluginTurn != nil, let tip = turns.last, tip.id == newTurn.id,
                       tip.canContinueReply, !postReplySession.heardTurn(tip).isHearingProjection {
                        deliveredText = tip.narration
                    }
                    queueQuickReplies(sentUserMessage ? [.user, .assistant] : [.assistant], actingAs: postReplySession)
                    if let step = intent.roundStep {
                        finishGroupStep(step, insertedID: newTurn.id)
                    }
                }
                if intent.pluginTurn == nil, StoryInlineImageGuidance.mode() == .directorAPI {
                    enqueueDirector(turn: newTurn, draft: effectiveDraft, hook: postReplyHookTask)
                }
            } catch {
                let durationMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)
                if error is CancellationError || Task.isCancelled {
                    StoryRequestLogCenter.shared.recordCancelled(sessionID: targetSessionID, role: .chat, durationMs: durationMs)
                } else {
                    StoryRequestLogCenter.shared.recordFailure(sessionID: targetSessionID, role: .chat, error: error, durationMs: durationMs)
                }
                await resolveInterruptedGeneration(service: service, draftID: effectiveDraft.id, requestID: reqID,
                                                   intent: intent, error: error)
            }
        }
        intent.pluginTurn?.track(generateTask)
    }

    private func triggerLoadTurns() {
        guard isViewActive, isRouteActive, let store = model.service?.store else { return }
        let generation = UUID()
        let targetSessionID = session.id
        loadGeneration = generation
        loadTask?.cancel()
        isLoadingTurns = true
        loadErrorMessage = nil
        currentSuggestions = []
        currentSuggestionScope = nil
        clearBlockedSuggestion()

        loadTask = Task { @MainActor in
            defer {
                if loadGeneration == generation {
                    isLoadingTurns = false
                    loadTask = nil
                }
            }
            do {
                let loaded = try await store.storyTurns(sessionID: targetSessionID)
                guard !Task.isCancelled,
                      loadGeneration == generation,
                      isViewActive,
                      isRouteActive,
                      session.id == targetSessionID else { return }
                turns = loaded.sorted { $0.sequence < $1.sequence }
                actionDraftHolder.store.clearIfCommitted { id in loaded.contains { $0.id == id } }
                refreshSwipeCandidates()
                hasLoadedTurns = true
                isLoadingTurns = false
                loadTask = nil
                scheduleTurnRenderPrewarm()
                refreshActionSuggestions()
                triggerLoadPendingMemory()
                triggerLoadTavernState()
                refreshSettingsBadgeSnapshot(debounced: true)
                triggerChatChangedHooksIfNeeded()
                queueQuickReplies(StoryQuickReplyLaunch.shared.events(for: targetSessionID, empty: turns.isEmpty))
                if turns.isEmpty, let customOpening = displayedCustomOpening {
                    triggerAutoIllustrateOpeningIfNeeded(customOpening)
                }
            } catch {
                guard !Task.isCancelled,
                      loadGeneration == generation,
                      isViewActive,
                      isRouteActive,
                      session.id == targetSessionID else { return }
                loadErrorMessage = error.localizedDescription
            }
        }
    }

    private func scheduleTurnRenderPrewarm() {
        renderPrewarmTask?.cancel()
        let targetSessionID = session.id
        let limit = StoryTurnFoldPolicy.normalizedLimit(UserDefaults.standard.object(forKey: StoryTurnFoldPolicy.storageKey) as? Int ?? StoryTurnFoldPolicy.defaultLimit)
        let turnsSnapshot = Array(turns.suffix(limit == 0 ? 16 : min(16, limit)))
        guard !turnsSnapshot.isEmpty else {
            renderPrewarmTask = nil
            return
        }
        let latestSequence = turns.last?.sequence ?? turnsSnapshot.last?.sequence ?? 0
        let pipeline = displayRegexPipeline
        let fingerprint = displayRegexFingerprint
        renderPrewarmTask = Task { @MainActor in
            defer {
                if !Task.isCancelled {
                    renderPrewarmTask = nil
                }
            }
            let depths = pipeline.hasDisplayDepthFilter ? StoryRegexPipeline.visibleMessageDepths(in: turnsSnapshot) : nil
            for (index, turn) in turnsSnapshot.reversed().enumerated() {
                guard !Task.isCancelled, isViewActive, isRouteActive, session.id == targetSessionID else { return }
                _ = turnRenderCacheHolder.cache.render(
                    turnID: turn.id,
                    narration: turn.narration,
                    depth: max(0, latestSequence - turn.sequence),
                    messageDepth: depths?[turn.sequence].narration,
                    playerText: turn.isSystem ? nil : turn.userText,
                    playerDepth: depths?[turn.sequence].action,
                    pipeline: pipeline.forHistory(turn),
                    regexFingerprint: fingerprint
                )
                if index % 4 == 3 {
                    await Task.yield()
                }
            }
        }
    }

    private func applyHookUpdatedTurns(_ updatedTurns: [StoryTurn], basedOn source: [StoryTurn]) {
        guard !updatedTurns.isEmpty else { return }
        let before = Dictionary(source.map { ($0.id, $0) }, uniquingKeysWith: { _, newer in newer })
        let updatesByID = Dictionary(updatedTurns.map { ($0.id, $0) }, uniquingKeysWith: { _, newer in newer })
        var didChange = false
        for idx in turns.indices {
            // A live edit may have arrived after the page saved its batch but
            // before it returned. Only apply to exactly the row it started from.
            if let replacement = updatesByID[turns[idx].id], replacement != turns[idx],
               before[turns[idx].id] == turns[idx] {
                turns[idx] = replacement
                didChange = true
            }
        }
        if didChange {
            refreshSwipeCandidates()
            refreshActionSuggestions()
        }
    }

    private func triggerChatChangedHooksIfNeeded() {
        guard isViewActive, isRouteActive, let service = model.service else { return }
        let currentSession = effectiveSession
        let currentTurns = turns
        let activePresetID = effectiveActivePresetID
        let activeModelName = modelConfig?.model ?? (try? StoryModelVault.load())?.model
        let hasEnabledPluginScripts = StoryDeclarativePluginSettings.enabledPlugins().contains(where: {
            !($0.scriptSource?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }) || !(currentSession.speakerCard?.enabledHelperScripts ?? []).isEmpty
        let hookID = UUID()
        chatChangedHookID = hookID
        chatChangedHookTask?.cancel()
        chatChangedHookTask = nil
        guard activePresetID != nil || hasEnabledPluginScripts ||
                StoryTavernHostPlan.hasWork(preset: nil, sessionID: currentSession.id) else { return }
        chatChangedHookTask = Task { @MainActor in
            defer {
                if chatChangedHookID == hookID {
                    chatChangedHookTask = nil
                    if !Task.isCancelled { presentPendingHostDraft() }
                }
            }
            var resolvedPreset: StoryPresetVersion?
            if let activePresetID {
                resolvedPreset = try? await service.store.storyPreset(id: activePresetID)
            }
            guard !Task.isCancelled,
                  chatChangedHookID == hookID,
                  isViewActive, isRouteActive, activePresetID == effectiveActivePresetID,
                  resolvedPreset?.summary.id == activePresetID, session.id == currentSession.id else { return }
            let hasBackgroundPresetHooks = StoryTavernHostPlan.hasWork(preset: resolvedPreset, sessionID: currentSession.id)
            guard hasBackgroundPresetHooks || hasEnabledPluginScripts else { return }
            let updatedTurns = await StoryPresetScriptHookRunner.applyChatChangedHooks(
                session: currentSession,
                preset: resolvedPreset,
                turns: currentTurns,
                modelName: activeModelName,
                service: service
            )
            guard !Task.isCancelled,
                  chatChangedHookID == hookID,
                  isViewActive,
                  isRouteActive,
                  session.id == currentSession.id else { return }
            applyHookUpdatedTurns(updatedTurns, basedOn: currentTurns)
            triggerLoadTavernState()
        }
    }

    // MARK: - Tavern State (Branch Variables & Display Regex)

    private struct BranchMeterValue: Equatable {
        let currentText: String
        let maxText: String?
        let progress: Double
        let isNegative: Bool
        let isExceeded: Bool
        let accessibilitySummary: String
    }

    private enum BranchVariableDisplayKind: Equatable {
        case meter(BranchMeterValue)
        case capsule(String)
        case detail(String)
    }

    private struct BranchVariableItem: Identifiable, Equatable {
        let key: String
        let rawValue: String
        let displayKind: BranchVariableDisplayKind

        var id: String { key }
    }

    private static func parseStrictFiniteDouble(_ text: String) -> Double? {
        guard !text.isEmpty else { return nil }
        var index = text.startIndex
        if text[index] == "+" || text[index] == "-" {
            index = text.index(after: index)
        }
        guard index < text.endIndex else { return nil }
        var hasDigit = false
        var hasDot = false
        while index < text.endIndex {
            let ch = text[index]
            if ch >= "0" && ch <= "9" {
                hasDigit = true
            } else if ch == "." && !hasDot {
                hasDot = true
            } else {
                return nil
            }
            index = text.index(after: index)
        }
        guard hasDigit, let value = Double(text), value.isFinite else { return nil }
        return value
    }

    private static func parseBranchVariableValue(_ rawValue: String) -> BranchVariableDisplayKind {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .detail("—") }

        let normalizedSlash = trimmed.replacingOccurrences(of: "／", with: "/")
        if normalizedSlash.contains("/") {
            let parts = normalizedSlash.split(separator: "/", omittingEmptySubsequences: false)
            if parts.count == 2 {
                let leftText = parts[0].trimmingCharacters(in: .whitespaces)
                let rightText = parts[1].trimmingCharacters(in: .whitespaces)
                if let current = parseStrictFiniteDouble(leftText),
                   let maximum = parseStrictFiniteDouble(rightText),
                   maximum > 0 {
                    let clamped = min(max(current / maximum, 0), 1)
                    let percent = Int((clamped * 100).rounded())
                    return .meter(
                        BranchMeterValue(
                            currentText: leftText,
                            maxText: rightText,
                            progress: clamped,
                            isNegative: current < 0,
                            isExceeded: current > maximum,
                            accessibilitySummary: "\(leftText) / \(rightText)，约 \(percent)%"
                        )
                    )
                }
            }
        }

        let hasPercentSuffix = trimmed.hasSuffix("%") || trimmed.hasSuffix("％")
        let numericCandidate = hasPercentSuffix
            ? String(trimmed.dropLast()).trimmingCharacters(in: .whitespaces)
            : trimmed
        if let value = parseStrictFiniteDouble(numericCandidate) {
            let clamped = min(max(value / 100.0, 0), 1)
            let labelText = hasPercentSuffix ? "\(numericCandidate)%" : numericCandidate
            return .meter(
                BranchMeterValue(
                    currentText: labelText,
                    maxText: nil,
                    progress: clamped,
                    isNegative: value < 0,
                    isExceeded: value > 100,
                    accessibilitySummary: labelText
                )
            )
        }

        if !trimmed.contains(where: \.isNewline), trimmed.count <= 12 {
            return .capsule(trimmed)
        }
        return .detail(trimmed)
    }

    private var parsedBranchVariables: [BranchVariableItem] {
        branchVariables.keys.sorted().map { key in
            let raw = branchVariables[key] ?? ""
            return BranchVariableItem(
                key: key,
                rawValue: raw,
                displayKind: Self.parseBranchVariableValue(raw)
            )
        }
    }

    private func refreshStateAnchorAndShifts() {
        let anchor = StoryContinuityLedgerStore.loadStateAnchor(sessionID: session.id)
        stateAnchor = anchor
        favorabilityShifts = StoryCharacterVisualStore.lastFavorabilityShifts(sessionID: session.id)
        if !isEditingStateAnchor {
            syncStateAnchorDrafts(from: anchor)
        }
        if isViewActive && isRouteActive {
            StoryCharacterAutoPortraitCoordinator.shared.enqueueAutoPortraits(
                sessionID: session.id,
                protagonistName: effectiveSession.roleName,
                profile: effectiveSession.profile,
                worldGenre: resolvedWorldGenre
            )
        }
    }

    private func syncStateAnchorDrafts(from anchor: StoryStateAnchor) {
        draftAnchorTime = anchor.currentTime
        draftAnchorLocation = anchor.currentLocation
        draftAnchorCharacters = anchor.presentCharacters.joined(separator: "、")
        draftAnchorItems = anchor.keyItems.joined(separator: "、")
    }

    private static func parseAnchorListDraft(_ raw: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",，、;；|\n")
        return raw
            .components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private func saveManualStateAnchorEdit() {
        let effectiveIndex = max(turns.last?.sequence ?? turns.count, stateAnchor.effectiveTurnIndex)
        let updated = StoryContinuityLedgerStore.applyManualStateAnchorEdit(
            sessionID: session.id,
            effectiveTurnIndex: effectiveIndex,
            currentTime: draftAnchorTime.trimmingCharacters(in: .whitespacesAndNewlines),
            currentLocation: draftAnchorLocation.trimmingCharacters(in: .whitespacesAndNewlines),
            presentCharacters: Self.parseAnchorListDraft(draftAnchorCharacters),
            keyItems: Self.parseAnchorListDraft(draftAnchorItems)
        )
        stateAnchor = updated
        syncStateAnchorDrafts(from: updated)
        isEditingStateAnchor = false
        StoryHaptics.success()
    }

    private func removeCarriedKeyItem(_ item: String) {
        let remaining = stateAnchor.keyItems.filter { $0 != item }
        let effectiveIndex = max(turns.last?.sequence ?? turns.count, stateAnchor.effectiveTurnIndex)
        let updated = StoryContinuityLedgerStore.applyManualStateAnchorEdit(
            sessionID: session.id,
            effectiveTurnIndex: effectiveIndex,
            keyItems: remaining
        )
        stateAnchor = updated
        if !isEditingStateAnchor {
            syncStateAnchorDrafts(from: updated)
        } else {
            draftAnchorItems = updated.keyItems.joined(separator: "、")
        }
        StoryHaptics.selection()
    }

    @ViewBuilder
    private func stateAnchorAndTransitionStrip(style: StoryResolvedStyle) -> some View {
        let newLocation = stateAnchor.lastTransitionSignal?.newlyVisitedLocation?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let newCharacters = (stateAnchor.lastTransitionSignal?.newlyMetCharacters ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let hasTransitions = (newLocation != nil && !(newLocation?.isEmpty ?? true))
            || !newCharacters.isEmpty
            || !favorabilityShifts.isEmpty

        let trimmedTime = stateAnchor.currentTime.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedLocation = stateAnchor.currentLocation.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasAnchorContent = !trimmedTime.isEmpty
            || !trimmedLocation.isEmpty
            || !stateAnchor.presentCharacters.isEmpty
            || !stateAnchor.keyItems.isEmpty
            || !turns.isEmpty
            || isEditingStateAnchor

        if hasTransitions || hasAnchorContent {
            VStack(alignment: .leading, spacing: 10) {
                if hasTransitions {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            if let loc = newLocation, !loc.isEmpty {
                                transitionSignalCapsule(
                                    icon: "mappin.and.ellipse",
                                    text: "初至 · \(loc)",
                                    tint: style.accent,
                                    background: style.accentSoft
                                )
                            }
                            ForEach(newCharacters, id: \.self) { name in
                                transitionSignalCapsule(
                                    icon: "person.badge.plus",
                                    text: "初遇 · \(name)",
                                    tint: style.accent,
                                    background: style.accentSoft
                                )
                            }
                            ForEach(Array(favorabilityShifts.enumerated()), id: \.offset) { _, shift in
                                let reasonSuffix = shift.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    ? ""
                                    : "（\(shift.reason.trimmingCharacters(in: .whitespacesAndNewlines))）"
                                transitionSignalCapsule(
                                    icon: "heart.text.square",
                                    text: "\(shift.characterName) · 好感→\(shift.currentTier.displayTitle)\(reasonSuffix)",
                                    tint: style.sealAccent,
                                    background: style.sealSoft
                                )
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .accessibilityIdentifier("story.theater.transitionSignals")
                }

                if hasAnchorContent {
                    stateAnchorStripCard(
                        style: style,
                        trimmedTime: trimmedTime,
                        trimmedLocation: trimmedLocation
                    )
                }
            }
        }
    }

    private func transitionSignalCapsule(
        icon: String,
        text: String,
        tint: Color,
        background: Color
    ) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.caption2.weight(.semibold))
                .accessibilityHidden(true)
            Text(text)
                .font(.caption.weight(.medium))
                .lineLimit(1)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(background, in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(tint.opacity(0.28), lineWidth: 0.6)
        }
    }

    private func stateAnchorStripCard(
        style: StoryResolvedStyle,
        trimmedTime: String,
        trimmedLocation: String
    ) -> some View {
        let innerRadius = max(10, style.cardCornerRadius - 6)
        let summaryParts: [String] = [
            trimmedLocation.isEmpty ? nil : trimmedLocation,
            trimmedTime.isEmpty ? nil : trimmedTime,
            stateAnchor.presentCharacters.isEmpty ? nil : "\(stateAnchor.presentCharacters.count) 人在场",
            stateAnchor.keyItems.isEmpty ? nil : "\(stateAnchor.keyItems.count) 件随身"
        ].compactMap { $0 }
        let summaryLabel = summaryParts.isEmpty ? "暂无记录 · 可手动修订" : summaryParts.joined(separator: " · ")

        if !isStateAnchorExpanded && !isEditingStateAnchor {
            return AnyView(
                Button {
                    StoryHaptics.selection()
                    if reduceMotion {
                        isStateAnchorExpanded = true
                    } else {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                            isStateAnchorExpanded = true
                        }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "compass.drawing")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(style.accent)
                            .accessibilityHidden(true)
                        Text(summaryLabel)
                            .font(.caption)
                            .foregroundStyle(style.secondary)
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(style.secondary.opacity(0.8))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(style.surface, in: Capsule())
                    .overlay {
                        Capsule()
                            .strokeBorder(style.edge.opacity(0.65), lineWidth: 0.75)
                            .allowsHitTesting(false)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("story.theater.stateAnchor.toggle")
            )
        }

        return AnyView(
            VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    StoryHaptics.selection()
                    if reduceMotion {
                        isStateAnchorExpanded.toggle()
                    } else {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                            isStateAnchorExpanded.toggle()
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "compass.drawing")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(style.accent)
                            .frame(width: 22, height: 22)
                            .background(style.accentSoft, in: Circle())
                            .accessibilityHidden(true)

                        Text("随身与场景小条")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(style.foreground)

                        Text(summaryLabel)
                            .font(.caption)
                            .foregroundStyle(style.secondary)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(style.secondary)
                            .rotationEffect(.degrees(isStateAnchorExpanded ? 180 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("story.theater.stateAnchor.toggle")

                Button {
                    StoryHaptics.selection()
                    if !isEditingStateAnchor {
                        syncStateAnchorDrafts(from: stateAnchor)
                        isStateAnchorExpanded = true
                    }
                    if reduceMotion {
                        isEditingStateAnchor.toggle()
                    } else {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                            isEditingStateAnchor.toggle()
                        }
                    }
                } label: {
                    Text(isEditingStateAnchor ? "收起修订" : "修订")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(isEditingStateAnchor ? style.sealAccent : style.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            isEditingStateAnchor ? style.sealSoft : style.accentSoft,
                            in: Capsule()
                        )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("story.theater.stateAnchor.editToggle")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            if isStateAnchorExpanded || isEditingStateAnchor {
                VStack(alignment: .leading, spacing: 10) {
                    Rectangle()
                        .fill(style.edge.opacity(0.55))
                        .frame(height: 0.5)
                        .accessibilityHidden(true)

                    if isEditingStateAnchor {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                stateAnchorEditField(
                                    title: "时辰 / 时间",
                                    placeholder: "例：子夜、三日后清晨",
                                    text: $draftAnchorTime,
                                    style: style
                                )
                                stateAnchorEditField(
                                    title: "当前地点",
                                    placeholder: "例：青云山后山竹林",
                                    text: $draftAnchorLocation,
                                    style: style
                                )
                            }
                            stateAnchorEditField(
                                title: "在场角色（以顿号或逗号分隔）",
                                placeholder: "例：陆雪琪、张小凡",
                                text: $draftAnchorCharacters,
                                style: style
                            )
                            stateAnchorEditField(
                                title: "随身关键物（以顿号或逗号分隔）",
                                placeholder: "例：噬魂棒、玄火鉴",
                                text: $draftAnchorItems,
                                style: style
                            )
                            HStack(spacing: 10) {
                                Spacer(minLength: 0)
                                Button("取消") {
                                    syncStateAnchorDrafts(from: stateAnchor)
                                    isEditingStateAnchor = false
                                }
                                .font(.caption.weight(.medium))
                                .foregroundStyle(style.secondary)
                                .buttonStyle(.plain)

                                Button("保存修订") {
                                    saveManualStateAnchorEdit()
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(style.primaryButtonForeground)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(style.accent, in: Capsule())
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("story.theater.stateAnchor.save")
                            }
                        }
                        .padding(10)
                        .background(
                            style.subtleSurface.opacity(style.isDark ? 0.62 : 0.72),
                            in: RoundedRectangle(cornerRadius: innerRadius, style: .continuous)
                        )
                    } else {
                        VStack(alignment: .leading, spacing: 8) {
                            if !trimmedTime.isEmpty || !trimmedLocation.isEmpty {
                                HStack(spacing: 12) {
                                    if !trimmedTime.isEmpty {
                                        Label(trimmedTime, systemImage: "clock")
                                            .font(.caption)
                                            .foregroundStyle(style.foreground)
                                    }
                                    if !trimmedLocation.isEmpty {
                                        Label(trimmedLocation, systemImage: "location")
                                            .font(.caption)
                                            .foregroundStyle(style.foreground)
                                    }
                                }
                            }

                            if !stateAnchor.presentCharacters.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 6) {
                                        Text("在场")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(style.secondary)
                                        ForEach(stateAnchor.presentCharacters, id: \.self) { character in
                                            Text(character)
                                                .font(.caption2.weight(.medium))
                                                .foregroundStyle(style.foreground)
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 3.5)
                                                .background(style.subtleSurface, in: Capsule())
                                                .overlay {
                                                    Capsule()
                                                        .strokeBorder(style.edge.opacity(0.6), lineWidth: 0.5)
                                                }
                                        }
                                    }
                                }
                            }

                            if !stateAnchor.keyItems.isEmpty {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 6) {
                                        Text("随身")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(style.secondary)
                                        ForEach(stateAnchor.keyItems, id: \.self) { item in
                                            HStack(spacing: 4) {
                                                Text(item)
                                                    .font(.caption2.weight(.medium))
                                                    .foregroundStyle(style.accent)
                                                Button {
                                                    removeCarriedKeyItem(item)
                                                } label: {
                                                    Text("×")
                                                        .font(.caption2.weight(.bold))
                                                        .foregroundStyle(style.secondary)
                                                        .padding(.horizontal, 2)
                                                }
                                                .buttonStyle(.plain)
                                                .accessibilityLabel("移除随身物品 \(item)")
                                            }
                                            .padding(.leading, 8)
                                            .padding(.trailing, 6)
                                            .padding(.vertical, 3.5)
                                            .background(style.accentSoft, in: Capsule())
                                            .overlay {
                                                Capsule()
                                                    .strokeBorder(style.accent.opacity(0.28), lineWidth: 0.5)
                                            }
                                        }
                                    }
                                }
                            }

                            if trimmedTime.isEmpty
                                && trimmedLocation.isEmpty
                                && stateAnchor.presentCharacters.isEmpty
                                && stateAnchor.keyItems.isEmpty {
                                Text("当前尚无自动提取的场景与随身记录，可点右上「修订」手动补充。")
                                    .font(.caption)
                                    .foregroundStyle(style.secondary)
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }
        }
        .background(
            style.surface.opacity(style.isDark ? 0.86 : 0.92),
            in: RoundedRectangle(cornerRadius: style.cardCornerRadius, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: style.cardCornerRadius, style: .continuous)
                .strokeBorder(style.edge.opacity(0.72), lineWidth: 0.75)
        }
        .accessibilityIdentifier("story.theater.stateAnchor.card")
        )
    }

    private func stateAnchorEditField(
        title: String,
        placeholder: String,
        text: Binding<String>,
        style: StoryResolvedStyle
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(style.secondary)
            TextField(placeholder, text: text)
                .font(.caption)
                .foregroundStyle(style.foreground)
                .textFieldStyle(.plain)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(
                    style.surface.opacity(style.isDark ? 0.9 : 0.96),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(style.edge.opacity(0.65), lineWidth: 0.6)
                }
        }
    }

    @ViewBuilder
    private func branchVariablesCard(style: StoryResolvedStyle) -> some View {
        let items = parsedBranchVariables
        if !items.isEmpty {
            let meterItems = items.filter {
                if case .meter = $0.displayKind { return true }
                return false
            }
            let capsuleItems = items.filter {
                if case .capsule = $0.displayKind { return true }
                return false
            }
            let detailItems = items.filter {
                if case .detail = $0.displayKind { return true }
                return false
            }
            let textItems = capsuleItems + detailItems
            let innerRadius = max(10, style.cardCornerRadius - 6)
            let headerTitleFont: Font = style.typography == .editorialSans
                ? .footnote.weight(.semibold)
                : .system(.footnote, design: .serif).weight(.semibold)

            VStack(alignment: .leading, spacing: 0) {
                Button {
                    StoryHaptics.selection()
                    if reduceMotion {
                        isVariablesExpanded.toggle()
                    } else {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                            isVariablesExpanded.toggle()
                        }
                    }
                } label: {
                    HStack(spacing: 10) {
                        ZStack {
                            Circle()
                                .fill(style.accentSoft)
                            Circle()
                                .strokeBorder(style.accent.opacity(0.28), lineWidth: 0.6)
                            Image(systemName: "scope")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(style.accent)
                        }
                        .frame(width: 24, height: 24)
                        .accessibilityHidden(true)

                        Text("分支状态")
                            .font(headerTitleFont)
                            .foregroundStyle(style.foreground)

                        Text("\(items.count) 项")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(style.accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(style.accentSoft, in: Capsule())

                        Spacer(minLength: 6)

                        HStack(spacing: 4) {
                            if !dynamicType.isAccessibilitySize {
                                Text(isVariablesExpanded ? "收起" : "展开")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(style.secondary.opacity(0.84))
                            }
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(style.secondary)
                                .rotationEffect(.degrees(isVariablesExpanded ? 180 : 0))
                                .animation(
                                    reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.86),
                                    value: isVariablesExpanded
                                )
                        }
                        .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .frame(minHeight: LibraryAppearance.minimumControlHeight)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("分支状态，共 \(items.count) 项")
                .accessibilityValue(isVariablesExpanded ? "已展开" : "已折叠")
                .accessibilityHint(isVariablesExpanded ? "轻点收起当前分支变量" : "轻点展开查看当前分支变量")
                .accessibilityIdentifier("story.theater.variables.toggle")

                if isVariablesExpanded {
                    VStack(alignment: .leading, spacing: 12) {
                        Rectangle()
                            .fill(style.edge.opacity(0.58))
                            .frame(height: 0.5)
                            .accessibilityHidden(true)

                        if !meterItems.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(meterItems) { item in
                                    if case .meter(let meter) = item.displayKind {
                                        branchMeterRow(
                                            key: item.key,
                                            meter: meter,
                                            innerRadius: innerRadius,
                                            style: style
                                        )
                                    }
                                }
                            }
                        }

                        if !meterItems.isEmpty && !textItems.isEmpty {
                            HStack(spacing: 8) {
                                Rectangle()
                                    .fill(style.edge.opacity(0.45))
                                    .frame(height: 0.5)
                                Circle()
                                    .fill(style.accent.opacity(0.65))
                                    .frame(width: 3.5, height: 3.5)
                                Rectangle()
                                    .fill(style.edge.opacity(0.45))
                                    .frame(height: 0.5)
                            }
                            .padding(.horizontal, 4)
                            .accessibilityHidden(true)
                        }

                        if !textItems.isEmpty {
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(Array(textItems.enumerated()), id: \.element.id) { index, item in
                                    if index > 0 {
                                        Rectangle()
                                            .fill(style.edge.opacity(0.48))
                                            .frame(height: 0.5)
                                            .padding(.horizontal, 12)
                                            .accessibilityHidden(true)
                                    }

                                    switch item.displayKind {
                                    case .capsule(let value):
                                        branchCapsuleRow(key: item.key, value: value, style: style)
                                    case .detail(let value):
                                        branchDetailRow(key: item.key, value: value, style: style)
                                    case .meter:
                                        EmptyView()
                                    }
                                }
                            }
                            .background(
                                style.subtleSurface.opacity(style.isDark ? 0.58 : 0.66),
                                in: RoundedRectangle(cornerRadius: innerRadius, style: .continuous)
                            )
                            .overlay {
                                RoundedRectangle(cornerRadius: innerRadius, style: .continuous)
                                    .strokeBorder(style.edge.opacity(0.52), lineWidth: 0.6)
                                    .allowsHitTesting(false)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 13)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .scale(scale: 0.985, anchor: .top))
                    )
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                ZStack {
                    RoundedRectangle(cornerRadius: style.cardCornerRadius, style: .continuous)
                        .fill(style.surface.opacity(style.isDark ? 0.86 : 0.92))
                    RoundedRectangle(cornerRadius: style.cardCornerRadius, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    style.accent.opacity(style.isDark ? 0.06 : 0.035),
                                    Color.clear
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: style.cardCornerRadius, style: .continuous)
                    .strokeBorder(style.edge.opacity(0.75), lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
            .accessibilityIdentifier("story.theater.variables.card")
        }
    }

    private func branchMeterRow(
        key: String,
        meter: BranchMeterValue,
        innerRadius: CGFloat,
        style: StoryResolvedStyle
    ) -> some View {
        let barColor = meter.isNegative ? style.sealAccent : style.accent
        let valueColor: Color = meter.isNegative
            ? style.sealAccent
            : (meter.isExceeded ? style.accent : style.foreground)

        let meterValueLabel = HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(meter.currentText)
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(valueColor)
            if let maxText = meter.maxText {
                Text("/ \(maxText)")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(style.secondary.opacity(0.84))
            }
        }
        .fixedSize(horizontal: true, vertical: false)

        return VStack(alignment: .leading, spacing: 7) {
            if dynamicType.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 3) {
                    Text(key)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(style.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    meterValueLabel
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(key)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(style.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Spacer(minLength: 8)

                    meterValueLabel
                }
            }

            GeometryReader { proxy in
                let trackWidth = max(0, proxy.size.width)
                let fillWidth: CGFloat = meter.progress > 0
                    ? min(trackWidth, max(4.5, trackWidth * CGFloat(meter.progress)))
                    : 0
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(style.secondary.opacity(style.isDark ? 0.22 : 0.16))

                    if fillWidth > 0 {
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [barColor.opacity(0.76), barColor],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                )
                            )
                            .frame(width: fillWidth)
                            .animation(
                                reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.86),
                                value: meter.progress
                            )
                    }
                }
            }
            .frame(height: 4.5)
            .accessibilityHidden(true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            style.subtleSurface.opacity(style.isDark ? 0.58 : 0.68),
            in: RoundedRectangle(cornerRadius: innerRadius, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: innerRadius, style: .continuous)
                .strokeBorder(style.edge.opacity(0.52), lineWidth: 0.6)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(key)
        .accessibilityValue(meter.accessibilitySummary)
    }

    private func branchCapsuleRow(
        key: String,
        value: String,
        style: StoryResolvedStyle
    ) -> some View {
        let compactCapsule = HStack(spacing: 5) {
            Circle()
                .fill(style.accent.opacity(0.85))
                .frame(width: 4.5, height: 4.5)
                .accessibilityHidden(true)
            Text(value)
                .font(.caption.weight(.medium))
                .foregroundStyle(style.foreground)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 9)
        .padding(.vertical, 3.5)
        .background(
            style.accentSoft.opacity(style.isDark ? 0.72 : 0.84),
            in: Capsule()
        )
        .overlay {
            Capsule()
                .strokeBorder(style.accent.opacity(0.26), lineWidth: 0.6)
                .allowsHitTesting(false)
        }

        let wrappingCapsule = HStack(alignment: .firstTextBaseline, spacing: 5) {
            Circle()
                .fill(style.accent.opacity(0.85))
                .frame(width: 4.5, height: 4.5)
                .accessibilityHidden(true)
            Text(value)
                .font(.caption.weight(.medium))
                .foregroundStyle(style.foreground)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(
            style.accentSoft.opacity(style.isDark ? 0.72 : 0.84),
            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(style.accent.opacity(0.26), lineWidth: 0.6)
                .allowsHitTesting(false)
        }

        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 10) {
                Text(key)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(style.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                compactCapsule
            }

            VStack(alignment: .leading, spacing: 6) {
                Text(key)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(style.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                wrappingCapsule
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8.5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(key)
        .accessibilityValue(value)
    }

    private func branchDetailRow(
        key: String,
        value: String,
        style: StoryResolvedStyle
    ) -> some View {
        let isPlaceholder = value == "—"
        let useStacked = dynamicType.isAccessibilitySize || key.count > 6

        return Group {
            if useStacked {
                VStack(alignment: .leading, spacing: 5) {
                    Text(key)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(style.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(value)
                        .font(.caption)
                        .lineSpacing(3.5)
                        .foregroundStyle(isPlaceholder ? style.secondary.opacity(0.7) : style.foreground.opacity(0.94))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 10)
                        .overlay(alignment: .leading) {
                            RoundedRectangle(cornerRadius: 1, style: .continuous)
                                .fill(style.accent.opacity(0.48))
                                .frame(width: 2)
                                .padding(.vertical, 1)
                                .accessibilityHidden(true)
                        }
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(key)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(style.secondary)
                        .frame(minWidth: 68, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(value)
                        .font(.caption)
                        .lineSpacing(3.5)
                        .foregroundStyle(isPlaceholder ? style.secondary.opacity(0.7) : style.foreground.opacity(0.94))
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(key)
        .accessibilityValue(isPlaceholder ? "未设置" : value)
    }

    private func triggerLoadTavernState() {
        guard isViewActive, isRouteActive, let service = model.service else { return }
        let targetSessionID = session.id
        let presetID = effectiveActivePresetID
        tavernLoadTask?.cancel()
        displayVariablesTask?.cancel()
        displayVariablesTask = nil
        displayVariablesReadID = UUID()
        tavernLoadTask = Task { @MainActor in
            defer { if !Task.isCancelled { tavernLoadTask = nil } }
            do {
                let records = try await service.storyRegexRules(sessionID: targetSessionID)
                let presetVersion: StoryPresetVersion?
                if let id = presetID {
                    presetVersion = try? await service.store.storyPreset(id: id)
                } else {
                    presetVersion = nil
                }
                guard !Task.isCancelled, isViewActive, isRouteActive, session.id == targetSessionID,
                      presetID == effectiveActivePresetID else { return }
                activePresetVersion = presetVersion
                let compiledRules: [StoryRegexPipeline.Rule] = records.compactMap { record in
                    return try? StoryRegexPipeline.Rule(
                        record.stage,
                        pattern: record.pattern,
                        replacement: record.replacement,
                        order: record.priority,
                        enabled: record.enabled, name: record.name
                    )
                }
                nativeDisplayRegex = StoryRegexPipeline(compiledRules)
                displayRulesPending = true
                refreshDisplayVariables(for: targetSessionID)
            } catch {
                guard !Task.isCancelled else { return }
                refreshDisplayVariables(for: targetSessionID)
            }
        }
    }

    /// A write may finish on the database actor before an earlier caller gets
    /// back to the main actor. Never publish an older write's return value.
    private func refreshDisplayVariables(for id: UUID) {
        guard isViewActive, isRouteActive, session.id == id, let service = model.service else { return }
        let readID = UUID()
        displayVariablesReadID = readID
        displayVariablesTask?.cancel()
        displayVariablesTask = Task { @MainActor in
            defer { if displayVariablesReadID == readID { displayVariablesTask = nil } }
            await Task.yield()
            guard !Task.isCancelled, displayVariablesReadID == readID else { return }
            guard let snapshot = try? await service.store.exportStoryVariables(sessionID: id),
                  !Task.isCancelled, isViewActive, isRouteActive, session.id == id,
                  displayVariablesReadID == readID else { return }
            guard displayRulesPending || branchVariables != snapshot.values else { return }
            branchVariables = snapshot.values
            rebuildDisplayRegex()
        }
    }

    private func rebuildDisplayRegex() {
        displayRulesPending = false
        let next = nativeDisplayRegex.addingDisplayRules(for: effectiveSession,
            preset: activePresetVersion?.regexRules ?? [], variables: branchVariables,
            globalVariables: StoryGlobalVariablesStore.load())
        let fingerprint = next.cacheFingerprint
        displayRegexPipeline = next
        guard displayRegexFingerprint != fingerprint else { return }
        displayRegexFingerprint = fingerprint
        refreshActionSuggestions()
        scheduleTurnRenderPrewarm()
    }

    // MARK: - Immersive Opening Sync & STscript Bridge

    private func syncCustomOpeningFromSession(collapseCanonIfCustomPresent: Bool) {
        let resolved = Self.normalizedOptionalText(effectiveSession.customOpening)
        activeCustomOpening = resolved
        hasSyncedCustomOpening = true
        if collapseCanonIfCustomPresent {
            isOpeningExpanded = (resolved == nil)
        }
    }

    private func handleSTscriptBridgeRequest(_ request: StorySTscriptBridgeRequest) async -> String {
        guard isViewActive, isRouteActive else { return "" }
        switch request.command {
        case .send(let text), .setInput(let text):
            guard !isBusyWithTurn, !text.isEmpty else { return "" }
            proposeInput(text, title: "卡片提供的草稿", requiresReview: true)
            return text

        case .appendInput(let text):
            guard !isBusyWithTurn, !text.isEmpty else { return "" }
            proposeInput(text, title: "卡片请求追加草稿", requiresReview: true)
            return text

        case .sendAs(let name, let text):
            guard !isBusyWithTurn, !text.isEmpty else { return "" }
            proposeInput(text, title: name.isEmpty ? "卡片提供的草稿" : "以「\(name)」发言", requiresReview: true)
            return text

        case .trigger(let arg):
            guard !isBusyWithTurn else { return "" }
            if arg.isEmpty { focusComposerForDraftEdit() }
            else { proposeInput(arg, title: "卡片请求发送", requiresReview: true) }
            submitBannerMessage = "请核对行动草稿，点发送后才会请求模型。"
            return arg

        case .setVariable(let key, let value):
            return await mutateBranchVariable(key: key) { _ in value }

        case .getVariable(let key):
            return StoryBranchVariableAccessor.read(key, in: branchVariables) ?? ""

        case .getGlobalVariable(let key):
            return StoryGlobalVariablesStore.get(key) ?? ""

        case .setGlobalVariable(let key, let value):
            let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedKey.isEmpty else { return "" }
            StoryGlobalVariablesStore.set(value, forKey: trimmedKey)
            return value

        case .addVariable(let key, let delta):
            return await mutateBranchVariable(key: key) { existing in
                let cur = (existing ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let add = delta.trimmingCharacters(in: .whitespacesAndNewlines)
                if let lhs = Double(cur.isEmpty ? "0" : cur), let rhs = Double(add) {
                    let sum = lhs + rhs
                    if sum.rounded() == sum, sum.isFinite, abs(sum) < 1e15 {
                        return String(Int64(sum))
                    }
                    return String(sum)
                }
                return (existing ?? "") + delta
            }

        case .incVariable(let key):
            return await mutateBranchVariable(key: key) { existing in
                let cur = (existing ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let val = (Double(cur.isEmpty ? "0" : cur) ?? 0) + 1
                if val.rounded() == val, val.isFinite, abs(val) < 1e15 {
                    return String(Int64(val))
                }
                return String(val)
            }

        case .decVariable(let key):
            return await mutateBranchVariable(key: key) { existing in
                let cur = (existing ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let val = (Double(cur.isEmpty ? "0" : cur) ?? 0) - 1
                if val.rounded() == val, val.isFinite, abs(val) < 1e15 {
                    return String(Int64(val))
                }
                return String(val)
            }

        case .getChatMessages(let range):
            return StoryTavernChatProjection.json(turns: projectedChatTurns, name1: effectiveSession.playerName,
                                                  name2: effectiveSession.characterName, rangeSpec: range)

        case .getLorebook(let filter):
            guard let service = model.service else { return "[]" }
            let target = effectiveSession
            let records = (try? await service.store.applicableStoryWorldBookEntries(sessionID: target.id, for: target)) ?? []
            guard effectiveSession == target, isRouteActive else { return "[]" }
            let needle = filter?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            let payload: [[String: Any]] = records.compactMap { entry in
                if !needle.isEmpty {
                    let matchesGroup = entry.groupName?.lowercased().contains(needle) == true
                    let matchesKeyword = entry.keywords.contains { $0.lowercased().contains(needle) }
                    if !matchesGroup && !matchesKeyword { return nil }
                }
                return [
                    "id": entry.id,
                    "keys": entry.keywords,
                    "content": entry.content,
                    "constant": entry.constant,
                    "priority": entry.priority,
                    "enabled": entry.enabled,
                    "group": entry.groupName ?? ""
                ]
            }
            return Self.serializeSafeJSON(payload, fallback: "[]")

        case .getPreset(let filter):
            guard let preset = activePresetVersion else { return "null" }
            let needle = filter?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            let entries: [[String: Any]] = preset.entries.compactMap { entry in
                if !needle.isEmpty,
                   !entry.name.lowercased().contains(needle),
                   !entry.identifier.lowercased().contains(needle) {
                    return nil
                }
                return [
                    "identifier": entry.identifier,
                    "name": entry.name,
                    "role": entry.role,
                    "enabled": entry.enabled
                ]
            }
            let payload: [String: Any] = [
                "name": preset.summary.name,
                "entryCount": preset.entries.count,
                "entries": entries
            ]
            return Self.serializeSafeJSON(payload, fallback: "null")

        case .echo(let message):
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                submitBannerMessage = trimmed
            }
            return trimmed

        case .addGlobalVariable(let key, let delta):
            let cur = (StoryGlobalVariablesStore.get(key) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let add = delta.trimmingCharacters(in: .whitespacesAndNewlines)
            let next: String
            if let lhs = Double(cur.isEmpty ? "0" : cur), let rhs = Double(add) {
                let sum = lhs + rhs
                next = (sum.rounded() == sum && abs(sum) < 1e15) ? String(Int64(sum)) : String(sum)
            } else {
                next = (StoryGlobalVariablesStore.get(key) ?? "") + delta
            }
            StoryGlobalVariablesStore.set(next, forKey: key)
            return next

        case .incGlobalVariable(let key):
            let cur = Double(StoryGlobalVariablesStore.get(key) ?? "0") ?? 0
            let val = cur + 1
            let next = (val.rounded() == val && abs(val) < 1e15) ? String(Int64(val)) : String(val)
            StoryGlobalVariablesStore.set(next, forKey: key)
            return next

        case .decGlobalVariable(let key):
            let cur = Double(StoryGlobalVariablesStore.get(key) ?? "0") ?? 0
            let val = cur - 1
            let next = (val.rounded() == val && abs(val) < 1e15) ? String(Int64(val)) : String(val)
            StoryGlobalVariablesStore.set(next, forKey: key)
            return next

        case .setLorebook(let title, let content):
            guard let service = model.service else { return "" }
            let record = StoryWorldBookRecord(id: UUID().uuidString, sessionID: session.id, keywords: [title], content: content, groupName: "default")
            try? await service.saveStoryWorldBookEntry(record)
            return content

        case .setPresetEntryEnabled(let identifier, let enabled):
            let target = session.id
            guard let service = model.service, var preset = activePresetVersion,
                  effectiveActivePresetID == preset.summary.id,
                  let idx = preset.entries.firstIndex(where: { $0.identifier == identifier || $0.name == identifier }) else {
                return ""
            }
            preset.entries[idx].enabled = enabled
            if let saved = try? await service.updateStoryPresetVersion(preset),
               !Task.isCancelled, isViewActive, isRouteActive, session.id == target,
               effectiveActivePresetID == saved.summary.id {
                activePresetVersion = saved
            }
            return enabled ? "true" : "false"

        case .inject(let id, let content, let position, let depth):
            StoryHostPromptInjectionStore.upsert(
                [StoryHostPromptInjection(id: id, role: "system", content: content, position: position, depth: depth, order: 0)],
                sessionID: session.id
            )
            return content

        case .flushInject(let id):
            if let id, !id.isEmpty {
                StoryHostPromptInjectionStore.remove(ids: [id], sessionID: session.id)
            } else {
                StoryHostPromptInjectionStore.clear(sessionID: session.id)
            }
            return ""

        case .gen(let prompt), .genRaw(let prompt):
            guard !isBusyWithTurn, !prompt.isEmpty, let service = model.service,
                  let config = Self.resolveChatModel(nil) else { return "" }
            let id = session.id
            let destination = config.endpoint.host ?? config.endpoint.absoluteString
            let accepted = await withCheckedContinuation { continuation in
                hostPopupCenter.enqueue(.init(
                    sessionID: id, presentWhenInteractive: false, title: "允许卡片单独请求模型？",
                    message: "模型 \(config.model) · \(destination)\n这次请求会把下方文本发给模型，结果返回给卡片，不写入剧情。\n\n\(prompt)",
                    kind: .model, defaultInput: "", okTitle: "仅这一次", cancelTitle: "取消",
                    onResolve: { allowed, _ in continuation.resume(returning: allowed) }))
            }
            guard accepted, !Task.isCancelled, isViewActive, isRouteActive, session.id == id,
                  Self.resolveChatModel(nil) == config, !isBusyWithTurn else { return "" }
            let transport = StoryModelTransport(configuration: config) { frozen, body in
                try await StoryModelTransport.complete(configuration: frozen, body: body) { _ in }
            }
            do {
                let reply = try await service.runStoryHostRawGeneration(sessionID: id, prompt: prompt, transport: transport)
                guard !Task.isCancelled, isViewActive, isRouteActive, session.id == id else { return "" }
                return reply
            } catch {
                guard !Task.isCancelled, session.id == id else { return "" }
                submitBannerMessage = "卡片请求失败，未写入故事。"
                return ""
            }
        }
    }

    private func mutateBranchVariable(key: String, transform: @Sendable (String?) -> String) async -> String {
        guard let service = model.service else { return "" }
        let id = session.id
        do {
            let merged = try await service.store.updateStoryVariables(sessionID: id) { values in
                let next = transform(StoryBranchVariableAccessor.read(key, in: values))
                StoryBranchVariableAccessor.write(next, at: key, in: &values)
            }
            guard !Task.isCancelled, isViewActive, isRouteActive, session.id == id else { return "" }
            refreshDisplayVariables(for: id)
            await displayVariablesTask?.value
            return StoryBranchVariableAccessor.read(key, in: merged) ?? ""
        } catch {
            guard !Task.isCancelled, session.id == id else { return "" }
            submitBannerMessage = "更新分支变量失败。"
            return ""
        }
    }

    private static func serializeSafeJSON(_ object: Any, fallback: String) -> String {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else {
            return fallback
        }
        return text
    }
}

// MARK: - Immersive Opening Prologue Card

@MainActor
private struct StoryImmersiveOpeningCard: View {
    let openingText: String
    let roleName: String
    let profile: StoryCharacterProfile?
    let style: StoryResolvedStyle
    var showThinkingChain: Bool = false
    let displayRegexPipeline: StoryRegexPipeline
    let openingDepth: Int
    let openingMessageDepth: Int?
    let blockRenderEnabled: Bool
    let interactiveBridgeEnabled: Bool
    let branchVariables: [String: String]
    let canEdit: Bool
    var isIllustrating: Bool = false
    var onIllustrate: (() -> Void)? = nil
    let onEdit: () -> Void
    let onBridgeCommand: @MainActor (StorySTscriptBridgeRequest) async -> String

    private var profileTags: [(label: String, value: String)] {
        guard let profile else { return [] }
        var tags: [(String, String)] = []
        let identity = profile.identity.trimmingCharacters(in: .whitespacesAndNewlines)
        if !identity.isEmpty {
            tags.append(("身份", identity))
        }
        let personality = profile.personality.trimmingCharacters(in: .whitespacesAndNewlines)
        if !personality.isEmpty {
            tags.append(("性格", personality))
        }
        let hook = profile.entryHook.trimmingCharacters(in: .whitespacesAndNewlines)
        if !hook.isEmpty {
            tags.append(("契机", hook))
        }
        return tags
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center, spacing: 8) {
                Text("序幕")
                    .font(.system(.headline, design: .serif).weight(.semibold))
                    .foregroundStyle(style.foreground)
                    .fixedSize(horizontal: true, vertical: false)
                    .accessibilityAddTraits(.isHeader)

                Spacer(minLength: 6)

                if let onIllustrate {
                    Button(action: onIllustrate) {
                        HStack(spacing: 4) {
                            if isIllustrating {
                                ProgressView()
                                    .tint(style.accent)
                                    .scaleEffect(0.65)
                            } else {
                                Image(systemName: StorySafeSymbol.resolved("photo.on.rectangle.angled", fallback: "photo"))
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .accessibilityHidden(true)
                            }
                            Text(isIllustrating ? "配图中" : "配图")
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(canEdit && !isIllustrating ? style.accent : style.secondary.opacity(0.45))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .frame(minHeight: 44)
                        .background(
                            canEdit && !isIllustrating ? style.accentSoft.opacity(0.75) : style.subtleSurface.opacity(0.5),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!canEdit || isIllustrating)
                    .accessibilityIdentifier("story.session.customOpening.illustrate")
                }

                Button(action: onEdit) {
                    HStack(spacing: 4) {
                        Image(systemName: "pencil")
                            .font(.system(size: 10.5, weight: .semibold))
                            .accessibilityHidden(true)
                        Text("编辑 / 重生").lineLimit(1)
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(canEdit ? style.accent : style.secondary.opacity(0.45))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .frame(minHeight: 44)
                    .background(
                        canEdit ? style.accentSoft.opacity(0.75) : style.subtleSurface.opacity(0.5),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .disabled(!canEdit)
                .accessibilityLabel("编辑或重新生成本局沉浸开场白")
                .accessibilityIdentifier("story.session.customOpening.edit")
            }

            if !profileTags.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(profileTags.enumerated()), id: \.offset) { _, tag in
                            HStack(spacing: 4) {
                                Text(tag.label)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(style.accent.opacity(0.9))
                                Text(tag.value)
                                    .font(.caption2)
                                    .foregroundStyle(style.foreground.opacity(0.88))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(style.subtleSurface.opacity(style.isDark ? 0.65 : 0.8), in: Capsule())
                            .overlay {
                                Capsule()
                                    .strokeBorder(style.edge.opacity(0.55), lineWidth: 0.5)
                                    .allowsHitTesting(false)
                            }
                        }
                    }
                }
                .accessibilityIdentifier("story.session.customOpening.profileTags")
            }

            let extractedThinking = StoryThinkingExtractor.extract(from: openingText, allowUnclosed: false)
            let thinkingSplit = displayRegexPipeline.displayedThinking(extractedThinking, depth: openingDepth, visibleMessageDepth: openingMessageDepth)
            if let thinking = thinkingSplit.thinking, !thinking.isEmpty {
                StoryThinkingChainCard(
                    thinking: thinking,
                    isStreaming: false,
                    defaultExpanded: showThinkingChain,
                    style: style,
                    toggleAccessibilityID: "story.opening.thinking",
                    presetPanel: StoryPresetThoughtPanel(
                        source: openingText, pipeline: displayRegexPipeline, depth: openingDepth,
                        messageDepth: openingMessageDepth, sequence: 0, latestFloor: 0, floorLimit: 0,
                        style: style, enabled: blockRenderEnabled, interactive: interactiveBridgeEnabled,
                        variables: branchVariables, onBridgeCommand: onBridgeCommand)
                )
            }
            let regexRendered = displayRegexPipeline.displayText(thinkingSplit.prose, depth: openingDepth, visibleMessageDepth: openingMessageDepth)
            let strippedOpening = StoryActionSuggestions.extractSmallBlock(from: regexRendered).prose
            StoryTurnNarrationContentView(
                renderedNarration: strippedOpening.isEmpty ? regexRendered : strippedOpening,
                turnSequence: 0,
                latestFloor: 0,
                style: style,
                blockRenderEnabled: blockRenderEnabled,
                floorLimit: 0,
                interactiveBridgeEnabled: interactiveBridgeEnabled,
                immersiveTemplateEnabled: false,
                immersiveTemplateHTML: "",
                immersiveTemplatePattern: "",
                branchVariables: branchVariables,
                onBridgeCommand: onBridgeCommand
            )
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("story.session.customOpening.card")
    }
}

// MARK: - Immersive Opening Editor & Regenerator Sheet

@MainActor
private struct StoryOpeningEditorSheet: View {
    let session: StorySession
    let initialOpening: String
    @ObservedObject var model: LibraryViewModel
    let appearance: LibraryAppearance
    let style: StoryResolvedStyle
    let hasModelConfig: Bool
    let onSaved: (StorySession) -> Void
    let onOpenModelConfig: () -> Void

    @State private var draftText: String
    @State private var isGenerating = false
    @State private var isSaving = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?
    @State private var activeRequestID: UUID?
    @State private var generationTask: Task<Void, Never>?
    @State private var saveTask: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss

    init(
        session: StorySession,
        initialOpening: String,
        model: LibraryViewModel,
        appearance: LibraryAppearance,
        style: StoryResolvedStyle,
        hasModelConfig: Bool,
        onSaved: @escaping (StorySession) -> Void,
        onOpenModelConfig: @escaping () -> Void
    ) {
        self.session = session
        self.initialOpening = initialOpening
        self.model = model
        self.appearance = appearance
        self.style = style
        self.hasModelConfig = hasModelConfig
        self.onSaved = onSaved
        self.onOpenModelConfig = onOpenModelConfig
        self._draftText = State(initialValue: initialOpening)
    }

    private var primaryButtonForeground: Color {
        appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white
    }

    private var trimmedDraft: String {
        draftText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isBusy: Bool {
        isGenerating || isSaving
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    contextCard
                    regenerateActionsCard
                    editorCard
                }
                .padding(.horizontal, LibraryAppearance.horizontalInset)
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
            .safeAreaInset(edge: .bottom) {
                bottomActionBar
            }
            .background(appearance.page.ignoresSafeArea())
            .foregroundStyle(appearance.foreground)
            .tint(appearance.accent)
            .navigationTitle("沉浸开场白")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(appearance.page, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") {
                        cancelTasks()
                        dismiss()
                    }
                    .font(AppVisualStyle.actionFont)
                    .foregroundStyle(appearance.secondary)
                    .disabled(isSaving)
                }
            }
        }
        .onDisappear {
            cancelTasks()
        }
        .accessibilityIdentifier("story.openingEditor.sheet")
    }

    private var contextCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("《\(session.bookTitle)》")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                Text("· \(session.roleName)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(appearance.accent)
                Spacer(minLength: 0)
            }

            if let profile = session.profile {
                let details = [
                    profile.identity.isEmpty ? nil : "身份：\(profile.identity)",
                    profile.personality.isEmpty ? nil : "性格：\(profile.personality)",
                    profile.background.isEmpty ? nil : "来历：\(profile.background)",
                    profile.entryHook.isEmpty ? nil : "入场契机：\(profile.entryHook)"
                ].compactMap { $0 }
                if !details.isEmpty {
                    Text(details.joined(separator: "  ·  "))
                        .font(.caption)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Text("保存仅更新本局「序幕 · 沉浸开场白」并写入本地存档，不会修改原著原文节选或已有回合。")
                .font(.caption2)
                .foregroundStyle(appearance.secondary.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.65), lineWidth: 0.7)
                .allowsHitTesting(false)
        }
    }

    private var regenerateActionsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("快速生成或重构序幕")
                .font(.caption.weight(.semibold))
                .foregroundStyle(appearance.secondary)

            if isGenerating {
                HStack(spacing: 10) {
                    ProgressView()
                        .tint(appearance.accent)
                        .scaleEffect(0.85)
                    Text(statusMessage ?? "正在生成序幕…")
                        .font(.caption)
                        .foregroundStyle(appearance.secondary)
                    Spacer(minLength: 6)
                    Button("取消生成") {
                        cancelGeneration(showStatus: true)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.sealAccent)
                    .accessibilityIdentifier("story.openingEditor.cancelGenerate")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        if hasModelConfig {
                            onlineRegenerateButton
                        } else {
                            configureModelButton
                        }
                        offlineComposeButton
                    }
                    VStack(spacing: 8) {
                        if hasModelConfig {
                            onlineRegenerateButton
                        } else {
                            configureModelButton
                        }
                        offlineComposeButton
                    }
                }
            }

            if let errorMessage {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(appearance.sealAccent)
                        .accessibilityHidden(true)
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(appearance.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(appearance.sealSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityIdentifier("story.openingEditor.error")
            } else if !isGenerating, let statusMessage {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(appearance.accent)
                        .accessibilityHidden(true)
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .accessibilityIdentifier("story.openingEditor.status")
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.65), lineWidth: 0.7)
                .allowsHitTesting(false)
        }
    }

    private var onlineRegenerateButton: some View {
        Button {
            beginRegenerate(offlineOnly: false)
        } label: {
            Label("AI 流式重新生成", systemImage: "sparkles")
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 40)
        }
        .buttonStyle(AppControlButtonStyle(
            foreground: primaryButtonForeground,
            surface: appearance.accent,
            cornerRadius: 12
        ))
        .disabled(isBusy)
        .accessibilityIdentifier("story.openingEditor.regenerateOnline")
    }

    private var configureModelButton: some View {
        Button {
            cancelTasks()
            onOpenModelConfig()
        } label: {
            Label("配置模型后 AI 生成", systemImage: "key")
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 40)
        }
        .buttonStyle(AppControlButtonStyle(
            foreground: appearance.accent,
            surface: appearance.accentSoft,
            border: appearance.accent.opacity(0.28),
            cornerRadius: 12
        ))
        .disabled(isBusy)
        .accessibilityIdentifier("story.openingEditor.openModelConfig")
    }

    private var offlineComposeButton: some View {
        Button {
            beginRegenerate(offlineOnly: true)
        } label: {
            Label("离线合成序幕", systemImage: "doc.text")
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 40)
        }
        .buttonStyle(AppControlButtonStyle(
            foreground: appearance.foreground,
            surface: appearance.subtleSurface,
            border: appearance.edge.opacity(0.7),
            cornerRadius: 12
        ))
        .disabled(isBusy)
        .accessibilityIdentifier("story.openingEditor.composeOffline")
    }

    private var editorCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("序幕正文")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.secondary)
                Text("· \(trimmedDraft.count) 字")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(appearance.secondary.opacity(0.78))
                Spacer(minLength: 8)
                if !trimmedDraft.isEmpty && !isBusy {
                    Button("清空") {
                        draftText = ""
                        statusMessage = "已清空，点击保存后将仅展示原著开篇。"
                        errorMessage = nil
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.secondary)
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("story.openingEditor.clear")
                }
            }

            TextField(
                "输入或微调本局沉浸开场白（留空保存则恢复仅展示原著开篇）",
                text: $draftText,
                axis: .vertical
            )
            .font(.system(.body, design: .serif))
            .lineSpacing(6)
            .lineLimit(6...18)
            .disabled(isBusy)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(minHeight: 180, alignment: .topLeading)
            .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(
                        trimmedDraft.isEmpty ? appearance.edge.opacity(0.75) : appearance.accent.opacity(0.45),
                        lineWidth: 0.8
                    )
                    .allowsHitTesting(false)
            }
            .accessibilityIdentifier("story.openingEditor.textField")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.65), lineWidth: 0.7)
                .allowsHitTesting(false)
        }
    }

    private var bottomActionBar: some View {
        HStack(spacing: 12) {
            Button {
                cancelTasks()
                dismiss()
            } label: {
                Text("取消")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(AppControlButtonStyle(
                foreground: appearance.secondary,
                surface: appearance.subtleSurface,
                border: appearance.edge.opacity(0.75),
                cornerRadius: 14
            ))
            .disabled(isSaving)

            Button {
                saveOpening()
            } label: {
                HStack(spacing: 6) {
                    if isSaving {
                        ProgressView()
                            .tint(primaryButtonForeground)
                            .scaleEffect(0.85)
                    }
                    Text(isSaving ? "保存中…" : "保存序幕")
                        .font(.subheadline.weight(.semibold))
                }
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(AppControlButtonStyle(
                foreground: primaryButtonForeground,
                surface: appearance.accent,
                cornerRadius: 14
            ))
            .disabled(isBusy || model.service == nil)
            .accessibilityIdentifier("story.openingEditor.save")
        }
        .padding(.horizontal, LibraryAppearance.horizontalInset)
        .padding(.vertical, 12)
        .background(appearance.surface.opacity(0.96))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(appearance.edge.opacity(0.75))
                .frame(height: 0.6)
        }
    }

    private func beginRegenerate(offlineOnly: Bool) {
        guard !isBusy else { return }
        errorMessage = nil

        if offlineOnly {
            draftText = StoryImmersiveOpeningGenerator.composeOfflineOpening(session: session)
            statusMessage = "已根据原著开篇与角色档案离线合成序幕，可微调后保存。"
            StoryHaptics.selection()
            return
        }

        guard let config = try? StoryModelVault.load() else {
            errorMessage = "尚未配置可用的 BYOK 模型接口，可先配置模型或使用离线合成。"
            return
        }

        let reqID = UUID()
        activeRequestID = reqID
        isGenerating = true
        statusMessage = "正在通过 \(config.model) 流式生成序幕…"
        generationTask?.cancel()

        let targetSession = session
        let store = model.service?.store
        generationTask = Task { @MainActor in
            defer {
                if activeRequestID == reqID {
                    isGenerating = false
                    activeRequestID = nil
                    generationTask = nil
                }
            }
            do {
                let presetVersion: StoryPresetVersion?
                if let presetID = targetSession.presetID, let store {
                    presetVersion = try? await store.storyPreset(id: presetID)
                } else {
                    presetVersion = nil
                }
                guard !Task.isCancelled, activeRequestID == reqID else { return }

                let draft = try StoryImmersiveOpeningGenerator.prepareOpeningDraft(
                    session: targetSession,
                    configuration: config,
                    preset: presetVersion
                )
                draftText = ""
                let generated = try await StoryImmersiveOpeningGenerator.generateOpening(draft) { partial in
                    await MainActor.run {
                        guard activeRequestID == reqID else { return }
                        if !partial.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            draftText = partial
                        }
                    }
                }
                guard !Task.isCancelled, activeRequestID == reqID else { return }
                draftText = generated
                statusMessage = "已重新生成沉浸开场白，可继续微调后点击保存。"
                StoryHaptics.success()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, activeRequestID == reqID else { return }
                statusMessage = nil
                errorMessage = "生成开场白失败：\(error.localizedDescription)"
            }
        }
    }

    private func saveOpening() {
        guard !isBusy, let service = model.service else { return }
        let normalized: String? = trimmedDraft.isEmpty ? nil : trimmedDraft
        isSaving = true
        errorMessage = nil
        saveTask?.cancel()

        let sessionID = session.id
        saveTask = Task { @MainActor in
            defer {
                isSaving = false
                saveTask = nil
            }
            do {
                let updated = try await service.updateStoryOpening(
                    sessionID: sessionID,
                    customOpening: normalized
                )
                guard !Task.isCancelled else { return }
                StoryHaptics.success()
                onSaved(updated)
                dismiss()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = "保存开场白失败：\(error.localizedDescription)"
            }
        }
    }

    private func cancelGeneration(showStatus: Bool) {
        activeRequestID = nil
        generationTask?.cancel()
        generationTask = nil
        isGenerating = false
        if showStatus {
            statusMessage = "已取消生成，当前编辑器内容已保留。"
        }
    }

    private func cancelTasks() {
        cancelGeneration(showStatus: false)
        saveTask?.cancel()
        saveTask = nil
        isSaving = false
    }
}

// MARK: - Unified Hierarchical Story Settings Sheet

@MainActor
private struct StoryTheaterSettingsSheet: View {
    let appearance: LibraryAppearance
    let style: StoryResolvedStyle
    let currentSequence: Int
    let activePresetName: String?
    let modelName: String?
    let imageModelName: String?
    let pendingMemoryCount: Int
    let queuedFailureCount: Int
    let recapEntryCount: Int
    let generatedImageCount: Int
    let characterVisualCount: Int
    let hasCustomOpening: Bool
    let isImmersiveReading: Bool
    let canDelete: Bool
    let isBusyWithTurn: Bool
    let onOpenConfigCenter: () -> Void
    let onSelectPreset: () -> Void
    let onOpenModelConfig: () -> Void
    let onOpenExtensionsHub: () -> Void
    let onOpenVisualStyle: () -> Void
    let onRefreshTurns: () -> Void
    let onToggleImmersive: () -> Void
    let onOpenMemory: () -> Void
    let onOpenRecap: () -> Void
    let onOpenBranchGraph: () -> Void
    let onOpenImageGallery: () -> Void
    let onOpenOpeningEditor: () -> Void
    let onOpenCharacterVisuals: () -> Void
    let onOpenRequestLog: () -> Void
    let onDeleteSession: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    private var modelBadgeText: String {
        if let modelName, !modelName.isEmpty {
            return imageModelName != nil ? "\(modelName) · +生图" : modelName
        }
        return imageModelName != nil ? "主对话未配 · +生图" : "未配置"
    }

    fileprivate enum SettingsSubpageRoute: Hashable {
        case sessionProgress
        case readingDisplay
        case illustrationRules
        case extensionsWorkshop
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    sessionOverviewStrip

                    StoryConfigGroupCard(title: "本局档案与画廊", appearance: appearance) {
                        VStack(spacing: 0) {
                            NavigationLink(value: SettingsSubpageRoute.sessionProgress) {
                                StoryConfigActionRow(
                                    appearance: appearance,
                                    icon: pendingMemoryCount > 0 ? "exclamationmark.bubble" : "text.book.closed",
                                    title: "本局剧情与推进",
                                    subtitle: "本局记忆 · 剧情回顾时间轴 · 分支图谱 · 沉浸开场白",
                                    badgeText: pendingMemoryCount > 0
                                        ? "\(pendingMemoryCount) 幕待补记"
                                        : (recapEntryCount > 0 ? "\(recapEntryCount) 幕回顾" : "查看"),
                                    isHighlighted: pendingMemoryCount > 0
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("story.settings.sessionProgress")

                            StoryConfigRowDivider(appearance: appearance)

                            Button(action: onOpenCharacterVisuals) {
                                StoryConfigActionRow(appearance: appearance, icon: "person.2.crop.square.stack", title: "生图角色形象库",
                                    subtitle: "管理外貌、服装与 3:4 定妆照。轻点剧场页边的星标可打开角色手牌。",
                                    badgeText: characterVisualCount > 0 ? "\(characterVisualCount) 位" : "管理", isHighlighted: characterVisualCount > 0)
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("story.settings.characterVisuals")

                            StoryConfigRowDivider(appearance: appearance)

                            // Must remain directly accessible at Level 1 for ReadingFlowUITests.
                            Button(action: onOpenImageGallery) {
                                StoryConfigActionRow(
                                    appearance: appearance,
                                    icon: "photo.stack",
                                    title: "生图画廊",
                                    subtitle: "查看本局已生成与本地缓存的全部场景插画",
                                    badgeText: generatedImageCount > 0 ? "\(generatedImageCount) 张" : "暂无",
                                    isHighlighted: generatedImageCount > 0
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("story.settings.imageGallery")
                        }
                    }

                    StoryConfigGroupCard(title: "阅读表现与配图", appearance: appearance) {
                        VStack(spacing: 0) {
                            StoryTheaterReadingSettingsRows(appearance: appearance, isImmersiveReading: isImmersiveReading)
                        }
                    }

                    StoryConfigGroupCard(title: "模型、预设与扩展", appearance: appearance) {
                        VStack(spacing: 0) {
                            Button(action: onOpenModelConfig) {
                                StoryConfigActionRow(
                                    appearance: appearance,
                                    icon: "key",
                                    title: "模型接口与多角色配置",
                                    subtitle: "主对话 · 摘要/任务 · 生图接口及密钥",
                                    badgeText: modelBadgeText,
                                    isHighlighted: modelName != nil || imageModelName != nil
                                )
                            }
                            .buttonStyle(.plain)
                            .disabled(isBusyWithTurn)
                            .opacity(isBusyWithTurn ? 0.5 : 1)
                            .accessibilityIdentifier("story.settings.modelConfig")

                            StoryConfigRowDivider(appearance: appearance)

                            Button(action: onSelectPreset) {
                                StoryConfigActionRow(
                                    appearance: appearance,
                                    icon: "slider.horizontal.3",
                                    title: "全局叙事预设",
                                    subtitle: "切换或管理当前生效的 SillyTavern 叙事预设",
                                    badgeText: activePresetName ?? "未启用",
                                    isHighlighted: activePresetName != nil
                                )
                            }
                            .buttonStyle(.plain)
                            .disabled(isBusyWithTurn)
                            .opacity(isBusyWithTurn ? 0.5 : 1)
                            .accessibilityIdentifier("story.settings.preset")

                            StoryConfigRowDivider(appearance: appearance)

                            NavigationLink(value: SettingsSubpageRoute.extensionsWorkshop) {
                                StoryConfigActionRow(
                                    appearance: appearance,
                                    icon: "puzzlepiece.extension",
                                    title: "扩展与酒馆工坊",
                                    subtitle: "循环任务 · 故事配置中心 · 世界书与正则工坊",
                                    badgeText: "进入",
                                    isHighlighted: false
                                )
                            }
                            .buttonStyle(.plain)
                            .disabled(isBusyWithTurn)
                            .opacity(isBusyWithTurn ? 0.5 : 1)
                            .accessibilityIdentifier("story.settings.extensionsWorkshop")

                            StoryConfigRowDivider(appearance: appearance)

                            Button(action: onOpenRequestLog) {
                                StoryConfigActionRow(
                                    appearance: appearance,
                                    icon: queuedFailureCount > 0 ? "exclamationmark.triangle" : "list.bullet.rectangle",
                                    title: "请求与脚本日志",
                                    subtitle: "待处理失败队列 · 近期请求耗时与脱敏错误记录",
                                    badgeText: queuedFailureCount > 0 ? "\(queuedFailureCount) 条待处理" : "查看",
                                    isHighlighted: queuedFailureCount > 0
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("story.settings.requestLog")
                        }
                    }

                    if let onDeleteSession {
                        StoryConfigGroupCard(title: "本局管理", appearance: appearance) {
                            Button(role: .destructive, action: onDeleteSession) {
                                HStack(spacing: 12) {
                                    Image(systemName: "trash")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(appearance.sealAccent)
                                        .frame(width: 32, height: 32)
                                        .background(appearance.sealSoft, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("删除本局故事")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(appearance.sealAccent)
                                        Text("仅删除本局存档与回合，不影响书架原书")
                                            .font(.caption)
                                            .foregroundStyle(appearance.secondary)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 13)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(!canDelete)
                            .opacity(canDelete ? 1 : 0.45)
                            .accessibilityIdentifier("story.settings.deleteSession")
                        }
                    }
                }
                .padding(.horizontal, LibraryAppearance.horizontalInset)
                .padding(.top, 14)
                .padding(.bottom, 28)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(appearance.page.ignoresSafeArea())
            .foregroundStyle(appearance.foreground)
            .tint(appearance.accent)
            .navigationTitle("故事设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(appearance.page, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                        .font(AppVisualStyle.actionFont)
                        .foregroundStyle(appearance.accent)
                }
            }
            .navigationDestination(for: SettingsSubpageRoute.self) { route in
                switch route {
                case .sessionProgress:
                    sessionProgressSubpage
                case .readingDisplay:
                    StoryReadingDisplaySubpage(
                        appearance: appearance,
                        onOpenVisualStyle: onOpenVisualStyle,
                        isImmersiveReading: isImmersiveReading,
                        onToggleImmersive: onToggleImmersive,
                        themeLabel: style.shortLabel
                    )
                case .illustrationRules:
                    StoryIllustrationSettingsSubpage(appearance: appearance)
                case .extensionsWorkshop:
                    extensionsAndWorkshopSubpage
                }
            }
        }
        .preferredColorScheme(appearance.controlColorScheme)
        .accessibilityIdentifier("story.settings.sheet")
    }

    private var sessionOverviewStrip: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(currentSequence > 0 ? "本局 · 第 \(currentSequence) 幕" : "本局 · 序幕")
                .font(.system(.title2, design: .serif).weight(.semibold)).accessibilityAddTraits(.isHeader)
            Button(action: onOpenVisualStyle) {
                Label(style.shortLabel, systemImage: StorySafeSymbol.resolved(style.worldMotif.symbol, fallback: "book.closed"))
                    .font(.footnote.weight(.medium)).padding(.horizontal, 10).padding(.vertical, 5)
                    .background(appearance.accentSoft, in: Capsule()).frame(minHeight: 44)
            }
            .foregroundStyle(appearance.accent)
            Text("主对话  \(modelName ?? "未配置")").font(.subheadline)
            Text("叙事预设  \(activePresetName ?? "原生默认")").font(.subheadline)
            if queuedFailureCount > 0 || modelName == nil {
                Button(action: queuedFailureCount > 0 ? onOpenRequestLog : onOpenModelConfig) {
                    Label(queuedFailureCount > 0 ? "查看 \(queuedFailureCount) 条待处理通知" : "配置主对话模型", systemImage: "exclamationmark.circle")
                        .font(.footnote.weight(.semibold)).frame(minHeight: 44)
                        .padding(.horizontal, 12).background(Color.orange.opacity(0.13), in: Capsule())
                }
                .foregroundStyle(appearance.isDarkSurface ? Color.orange : Color(red: 0.53, green: 0.28, blue: 0.02))
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Level-2 Subpages

    private var sessionProgressSubpage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                StoryConfigGroupCard(title: "剧情记录与分支", appearance: appearance) {
                    VStack(spacing: 0) {
                        Button(action: onOpenMemory) {
                            StoryConfigActionRow(
                                appearance: appearance,
                                icon: pendingMemoryCount > 0 ? "exclamationmark.bubble" : "bookmark",
                                title: "本局记忆",
                                subtitle: "查看已保存记忆条目或手动补记遗漏幕次",
                                badgeText: pendingMemoryCount > 0 ? "\(pendingMemoryCount) 幕待补记" : "查看",
                                isHighlighted: pendingMemoryCount > 0
                            )
                        }
                        .buttonStyle(.plain)

                        StoryConfigRowDivider(appearance: appearance)

                        Button(action: onOpenRecap) {
                            StoryConfigActionRow(
                                appearance: appearance,
                                icon: "clock.arrow.circlepath",
                                title: "剧情回顾",
                                subtitle: "搜人物、正文和总结，回到想看的那一幕",
                                badgeText: recapEntryCount > 0 ? "\(recapEntryCount) 幕" : "暂无",
                                isHighlighted: recapEntryCount > 0
                            )
                        }
                        .buttonStyle(.plain)

                        StoryConfigRowDivider(appearance: appearance)

                        Button(action: onOpenBranchGraph) {
                            StoryConfigActionRow(
                                appearance: appearance,
                                icon: "arrow.triangle.branch",
                                title: "分支图谱与回溯",
                                subtitle: "查看故事分支结构或从历史幕次另走一路",
                                badgeText: "打开",
                                isHighlighted: false
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(isBusyWithTurn)
                        .opacity(isBusyWithTurn ? 0.5 : 1)
                    }
                }

                StoryConfigGroupCard(title: "开场白与同步", appearance: appearance) {
                    VStack(spacing: 0) {
                        Button(action: onOpenOpeningEditor) {
                            StoryConfigActionRow(
                                appearance: appearance,
                                icon: "sparkles",
                                title: hasCustomOpening ? "编辑沉浸开场白" : "编撰沉浸开场白",
                                subtitle: hasCustomOpening ? "修改、润色或重新生成当前序幕" : "为本局自定义沉浸开篇序幕",
                                badgeText: hasCustomOpening ? "已编撰" : "去编撰",
                                isHighlighted: hasCustomOpening
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(isBusyWithTurn)
                        .opacity(isBusyWithTurn ? 0.5 : 1)

                        StoryConfigRowDivider(appearance: appearance)

                        Button(action: onRefreshTurns) {
                            StoryConfigActionRow(
                                appearance: appearance,
                                icon: "arrow.clockwise",
                                title: "刷新回合",
                                subtitle: "重新从本地存储同步本局最新存档",
                                badgeText: "同步",
                                isHighlighted: false
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(isBusyWithTurn)
                        .opacity(isBusyWithTurn ? 0.5 : 1)
                    }
                }
            }
            .padding(.horizontal, LibraryAppearance.horizontalInset)
            .padding(.top, 14)
            .padding(.bottom, 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(appearance.page.ignoresSafeArea())
        .foregroundStyle(appearance.foreground)
        .navigationTitle("本局剧情与推进")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var extensionsAndWorkshopSubpage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                StoryConfigGroupCard(title: "扩展脚本与酒馆配置", appearance: appearance) {
                    VStack(spacing: 0) {
                        Button(action: onOpenExtensionsHub) {
                            StoryConfigActionRow(
                                appearance: appearance,
                                icon: "sparkles.tv",
                                title: "扩展与循环任务",
                                subtitle: "预设周期任务 · 人物与随身状态 · 已导入扩展脚本",
                                badgeText: "进入",
                                isHighlighted: false
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(isBusyWithTurn)
                        .opacity(isBusyWithTurn ? 0.5 : 1)

                        StoryConfigRowDivider(appearance: appearance)

                        Button(action: onOpenConfigCenter) {
                            StoryConfigActionRow(
                                appearance: appearance,
                                icon: "gearshape",
                                title: "故事配置中心",
                                subtitle: "导入角色卡 / 独立世界书 · 酒馆工坊（世界书与正则）",
                                badgeText: "进入",
                                isHighlighted: false
                            )
                        }
                        .buttonStyle(.plain)
                        .disabled(isBusyWithTurn)
                        .opacity(isBusyWithTurn ? 0.5 : 1)
                    }
                }
            }
            .padding(.horizontal, LibraryAppearance.horizontalInset)
            .padding(.top, 14)
            .padding(.bottom, 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(appearance.page.ignoresSafeArea())
        .foregroundStyle(appearance.foreground)
        .navigationTitle("扩展与酒馆工坊")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - In-Theater Conversational AI Onboarding Card

@MainActor
private struct StoryTheaterFloatingStatusBar: View {
    let roleName: String
    let actLabel: String
    let variableSummary: String?
    let isVariablesExpanded: Bool
    let statusBadge: String?
    let isDeletingSession: Bool
    let style: StoryResolvedStyle
    let onBack: () -> Void
    let onOpenRecap: () -> Void
    let onToggleVariables: () -> Void
    let onOpenSettings: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            backButton
            centerStatusCluster
            Button(action: onOpenRecap) {
                Image(systemName: "magnifyingglass")
                    .font(.body.weight(.medium))
                    .foregroundStyle(style.accent)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(YuePressStyle())
            .accessibilityLabel("搜索与回顾剧情")
            .accessibilityIdentifier("story.recap.search")
            settingsButton
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            style.surface.opacity(style.isDark ? 0.94 : 0.96),
            in: Capsule()
        )
        .overlay {
            Capsule()
                .strokeBorder(style.edge.opacity(0.48), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .shadow(color: Color.black.opacity(style.isDark ? 0.14 : 0.07), radius: 5, y: 2)
    }

    private var backButton: some View {
        Button(action: onBack) {
            Image(systemName: "chevron.left")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(style.accent)
                .frame(width: 36, height: 36)
                .background(style.accentSoft.opacity(0.75), in: Circle())
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Circle())
        }
        .buttonStyle(YuePressStyle())
        .accessibilityLabel("返回故事列表")
        .accessibilityIdentifier("story.nav.back")
    }

    private var centerStatusCluster: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(roleName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(style.foreground)
                    .lineLimit(1)

                Text(actLabel)
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(style.accent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(style.accentSoft.opacity(0.85), in: Capsule())
            }

            if variableSummary != nil || statusBadge != nil {
                HStack(spacing: 6) {
                    if let variableSummary {
                        Button(action: onToggleVariables) {
                            HStack(spacing: 4) {
                                Image(systemName: isVariablesExpanded ? "slider.horizontal.below.rectangle" : "slider.horizontal.3")
                                    .font(.system(size: 9, weight: .semibold))
                                    .accessibilityHidden(true)
                                Text(variableSummary)
                                    .font(.caption2.weight(.medium))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(style.foreground.opacity(0.88))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(style.subtleSurface.opacity(0.82), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(isVariablesExpanded ? "收起分支变量卡" : "展开分支变量卡")
                        .accessibilityIdentifier("story.theater.floatingVariables")
                    }

                    if let statusBadge {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(style.accent)
                                .frame(width: 5, height: 5)
                                .accessibilityHidden(true)
                            Text(statusBadge)
                                .font(.caption2)
                                .foregroundStyle(style.secondary)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var settingsButton: some View {
        Button(action: onOpenSettings) {
            Group {
                if isDeletingSession {
                    ProgressView()
                        .tint(style.sealAccent)
                        .scaleEffect(0.8)
                } else {
                    Image(systemName: "gearshape")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(style.accent)
                }
            }
            .frame(width: 36, height: 36)
            .background(style.subtleSurface, in: Circle())
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Circle())
        }
        .buttonStyle(YuePressStyle())
        .accessibilityLabel("故事设置")
        .accessibilityIdentifier("story.session.settings")
    }
}

// MARK: - Turn Edit Sheet

@MainActor
private struct StoryTurnEditSheet: View {
    let appearance: LibraryAppearance
    let turn: StoryTurn
    let onSave: (String, String) async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var actionText: String
    @State private var narrationText: String
    @State private var isSaving = false

    init(
        appearance: LibraryAppearance,
        turn: StoryTurn,
        onSave: @escaping (String, String) async -> Void
    ) {
        self.appearance = appearance
        self.turn = turn
        self.onSave = onSave
        _actionText = State(initialValue: turn.action)
        _narrationText = State(initialValue: turn.narration)
    }

    private var canSave: Bool {
        !isSaving && (turn.assistantText == nil || !narrationText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            && (turn.userText == nil || !actionText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        NavigationStack {
            Form {
                if turn.userText != nil {
                Section {
                    TextEditor(text: $actionText)
                        .frame(minHeight: 72)
                        .font(.subheadline)
                        .foregroundStyle(appearance.foreground)
                        .scrollContentBackground(.hidden)
                } header: {
                    Text("第 \(turn.sequence) 幕 · 玩家行动")
                        .foregroundStyle(appearance.secondary)
                }
                .listRowBackground(appearance.surface)

                }
                if turn.assistantText != nil {
                Section {
                    TextEditor(text: $narrationText)
                        .frame(minHeight: 200)
                        .font(.subheadline)
                        .foregroundStyle(appearance.foreground)
                        .scrollContentBackground(.hidden)
                } header: {
                    Text(turn.isSystem ? "本地注释" : "第 \(turn.sequence) 幕 · \(turn.speakerName ?? "叙事正文")")
                        .foregroundStyle(appearance.secondary)
                }
                .listRowBackground(appearance.surface)
                }
            }
            .scrollContentBackground(.hidden)
            .background(appearance.page.ignoresSafeArea())
            .tint(appearance.accent)
            .navigationTitle("编辑第 \(turn.sequence) 幕")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .foregroundStyle(appearance.secondary)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        isSaving = true
                        Task {
                            await onSave(actionText, narrationText)
                            isSaving = false
                            dismiss()
                        }
                    }
                    .foregroundStyle(appearance.accent)
                    .disabled(!canSave)
                }
            }
        }
    }
}

// MARK: - Isolated Scroll Anchor State (Prevents Full-Page Diff & Sync Disk Write During Scroll)

@MainActor
private final class StoryScrollAnchorStore: ObservableObject {
    @Published private(set) var currentAnchorID: String = "bottom"
    private var persistTask: Task<Void, Never>?

    func setWithoutPersisting(_ anchor: String) {
        if currentAnchorID != anchor {
            currentAnchorID = anchor
        }
    }

    func updateAndPersist(_ anchor: String, defaultsKey: String) {
        if currentAnchorID != anchor {
            currentAnchorID = anchor
        }
        persistTask?.cancel()
        persistTask = Task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            await Task.detached(priority: .utility) {
                UserDefaults.standard.set(anchor, forKey: defaultsKey)
            }.value
        }
    }

    func cancelPendingPersist() {
        persistTask?.cancel()
        persistTask = nil
    }

    func reset() {
        persistTask?.cancel()
        persistTask = nil
        if currentAnchorID != "bottom" {
            currentAnchorID = "bottom"
        }
    }
}

/// Owns `StoryScrollAnchorStore` with zero `@Published` properties so scrolling through
/// turns never triggers `StorySessionTheaterView.body` invalidation.
@MainActor
private final class StoryScrollAnchorHolder: ObservableObject {
    let store = StoryScrollAnchorStore()
}

private struct TheaterBottomKey: PreferenceKey {
    static let defaultValue: Bool? = nil
    static func reduce(value: inout Bool?, nextValue: () -> Bool?) { value = nextValue() ?? value }
}

@MainActor
private struct StoryJumpToBottomButton: View {
    let shouldShow: Bool
    let style: StoryResolvedStyle
    let reduceMotion: Bool
    let onTap: () -> Void

    var body: some View {
        if shouldShow {
            Button(action: onTap) {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.down")
                        .font(.caption.weight(.semibold))
                    Text("回到底部")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(style.accent)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(style.surface, in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(style.edge.opacity(0.48), lineWidth: 0.5)
                }
                .shadow(color: Color.black.opacity(style.isDark ? 0.14 : 0.07), radius: 5, y: 2)
                .frame(minHeight: LibraryAppearance.minimumControlHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(YuePressStyle())
            .accessibilityLabel("回到底部")
            .accessibilityIdentifier("story.theater.jumpToBottom")
            .padding(.bottom, 6)
            .transition(reduceMotion ? .opacity : .scale(scale: 0.9).combined(with: .opacity))
        }
    }
}

// MARK: - Isolated Action Draft State & Settings Badge Snapshot

private struct StorySettingsBadgeSnapshot: Equatable {
    var imageModelName: String? = nil
    var recapEntryCount: Int = 0
    var generatedImageCount: Int = 0
    var characterVisualCount: Int = 0
}

@MainActor
private final class StorySettingsPresentationStore: ObservableObject {
    @Published var isPresented: Bool = false
    @Published var badgeSnapshot = StorySettingsBadgeSnapshot()
    var pendingDismissAction: (@MainActor () -> Void)?
    var pendingProfileDismissAction: (@MainActor () -> Void)?
}

/// Owns `StorySettingsPresentationStore` without publishing changes to `StorySessionTheaterView`,
/// so opening/closing the Settings sheet or updating badge counts never diffs the turns `LazyVStack` or `WKWebView`s.
@MainActor
private final class StorySettingsPresentationHolder: ObservableObject {
    let store = StorySettingsPresentationStore()
}

@MainActor
private struct StorySettingsSheetHost: View {
    @ObservedObject var store: StorySettingsPresentationStore
    let appearance: LibraryAppearance
    let style: StoryResolvedStyle
    let currentSequence: Int
    let activePresetName: String?
    let modelName: String?
    let pendingMemoryCount: Int
    let queuedFailureCount: Int
    let hasCustomOpening: Bool
    let isImmersiveReading: Bool
    let canDelete: Bool
    let isBusyWithTurn: Bool
    let onOpenConfigCenter: () -> Void
    let onSelectPreset: () -> Void
    let onOpenModelConfig: () -> Void
    let onOpenExtensionsHub: () -> Void
    let onOpenVisualStyle: () -> Void
    let onRefreshTurns: () -> Void
    let onToggleImmersive: () -> Void
    let onOpenMemory: () -> Void
    let onOpenRecap: () -> Void
    let onOpenBranchGraph: () -> Void
    let onOpenImageGallery: () -> Void
    let onOpenOpeningEditor: () -> Void
    let onOpenCharacterVisuals: () -> Void
    let onOpenRequestLog: () -> Void
    let onDeleteSession: (() -> Void)?

    var body: some View {
        Color.clear
            .sheet(isPresented: $store.isPresented, onDismiss: {
                if let action = store.pendingDismissAction {
                    store.pendingDismissAction = nil
                    action()
                }
            }) {
                StoryTheaterSettingsSheet(
                    appearance: appearance,
                    style: style,
                    currentSequence: currentSequence,
                    activePresetName: activePresetName,
                    modelName: modelName,
                    imageModelName: store.badgeSnapshot.imageModelName,
                    pendingMemoryCount: pendingMemoryCount,
                    queuedFailureCount: queuedFailureCount,
                    recapEntryCount: store.badgeSnapshot.recapEntryCount,
                    generatedImageCount: store.badgeSnapshot.generatedImageCount,
                    characterVisualCount: store.badgeSnapshot.characterVisualCount,
                    hasCustomOpening: hasCustomOpening,
                    isImmersiveReading: isImmersiveReading,
                    canDelete: canDelete,
                    isBusyWithTurn: isBusyWithTurn,
                    onOpenConfigCenter: onOpenConfigCenter,
                    onSelectPreset: onSelectPreset,
                    onOpenModelConfig: onOpenModelConfig,
                    onOpenExtensionsHub: onOpenExtensionsHub,
                    onOpenVisualStyle: onOpenVisualStyle,
                    onRefreshTurns: onRefreshTurns,
                    onToggleImmersive: onToggleImmersive,
                    onOpenMemory: onOpenMemory,
                    onOpenRecap: onOpenRecap,
                    onOpenBranchGraph: onOpenBranchGraph,
                    onOpenImageGallery: onOpenImageGallery,
                    onOpenOpeningEditor: onOpenOpeningEditor,
                    onOpenCharacterVisuals: onOpenCharacterVisuals,
                    onOpenRequestLog: onOpenRequestLog,
                    onDeleteSession: onDeleteSession
                )
            }
    }
}

/// Owns `StoryActionDraftStore` without `@Published` properties so typing, `/setinput`,
/// or clearing the draft never triggers `StorySessionTheaterView.body` redraws.
@MainActor
private final class StoryActionDraftHolder: ObservableObject {
    let store = StoryActionDraftStore()
}

@MainActor
private struct StoryImmersiveComposeButtonLabel: View {
    @ObservedObject var draftStore: StoryActionDraftStore

    var body: some View {
        let trimmed = draftStore.trimmedText
        Text(trimmed.isEmpty ? "执笔行动" : "继续草稿（\(trimmed.count)字）")
            .font(.subheadline.weight(.semibold))
            .multilineTextAlignment(.center)
    }
}

@MainActor
private struct StoryActionSuggestionsDraftWrapper: View {
    @ObservedObject var draftStore: StoryActionDraftStore
    let actLabel: String
    let choices: [String]
    var tips: String? = nil
    let blockedChoice: String?
    let isDisabled: Bool
    let style: StoryResolvedStyle
    let reduceMotion: Bool
    let onSelectChoice: (String) -> Void
    let onAppendBlockedChoice: (String) -> Void
    let onDismissBlockedChoice: () -> Void

    var body: some View {
        StoryActionSuggestionsStrip(
            actLabel: actLabel,
            choices: choices,
            tips: tips,
            currentDraft: draftStore.text,
            blockedChoice: draftStore.text.isEmpty ? nil : blockedChoice,
            isDisabled: isDisabled,
            style: style,
            reduceMotion: reduceMotion,
            onSelectChoice: onSelectChoice,
            onAppendBlockedChoice: onAppendBlockedChoice,
            onDismissBlockedChoice: onDismissBlockedChoice
        )
    }
}

@MainActor
private struct StoryActionComposerInputRow: View {
    @ObservedObject var draftStore: StoryActionDraftStore
    let style: StoryResolvedStyle
    @Environment(\.dynamicTypeSize) private var dynamicType
    let isActionFocused: FocusState<Bool>.Binding
    let isBusyWithTurn: Bool
    let isPreparingDraft: Bool
    let isGeneratingRemote: Bool
    let hasModelConfig: Bool
    let isDirectSend: Bool
    let canSubmitBaseWithoutDraft: Bool
    let reduceMotion: Bool
    let hasReply: Bool
    let hasChoices: Bool
    let hasParent: Bool
    let canReorder: Bool
    let canConnectBook: Bool
    let canArrange: Bool
    let canEditHearing: Bool
    let speaker: String
    let onCreativeAction: (StoryCreativeAction) -> Void
    let onOpenModelConfig: () -> Void
    let onPreviewRequest: () -> Void
    let onSend: () -> Void

    private var canSubmit: Bool {
        canSubmitBaseWithoutDraft && !draftStore.trimmedText.isEmpty
    }

    var body: some View {
        if dynamicType.isAccessibilitySize {
            VStack(spacing: 4) {
                field
                HStack(spacing: 8) {
                    menu
                    Spacer(minLength: 0)
                    sendControls
                }
            }
        } else {
            HStack(alignment: .bottom, spacing: 6) {
                menu
                field
                sendControls
            }
        }
    }

    private var menu: some View {
        StoryCreativeMenu(hasText: !draftStore.trimmedText.isEmpty, hasReply: hasReply,
                          hasChoices: hasChoices, hasParent: hasParent, canReorder: canReorder,
                          canConnectBook: canConnectBook, canArrange: canArrange,
                          canEditHearing: canEditHearing, speaker: speaker, select: onCreativeAction)
            .foregroundStyle(style.accent)
            .disabled(isBusyWithTurn)
    }

    private var field: some View {
        let active = isActionFocused.wrappedValue
        let shape = RoundedRectangle(cornerRadius: 19, style: .continuous)
        return TextField(
            "写下你的行动或台词…", text: $draftStore.text,
            prompt: Text("写下你的行动或台词…").foregroundColor(style.secondary), axis: .vertical
        )
        .font(.body)
        .foregroundStyle(style.foreground)
        .tint(style.accent)
        .lineLimit(1...5)
        .submitLabel(.return)
        .focused(isActionFocused)
        .disabled(isBusyWithTurn)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
        .background(style.subtleSurface, in: shape)
        .overlay {
            shape.strokeBorder(active ? style.accent.opacity(0.78) : style.edge.opacity(0.4),
                               lineWidth: active ? 1.1 : 0.6)
                .allowsHitTesting(false)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: active)
        .accessibilityIdentifier("story.action.input")
    }

    @ViewBuilder private var sendControls: some View {
        if !hasModelConfig {
            Button(action: onOpenModelConfig) {
                Text("配模型")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 12)
                    .frame(minHeight: LibraryAppearance.minimumControlHeight)
            }
            .buttonStyle(AppControlButtonStyle(foreground: style.primaryButtonForeground,
                                               surface: style.accent, cornerRadius: 22))
            .disabled(isBusyWithTurn)
            .accessibilityLabel("配置自带密钥模型接口以发送行动")
            .accessibilityIdentifier("story.action.configureModel")
        } else {
            if isDirectSend {
                Button(action: onPreviewRequest) {
                    Image(systemName: "eye")
                        .font(.body.weight(.medium))
                        .foregroundStyle(style.accent)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(YuePressStyle())
                .disabled(!canSubmit)
                .accessibilityLabel("预览本次发送清单")
                .accessibilityIdentifier("story.action.previewRequest")
            }
            StoryInkSendKey(enabled: canSubmit, busy: isPreparingDraft || isGeneratingRemote,
                            direct: isDirectSend, style: style, action: onSend)
                .accessibilityLabel(isDirectSend ? "直接发送本幕行动" : "预览请求并确认向模型发送")
                .accessibilityIdentifier("story.action.generateRemote")
        }
    }
}

private struct StoryCommitRule: View {
    let active: Bool
    let style: StoryResolvedStyle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var revealed = false
    var body: some View {
        Rectangle().fill(style.edge.opacity(0.7)).frame(height: 0.5)
            .overlay(alignment: .trailing) {
                if active {
                    Rectangle().fill(style.accent).frame(height: 0.7)
                        .scaleEffect(x: revealed || reduceMotion ? 1 : 0, anchor: .leading)
                    Image(systemName: style.worldMotif.symbol).font(.caption).foregroundStyle(style.sealAccent)
                        .padding(4).background(style.pageBackground)
                        .opacity(revealed || reduceMotion ? 1 : 0)
                }
            }
            .task(id: active) {
                revealed = false
                guard active, !reduceMotion else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.24)) { revealed = true }
            }
            .accessibilityHidden(true)
    }
}

@MainActor
private struct StoryInkSendKey: View {
    let enabled: Bool, busy: Bool, direct: Bool
    let style: StoryResolvedStyle
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var body: some View {
        Button(action: action) {
            Group {
                if busy {
                    ProgressView().tint(style.accent)
                } else if direct {
                    Text("直发").font(.footnote.bold())
                } else {
                    Image(systemName: "arrow.up")
                        .font(.headline.weight(.semibold))
                }
            }
            .foregroundStyle(enabled && !busy ? style.primaryButtonForeground : style.accent)
            .padding(.horizontal, direct ? 8 : 0)
            .frame(minWidth: 46, minHeight: 46)
            .background(enabled && !busy ? style.accent : style.accentSoft, in: Capsule())
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: enabled)
        }
        .buttonStyle(YuePressStyle())
        .disabled(!enabled || busy)
    }
}

// MARK: - Isolated High-Frequency Streaming State & Card

@MainActor
private final class StoryStreamingStore: ObservableObject {
    @Published var actionText: String = ""
    @Published var narration: String = ""
    @Published var startedAt: Date?

    private var pendingNarration: String?
    var latestNarration: String { pendingNarration ?? narration }
    private var lastPublishedAt: Date?
    private var flushTask: Task<Void, Never>?
    private static let throttleInterval: TimeInterval = 0.06

    func begin(actionText: String) {
        flushTask?.cancel()
        flushTask = nil
        pendingNarration = nil
        lastPublishedAt = nil
        self.actionText = actionText
        self.narration = ""
        self.startedAt = Date()
    }

    func update(narration: String) {
        guard self.narration != narration || pendingNarration != nil else { return }
        let now = Date()
        let isFirstNonEmpty = self.narration.isEmpty && !narration.isEmpty
        let elapsed = lastPublishedAt.map { now.timeIntervalSince($0) } ?? Self.throttleInterval
        if isFirstNonEmpty || elapsed >= Self.throttleInterval {
            flushTask?.cancel()
            flushTask = nil
            pendingNarration = nil
            self.narration = narration
            lastPublishedAt = now
            return
        }
        pendingNarration = narration
        guard flushTask == nil else { return }
        let remaining = max(0.01, Self.throttleInterval - elapsed)
        flushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            self.flushTask = nil
            if let pending = self.pendingNarration {
                self.pendingNarration = nil
                if self.narration != pending {
                    self.narration = pending
                }
                self.lastPublishedAt = Date()
            }
        }
    }

    func reset() {
        flushTask?.cancel()
        flushTask = nil
        pendingNarration = nil
        lastPublishedAt = nil
        actionText = ""
        narration = ""
        self.startedAt = nil
    }
}

/// Owns `StoryStreamingStore` without publishing changes to `StorySessionTheaterView`,
/// isolating SSE token streaming updates strictly to `StoryStreamingDraftCard`.
@MainActor
private final class StoryStreamingStoreHolder: ObservableObject {
    let store = StoryStreamingStore()
}

// MARK: - Lightweight Per-Turn Regex & Segment Render Cache

private struct StoryTurnRenderCacheKey: Hashable {
    let turnID: UUID
    let speakerID: UUID?
    let narration: String
    let depth: Int?
    let messageDepth: Int?
    let playerText: String?
    let playerDepth: Int?
    let regexFingerprint: String
}

private struct StorySmallBlock {
    let prose: String
    let choices: [String]
    let tips: String?
}

private struct StoryCachedTurnRender {
    let displayedPlayerText: String?
    let thinkingSplit: StoryThinkingSplit
    let renderedNarration: String
    let smallBlock: StorySmallBlock
    let proseNarration: String
    let segments: [StoryProseSegment]
    let hasStructuredSegment: Bool
}

/// Caches per-turn CoT extraction, display regex output, `<small>` action block extraction,
/// and frontend HTML segmentation. Both sides of a turn can change independently.
/// Bounded at 300 entries to protect memory in ultra-long sessions without touching UI state.
@MainActor
private final class StoryTurnRenderCache {
    private static let maxEntries = 300
    private var storage: [StoryTurnRenderCacheKey: StoryCachedTurnRender] = [:]
    private var insertionOrder: [StoryTurnRenderCacheKey] = []

    func render(
        turnID: UUID,
        narration: String,
        depth: Int,
        messageDepth: Int?,
        playerText: String?,
        playerDepth: Int?,
        pipeline: StoryRegexPipeline,
        regexFingerprint: String
    ) -> StoryCachedTurnRender {
        let key = StoryTurnRenderCacheKey(
            turnID: turnID,
            speakerID: pipeline.historicalSpeakerID,
            narration: narration,
            depth: pipeline.hasDisplayDepthFilter ? depth : nil,
            messageDepth: pipeline.hasDisplayDepthFilter ? messageDepth : nil,
            playerText: playerText,
            playerDepth: pipeline.hasDisplayDepthFilter ? playerDepth : nil,
            regexFingerprint: regexFingerprint
        )
        if let cached = storage[key] {
            return cached
        }
        // Extract CoT before display regex rules so presets that strip <thinking> never hide it from user opt-in.
        let thinkingSplit = pipeline.displayedThinking(StoryThinkingExtractor.extract(from: narration, allowUnclosed: false),
                                                        depth: depth, visibleMessageDepth: messageDepth)
        let renderedNarration = pipeline.displayText(thinkingSplit.prose, depth: depth, visibleMessageDepth: messageDepth)
        let extracted = StoryActionSuggestions.extractSmallBlock(from: renderedNarration)
        let smallBlock = StorySmallBlock(
            prose: extracted.prose,
            choices: extracted.choices,
            tips: extracted.tips
        )
        let proseNarration = smallBlock.prose
        let segments = StoryFrontendBlockParser.split(proseNarration).filter { segment in
            if case .html(let htmlFragment) = segment {
                return !StoryTurnNarrationContentView.isBlankHTMLFragment(htmlFragment)
            }
            return true
        }
        let hasStructuredSegment = segments.contains { segment in
            switch segment {
            case .prose:
                return false
            case .html, .details, .comment:
                return true
            }
        }
        let computed = StoryCachedTurnRender(
            displayedPlayerText: playerText.map { pipeline.displayAction($0, depth: depth, visibleMessageDepth: playerDepth) },
            thinkingSplit: thinkingSplit,
            renderedNarration: renderedNarration,
            smallBlock: smallBlock,
            proseNarration: proseNarration,
            segments: segments,
            hasStructuredSegment: hasStructuredSegment
        )
        storage[key] = computed
        insertionOrder.append(key)
        if storage.count > Self.maxEntries {
            evictOldEntries()
        }
        return computed
    }

    func clear() {
        storage.removeAll(keepingCapacity: false)
        insertionOrder.removeAll(keepingCapacity: false)
    }

    private func evictOldEntries() {
        let targetCount = Self.maxEntries / 2
        while storage.count > targetCount, !insertionOrder.isEmpty {
            let oldest = insertionOrder.removeFirst()
            storage.removeValue(forKey: oldest)
        }
    }
}

/// Owns `StoryTurnRenderCache` with zero `@Published` properties so cache access never
/// triggers redundant SwiftUI invalidations during scrolling or draft editing.
@MainActor
private final class StoryTurnRenderCacheHolder: ObservableObject {
    let cache = StoryTurnRenderCache()
}

@MainActor
private struct StoryTurnProgressStrip: View {
    @ObservedObject var store: StoryStreamingStore
    @ObservedObject var gallery = StoryGeneratedImageGalleryStore.shared
    let style: StoryResolvedStyle
    let sessionID: UUID
    let preparing: Bool, generating: Bool, checking: Bool
    let directorRunning: Bool, directorQueued: Bool
    let notice: String?
    let hasFragment: Bool
    let failureCount: Int
    let retryTitle: String?
    let onRetry: () -> Void
    let onDetails: () -> Void
    let onCancel: () -> Void

    private var phase: String? {
        if checking { return "核对存档…" }
        if preparing { return notice == "正在判定局势…" ? "判定局势…" : "准备钩子与请求…" }
        if generating { return store.narration.isEmpty ? "等待首字" : "写作中" }
        if let notice { return notice }
        if hasFragment { return "已保留中断片段" }
        if directorRunning { return "导演提炼中" }
        if directorQueued { return "正文已存 · 配图排队中" }
        let images = gallery.generationStatuses.filter { $0.key.sessionID == sessionID }
        if images.values.contains(.generating) { return "绘制中" }
        if images.values.contains(.queued) { return "配图排队中" }
        if failureCount > 0 { return "\(failureCount) 条待处理通知" }
        return nil
    }

    var body: some View {
        if let phase {
            let hasDetails = notice != nil || hasFragment || failureCount > 0
            HStack(spacing: 8) {
                if preparing || generating || directorRunning || directorQueued {
                    ProgressView().controlSize(.small).tint(style.accent)
                }
                Button(action: onDetails) {
                    Text(phase).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .disabled(!hasDetails)
                .foregroundStyle(style.foreground)
                if generating {
                    if let start = store.startedAt {
                        TimelineView(.periodic(from: start, by: 1)) { context in
                            Text("\(max(0, Int(context.date.timeIntervalSince(start))))s")
                                .monospacedDigit().foregroundStyle(style.secondary)
                                .accessibilityIdentifier("story.streaming.elapsed")
                        }
                    }
                    Button("停止", action: onCancel)
                        .disabled(checking)
                        .foregroundStyle(style.sealAccent)
                        .accessibilityLabel("取消本次模型生成")
                        .accessibilityIdentifier("story.streaming.cancel")
                } else if !preparing {
                    if hasDetails { Button(hasFragment ? "片段" : "详情", action: onDetails) }
                    if let retryTitle { Button(retryTitle, action: onRetry) }
                }
            }
            .font(.caption.weight(.semibold))
            .buttonStyle(.plain)
            .foregroundStyle(style.accent)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background(style.accentSoft, in: Capsule())
            .accessibilityIdentifier("story.theater.progressStrip")
        }
    }
}

@MainActor
private struct StoryStreamingDraftCard: View {
    @ObservedObject var store: StoryStreamingStore
    let roleName: String
    let style: StoryResolvedStyle
    @State private var hasRevealedProse = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let showThinkingChain: Bool

    var body: some View {
        let thinkingSplit = StoryThinkingExtractor.extract(from: store.narration, allowUnclosed: true)
        let sanitizedStreaming = StorySessionTheaterView.sanitizeStreamingDisplayText(thinkingSplit.prose)
        let hasThinkingSection = thinkingSplit.isStreamingThinking
            || (thinkingSplit.thinking?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)

        return VStack(alignment: .leading, spacing: 12) {
            if !store.actionText.isEmpty {
                streamingActionBlock(text: store.actionText, subtitle: "\(roleName) · 落笔中")
            }

            VStack(alignment: .leading, spacing: 12) {
                if hasThinkingSection {
                    StoryThinkingChainCard(
                        thinking: thinkingSplit.thinking ?? "",
                        isStreaming: thinkingSplit.isStreamingThinking,
                        defaultExpanded: showThinkingChain,
                        style: style,
                        toggleAccessibilityID: "story.streaming.thinking"
                    )
                }

                if store.narration.isEmpty {
                    Text("正在等待远端模型返回首个片段…")
                        .font(style.proseFont)
                        .foregroundStyle(style.secondary)
                        .accessibilityIdentifier("story.streaming.text")
                } else if sanitizedStreaming.isEmpty {
                    Text(thinkingSplit.isStreamingThinking ? "正在构思剧情，思考完成后开始续写正文…" : "正在整理叙事片段…")
                        .font(style.proseFont)
                        .foregroundStyle(style.secondary)
                        .accessibilityIdentifier("story.streaming.text")
                } else {
                    let streamed = StorySessionTheaterView.formatProse(sanitizedStreaming)
                    VStack(alignment: .leading, spacing: 12) {
                        if let heading = streamed.chapterHeading {
                            Text(heading)
                                .font(style.chapterHeadingFont)
                                .foregroundStyle(style.foreground)
                        }
                        ForEach(streamed.paragraphs.indices, id: \.self) { idx in
                            StoryProseParagraphView(paragraph: streamed.paragraphs[idx], style: style,
                                                    trailingCursor: idx == streamed.paragraphs.count - 1, selectable: false)
                                .equatable()
                        }
                    }
                    .opacity(hasRevealedProse || reduceMotion ? 1 : 0)
                    .onAppear {
                        guard !hasRevealedProse else { return }
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.12)) { hasRevealedProse = true }
                    }
                    .accessibilityIdentifier("story.streaming.text")
                }
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityIdentifier("story.streaming.card")
    }

    private func streamingActionBlock(text: String, subtitle: String) -> some View {
        let cornerRadius = max(10, style.cardCornerRadius - 4)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "pencil.line")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(style.accent)
                    .accessibilityHidden(true)
                Text(subtitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(style.accent)
                Spacer(minLength: 4)
                Text("你的行动")
                    .font(.caption2)
                    .foregroundStyle(style.secondary.opacity(0.75))
            }
            Text(text)
                .font(style.proseFont)
                .lineSpacing(5)
                .foregroundStyle(style.foreground.opacity(0.95))
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .background(style.accentSoft.opacity(0.26), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(alignment: .leading) {
            Capsule()
                .fill(style.accent)
                .frame(width: 2)
                .padding(.vertical, 6)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }
}

@MainActor private struct StoryTheaterReadingSettingsRows: View {
    let appearance: LibraryAppearance, isImmersiveReading: Bool
    init(appearance: LibraryAppearance, isImmersiveReading: Bool) { self.appearance = appearance; self.isImmersiveReading = isImmersiveReading }
    @ObservedObject private var imageStyleStore = StoryImageStyleObservableStore.shared
    @AppStorage(StoryImageRuntimeSettings.autoGenerateKey) private var autoGenerateImages = true
    @AppStorage(StoryReadingDensity.storageKey) private var readingDensityRaw = StoryReadingDensity.comfortable.rawValue

    private var illustrationBadgeText: String {
        let modeText = autoGenerateImages ? "自动" : "手动"
        return "\(modeText) · \(imageStyleStore.selectedPreset.name)"
    }

    private var readingBadgeText: String {
        let density = StoryReadingDensity.resolved(from: readingDensityRaw).displayName
        return isImmersiveReading ? "\(density) · 专注中" : density
    }

    var body: some View {
        VStack(spacing: 0) {
            NavigationLink(value: StoryTheaterSettingsSheet.SettingsSubpageRoute.readingDisplay) {
                StoryConfigActionRow(
                    appearance: appearance,
                    icon: "textformat.size",
                    title: "阅读表现与排版",
                    subtitle: "字体风格 · 留白行距 · 台词分层 · 思维链 · 专注阅读",
                    badgeText: readingBadgeText,
                    isHighlighted: isImmersiveReading
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("story.settings.readingDisplay")

            StoryConfigRowDivider(appearance: appearance)

            NavigationLink(value: StoryTheaterSettingsSheet.SettingsSubpageRoute.illustrationRules) {
                StoryConfigActionRow(
                    appearance: appearance,
                    icon: "sparkles.rectangle.stack",
                    title: "正文生图与导演规则",
                    subtitle: "主画风 · 自动生图 · 锚点配图 · 并发/顺序 · 参考图",
                    badgeText: illustrationBadgeText,
                    isHighlighted: autoGenerateImages
                )
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("story.settings.illustrationRules")

            StoryConfigRowDivider(appearance: appearance)

            StoryFateDiceSettingsRows(
                appearance: appearance,
                accessibilityPrefix: "story.settings.fateDice"
            )
            StoryConfigRowDivider(appearance: appearance)
            StoryHapticSettingsRow(appearance: appearance)
        }
    }
}

// Subscriptions used only by narration, not by the composer, floating deck or settings host.
private struct StoryTurnRenderPreferences {
    let showThinking: Bool, renderHTML: Bool, bridge: Bool, floor: Int, template: Bool, html: String, pattern: String
}

@MainActor private struct StoryTheaterRenderPreferences<Content: View>: View {
    @AppStorage(StoryXiaoBaiXRuntimeSettings.blockRenderEnabledKey) private var xiaoBaiXBlockRenderEnabled = true
    @AppStorage(StoryXiaoBaiXRuntimeSettings.renderFloorLimitKey) private var xiaoBaiXRenderFloorLimit = StoryXiaoBaiXRuntimeSettings.defaultRenderFloorLimit
    @AppStorage(StoryXiaoBaiXRuntimeSettings.interactiveBridgeEnabledKey) private var xiaoBaiXInteractiveBridgeEnabled = true
    @AppStorage(StoryXiaoBaiXRuntimeSettings.immersiveTemplateEnabledKey) private var xiaoBaiXImmersiveTemplateEnabled = false
    @AppStorage(StoryXiaoBaiXRuntimeSettings.immersiveTemplateHTMLKey) private var xiaoBaiXImmersiveTemplateHTML = ""
    @AppStorage(StoryXiaoBaiXRuntimeSettings.immersiveTemplatePatternKey) private var xiaoBaiXImmersiveTemplatePattern = ""
    @AppStorage("story.showThinkingChain") private var showThinkingChain = false
    @ViewBuilder let content: (StoryTurnRenderPreferences) -> Content
    init(@ViewBuilder content: @escaping (StoryTurnRenderPreferences) -> Content) { self.content = content }
    var body: some View {
        content(.init(showThinking: showThinkingChain, renderHTML: xiaoBaiXBlockRenderEnabled,
                      bridge: xiaoBaiXInteractiveBridgeEnabled, floor: StoryXiaoBaiXRuntimeSettings.normalizedRenderFloorLimit(xiaoBaiXRenderFloorLimit),
                      template: xiaoBaiXImmersiveTemplateEnabled, html: xiaoBaiXImmersiveTemplateHTML, pattern: xiaoBaiXImmersiveTemplatePattern))
    }
}

@MainActor private struct StoryTheaterTurnsSectionView<Row: View>: View {
    let turns: [StoryTurn], appearance: LibraryAppearance
    let onRowAppear: (StoryTurn) -> Void
    let foldedAction: (StoryTurn) -> String?
    @ViewBuilder let row: (StoryTurn) -> Row
    @AppStorage(StoryTurnFoldPolicy.storageKey) private var foldRecentLimit = StoryTurnFoldPolicy.defaultLimit
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding private var manuallyExpandedTurnIDs: Set<UUID>
    let topInset: CGFloat

    init(turns: [StoryTurn], appearance: LibraryAppearance, expanded: Binding<Set<UUID>>, topInset: CGFloat,
         onRowAppear: @escaping (StoryTurn) -> Void,
         foldedAction: @escaping (StoryTurn) -> String?, @ViewBuilder row: @escaping (StoryTurn) -> Row) {
        self.turns = turns; self.appearance = appearance; self.onRowAppear = onRowAppear; self.row = row
        self.foldedAction = foldedAction
        self._manuallyExpandedTurnIDs = expanded
        self.topInset = topInset
    }

    var body: some View {
        let limit = StoryTurnFoldPolicy.normalizedLimit(foldRecentLimit)
        let oldCount = limit == 0 ? 0 : max(0, turns.count - limit)
        LazyVStack(alignment: .leading, spacing: 20) {
            if oldCount > 0 {
                let expanded = turns.prefix(oldCount).reduce(0) { $0 + (manuallyExpandedTurnIDs.contains($1.id) ? 1 : 0) }
                VStack(alignment: .leading, spacing: 6) {
                    Text("已折叠 \(oldCount - expanded) 幕 · 自动保留最近 \(limit) 幕展开")
                    HStack {
                        Button("全部展开") { manuallyExpandedTurnIDs = Set(turns.prefix(oldCount).map(\.id)) }.disabled(expanded == oldCount)
                        Button("恢复折叠") { manuallyExpandedTurnIDs.removeAll() }.disabled(expanded == 0)
                    }.buttonStyle(.bordered)
                }.font(.footnote).foregroundStyle(appearance.secondary)
            }
            ForEach(Array(turns.enumerated()), id: \.element.id) { index, turn in
                Group {
                    if StoryTurnFoldPolicy.shouldFold(turnPosition: index, totalCount: turns.count, keepRecentCount: limit, isManuallyExpanded: manuallyExpandedTurnIDs.contains(turn.id)) {
                        Button { manuallyExpandedTurnIDs.insert(turn.id) } label: {
                            HStack {
                                Text("第 \(turn.sequence) 幕").font(.caption.weight(.semibold))
                                if let text = foldedAction(turn) { Text(text).font(.subheadline).lineLimit(1) }
                                Spacer(); Image(systemName: "chevron.down")
                            }.padding(12).background(appearance.surface, in: RoundedRectangle(cornerRadius: 12))
                        }.buttonStyle(.plain).accessibilityHint("展开本幕正文与前端")
                    } else { row(turn) }
                }
                // Keep the act heading below the floating controls when jumping.
                .padding(.top, topInset)
                .id(turn.id)
                .padding(.top, -topInset)
                .onAppear { onRowAppear(turn) }
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.25, dampingFraction: 0.9), value: manuallyExpandedTurnIDs)
        .onChange(of: foldRecentLimit) { _ in manuallyExpandedTurnIDs.removeAll() }
    }
}
