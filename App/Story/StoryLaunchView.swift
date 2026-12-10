import Foundation
import ReaderDomain
import SwiftUI

/// Local story launch and resume flow under Explore -> AI Story.
/// Reuses `LibraryViewModel` book catalog & import pipeline; never invokes remote AI models.
@MainActor
struct StoryLaunchView: View {
    private enum Route: Equatable {
        case hub
        case setup
        case session(StorySession)
    }
    private enum SetupStep: Int, CaseIterable {
        case bookAndRole = 0
        case questionnaire = 1
        case opening = 2

        var title: String {
            switch self {
            case .bookAndRole: return "选书与角色"
            case .questionnaire: return "角色提问"
            case .opening: return "专属开场"
            }
        }
    }

    private enum FocusField: Hashable {
        case roleName
        case identity
        case personality
        case background
        case entryHook
        case premise
        case customOpening
    }

    @ObservedObject var model: LibraryViewModel
    let appearance: LibraryAppearance
    var isRouteActive: Bool = true
    var preselectedBookID: String? = nil

    @State private var route: Route = .hub
    @State private var consumedPreselectedBookID: String?
    @State private var sessions: [StorySession] = []
    @State private var isLoadingSessions = false
    @State private var hasLoadedSessions = false
    @State private var loadErrorMessage: String?

    @State private var selectedBookID: String?
    @State private var roleKind: StoryRoleKind = .canon
    @State private var roleName: String = ""
    @State private var profileGender: String = ""
    @State private var profileAge: String = ""
    @State private var profileRace: String = ""
    @State private var profileOrigin: String = ""
    @State private var profileAppearanceNote: String = ""
    @State private var profileInitialRelationship: String = ""
    @State private var profileDifficulty: StoryCharacterDifficulty = .normal
    @State private var profileAttributes: StoryCharacterAttributes = StoryCharacterDifficulty.normal.defaultAttributes
    @State private var pickedTraits: [StoryCharacterTrait] = []
    @State private var rolledTraits: [StoryCharacterTrait] = []
    @State private var pickedKeepsakes: [StoryCharacterKeepsake] = []
    @State private var rolledKeepsakes: [StoryCharacterKeepsake] = []
    @State private var rollTicketsSpent: Int = 0
    @State private var misfortuneCompensation: Int = 0
    @State private var personalityCompass: StoryPersonalityCompass = StoryPersonalityCompass()
    @State private var openingCompanion: StoryOpeningCompanion = StoryOpeningCompanion()
    @State private var selectedRealm: StoryCharacterRealmOption? = nil
    @State private var worldDeconstruction: StoryWorldDeconstructionResult? = nil
    @State private var isDeconstructingWorld = false
    @State private var deconstructionError: String? = nil
    @State private var deconstructionTask: Task<Void, Never>? = nil
    @State private var deconstructedBookID: String? = nil
    @State private var activeDeconstructionBookID: String? = nil
    @State private var wizardPage: StorySetupWizardPage = .bookAndIdentity
    @State private var wizardTransitionForward = true
    @State private var isOpeningPreviewExpanded = false
    @State private var profileIdentity: String = ""
    @State private var profilePersonality: String = ""
    @State private var profileBackground: String = ""
    @State private var profileEntryHook: String = ""
    @State private var savedCardTemplates: [StoryCharacterCardTemplate] = []
    @State private var isPresentingCardTemplatePicker = false
    @State private var premise: String = ""
    @AppStorage("story.globalPresetID") private var globalPresetID = ""
    @State private var setupStep: SetupStep = .bookAndRole
    @State private var aiQuestions: [StoryImmersiveOpeningGenerator.Question] = StoryImmersiveOpeningGenerator.foundationOfflineQuestions(for: .general, roleKind: .canon, roleName: "")
    @State private var aiAnswers: [String] = Array(repeating: "", count: 4)
    @State private var currentQuestionIndex: Int = 0
    @State private var isGeneratingQuestions = false
    @State private var questionStatusMessage: String?
    @State private var activeQuestionsRequestID: UUID?
    @State private var questionsTask: Task<Void, Never>?
    @State private var customOpeningText: String = ""
    @State private var isGeneratingOpening = false
    @State private var openingGenerationError: String?
    @State private var openingStatusMessage: String?
    @State private var activeOpeningRequestID: UUID?
    @State private var openingTask: Task<Void, Never>?
    @State private var modelConfig: StoryModelConfiguration?
    @State private var summaryModelName: String?
    @State private var onboardingModelName: String?
    @State private var imageModelName: String?
    @State private var isPresentingConfigCenter = false
    @State private var isPresentingModelConfig = false
    @State private var isStartingStory = false
    @State private var startErrorMessage: String?
    @State private var importStatusBanner: String?
    @State private var pendingDeleteSession: StorySession?
    @State private var deletingSessionID: UUID?
    @State private var deleteErrorMessage: String?

    @State private var pendingImportTicket: UUID?
    @State private var isViewActive = false
    @State private var loadGeneration = UUID()
    @State private var loadTask: Task<Void, Never>?
    @State private var activeStartRequestID: UUID?
    @State private var startTask: Task<Void, Never>?
    @State private var activeDeleteRequestID: UUID?
    @State private var deleteTask: Task<Void, Never>?
    @State private var hubAtmospherePulse = 0
    @State private var sessionNavigationRecipe: StoryVisualRecipe?

    @FocusState private var focusedField: FocusField?
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var selectedBook: LibraryBook? {
        guard let selectedBookID else { return nil }
        return model.books.first { $0.id == selectedBookID }
    }

