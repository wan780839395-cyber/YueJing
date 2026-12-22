import Combine
import Foundation
import os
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

    func clearSkip(sessionID: UUID) {
        if latestSkipBySession[sessionID] != nil { latestSkipBySession[sessionID] = nil }
    }
}

/// Native iOS 16.6 SwiftUI Story Theater for an active `StorySession`.
/// Presents book-first long-form typography with clear chapter/prose hierarchy.
/// New turns are exclusively generated via user-confirmed BYOK model requests;
/// persisted legacy offline turns remain readable with honest source attribution.
@MainActor
struct StorySessionTheaterView: View {
    struct FormattedProse: Equatable, Sendable {
        let chapterHeading: String?
        let paragraphs: [String]
    }

    private typealias ActionSuggestionScope = StoryActionSuggestions.Scope

    static func forkBadgeLabel(for forkSequence: Int?) -> String? {
        guard let forkSequence else { return nil }
        if forkSequence == 0 { return "开篇分支" }
        if forkSequence > 0 { return "第 \(forkSequence) 幕后分支" }
        return "故事分支"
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
    var entry: StoryTheaterEntry = .history
    var onTimelineCreated: ((StorySession, StoryTurnBranchAction, Int) -> Void)? = nil
    @State private var turnReview: StoryTurnReview?
    @State private var completedReview: CompletedTurnReview?
    @State private var handledFirstEntry = false
    @State private var turns: [StoryTurn] = []
    @State private var hasLoadedTurns = false
    @AppStorage(StoryNewProseScrollPolicy.storageKey) private var newProseLandingRaw = StoryNewProseScrollPolicy.defaultMode.rawValue
    @State private var pendingProseStartTurnID: UUID?
    @State private var forceProseStartTurnID: UUID?
    @StateObject private var scrollAnchorHolder = StoryScrollAnchorHolder()
    @State private var hasRestoredInitialAnchor = false
    @StateObject private var handDeck = StoryHandDeckOwner()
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
        let trace = StoryRequestTrace()
        let replyAnchor: StoryTheaterScroll.ReplyAnchor?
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
    @State private var afterFailureSheet: (() -> Void)?
    @State private var composerScrollRequest = false
    @State private var pendingDraftPreparedConfig: StoryModelConfiguration?
    @State private var isPreparingDraft = false
    @State private var pendingRetrieval: String?
    @State private var isGeneratingRemote = false
    @State private var preparingReplacementID: UUID?
    @State private var streamingReplacementID: UUID?
    @State private var rewrittenAction: String?
    @StateObject private var streamingHolder = StoryStreamingStoreHolder()
    @StateObject private var turnRenderCacheHolder = StoryTurnRenderCacheHolder()
    @State private var memoryReview: StoryMemoryReview?
    private var pendingMemoryTurns: [StoryTurn] { memoryReview?.turns ?? [] }
    @State private var isLoadingPendingMemory = false
    @State private var isPresentingMemorySheet = false
    @State private var highlightedMemoryTurnID: UUID?
    @State private var pendingMemoryDraft: StoryMemoryRepairDraft?
    @State private var preparingMemoryTurnID: UUID?
    @State private var isRepairingMemory = false
    @State private var repairingMemorySequence: Int?
    @State private var memoryStatusMessage: String?
    @State private var stageSummaryError: String?
    @State private var latestStageSummaryText: String?
    @State private var isRunningStageSummary = false
    @State private var isBatchRepairingMemory = false
    @State private var batchMemoryProgressText: String?
    @State private var activeStageSummaryID: UUID?
    @State private var activeBatchMemoryID: UUID?
    @State private var stageSummaryTask: Task<Void, Never>?
    @State private var batchMemoryTask: Task<Void, Never>?
    @State private var currentSuggestions: [String] = []
    @State private var authorOptionScope: ActionSuggestionScope?
    @State private var currentSuggestionTips: String?
    @State private var currentSuggestionScope: ActionSuggestionScope?
    @State private var blockedSuggestionChoice: String?
    @State private var blockedSuggestionScope: ActionSuggestionScope?
    @State private var isViewActive = false
    @State private var loadGeneration = UUID()
    @State private var memoryPendingGeneration = UUID()
    @State private var activePrepareID: UUID?
    @State private var activeGenerateID: UUID?
    @State private var activeMemoryPrepareID: UUID?
    @State private var activeMemoryRepairID: UUID?
    @State private var loadTask: Task<Void, Never>?
    @State private var memoryPendingTask: Task<Void, Never>?
    @State private var prepareTask: Task<Void, Never>?
    @State private var generateTask: Task<Void, Never>?
    @State private var memoryPrepareTask: Task<Void, Never>?
    @State private var memoryRepairTask: Task<Void, Never>?
    @State private var branchVariables: [String: String] = [:]
    @State private var isVariablesExpanded = false
    @State private var displayRegexPipeline = StoryRegexPipeline()
    @State private var displayRegexFingerprint: String = StoryRegexPipeline().cacheFingerprint
    @State private var nativeDisplayRegex = StoryRegexPipeline()
    @State private var displayVariablesTask: Task<Void, Never>?
    @State private var displayCompileTask: Task<Void, Never>?
    @State private var displayVariablesReadID = UUID()
    @State private var displayReadiness: StoryDisplayReadiness = .loading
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
    @State private var autoIndexedPrologueSignatures: Set<String> = []
    @State private var openingAdvice: StoryOpeningAdvice?
    @State private var openingConfiguration: StoryDirectorRouting.Role?
    @State private var installedQuickActions: [StoryQuickAction] = []
    @State private var cachedQuickReplies: [StoryQuickAction] = []
    @State private var cachedQuickRepliesSessionID: UUID?
    @State private var activeSessionID: UUID?
    @State private var manuallyExpandedPrologue = false
    @State private var cachedWorldGenre: StoryWorldGenre?
    @State private var cachedWorldGenreSessionID: UUID?
    private func replies(for target: StorySession) -> [StoryQuickAction] {
        if cachedQuickRepliesSessionID == target.id { return cachedQuickReplies }
        return StoryQuickReplySetStore.load(for: target).resolving(installedQuickActions)
    }
    private func refreshCachedQuickReplies(for target: StorySession? = nil) {
        let resolvedSession = target ?? effectiveSession
        cachedQuickReplies = StoryQuickReplySetStore.load(for: resolvedSession).resolving(installedQuickActions)
        cachedQuickRepliesSessionID = resolvedSession.id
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
    private enum CharacterPanel: String, Identifiable {
        case profile, directory
        var id: String { rawValue }
    }

    @State private var characterPanel: CharacterPanel?
    @State private var isPresentingCharacterVisuals = false
    @State private var isPresentingActionTemplates = false
    @State private var isPresentingDraftEditor = false
    @State private var isPresentingExtensionsHub = false
    @State private var pluginShortcut: StoryTheaterPluginShortcut?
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
    @Environment(\.verticalSizeClass) private var verticalSizeClass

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
            || isDeletingSession
            || pendingDraft != nil
    }

    private var pendingMemoryTurnIDs: Set<UUID> {
        Set(pendingMemoryTurns.map(\.id))
    }

    private var isBusyWithTurn: Bool {
        isPreparingDraft || isGeneratingRemote || isDeletingSession || isMemoryWorkBusy
            || localTurnTask != nil || quickActionVarTask != nil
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
    }

    private var canReviewTurn: Bool {
        canForkStory && !isCheckingCommit && onTimelineCreated != nil && groupRound?.automatic != true
    }

    private func reviewTurn(_ target: StoryTurn, _ intent: StoryTurnReview.Intent) {
        guard canReviewTurn, turnReview == nil, completedReview == nil else { return }
        dismissKeyboard()
        StoryHaptics.selection()
        turnReview = StoryTurnReview(session: effectiveSession, target: target, turns: turns, intent: intent)
    }

    private func applyTurnReview(_ review: StoryTurnReview, action: StoryTurnBranchAction) async throws {
        guard canReviewTurn, let service = model.service,
              turnReview?.id == review.id, review.session.id == session.id,
              review.actions.contains(action) else { throw StoryTurnError.staleCount }
        let child = try await service.forkStory(applying: action, to: review.target, in: review.session,
                                                expectedTurns: review.turns)
        guard !Task.isCancelled, isViewActive, isRouteActive, review.session.id == session.id,
              turnReview?.id == review.id else { return }
        completedReview = CompletedTurnReview(child: child, action: action, review: review)
        turnReview = nil
    }

    private func openCompletedReview() {
        guard let change = completedReview else { return }
        completedReview = nil
        guard isViewActive, isRouteActive, change.parentID == session.id else { return }
        StoryHaptics.success()
        onTimelineCreated?(change.child, change.action, change.sequence)
    }

    private var canDeleteInTheater: Bool {
        onRequestDelete != nil
            && !isPreparingDraft
            && !isGeneratingRemote
            && !isMemoryWorkBusy
            && localTurnTask == nil && quickActionVarTask == nil
            && pendingDraft == nil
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

    private var isPresentingCharacterDeck: Bool { handDeck.presentation.sessionID == session.id }

    private var blocksDicePresentation: Bool {
        isPresentingCharacterDeck || stageBlocksDicePresentation
    }

    private var stageBlocksDicePresentation: Bool {
        !isViewActive
            || !isRouteActive
            || scenePhase != .active
            || isDeletingSession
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
            || characterPanel != nil
            || isPresentingCharacterVisuals
            || isPresentingActionTemplates || isPresentingDraftEditor
            || isPresentingExtensionsHub || pluginShortcut != nil
            || pendingDraft != nil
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

    private static var openingProseCache: [String: FormattedProse] = [:]

    private var formattedOpening: FormattedProse {
        if let hit = Self.openingProseCache[session.opening] { return hit }
        let parsed = Self.formatProse(session.opening)
        if Self.openingProseCache.count >= 16 { Self.openingProseCache.removeAll(keepingCapacity: true) }
        Self.openingProseCache[session.opening] = parsed
        return parsed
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
        return StoryActionSuggestions.scope(sessionID: session.id, turns: turns)
    }

    private var visibleActionSuggestions: (scope: ActionSuggestionScope, choices: [String])? {
        guard !isGeneratingRemote,
              let expected = expectedActionSuggestionScope,
              currentSuggestionScope == expected,
              actionPresentation.showsNative(hasUsablePanel: authorOptionScope == expected,
                                             rendersWeb: displayWebPanels, allowsInteractions: shareInlineChat),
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
        // Keep the stage, sheets and observers in separate concrete layouts.
        // On iOS 16 the runtime can exhaust the main stack resolving a single
        // generic type spanning every sheet, the entire transcript and editor.
        let stage = AnyView(theaterStage(style: style))
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    if let service = model.service {
                        StoryPresetSwitchBar(sessionID: session.id, service: service)
                    }
                    if isRouteActive && !isDeletingSession && !effectiveSession.isPureTavern {
                        if !shouldShowOnboardingOverlay, !openingAdviceInText, openingAdvice != nil {
                            openingNotice.padding(.horizontal, 12)
                        }
                        if !shouldShowOnboardingOverlay, let service = model.service {
                            StoryAssistanceRetryNotice(sessionID: session.id, service: service, appearance: appearance)
                                .id(session.id)
                        }
                        StoryPortraitBodyNotice(sessionID: session.id, appearance: appearance, store: model.service?.store)
                            .id(effectiveSession.profile?.cast?.personaID ?? session.id)
                    }
                }
            }
            .tint(style.accent)
            .navigationBarBackButtonHidden(true)
            .toolbar(.hidden, for: .navigationBar)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("story.session.screen")
            .modifier(StoryHandDeckLayer(
                presentation: handDeck.presentation, session: effectiveSession,
                isAvailable: isRouteActive && !shouldShowOnboardingOverlay && !isDeletingSession,
                appearance: appearance, style: style, turns: turns,
                onCallCharacter: callCharacter,
                onOpenProfileEditor: { characterPanel = .profile },
                onOpenVisualManager: { isPresentingCharacterVisuals = true },
                onReturnToStage: {
                    refreshSettingsBadgeSnapshot()
                    presentPendingHostDraft()
                },
                onJumpToTurn: { sequence in
                    guard let target = turns.first(where: { $0.sequence == sequence }) else { return }
                    recapJump = StoryRecapTarget(sessionID: session.id, turnID: target.id)
                }
            ))
        let primary = withPrimarySheets(stage)
        let creative = withCreativeSheets(AnyView(primary))
        let secondary = withSecondarySheets(AnyView(creative))
        let tools = withEnhancementSheets(AnyView(secondary))
        let host = withHostOverlayAndLifecycle(withToolAlerts(AnyView(tools)))
        return withObservers(AnyView(host))
            .environment(\.storyCinemaDisplay, effectiveSession.isPureTavern ? nil : cinemaDisplayHost)
        .environment(\.storyWorldAccess, StoryWorldAccess(sessionID: session.id, service: model.service,
                                                         pure: effectiveSession.isPureTavern))
        .onChange(of: effectiveSession.profile?.cast?.personaID) { _ in refreshPortraitContext() }
        .task(id: effectiveSession.isPureTavern) {
            let pure = effectiveSession.isPureTavern
            StoryCharacterAutoPortraitCoordinator.shared.setPureTavern(pure, sessionID: session.id)
            if !pure { refreshPortraitContext() }
        }
        // Navigation bars are hidden in the theater; let the presentation drive status bar contrast.
        // Leave system-following appearances unpinned so switching schemes still propagates.
        .preferredColorScheme(theaterScheme(style))
    }

    private func theaterScheme(_ style: StoryResolvedStyle) -> ColorScheme? {
        guard isRouteActive else { return nil }
        if !style.isAutoWorldTheme, style.colorSchemeOverride != nil { return style.isDark ? .dark : .light }
        return appearance.appAppearance == .ink ? .dark : nil
    }

    static func acceptsTranscriptBackSwipe(startX: CGFloat, translation: CGSize, submitting: Bool) -> Bool {
        !submitting && startX < 28 && translation.width > 72
            && translation.width > abs(translation.height) * 1.5
    }

    private var edgeBackGesture: some Gesture {
        DragGesture(minimumDistance: 20, coordinateSpace: .local)
            .onEnded { value in
                let submitting = isPreparingDraft || isGeneratingRemote || isCheckingCommit
                    || localTurnTask != nil
                guard isViewActive, isRouteActive, !isPresentingCharacterDeck, !shouldShowOnboardingOverlay,
                      !isDeletingSession,
                      Self.acceptsTranscriptBackSwipe(startX: value.startLocation.x, translation: value.translation,
                                                      submitting: submitting) else { return }
                isActionFocused = false
                StoryHaptics.selection()
                onBackToHub()
            }
    }

    private var shouldShowOnboardingOverlay: Bool {
        !effectiveSession.isStandalone && effectiveSession.profile?.cast == nil
            && effectiveSession.forkSequence == nil && !entry.isTimelineChange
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
        if let first = branchVariables.min(by: { $0.key < $1.key }) {
            let trimmed = first.value.trimmingCharacters(in: .whitespacesAndNewlines)
            let shortVal = trimmed.count > 8 ? String(trimmed.prefix(8)) + "…" : trimmed
            if branchVariables.count == 1 {
                return "\(first.key): \(shortVal)"
            }
            return "\(first.key): \(shortVal) +\(branchVariables.count - 1)"
        }
        return "\(branchVariables.count) 项变量"
    }

    private var presetStatusLabel: String? {
        activePresetName
    }

    private var floatingPresetOrModelLabel: String? {
        if let preset = presetStatusLabel, !preset.isEmpty {
            return preset
        }
        if let modelName = modelConfig?.model, !modelName.isEmpty {
            return modelName
        }
        return nil
    }

    private func theaterStage(style: StoryResolvedStyle) -> some View {
        ZStack {
            theaterScrollColumn(style: style)
                .simultaneousGesture(edgeBackGesture)
                .overlay {
                    if !shouldShowOnboardingOverlay && !isDeletingSession {
                        theaterQuickMenu(style: style)
                    }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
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
                            if isActionFocused { isActionFocused = false }
                            if dicePresentation != nil { dicePresentation = nil }
                            StoryHaptics.selection()
                            settingsPresentationHolder.store.present()
                        }
                    )
                    .padding(.horizontal, 12)
                    .padding(.top, 6)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }
            }
            .overlay(alignment: .bottom) {
                if isImmersiveReading && !shouldShowOnboardingOverlay {
                    AnyView(immersiveFloatingDock(style: style))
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
            if shouldShowOnboardingOverlay {
                StoryOnboardingOverlayView(
                    session: effectiveSession,
                    model: model,
                    style: style,
                    globalPresetID: effectiveGlobalPresetID,
                    onOpeningReady: { updatedSession in
                        Self.allowNewOpeningImages(updatedSession)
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
                        if let opening = Self.normalizedOptionalText(updatedSession.displayOpening) {
                            triggerPrologueCastIndexingIfNeeded(opening)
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
        StoryStyledAtmosphereCanvas(style: style).ignoresSafeArea()
    }

    private var theaterTopInset: CGFloat {
        isFloatingStatusBarVisible ? (dynamicType.isAccessibilitySize ? 108 : 84) : 24
    }

    private var hasImmersiveProgressStrip: Bool {
        externalErrorMessage != nil || submitBannerMessage != nil || recoveredPartialProse != nil
            || queuedFailureCount > 0 || isPreparingDraft || isGeneratingRemote || directorTask != nil
    }

    private var theaterBottomInset: CGFloat {
        isImmersiveReading
            ? (hasImmersiveProgressStrip ? 132 : 80)
            : 16
    }

    private func theaterQuickMenu(style: StoryResolvedStyle) -> some View {
        StoryTheaterFloatingQuickOrb(
            style: style, characterCount: floatingDeckCharacterCount,
            hasVariables: !branchVariables.isEmpty,
            isVariablesExpanded: isBranchVariablesExpanded && isVariablesExpanded,
            isBusy: isBusyWithTurn, isComposing: isActionFocused,
            sessionID: session.id,
            hasScriptButtons: hostLiveState.scriptButtonsBySession[session.id]?.isEmpty == false,
            hasPresetConsoles: activePresetVersion.map {
                $0.hasBrowserProcessors || $0.scheduledTasks.contains(where: { !$0.disabled && $0.usesBrowserHost })
            } ?? false,
            onOpenMenu: { if isActionFocused { dismissKeyboard() } },
            onOpenCharacterDeck: openCharacterDeck,
            onOpenExtensionsAndTasks: { dismissKeyboard(); isPresentingExtensionsHub = true },
            onToggleVariables: { toggleBranchVariablesInspector() },
            onOpenPlugin: { shortcut in
                guard shortcut.sessionID == session.id, !isBusyWithTurn, !blocksDicePresentation,
                      !settingsPresentationHolder.store.ownsSheet else { return }
                dismissKeyboard()
                pluginShortcut = shortcut
            })
        .id(session.id)
        .padding(.top, theaterTopInset)
        .padding(.bottom, theaterBottomInset)
    }

    private var scrollContentTopInset: CGFloat {
        dynamicType.isAccessibilitySize ? 108 : 84
    }

    private func theaterScrollColumn(style: StoryResolvedStyle) -> some View {
        let bottomSpacerHeight = theaterBottomInset
        let tailScroll = scrollAnchorHolder.tail
        return ScrollViewReader { proxy in
            ScrollView {
                StoryTheaterRenderPreferences { prefs in
                    theaterTimeline(prefs, style: style, bottomInset: bottomSpacerHeight)
                }
                .environment(\.storyTheaterWillMutateInlineLayout, { @MainActor in
                    tailScroll.preserveViewportForInlineMutation()
                })
                .padding(.horizontal, style.proseHorizontalInset)
                .padding(.top, scrollContentTopInset)
                .padding(.bottom, 16)
                .background(StoryTheaterScrollMarker(owner: scrollAnchorHolder.tail))
            }
            .accessibilityIdentifier(turns.isEmpty ? "story.theater.transcript" : "story.turns.list")
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture {
                // Ignore taps that just interacted with an inline WKWebView card so clicking
                // interactive HTML options/tabs never accidentally hides/shows theater chrome.
                if StoryLiveWKWebViewPool.shared.didInteractRecently(within: 0.25) {
                    return
                }
                if isActionFocused {
                    dismissKeyboard()
                    return
                }
                let toggleChrome = {
                    if !isBusyWithTurn {
                        scrollAnchorHolder.tail.readEarlier()
                    }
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
            .scrollDismissesKeyboard(.interactively)
            .onReceive(scrollAnchorHolder.tail.beganReading) { _ in
                if locatedTurnID != nil { locatedTurnID = nil }
                scrollAnchorHolder.cancelSettle()
                if !hasRestoredInitialAnchor { hasRestoredInitialAnchor = true }
            }
            .onReceive(scrollAnchorHolder.tail.reachedEnd) { _ in
                if hasRestoredInitialAnchor && locatedTurnID == nil { persistLastAnchor("bottom") }
            }
            .onChange(of: composerScrollRequest) { _ in
                scrollToBottom(proxy: proxy)
                persistLastAnchor("bottom")
            }
            .onChange(of: recapJump) { target in
                guard let target else { return }
                recapJump = nil
                jumpToRecap(target, proxy: proxy)
            }
            .onChange(of: turns.last?.id) { replyID in
                let shouldStartAtProse = replyID != nil && pendingProseStartTurnID == replyID
                let forcedSwipeProseStart = replyID != nil && forceProseStartTurnID == replyID
                pendingProseStartTurnID = nil
                forceProseStartTurnID = nil
                // Align once when a new reply takes its place. Never reclaim the viewport
                // from a reader who has already scrolled away during generation.
                guard let replyID, hasRestoredInitialAnchor, locatedTurnID == nil else { return }
                if forcedSwipeProseStart,
                   StoryNewProseScrollPolicy.resolved(from: newProseLandingRaw) == .proseStart,
                   let turn = turns.last, turn.id == replyID {
                    scrollToReplyStart(turn, proxy: proxy)
                    return
                }
                guard scrollAnchorHolder.tail.canAlignCommittedReply else { return }
                if shouldStartAtProse,
                   StoryNewProseScrollPolicy.resolved(from: newProseLandingRaw) == .proseStart,
                   let turn = turns.last, turn.id == replyID {
                    scrollToReplyStart(turn, proxy: proxy)
                } else {
                    locateTimelineEnd(proxy: proxy)
                }
            }
            .onChange(of: turns.count) { _ in
                // A restoration, edit or completed turn can already be loading the very
                // same session configuration. Its result does not depend on turn count.
                if tavernLoadTask == nil { triggerLoadTavernState() }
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
                let limit = StoryTurnFoldPolicy.normalizedLimit(
                    UserDefaults.standard.object(forKey: StoryTurnFoldPolicy.storageKey) as? Int ?? StoryTurnFoldPolicy.defaultLimit
                )
                // Allow restoring ANY unfolded act (including the latest 2 acts when .proseStart saved them).
                let target = position.flatMap { idx -> UUID? in
                    guard turns.indices.contains(idx),
                          !StoryTurnFoldPolicy.shouldFold(
                            turnPosition: idx,
                            totalCount: turns.count,
                            keepRecentCount: limit,
                            isManuallyExpanded: false
                          ) else { return nil }
                    return turns[idx].id
                }
                scrollAnchorHolder.cancelSettle()
                let tail = scrollAnchorHolder.tail
                let topInset = scrollContentTopInset
                scrollAnchorHolder.settleTask = Task { @MainActor in
                    defer { if !Task.isCancelled { scrollAnchorHolder.settleTask = nil } }
                    // Wait briefly for UIScrollView attachment so cold-open scroll isn't dropped
                    // during NavigationStack push animation on iOS 16.6.
                    for _ in 0..<12 {
                        if tail.isAttached { break }
                        try? await Task.sleep(nanoseconds: 25_000_000)
                        guard !Task.isCancelled, isRouteActive else { return }
                    }
                    await Task.yield()
                    guard !Task.isCancelled, isRouteActive else { return }
                    if let target, let turn = turns.first(where: { $0.id == target }) {
                        tail.readEarlier()
                        scrollAnchorHolder.store.setWithoutPersisting(target.uuidString)
                        if !tail.alignToTurnHeader(sequence: turn.sequence, topInset: topInset) {
                            proxy.scrollTo(turn.theaterRowID, anchor: .top)
                        }
                        for delay in [60_000_000 as UInt64, 150_000_000 as UInt64] {
                            try? await Task.sleep(nanoseconds: delay)
                            guard !Task.isCancelled, isRouteActive, !tail.follow.dragging else { return }
                            _ = tail.alignToTurnHeader(sequence: turn.sequence, topInset: topInset)
                        }
                    } else {
                        scrollAnchorHolder.store.setWithoutPersisting("bottom")
                        await settleTimelineEnd(proxy: proxy)
                        guard !Task.isCancelled, isRouteActive else { return }
                        persistLastAnchor("bottom")
                    }
                    hasRestoredInitialAnchor = true
                }
            }
            .overlay(alignment: .bottomTrailing) {
                let showsFloatingJump = hasRestoredInitialAnchor
                    && !showsComposerTools
                    && (isImmersiveReading ? isImmersiveChromeVisible : isNormalChromeVisible)
                StoryJumpToBottomButton(
                    scroll: scrollAnchorHolder.tail,
                    shouldShow: showsFloatingJump,
                    style: style,
                    reduceMotion: reduceMotion
                ) {
                    scrollToBottom(proxy: proxy)
                    persistLastAnchor("bottom")
                }
                .padding(.trailing, 14)
                .padding(.bottom, isImmersiveReading ? (hasImmersiveProgressStrip ? 124 : 68) : 10)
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
        .sheet(isPresented: $isPresentingModelConfig, onDismiss: refreshOpeningAdvice) {
            StoryModelConfigSheet(appearance: appearance, startingAt: openingConfiguration) { updated in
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
            .onReceive(turnRenderCacheHolder.inlineChat.options.$presented) { authorOptionScope = $0 }
            .onChange(of: actionPresentation) { _ in refreshActionSuggestions() }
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
              !settingsPresentationHolder.store.ownsSheet else { return }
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
              !settingsPresentationHolder.store.ownsSheet else {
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
        content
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
                review: memoryReview,
                highlightedTurnID: highlightedMemoryTurnID,
                hasModelConfig: modelConfig != nil,
                isLoadingPending: isLoadingPendingMemory,
                preparingTurnID: preparingMemoryTurnID,
                isRepairing: isRepairingMemory,
                repairingSequence: repairingMemorySequence,
                isBatchRepairing: isBatchRepairingMemory,
                batchRepairProgressText: batchMemoryProgressText,
                latestStageSummary: latestStageSummaryText,
                stageSummaryError: stageSummaryError,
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
                    setSubmitBanner(msg)
                },
                onCancelRepair: {
                    cancelMemoryRepair(showBanner: true)
                },
                onBatchRepairAll: { choice in
                    startBatchMemoryRepair(choice)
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
                    if turns.isEmpty, let normalized {
                        triggerPrologueCastIndexingIfNeeded(normalized)
                    }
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
                service: model.service,
                sessionID: session.id,
                onReturnToStage: presentPendingHostDraft,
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
                onOpenPeople: { presentSheetAfterSettingsDismiss { characterPanel = .directory } },
                onOpenDeck: { presentSheetAfterSettingsDismiss { openCharacterDeck() } },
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
        .sheet(isPresented: $isPresentingRequestLog, onDismiss: finishFailureSheet) {
            StoryRequestLogSheet(
                appearance: appearance,
                sessionID: session.id,
                onRetryFailure: { failure in
                    afterFailureSheet = { retryFailureFromQueue(failure) }
                    isPresentingRequestLog = false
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
                    try await saveEditedTurn(turn, action: newAction, narration: newNarration)
                }
            )
            .preferredColorScheme(appearance.controlColorScheme)
        }
        .sheet(item: $turnReview, onDismiss: openCompletedReview) { review in
            StoryTurnReviewSheet(review: review, appearance: appearance) { action in
                try await applyTurnReview(review, action: action)
            }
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
        .environment(\.storyInlineGlobals, shareInlineChat ? turnRenderCacheHolder.inlineGlobals : [:])
        .environment(\.storyWebChat, turnRenderCacheHolder.inlineChat.snapshot(
            session: effectiveSession, turns: turns, allowsSharing: shareInlineChat))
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
                }
            )
            .preferredColorScheme(appearance.controlColorScheme)
        }
    }

    private var resolvedWorldGenre: StoryWorldGenre {
        if cachedWorldGenreSessionID == effectiveSession.id, let cachedWorldGenre {
            return cachedWorldGenre
        }
        return StoryWorldGenre.resolve(
            profileGenre: effectiveSession.profile?.worldGenre,
            bookTitle: effectiveSession.bookTitle,
            excerpt: effectiveSession.opening,
            premise: effectiveSession.premise
        )
    }

    private func refreshCachedWorldGenre() {
        cachedWorldGenre = StoryWorldGenre.resolve(
            profileGenre: effectiveSession.profile?.worldGenre,
            bookTitle: effectiveSession.bookTitle,
            excerpt: effectiveSession.opening,
            premise: effectiveSession.premise
        )
        cachedWorldGenreSessionID = effectiveSession.id
    }

    private func openCharacterDeck() {
        if isActionFocused { isActionFocused = false }
        StoryKeyboard.dismiss()
        if dicePresentation != nil { dicePresentation = nil }
        handDeck.presentation.present(session.id)
    }

    @ViewBuilder private func characterProfilePanel(_ page: CharacterPanel) -> some View {
        // Character-profile fields are owned by the original player only.
        // A separate persona may share their name but has its own dossier.
        let persona = effectiveSession.profile?.cast?.activePersona
        if page == .directory || persona?.usesCharacterProfile == false {
            StoryPeopleSheet(session: effectiveSession, turns: turns, appearance: appearance,
                             genre: resolvedWorldGenre, initialID: page == .directory ? nil : persona?.id) { sequence in
                guard let target = turns.first(where: { $0.sequence == sequence && !$0.isSystem }) else { return }
                let id = session.id
                settingsPresentationHolder.store.pendingProfileDismissAction = {
                    guard isViewActive, isRouteActive, session.id == id else { return }
                    recapJump = StoryRecapTarget(sessionID: id, turnID: target.id)
                }
                characterPanel = nil
            }
        } else {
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
                guard session.id == updated.id, isViewActive, isRouteActive else { return }
                let changedNames = updated.playerName != effectiveSession.playerName
                    || updated.characterName != effectiveSession.characterName
                syncedSession = updated
                if changedNames {
                    refreshActionSuggestions()
                    rebuildDisplayRegex()
                }
                submitBannerMessage = "已更新「\(updated.roleName)」角色卡册，后续回合将立即生效。"
            }
        }
    }

    private func withEnhancementSheets<Content: View>(_ content: Content) -> some View {
        content
        .sheet(item: $characterPanel, onDismiss: {
            refreshSettingsBadgeSnapshot()
            if let action = settingsPresentationHolder.store.pendingProfileDismissAction {
                settingsPresentationHolder.store.pendingProfileDismissAction = nil
                action()
            }
        }) { page in
            characterProfilePanel(page)
                .id(effectiveSession.profile?.cast?.personaID ?? session.id)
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
        .sheet(item: $pluginShortcut, onDismiss: presentPendingHostDraft) { shortcut in
            StoryTheaterPluginMenu(shortcut: shortcut, sessionID: session.id, service: model.service,
                                   appearance: appearance)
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
    private func withToolAlerts<Content: View>(_ content: Content) -> some View {
        content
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
            refreshCachedWorldGenre()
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
            activeSessionID = session.id
            scrollAnchorHolder.tail.setActive(isRouteActive)
            let library = model.service?.store
            StoryGeneratedImageGalleryStore.shared.library = library
            if let library { StoryCharacterAutoPortraitCoordinator.shared.attach(library, sessionID: session.id) }
            actionDraftHolder.store.open(session.id)
            isOnboardingDismissed = StorySessionPreferences.didSkipOpening(session.id)
            StoryPersistentWebHostPool.shared.ensureBridgeRegistered()
            installedQuickActions = StoryQuickActionSettings.loadAll()
            refreshCachedQuickReplies()
            refreshCachedWorldGenre()
            restoreRecipeForCurrentSession()
            syncCustomOpeningFromSession(collapseCanonIfCustomPresent: true)
            refreshModelConfig()
            refreshActivePresetName()
            refreshStateAnchorAndShifts()
            triggerLoadTurns()
            if !entry.isTimelineChange || handledFirstEntry { refreshHostPermissions() }
            StoryGeneratedImageGalleryStore.shared.enterSession(session.id)
            refreshSettingsBadgeSnapshot()
        }
        .onDisappear {
            persistCurrentReadingAnchorIfReady()
            isViewActive = false
            pluginShortcut = nil
            let departing = activeSessionID ?? session.id
            cancelAllAsyncWork(for: departing)
            actionDraftHolder.store.close(departing)
            StoryPersistentWebHostPool.shared.release(sessionID: departing)
            turnRenderCacheHolder.inlineChat.clear()
            StoryLiveWKWebViewPool.shared.clear()
        }
    }

    private func withObservers<Content: View>(_ content: Content) -> some View {
        content
        .onReceive(StoryCharacterAutoPortraitCoordinator.shared.$lastUpdatedToken.dropFirst()) { _ in refreshSettingsBadgeSnapshot() }
        .onChange(of: stageBlocksDicePresentation) { blocked in
            if blocked { dicePresentation = nil } else { presentPendingHostDraft() }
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
        .onChange(of: session.id) { newSessionID in
            let departingID = activeSessionID ?? newSessionID
            activeSessionID = newSessionID
            resetForSessionChange(departingSessionID: departingID)
            refreshCachedQuickReplies()
            refreshCachedWorldGenre()
            refreshModelConfig()
            refreshStateAnchorAndShifts()
            triggerLoadTurns()
            StoryGeneratedImageGalleryStore.shared.enterSession(newSessionID)
            StoryGeneratedImageGalleryStore.shared.evictInactiveSessions(keeping: newSessionID)
            refreshSettingsBadgeSnapshot()
        }
        .onChange(of: session.customOpening) { newOpening in
            if syncedSession?.id != session.id {
                activeCustomOpening = Self.normalizedOptionalText(newOpening)
                hasSyncedCustomOpening = true
                if turns.isEmpty { refreshActionSuggestions() }
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active {
                persistCurrentReadingAnchorIfReady()
                groupRound?.pause()
            }
        }
        .onChange(of: isRouteActive) { active in
            if !active {
                persistCurrentReadingAnchorIfReady()
            }
            scrollAnchorHolder.tail.setActive(active)
            if !active {
                pluginShortcut = nil
                isActionFocused = false
                let departing = activeSessionID ?? session.id
                cancelAllAsyncWork(for: departing)
                actionDraftHolder.store.close(departing)
                StoryPersistentWebHostPool.shared.release(sessionID: departing)
                StoryLiveWKWebViewPool.shared.clear()
            } else if isViewActive {
                activeSessionID = session.id
                actionDraftHolder.store.open(session.id)
                installedQuickActions = StoryQuickActionSettings.loadAll()
                refreshCachedQuickReplies()
                refreshCachedWorldGenre()
                refreshModelConfig()
                if (!hasLoadedTurns || actionDraftHolder.store.needsCommitCheck || actionDraftHolder.store.hasInterruption)
                    && !isLoadingTurns {
                    triggerLoadTurns()
                } else if hasLoadedTurns {
                    StoryLiveWKWebViewPool.shared.notifyNeedsRemount()
                    if displayReadiness != .ready && tavernLoadTask == nil {
                        triggerLoadTavernState()
                    }
                    refreshActionSuggestions()
                    triggerLoadPendingMemory()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: StoryQuickActionSettings.didChangeNotification)) { _ in
            installedQuickActions = StoryQuickActionSettings.loadAll()
            refreshCachedQuickReplies()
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
            // Persona names can change choice text even with no display regex.
            refreshActionSuggestions()
            handleLiveSettingsDidChange(clearPendingDraft: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: StoryTavernRegexHost.cardDidChange)) { event in
            guard let updated = event.object as? StorySession, updated.id == session.id else { return }
            syncedSession = updated
            guard isViewActive, isRouteActive else { return }
            handleLiveSettingsDidChange(clearPendingDraft: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: .storyTavernSettingsDidChange)) { _ in
            guard isViewActive, isRouteActive else { return }
            handleLiveSettingsDidChange(clearPendingDraft: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: StoryGlobalVariablesStore.didChangeNotification)
            .receive(on: DispatchQueue.main)) { _ in
            turnRenderCacheHolder.refreshGlobals()
            guard isViewActive, isRouteActive else { return }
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
            // The badge needs the indexed name only, never the complete preset and its scripts.
            let summaries = try? await store.storyPresets()
            guard !Task.isCancelled, isViewActive, isRouteActive, target == session.id,
                  presetID == effectiveActivePresetID else { return }
            activePresetName = summaries?.first(where: { $0.id == presetID })?.name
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
        // Message content, author, depths and the expanded regex fingerprint
        // already key the render cache. A sheet dismissal alone changes none of them.
        let actions = StoryQuickActionSettings.loadAll()
        if installedQuickActions != actions { installedQuickActions = actions }
        refreshCachedQuickReplies()
        refreshCachedWorldGenre()
        triggerLoadTavernState()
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
                Text(presetStatusLabel.map { "预设 · \($0)" } ?? "切换预设")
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

    // Keep a long greeting from scrolling past the notice. At large sizes
    // it moves into the transcript so the controls can scroll together.
    private var openingAdviceInText: Bool { dynamicType.isAccessibilitySize || verticalSizeClass == .compact }

    @ViewBuilder
    private var openingNotice: some View {
        if turns.isEmpty, !isIllustratingOpening, !isBusyWithTurn, !effectiveSession.isPureTavern,
           let advice = openingAdvice, advice.sessionID == session.id, advice.opening == displayedCustomOpening,
           advice.mode == StoryInlineImageGuidance.mode(),
           !advice.automatic || (StoryInlineImageGuidance.autoIllustrate() && StoryImageRuntimeSettings.autoGenerateEnabled()) {
            StoryOpeningDirectorNotice(issue: advice.issue, appearance: appearance, configure: { role in
                openingConfiguration = role
                isPresentingModelConfig = true
            }, retry: {
                guard advice.mode == StoryInlineImageGuidance.mode() else { openingAdvice = nil; return }
                runOpeningIllustration(advice.opening, automatic: false, checkingSetup: true)
            }, dismiss: { openingAdvice = nil })
        }
    }

    private func openingRenderInput(_ text: String) -> StoryTurnRenderCache.Input {
        .opening(sessionID: session.id, text: text, turns: turns, pipeline: displayRegexPipeline,
                 fingerprint: displayRegexFingerprint)
    }

    private func openingReadingSection(_ prefs: StoryTurnRenderPreferences) -> some View {
        let style = resolvedStyle
        return VStack(alignment: .leading, spacing: 14) {
            if let customOpening = displayedCustomOpening {
                if openingAdviceInText { openingNotice }
                let input = openingRenderInput(customOpening)
                StoryImmersiveOpeningCard(
                    openingText: customOpening,
                    rendered: turnRenderCacheHolder.cache.render(input),
                    roleName: effectiveSession.roleName,
                    profile: effectiveSession.profile,
                    style: style,
                    showThinkingChain: prefs.showThinking,
                    displayRegexPipeline: input.pipeline,
                    openingDepth: input.depth,
                    openingMessageDepth: input.messageDepth,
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
                        scrollAnchorHolder.tail.preserveViewportForInlineMutation()
                        isOpeningExpanded.toggle()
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
                        ForEach(prose.paragraphs.indices, id: \.self) { index in
                            let paragraph = prose.paragraphs[index]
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

    private var activeReplacementID: UUID? {
        if isGeneratingRemote { return streamingReplacementID }
        return isPreparingDraft ? preparingReplacementID : nil
    }

    private func theaterTimeline(_ prefs: StoryTurnRenderPreferences, style: StoryResolvedStyle,
                                 bottomInset: CGFloat) -> some View {
        let depths = displayRegexPipeline.hasDisplayDepthFilter ? StoryRegexPipeline.visibleMessageDepths(in: turns) : nil
        let pending = pendingMemoryTurnIDs
        let latestSeq = turns.last?.sequence
        return StoryTheaterTurnsSectionView(
            turns: turns, appearance: appearance, expanded: $expandedTurnIDs,
            prologueExpanded: $manuallyExpandedPrologue,
            header: { prologueFolded in
                timelineOpening(prefs, style: style, prologueFolded: prologueFolded)
            },
            footer: { timelineEnd(prefs, style: style, bottomInset: bottomInset) },
            onRowAppear: { _ in
                guard hasRestoredInitialAnchor,
                      scrollAnchorHolder.settleTask == nil,
                      locatedTurnID == nil,
                      !scrollAnchorHolder.tail.follow.pinned else { return }
                if let visibleSeq = scrollAnchorHolder.tail.visibleTurnSequence(topInset: scrollContentTopInset),
                   let visibleTurn = turns.first(where: { $0.sequence == visibleSeq }) {
                    persistLastAnchor(visibleTurn.id.uuidString)
                }
            }, onWillMutateLayout: {
                scrollAnchorHolder.tail.preserveViewportForInlineMutation()
            }, allowReview: canReviewTurn, review: reviewTurn, foldedAction: { turn in
                let depth = max(0, (latestSeq ?? turn.sequence) - turn.sequence)
                let visibleDepth = depths?[turn.sequence].action
                return turnRenderCacheHolder.cache.cachedFoldedAction(
                    turn: turn,
                    depth: depth,
                    visibleMessageDepth: visibleDepth,
                    usesDepth: displayRegexPipeline.hasDisplayDepthFilter,
                    regexFingerprint: displayRegexFingerprint
                ) {
                    displayRegexPipeline.foldedPlayerText(turn,
                        depth: depth,
                        visibleMessageDepth: visibleDepth)
                }
            }, row: { turn in
                turnRow(turn, prefs: prefs, messageDepth: depths?[turn.sequence], isMemoryPending: pending.contains(turn.id))
            }
        )
        .id(session.id)
    }

    private func timelineOpening(_ prefs: StoryTurnRenderPreferences, style: StoryResolvedStyle,
                                 prologueFolded: Bool) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            bookMasthead
            stateAnchorAndTransitionStrip(style: style)
            if xiaoBaiXVariablePanelEnabled && !branchVariables.isEmpty && isBranchVariablesExpanded {
                branchVariablesCard(style: style)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
            if prologueFolded {
                Button {
                    scrollAnchorHolder.tail.preserveViewportForInlineMutation()
                    manuallyExpandedPrologue = true
                } label: {
                    HStack(spacing: 8) {
                        Label("序幕已自动折叠", systemImage: "book.closed")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(style.accent)
                        if let title = formattedOpening.chapterHeading ?? effectiveSession.profile?.cast?.openingChapter?.title {
                            Text(title)
                                .font(.subheadline)
                                .foregroundStyle(style.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(style.secondary)
                    }
                    .padding(12)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .background(appearance.surface, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .accessibilityHint("展开序幕与本书开篇")
                .accessibilityIdentifier("story.prologue.expand")
            } else {
                openingReadingSection(prefs)
            }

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
        }
    }

    private func timelineEnd(_ prefs: StoryTurnRenderPreferences, style: StoryResolvedStyle,
                             bottomInset: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            if isGeneratingRemote && streamingReplacementID == nil {
                StoryStreamingDraftCard(
                    store: streamingHolder.store,
                    roleName: effectiveSession.playerName,
                    style: resolvedStyle,
                    showThinkingChain: prefs.showThinking
                )
                .transition(.opacity)
            }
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
                .frame(height: bottomInset)
        }
    }

    private func turnRow(_ turn: StoryTurn, prefs: StoryTurnRenderPreferences,
                         messageDepth: StoryRegexPipeline.MessageDepth?, isMemoryPending: Bool) -> some View {
        let depth = max(0, (turns.last?.sequence ?? turn.sequence) - turn.sequence)
        let authorRegex = displayRegexPipeline.forHistory(turn)
        let replacing = activeReplacementID == turn.id
        let cached = replacing ? nil : turnRenderCacheHolder.cache.render(.init(
            turnID: turn.id,
            narration: turn.narration,
            depth: depth,
            messageDepth: messageDepth?.narration,
            playerText: turn.isSystem ? nil : turn.userText,
            playerDepth: messageDepth?.action,
            pipeline: authorRegex,
            regexFingerprint: displayRegexFingerprint
        ))
        let playerText = replacing && isGeneratingRemote ? (rewrittenAction ?? turn.userText) : turn.userText
        let displayedPlayerText = replacing ? playerText.map {
            authorRegex.displayAction($0, depth: depth, visibleMessageDepth: messageDepth?.action)
        } : cached?.displayedPlayerText
        let style = resolvedStyle
        return VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Text("第 \(turn.sequence) 幕")
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(style.accent)
                StoryCommitRule(active: justCommittedID == turn.id || locatedTurnID == turn.id, style: style)
            }
            .padding(.vertical, 4)
            .background(StoryTurnHeaderAnchorMarker(sequence: turn.sequence, owner: scrollAnchorHolder.tail))
            .accessibilityAddTraits(.isHeader)

            if let userText = playerText {
                let actor = turn.playerName ?? effectiveSession.playerName
                let byline = turn.isSystem ? "本地注释" : (turn.messageKind == .ooc ? "\(actor) · 场外" : actor)
                let displayed = displayedPlayerText ?? userText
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

            if replacing {
                StoryStreamingDraftCard(
                    store: streamingHolder.store, roleName: effectiveSession.playerName,
                    style: style, showThinkingChain: prefs.showThinking,
                    isReplacement: true, preparing: !isGeneratingRemote
                )
                .accessibilityLabel("正在重新生成第 \(turn.sequence) 幕")
            } else if let cached {
                savedTurnBody(turn, cached: cached, prefs: prefs, messageDepth: messageDepth,
                              isMemoryPending: isMemoryPending, style: style)
                StoryTurnHistoryButtons(sequence: turn.sequence, tint: style.accent) { reviewTurn(turn, $0) }
                    .foregroundStyle(style.secondary)
                    .disabled(!canReviewTurn)
            }
        }
    }

    @ViewBuilder
    private func savedTurnBody(_ turn: StoryTurn, cached: StoryCachedTurnRender, prefs: StoryTurnRenderPreferences,
                               messageDepth: StoryRegexPipeline.MessageDepth?, isMemoryPending: Bool,
                               style: StoryResolvedStyle) -> some View {
        let remoteModel = turn.modelName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let isRemoteModel = remoteModel?.isEmpty == false
        let depth = max(0, (turns.last?.sequence ?? turn.sequence) - turn.sequence)
        let authorRegex = displayRegexPipeline.forHistory(turn)
        let thinkingSplit = cached.thinkingSplit
        let proseNarration = cached.proseNarration
        let latestFloor = max(turns.count, turns.last?.sequence ?? turns.count)
        if turn.isSystem || turn.assistantText == nil {
            if let text = turn.assistantText {
                StoryDetailsDisclosureCard(
                    summary: "本地注释 · 未发送给模型",
                    bodyText: text,
                    style: style,
                    accessibilityID: "story.turn.note.\(turn.sequence)"
                )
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
                            // On a bare stack this ID would replace the IDs of
                            // the speech, regenerate and candidate actions.
                            .accessibilityIdentifier("story.turn.narration.\(turn.sequence)")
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
                    preparedPanels: cached.panels,
                    onBridgeCommand: { request in
                        await handleSTscriptBridgeRequest(request)
                    }
                )
                .environment(\.storyIllustrationSource, StoryIllustrationSource(turn: turn))
                turnFooterActionRow(turn: turn, isLatest: turn.id == turns.last?.id, style: style)
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func toggleBranchVariablesInspector() {
        scrollAnchorHolder.tail.readEarlier()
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
                .disabled(isBusyWithTurn || illustratingTurnID != nil)
                .accessibilityIdentifier("story.turn.illustrate.\(turn.sequence)")

                if isLatest {
                    Button {
                        triggerSwipeRegenerate(turn)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.system(size: 10, weight: .semibold))
                                .accessibilityHidden(true)
                            Text("重新生成")
                                .font(.caption2.weight(.medium))
                        }
                        .foregroundStyle(style.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .frame(minHeight: 28)
                        .background(style.subtleSurface.opacity(0.65), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusyWithTurn)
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
            .disabled(isBusyWithTurn)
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
                    .disabled(swipeActiveIndex <= 0 || isBusyWithTurn)
                    .accessibilityLabel("上一候选版本")
                    .accessibilityIdentifier("story.turn.previousCandidate")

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
                    .disabled(swipeActiveIndex >= swipeCandidates.count - 1 || isBusyWithTurn)
                    .accessibilityLabel("下一候选版本")
                    .accessibilityIdentifier("story.turn.nextCandidate")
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

    private var cinemaDisplayHost: StoryCinemaDisplayHost {
        StoryCinemaDisplayHost(sessionID: session.id, waiting: displayReadiness != .ready,
                               readiness: $displayReadiness, fingerprint: $displayRegexFingerprint,
                               pipeline: $displayRegexPipeline, turns: $turns)
    }

    private func directorDisplay() async throws -> StoryCinemaDisplay {
        if displayReadiness == .unavailable { triggerLoadTavernState() }
        return try await cinemaDisplayHost.forDirector {
            tavernLoadTask ?? displayVariablesTask ?? displayCompileTask
        }
    }

    private func triggerManualIllustrate(_ turn: StoryTurn) {
        guard !isBusyWithTurn else { return }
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
            illustratingTurnID = turn.id
            let directorMode = StoryInlineImageGuidance.mode()
            do {
                let display = try await directorDisplay()
                guard directorRunID == runID, isViewActive, isRouteActive, session.id == job.sessionID,
                      StoryInlineImageGuidance.mode() == directorMode else { return }
                let updated: StoryTurn
                if let draft = job.draft {
                    // The domain rechecks the saved turn and its recall lock before making a request.
                    guard let result = try await StoryIllustrationDirector.run(draft: draft, turn: turn, service: service, display: display) else {
                        guard !Task.isCancelled, directorRunID == runID else { return }
                        let reason = StoryIllustrationDirector.skipReason(for: draft) ?? "本幕已锁定或已无可配图段落"
                        StoryDirectorActivity.shared.recordSkip(reason, sessionID: job.sessionID)
                        return
                    }
                    updated = result
                } else {
                    updated = try await StoryIllustrationDirector.runManual(session: effectiveSession, turn: turn, service: service, display: display)
                }
                guard !Task.isCancelled, directorRunID == runID, isViewActive, isRouteActive,
                      session.id == job.sessionID, turns.contains(where: { $0.id == turn.id }) else { return }
                guard turns.contains(turn) else { triggerLoadTurns(); return }
                StoryGeneratedImageGalleryStore.shared.allowAutomaticImages(
                    for: StoryIllustrationSource(turn: updated), sessionID: job.sessionID,
                    creator: directorMode == .directorAPI && StoryInlineImageGuidance.mode() == directorMode ? .directorAPI : nil)
                scrollAnchorHolder.tail.readEarlier()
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
                let reason = (error as? StoryDirectorRouting.Issue)?.message
                    ?? (error as? StoryIllustrationDirector.Failure)?.errorDescription
                    ?? StoryAuxiliaryModelFailure.safeMessage(for: error, director: true)
                StoryDirectorActivity.shared.recordSkip(reason, sessionID: job.sessionID)
                guard !isBusyWithTurn, submitBannerRetryAction == nil else { return }
                setSubmitBanner("第 \(turn.sequence) 幕配图未完成：\(reason)", retryTitle: "重试配图") { triggerManualIllustrate(turn) }
            }
        }
    }

    static func allowNewOpeningImages(_ story: StorySession, creator: StoryFilmOrigin.Kind? = nil) {
        let displayed = story.profile?.cast == nil ? story.customOpening : story.displayOpening
        guard let opening = normalizedOptionalText(displayed) else { return }
        let source = StoryIllustrationSource(opening: opening, chapterTitle: story.profile?.cast?.openingChapter?.title)
        StoryGeneratedImageGalleryStore.shared.allowAutomaticImages(for: source, sessionID: story.id, creator: creator)
    }

    private func triggerAutoIllustrateOpeningIfNeeded(_ openingText: String) {
        guard hasLoadedTurns, !effectiveSession.isPureTavern,
              StoryInlineImageGuidance.mode().usesPostProcessing, StoryInlineImageGuidance.autoIllustrate(),
              StoryImageRuntimeSettings.autoGenerateEnabled() else { return }
        runOpeningIllustration(openingText, automatic: true, checkingSetup: true)
    }

    private func triggerPrologueCastIndexingIfNeeded(_ openingText: String) {
        let trimmed = openingText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !effectiveSession.isPureTavern, turns.isEmpty,
              let service = model.service else { return }
        let targetSessionID = session.id
        let signature = targetSessionID.uuidString + StoryIllustrationSource(opening: openingText).contentDigest
        guard autoIndexedPrologueSignatures.insert(signature).inserted else { return }
        let fallbackConfig = modelConfig
        let settings = StoryWorldSettings.load()
        let barrierToken = settings.enabled ? StoryCastIndexingBarrier.shared.begin(sessionID: targetSessionID, turn: 0) : nil
        Task {
            defer {
                if let barrierToken {
                    StoryCastIndexingBarrier.shared.end(sessionID: targetSessionID, turn: 0, token: barrierToken)
                }
            }
            await service.indexPrologueCastIfNeeded(sessionID: targetSessionID, openingText: openingText, fallback: fallbackConfig)
        }
    }

    private func refreshOpeningAdvice() {
        openingConfiguration = nil
        guard let previous = openingAdvice, previous.sessionID == session.id,
              previous.opening == displayedCustomOpening, turns.isEmpty else { return }
        Task { @MainActor in
            let decision = await StoryOpeningIllustration.inspect(previous.opening, mode: previous.mode, automatic: previous.automatic)
            guard openingAdvice == previous, session.id == previous.sessionID, turns.isEmpty, isViewActive, isRouteActive,
                  previous.opening == displayedCustomOpening, !isIllustratingOpening else { return }
            switch decision {
            case .skip: openingAdvice = nil
            case .attention(let issue): showOpeningAdvice(previous.opening, mode: previous.mode, issue: issue, automatic: previous.automatic)
            case .ready:
                openingAdvice = .init(sessionID: session.id, opening: previous.opening, mode: previous.mode, issue: nil, automatic: previous.automatic)
                StoryDirectorActivity.shared.clearSkip(sessionID: session.id)
            }
        }
    }

    private func showOpeningAdvice(_ text: String, mode: StoryInlineImageGuidance.Mode,
                                   issue: StoryDirectorRouting.Issue, automatic: Bool) {
        openingAdvice = .init(sessionID: session.id, opening: text, mode: mode, issue: issue, automatic: automatic)
        StoryDirectorActivity.shared.recordSkip(issue.message, sessionID: session.id)
    }

    private func triggerManualIllustrateOpening(_ openingText: String) {
        runOpeningIllustration(openingText, automatic: false)
    }

    private func runOpeningIllustration(_ openingText: String, automatic: Bool, checkingSetup: Bool = false) {
        guard !isBusyWithTurn, directorTask == nil, !isIllustratingOpening, turns.isEmpty,
              isViewActive, isRouteActive, displayedCustomOpening == openingText,
              let service = model.service else { return }
        let mode = StoryInlineImageGuidance.mode()
        if automatic {
            let signature = session.id.uuidString + StoryIllustrationSource(opening: openingText).contentDigest
            guard autoIllustratedOpeningSignatures.insert(signature).inserted else { return }
        }
        let currentSession = effectiveSession
        let targetSessionID = session.id
        let runID = UUID()
        directorRunID = runID
        isIllustratingOpening = true
        if !automatic { clearSubmitBanner() }
        directorTask = Task { @MainActor in
            let lifecycleToken = StoryActiveRequestLifecycle.shared.begin(reason: automatic ? "story.director.opening.auto" : "story.director.opening")
            defer {
                StoryActiveRequestLifecycle.shared.end(lifecycleToken)
                if directorRunID == runID {
                    isIllustratingOpening = false
                    directorTask = nil
                    startNextDirectorJob()
                }
            }
            do {
                if checkingSetup {
                    let decision = await StoryOpeningIllustration.inspect(openingText, mode: mode, automatic: automatic)
                    guard !Task.isCancelled, directorRunID == runID, isViewActive, isRouteActive,
                          session.id == targetSessionID, turns.isEmpty, displayedCustomOpening == openingText,
                          (!effectiveSession.isPureTavern || StoryInlineImageGuidance.allowInPureTavern()),
                          StoryInlineImageGuidance.mode() == mode else { return }
                    switch decision {
                    case .skip: openingAdvice = nil; return
                    case .attention(let issue):
                        showOpeningAdvice(openingText, mode: mode, issue: issue, automatic: automatic)
                        return
                    case .ready: break
                    }
                }
                openingAdvice = nil
                let display = try await directorDisplay()
                guard directorRunID == runID, isViewActive, isRouteActive, session.id == targetSessionID,
                      turns.isEmpty, displayedCustomOpening == openingText else { return }
                let result = try await StoryIllustrationDirector.runForProse(
                    openingText,
                    session: currentSession,
                    service: service, display: display, automatic: automatic, expectedMode: mode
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
                let updatedSession = try await service.store.attachOpeningIllustrations(result, expected: currentSession)
                guard !Task.isCancelled,
                      directorRunID == runID,
                      isViewActive,
                      isRouteActive,
                      session.id == targetSessionID else { return }
                StoryDirectorActivity.shared.clearSkip(sessionID: targetSessionID)
                Self.allowNewOpeningImages(updatedSession, creator: mode == .directorAPI ? .directorAPI : nil)
                syncedSession = updatedSession
                activeCustomOpening = Self.normalizedOptionalText(updatedSession.customOpening)
                hasSyncedCustomOpening = true
                if turns.isEmpty { refreshActionSuggestions() }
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
                guard turns.isEmpty, displayedCustomOpening == openingText else { return }
                if let issue = error as? StoryDirectorRouting.Issue {
                    showOpeningAdvice(openingText, mode: mode, issue: issue, automatic: automatic)
                    return
                }
                let reason = (error as? StoryIllustrationDirector.Failure)?.errorDescription
                    ?? StoryAuxiliaryModelFailure.safeMessage(for: error, director: true)
                StoryDirectorActivity.shared.recordSkip(reason, sessionID: targetSessionID)
                setSubmitBanner(
                    "序幕配图未完成。\(reason)",
                    retryTitle: "重试配图",
                    retryAction: { triggerManualIllustrateOpening(openingText) }
                )
            }
        }
    }

    private func saveEditedTurn(_ turn: StoryTurn, action: String, narration: String) async throws {
        guard let service = model.service, !isBusyWithTurn else { throw StoryTurnError.unavailableSession }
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
            scrollAnchorHolder.tail.preserveViewportForInlineMutation()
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
            if isViewActive, session.id == target, error as? StoryTurnError == .staleCount { triggerLoadTurns() }
            throw error
        }
    }

    private func refreshAfterHistoryChange(selectedChoices: [StoryReplyCandidate]? = nil) {
        postReplyHookID = UUID()
        postReplyHookTask?.cancel()
        postReplyHookTask = nil
        refreshSwipeCandidates(selectedChoices: selectedChoices)
        refreshStateAnchorAndShifts()
        triggerLoadTavernState()
        refreshActionSuggestions()
        triggerLoadPendingMemory()
        refreshSettingsBadgeSnapshot(debounced: true)
    }

    private func applySwipeCandidates(_ choices: [StoryReplyCandidate]?, for tip: StoryTurn?) {
        if let tip, tip.canContinueReply, let choices, let index = choices.firstIndex(where: \.selected) {
            swipeCandidates = choices
            swipeTurnSequence = tip.sequence
            swipeActiveIndex = index
        } else {
            swipeCandidates = []
            swipeTurnSequence = nil
            swipeActiveIndex = 0
            if choices != nil, tip?.canContinueReply == true {
                submitBannerMessage = "暂时无法读取候选版本，当前正文仍可阅读。"
            }
        }
    }

    private func refreshSwipeCandidates(selectedChoices: [StoryReplyCandidate]? = nil) {
        candidateLoadTask?.cancel()
        candidateLoadTask = nil
        applySwipeCandidates(selectedChoices, for: turns.last)
        guard selectedChoices == nil, let service = model.service, let tip = turns.last, tip.canContinueReply else { return }
        let target = session.id
        candidateLoadTask = Task { @MainActor in
            defer { if !Task.isCancelled, session.id == target { candidateLoadTask = nil } }
            let choices = (try? await service.store.storyReplyCandidates(sessionID: target, expected: tip)) ?? []
            guard !Task.isCancelled, isViewActive, isRouteActive, session.id == target, turns.last == tip else { return }
            applySwipeCandidates(choices, for: tip)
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
        localTurnTask = Task { @MainActor in
            defer { if !Task.isCancelled, session.id == target { localTurnTask = nil } }
            do {
                let result = try await service.selectStoryReply(ordinal, sessionID: target, expected: tip)
                guard !Task.isCancelled, isViewActive, isRouteActive, session.id == target else { return }
                // Publish the stored text and its controls together. Removing and
                // reinserting the chooser would change the last row's height twice.
                let choices = (try? await service.store.storyReplyCandidates(sessionID: target, expected: result)) ?? []
                guard !Task.isCancelled, isViewActive, isRouteActive, session.id == target else { return }
                guard turns.last == tip else { triggerLoadTurns(); return }
                let scopeChanged = effectiveSession.hearingScopeKey(in: [tip]) != effectiveSession.hearingScopeKey(in: [result])
                if scopeChanged { StoryPersistentWebHostPool.shared.hearingDidChange(sessionID: target) }
                if StoryNewProseScrollPolicy.resolved(from: newProseLandingRaw) == .proseStart {
                    forceProseStartTurnID = result.id
                }
                turns[turns.count - 1] = result
                fateDiceBadgesByTurnID[tip.id] = nil
                refreshAfterHistoryChange(selectedChoices: choices)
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
            if hasImmersiveProgressStrip {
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
            let messageDepth = displayRegexPipeline.hasDisplayDepthFilter
                ? StoryRegexPipeline.visibleMessageDepths(in: turns)[lastTurn.sequence] : nil
            let cached = turnRenderCacheHolder.cache.render(.init(
                turnID: lastTurn.id,
                narration: lastTurn.narration,
                depth: max(0, (turns.last?.sequence ?? lastTurn.sequence) - lastTurn.sequence),
                messageDepth: messageDepth?.narration,
                playerText: lastTurn.isSystem ? nil : lastTurn.userText,
                playerDepth: messageDepth?.action,
                pipeline: displayRegexPipeline.forHistory(lastTurn),
                regexFingerprint: displayRegexFingerprint
            ))
            character = lastTurn.speakerName ?? character
            let source = cached.actionSource
            rawChoices = source.choices.isEmpty
                ? StoryActionSuggestions.choices(for: cached.thinkingSplit.prose, player: effectiveSession.playerName)
                : source.choices
            extractedTips = source.tips
        } else if let customOpening = displayedCustomOpening {
            let cached = turnRenderCacheHolder.cache.render(openingRenderInput(customOpening))
            let source = cached.actionSource
            rawChoices = source.choices.isEmpty ? StoryActionSuggestions.openingChoices(for: effectiveSession) : source.choices
            extractedTips = source.tips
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
              scope == visibleActionSuggestions?.scope,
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
              scope == visibleActionSuggestions?.scope,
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
                            leaveProgressDetails {
                                clearSubmitBanner()
                                retryAction()
                            }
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
                            leaveProgressDetails { isPresentingRequestLog = true }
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
                .accessibilityElement(children: .contain)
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
                        leaveProgressDetails { isPresentingRequestLog = true }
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
                            actionDraftHolder.store.discardInterruption()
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
                            actionDraftHolder.store.discardInterruption()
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

    // A fast re-preview may be ready while the previous sheet is still
    // dismissing. Present the next sheet from the theater after that transition.
    private func leaveProgressDetails(_ action: @escaping () -> Void) {
        if !isShowingProgressDetails { action(); return }
        afterFailureSheet = action
        isShowingProgressDetails = false
    }

    private func finishFailureSheet() {
        let action = afterFailureSheet
        afterFailureSheet = nil
        if isViewActive && isRouteActive { action?() }
    }

    private func progressStrip(style: StoryResolvedStyle) -> some View {
        StoryTurnProgressStrip(
            status: streamingHolder.store.status, style: style, sessionID: session.id,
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
        .sheet(isPresented: $isShowingProgressDetails, onDismiss: finishFailureSheet) {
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
        let visibleActions = isPreparingDraft || isGeneratingRemote
            ? [] : replies(for: effectiveSession).filter(\.isVisible)
        return VStack(alignment: .leading, spacing: 5) {
            #if DEBUG && targetEnvironment(simulator)
            if StoryTurnUITestFixture.requested && isGeneratingRemote { StoryTurnUITestControls() }
            #endif
            progressStrip(style: style)
                .padding(.horizontal, LibraryAppearance.horizontalInset)
            if let step = groupRound?.next {
                groupStrip(step, style: style).padding(.horizontal, LibraryAppearance.horizontalInset)
            }
            if !visibleActions.isEmpty {
                quickActionsBar(visibleActions, style: style)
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
                    if hasRestoredInitialAnchor {
                        StoryComposerJumpToEnd(scroll: scrollAnchorHolder.tail, accent: style.accent) {
                            composerScrollRequest.toggle()
                        }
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

    private func quickActionsBar(_ actions: [StoryQuickAction], style: StoryResolvedStyle) -> some View {
        let isDisabled = isBusyWithTurn
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 9) {
                ForEach(Array(actions.enumerated()), id: \.element.id) { index, action in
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

    nonisolated static func formatProse(_ raw: String) -> FormattedProse {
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

    nonisolated private static func looksLikeChapterHeading(_ line: String) -> Bool {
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
        scrollAnchorHolder.cancelSettle()
        hasRestoredInitialAnchor = true
        scrollAnchorHolder.tail.readEarlier()
        locatedTurnID = target.turnID
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { _ = expandedTurnIDs.insert(target.turnID) }
        let topInset = scrollContentTopInset
        scrollAnchorHolder.settleTask = Task { @MainActor in
            defer { if !Task.isCancelled { scrollAnchorHolder.settleTask = nil } }
            // A folded row changes height. Resolve the lazy stack once, then
            // align with its final position unless the reader starts dragging.
            await Task.yield()
            guard !Task.isCancelled, isRouteActive, target.isPresent(in: session.id, turns: turns) else { return }
            if let turn = turns.first(where: { $0.id == target.turnID }) {
                if !scrollAnchorHolder.tail.alignToTurnHeader(sequence: turn.sequence, topInset: topInset) {
                    proxy.scrollTo(turn.theaterRowID, anchor: .top)
                }
            }
            persistLastAnchor(target.turnID.uuidString)
            try? await Task.sleep(nanoseconds: 210_000_000)
            guard !Task.isCancelled, isRouteActive, locatedTurnID == target.turnID,
                  target.isPresent(in: session.id, turns: turns) else { return }
            if let turn = turns.first(where: { $0.id == target.turnID }) {
                if !scrollAnchorHolder.tail.alignToTurnHeader(sequence: turn.sequence, topInset: topInset) {
                    proxy.scrollTo(turn.theaterRowID, anchor: .top)
                }
            }
        }
    }

    private func scrollToReplyStart(_ turn: StoryTurn, proxy: ScrollViewProxy) {
        let tail = scrollAnchorHolder.tail
        guard isRouteActive, !tail.follow.dragging else { return }
        scrollAnchorHolder.cancelSettle()
        tail.readEarlier()
        scrollAnchorHolder.store.setWithoutPersisting(turn.id.uuidString)
        persistLastAnchor(turn.id.uuidString)
        let targetID = turn.id
        let rowID = turn.theaterRowID
        let targetSequence = turn.sequence
        let topInset = scrollContentTopInset
        // Align in UIScrollView coordinates once the newly inserted act and any simultaneous
        // historical turn folding have settled, avoiding iOS 16 ScrollViewProxy drift.
        scrollAnchorHolder.settleTask = Task { @MainActor in
            defer { if !Task.isCancelled { scrollAnchorHolder.settleTask = nil } }
            await Task.yield()
            guard !Task.isCancelled, isRouteActive, !tail.follow.dragging, !tail.follow.pinned,
                  turns.last?.id == targetID else { return }
            if !tail.alignToTurnHeader(sequence: targetSequence, topInset: topInset) {
                proxy.scrollTo(rowID, anchor: .top)
            }
            try? await Task.sleep(nanoseconds: 45_000_000)
            guard !Task.isCancelled, isRouteActive, !tail.follow.dragging, !tail.follow.pinned,
                  turns.last?.id == targetID else { return }
            if !tail.alignToTurnHeader(sequence: targetSequence, topInset: topInset) {
                proxy.scrollTo(rowID, anchor: .top)
            }
            try? await Task.sleep(nanoseconds: 140_000_000)
            guard !Task.isCancelled, isRouteActive, !tail.follow.dragging, !tail.follow.pinned,
                  turns.last?.id == targetID else { return }
            _ = tail.alignToTurnHeader(sequence: targetSequence, topInset: topInset)
        }
    }

    private func scrollToBottom(proxy: ScrollViewProxy) {
        scrollAnchorHolder.cancelSettle()
        locatedTurnID = nil
        hasRestoredInitialAnchor = true
        locateTimelineEnd(proxy: proxy)
    }

    private func locateTimelineEnd(proxy: ScrollViewProxy) {
        let tail = scrollAnchorHolder.tail
        guard isRouteActive, !tail.follow.dragging else { return }
        scrollAnchorHolder.cancelSettle()
        scrollAnchorHolder.settleTask = Task { @MainActor in
            defer { if !Task.isCancelled { scrollAnchorHolder.settleTask = nil } }
            await settleTimelineEnd(proxy: proxy)
        }
    }

    private func settleTimelineEnd(proxy: ScrollViewProxy) async {
        let tail = scrollAnchorHolder.tail
        guard isRouteActive, !tail.follow.dragging else { return }
        if !tail.jumpToEnd() {
            proxy.scrollTo("story.theater.bottom", anchor: .bottom)
        }
        // Re-verify across two short layout ticks in case an unfolded act or WKWebView
        // finishes measuring its height immediately after jumping. Immediately stops
        // if the user begins dragging or touches the transcript.
        for delay in [45_000_000 as UInt64, 150_000_000 as UInt64] {
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled, isRouteActive, !tail.follow.dragging, tail.follow.pinned else { return }
            if let gap = tail.currentGapToBottom, gap <= 2 {
                return
            }
            if !tail.jumpToEnd() {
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

    private func persistCurrentReadingAnchorIfReady() {
        guard hasRestoredInitialAnchor, scrollAnchorHolder.settleTask == nil, locatedTurnID == nil else { return }
        if scrollAnchorHolder.tail.follow.pinned || !scrollAnchorHolder.tail.away {
            persistLastAnchor("bottom")
        } else if let visibleSeq = scrollAnchorHolder.tail.visibleTurnSequence(topInset: scrollContentTopInset),
                  let visibleTurn = turns.first(where: { $0.sequence == visibleSeq }) {
            persistLastAnchor(visibleTurn.id.uuidString)
        }
    }

    private func persistLastAnchor(_ anchor: String) {
        scrollAnchorHolder.store.updateAndPersist(anchor, defaultsKey: lastAnchorDefaultsKey)
    }

    private func loadSavedAnchor() -> String? {
        UserDefaults.standard.string(forKey: lastAnchorDefaultsKey)
    }

    // MARK: - Async Store & BYOK Generation Lifecycle

    private func resetForSessionChange(departingSessionID: UUID? = nil) {
        let departing = departingSessionID ?? activeSessionID ?? session.id
        cancelAllAsyncWork(for: departing)
        actionDraftHolder.store.close(departing)
        StoryPersistentWebHostPool.shared.release(sessionID: departing)
        StoryLiveWKWebViewPool.shared.clear()
        isActionFocused = false
        turnRenderCacheHolder.inlineChat.clear()
        turnRenderCacheHolder.cache.clear()
        isOnboardingDismissed = StorySessionPreferences.didSkipOpening(session.id)
        turns = []
        hasLoadedTurns = false
        hasRestoredInitialAnchor = false
        handledFirstEntry = false
        pendingProseStartTurnID = nil
        forceProseStartTurnID = nil
        pendingRecap = nil
        recapJump = nil
        locatedTurnID = nil
        expandedTurnIDs.removeAll()
        manuallyExpandedPrologue = false
        branchVariables = [:]
        fateDiceBadgesByTurnID = [:]
        failedIntents = [:]
        displayRegexPipeline = StoryRegexPipeline()
        nativeDisplayRegex = StoryRegexPipeline()
        displayRegexFingerprint = StoryRegexPipeline().cacheFingerprint
        activePresetVersion = nil
        isChromeVisible = true
        cachedWorldGenre = nil
        cachedWorldGenreSessionID = nil
        isPresentingRecapSheet = false
        floatingDeckCharacterCount = 1
        scrollAnchorHolder.store.reset()
        scrollAnchorHolder.tail.reset()
        scrollAnchorHolder.tail.setActive(isRouteActive)
        loadErrorMessage = nil
        clearSubmitBanner()
        lastShownAuxiliaryFailureID = nil
        memoryReview = nil
        isPresentingPresetPicker = false
        isPresentingModelConfig = false
        isPresentingConfigCenter = false
        isPresentingStyleSheet = false
        isPresentingMemorySheet = false
        isPresentingOpeningEditor = false
        characterPanel = nil
        isPresentingCharacterVisuals = false
        isPresentingActionTemplates = false
        isPresentingDraftEditor = false
        isPresentingExtensionsHub = false
        pluginShortcut = nil
        highlightedMemoryTurnID = nil
        memoryStatusMessage = nil
        stageSummaryError = nil
        latestStageSummaryText = nil
        batchMemoryProgressText = nil
        currentSuggestionScope = nil
        clearBlockedSuggestion()
        syncedSession = nil
        restoreRecipeForCurrentSession()
        isImmersiveReading = false
        actionDraftHolder.store.open(session.id)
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

    private func cancelAllAsyncWork(for targetSessionID: UUID? = nil) {
        let cleanupSessionID = targetSessionID ?? activeSessionID ?? session.id
        scrollAnchorHolder.tail.setActive(false)
        StoryGeneratedImageGalleryStore.shared.endAutomaticImages(sessionID: cleanupSessionID)
        completedReview = nil
        turnReview = nil
        // Still bound to the departing editor here, including on a branch switch.
        if let turnID = streamingHolder.store.recoverableTurnID {
            actionDraftHolder.store.rememberInterruption(turnID: turnID, prose: streamingHolder.store.latestNarration)
        }
        recoveredPartialProse = nil
        handDeck.presentation.dismiss()
        StorySpeechPlayback.shared.stop(sessionID: cleanupSessionID)
        editedBranch = nil
        candidateLoadTask?.cancel()
        candidateLoadTask = nil
        hostPrewarmTask?.cancel()
        hostPrewarmTask = nil
        localTurnTask?.cancel()
        localTurnTask = nil
        applySwipeCandidates(nil, for: nil)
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
        scrollAnchorHolder.cancelSettle()
        loadGeneration = UUID()
        memoryPendingGeneration = UUID()
        activePrepareID = nil
        activeGenerateID = nil
        activeMemoryPrepareID = nil
        activeMemoryRepairID = nil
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
        quickActionVarTask?.cancel()
        quickActionVarTask = nil
        settingsBadgeTask?.cancel()
        settingsBadgeTask = nil
        deferredSheetTask?.cancel()
        deferredSheetTask = nil
        renderPrewarmTask?.cancel()
        renderPrewarmTask = nil
        settingsPresentationHolder.store.reset()
        auxiliaryTaskRetryTask?.cancel()
        auxiliaryTaskRetryTask = nil
        scrollAnchorHolder.store.cancelPendingPersist()
        tavernLoadTask?.cancel()
        tavernLoadTask = nil
        displayReadiness = .loading
        displayVariablesTask?.cancel()
        displayVariablesTask = nil
        displayCompileTask?.cancel()
        displayCompileTask = nil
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
        afterFailureSheet = nil
        isShowingProgressDetails = false
        autoIllustratedOpeningSignatures.removeAll()
        autoIndexedPrologueSignatures.removeAll()
        openingAdvice = nil
        openingConfiguration = nil
        illustratingTurnID = nil
        isIllustratingOpening = false
        isCheckingCommit = false
        discardPreview()
        pendingMemoryDraft = nil
        streamingHolder.store.reset()
        isLoadingTurns = false
        isLoadingPendingMemory = false
        isPreparingDraft = false
        isGeneratingRemote = false
        preparingReplacementID = nil
        streamingReplacementID = nil
        rewrittenAction = nil
        preparingMemoryTurnID = nil
        isRepairingMemory = false
        repairingMemorySequence = nil
        isRunningStageSummary = false
        isBatchRepairingMemory = false
        batchMemoryProgressText = nil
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
        let branch = effectiveSession
        let targetSessionID = branch.id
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
                let visible = StoryPortraitWork.visibleVisuals(sheets, sessionID: targetSessionID, name: branch.roleName, profile: branch.profile)
                let hand = StoryPeople.handSelection(StoryPeople.project(session: branch, sheets: sheets))
                let preference = UserDefaults.standard.string(forKey: StoryPeople.HandScope.preferenceKey(sessionID: targetSessionID))
                return (imageModelName, recapCount, visible.count, hand.cardCount(preference: preference))
            }.value
            await MainActor.run {
                guard !Task.isCancelled, isViewActive, session.id == targetSessionID else { return }
                if floatingDeckCharacterCount != computed.deckCount { floatingDeckCharacterCount = computed.deckCount }
                let next = StorySettingsBadgeSnapshot(
                    imageModelName: computed.imageModelName,
                    deckCount: computed.deckCount,
                    recapEntryCount: computed.recapCount,
                    characterVisualCount: computed.visualCount
                )
                if settingsPresentationHolder.store.badgeSnapshot != next {
                    settingsPresentationHolder.store.badgeSnapshot = next
                }
            }
        }
    }

    private func openMemorySheet(highlighting turnID: UUID?) {
        isActionFocused = false
        highlightedMemoryTurnID = turnID
        memoryStatusMessage = nil
        stageSummaryError = nil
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
                let pending = try await store.storyMemoryReview(sessionID: targetSessionID)
                let summaries = (try? await model.service?.savedStorySummaries(sessionID: targetSessionID)) ?? []
                guard !Task.isCancelled,
                      memoryPendingGeneration == generation,
                      isViewActive,
                      isRouteActive,
                      session.id == targetSessionID else { return }
                memoryReview = pending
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
            setSubmitBanner(msg)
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
        clearSubmitBanner()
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
                let result = try await service.repairStoryMemory(draft)
                guard !Task.isCancelled,
                      activeMemoryRepairID == reqID,
                      isViewActive,
                      isRouteActive,
                      session.id == targetSessionID else { return }
                if result.complete { StoryHaptics.success() }
                let msg = result.message
                memoryStatusMessage = msg
                setSubmitBanner(msg)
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
                setSubmitBanner(msg)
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
            setSubmitBanner(msg)
        }
        triggerLoadPendingMemory()
    }

    private func startBatchMemoryRepair(_ choice: StoryMemoryBatchChoice) {
        guard isViewActive,
              isRouteActive,
              isPresentingMemorySheet,
              !isOtherNetworkBusyForMemory,
              !isMemoryWorkBusy,
              let service = model.service else { return }
        guard memoryReview === choice.review, !isLoadingPendingMemory, choice.stillConfigured else {
            memoryStatusMessage = "待补记幕次或模型配置已刷新，请重新确认。本次未发送。"
            refreshModelConfig()
            return
        }
        let review = choice.review
        let config = choice.configuration
        let targetSessionID = session.id
        let reqID = UUID()
        activeBatchMemoryID = reqID
        isBatchRepairingMemory = true
        batchMemoryProgressText = "正在本地免费校验可恢复条目…"
        memoryStatusMessage = nil
        clearSubmitBanner()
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
                    configuration: config,
                    expected: review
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
                if result.shouldNotifySuccess { StoryHaptics.success() }
                let message = result.message
                memoryStatusMessage = message
                setSubmitBanner(String(message.prefix(while:{ !$0.isNewline })))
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
                setSubmitBanner(msg)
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
        stageSummaryError = nil
        clearSubmitBanner()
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
                setSubmitBanner(msg)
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
                stageSummaryError = errMsg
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
            let message = "\(failure.taskName)未完成。\(failure.message)"
            if failure.portraitRetry != nil {
                setSubmitBanner(message, retryTitle: "重试定妆照", retryAction: { retryFailureFromQueue(failure) })
            } else {
                setSubmitBanner(message)
            }
        case .chat:
            let intent = failedIntents[failure.id]
            let message = failure.message
            let canRetry = intent != nil
            setSubmitBanner(
                "主对话续写失败：\(message)",
                retryTitle: canRetry ? "重新预览" : nil,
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
            guard failure.sessionID == session.id, let retry = failure.portraitRetry else {
                setSubmitBanner("上次定妆条件已改变，请在定妆室核对后操作。")
                return
            }
            StoryCharacterAutoPortraitCoordinator.shared.retryFailedPortraits(sessionID: session.id, retry: retry) {
                setSubmitBanner("上次定妆条件已改变，请在定妆室核对后操作。")
            }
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
        modelConfig = Self.resolveChatModel(nil)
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
        if let turnID = streamingHolder.store.recoverableTurnID {
            actionDraftHolder.store.rememberInterruption(turnID: turnID, prose: partial)
        }
        guard let saved else {
            if intent.pluginTurn == nil, !partial.isEmpty { recoveredPartialProse = partial }
            setSubmitBanner("暂时无法核对存档，请先刷新回合，避免重复发送。")
            return
        }
        let sorted = saved.sorted { $0.sequence < $1.sequence }
        if sorted != turns { turns = sorted }
        refreshSwipeCandidates()
        refreshActionSuggestions()
        if intent.pluginTurn == nil {
            recoveredPartialProse = actionDraftHolder.store.reconcileAfterInterruption { id in
                sorted.contains { $0.id == id }
            }
        }
        if let committed = sorted.first(where: { $0.id == draftID }) {
            if intent.pluginTurn == nil {
                actionDraftHolder.store.discardInterruption()
                recoveredPartialProse = nil
            }
            markCommitted(committed.id)
            triggerLoadPendingMemory()
            setSubmitBanner("第 \(committed.sequence) 幕正文已保存，后续处理已停止。")
            return
        }
        if intent.pluginTurn == nil, streamingHolder.store.recoverableTurnID == nil, !partial.isEmpty {
            recoveredPartialProse = partial
        }
        let details = intent.trace.evidence(for: error)
        if Task.isCancelled || details.code == .cancelled {
            if let previous = intent.replacingTurnID, previous == sorted.last?.id {
                setSubmitBanner("已停止重新生成，仍保留上一版回复。")
            } else {
                setSubmitBanner("已停止生成，存档中没有本次回合。")
            }
            return
        }
        if details.code == .toolUnsupported {
            toolCallingUnsupportedAlertMessage = details.failureMessage
        }
        let failure = StoryAuxiliaryModelFailure(kind: .chat, sessionID: target, taskName: "主对话续写",
                                                 modelName: nil, error: error, diagnostic: details)
        if intent.pluginTurn != nil {
            setSubmitBanner("插件发言未保存，请在原面板重新发起：\(failure.message)")
            return
        }
        failedIntents[failure.id] = intent
        StoryAuxiliaryModelNoticeCenter.shared.report(failure)
        let kept = !intent.action.isEmpty && trimmedAction == intent.action
        let outcome = kept ? "本次生成未保存，草稿已保留。" : "本次生成未保存。"
        setSubmitBanner(outcome + failure.message, retryTitle: "重新预览") { retryFailureFromQueue(failure) }
    }

    private static func resolveChatModel(_ profileID: UUID?) -> StoryModelConfiguration? {
        #if DEBUG && targetEnvironment(simulator)
        if StoryTurnUITestFixture.requested { return StoryTurnUITestFixture.configuration }
        #endif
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
        let replacement = StoryLiveReplySlot.replacement(type: generationType, target: replacingTurnID, latest: turns.last?.id)
        let anchor = scrollAnchorHolder.tail.replyAnchor(userRequestedReplacement: pluginTurn == nil && replacement != nil)
        let intent = GenerationIntent(replyAnchor: anchor, sessionID: session.id, presetID: effectiveActivePresetID,
                                      action: actionText, type: generationType,
                                      replacingTurnID: replacingTurnID, speakerOnly: speakerOnly, rewrite: rewrite,
                                      speakerOverride: speakerOverride, roundStep: roundStep, pluginTurn: pluginTurn)
        let expectedCount = turns.count
        let usesHistoryOnly = generationType == .impersonate || generationType == .quiet
        let reqID = intent.requestID
        intent.trace.step(.preview, kind: config.runtime.protocolSettings.kind)

        activePrepareID = reqID
        pendingRetrieval = nil
        preparingReplacementID = !forcePreview && config.directStorySend && !rewrite ? replacement : nil
        if preparingReplacementID != nil { scrollAnchorHolder.tail.startReply(intent.replyAnchor) }
        isPreparingDraft = true
        submitBannerMessage = nil
        clearBlockedSuggestion()
        isActionFocused = false
        if isIllustratingOpening {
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
                    if !handedOff {
                        preparingReplacementID = nil
                    }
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
                tavern.allowIllustrationInPureTavern = StoryInlineImageGuidance.allowInPureTavern()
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
                if usesHooks {
                    // The first action can immediately follow an opening. Let its
                    // live host finish preparation before reserving this request.
                    await hostPrewarmTask?.value
                    guard !Task.isCancelled, activePrepareID == reqID, isViewActive, isRouteActive,
                          session.id == currentSession.id, expectedCount == turns.count,
                          intent.presetID == effectiveActivePresetID else { throw StoryTurnError.staleCount }
                }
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
                    workspace.requestTrace = intent.trace
                    tavern.hookWorkspace = workspace
                    if !workspace.rewinding { tavern.worldBookGroupNames = StoryWorldBookGroupSettings.loadMap() }
                    tavern.webHookRequestID = reqID
                    tavern.requiresBrowserProcessing = hasBackgroundPresetHooks
                        && resolvedPreset?.needsBrowserProcessing(allowTools: tavern.toolModeEnabled) == true
                        && StoryPluginBridgeSettings.isVirtualFetchBridgeActive()
                    workspace.requiresBrowserProcessing = tavern.requiresBrowserProcessing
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
                        intent.trace.fail(.beforeGeneration, .workspaceChanged)
                        workspace.cancel()
                        throw StoryGenerationError.browserUnavailable
                    }
                    tavern.requiresBrowserProcessing = workspace.requiresBrowserProcessing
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
                var diceArbiterNotice: String? = nil
                if pluginTurn == nil, fateDiceEnabled, !currentSession.isPureTavern, !usesHistoryOnly, !judgedInput.isEmpty,
                   tavern.hookWorkspace?.quickReplyChangedInput != true {
                    if StoryFateDiceSettings.executionMode() == .inlineSingleRequest {
                        diceRuling = StoryFateDiceJudge.inlineRuling(
                            profile: currentSession.profile,
                            sessionID: currentSession.id
                        )
                    } else {
                        submitBannerMessage = "正在判定局势…"
                        let history = currentSession.heardTurns(turnsForHooks)
                        let previous = history.last(where: { !$0.isSystem && $0.assistantText != nil })
                        let rawPrevious = previous?.assistantText ?? currentSession.displayOpening ?? ""
                        let anchorItems = StoryContinuityLedgerStore.loadStateAnchor(sessionID: currentSession.id).keyItems
                        let outcome = await StoryFateDiceJudge.evaluate(
                            previousEnding: rawPrevious,
                            action: judgedInput,
                            profile: currentSession.profile,
                            sessionID: currentSession.id,
                            keyItems: anchorItems
                        )
                        guard !Task.isCancelled,
                              activePrepareID == reqID,
                              isViewActive,
                              isRouteActive,
                              session.id == currentSession.id else { return }
                        if submitBannerMessage == "正在判定局势…" {
                            submitBannerMessage = nil
                        }
                        switch outcome {
                        case .ruled(let result):
                            diceRuling = result
                        case .skippedTrivial:
                            diceRuling = nil
                        case .failed(let message):
                            diceRuling = nil
                            diceArbiterNotice = "独立裁判未完成（\(message)），本轮按常理推进。"
                        }
                    }
                }
                if let diceArbiterNotice, submitBannerMessage == nil {
                    submitBannerMessage = diceArbiterNotice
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
                    previewFailure(intent, message: "已切换预设，请用当前预设重新预览。")
                    return
                }
                let latestConfig = Self.resolveChatModel(profileID)
                if profileID == nil { modelConfig = latestConfig }
                guard let latestConfig else {
                    previewFailure(intent, message: "模型配置已删除或不可用，请重新配置后再发送。")
                    return
                }
                let isSameConfig = (latestConfig == config)
                let isTimeoutOnlyChange = !isSameConfig && Self.isTimeoutOnlyConfigurationChange(from: config, to: latestConfig)
                guard isSameConfig || isTimeoutOnlyChange else {
                    previewFailure(intent, message: "模型配置已发生变化，请重新预览后再发送。")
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
                guard !Task.isCancelled, activePrepareID == reqID, isViewActive, isRouteActive,
                      session.id == currentSession.id else { return }
                let details = intent.trace.evidence()
                if details.code != .finished {
                    previewFailure(intent, message: details.failureMessage, error: StoryGenerationError.browserUnavailable)
                }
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
                    if refreshed != turns {
                        turns = refreshed
                        hasLoadedTurns = true
                        refreshActionSuggestions()
                        triggerLoadPendingMemory()
                        previewFailure(intent, message: "已同步最新回合（共 \(refreshed.count) 幕），请核对后重新预览。", error: turnError)
                    } else {
                        let details = intent.trace.evidence(for: turnError)
                        previewFailure(intent, message: details.failureMessage, error: turnError)
                    }
                } else {
                    previewFailure(intent, message: "未能同步最新回合，请稍后刷新回合后再试。", error: turnError)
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
                        if refreshed != turns {
                            turns = refreshed
                            refreshActionSuggestions()
                            previewFailure(intent, message: "已同步最新回合，请核对后重新预览。", error: error)
                            return
                        }
                    }
                }
                let details = intent.trace.evidence(for: error)
                let message: String
                if case StoryGenerationError.browserUnavailable = error {
                    message = details.failureMessage
                } else {
                    message = error.localizedDescription
                }
                previewFailure(intent, message: "未能准备模型请求：\(message)", error: error)
            }
        }
        began = true
        pluginTurn?.track(prepareTask)
    }

    private func previewFailure(_ intent: GenerationIntent, message: String, error: Error? = nil) {
        if error == nil { intent.trace.fail(.handoff, .settingsChanged) }
        StoryRequestLogCenter.shared.recordFailure(sessionID: intent.sessionID, role: .chat,
            error: error ?? StoryGenerationError.browserUnavailable, trace: intent.trace)
        guard intent.pluginTurn == nil, intent.roundStep == nil else {
            setSubmitBanner(message)
            return
        }
        let kept = !intent.action.isEmpty && trimmedAction == intent.action
        setSubmitBanner(kept ? "草稿已保留。" + message : message, retryTitle: "重新预览") {
            guard session.id == intent.sessionID else { return }
            triggerPrepareRemoteGeneration(forcePreview: true, generationType: intent.type,
                replacingTurnID: intent.replacingTurnID, speakerOnly: intent.speakerOnly,
                rewrite: intent.rewrite, speakerOverride: intent.speakerOverride)
        }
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
            previewFailure(intent, message: "已切换预设，请用当前预设重新预览。")
            return
        }
        let latestReplies = StoryQuickReplySetStore.load(for: draft.speakingSession).resolving(StoryQuickActionSettings.loadAll())
        guard draft.matchesQuickReplies(latestReplies) else {
            previewFailure(intent, message: "快捷回复集合或触发设置已变更，请按当前设置重新预览。")
            return
        }
        guard let latestConfig = Self.resolveChatModel(draft.speakerProfileID) else {
            if draft.speakerProfileID == nil { modelConfig = nil }
            previewFailure(intent, message: "模型配置已删除或不可用，请重新配置后再发送。")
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
                previewFailure(intent, message: "模型配置已发生变化，请重新预览后再发送。")
                return
            }
        } else if draft.matchesFrozenConfiguration(latestConfig) {
            effectiveDraft = draft
        } else {
            previewFailure(intent, message: "模型配置已发生变化，请重新预览后再发送。")
            return
        }

        intent.trace.step(.handoff)
        let targetSessionID = session.id
        let reqID = UUID()

        activeGenerateID = reqID
        streamingReplacementID = StoryLiveReplySlot.replacement(
            type: effectiveDraft.generationType, target: effectiveDraft.replacingTurnID, latest: turns.last?.id)
        rewrittenAction = intent.rewrite ? effectiveDraft.currentPlayerInput : nil
        // A later pan or explicit navigation invalidates the original scroll request.
        if effectiveDraft.writesTurn { scrollAnchorHolder.tail.startReply(intent.replyAnchor) }
        preparingReplacementID = nil
        isGeneratingRemote = true
        if intent.pluginTurn == nil, effectiveDraft.writesTurn, !intent.speakerOnly, intent.type == .normal || intent.rewrite {
            actionDraftHolder.store.sending(intent.action, as: effectiveDraft.id)
        }
        isCheckingCommit = false
        streamingHolder.store.begin(
            actionText: effectiveDraft.currentPlayerInput,
            recoverableTurnID: intent.pluginTurn == nil && effectiveDraft.writesTurn ? effectiveDraft.id : nil,
            runID: reqID
        )
        submitBannerMessage = nil
        clearBlockedSuggestion()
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
                    streamingReplacementID = nil
                    rewrittenAction = nil
                    activeGenerateID = nil
                    generateTask = nil
                    streamingHolder.store.reset()
                }
            }
            do {
                try Task.checkCancellation()
                if let result = effectiveDraft.diceRuling, !result.isInlineMerged, fateDiceEnabled,
                   StoryFateDiceSettings.displayMode() == .overlay, !blocksDicePresentation,
                   !settingsPresentationHolder.store.ownsSheet {
                    dicePresentation = DicePresentation(sessionID: targetSessionID, requestID: reqID, result: result)
                } else {
                    StoryHaptics.impact(.medium)
                }
                let streamingStore = streamingHolder.store
                let hadDiceOverlay = dicePresentation?.requestID == reqID
                let dismissedDice = OSAllocatedUnfairLock(initialState: !hadDiceOverlay)
                let onPartial: @Sendable (String) async -> Void = { cumulativeText in
                    guard !Task.isCancelled else { return }
                    streamingStore.enqueue(narration: cumulativeText, runID: reqID)
                    if !cumulativeText.isEmpty {
                        let shouldDismiss = dismissedDice.withLock { already -> Bool in
                            if already { return false }
                            already = true
                            return true
                        }
                        if shouldDismiss {
                            await MainActor.run {
                                if activeGenerateID == reqID, dicePresentation?.requestID == reqID {
                                    dicePresentation = nil
                                }
                            }
                        }
                    }
                }
                let transport: StoryVirtualGenerationBridge.Executor?
                #if DEBUG && targetEnvironment(simulator)
                if StoryTurnUITestFixture.requested {
                    guard latestConfig == StoryTurnUITestFixture.configuration,
                          latestConfig.runtime.protocolSettings.kind == .chat else { throw StoryTurnError.staleCount }
                    transport = StoryTurnUITestFixture.executor
                } else {
                    transport = nil
                }
                #else
                transport = nil
                #endif
                let newTurn = try await service.generateStoryTurn(
                    effectiveDraft, requireDirectApproval: requireDirectApproval,
                    virtualExecutor: transport, trace: intent.trace, onPartial: onPartial
                )
                let durationMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)
                StoryRequestLogCenter.shared.recordSuccess(sessionID: targetSessionID, role: .chat, durationMs: durationMs, trace: intent.trace)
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
                    streamingReplacementID = nil
                    rewrittenAction = nil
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
                StoryGeneratedImageGalleryStore.shared.allowAutomaticImages(
                    for: newTurn, draft: effectiveDraft, sessionID: targetSessionID)
                if let idx = turns.firstIndex(where: { $0.sequence == newTurn.sequence || $0.id == effectiveDraft.replacingTurnID || $0.id == newTurn.id }) {
                    if idx == turns.count - 1 {
                        pendingProseStartTurnID = newTurn.id
                    }
                    turns[idx] = newTurn
                } else {
                    pendingProseStartTurnID = newTurn.id
                    turns.append(newTurn)
                    turns.sort { $0.sequence < $1.sequence }
                }
                if let ruling = effectiveDraft.diceRuling, !ruling.isInlineMerged {
                    fateDiceBadgesByTurnID[newTurn.id] = ruling.badgeText
                }
                if fateDiceEnabled, !effectiveSession.isPureTavern, intent.pluginTurn == nil {
                    let committedQuadrant = effectiveDraft.diceRuling?.quadrant ?? .calm
                    let wonderUsed = effectiveDraft.diceRuling?.wonderOffered ?? false
                    StoryFateMomentumStore.recordTurn(
                        sessionID: targetSessionID,
                        quadrant: committedQuadrant,
                        wonderTriggered: wonderUsed
                    )
                }
                refreshSwipeCandidates()
                refreshStateAnchorAndShifts()
                triggerLoadTavernState()
                if intent.pluginTurn == nil {
                    actionDraftHolder.store.clearIfCommitted { $0 == newTurn.id }
                    actionDraftHolder.store.discardInterruption()
                    recoveredPartialProse = nil
                }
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
                    if !updatedTurns.isEmpty || postReplyPreset != nil {
                        refreshDisplayVariables(for: postReplySession.id)
                    }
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
                if intent.pluginTurn == nil, StoryInlineImageGuidance.mode().usesPostProcessing {
                    enqueueDirector(turn: newTurn, draft: effectiveDraft, hook: postReplyHookTask)
                }
            } catch {
                let durationMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)
                // A page retirement may release its waiter using CancellationError.
                // Preserve an earlier, specific host fault for an active player.
                if Task.isCancelled || intent.trace.evidence(for: error).code == .cancelled {
                    StoryRequestLogCenter.shared.recordCancelled(sessionID: targetSessionID, role: .chat, durationMs: durationMs, trace: intent.trace)
                } else {
                    StoryRequestLogCenter.shared.recordFailure(sessionID: targetSessionID, role: .chat, error: error, durationMs: durationMs, trace: intent.trace)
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
        if tavernLoadTask == nil && displayReadiness != .ready {
            triggerLoadTavernState()
        }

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
                // Only a newly created opening can authorize its initial illustration.
                // Restoring history, deleting back to the opening and switching branches are reads.
                let initial = !handledFirstEntry
                handledFirstEntry = true
                if initial && entry == .created && loaded.isEmpty {
                    Self.allowNewOpeningImages(effectiveSession)
                }
                // storyTurns returns validated, consecutive sequence order.
                turns = loaded
                if !isGeneratingRemote {
                    recoveredPartialProse = actionDraftHolder.store.reconcileAfterInterruption { id in
                        loaded.contains { $0.id == id }
                    }
                }
                refreshSwipeCandidates()
                hasLoadedTurns = true
                isLoadingTurns = false
                loadTask = nil
                scheduleTurnRenderPrewarm()
                refreshActionSuggestions()
                triggerLoadPendingMemory()
                if tavernLoadTask == nil && displayReadiness != .ready {
                    triggerLoadTavernState()
                }
                refreshSettingsBadgeSnapshot(debounced: true)
                let events = StoryQuickReplyLaunch.shared.events(for: targetSessionID, empty: turns.isEmpty)
                if initial, let receipt = entry.receipt {
                    // Mark this branch entered without replaying startup scripts or sending a message.
                    setSubmitBanner(receipt)
                } else {
                    triggerChatChangedHooksIfNeeded()
                    queueQuickReplies(events)
                }
                if initial, turns.isEmpty, let customOpening = displayedCustomOpening {
                    triggerPrologueCastIndexingIfNeeded(customOpening)
                    if entry == .created {
                        triggerAutoIllustrateOpeningIfNeeded(customOpening)
                    }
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
            for turn in turnsSnapshot.reversed() {
                guard !Task.isCancelled, isViewActive, isRouteActive, session.id == targetSessionID else { return }
                await turnRenderCacheHolder.cache.prewarm(.init(
                    turnID: turn.id,
                    narration: turn.narration,
                    depth: max(0, latestSequence - turn.sequence),
                    messageDepth: depths?[turn.sequence].narration,
                    playerText: turn.isSystem ? nil : turn.userText,
                    playerDepth: depths?[turn.sequence].action,
                    pipeline: pipeline.forHistory(turn),
                    regexFingerprint: fingerprint
                ))
            }
        }
    }

    @discardableResult
    private func applyHookUpdatedTurns(_ updatedTurns: [StoryTurn], basedOn source: [StoryTurn]) -> Bool {
        guard !updatedTurns.isEmpty else { return false }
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
        return didChange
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
            let turnsChanged = applyHookUpdatedTurns(updatedTurns, basedOn: currentTurns)
            let latestBranchVars = (try? await service.store.exportStoryVariables(sessionID: currentSession.id))?.values ?? branchVariables
            guard !Task.isCancelled,
                  chatChangedHookID == hookID,
                  isViewActive,
                  isRouteActive,
                  session.id == currentSession.id else { return }
            if turnsChanged || latestBranchVars != branchVariables || displayReadiness != .ready {
                triggerLoadTavernState()
            }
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
        refreshPortraitContext()
    }

    private func refreshPortraitContext() {
        guard isViewActive, isRouteActive, !effectiveSession.isPureTavern, !isDeletingSession else { return }
        StoryCharacterAutoPortraitCoordinator.shared.enqueueAutoPortraits(
            sessionID: session.id, protagonistName: effectiveSession.roleName,
            profile: effectiveSession.profile, worldGenre: resolvedWorldGenre
        )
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
                    scrollAnchorHolder.tail.preserveViewportForInlineMutation()
                    isStateAnchorExpanded = true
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
                    scrollAnchorHolder.tail.preserveViewportForInlineMutation()
                    isStateAnchorExpanded.toggle()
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
                    scrollAnchorHolder.tail.preserveViewportForInlineMutation()
                    if !isEditingStateAnchor {
                        syncStateAnchorDrafts(from: stateAnchor)
                        isStateAnchorExpanded = true
                    }
                    isEditingStateAnchor.toggle()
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
                                    placeholder: "例：苍梧山后竹林",
                                    text: $draftAnchorLocation,
                                    style: style
                                )
                            }
                            stateAnchorEditField(
                                title: "在场角色（以顿号或逗号分隔）",
                                placeholder: "例：沈清河、林昭",
                                text: $draftAnchorCharacters,
                                style: style
                            )
                            stateAnchorEditField(
                                title: "随身关键物（以顿号或逗号分隔）",
                                placeholder: "例：断玉佩、青铜灯",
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
                    scrollAnchorHolder.tail.preserveViewportForInlineMutation()
                    isVariablesExpanded.toggle()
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

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(style.secondary.opacity(style.isDark ? 0.22 : 0.16))

                if meter.progress > 0 {
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [barColor.opacity(0.76), barColor],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .scaleEffect(x: max(0.02, min(1, CGFloat(meter.progress))), y: 1, anchor: .leading)
                        .animation(
                            reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.86),
                            value: meter.progress
                        )
                }
            }
            .frame(maxWidth: .infinity)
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
        // Invalidate the old projection before the first actor hop, including
        // a cold entrance or a switch between presets with identical names.
        displayReadiness = .loading
        let targetSessionID = session.id
        let presetID = effectiveActivePresetID
        tavernLoadTask?.cancel()
        displayVariablesTask?.cancel()
        displayVariablesTask = nil
        displayCompileTask?.cancel()
        displayCompileTask = nil
        displayVariablesReadID = UUID()
        tavernLoadTask = Task { @MainActor in
            defer { if !Task.isCancelled { tavernLoadTask = nil } }
            do {
                let records = try await service.storyRegexRules(sessionID: targetSessionID)
                let presetVersion: StoryPresetVersion?
                if let id = presetID {
                    presetVersion = try await service.store.storyPreset(id: id)
                } else {
                    presetVersion = nil
                }
                guard !Task.isCancelled else { return }
                let native = await StoryTheaterDisplayRules.native(records)
                guard !Task.isCancelled, isViewActive, isRouteActive, session.id == targetSessionID,
                      presetID == effectiveActivePresetID else { return }
                activePresetVersion = presetVersion
                nativeDisplayRegex = native
                tavernLoadTask = nil
                refreshDisplayVariables(for: targetSessionID)
            } catch {
                guard !Task.isCancelled, session.id == targetSessionID, presetID == effectiveActivePresetID else { return }
                displayLoadFailed()
            }
        }
    }

    private func displayLoadFailed() {
        displayReadiness = .unavailable
        guard isViewActive, isRouteActive, submitBannerRetryAction == nil else { return }
        setSubmitBanner("剧场显示规则未能加载，已暂停依赖可见正文的配图。", retryTitle: "重新加载") {
            triggerLoadTavernState()
        }
    }

    /// A write may finish on the database actor before an earlier caller gets
    /// back to the main actor. Never publish an older write's return value.
    private func refreshDisplayVariables(for id: UUID) {
        guard isViewActive, isRouteActive, session.id == id, tavernLoadTask == nil, let service = model.service else { return }
        if displayReadiness == .unavailable { triggerLoadTavernState(); return }
        let readID = UUID()
        displayVariablesReadID = readID
        displayCompileTask?.cancel()
        displayCompileTask = nil
        displayVariablesTask?.cancel()
        displayVariablesTask = Task { @MainActor in
            defer { if displayVariablesReadID == readID { displayVariablesTask = nil } }
            await Task.yield()
            guard !Task.isCancelled, displayVariablesReadID == readID else { return }
            let snapshot = try? await service.store.exportStoryVariables(sessionID: id)
            guard !Task.isCancelled, isViewActive, isRouteActive, session.id == id,
                  displayVariablesReadID == readID else { return }
            guard let snapshot else { displayLoadFailed(); return }
            let changed = branchVariables != snapshot.values
            if changed { branchVariables = snapshot.values }
            displayVariablesTask = nil
            if changed || displayReadiness != .ready {
                rebuildDisplayRegex()
            }
        }
    }

    private func rebuildDisplayRegex() {
        guard tavernLoadTask == nil, displayVariablesTask == nil else { return }
        if displayReadiness == .unavailable { triggerLoadTavernState(); return }
        displayCompileTask?.cancel()
        let snapshot = effectiveSession
        let presetID = effectiveActivePresetID
        let preset = activePresetVersion?.activePresetRegexRules ?? []
        let native = nativeDisplayRegex
        let values = branchVariables
        displayCompileTask = Task { @MainActor in
            defer { if !Task.isCancelled { displayCompileTask = nil } }
            guard !Task.isCancelled else { return }
            let result = await StoryTheaterDisplayRules.compile(native, for: snapshot,
                                                                preset: preset, variables: values)
            guard !Task.isCancelled, isViewActive, isRouteActive, session.id == snapshot.id,
                  effectiveActivePresetID == presetID else { return }
            let fingerprintChanged = displayRegexFingerprint != result.fingerprint
            if fingerprintChanged || displayReadiness != .ready {
                displayRegexPipeline = result.pipeline
                displayReadiness = .ready
            }
            guard fingerprintChanged else { return }
            displayRegexFingerprint = result.fingerprint
            refreshActionSuggestions()
            scheduleTurnRenderPrewarm()
        }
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
        switch request {
        case .messageVariables(let change):
            return await reviewInlineMessage(change)
        case .command(let command, let choice, let acknowledge):
            return await handleCardCommand(command, choice: choice, acknowledge: acknowledge)
        }
    }

    private func reviewInlineMessage(_ change: StoryInlineMessageChange) async -> String {
        let target = effectiveSession
        guard let service = model.service else { return "" }
        do {
            let saved = try await change.reviewAndSave(service: service) {
                guard isViewActive, isRouteActive, shareInlineChat, !isBusyWithTurn,
                      pendingDraft == nil, effectiveSession == target else { return nil }
                return change.original(in: turns, session: target)
            }
            return saved ? "ok" : ""
        } catch {
            guard !Task.isCancelled, isViewActive, isRouteActive, effectiveSession == target else { return "" }
            setSubmitBanner("卡片未能保存楼层变量，请核对这条消息的最新状态。")
            return ""
        }
    }

    private func handleCardCommand(_ command: StorySTscriptCommand, choice: StoryInlineDraftChoice?,
                                   acknowledge: Bool) async -> String {
        switch command {
        case .send(let text), .setInput(let text):
            guard !isBusyWithTurn, !text.isEmpty else { return "" }
            if let choice, case .setInput = command {
                guard choice.sessionID == session.id, pendingDraft == nil, !blocksDicePresentation,
                      !settingsPresentationHolder.store.ownsSheet,
                      actionDraftHolder.store.insertChoice(text, from: choice) else { return "" }
                clearBlockedSuggestion()
                // Reveal the editor without presenting another sheet or jumping the keyboard.
                isChromeVisible = true
                if isImmersiveReading {
                    isImmersiveReading = false
                    isImmersiveChromeVisible = false
                }
                return text
            }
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
            return await mutateBranchVariable(key: key, acknowledge: acknowledge) { _ in value }

        case .deleteVariable(let key):
            let receipt = await mutateBranchVariable(key: key, acknowledge: acknowledge) { _ in nil }
            return acknowledge ? receipt : ""

        case .deleteGlobalVariable(let key):
            let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedKey.isEmpty else { return "" }
            StoryGlobalVariablesStore.set(nil, forKey: trimmedKey)
            return acknowledge ? "ok" : ""

        case .getVariable(let key):
            return StoryBranchVariableAccessor.read(key, in: branchVariables) ?? ""

        case .getGlobalVariable(let key):
            return StoryGlobalVariablesStore.get(key) ?? ""

        case .setGlobalVariable(let key, let value):
            let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedKey.isEmpty else { return "" }
            StoryGlobalVariablesStore.set(value, forKey: trimmedKey)
            return acknowledge ? "ok" : value

        case .addVariable(let key, let delta):
            return await mutateBranchVariable(key: key) { StoryVariableAddition.value(delta).applying(to: $0) }

        case .incVariable(let key):
            return await mutateBranchVariable(key: key) { StoryVariableAddition.increment.applying(to: $0) }

        case .decVariable(let key):
            return await mutateBranchVariable(key: key) { StoryVariableAddition.decrement.applying(to: $0) }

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
            return StoryGlobalVariablesStore.apply(.value(delta), forKey: key)

        case .incGlobalVariable(let key):
            return StoryGlobalVariablesStore.apply(.increment, forKey: key)

        case .decGlobalVariable(let key):
            return StoryGlobalVariablesStore.apply(.decrement, forKey: key)

        case .setLorebook(let title, let content):
            guard let service = model.service else { return "" }
            let record = StoryWorldBookRecord(id: UUID().uuidString, sessionID: session.id, keywords: [title], content: content, groupName: "default")
            try? await service.saveStoryWorldBookEntry(record)
            return content

        case .setPresetEntryEnabled(let identifier, let enabled):
            let target = session.id
            guard let service = model.service, let preset = activePresetVersion,
                  effectiveActivePresetID == preset.summary.id,
                  let idx = preset.entries.firstIndex(where: { $0.identifier == identifier || $0.name == identifier }) else {
                return ""
            }
            // A command must not write an old panel's authorization or prompt pack back.
            if let saved = try? await service.updateStoryPresetEntryEnabled(
                presetID: preset.summary.id, identifier: preset.entries[idx].identifier, enabled: enabled),
               !Task.isCancelled, isViewActive, isRouteActive, session.id == target,
               effectiveActivePresetID == saved.summary.id {
                activePresetVersion = saved
                return enabled ? "true" : "false"
            }
            return ""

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

    private func mutateBranchVariable(
        key: String, acknowledge: Bool = false, transform: @Sendable (String?) -> String?
    ) async -> String {
        guard let service = model.service else { return "" }
        let id = session.id
        do {
            let merged = try await service.store.updateStoryVariables(sessionID: id) { values in
                let next = transform(StoryBranchVariableAccessor.read(key, in: values))
                try StoryBranchVariableAccessor.write(next, at: key, in: &values)
            }
            guard !Task.isCancelled, isViewActive, isRouteActive, session.id == id else { return "" }
            refreshDisplayVariables(for: id)
            await displayVariablesTask?.value
            return acknowledge ? "ok" : (StoryBranchVariableAccessor.read(key, in: merged) ?? "")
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
    let rendered: StoryCachedTurnRender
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

            if let thinking = rendered.thinkingSplit.thinking, !thinking.isEmpty {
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
            StoryTurnNarrationContentView(
                renderedNarration: rendered.proseNarration,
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
                precomputedSegments: rendered.segments,
                preparedPanels: rendered.panels,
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
    @State private var generatedOpening: String?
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
                generatedOpening = generated.trimmingCharacters(in: .whitespacesAndNewlines)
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
                if let generatedOpening, generatedOpening == normalized,
                   generatedOpening != initialOpening.trimmingCharacters(in: .whitespacesAndNewlines) {
                    StorySessionTheaterView.allowNewOpeningImages(updated)
                }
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
    let onSave: @MainActor (String, String) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var actionText: String
    @State private var narrationText: String
    @State private var isSaving = false
    @State private var saveError: String?
    @State private var undoCleanup: (prior: String, result: String)?

    init(
        appearance: LibraryAppearance,
        turn: StoryTurn,
        onSave: @escaping @MainActor (String, String) async throws -> Void
    ) {
        self.appearance = appearance
        self.turn = turn
        self.onSave = onSave
        _actionText = State(initialValue: turn.action)
        _narrationText = State(initialValue: turn.narration)
    }

    private var canSave: Bool {
        !isSaving && (turn.assistantText == nil || StoryTurn.acceptsMessageText(narrationText, replacing: turn.assistantText))
            && (turn.userText == nil || StoryTurn.acceptsMessageText(actionText, replacing: turn.userText))
    }

    var body: some View {
        NavigationStack {
            Form {
                if let saveError {
                    Text(saveError).foregroundStyle(appearance.sealAccent).font(.callout)
                        .accessibilityIdentifier("story.turn.edit.error")
                        .listRowBackground(appearance.surface)
                }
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
                        if let undo = undoCleanup, narrationText.utf8.elementsEqual(undo.result.utf8) {
                            Button("撤销清理") {
                                narrationText = undo.prior
                                undoCleanup = nil
                            }
                            .accessibilityIdentifier("story.turn.edit.undoCleanup")
                        } else if StoryProseControls.containsNoise(narrationText) {
                            Button("清理异常控制符") {
                                let cleaned = StoryProseControls.cleaned(narrationText)
                                undoCleanup = (narrationText, cleaned)
                                narrationText = cleaned
                            }
                            .accessibilityIdentifier("story.turn.edit.cleanup")
                            Text("只改这里的草稿。换行和可见文字会保留，保存前可以撤销。")
                                .font(.caption).foregroundStyle(appearance.secondary)
                        }
                    } header: {
                        Text(turn.isSystem ? "本地注释" : "第 \(turn.sequence) 幕 · \(turn.speakerName ?? "叙事正文")")
                            .foregroundStyle(appearance.secondary)
                }
                    .listRowBackground(appearance.surface)
                }
            }
            .disabled(isSaving)
            .scrollContentBackground(.hidden)
            .background(appearance.page.ignoresSafeArea())
            .tint(appearance.accent)
            .navigationTitle("编辑第 \(turn.sequence) 幕")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                        .foregroundStyle(appearance.secondary)
                        .disabled(isSaving)
                        .accessibilityIdentifier("story.turn.edit.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        guard canSave else { return }
                        isSaving = true
                        saveError = nil
                        Task { @MainActor in
                            defer { isSaving = false }
                            do {
                                try await onSave(actionText, narrationText)
                                dismiss()
                            } catch {
                                saveError = error as? StoryTurnError == .staleCount
                                    ? "这一幕已发生变化。编辑内容仍在，请先复制需要保留的文字，再返回核对。"
                                    : "这次没能保存。编辑内容仍在，可以重试或先复制。"
                            }
                        }
                    }
                    .foregroundStyle(appearance.accent)
                    .disabled(!canSave)
                    .accessibilityIdentifier("story.turn.edit.save")
                }
            }
        }
        .interactiveDismissDisabled(isSaving)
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
    let tail = StoryTheaterScroll()
    var settleTask: Task<Void, Never>?

    func cancelSettle() {
        settleTask?.cancel()
        settleTask = nil
    }
}

@MainActor
private struct StoryComposerJumpToEnd: View {
    @ObservedObject var scroll: StoryTheaterScroll
    let accent: Color
    let onTap: () -> Void

    var body: some View {
        if scroll.away {
            Button(action: onTap) {
                Label("回到底部", systemImage: "arrow.down.to.line")
                    .labelStyle(.iconOnly)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(accent)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(YuePressStyle())
            .accessibilityIdentifier("story.theater.jumpToBottom")
        }
    }
}

@MainActor
private struct StoryJumpToBottomButton: View {
    @ObservedObject var scroll: StoryTheaterScroll
    let shouldShow: Bool
    let style: StoryResolvedStyle
    let reduceMotion: Bool
    let onTap: () -> Void

    var body: some View {
        if shouldShow && scroll.away {
            Button(action: onTap) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.down")
                        .font(.caption.weight(.semibold))
                    Text("回到底部")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(style.accent)
                .padding(.horizontal, 11)
                .padding(.vertical, 7)
                .background(style.surface.opacity(0.94), in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(style.edge.opacity(0.55), lineWidth: 0.6)
                }
                .frame(minHeight: LibraryAppearance.minimumControlHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(YuePressStyle())
            .accessibilityLabel("回到底部")
            .accessibilityIdentifier("story.theater.jumpToBottom")
            .transition(reduceMotion ? .opacity : .scale(scale: 0.92).combined(with: .opacity))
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

/// Owns `StoryStreamingStore` without publishing changes to `StorySessionTheaterView`,
/// isolating SSE token streaming updates strictly to `StoryStreamingDraftCard`.
@MainActor
private final class StoryStreamingStoreHolder: ObservableObject {
    let store = StoryStreamingStore()
}

// MARK: - Lightweight Per-Turn Regex & Segment Render Cache

private struct StoryTurnRenderCacheKey: Hashable, Sendable {
    let turnID: UUID
    let speakerID: UUID?
    let narration: String
    let depth: Int?
    let messageDepth: Int?
    let playerText: String?
    let playerDepth: Int?
    let regexFingerprint: String
}

struct StorySmallBlock: Sendable {
    let prose: String
    let choices: [String]
    let tips: String?
}

struct StoryCachedTurnRender: Sendable {
    let displayedPlayerText: String?
    let thinkingSplit: StoryThinkingSplit
    let renderedNarration: String
    let smallBlock: StorySmallBlock
    let proseNarration: String
    let segments: [StoryProseSegment]
    let panels: [Int: StoryInlinePanelContent]

    // A display rule can turn literal options into a widget. Keep the
    // original alternatives available if that widget cannot be used.
    var actionSource: StorySmallBlock {
        guard smallBlock.choices.isEmpty, renderedNarration != thinkingSplit.prose else { return smallBlock }
        let original = StoryActionSuggestions.extractSmallBlock(from: thinkingSplit.prose)
        return StorySmallBlock(prose: original.prose, choices: original.choices, tips: original.tips)
    }
}

/// Caches per-turn CoT extraction, display regex output, `<small>` action block extraction,
/// and frontend HTML segmentation. Both sides of a turn can change independently.
/// Bounded at 300 entries to protect memory in ultra-long sessions without touching UI state.
@MainActor
final class StoryTurnRenderCache {
    private struct FoldedActionKey: Hashable {
        let turnID: UUID
        let userText: String?
        let depth: Int?
        let messageDepth: Int?
        let regexFingerprint: String
    }

    private static let maxEntries = 300
    private var storage: [StoryTurnRenderCacheKey: StoryCachedTurnRender] = [:]
    private var insertionOrder: [StoryTurnRenderCacheKey] = []
    private var foldedActionCache: [FoldedActionKey: String?] = [:]

    func cachedFoldedAction(
        turn: StoryTurn,
        depth: Int,
        visibleMessageDepth: Int?,
        usesDepth: Bool,
        regexFingerprint: String,
        compute: () -> String?
    ) -> String? {
        let key = FoldedActionKey(
            turnID: turn.id,
            userText: turn.userText,
            depth: usesDepth ? depth : nil,
            messageDepth: usesDepth ? visibleMessageDepth : nil,
            regexFingerprint: regexFingerprint
        )
        if let hit = foldedActionCache[key] { return hit }
        let computed = compute()
        if foldedActionCache.count >= Self.maxEntries {
            foldedActionCache.removeAll(keepingCapacity: true)
        }
        foldedActionCache[key] = computed
        return computed
    }

    private var generation = UUID()

    /// Both a visible row and speculative preparation must use the same
    /// speaker, depth and display rules. No view or storage handle crosses actors.
    struct Input: Sendable {
        let turnID: UUID
        let narration: String
        let depth: Int
        let messageDepth: Int?
        let playerText: String?
        let playerDepth: Int?
        let pipeline: StoryRegexPipeline
        let regexFingerprint: String

        static func opening(sessionID: UUID, text: String, turns: [StoryTurn], pipeline: StoryRegexPipeline,
                            fingerprint: String) -> Self {
            let depth = pipeline.hasDisplayDepthFilter ? StoryTavernChatProjection.lastMessageID(in: turns) + 1 : nil
            return .init(turnID: sessionID, narration: text, depth: turns.count, messageDepth: depth,
                         playerText: nil, playerDepth: nil, pipeline: pipeline.forOpening,
                         regexFingerprint: "opening:" + fingerprint)
        }

        fileprivate var key: StoryTurnRenderCacheKey {
            let usesDepth = pipeline.hasDisplayDepthFilter
            return StoryTurnRenderCacheKey(
                turnID: turnID, speakerID: pipeline.historicalSpeakerID, narration: narration,
                depth: usesDepth ? depth : nil, messageDepth: usesDepth ? messageDepth : nil,
                playerText: playerText, playerDepth: usesDepth ? playerDepth : nil,
                regexFingerprint: regexFingerprint
            )
        }
    }

    func cached(_ input: Input) -> StoryCachedTurnRender? { storage[input.key] }

    func render(_ input: Input) -> StoryCachedTurnRender {
        let key = input.key
        if let cached = storage[key] { return cached }
        let computed = Self.compute(input)
        store(computed, for: key)
        return computed
    }

    func prewarm(_ input: Input) async {
        let key = input.key
        guard !Task.isCancelled, storage[key] == nil else { return }
        let current = generation
        guard let prepared = await Self.prepare(input), !Task.isCancelled,
              current == generation, storage[key] == nil else { return }
        store(prepared, for: key)
    }

    // Nonisolated async performs the CPU work on the generic executor (Swift 6.0).
    // The caller keeps cancellation and only prepares one speculative row at a time.
    private nonisolated static func prepare(_ input: Input) async -> StoryCachedTurnRender? {
        guard !Task.isCancelled else { return nil }
        return compute(input)
    }

    private nonisolated static func compute(_ input: Input) -> StoryCachedTurnRender {
        let pipeline = input.pipeline, narration = input.narration, depth = input.depth
        let messageDepth = input.messageDepth, playerText = input.playerText, playerDepth = input.playerDepth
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
        var segments: [StoryProseSegment] = []
        var panels: [Int: StoryInlinePanelContent] = [:]
        for segment in StoryFrontendBlockParser.split(proseNarration) {
            if case .html(let htmlFragment) = segment {
                let panel = StoryInlinePanelContent(htmlFragment)
                guard panel.isVisible || (!panel.prompts.isEmpty &&
                    !StoryTurnNarrationContentView.isBlankHTMLFragment(htmlFragment)) else { continue }
                panels[segments.count] = panel
            } else if case .inlineHTML(let source, let fallback) = segment {
                panels[segments.count] = StoryInlinePanelContent(source, inlineFallback: fallback)
            }
            segments.append(segment)
        }
        return StoryCachedTurnRender(
            displayedPlayerText: playerText.map { pipeline.displayAction($0, depth: depth, visibleMessageDepth: playerDepth) },
            thinkingSplit: thinkingSplit,
            renderedNarration: renderedNarration,
            smallBlock: smallBlock,
            proseNarration: proseNarration,
            segments: segments,
            panels: panels
        )
    }

    private func store(_ computed: StoryCachedTurnRender, for key: StoryTurnRenderCacheKey) {
        storage[key] = computed
        insertionOrder.append(key)
        if storage.count > Self.maxEntries {
            evictOldEntries()
        }
    }

    func clear() {
        generation = UUID()
        storage.removeAll(keepingCapacity: false)
        insertionOrder.removeAll(keepingCapacity: false)
        foldedActionCache.removeAll(keepingCapacity: false)
    }

    private func evictOldEntries() {
        let targetCount = Self.maxEntries / 2
        while storage.count > targetCount, !insertionOrder.isEmpty {
            let oldest = insertionOrder.removeFirst()
            storage.removeValue(forKey: oldest)
        }
    }
}

/// Cache reads never publish changes. All inline panels share one snapshot of
/// the global variables instead of re-reading defaults per row and per layout.
@MainActor
private final class StoryTurnRenderCacheHolder: ObservableObject {
    let cache = StoryTurnRenderCache()
    let inlineChat = StoryInlineChatCache()
    @Published private(set) var inlineGlobals = StoryGlobalVariablesStore.load()

    func refreshGlobals() {
        let latest = StoryGlobalVariablesStore.load()
        if latest != inlineGlobals { inlineGlobals = latest }
    }
}

@MainActor
private struct StoryTurnProgressStrip: View {
    @ObservedObject var status: StoryStreamingStatusStore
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
        if generating { return status.hasPreview ? "写作中" : "等待首字" }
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
                .accessibilityIdentifier("story.theater.progressStrip")
                if generating {
                    if let start = status.startedAt {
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
    var isReplacement = false
    var preparing = false

    var body: some View {
        let preview = preparing ? nil : store.preview
        return VStack(alignment: .leading, spacing: 12) {
            if !isReplacement && !store.actionText.isEmpty {
                streamingActionBlock(text: store.actionText, subtitle: "\(roleName) · 落笔中")
            }

            VStack(alignment: .leading, spacing: 12) {
                if let preview, preview.isStreamingThinking || preview.thinking != nil {
                    StoryThinkingChainCard(
                        thinking: preview.thinking ?? "",
                        isStreaming: preview.isStreamingThinking,
                        defaultExpanded: showThinkingChain,
                        style: style,
                        toggleAccessibilityID: "story.streaming.thinking"
                    )
                }

                if preview == nil {
                    Text(preparing ? "正在准备重新生成…" :
                         (isReplacement ? "正在等新回复，取消后会恢复上一版。" : "正在等待远端模型返回首个片段…"))
                        .font(style.proseFont)
                        .foregroundStyle(style.secondary)
                        .accessibilityIdentifier("story.streaming.text")
                } else if let streamed = preview?.formatted {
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
                } else {
                    Text(preview?.isStreamingThinking == true ? "正在构思剧情，思考完成后开始续写正文…" : "正在整理叙事片段…")
                        .font(style.proseFont)
                        .foregroundStyle(style.secondary)
                        .accessibilityIdentifier("story.streaming.text")
                }
            }
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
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

extension StoryTurn {
    // (session, sequence) is unique. The session scopes the stack. Swiping
    // replaces the reply UUID for stale-write protection, not the act's slot.
    struct TheaterRowID: Hashable { let sequence: Int }
    var theaterRowID: TheaterRowID { TheaterRowID(sequence: sequence) }
}

/// Array.enumerated() lacks random access in this toolchain. Preserve the
/// actual index and stable ID without copying every message on each update.
struct StoryIndexedTurns: RandomAccessCollection {
    let turns: [StoryTurn]
    // The last two acts share the existing bottom restoration anchor.
    // Earlier acts stay lazy, including when the reader expands all history.
    var history: Slice<Self> { dropLast(2) }
    var tail: Slice<Self> { suffix(2) }
    /// Keep all recent unfolded turns measured in an eager VStack and place only the
    /// folded historical prefix inside `LazyVStack`, so multi-thousand-character acts
    /// above the viewport never revert to small lazy height estimates while scrolling.
    func splitForLayout(foldedPrefixCount: Int) -> (lazy: Slice<Self>, measured: Slice<Self>) {
        let split = Swift.max(0, Swift.min(foldedPrefixCount, Swift.max(0, count - 2)))
        return (prefix(split), dropFirst(split))
    }
    var startIndex: Int { turns.startIndex }
    var endIndex: Int { turns.endIndex }
    subscript(index: Int) -> (offset: Int, element: StoryTurn) { (index, turns[index]) }
}

@MainActor private struct StoryTheaterTurnsSectionView<Header: View, Footer: View, Row: View>: View {
    let turns: [StoryTurn], appearance: LibraryAppearance
    @ViewBuilder let header: (Bool) -> Header
    @ViewBuilder let footer: () -> Footer
    let onRowAppear: (StoryTurn) -> Void
    let onWillMutateLayout: () -> Void
    let allowReview: Bool
    let review: (StoryTurn, StoryTurnReview.Intent) -> Void
    let foldedAction: (StoryTurn) -> String?
    @ViewBuilder let row: (StoryTurn) -> Row
    @AppStorage(StoryTurnFoldPolicy.storageKey) private var foldRecentLimit = StoryTurnFoldPolicy.defaultLimit
    @Binding private var manuallyExpandedTurnIDs: Set<UUID>
    @Binding private var manuallyExpandedPrologue: Bool
    @State private var showAllOlderFolded = false

    init(turns: [StoryTurn], appearance: LibraryAppearance,
         expanded: Binding<Set<UUID>>, prologueExpanded: Binding<Bool>,
         @ViewBuilder header: @escaping (Bool) -> Header,
         @ViewBuilder footer: @escaping () -> Footer,
         onRowAppear: @escaping (StoryTurn) -> Void,
         onWillMutateLayout: @escaping () -> Void = {},
         allowReview: Bool, review: @escaping (StoryTurn, StoryTurnReview.Intent) -> Void,
         foldedAction: @escaping (StoryTurn) -> String?, @ViewBuilder row: @escaping (StoryTurn) -> Row) {
        self.turns = turns; self.appearance = appearance; self.onRowAppear = onRowAppear; self.row = row
        self.header = header
        self.footer = footer
        self.onWillMutateLayout = onWillMutateLayout
        self.allowReview = allowReview
        self.review = review
        self.foldedAction = foldedAction
        self._manuallyExpandedTurnIDs = expanded
        self._manuallyExpandedPrologue = prologueExpanded
    }

    private func foldedRow(_ turn: StoryTurn) -> some View {
        HStack(spacing: 4) {
            Button {
                onWillMutateLayout()
                manuallyExpandedTurnIDs.insert(turn.id)
            } label: {
                HStack {
                    Text("第 \(turn.sequence) 幕").font(.caption.weight(.semibold))
                    if let text = foldedAction(turn) { Text(text).font(.subheadline).lineLimit(1) }
                    Spacer()
                    Image(systemName: "chevron.down")
                }
                .padding(12)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("展开本幕正文与前端")
            .accessibilityIdentifier("story.turn.expand.\(turn.sequence)")
            Menu {
                Button { review(turn, .resume) } label: { Label("回到此幕继续", systemImage: "arrow.triangle.branch") }
                Button { review(turn, .remove) } label: { Label("删除此幕", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
            }
            .disabled(!allowReview)
            .accessibilityLabel("第 \(turn.sequence) 幕操作")
            .accessibilityIdentifier("story.turn.reviewFolded.\(turn.sequence)")
        }
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 12))
    }

    private func act(_ turn: StoryTurn, folded: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // New reply IDs reset the answer's web views and work. Its place
            // in the timeline stays stable through a candidate change.
            if folded { foldedRow(turn).id(turn.id) }
            else { row(turn).id(turn.id) }
        }
    }

    var body: some View {
        let limit = StoryTurnFoldPolicy.normalizedLimit(foldRecentLimit)
        let oldCount = limit == 0 ? 0 : max(0, turns.count - limit)
        let prologueFolded = StoryTurnFoldPolicy.shouldFoldPrologue(
            totalTurnsCount: turns.count,
            keepRecentCount: limit,
            isManuallyExpanded: manuallyExpandedPrologue
        )
        // Render the entire timeline in a pure eager VStack (ZERO LazyVStack inside the theater
        // ScrollView!) so iOS 16 HostingScrollView never activates its broken lazy-anchor origin
        // preservation that teleports readers back to the first unfolded act while idle.
        // For ultra-long histories (>40 folded rows), tuck the oldest folded rows behind a simple
        // disclosure bar instead of re-introducing LazyVStack.
        let maxVisibleFoldedRows = 40
        let hasExpandedInOlderSlice = oldCount > maxVisibleFoldedRows && turns.prefix(oldCount - maxVisibleFoldedRows)
            .contains { manuallyExpandedTurnIDs.contains($0.id) }
        let hiddenOlderCount = (!showAllOlderFolded && !hasExpandedInOlderSlice && oldCount > maxVisibleFoldedRows)
            ? (oldCount - maxVisibleFoldedRows) : 0
        let rows = StoryIndexedTurns(turns: turns)
        let visibleStartIndex = hiddenOlderCount
        VStack(alignment: .leading, spacing: 20) {
            header(prologueFolded)
            if oldCount > 0 {
                let expanded = turns.prefix(oldCount).reduce(0) { $0 + (manuallyExpandedTurnIDs.contains($1.id) ? 1 : 0) }
                let allExpanded = expanded == oldCount && !prologueFolded
                let anyExpanded = expanded > 0 || manuallyExpandedPrologue
                VStack(alignment: .leading, spacing: 6) {
                    Text("已折叠 \(oldCount - expanded) 幕\(prologueFolded ? "与序幕" : "") · 自动保留最近 \(limit) 幕展开")
                    HStack {
                        Button("全部展开") {
                            onWillMutateLayout()
                            showAllOlderFolded = true
                            manuallyExpandedPrologue = true
                            manuallyExpandedTurnIDs = Set(turns.prefix(oldCount).map(\.id))
                        }.disabled(allExpanded)
                        Button("恢复折叠") {
                            onWillMutateLayout()
                            showAllOlderFolded = false
                            manuallyExpandedPrologue = false
                            manuallyExpandedTurnIDs.removeAll()
                        }.disabled(!anyExpanded && !showAllOlderFolded)
                    }.buttonStyle(.bordered)
                }.font(.footnote).foregroundStyle(appearance.secondary)
            }
            if hiddenOlderCount > 0 {
                Button {
                    onWillMutateLayout()
                    showAllOlderFolded = true
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.caption.weight(.semibold))
                        Text("更早的 \(hiddenOlderCount) 幕已收纳 · 点击展开目录")
                            .font(.caption.weight(.semibold))
                        Spacer()
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(appearance.secondary)
                    .padding(12)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .background(appearance.surface, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }
            ForEach(rows.dropFirst(visibleStartIndex), id: \.element.theaterRowID) { index, turn in
                act(turn, folded: StoryTurnFoldPolicy.shouldFold(
                    turnPosition: index, totalCount: turns.count, keepRecentCount: limit,
                    isManuallyExpanded: manuallyExpandedTurnIDs.contains(turn.id)))
            }
            footer().id("story.theater.bottom")
        }
        .onChange(of: foldRecentLimit) { _ in
            onWillMutateLayout()
            showAllOlderFolded = false
            manuallyExpandedTurnIDs.removeAll()
            manuallyExpandedPrologue = false
        }
    }
}

/// Swift 6.0 nonisolated async functions leave the UI executor. Compile imported
/// patterns and hash their expanded replacements using only immutable inputs.
enum StoryTheaterDisplayRules {
    static func native(_ records: [StoryRegexRecord]) async -> StoryRegexPipeline {
        StoryRegexPipeline(records.compactMap { record in
            guard !Task.isCancelled else { return nil }
            return try? StoryRegexPipeline.Rule(
                record.stage, pattern: record.pattern, replacement: record.replacement,
                order: record.priority, enabled: record.enabled, name: record.name
            )
        })
    }

    static func compile(
        _ nativeDisplayRegex: StoryRegexPipeline, for effectiveSession: StorySession,
        preset: [StoryRegexRule], variables: [String: String]
    ) async -> (pipeline: StoryRegexPipeline, fingerprint: String) {
        let next = nativeDisplayRegex.addingDisplayRules(for: effectiveSession,
            preset: preset, variables: variables, globalVariables: StoryGlobalVariablesStore.load())
        return (next, next.cacheFingerprint)
    }
}