    private var trimmedRoleName: String {
        roleName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedGender: String {
        profileGender.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedAge: String {
        profileAge.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedIdentity: String {
        profileIdentity.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedPersonality: String {
        profilePersonality.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedBackground: String {
        profileBackground.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedEntryHook: String {
        profileEntryHook.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedPremise: String {
        premise.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedCustomOpening: String {
        customOpeningText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var currentBuildLedger: StoryCharacterBuildLedger {
        StoryCharacterBuildLedger.compute(
            difficulty: profileDifficulty,
            attributes: profileAttributes,
            pickedTraits: pickedTraits,
            rolledTraits: rolledTraits,
            pickedKeepsakes: pickedKeepsakes,
            rolledKeepsakes: rolledKeepsakes,
            rollTicketsSpent: rollTicketsSpent,
            misfortuneCompensation: misfortuneCompensation,
            realmSpent: selectedRealm?.cost ?? 0
        )
    }

    private var composedProfile: StoryCharacterProfile? {
        let profile = StoryCharacterProfile(
            gender: trimmedGender,
            age: trimmedAge,
            attributes: profileAttributes,
            identity: trimmedIdentity,
            personality: trimmedPersonality,
            background: trimmedBackground,
            entryHook: trimmedEntryHook,
            worldGenre: worldDeconstruction?.worldGenre.rawValue ?? "",
            race: profileRace.trimmingCharacters(in: .whitespacesAndNewlines),
            origin: profileOrigin.trimmingCharacters(in: .whitespacesAndNewlines),
            appearanceNote: profileAppearanceNote.trimmingCharacters(in: .whitespacesAndNewlines),
            initialRelationship: profileInitialRelationship.trimmingCharacters(in: .whitespacesAndNewlines),
            difficulty: profileDifficulty,
            pickedTraits: pickedTraits,
            rolledTraits: rolledTraits,
            pickedKeepsakes: pickedKeepsakes,
            rolledKeepsakes: rolledKeepsakes,
            rollTicketsSpent: rollTicketsSpent,
            misfortuneCompensation: misfortuneCompensation,
            personalityCompass: personalityCompass,
            companion: openingCompanion.enabled ? openingCompanion : nil,
            realm: selectedRealm
        )
        return profile
    }

    private var composedPremiseSummary: String {
        var parts: [String] = []
        if !trimmedGender.isEmpty { parts.append("性别：\(trimmedGender)") }
        if !trimmedAge.isEmpty { parts.append("年龄：\(trimmedAge)") }
        if !trimmedIdentity.isEmpty { parts.append("身份：\(trimmedIdentity)") }
        if !trimmedPersonality.isEmpty { parts.append("性格：\(trimmedPersonality)") }
        if !trimmedBackground.isEmpty { parts.append("来历：\(trimmedBackground)") }
        if !trimmedEntryHook.isEmpty { parts.append("入场：\(trimmedEntryHook)") }
        if !trimmedPremise.isEmpty { parts.append(trimmedPremise) }
        return parts.joined(separator: "；")
    }

    private var filledProfileFieldCount: Int {
        [trimmedGender, trimmedAge, trimmedIdentity, trimmedPersonality, trimmedBackground, trimmedEntryHook]
            .filter { !$0.isEmpty }
            .count
    }

    private var isRoleInputValid: Bool {
        !trimmedRoleName.isEmpty
    }

    private var canTriggerImport: Bool {
        isRouteActive && model.canBeginFileSelection && !isStartingStory && !isGeneratingOpening
    }

    private var canGenerateOpening: Bool {
        isRouteActive && model.service != nil && selectedBook != nil
            && isRoleInputValid && !isStartingStory && !isGeneratingOpening
            && !model.importing && !model.deletingBook
    }

    private var canSubmitStory: Bool {
        isRouteActive && model.service != nil && selectedBook != nil
            && isRoleInputValid && !isStartingStory && !isGeneratingOpening
            && !model.importing && !model.deletingBook && model.canPresentLibraryFeedback
    }

    private var navigationTitleText: String {
        switch route {
        case .hub:
            return "AI 故事"
        case .setup:
            return "新建故事"
        case .session:
            return "故事剧场"
        }
    }
    private var isSessionRoute: Bool {
        if case .session = route { return true }
        return false
    }

    private var isSetupRoute: Bool {
        route == .setup
    }

    private var canAdvanceFromPage1: Bool {
        selectedBook != nil && !trimmedRoleName.isEmpty && !model.importing
    }

    private var isHubAtmospherePaused: Bool {
        !isViewActive
            || !isRouteActive
            || isPresentingConfigCenter
            || isPresentingModelConfig
            || isPresentingCardTemplatePicker
            || pendingDeleteSession != nil
    }

    private var wizardBottomHint: String? {
        switch wizardPage {
        case .bookAndIdentity:
            if model.importing {
                return "正在导入书籍，请等待导入完成。"
            }
            if selectedBook == nil {
                return "请先选择一本小说，或点击「导入新书」。"
            }
            if trimmedRoleName.isEmpty {
                return "请填写角色名后再进入下一步。"
            }
            return nil
        case .personality, .raceAndOrigin:
            return nil
        case .buildAndLaunch:
            return setupSubmitHint
        }
    }

    private var activeTheaterStyle: StoryResolvedStyle? {
        guard case .session(let active) = route else { return nil }
        let recipe = sessionNavigationRecipe
            ?? StoryTheaterRecipeStore.load(sessionID: active.id)
            ?? StoryResolvedStyle.celestialDefaultRecipe
        return StoryResolvedStyle.resolve(recipe: recipe, base: appearance)
    }

    private var navigationBarBackgroundColor: Color {
        if let theaterStyle = activeTheaterStyle {
            return theaterStyle.pageBackground
        }
        return appearance.page
    }

    private var navigationBarColorScheme: ColorScheme {
        if let theaterStyle = activeTheaterStyle {
            return theaterStyle.isDark ? .dark : .light
        }
        return appearance.controlColorScheme
    }

    private var navigationLeadingAccent: Color {
        if let theaterStyle = activeTheaterStyle {
            return theaterStyle.accent
        }
        return appearance.accent
    }

    var body: some View {
        ZStack {
            (activeTheaterStyle?.pageBackground ?? appearance.page).ignoresSafeArea()

            if case .session = route {
                EmptyView()
            } else {
                StoryAtmosphereCanvas(
                    appearance: appearance,
                    pulseToken: hubAtmospherePulse,
                    isPaused: isHubAtmospherePaused
                )
                .ignoresSafeArea()
            }

            Group {
                switch route {
                case .hub:
                    hubContent
                case .setup:
                    setupContent
                case .session(let activeSession):
                    sessionContent(activeSession)
                }
            }
            .transition(reduceMotion ? .opacity : .asymmetric(
                insertion: .opacity.combined(with: .scale(scale: 0.985)),
                removal: .opacity
            ))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(activeTheaterStyle?.foreground ?? appearance.foreground)
        .tint(activeTheaterStyle?.accent ?? appearance.accent)
        .navigationTitle(navigationTitleText)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(route != .hub)
        .toolbar((isSessionRoute || isSetupRoute) ? .hidden : .visible, for: .navigationBar)
        .toolbarBackground(navigationBarBackgroundColor, for: .navigationBar)
        .toolbarBackground((isSessionRoute || isSetupRoute) ? .hidden : .visible, for: .navigationBar)
        .toolbarColorScheme(navigationBarColorScheme, for: .navigationBar)
        .toolbar {
            if route == .hub {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        isPresentingConfigCenter = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "gearshape")
                                .font(.caption.weight(.semibold))
                                .accessibilityHidden(true)
                            Text("配置")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(appearance.accent)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 32)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(AppControlButtonStyle(
                        foreground: appearance.accent,
                        surface: appearance.accentSoft.opacity(0.85),
                        cornerRadius: 10
                    ))
                    .accessibilityLabel("打开故事配置中心")
                    .accessibilityIdentifier("story.config.open")
                }
            }
        }
        .sheet(isPresented: $isPresentingConfigCenter, onDismiss: {
            refreshHubRoleStatus()
        }) {
            StoryConfigCenterView(
                model: model,
                appearance: appearance,
                onModelConfigUpdated: { updated in
                    modelConfig = updated
                },
                onSessionCreated: { created in
                    isPresentingConfigCenter = false
                    sessions.removeAll { $0.id == created.id }
                    sessions.insert(created, at: 0)
                    hasLoadedSessions = true
                    loadErrorMessage = nil
                    sessionNavigationRecipe = StoryTheaterRecipeStore.load(sessionID: created.id)
                        ?? StoryResolvedStyle.celestialDefaultRecipe
                    route = .session(created)
                }
            )
        }
        .sheet(isPresented: $isPresentingModelConfig) {
            StoryModelConfigSheet(appearance: appearance) { updated in
                modelConfig = updated
            }
        }
        .sheet(isPresented: $isPresentingCardTemplatePicker) {
            StoryCharacterCardTemplatePickerSheet(
                appearance: appearance,
                templates: savedCardTemplates,
                onSelect: { template in
                    applyCardTemplateInSetup(template)
                    isPresentingCardTemplatePicker = false
                },
                onDelete: { id in
                    try? StoryCharacterCardStore.delete(id: id)
                    savedCardTemplates = (try? StoryCharacterCardStore.load()) ?? []
                }
            )
        }
        .confirmationDialog(
            "删除这段故事？",
            isPresented: Binding(
                get: { pendingDeleteSession != nil },
                set: { presented in
                    if !presented { pendingDeleteSession = nil }
                }
            ),
            titleVisibility: .visible,
            presenting: pendingDeleteSession
        ) { target in
            Button("删除故事与全部回合", role: .destructive) {
                confirmDeleteSession(target)
            }
            .accessibilityIdentifier("story.delete.confirm")
            Button("取消", role: .cancel) {
                pendingDeleteSession = nil
            }
            .accessibilityIdentifier("story.delete.cancel")
        } message: { target in
            let forkSuffix = StorySessionTheaterView.forkBadgeLabel(for: target.forkSequence).map { " · \($0)" } ?? ""
            Text("《\(target.bookTitle)》 · \(Self.roleKindTitle(target.roleKind))「\(target.roleName)」\(forkSuffix)\n创建时间：\(target.createdAt.formatted(date: .numeric, time: .shortened))\n\n将永久删除这段故事及其中所有已保存回合，不会删除书架中的原书或阅读书签。")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("story.screen")
        .onAppear {
            isViewActive = true
            refreshHubRoleStatus()
            handleStoryImport(model.lastStoryImport)
            applyPreselectedBookIfNeeded()
        }
        .task {
            isViewActive = true
            await loadSessions()
        }
        .onDisappear {
            handleDisappear()
        }
        .onChange(of: isRouteActive) { active in
            if !active {
                tearDownAllAsyncWork(clearPendingImport: true)
            }
        }
        .onChange(of: model.service != nil) { available in
            if available && isRouteActive && isViewActive && !hasLoadedSessions {
                triggerReloadSessions()
            }
        }
        .onChange(of: model.books) { currentBooks in
            if let selectedBookID, !currentBooks.contains(where: { $0.id == selectedBookID }) {
                self.selectedBookID = nil
            }
        }
        .onChange(of: model.lastStoryImport) { event in
            handleStoryImport(event)
        }
        .onChange(of: model.importDiagnostics) { diagnostics in
            clearPendingImportIfTerminated(diagnostics)
        }
        .onChange(of: preselectedBookID) { _ in
            applyPreselectedBookIfNeeded()
        }
        .onChange(of: selectedBookID) { newBookID in
            guard route == .setup else { return }
            guard let newBookID else {
                deconstructionTask?.cancel()
                deconstructionTask = nil
                isDeconstructingWorld = false
                activeDeconstructionBookID = nil
                worldDeconstruction = nil
                deconstructedBookID = nil
                deconstructionError = nil
                return
            }
            if deconstructedBookID != newBookID {
                worldDeconstruction = nil
                deconstructionError = nil
                selectedRealm = nil
            }
            triggerWorldDeconstruction(forceRefresh: false)
        }
    }

    // MARK: - Hub View

    private var hubContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                hubHeader

                if model.service == nil {
                    serviceUnavailableCard
                } else if isLoadingSessions && sessions.isEmpty {
                    loadingCard
                } else {
                    if let loadErrorMessage {
                        loadErrorCard(message: loadErrorMessage)
                    }

                    if let deleteErrorMessage {
                        deleteErrorBanner(message: deleteErrorMessage)
                    }

                    if sessions.isEmpty && loadErrorMessage == nil {
                        emptySessionsCard
                    } else if !sessions.isEmpty {
                        newStoryActionRow
                        sessionsSection
                    } else {
                        newStoryActionRow
                    }
                }
            }
            .padding(.horizontal, LibraryAppearance.horizontalInset)
            .padding(.top, 12)
            .padding(.bottom, 28)
        }
    }

    private func refreshHubRoleStatus() {
        modelConfig = try? StoryModelVault.load()
        summaryModelName = (try? StoryModelVault.loadSummaryConfiguration())?.model.trimmingCharacters(in: .whitespacesAndNewlines)
        if summaryModelName?.isEmpty == true { summaryModelName = nil }
        onboardingModelName = (try? StoryModelVault.loadOnboardingConfiguration())?.model.trimmingCharacters(in: .whitespacesAndNewlines)
        if onboardingModelName?.isEmpty == true { onboardingModelName = nil }
        imageModelName = (try? StoryImageModelVault.load())?.model.trimmingCharacters(in: .whitespacesAndNewlines)
        if imageModelName?.isEmpty == true { imageModelName = nil }
    }

    private var hubHeader: some View {
        let hasPreset = !globalPresetID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("书境演义")
                    .font(.caption2.weight(.semibold))
                    .tracking(1.2)
                    .foregroundStyle(appearance.accent)
                Text("从书架开启 AI 故事")
                    .font(AppVisualStyle.sectionTitleFont)
                    .foregroundStyle(appearance.foreground)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
            }

            Button {
                isPresentingConfigCenter = true
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "dial.medium")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(appearance.accent)
                            .accessibilityHidden(true)
                        Text("模型与预设状态")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(appearance.foreground)
                        Spacer(minLength: 4)
                        Text("配置中心")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(appearance.accent)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(appearance.accent.opacity(0.75))
                            .accessibilityHidden(true)
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            hubStatusPill(
                                title: "主对话",
                                value: modelConfig?.model ?? "未配置",
                                isReady: modelConfig != nil
                            )
                            hubStatusPill(
                                title: "摘要",
                                value: summaryModelName ?? "跟主对话",
                                isReady: summaryModelName != nil
                            )
                            hubStatusPill(
                                title: "问答",
                                value: onboardingModelName ?? (summaryModelName != nil ? "跟摘要" : "跟主对话"),
                                isReady: onboardingModelName != nil
                            )
                            hubStatusPill(
                                title: "生图",
                                value: imageModelName ?? "未配置",
                                isReady: imageModelName != nil
                            )
                            hubStatusPill(
                                title: "预设",
                                value: hasPreset ? "已启用" : "未启用",
                                isReady: hasPreset
                            )
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(appearance.surface.opacity(0.95), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(appearance.edge.opacity(0.72), lineWidth: 0.75)
                        .allowsHitTesting(false)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("查看模型与预设状态，打开故事配置中心")
        }
    }

    private func hubStatusPill(title: String, value: String, isReady: Bool) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(isReady ? appearance.accent : appearance.secondary.opacity(0.42))
                .frame(width: 5.5, height: 5.5)
                .accessibilityHidden(true)
            Text("\(title)：\(value)")
                .font(.caption2.weight(isReady ? .semibold : .regular))
                .foregroundStyle(isReady ? appearance.foreground : appearance.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            (isReady ? appearance.accentSoft.opacity(0.78) : appearance.subtleSurface.opacity(0.7)),
            in: Capsule()
        )
        .overlay {
            Capsule()
                .strokeBorder(
                    isReady ? appearance.accent.opacity(0.28) : appearance.edge.opacity(0.5),
                    lineWidth: 0.6
                )
                .allowsHitTesting(false)
        }
    }

    private var loadingCard: some View {
        HStack(spacing: 12) {
            ProgressView()
                .tint(appearance.accent)
            Text("正在读取本地故事记录…")
                .font(.subheadline)
                .foregroundStyle(appearance.secondary)
            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay {
            cardBorder(appearance.edge.opacity(0.8))
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("story.sessions.loading")
    }

    private var serviceUnavailableCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("书架服务尚未就绪")
                .font(.headline)
                .foregroundStyle(appearance.foreground)
            Text("请等待书架初始化完成后再进入本地故事开局。")
                .font(.subheadline)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay {
            cardBorder(appearance.edge.opacity(0.8))
        }
    }

    private func loadErrorCard(message: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(appearance.sealAccent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("未能读取本地故事记录")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Button {
                triggerReloadSessions()
            } label: {
                Label("重新读取", systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .frame(minHeight: LibraryAppearance.minimumControlHeight)
            }
            .buttonStyle(AppControlButtonStyle(
                foreground: appearance.accent,
                surface: appearance.accentSoft,
                border: appearance.accent.opacity(0.28),
                cornerRadius: 16
            ))
            .disabled(isLoadingSessions)
            .accessibilityIdentifier("story.sessions.retry")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay {
            cardBorder(appearance.sealAccent.opacity(0.45))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("story.sessions.error")
    }

    private var emptySessionsCard: some View {
        VStack(alignment: .center, spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(appearance.accentSoft)
                Image(systemName: "sparkles")
                    .font(.title2.weight(.medium))
                    .foregroundStyle(appearance.accent)
            }
            .frame(width: 56, height: 56)
            .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text("还没有本地故事开局")
                    .font(.system(.title3, design: .serif).weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Text("基于已导入的小说或现场导入 TXT / EPUB，选择原著或原创角色即可开启故事并保存在本地，随时可继续阅读与推进。")
                    .font(.subheadline)
                    .foregroundStyle(appearance.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button {
                openSetup(preselectedBookID: nil)
            } label: {
                Label("选择小说开始", systemImage: "plus.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 22)
                    .frame(minHeight: 48)
            }
            .buttonStyle(AppControlButtonStyle(
                foreground: primaryButtonForeground,
                surface: appearance.accent,
                cornerRadius: 24
            ))
            .accessibilityHint("选择书架小说或导入新书，设定角色并开启故事")
            .accessibilityIdentifier("story.action.new")
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 26)
        .frame(maxWidth: .infinity)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.8), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .shadow(color: appearance.cardShadow, radius: 10, x: 0, y: 4)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("story.sessions.empty")
    }

    private var newStoryActionRow: some View {
        Button {
            openSetup(preselectedBookID: nil)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "plus.circle.fill")
                    .font(.body.weight(.semibold))
                    .accessibilityHidden(true)
                Text("新建故事")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
        }
        .buttonStyle(AppControlButtonStyle(
            foreground: primaryButtonForeground,
            surface: appearance.accent,
            cornerRadius: 18
        ))
        .accessibilityHint("选择小说与角色，开启一段新故事")
        .accessibilityIdentifier("story.action.new")
    }

    private var sessionsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeader(title: "已保存的故事", badge: "\(sessions.count)")

            ForEach(Array(sessions.enumerated()), id: \.element.id) { index, item in
                sessionItemContainer(item, isLatest: index == 0)
            }

            Text("原书从书架删除后，对应的本地故事记录也会一并清除。")
                .font(.caption)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
        }
    }

    private func deleteErrorBanner(message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundStyle(appearance.sealAccent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("未能删除故事")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                Text(message)
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            Button {
                deleteErrorMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.secondary)
                    .frame(minWidth: 28, minHeight: 28)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭删除错误提示")
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.sealSoft, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(appearance.sealAccent.opacity(0.42), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier("story.delete.error")
    }

    private func sessionItemContainer(_ item: StorySession, isLatest: Bool) -> some View {
        let isDeletingThis = deletingSessionID == item.id
        return ZStack(alignment: .topTrailing) {
            Button {
                openSession(item)
            } label: {
                sessionRowCard(item, isLatest: isLatest, isDeleting: isDeletingThis)
            }
            .buttonStyle(AppControlButtonStyle(foreground: appearance.foreground, cornerRadius: LibraryAppearance.cardCornerRadius))
            .disabled(deletingSessionID != nil)
            .accessibilityLabel(
                "继续故事，\(item.bookTitle)，\(Self.roleKindTitle(item.roleKind))，\(item.roleName)"
                + (StorySessionTheaterView.forkBadgeLabel(for: item.forkSequence).map { "，\($0)" } ?? "")
            )
            .accessibilityHint("打开已保存的角色信息与书内开篇")
            .accessibilityIdentifier("story.session.item.\(item.id.uuidString)")
            .contextMenu {
                Button(role: .destructive) {
                    requestDeleteSession(item)
                } label: {
                    Label("删除此故事", systemImage: "trash")
                }
                .disabled(deletingSessionID != nil)
            }

            Menu {
                Button(role: .destructive) {
                    requestDeleteSession(item)
                } label: {
                    Label("删除此故事", systemImage: "trash")
                }
            } label: {
                Group {
                    if isDeletingThis {
                        ProgressView()
                            .tint(appearance.sealAccent)
                            .scaleEffect(0.8)
                    } else {
                        Image(systemName: "ellipsis")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(appearance.secondary)
                    }
                }
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
            }
            .disabled(deletingSessionID != nil)
            .padding(.top, 10)
            .padding(.trailing, 10)
            .accessibilityLabel("更多操作，\(item.bookTitle)，\(item.roleName)")
            .accessibilityIdentifier("story.session.menu.\(item.id.uuidString)")
        }
    }

    private func sessionRowCard(_ item: StorySession, isLatest: Bool, isDeleting: Bool = false) -> some View {
        Group {
            if isLatest {
                heroPortalCard(item, isDeleting: isDeleting)
            } else {
                archiveStoryCard(item, isDeleting: isDeleting)
            }
        }
        .opacity(isDeleting ? 0.55 : 1.0)
        .scaleEffect(isDeleting ? 0.98 : 1.0)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: isDeleting)
    }

    private func heroPortalCard(_ item: StorySession, isDeleting: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 7) {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles")
                        .font(.caption2.weight(.semibold))
                        .accessibilityHidden(true)
                    Text("最近入戏")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(appearance.accent)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(appearance.accentSoft, in: Capsule())

                roleBadge(item.roleKind)
                if let forkLabel = StorySessionTheaterView.forkBadgeLabel(for: item.forkSequence) {
                    forkBadge(forkLabel)
                }
                Spacer(minLength: 6)
                Text(item.createdAt.formatted(date: .numeric, time: .shortened))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(appearance.secondary)
                    .padding(.trailing, 30)
            }

            HStack(alignment: .center, spacing: 12) {
                StoryLivingSigilView(
                    roleKind: item.roleKind,
                    roleName: item.roleName,
                    appearance: appearance,
                    size: dynamicType.isAccessibilitySize ? 42 : 50
                )

                VStack(alignment: .leading, spacing: 4) {
                    Text("《\(item.bookTitle)》")
                        .font(.system(.title3, design: .serif).weight(.bold))
                        .foregroundStyle(appearance.foreground)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("扮演 · \(item.roleName)")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }

            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(appearance.accent.opacity(0.55))
                    .frame(width: 2)
                    .accessibilityHidden(true)
                Text(item.opening)
                    .font(.system(.footnote, design: .serif))
                    .lineSpacing(3.5)
                    .foregroundStyle(appearance.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }

            Divider()
                .overlay(appearance.edge.opacity(0.45))

            HStack {
                Text(isDeleting ? "正在删除…" : "继续这段书境")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                Spacer(minLength: 8)
                Image(systemName: "arrow.right.circle.fill")
                    .font(.body)
                    .foregroundStyle(appearance.accent)
                    .accessibilityHidden(true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: [
                    appearance.surface,
                    appearance.surface.opacity(0.94),
                    appearance.accentSoft.opacity(appearance.isDarkSurface ? 0.28 : 0.36)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .overlay {
            StoryShimmerBorder(cornerRadius: 20, appearance: appearance)
        }
        .shadow(color: appearance.cardShadow, radius: 10, x: 0, y: 4)
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private func archiveStoryCard(_ item: StorySession, isDeleting: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 7) {
                roleBadge(item.roleKind)
                if let forkLabel = StorySessionTheaterView.forkBadgeLabel(for: item.forkSequence) {
                    forkBadge(forkLabel)
                }
                Spacer(minLength: 8)
                Text(item.createdAt.formatted(date: .numeric, time: .shortened))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(appearance.secondary)
                    .padding(.trailing, 30)
            }

            HStack(alignment: .center, spacing: 12) {
                StorySoulSigilView(
                    roleKind: item.roleKind,
                    roleName: item.roleName,
                    appearance: appearance,
                    size: 38
                )

                VStack(alignment: .leading, spacing: 3) {
                    Text("《\(item.bookTitle)》")
                        .font(.system(.headline, design: .serif).weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                        .lineLimit(1)

                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("扮演 · \(item.roleName)")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(appearance.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(appearance.secondary.opacity(0.6))
                            .accessibilityHidden(true)
                    }
                }
            }

            if !item.opening.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(item.opening)
                    .font(.system(.caption, design: .serif))
                    .lineSpacing(3)
                    .foregroundStyle(appearance.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface.opacity(0.95), in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay {
            cardBorder(appearance.edge.opacity(0.72))
        }
        .shadow(color: appearance.cardShadow, radius: 5, x: 0, y: 2)
        .contentShape(RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
    }

    // MARK: - Setup 4-Page Immersive Wizard

    private var wizardPageTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .asymmetric(
            insertion: .move(edge: wizardTransitionForward ? .trailing : .leading).combined(with: .opacity),
            removal: .move(edge: wizardTransitionForward ? .leading : .trailing).combined(with: .opacity)
        )
    }

    private func navigateWizard(to target: StorySetupWizardPage) {
        guard target != wizardPage else { return }
        focusedField = nil
        wizardTransitionForward = target.rawValue >= wizardPage.rawValue
        StoryHaptics.selection()
        if reduceMotion {
            wizardPage = target
        } else {
            withAnimation(.spring(response: 0.36, dampingFraction: 0.88)) {
                wizardPage = target
            }
        }
    }

    private var setupContent: some View {
        VStack(spacing: 0) {
            StorySetupWizardTopBar(
                currentPage: wizardPage,
                canAdvanceFromPage1: canAdvanceFromPage1,
                isDeconstructingWorld: isDeconstructingWorld,
                hasWorldDeconstruction: worldDeconstruction != nil,
                isBusy: isStartingStory || isGeneratingOpening,
                appearance: appearance,
                onClose: { returnToHub() },
                onSelectPage: { page in navigateWizard(to: page) }
            )

            if wizardPage == .buildAndLaunch
                || (wizardPage == .raceAndOrigin && !(worldDeconstruction?.realmOptions.isEmpty ?? true)) {
                StoryBuildLedgerPillBar(
                    ledger: currentBuildLedger,
                    appearance: appearance
                )
                .padding(.horizontal, LibraryAppearance.horizontalInset)
                .padding(.top, 8)
                .padding(.bottom, 6)
            }

            ZStack {
                switch wizardPage {
                case .bookAndIdentity:
                    wizardPage1Content
                        .id(StorySetupWizardPage.bookAndIdentity)
                        .transition(wizardPageTransition)
                case .personality:
                    wizardPage2Content
                        .id(StorySetupWizardPage.personality)
                        .transition(wizardPageTransition)
                case .raceAndOrigin:
                    wizardPage3Content
                        .id(StorySetupWizardPage.raceAndOrigin)
                        .transition(wizardPageTransition)
                case .buildAndLaunch:
                    wizardPage4Content
                        .id(StorySetupWizardPage.buildAndLaunch)
                        .transition(wizardPageTransition)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()

            StorySetupWizardBottomBar(
                currentPage: wizardPage,
                canAdvanceFromPage1: canAdvanceFromPage1,
                canSubmitStory: canSubmitStory,
                isStartingStory: isStartingStory,
                isGeneratingOpening: isGeneratingOpening,
                hintText: wizardBottomHint,
                appearance: appearance,
                primaryButtonForeground: primaryButtonForeground,
                onPrevious: {
                    if let prev = wizardPage.previousPage {
                        navigateWizard(to: prev)
                    }
                },
                onNext: {
                    if let next = wizardPage.nextPage {
                        navigateWizard(to: next)
                    }
                },
                onStartStory: { beginStartStory() }
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("story.setup.wizard")
    }

    private var wizardPage1Content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                bookSelectionSection
                roleSetupSection
            }
            .padding(.horizontal, LibraryAppearance.horizontalInset)
            .padding(.top, 12)
            .padding(.bottom, 28)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var wizardPage2Content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                StoryPersonalityCompassCard(
                    compass: $personalityCompass,
                    appearance: appearance
                )
                StorySetupStageAndGoalCard(
                    entryHook: $profileEntryHook,
                    appearance: appearance
                )
                StorySetupInitialRelationshipCard(
                    initialRelationship: $profileInitialRelationship,
                    appearance: appearance,
                    primaryButtonForeground: primaryButtonForeground
                )
                if isDeconstructingWorld {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(appearance.accent)
                        Text("摘要模型正在后台深度拆解原著世界观，下一页将自动填入专属种族与出身推荐…")
                            .font(.caption2)
                            .foregroundStyle(appearance.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(appearance.accentSoft.opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .padding(.horizontal, LibraryAppearance.horizontalInset)
            .padding(.top, 12)
            .padding(.bottom, 28)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var wizardPage3Content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if selectedBook != nil {
                    StoryWorldIntelCard(
                        result: worldDeconstruction,
                        isLoading: isDeconstructingWorld,
                        errorMessage: deconstructionError,
                        appearance: appearance,
                        onDeconstruct: { triggerWorldDeconstruction(forceRefresh: true) }
                    )
                }
                StorySetupRaceOriginSection(
                    worldDeconstruction: worldDeconstruction,
                    isDeconstructingWorld: isDeconstructingWorld,
                    profileRace: $profileRace,
                    profileOrigin: $profileOrigin,
                    appearance: appearance,
                    primaryButtonForeground: primaryButtonForeground
                )
                StorySetupRealmSection(
                    realmOptions: worldDeconstruction?.realmOptions ?? [],
                    selectedRealm: $selectedRealm,
                    difficulty: profileDifficulty,
                    remainingPoints: currentBuildLedger.remainingPoints,
                    appearance: appearance,
                    primaryButtonForeground: primaryButtonForeground
                )
            }
            .padding(.horizontal, LibraryAppearance.horizontalInset)
            .padding(.top, 12)
            .padding(.bottom, 28)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var wizardPage4Content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    StoryCharacterAttributesAllocatorView(
                        attributes: $profileAttributes,
                        appearance: appearance,
                        compact: true,
                        useExternalBudget: true,
                        budgetRemaining: currentBuildLedger.remainingPoints,
                        budgetHint: "六维属性（共享 \(profileDifficulty.title) 难度总预算）",
                        defaultResetAttributes: profileDifficulty.defaultAttributes
                    )
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                        .allowsHitTesting(false)
                }

                StoryCharacterTraitsBuildPanel(
                    difficulty: profileDifficulty,
                    ledger: currentBuildLedger,
                    pickedTraits: $pickedTraits,
                    rolledTraits: $rolledTraits,
                    rollTicketsSpent: $rollTicketsSpent,
                    misfortuneCompensation: $misfortuneCompensation,
                    appearance: appearance
                )

                StoryCharacterKeepsakesBuildPanel(
                    difficulty: profileDifficulty,
                    ledger: currentBuildLedger,
                    recommendedKeepsakes: worldDeconstruction?.keepsakes ?? [],
                    pickedKeepsakes: $pickedKeepsakes,
                    rolledKeepsakes: $rolledKeepsakes,
                    rollTicketsSpent: $rollTicketsSpent,
                    appearance: appearance
                )

                StoryOpeningCompanionCard(
                    companion: $openingCompanion,
                    appearance: appearance
                )

                DisclosureGroup(isExpanded: $isOpeningPreviewExpanded) {
                    immersiveOpeningSection
                        .padding(.top, 10)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "text.book.closed")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(appearance.accent)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("自定义序幕与开篇预览（选填）")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(appearance.foreground)
                            Text(trimmedCustomOpening.isEmpty ? "不填则进入剧场后自动为你实时编撰专属序幕" : "已填写自定义序幕（\(trimmedCustomOpening.count) 字）")
                                .font(.caption2)
                                .foregroundStyle(appearance.secondary)
                        }
                    }
                }
                .padding(14)
                .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                        .allowsHitTesting(false)
                }

                if let startErrorMessage {
                    startErrorCard(message: startErrorMessage)
                }
            }
            .padding(.horizontal, LibraryAppearance.horizontalInset)
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private var nextToQuestionnaireButton: some View {
        let canProceed = selectedBook != nil && !trimmedRoleName.isEmpty && !isStartingStory
        return Button {
            focusedField = nil
            StoryHaptics.selection()
            transitionToSetupStep(.questionnaire)
            beginGenerateRoleQuestions()
        } label: {
            HStack(spacing: 8) {
                Text("下一步：AI 角色提问引导")
                    .font(.subheadline.weight(.semibold))
                Image(systemName: "arrow.right")
                    .font(.caption.weight(.semibold))
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 50)
        }
        .buttonStyle(AppControlButtonStyle(
            foreground: primaryButtonForeground,
            surface: appearance.accent,
            cornerRadius: 18
        ))
        .disabled(!canProceed)
        .opacity(canProceed ? 1 : 0.45)
        .accessibilityIdentifier("story.setup.nextToQuestionnaire")
    }

    private var backToQuestionnaireButton: some View {
        Button {
            focusedField = nil
            transitionToSetupStep(.questionnaire)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.left")
                    .font(.caption.weight(.semibold))
                    .accessibilityHidden(true)
                Text("返回修改角色提问回答")
                    .font(.footnote.weight(.medium))
            }
            .frame(maxWidth: .infinity, minHeight: 40)
        }
        .buttonStyle(AppControlButtonStyle(
            foreground: appearance.secondary,
            surface: appearance.subtleSurface.opacity(0.75),
            border: appearance.edge.opacity(0.65),
            cornerRadius: 14
        ))
        .disabled(isStartingStory || isGeneratingOpening)
        .accessibilityIdentifier("story.setup.backToQuestionnaire")
    }

    private var bookSelectionSection: some View {
        let titleCounts = Dictionary(grouping: model.books, by: \.title).mapValues(\.count)
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                sectionHeader(title: "1. 选择小说", badge: model.books.isEmpty ? nil : "\(model.books.count)")
                Spacer(minLength: 8)
                if !model.books.isEmpty {
                    Button {
                        beginImportBook()
                    } label: {
                        Label("导入新书", systemImage: "plus")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .frame(minHeight: LibraryAppearance.minimumControlHeight)
                            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(AppControlButtonStyle(
                        foreground: appearance.accent,
                        surface: appearance.accentSoft,
                        border: appearance.accent.opacity(0.28),
                        cornerRadius: 16
                    ))
                    .disabled(!canTriggerImport)
                    .accessibilityHint("打开文件选择器导入 TXT 或本地非 DRM EPUB，成功后自动选中")
                    .accessibilityIdentifier("story.setup.importBook")
                }
            }

            if model.importing {
                importingProgressCard
            }

            if let importStatusBanner {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(appearance.accent)
                        .accessibilityHidden(true)
                    Text(importStatusBanner)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(appearance.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(appearance.accentSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .accessibilityIdentifier("story.setup.importNotice")
            }

            if model.books.isEmpty {
                emptyShelfSetupCard
            } else {
                VStack(spacing: 10) {
                    ForEach(model.books) { book in
                        bookChoiceRow(
                            book,
                            selected: book.id == selectedBookID,
                            showsEditionDetails: (titleCounts[book.title] ?? 0) > 1
                        )
                    }
                }
            }
        }
    }

    private var emptyShelfSetupCard: some View {
        VStack(alignment: .center, spacing: 14) {
            Image(systemName: "books.vertical")
                .font(.title2.weight(.medium))
                .foregroundStyle(appearance.accent)
                .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text("书架还没有导入小说")
                    .font(.system(.headline, design: .serif).weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                    .multilineTextAlignment(.center)
                Text("支持导入本地 TXT 与非 DRM 可重排 EPUB。导入成功后会自动入架并选中这本书。")
                    .font(.footnote)
                    .foregroundStyle(appearance.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button {
                beginImportBook()
            } label: {
                Label("导入 TXT / EPUB", systemImage: "plus.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 20)
                    .frame(minHeight: 46)
            }
            .buttonStyle(AppControlButtonStyle(
                foreground: primaryButtonForeground,
                surface: appearance.accent,
                cornerRadius: 22
            ))
            .disabled(!canTriggerImport)
            .accessibilityHint("打开系统文件选择器导入书籍")
            .accessibilityIdentifier("story.setup.importBook")
        }
        .padding(20)
        .frame(maxWidth: .infinity)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay {
            cardBorder(appearance.edge.opacity(0.8))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("story.setup.emptyShelf")
    }

    private var importingProgressCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ProgressView()
                    .tint(appearance.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.importPresentation.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                    Text(model.importPresentation.detail)
                        .font(.caption)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            Button {
                Task { await model.cancelImport() }
            } label: {
                Text(model.importPresentation.stopRequested ? "正在停止…" : "停止准备")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 14)
                    .frame(minHeight: LibraryAppearance.minimumControlHeight)
            }
            .buttonStyle(AppControlButtonStyle(
                foreground: appearance.sealAccent,
                surface: appearance.sealSoft,
                border: appearance.sealAccent.opacity(0.28),
                cornerRadius: 14
            ))
            .disabled(model.importPresentation.stopRequested)
            .accessibilityIdentifier("story.setup.cancelImport")
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay {
            cardBorder(appearance.accent.opacity(0.35))
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("story.setup.importing")
    }

    private func bookChoiceRow(_ book: LibraryBook, selected: Bool, showsEditionDetails: Bool) -> some View {
        Button {
            focusedField = nil
            startErrorMessage = nil
            importStatusBanner = nil
            if reduceMotion {
                selectedBookID = book.id
            } else {
                withAnimation(ReaderMotion.selectionFeedback) {
                    selectedBookID = book.id
                }
            }
        } label: {
            HStack(alignment: .center, spacing: 12) {
                LibraryBookCoverView(
                    book: book,
                    appearance: appearance,
                    size: CGSize(width: 40, height: 56),
                    coverLoader: model.coverLoader
                )

                VStack(alignment: .leading, spacing: 5) {
                    Text(book.title)
                        .font(LibraryAppearance.bookTitleFont)
                        .foregroundStyle(appearance.foreground)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 6) {
                        Text(book.format == .epub ? "EPUB" : "TXT")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(book.format == .epub ? appearance.accent : appearance.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(
                                book.format == .epub ? appearance.accentSoft : appearance.subtleSurface,
                                in: Capsule()
                            )
                        if let volume = LibraryBookMetrics.volumeLabel(for: book) {
                            Text(volume)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(appearance.secondary)
                        }
                    }

                    if showsEditionDetails {
                        Text("同名副本 · \(LibraryBookMetrics.editionSummary(for: book))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(appearance.sealAccent)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? appearance.accent : appearance.secondary.opacity(0.45))
                    .accessibilityHidden(true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: LibraryAppearance.minimumControlHeight, alignment: .leading)
            .background(appearance.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(appearance.accentSoft.opacity(appearance.isDarkSurface ? 0.40 : 0.25))
                        .allowsHitTesting(false)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(
                        selected ? appearance.accent : appearance.edge.opacity(0.8),
                        lineWidth: selected ? 1.5 : 0.75
                    )
                    .allowsHitTesting(false)
            }
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isStartingStory || isGeneratingOpening)
        .accessibilityLabel("\(book.title)，\(book.format == .epub ? "EPUB" : "TXT")")
        .accessibilityValue(selected ? "已选择" : "未选择")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("story.setup.book.\(book.id)")
    }

    private var roleSetupSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeader(
                title: "2. 角色铸印",
                badge: filledProfileFieldCount > 0 ? "已答 \(filledProfileFieldCount)/4" : nil
            )

            VStack(alignment: .leading, spacing: 16) {
                // Live reactive sigil preview card
                HStack(spacing: 14) {
                    StoryLivingSigilView(
                        roleKind: roleKind,
                        roleName: trimmedRoleName,
                        appearance: appearance,
                        size: dynamicType.isAccessibilitySize ? 42 : 52
                    )

                    VStack(alignment: .leading, spacing: 4) {
                        roleBadge(roleKind)
                        Text(trimmedRoleName.isEmpty ? "等待角色名…" : trimmedRoleName)
                            .font(.system(.headline, design: .serif).weight(.bold))
                            .foregroundStyle(trimmedRoleName.isEmpty ? appearance.secondary : appearance.foreground)
                            .lineLimit(2)
                        Text(selectedBook.map { "即将踏入《\($0.title)》" } ?? "选择一本小说后即可生成星印开局")
                            .font(.caption)
                            .foregroundStyle(appearance.secondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 8) {
                    Text("角色来源")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(appearance.foreground)

                    Group {
                        if dynamicType.isAccessibilitySize {
                            VStack(spacing: 8) {
                                roleKindButton(.canon)
                                roleKindButton(.original)
                            }
                        } else {
                            HStack(spacing: 10) {
                                roleKindButton(.canon)
                                roleKindButton(.original)
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text("角色名（必填）")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(appearance.foreground)
                        Spacer(minLength: 6)
                        Button {
                            focusedField = nil
                            savedCardTemplates = (try? StoryCharacterCardStore.load()) ?? []
                            StoryHaptics.selection()
                            isPresentingCardTemplatePicker = true
                        } label: {
                            Label("载入角色卡", systemImage: "rectangle.stack")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(appearance.accent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(appearance.accentSoft, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(isStartingStory || isGeneratingOpening)
                        .accessibilityIdentifier("story.setup.loadCardTemplate")
                    }

                    TextField("", text: $roleName)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(false)
                    .focused($focusedField, equals: .roleName)
                    .submitLabel(.done)
                    .onSubmit { focusedField = nil }
                    .disabled(isStartingStory || isGeneratingOpening)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 11)
                    .frame(minHeight: LibraryAppearance.minimumControlHeight)
                    .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(appearance.edge.opacity(0.85), lineWidth: 0.85)
                            .allowsHitTesting(false)
                    }
                    .accessibilityIdentifier("story.setup.roleName")
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("开局难度（决定总点数预算）")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(appearance.foreground)
                    HStack(spacing: 6) {
                        ForEach(StoryCharacterDifficulty.allCases, id: \.rawValue) { diff in
                            let selected = profileDifficulty == diff
                            Button {
                                StoryHaptics.selection()
                                profileDifficulty = diff
                                profileAttributes = diff.defaultAttributes
                                if diff == .unlimited {
                                    rollTicketsSpent = 0
                                    misfortuneCompensation = 0
                                }
                            } label: {
                                VStack(spacing: 2) {
                                    Text(diff.title)
                                        .font(.caption.weight(.bold))
                                    Text(diff.pointBudget.map { "\($0)点" } ?? "∞")
                                        .font(.caption2.monospacedDigit())
                                }
                                .foregroundStyle(selected ? primaryButtonForeground : appearance.foreground)
                                .frame(maxWidth: .infinity, minHeight: 42)
                                .background(selected ? appearance.accent : appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("story.setup.difficulty.\(diff.rawValue)")
                        }
                    }
                }

                if roleKind == .canon, let roles = worldDeconstruction?.canonRoles, !roles.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("拆书推荐原著角色（点选填入）")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.secondary)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(roles, id: \.self) { canonName in
                                    Button {
                                        StoryHaptics.selection()
                                        roleName = canonName
                                    } label: {
                                        Text(canonName)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(trimmedRoleName == canonName ? primaryButtonForeground : appearance.accent)
                                            .padding(.horizontal, 11)
                                            .padding(.vertical, 6)
                                            .background(trimmedRoleName == canonName ? appearance.accent : appearance.accentSoft, in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("性别（选填）")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(appearance.foreground)

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(["男", "女", "双性", "不限", "其他"], id: \.self) { option in
                                let selected = trimmedGender == option
                                Button {
                                    StoryHaptics.selection()
                                    profileGender = selected ? "" : option
                                } label: {
                                    Text(option)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(selected ? primaryButtonForeground : appearance.foreground)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(selected ? appearance.accent : appearance.subtleSurface, in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    TextField("自定义性别（选填）", text: $profileGender)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(false)
                        .submitLabel(.done)
                        .onSubmit { focusedField = nil }
                        .disabled(isStartingStory || isGeneratingOpening)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .frame(minHeight: LibraryAppearance.minimumControlHeight)
                        .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(appearance.edge.opacity(0.85), lineWidth: 0.85)
                                .allowsHitTesting(false)
                        }
                        .accessibilityIdentifier("story.setup.roleGender")
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("年龄（选填）")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(appearance.foreground)

                    let ageChips = (worldDeconstruction?.ageSuggestions.isEmpty == false)
                        ? (worldDeconstruction?.ageSuggestions ?? [])
                        : ["少年", "青年", "中年", "神秘莫测"]
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(ageChips, id: \.self) { option in
                                let selected = trimmedAge == option
                                Button {
                                    StoryHaptics.selection()
                                    profileAge = selected ? "" : option
                                } label: {
                                    Text(option)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(selected ? primaryButtonForeground : appearance.foreground)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(selected ? appearance.accent : appearance.subtleSurface, in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    TextField("如：18岁、二十出头、不详", text: $profileAge)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled(false)
                        .submitLabel(.done)
                        .onSubmit { focusedField = nil }
                        .disabled(isStartingStory || isGeneratingOpening)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .frame(minHeight: LibraryAppearance.minimumControlHeight)
                        .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(appearance.edge.opacity(0.85), lineWidth: 0.85)
                                .allowsHitTesting(false)
                        }
                        .accessibilityIdentifier("story.setup.roleAge")
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("外貌初印象（选填）")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(appearance.foreground)
                    TextField("如：黑发冷眼、玄色劲装、腰悬旧玉…", text: $profileAppearanceNote)
                        .font(.subheadline)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(appearance.edge.opacity(0.85), lineWidth: 0.85)
                                .allowsHitTesting(false)
                        }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
            .overlay {
                cardBorder(appearance.edge.opacity(0.8))
            }
            .shadow(color: appearance.cardShadow, radius: 6, x: 0, y: 2)
        }
    }

    private var immersiveOpeningSection: some View {
        StoryOpeningPreviewCard(
            appearance: appearance,
            primaryButtonForeground: primaryButtonForeground,
            hasConfiguredModel: modelConfig != nil,
            canGenerate: canGenerateOpening,
            isGenerating: isGeneratingOpening,
            isStartingStory: isStartingStory,
            customOpeningText: $customOpeningText,
            errorMessage: openingGenerationError,
            statusMessage: openingStatusMessage,
            focusedField: $focusedField,
            openingFocus: .customOpening,
            onGenerateOnline: { beginGenerateImmersiveOpening(offlineOnly: false) },
            onComposeOffline: { beginGenerateImmersiveOpening(offlineOnly: true) },
            onCancelGeneration: { cancelActiveOpeningGeneration() },
            onOpenModelConfig: {
                focusedField = nil
                isPresentingModelConfig = true
            },
            onClearOpening: {
                customOpeningText = ""
                openingStatusMessage = nil
                openingGenerationError = nil
            }
        )
    }

    private func roleKindButton(_ kind: StoryRoleKind) -> some View {
        let selected = roleKind == kind
        let title = Self.roleKindTitle(kind)
        let subtitle = kind == .canon ? "扮演原书已有角色" : "以新身份进入故事"
        let tint = kind == .canon ? appearance.accent : appearance.sealAccent
        let soft = kind == .canon ? appearance.accentSoft : appearance.sealSoft
        return Button {
            startErrorMessage = nil
            if reduceMotion {
                roleKind = kind
            } else {
                withAnimation(ReaderMotion.selectionFeedback) {
                    roleKind = kind
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(selected ? tint : appearance.foreground)
                    Spacer(minLength: 4)
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                        .font(.subheadline)
                        .foregroundStyle(selected ? tint : appearance.secondary.opacity(0.45))
                        .accessibilityHidden(true)
                }
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: LibraryAppearance.minimumControlHeight, alignment: .leading)
            .background(selected ? soft : appearance.subtleSurface.opacity(0.55), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(selected ? tint : appearance.edge.opacity(0.7), lineWidth: selected ? 1.4 : 0.75)
                    .allowsHitTesting(false)
            }
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(isStartingStory || isGeneratingOpening)
        .accessibilityLabel("\(title)，\(subtitle)")
        .accessibilityValue(selected ? "已选择" : "未选择")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("story.setup.roleKind.\(kind.rawValue)")
    }

    private func startErrorCard(message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundStyle(appearance.sealAccent)
                .accessibilityHidden(true)
            Text(message)
                .font(.footnote)
                .foregroundStyle(appearance.foreground)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.sealSoft, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(appearance.sealAccent.opacity(0.38), lineWidth: 0.85)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("story.setup.error")
    }

    private var startActionSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                beginStartStory()
            } label: {
                HStack(spacing: 8) {
                    if isStartingStory {
                        ProgressView()
                            .tint(primaryButtonForeground)
                        Text("正在读取书内开篇…")
                            .font(.subheadline.weight(.semibold))
                    } else {
                        Image(systemName: "book.closed")
                            .font(.subheadline.weight(.semibold))
                            .accessibilityHidden(true)
                        Text("进入故事剧场")
                            .font(.subheadline.weight(.semibold))
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 50)
            }
            .buttonStyle(AppControlButtonStyle(
                foreground: primaryButtonForeground,
                surface: appearance.accent,
                cornerRadius: 18
            ))
            .disabled(!canSubmitStory)
            .accessibilityHint("读取书内真实开篇并在本地创建故事存档，进入剧场后再按需发起模型生成")
            .accessibilityIdentifier("story.setup.start")

            Text(setupSubmitHint)
                .font(.caption)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
        }
    }

    private var setupSubmitHint: String {
        if model.importing {
            return "正在导入书籍，请等待导入完成后再进入故事。"
        }
        if isGeneratingOpening {
            return "正在生成沉浸开场白，等待完成或停止后即可进入故事剧场。"
        }
        if selectedBook == nil {
            return "请先选择一本小说，或点击“导入新书”。"
        }
        if trimmedRoleName.isEmpty {
            return "请填写角色名。"
        }
        if !trimmedCustomOpening.isEmpty {
            return "将携当前角色档案与序幕开场白在本地创建故事存档，并保留书内真实开篇。"
        }
        return "将读取书内真实开篇并在本地保存故事存档（此步不联网）；进入剧场后可配置 BYOK 模型并经确认生成新回合。"
    }

    // MARK: - Active Session View

    private func sessionContent(_ active: StorySession) -> some View {
        StorySessionTheaterView(
            session: active,
            model: model,
            appearance: appearance,
            isRouteActive: isRouteActive,
            isDeletingSession: deletingSessionID == active.id,
            externalErrorMessage: deleteErrorMessage,
            onDismissExternalError: {
                deleteErrorMessage = nil
            },
            onBackToHub: {
                returnToHub()
            },
            onNewStory: { bookID in
                let matchingBook = model.books.contains { $0.id == bookID } ? bookID : nil
                openSetup(preselectedBookID: matchingBook)
            },
            onRequestDelete: {
                requestDeleteSession(active)
            },
            onForkedSession: { forked in
                handleForkedSession(forked)
            },
            onResolvedRecipeChange: { recipe in
                if case .session(let current) = route, current.id == active.id {
                    sessionNavigationRecipe = recipe
                }
            }
        )
    }

    // MARK: - Shared Styling Helpers

    private var primaryButtonForeground: Color {
        appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white
    }

    private func sectionHeader(title: String, badge: String?) -> some View {
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(appearance.accent)
                .frame(width: 3, height: 15)
                .accessibilityHidden(true)
            Text(title)
                .font(LibraryAppearance.sectionTitleFont)
                .foregroundStyle(appearance.foreground)
                .accessibilityAddTraits(.isHeader)
            if let badge {
                Text(badge)
                    .font(.caption.weight(.semibold).monospacedDigit())
                    .foregroundStyle(appearance.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(appearance.accentSoft, in: Capsule())
            }
        }
    }

    private func roleBadge(_ kind: StoryRoleKind) -> some View {
        let isCanon = kind == .canon
        return Text(Self.roleKindTitle(kind))
            .font(.caption2.weight(.semibold))
            .foregroundStyle(isCanon ? appearance.accent : appearance.sealAccent)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(isCanon ? appearance.accentSoft : appearance.sealSoft, in: Capsule())
    }

    private func forkBadge(_ label: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.triangle.branch")
                .font(.caption2.weight(.semibold))
                .accessibilityHidden(true)
            Text(label)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(appearance.accent)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(appearance.accentSoft, in: Capsule())
    }
    private func cardBorder(_ color: Color) -> some View {
        RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
            .strokeBorder(color, lineWidth: 0.75)
            .allowsHitTesting(false)
    }

    // MARK: - Actions & Async Lifecycle

    private func applyPreselectedBookIfNeeded() {
        guard let targetBookID = preselectedBookID else {
            consumedPreselectedBookID = nil
            return
        }
        guard isRouteActive,
              consumedPreselectedBookID != targetBookID,
              model.books.contains(where: { $0.id == targetBookID }) else {
            return
        }
        consumedPreselectedBookID = targetBookID
        openSetup(preselectedBookID: targetBookID)
    }

    private func openSetup(preselectedBookID: String?) {
        focusedField = nil
        cancelActiveStart()
        cancelActiveOpeningGeneration()
        modelConfig = try? StoryModelVault.load()
        selectedBookID = preselectedBookID
        roleKind = .canon
        roleName = ""
        profileGender = ""
        profileAge = ""
        profileRace = ""
        profileOrigin = ""
        profileAppearanceNote = ""
        profileInitialRelationship = ""
        profileDifficulty = .normal
        profileAttributes = StoryCharacterDifficulty.normal.defaultAttributes
        pickedTraits = []
        rolledTraits = []
        pickedKeepsakes = []
        rolledKeepsakes = []
        rollTicketsSpent = 0
        misfortuneCompensation = 0
        personalityCompass = StoryPersonalityCompass()
        openingCompanion = StoryOpeningCompanion()
        selectedRealm = nil
        worldDeconstruction = nil
        deconstructionError = nil
        deconstructionTask?.cancel()
        deconstructionTask = nil
        isDeconstructingWorld = false
        deconstructedBookID = nil
        activeDeconstructionBookID = nil
        wizardPage = .bookAndIdentity
        wizardTransitionForward = true
        isOpeningPreviewExpanded = false
        profileIdentity = ""
        profilePersonality = ""
        profileBackground = ""
        profileEntryHook = ""
        premise = ""
        setupStep = .bookAndRole
        aiQuestions = StoryImmersiveOpeningGenerator.foundationOfflineQuestions(for: .general, roleKind: .canon, roleName: "")
        aiAnswers = Array(repeating: "", count: 4)
        currentQuestionIndex = 0
        isGeneratingQuestions = false
        questionStatusMessage = nil
        questionsTask?.cancel()
        questionsTask = nil
        activeQuestionsRequestID = nil
        customOpeningText = ""
        openingGenerationError = nil
        openingStatusMessage = nil
        startErrorMessage = nil
        importStatusBanner = nil
        pendingImportTicket = nil
        sessionNavigationRecipe = nil
        route = .setup
        if selectedBook != nil {
            triggerWorldDeconstruction(forceRefresh: false)
        }
    }

    private func transitionToSetupStep(_ step: SetupStep) {
        focusedField = nil
        if reduceMotion {
            setupStep = step
        } else {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.88)) {
                setupStep = step
            }
        }
    }

    private func applyCardTemplateInSetup(_ template: StoryCharacterCardTemplate) {
        if roleName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            roleName = template.name
        }
        profileGender = template.gender
        profileAge = template.age
        if let templateAttrs = template.attributes {
            profileAttributes = templateAttrs
        }
        profileIdentity = template.identity
        profilePersonality = template.personality
        profileBackground = template.background
        profileEntryHook = template.entryHook
        StoryHaptics.success()
    }

    private func syncQuestionnaireAnswersToProfile() {
        var personalityNotes: [String] = []
        for (idx, rawAnswer) in aiAnswers.enumerated() {
            let answer = rawAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !answer.isEmpty else { continue }
            let dim = aiQuestions.indices.contains(idx)
                ? (aiQuestions[idx].dimension?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
                : ""
            if dim.contains("身份") || dim.contains("来历") {
                profileIdentity = answer
            } else if dim.contains("契机") || dim.contains("入场") || dim.contains("底线") || dim.contains("执念") {
                profileEntryHook = answer
            } else {
                personalityNotes.append(dim.isEmpty ? answer : "\(dim)：\(answer)")
            }
        }
        if !personalityNotes.isEmpty {
            profilePersonality = personalityNotes.joined(separator: "；")
        }
    }

    private func triggerWorldDeconstruction(forceRefresh: Bool = false) {
        guard let service = model.service, let book = selectedBook else { return }
        let targetBookID = book.id

        if !forceRefresh {
            if let cached = StoryWorldDeconstructionCache.load(bookID: targetBookID) {
                deconstructionTask?.cancel()
                deconstructionTask = nil
                isDeconstructingWorld = false
                activeDeconstructionBookID = nil
                deconstructionError = nil
                worldDeconstruction = cached
                deconstructedBookID = targetBookID
                return
            }
            if isDeconstructingWorld && activeDeconstructionBookID == targetBookID {
                return
            }
        }

        deconstructionTask?.cancel()
        activeDeconstructionBookID = targetBookID
        isDeconstructingWorld = true
        deconstructionError = nil
        deconstructionTask = Task { @MainActor in
            defer {
                if activeDeconstructionBookID == targetBookID {
                    isDeconstructingWorld = false
                    activeDeconstructionBookID = nil
                    deconstructionTask = nil
                }
            }
            do {
                let context = try await service.storyWorldDeconstructionContext(for: book)
                guard !Task.isCancelled, selectedBookID == targetBookID else { return }
                let config = (try? StoryModelVault.loadSummaryConfiguration())
                    ?? (try? StoryModelVault.load())
                if let config {
                    let draft = try StoryWorldDeconstructor.prepareDraft(context: context, configuration: config)
                    let result = try await StoryWorldDeconstructor.deconstructForUI(draft)
                    guard !Task.isCancelled, selectedBookID == targetBookID else { return }
                    StoryWorldDeconstructionCache.save(result, bookID: targetBookID)
                    worldDeconstruction = result
                    deconstructedBookID = targetBookID
                } else {
                    worldDeconstruction = StoryWorldDeconstructor.offlineFallback(for: context)
                    deconstructedBookID = targetBookID
                }
                if forceRefresh {
                    StoryHaptics.success()
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, selectedBookID == targetBookID else { return }
                deconstructionError = "摘要模型拆书失败，已暂用本地基础情报：\(Self.safeStoryErrorMessage(error))"
                if let context = try? await service.storyWorldDeconstructionContext(for: book),
                   !Task.isCancelled,
                   selectedBookID == targetBookID {
                    worldDeconstruction = StoryWorldDeconstructor.offlineFallback(for: context)
                    deconstructedBookID = targetBookID
                }
            }
        }
    }

    private func beginGenerateRoleQuestions() {
        guard let service = model.service, let book = selectedBook else { return }
        let name = trimmedRoleName
        let kind = roleKind
        guard !name.isEmpty else { return }

        let latestConfig = (try? StoryModelVault.loadOnboardingConfiguration())
            ?? (try? StoryModelVault.loadSummaryConfiguration())
            ?? (try? StoryModelVault.load())
        modelConfig = (try? StoryModelVault.load()) ?? latestConfig
        currentQuestionIndex = 0

        guard let config = latestConfig else {
            aiQuestions = StoryImmersiveOpeningGenerator.foundationOfflineQuestions(
                for: .general,
                roleKind: kind,
                roleName: name
            )
            aiAnswers = Array(repeating: "", count: max(4, aiQuestions.count))
            questionStatusMessage = "未配置模型，已启用离线防剧透提问；可直接点选灵感标签或手写回答。"
            return
        }

        let reqID = UUID()
        activeQuestionsRequestID = reqID
        questionsTask?.cancel()
        isGeneratingQuestions = true
        questionStatusMessage = "正在根据《\(book.title)》开篇实时生成防剧透问题…"

        questionsTask = Task { @MainActor in
            defer {
                if activeQuestionsRequestID == reqID {
                    isGeneratingQuestions = false
                    activeQuestionsRequestID = nil
                    questionsTask = nil
                }
            }
            do {
                let digest = try await service.storyBookContextDigest(for: book)
                guard isRouteActive, isViewActive, !Task.isCancelled, activeQuestionsRequestID == reqID else { return }
                let draft = try StoryImmersiveOpeningGenerator.prepareQuestionsDraft(
                    book: book,
                    excerpt: digest.excerpt,
                    chapterTitles: digest.chapterTitles,
                    roleKind: kind,
                    roleName: name,
                    configuration: config,
                    foundation: true
                )
                let generated = try await StoryImmersiveOpeningGenerator.generateQuestionsForUI(draft)
                guard isRouteActive, isViewActive, !Task.isCancelled, activeQuestionsRequestID == reqID else { return }
                aiQuestions = generated
                if aiAnswers.count < generated.count {
                    aiAnswers.append(contentsOf: Array(repeating: "", count: generated.count - aiAnswers.count))
                }
                currentQuestionIndex = 0
                questionStatusMessage = "已根据开篇生成 \(generated.count) 个防剧透问题，逐题回答后将为你编撰专属开场白。"
                StoryHaptics.success()
            } catch is CancellationError {
                return
            } catch {
                guard isRouteActive, isViewActive, !Task.isCancelled, activeQuestionsRequestID == reqID else { return }
                aiQuestions = StoryImmersiveOpeningGenerator.foundationOfflineQuestions(
                    for: .general,
                    roleKind: kind,
                    roleName: name
                )
                if aiAnswers.count < aiQuestions.count {
                    aiAnswers.append(contentsOf: Array(repeating: "", count: aiQuestions.count - aiAnswers.count))
                }
                questionStatusMessage = "提问模型暂时不可用，已切换为离线防剧透问题：\(Self.safeStoryErrorMessage(error))"
            }
        }
    }

    private func openSession(_ session: StorySession) {
        StoryHaptics.selection()
        focusedField = nil
        cancelActiveStart()
        pendingImportTicket = nil
        hubAtmospherePulse &+= 1
        sessionNavigationRecipe = StoryTheaterRecipeStore.load(sessionID: session.id)
            ?? StoryResolvedStyle.celestialDefaultRecipe
        if reduceMotion {
            route = .session(session)
        } else {
            withAnimation(.spring(response: 0.36, dampingFraction: 0.88)) {
                route = .session(session)
            }
        }
    }

    private func handleForkedSession(_ forked: StorySession) {
        guard isRouteActive, isViewActive, deletingSessionID == nil else { return }
        pendingDeleteSession = nil
        deleteErrorMessage = nil
        sessions.removeAll { $0.id == forked.id }
        sessions.insert(forked, at: 0)
        hasLoadedSessions = true
        loadErrorMessage = nil
        openSession(forked)
    }

    private func returnToHub() {
        focusedField = nil
        cancelActiveStart()
        cancelActiveOpeningGeneration()
        deconstructionTask?.cancel()
        deconstructionTask = nil
        isDeconstructingWorld = false
        activeDeconstructionBookID = nil
        pendingImportTicket = nil
        importStatusBanner = nil
        startErrorMessage = nil
        openingGenerationError = nil
        openingStatusMessage = nil
        sessionNavigationRecipe = nil
        route = .hub
        triggerReloadSessions()
    }

    private func beginImportBook() {
        guard canTriggerImport else { return }
        focusedField = nil
        startErrorMessage = nil
        let previousSelectionID = model.fileSelection?.id
        model.beginFileSelection()
        if let newID = model.fileSelection?.id, newID != previousSelectionID {
            pendingImportTicket = newID
            importStatusBanner = nil
        }
    }

    private func handleStoryImport(_ event: StoryImportEvent?) {
        guard isRouteActive, isViewActive,
              let event, let pending = pendingImportTicket,
              event.id == pending else { return }
        pendingImportTicket = nil
        selectedBookID = event.book.id
        startErrorMessage = nil
        importStatusBanner = "已自动选中《\(event.book.title)》"
    }

    private func clearPendingImportIfTerminated(_ diagnostics: ImportDiagnosticState) {
        guard let pending = pendingImportTicket, diagnostics.attempt == pending else { return }
        let terminalCallback: Bool
        switch diagnostics.callback {
        case .delegateCancelled, .cancelled, .empty, .failed:
            terminalCallback = true
        case .none, .selected:
            terminalCallback = false
        }
        let terminalStage: Bool
        switch diagnostics.stage {
        case .cancelled, .failed, .pickerHandoffMissing,
             .rejectedUnavailable, .rejectedBusy, .alertRequested:
            terminalStage = true
        default:
            terminalStage = false
        }
        if terminalCallback || terminalStage {
            pendingImportTicket = nil
        }
    }

    private func triggerReloadSessions() {
        guard isRouteActive, isViewActive else { return }
        loadTask?.cancel()
        loadTask = Task { @MainActor in
            await loadSessions()
        }
    }

    private func loadSessions() async {
        guard isRouteActive, isViewActive, let service = model.service else { return }
        let generation = UUID()
        loadGeneration = generation
        isLoadingSessions = true
        loadErrorMessage = nil
        defer {
            if loadGeneration == generation {
                isLoadingSessions = false
            }
        }
        do {
            let loaded = try await service.store.storySessions()
            guard isRouteActive, isViewActive, !Task.isCancelled, loadGeneration == generation else { return }
            sessions = loaded
            hasLoadedSessions = true
        } catch is CancellationError {
            return
        } catch {
            guard isRouteActive, isViewActive, !Task.isCancelled, loadGeneration == generation else { return }
            loadErrorMessage = Self.safeStoryErrorMessage(error)
        }
    }

    private func beginGenerateImmersiveOpening(offlineOnly: Bool) {
        guard canGenerateOpening, let service = model.service, let book = selectedBook else { return }
        focusedField = nil
        let name = trimmedRoleName
        let kind = roleKind
        let summaryPremise = composedPremiseSummary
        let profile = composedProfile
        let trimmedGlobalPresetID = globalPresetID.trimmingCharacters(in: .whitespacesAndNewlines)
        let presetID: String? = trimmedGlobalPresetID.isEmpty ? nil : trimmedGlobalPresetID
        guard !name.isEmpty else {
            openingGenerationError = StoryLaunchError.invalidRole.errorDescription
            return
        }

        let latestConfig = try? StoryModelVault.load()
        modelConfig = latestConfig
        let useOnline = !offlineOnly && latestConfig != nil

        let requestID = UUID()
        activeOpeningRequestID = requestID
        openingTask?.cancel()
        isGeneratingOpening = true
        openingGenerationError = nil
        openingStatusMessage = useOnline ? "正在结合原著开篇与角色档案流式生成序幕…" : "正在本地合成序幕…"

        openingTask = Task { @MainActor in
            defer {
                if activeOpeningRequestID == requestID {
                    isGeneratingOpening = false
                    activeOpeningRequestID = nil
                    openingTask = nil
                }
            }
            do {
                let excerpt = try await service.storyOpening(for: book)
                guard isRouteActive, isViewActive, !Task.isCancelled, activeOpeningRequestID == requestID else { return }

                if useOnline, let config = latestConfig {
                    let presetVersion: StoryPresetVersion?
                    if let presetID {
                        presetVersion = try? await service.store.storyPreset(id: presetID)
                    } else {
                        presetVersion = nil
                    }
                    guard isRouteActive, isViewActive, !Task.isCancelled, activeOpeningRequestID == requestID else { return }

                    let draft = try StoryImmersiveOpeningGenerator.prepareOpeningDraft(
                        book: book,
                        excerpt: excerpt,
                        roleKind: kind,
                        roleName: name,
                        premise: summaryPremise,
                        profile: profile,
                        configuration: config,
                        preset: presetVersion
                    )
                    customOpeningText = ""
                    let generated = try await StoryImmersiveOpeningGenerator.generateOpening(draft) { partial in
                        await MainActor.run {
                            guard isRouteActive, isViewActive, activeOpeningRequestID == requestID else { return }
                            let cleaned = partial.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !cleaned.isEmpty {
                                customOpeningText = partial
                            }
                        }
                    }
                    guard isRouteActive, isViewActive, !Task.isCancelled, activeOpeningRequestID == requestID else { return }
                    customOpeningText = generated
                    openingStatusMessage = "已由模型生成专属序幕，可直接微调或进入剧场。"
                    StoryHaptics.success()
                } else {
                    let composed = StoryImmersiveOpeningGenerator.composeOfflineOpening(
                        excerpt: excerpt,
                        roleName: name,
                        premise: summaryPremise,
                        profile: profile
                    )
                    customOpeningText = composed
                    openingStatusMessage = "已根据原著开篇与角色档案离线合成序幕，可自由微调。"
                    StoryHaptics.selection()
                }
            } catch is CancellationError {
                return
            } catch {
                guard isRouteActive, isViewActive, !Task.isCancelled, activeOpeningRequestID == requestID else { return }
                openingStatusMessage = nil
                openingGenerationError = Self.safeStoryErrorMessage(error)
            }
        }
    }

    private func cancelActiveOpeningGeneration() {
        activeOpeningRequestID = nil
        openingTask?.cancel()
        openingTask = nil
        isGeneratingOpening = false
    }

    private func beginStartStory() {
        guard canSubmitStory, startTask == nil, let service = model.service, let book = selectedBook else { return }
        focusedField = nil
        cancelActiveOpeningGeneration()
        deconstructionTask?.cancel()
        deconstructionTask = nil
        isDeconstructingWorld = false
        activeDeconstructionBookID = nil
        let name = trimmedRoleName
        let detail = composedPremiseSummary
        let profile = composedProfile
        let openingOverride: String? = trimmedCustomOpening.isEmpty ? nil : trimmedCustomOpening
        let kind = roleKind
        let trimmedGlobalPresetID = globalPresetID.trimmingCharacters(in: .whitespacesAndNewlines)
        let presetID: String? = trimmedGlobalPresetID.isEmpty ? nil : trimmedGlobalPresetID
        guard !name.isEmpty else {
            startErrorMessage = StoryLaunchError.invalidRole.errorDescription
            return
        }

        let requestID = UUID()
        activeStartRequestID = requestID
        isStartingStory = true
        startErrorMessage = nil
        pendingImportTicket = nil

        startTask = Task { @MainActor in
            defer {
                if activeStartRequestID == requestID {
                    isStartingStory = false
                    activeStartRequestID = nil
                    startTask = nil
                }
            }
            do {
                let created = try await service.startStory(
                    book: book,
                    roleKind: kind,
                    roleName: name,
                    premise: detail,
                    presetID: presetID,
                    profile: profile,
                    customOpening: openingOverride
                )
                guard isRouteActive, isViewActive, !Task.isCancelled, activeStartRequestID == requestID else { return }
                StoryCharacterAutoPortraitCoordinator.shared.enqueueAutoPortraits(
                    sessionID: created.id,
                    protagonistName: created.roleName,
                    profile: created.profile
                )
                sessions.removeAll { $0.id == created.id }
                sessions.insert(created, at: 0)
                hasLoadedSessions = true
                loadErrorMessage = nil
                sessionNavigationRecipe = StoryTheaterRecipeStore.load(sessionID: created.id)
                    ?? StoryResolvedStyle.celestialDefaultRecipe
                route = .session(created)
            } catch is CancellationError {
                return
            } catch {
                guard isRouteActive, isViewActive, !Task.isCancelled, activeStartRequestID == requestID else { return }
                startErrorMessage = Self.safeStoryErrorMessage(error)
            }
        }
    }

    private func cancelActiveStart() {
        activeStartRequestID = nil
        startTask?.cancel()
        startTask = nil
        isStartingStory = false
    }
    private func requestDeleteSession(_ target: StorySession) {
        guard isRouteActive, isViewActive, deletingSessionID == nil, model.service != nil else { return }
        deleteErrorMessage = nil
        pendingDeleteSession = target
    }

    private func confirmDeleteSession(_ target: StorySession) {
        guard isRouteActive, isViewActive, deletingSessionID == nil, let store = model.service?.store else {
            pendingDeleteSession = nil
            return
        }
        pendingDeleteSession = nil
        deleteErrorMessage = nil

        let requestID = UUID()
        activeDeleteRequestID = requestID
        deletingSessionID = target.id
        deleteTask?.cancel()

        deleteTask = Task { @MainActor in
            defer {
                if activeDeleteRequestID == requestID {
                    deletingSessionID = nil
                    activeDeleteRequestID = nil
                    deleteTask = nil
                }
            }
            do {
                try await store.deleteStorySession(id: target.id)
                guard !Task.isCancelled,
                      activeDeleteRequestID == requestID,
                      isRouteActive,
                      isViewActive else { return }

                let removeBlock = {
                    sessions.removeAll { $0.id == target.id }
                }
                if reduceMotion {
                    removeBlock()
                } else {
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) {
                        removeBlock()
                    }
                }

                if case .session(let active) = route, active.id == target.id {
                    sessionNavigationRecipe = nil
                    route = .hub
                }
                StoryHaptics.success()
                hubAtmospherePulse &+= 1
                triggerReloadSessions()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled,
                      activeDeleteRequestID == requestID,
                      isRouteActive,
                      isViewActive else { return }
                deleteErrorMessage = Self.safeStoryErrorMessage(error)
            }
        }
    }

    private func cancelActiveDelete() {
        activeDeleteRequestID = nil
        deleteTask?.cancel()
        deleteTask = nil
        deletingSessionID = nil
        pendingDeleteSession = nil
    }

    private func handleDisappear() {
        // Keep pendingImportTicket while this route stays active and the matching ticket is still in flight or awaiting reappear handoff.
        let keepPendingImport = isRouteActive
            && pendingImportTicket != nil
            && (model.fileSelection?.id == pendingImportTicket
                || model.lastStoryImport?.id == pendingImportTicket)
        tearDownAllAsyncWork(clearPendingImport: !keepPendingImport)
    }

    private func tearDownAllAsyncWork(clearPendingImport: Bool) {
        isViewActive = false
        focusedField = nil
        loadGeneration = UUID()
        loadTask?.cancel()
        loadTask = nil
        isLoadingSessions = false
        cancelActiveOpeningGeneration()
        cancelActiveStart()
        cancelActiveDelete()
        deconstructionTask?.cancel()
        deconstructionTask = nil
        isDeconstructingWorld = false
        activeDeconstructionBookID = nil
        consumedPreselectedBookID = nil
        if clearPendingImport {
            pendingImportTicket = nil
        }
    }

    private static func roleKindTitle(_ kind: StoryRoleKind) -> String {
        switch kind {
        case .canon:
            return "原著角色"
        case .original:
            return "原创角色"
        }
    }

    private static func safeStoryErrorMessage(_ error: Error) -> String {
        if let storyError = error as? StoryLaunchError, let description = storyError.errorDescription {
            return description
        }
        if let genError = error as? StoryGenerationError, let description = genError.errorDescription {
            return description
        }
        if let transportError = error as? StoryModelTransportError, let description = transportError.errorDescription {
            return description
        }
        if let libraryError = error as? LibraryError, let description = libraryError.errorDescription {
            return description
        }
        return "操作未完成：\(LibraryViewModel.safeImportFailureSummary(error))"
    }
}

// MARK: - Guided Role Prompts Subview

@MainActor
private struct StoryRoleGuidedPromptsCard<FocusValue: Hashable>: View {
    let appearance: LibraryAppearance
    let roleKind: StoryRoleKind
    let isDisabled: Bool
    @Binding var identity: String
    @Binding var personality: String
    @Binding var background: String
    @Binding var entryHook: String
    @Binding var premise: String
    var focusedField: FocusState<FocusValue?>.Binding
    let identityFocus: FocusValue
    let personalityFocus: FocusValue
    let backgroundFocus: FocusValue
    let entryHookFocus: FocusValue
    let premiseFocus: FocusValue

    @State private var isPremiseNoteExpanded = false

    private var identityChips: [String] {
        roleKind == .canon
            ? ["身处风波中心的原著人物", "尚未展露锋芒的早年时期", "背负旧约的同行者", "被卷入变局的局中人"]
            : ["恰巧路过的书肆/驿站旅人", "门派或城中的无名小卒", "受托送信的旧识后辈", "隐姓埋名的旁观者"]
    }

    private var personalityChips: [String] {
        ["克制冷静，言简意赅", "温和机敏，善察人心", "外冷内热，重诺守信", "带点疏离与幽默感"]
    }

    private var backgroundChips: [String] {
        ["怀揣一封未曾拆封的旧信", "为寻失踪故人踏入此地", "出身微寒却熟稔市井门道", "携一件与原著呼应的旧物"]
    }

    private var entryHookChips: [String] {
        ["在原著开篇雨夜/黄昏顺势现身", "递出一份关键线索引发对话", "从旁目睹变故后悄然插手", "带着疑问敲响故事第一扇门"]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .accessibilityHidden(true)
                Text("沉浸式角色提问（选填，点灵感标签即可填入）")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            promptField(
                index: "一",
                title: "身份定位",
                question: "你在原著世界里是什么身份／处境？",
                placeholder: roleKind == .canon ? "例如：尚在蛰伏期的原著角色，正面临首场变故" : "例如：暂居城西书肆的抄书客，偶得一页残卷",
                chips: identityChips,
                text: $identity,
                focusValue: identityFocus,
                identifier: "story.setup.profile.identity"
            )

            promptField(
                index: "二",
                title: "性格底色",
                question: "遇事风格与说话气质",
                placeholder: "例如：沉静寡言，观察细致，不轻易表露情绪",
                chips: personalityChips,
                text: $personality,
                focusValue: personalityFocus,
                identifier: "story.setup.profile.personality"
            )

            promptField(
                index: "三",
                title: "来历背景",
                question: "过往经历、牵挂或随身执念",
                placeholder: "例如：受故人之托保管一枚玉牌，一直在打听下落",
                chips: backgroundChips,
                text: $background,
                focusValue: backgroundFocus,
                identifier: "story.setup.profile.background"
            )

            promptField(
                index: "四",
                title: "入场切入方式",
                question: "希望从开篇哪一刻、以什么方式介入？",
                placeholder: "例如：在原著开篇众人议事之际推门递上急信",
                chips: entryHookChips,
                text: $entryHook,
                focusValue: entryHookFocus,
                identifier: "story.setup.profile.entryHook"
            )

            VStack(alignment: .leading, spacing: 6) {
                Button {
                    isPremiseNoteExpanded.toggle()
                } label: {
                    HStack(spacing: 6) {
                        Text("补充切入说明（可选）")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.secondary)
                        Spacer(minLength: 8)
                        Image(systemName: isPremiseNoteExpanded || !premise.isEmpty ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(appearance.secondary.opacity(0.75))
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("story.setup.premise.toggle")

                if isPremiseNoteExpanded || !premise.isEmpty {
                    TextField("", text: $premise, axis: .vertical)
                    .lineLimit(2...4)
                    .focused(focusedField, equals: premiseFocus)
                    .disabled(isDisabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .frame(minHeight: 68, alignment: .topLeading)
                    .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(appearance.edge.opacity(0.85), lineWidth: 0.85)
                            .allowsHitTesting(false)
                    }
                    .accessibilityIdentifier("story.setup.premise")
                }
            }
        }
    }

    private func promptField(
        index: String,
        title: String,
        question: String,
        placeholder: String,
        chips: [String],
        text: Binding<String>,
        focusValue: FocusValue,
        identifier: String
    ) -> some View {
        let trimmed = text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 7) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(index)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(appearance.accent)
                    .frame(width: 18, height: 18)
                    .background(appearance.accentSoft, in: Circle())
                    .accessibilityHidden(true)

                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)

                Spacer(minLength: 8)

                if !trimmed.isEmpty && !isDisabled {
                    Button("清空") {
                        text.wrappedValue = ""
                    }
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(appearance.secondary)
                    .buttonStyle(.plain)
                }
            }

            Text(question)
                .font(.caption)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(chips, id: \.self) { chip in
                        let isSelected = trimmed == chip
                        Button {
                            text.wrappedValue = chip
                            StoryHaptics.selection()
                        } label: {
                            Text(chip)
                                .font(.caption2.weight(isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? appearance.accent : appearance.foreground.opacity(0.84))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    isSelected ? appearance.accentSoft : appearance.subtleSurface.opacity(0.72),
                                    in: Capsule()
                                )
                                .overlay {
                                    Capsule()
                                        .strokeBorder(
                                            isSelected ? appearance.accent.opacity(0.45) : appearance.edge.opacity(0.65),
                                            lineWidth: 0.6
                                        )
                                        .allowsHitTesting(false)
                                }
                        }
                        .buttonStyle(.plain)
                        .disabled(isDisabled)
                    }
                }
                .padding(.vertical, 1)
            }

            TextField("", text: text, axis: .vertical)
                .font(.footnote)
                .lineLimit(2...4)
                .focused(focusedField, equals: focusValue)
                .disabled(isDisabled)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .frame(minHeight: 54, alignment: .topLeading)
                .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(appearance.edge.opacity(0.85), lineWidth: 0.85)
                        .allowsHitTesting(false)
                }
                .accessibilityIdentifier(identifier)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.subtleSurface.opacity(0.32), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.48), lineWidth: 0.6)
                .allowsHitTesting(false)
        }
    }
}

// MARK: - Immersive Opening Preview Subview

@MainActor
private struct StoryOpeningPreviewCard<FocusValue: Hashable>: View {
    let appearance: LibraryAppearance
    let primaryButtonForeground: Color
    let hasConfiguredModel: Bool
    let canGenerate: Bool
    let isGenerating: Bool
    let isStartingStory: Bool
    @Binding var customOpeningText: String
    let errorMessage: String?
    let statusMessage: String?
    var focusedField: FocusState<FocusValue?>.Binding
    let openingFocus: FocusValue
    let onGenerateOnline: () -> Void
    let onComposeOffline: () -> Void
    let onCancelGeneration: () -> Void
    let onOpenModelConfig: () -> Void
    let onClearOpening: () -> Void

    private var hasOpeningDraft: Bool {
        !customOpeningText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(appearance.accent)
                    .frame(width: 3, height: 15)
                    .accessibilityHidden(true)
                Text("4. 沉浸开场白（可选）")
                    .font(LibraryAppearance.sectionTitleFont)
                    .foregroundStyle(appearance.foreground)
                    .accessibilityAddTraits(.isHeader)
                Text(hasOpeningDraft ? "已备序幕" : "可留空")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(hasOpeningDraft ? appearance.accent : appearance.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(
                        hasOpeningDraft ? appearance.accentSoft : appearance.subtleSurface,
                        in: Capsule()
                    )
            }

            VStack(alignment: .leading, spacing: 12) {
                Text(
                    hasConfiguredModel
                        ? "可结合原著开篇与角色提问生成专属序幕，并在下方自由微调；留空则直接使用原著开篇进入剧场。"
                        : "尚未配置 BYOK 模型：可直接离线合成带角色代入感的序幕，或配置模型后流式生成，也可留空直接开局。"
                )
                .font(.footnote)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)

                actionRow

                if let errorMessage {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(appearance.sealAccent)
                                .padding(.top, 1)
                                .accessibilityHidden(true)
                            Text(errorMessage)
                                .font(.caption)
                                .foregroundStyle(appearance.foreground)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        if hasConfiguredModel && !isGenerating && !isStartingStory {
                            Button {
                                StoryHaptics.selection()
                                onGenerateOnline()
                            } label: {
                                Label("重试生成序幕", systemImage: "arrow.clockwise")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(appearance.accent)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(appearance.accentSoft, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .disabled(!canGenerate)
                            .accessibilityIdentifier("story.setup.opening.retry")
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(appearance.sealSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityIdentifier("story.setup.opening.error")
                } else if let statusMessage {
                    HStack(alignment: .center, spacing: 8) {
                        if isGenerating {
                            ProgressView()
                                .tint(appearance.accent)
                                .scaleEffect(0.75)
                        } else {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(appearance.accent)
                                .accessibilityHidden(true)
                        }
                        Text(statusMessage)
                            .font(.caption)
                            .foregroundStyle(appearance.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .accessibilityIdentifier("story.setup.opening.status")
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("序幕预览与微调")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.secondary)
                        Spacer(minLength: 8)
                        if hasOpeningDraft && !isGenerating && !isStartingStory {
                            Button("清空序幕") {
                                onClearOpening()
                            }
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(appearance.secondary)
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("story.setup.opening.clear")
                        }
                    }

                    TextField("", text: $customOpeningText, axis: .vertical)
                    .font(.system(.footnote, design: .serif))
                    .lineSpacing(4)
                    .lineLimit(4...10)
                    .focused(focusedField, equals: openingFocus)
                    .disabled(isStartingStory || isGenerating)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .frame(minHeight: 104, alignment: .topLeading)
                    .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                hasOpeningDraft ? appearance.accent.opacity(0.42) : appearance.edge.opacity(0.85),
                                lineWidth: 0.85
                            )
                            .allowsHitTesting(false)
                    }
                    .accessibilityIdentifier("story.setup.opening.editor")
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
                    .strokeBorder(hasOpeningDraft ? appearance.accent.opacity(0.45) : appearance.edge.opacity(0.8), lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
            .shadow(color: appearance.cardShadow, radius: 6, x: 0, y: 2)
        }
        .accessibilityIdentifier("story.setup.opening.section")
    }

    @ViewBuilder
    private var actionRow: some View {
        if isGenerating {
            Button {
                onCancelGeneration()
            } label: {
                HStack(spacing: 8) {
                    ProgressView()
                        .tint(appearance.sealAccent)
                        .scaleEffect(0.82)
                    Text("停止生成序幕")
                        .font(.caption.weight(.semibold))
                }
                .frame(maxWidth: .infinity, minHeight: LibraryAppearance.minimumControlHeight)
            }
            .buttonStyle(AppControlButtonStyle(
                foreground: appearance.sealAccent,
                surface: appearance.sealSoft,
                border: appearance.sealAccent.opacity(0.32),
                cornerRadius: 14
            ))
            .accessibilityIdentifier("story.setup.opening.cancel")
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    primaryGenerateButton
                    secondaryActionButton
                }
                VStack(spacing: 8) {
                    primaryGenerateButton
                    secondaryActionButton
                }
            }
        }
    }

    private var primaryGenerateButton: some View {
        Button {
            if hasConfiguredModel {
                onGenerateOnline()
            } else {
                onComposeOffline()
            }
        } label: {
            Label(
                hasConfiguredModel ? "生成沉浸开场白" : "离线合成沉浸开场白",
                systemImage: "sparkles"
            )
            .font(.caption.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: LibraryAppearance.minimumControlHeight)
        }
        .buttonStyle(AppControlButtonStyle(
            foreground: appearance.accent,
            surface: appearance.accentSoft,
            border: appearance.accent.opacity(0.28),
            cornerRadius: 14
        ))
        .disabled(!canGenerate)
        .accessibilityIdentifier("story.setup.opening.generate")
    }

    private var secondaryActionButton: some View {
        Button {
            if hasConfiguredModel {
                onComposeOffline()
            } else {
                onOpenModelConfig()
            }
        } label: {
            Label(
                hasConfiguredModel ? "离线合成序幕" : "配置模型",
                systemImage: hasConfiguredModel ? "doc.plaintext" : "key"
            )
            .font(.caption.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: LibraryAppearance.minimumControlHeight)
        }
        .buttonStyle(AppControlButtonStyle(
            foreground: appearance.secondary,
            surface: appearance.subtleSurface,
            border: appearance.edge.opacity(0.8),
            cornerRadius: 14
        ))
        .disabled(hasConfiguredModel ? !canGenerate : isStartingStory)
        .accessibilityIdentifier(hasConfiguredModel ? "story.setup.opening.offline" : "story.setup.opening.configModel")
    }
}

// MARK: - Setup Step Progress Bar

@MainActor
private struct StorySetupStepProgressBar: View {
    let currentStep: Int
    let stepTitles: [String]
    let canJumpToQuestionnaire: Bool
    let canJumpToOpening: Bool
    let appearance: LibraryAppearance
    let onSelectStep: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(Array(stepTitles.enumerated()), id: \.offset) { idx, title in
                    let isCurrent = idx == currentStep
                    let isCompleted = idx < currentStep
                    let isEnabled = idx == 0 || (idx == 1 && canJumpToQuestionnaire) || (idx == 2 && canJumpToOpening)
                    Button {
                        if isEnabled {
                            onSelectStep(idx)
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text("\(idx + 1)")
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .foregroundStyle(isCurrent || isCompleted ? (appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white) : appearance.secondary)
                                .frame(width: 18, height: 18)
                                .background(
                                    isCurrent ? appearance.accent : (isCompleted ? appearance.accent.opacity(0.65) : appearance.subtleSurface),
                                    in: Circle()
                                )
                            Text(title)
                                .font(.caption.weight(isCurrent ? .semibold : .medium))
                                .foregroundStyle(isCurrent ? appearance.foreground : appearance.secondary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity)
                        .background(
                            isCurrent ? appearance.accentSoft : appearance.surface.opacity(0.75),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(isCurrent ? appearance.accent.opacity(0.45) : appearance.edge.opacity(0.6), lineWidth: 0.75)
                                .allowsHitTesting(false)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(!isEnabled)
                    .opacity(isEnabled ? 1 : 0.5)
                }
            }

            GeometryReader { geo in
                let fraction = CGFloat(currentStep + 1) / CGFloat(max(1, stepTitles.count))
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(appearance.subtleSurface)
                    Capsule()
                        .fill(appearance.accent)
                        .frame(width: max(16, geo.size.width * fraction))
                }
            }
            .frame(height: 3)
            .accessibilityHidden(true)
        }
        .accessibilityIdentifier("story.setup.stepProgress")
    }
}

// MARK: - Independent AI Guided Questionnaire Step View

@MainActor
private struct StoryGuidedQuestionnaireStepView: View {
    let bookTitle: String
    let roleName: String
    let questions: [StoryImmersiveOpeningGenerator.Question]
    @Binding var answers: [String]
    @Binding var currentIndex: Int
    let isGeneratingQuestions: Bool
    let statusMessage: String?
    let hasConfiguredModel: Bool
    let appearance: LibraryAppearance
    let reduceMotion: Bool
    let onRegenerateQuestions: () -> Void
    let onBackToBookAndRole: () -> Void
    let onFinishQuestionnaire: () -> Void

    private var safeIndex: Int {
        guard !questions.isEmpty else { return 0 }
        return min(max(0, currentIndex), questions.count - 1)
    }

    private var activeQuestion: StoryImmersiveOpeningGenerator.Question? {
        guard questions.indices.contains(safeIndex) else { return nil }
        return questions[safeIndex]
    }

    private var primaryButtonForeground: Color {
        appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            headerRow

            if isGeneratingQuestions {
                loadingCard
            } else if let question = activeQuestion {
                questionCard(question: question, index: safeIndex)
            }

            navigationRow
        }
        .accessibilityIdentifier("story.setup.questionnaire.step")
    }

    private var headerRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Label("AI 角色提问引导", systemImage: "sparkles")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(appearance.accentSoft, in: Capsule())
                Spacer(minLength: 4)
                if !questions.isEmpty {
                    Text("第 \(safeIndex + 1) / \(questions.count) 题")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(appearance.secondary)
                }
            }
            Text("《\(bookTitle)》· \(roleName)")
                .font(.system(.headline, design: .serif).weight(.semibold))
                .foregroundStyle(appearance.foreground)
            if let statusMessage {
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var loadingCard: some View {
        VStack(spacing: 14) {
            ProgressView()
                .tint(appearance.accent)
            Text("正在结合原著开篇生成防剧透角色问题…")
                .font(.subheadline)
                .foregroundStyle(appearance.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.vertical, 36)
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.8), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    private func questionCard(question: StoryImmersiveOpeningGenerator.Question, index: Int) -> some View {
        let answerBinding = Binding<String>(
            get: { answers.indices.contains(index) ? answers[index] : "" },
            set: { newValue in
                while answers.count <= index {
                    answers.append("")
                }
                answers[index] = newValue
            }
        )
        return VStack(alignment: .leading, spacing: 14) {
            Text(question.question)
                .font(.system(.title3, design: .serif).weight(.semibold))
                .foregroundStyle(appearance.foreground)
                .fixedSize(horizontal: false, vertical: true)

            if !question.suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("快捷灵感（点选填入）")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(appearance.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(question.suggestions, id: \.self) { chip in
                                let isSelected = answerBinding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines) == chip
                                Button {
                                    StoryHaptics.selection()
                                    answerBinding.wrappedValue = chip
                                } label: {
                                    Text(chip)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(isSelected ? primaryButtonForeground : appearance.accent)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 7)
                                        .background(isSelected ? appearance.accent : appearance.accentSoft, in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }

            TextField("", text: answerBinding, axis: .vertical)
                .lineLimit(3...6)
                .font(.subheadline)
                .padding(12)
                .background(appearance.subtleSurface.opacity(0.8), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                        .allowsHitTesting(false)
                }

            if hasConfiguredModel {
                HStack {
                    Spacer(minLength: 0)
                    Button {
                        StoryHaptics.selection()
                        onRegenerateQuestions()
                    } label: {
                        Label("重新生成问题", systemImage: "arrow.clockwise")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
                .strokeBorder(appearance.accent.opacity(0.32), lineWidth: 0.8)
                .allowsHitTesting(false)
        }
        .shadow(color: appearance.cardShadow, radius: 6, x: 0, y: 2)
    }

    private var navigationRow: some View {
        let isLastQuestion = safeIndex >= max(0, questions.count - 1)
        return HStack(spacing: 12) {
            Button {
                StoryHaptics.selection()
                if safeIndex > 0 {
                    if reduceMotion {
                        currentIndex = safeIndex - 1
                    } else {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                            currentIndex = safeIndex - 1
                        }
                    }
                } else {
                    onBackToBookAndRole()
                }
            } label: {
                Text(safeIndex > 0 ? "上一题" : "返回选书")
                    .font(.subheadline.weight(.medium))
                    .frame(maxWidth: .infinity, minHeight: 46)
            }
            .buttonStyle(AppControlButtonStyle(
                foreground: appearance.secondary,
                surface: appearance.subtleSurface.opacity(0.8),
                border: appearance.edge.opacity(0.7),
                cornerRadius: 16
            ))
            .disabled(isGeneratingQuestions)

            Button {
                StoryHaptics.selection()
                if isLastQuestion {
                    onFinishQuestionnaire()
                } else {
                    if reduceMotion {
                        currentIndex = safeIndex + 1
                    } else {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.86)) {
                            currentIndex = safeIndex + 1
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(isLastQuestion ? "生成专属开场白" : "下一题")
                        .font(.subheadline.weight(.semibold))
                    Image(systemName: isLastQuestion ? "sparkles" : "arrow.right")
                        .font(.caption.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, minHeight: 46)
            }
            .buttonStyle(AppControlButtonStyle(
                foreground: primaryButtonForeground,
                surface: appearance.accent,
                cornerRadius: 16
            ))
            .disabled(isGeneratingQuestions)
            .accessibilityIdentifier(isLastQuestion ? "story.setup.questionnaire.finish" : "story.setup.questionnaire.next")
        }
    }
}
