import Foundation
import ReaderDomain
import SwiftUI

/// Local story launch and resume flow under Explore -> AI Story.
/// Book selection uses local recommendations unless the player opts into remote analysis.
@MainActor
struct StoryLaunchView: View {
    private enum Route: Equatable {
        case hub
        case setup
        case session(StorySession)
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

    @State private var creation = StoryCreationDraft()
    @AppStorage("story.autoAnalyzeSelectedBook") private var autoAnalyzeBook = false
    @State private var adjustedAxes: Set<StoryPersonalityAxis> = []
    private var selectedBookID: String? { creation.book?.id }
    @State private var isChoosingBook = false
    @State private var roleKind: StoryRoleKind = .canon
    @State private var roleName: String = ""
    @State private var profileGender: String = ""
    @State private var profileAge: String = ""
    @State private var profileAppearanceNote: String = ""
    @State private var profileInitialRelationship: String = ""
    @State private var personalityCompass: StoryPersonalityCompass = StoryPersonalityCompass()
    @State private var openingCompanion: StoryOpeningCompanion = StoryOpeningCompanion()
    @State private var worldIntel: (result: StoryWorldDeconstructionResult, source: String)?
    private var worldDeconstruction: StoryWorldDeconstructionResult? { worldIntel?.result }
    @State private var isDeconstructingWorld = false
    @State private var deconstructionError: String? = nil
    @State private var deconstructionTask: Task<Void, Never>? = nil
    @State private var analysisRequestID: UUID?
    @State private var wizardPage: StorySetupWizardPage = .bookAndIdentity
    @State private var wizardTransitionForward = true
    @State private var isOpeningPreviewExpanded = false
    @State private var expandedBuildSections: Set<StoryBuildSection> = [.attributes]
    @State private var profileIdentity: String = ""
    @State private var profilePersonality: String = ""
    @State private var profileBackground: String = ""
    @State private var profileEntryHook: String = ""
    @State private var savedCardTemplates: [StoryCharacterCardTemplate] = []
    @State private var isPresentingCardTemplatePicker = false
    @State private var premise: String = ""
    @AppStorage("story.globalPresetID") private var globalPresetID = ""
    @AppStorage("story.globalPresetDisabled") private var globalPresetDisabled = false
    @State private var isGeneratingOpening = false
    @State private var streamingOpening: String?
    @State private var openingGenerationError: String?
    @State private var openingStatusMessage: String?
    @State private var activeOpeningRequestID: UUID?
    @State private var openingTask: Task<Void, Never>?
    @State private var modelConfig: StoryModelConfiguration?
    @State private var isPresentingConfigCenter = false
    @State private var isPresentingFreeStory = false
    @State private var isPresentingChatImport = false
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
    @State private var navigationTheme: StoryWorldTheme?
    @State private var latestSequences: [UUID: Int] = [:]
    @State private var shelfThemes: [UUID: StoryWorldTheme] = [:]

    @FocusState private var focusedField: FocusField?
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var selectedBook: LibraryBook? {
        guard let selectedBookID else { return nil }
        return model.books.first { $0.id == selectedBookID && StoryCreationDraft.BookKey($0) == creation.book }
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
        creation.world.build.opening.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var currentBuildLedger: StoryCharacterBuildLedger { creation.world.build.ledger }

    private var composedProfile: StoryCharacterProfile? {
        let profile = StoryCharacterProfile(
            gender: trimmedGender,
            age: trimmedAge,
            attributes: creation.world.build.attributes,
            identity: trimmedIdentity,
            personality: trimmedPersonality,
            background: trimmedBackground,
            entryHook: trimmedEntryHook,
            worldGenre: worldDeconstruction?.worldGenre.rawValue ?? "",
            race: creation.world.race.trimmingCharacters(in: .whitespacesAndNewlines),
            origin: creation.world.origin.trimmingCharacters(in: .whitespacesAndNewlines),
            appearanceNote: profileAppearanceNote.trimmingCharacters(in: .whitespacesAndNewlines),
            initialRelationship: profileInitialRelationship.trimmingCharacters(in: .whitespacesAndNewlines),
            difficulty: creation.world.build.difficulty,
            pickedTraits: creation.world.build.pickedTraits,
            rolledTraits: creation.world.build.rolledTraits,
            pickedKeepsakes: creation.world.build.pickedKeepsakes,
            rolledKeepsakes: creation.world.build.rolledKeepsakes,
            rollTicketsSpent: creation.world.build.rollTicketsSpent,
            misfortuneCompensation: creation.world.build.misfortuneCompensation,
            personalityCompass: personalityCompass,
            companion: openingCompanion.enabled ? openingCompanion : nil,
            realm: creation.world.build.realm
        )
        return profile
    }

    private var composedPremiseSummary: String {
        composedProfile?.novelPremise(note: trimmedPremise) ?? trimmedPremise
    }

    private var enabledPresetID: String? {
        let trimmed = globalPresetID.trimmingCharacters(in: .whitespacesAndNewlines)
        return globalPresetDisabled || trimmed.isEmpty ? nil : trimmed
    }

    private var compassProgress: String {
        let answered = adjustedAxes.filter { personalityCompass[$0].enabled }.count
        return "性情罗盘已调整 \(answered)/\(StoryPersonalityAxis.allCases.count) 轴"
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
            || isPresentingFreeStory
            || isPresentingChatImport
            || isPresentingModelConfig
            || isPresentingCardTemplatePicker
            || isChoosingBook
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
        return StoryResolvedStyle.resolve(world: navigationTheme ?? StoryWorldTheme.resolve(session: active), base: appearance)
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
        .sheet(isPresented: $isPresentingFreeStory) {
            if let service = model.service {
                StoryTavernLaunchView(service: service, books: model.books) { created in
                    isPresentingFreeStory = false
                    receiveNewConversation(created)
                }
                .tint(appearance.accent)
            }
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
                    receiveNewConversation(created)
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
            Text("《\(target.bookTitle)》 · \(conversationSubtitle(target))\(forkSuffix)\n创建时间：\(target.createdAt.formatted(date: .numeric, time: .shortened))\n\n将永久删除这段故事及其中所有已保存回合。书架原书、阅读书签和卡库原件会保留。")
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
            if route == .setup, let selectedBookID {
                selectSetupBook(currentBooks.first { $0.id == selectedBookID })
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
        .onChange(of: autoAnalyzeBook) { _ in
            guard route == .setup, selectedBook != nil else { return }
            triggerWorldDeconstruction()
        }
    }

    // MARK: - Hub View

    private var hubContent: some View { shelfScroll }

    private func receiveNewConversation(_ session: StorySession) {
        guard isViewActive, isRouteActive else { return }
        loadGeneration = UUID()
        loadTask?.cancel()
        isLoadingSessions = false
        sessions.removeAll { $0.id == session.id }
        sessions.insert(session, at: 0)
        hasLoadedSessions = true
        loadErrorMessage = nil
        openSession(session)
    }

    private var conversationActions: some View {
        StoryFittingRow(spacing: 10, stackedSpacing: 10) {
            StoryLaunchChoice(appearance: appearance, title: "角色卡或空白开局",
                              detail: "自由对话与群聊", symbol: "person.2") {
                isPresentingFreeStory = true
            }
            .accessibilityIdentifier("story.action.tavern")
            StoryLaunchChoice(appearance: appearance, title: "导入聊天",
                              detail: "JSONL 文件", symbol: "square.and.arrow.down") {
                isPresentingChatImport = true
            }
            .accessibilityIdentifier("story.action.importChat")
        }
        .disabled(deletingSessionID != nil)
        .sheet(isPresented: $isPresentingChatImport) {
            if let service = model.service {
                StoryChatImportView(service: service) { created in
                    isPresentingChatImport = false
                    receiveNewConversation(created)
                }
                .tint(appearance.accent)
            }
        }
    }

    private var shelfScroll: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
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
                        conversationActions
                    } else {
                        newStoryActionRow
                        conversationActions
                        if let latest = sessions.first {
                            VStack(alignment: .leading, spacing: 10) {
                                sectionHeader(title: "继续游玩", badge: nil)
                                sessionItemContainer(latest, isLatest: true).id(latest.id)
                            }
                        }
                    }
                }

                hubStatusRow
                if model.service != nil && !sessions.isEmpty {
                    sessionsSection
                }
            }
            .padding(.horizontal, LibraryAppearance.horizontalInset)
            .padding(.top, 12)
            .padding(.bottom, 28)
        }
    }

    private func refreshHubRoleStatus() {
        modelConfig = try? StoryModelVault.load()
    }

    private var hubStatusRow: some View {
        let hasPreset = enabledPresetID != nil
        let modelStatus = modelConfig == nil ? "主对话未配置" : "主对话已配置"
        let presetStatus = hasPreset ? "预设已启用" : globalPresetDisabled ? "预设已关闭" : "默认预设"
        return Button {
            isPresentingConfigCenter = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: StorySafeSymbol.resolved("dial.medium", fallback: "slider.horizontal.3"))
                    .foregroundStyle(appearance.accent)
                    .accessibilityHidden(true)
                Text("\(modelStatus) · \(presetStatus)")
                    .foregroundStyle(appearance.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .foregroundStyle(appearance.secondary)
                    .accessibilityHidden(true)
            }
            .font(.footnote.weight(.medium))
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("查看模型与预设状态，打开故事配置中心")
        .accessibilityValue("\(modelStatus)，\(presetStatus)")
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
            StoryWorldEmptyState(motif: .plain, tint: appearance.accent,
                                 title: "第一卷，等你落笔",
                                 subtitle: "从小说、角色卡或空白对话开始。也可以导入已有聊天。")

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
        StoryLaunchChoice(appearance: appearance, title: "从小说新建故事",
                          detail: "从书架选书，设定主角与开场", symbol: "book", featured: true) {
            openSetup(preselectedBookID: nil)
        }
        .accessibilityHint("选择小说与角色，开启一段新故事")
        .accessibilityIdentifier("story.action.new")
    }

    private var sessionsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            if sessions.count > 1 {
                sectionHeader(title: "其他故事", badge: "\(sessions.count - 1)")
                ForEach(Array(sessions.dropFirst())) { item in
                    sessionItemContainer(item, isLatest: false).id(item.id)
                }
            }

            Text("删除书架原书会清除绑定该书的故事。未绑定小说的对话不受影响。")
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
        let world = shelfThemes[item.id] ?? StoryWorldTheme.resolve(session: item)
        let style = StoryResolvedStyle.resolve(world: world, base: appearance)
        return ZStack(alignment: .topTrailing) {
            Button {
                openSession(item)
            } label: {
                sessionRowCard(item, style: style, isLatest: isLatest, isDeleting: isDeletingThis)
            }
            .buttonStyle(StoryShelfPressStyle())
            .disabled(deletingSessionID != nil)
            .accessibilityLabel(
                "继续故事，\(item.bookTitle)，\(conversationSubtitle(item))"
                + (StorySessionTheaterView.forkBadgeLabel(for: item.forkSequence).map { "，\($0)" } ?? "")
            )
            .accessibilityValue(latestSequences[item.id].map { $0 == 0 ? "序幕" : "第 \($0) 幕" } ?? "")
            .accessibilityHint("打开已保存的故事")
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
                            .foregroundStyle(style.secondary)
                    }
                }
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .disabled(deletingSessionID != nil)
            .padding(.top, 10)
            .padding(.trailing, 10)
            .accessibilityLabel("更多操作，\(item.bookTitle)，\(item.roleName)")
            .accessibilityIdentifier("story.session.menu.\(item.id.uuidString)")
        }
    }

    private struct StoryShelfPressStyle: ButtonStyle {
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .offset(y: configuration.isPressed && !reduceMotion ? -2 : 0)
                .opacity(configuration.isPressed ? 0.88 : 1)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
        }
    }

    private func sessionRowCard(_ item: StorySession, style: StoryResolvedStyle, isLatest: Bool, isDeleting: Bool) -> some View {
        let sequence = latestSequences[item.id]
        return HStack(spacing: 16) {
            VStack(spacing: 5) {
                Text(String(item.roleName.prefix(1)))
                    .font(.system(size: 24, weight: .semibold, design: .serif)).lineLimit(1)
                Image(systemName: StorySafeSymbol.resolved(style.worldMotif.symbol, fallback: "book.closed"))
                    .font(.system(size: 10, weight: .medium))
            }
            .foregroundStyle(style.accent)
            .frame(width: 48, height: 66)
            .background(style.accent.opacity(style.isDark ? 0.09 : 0.055), in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 5).strokeBorder(style.accent.opacity(0.38), lineWidth: 0.5).padding(3)
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text(item.bookTitle)
                    .font(.system(isLatest ? .title3 : .headline, design: .serif).weight(.semibold))
                    .foregroundStyle(style.foreground).lineLimit(2)
                Text(conversationSubtitle(item)).font(.subheadline).foregroundStyle(style.secondary)
                HStack(spacing: 8) {
                    let branch = StorySessionTheaterView.forkBadgeLabel(for: item.forkSequence)
                    let act = sequence.map { $0 == 0 ? "序幕" : "第 \($0) 幕" }
                    Text([branch, act].compactMap { $0 }.joined(separator: " · "))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.caption.monospacedDigit()).foregroundStyle(style.accent)
                if sequence == 0, let text = item.displayOpening ?? (item.opening.isEmpty ? nil : item.opening) {
                    Text(String(text.prefix(80))).font(.footnote).foregroundStyle(style.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 18).padding(.trailing, 42).padding(.vertical, isLatest ? 20 : 14)
        .background(style.surface)
        .overlay(alignment: .leading) { Rectangle().fill(style.accent).frame(width: isLatest ? 5 : 3) }
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contentShape(Rectangle())
        .opacity(isDeleting ? 0.55 : 1.0)
    }

    private func conversationSubtitle(_ item: StorySession) -> String {
        guard item.profile?.cast != nil || item.isStandalone else { return "\(Self.roleKindTitle(item.roleKind)) · \(item.roleName)" }
        if let count = item.profile?.cast?.presentMembers.count, count > 1 {
            return "\(item.interactionMode.title) · \(item.playerName) 与 \(count) 位角色"
        }
        return "\(item.interactionMode.title) · \(item.playerName) 与 \(item.characterName)"
    }

    // MARK: - Setup 4-Page Immersive Wizard

    private var wizardPageTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .asymmetric(
            insertion: .offset(x: wizardTransitionForward ? 22 : -22, y: 0).combined(with: .opacity),
            removal: .offset(x: wizardTransitionForward ? -12 : 12, y: 0).combined(with: .opacity)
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
        .storyKeyboardDismissible()
    }

    private var wizardPage2Content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                StoryPersonalityCompassCard(
                    compass: $personalityCompass,
                    adjustedAxes: $adjustedAxes,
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
                        Text("正在整理世界情报，下一步将显示种族与出身推荐…")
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
        .storyKeyboardDismissible()
    }

    private var wizardPage3Content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if selectedBook != nil {
                    StoryWorldIntelCard(
                        result: worldDeconstruction,
                        source: worldIntel?.source,
                        isLoading: isDeconstructingWorld,
                        errorMessage: deconstructionError,
                        appearance: appearance,
                        onDeconstruct: { triggerWorldDeconstruction(forceRefresh: true) }
                    )
                }
                StorySetupRaceOriginSection(
                    worldDeconstruction: worldDeconstruction,
                    source: worldIntel?.source,
                    isDeconstructingWorld: isDeconstructingWorld,
                    profileRace: $creation.world.race,
                    profileOrigin: $creation.world.origin,
                    appearance: appearance,
                    primaryButtonForeground: primaryButtonForeground
                )
                StorySetupRealmSection(
                    realmOptions: worldDeconstruction?.realmOptions ?? [],
                    selectedRealm: $creation.world.build.realm,
                    difficulty: creation.world.build.difficulty,
                    remainingPoints: currentBuildLedger.remainingPoints,
                    appearance: appearance,
                    primaryButtonForeground: primaryButtonForeground
                )
            }
            .padding(.horizontal, LibraryAppearance.horizontalInset)
            .padding(.top, 12)
            .padding(.bottom, 28)
        }
        .storyKeyboardDismissible()
    }

    private var wizardPage4Content: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    buildPreview(proxy: proxy)
                    buildSections
                }
                .padding(.horizontal, LibraryAppearance.horizontalInset)
                .padding(.vertical, 12)
            }
            .storyKeyboardDismissible()
        }
    }

    private func buildPreview(proxy: ScrollViewProxy) -> some View {
        let identity = [creation.world.race, creation.world.origin].filter { !$0.isEmpty }.joined(separator: " · ")
        return VStack(alignment: .leading, spacing: 8) {
            Text(trimmedRoleName.isEmpty ? "未命名角色" : trimmedRoleName)
                .font(.system(.title3, design: .serif).weight(.bold))
            if let selectedBook {
                Label("《\(selectedBook.title)》", systemImage: "book.closed")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(appearance.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(identity.isEmpty ? "尚未填写出身 · 可选" : identity).font(.subheadline)
            Text("特质 \(creation.world.build.pickedTraits.count + creation.world.build.rolledTraits.count) · 奇物 \(creation.world.build.pickedKeepsakes.count + creation.world.build.rolledKeepsakes.count) · \(openingCompanion.enabled ? "结伴出发" : "独自出发")")
                .font(.caption).foregroundStyle(appearance.secondary)
            if selectedBook == nil || trimmedRoleName.isEmpty {
                Button("补全选书与身份") { navigateWizard(to: .bookAndIdentity) }
            } else if openingCompanion.enabled && openingCompanion.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button("补充同行者姓名") {
                    expandedBuildSections.insert(.companion)
                    proxy.scrollTo(StoryBuildSection.companion, anchor: .top)
                }
            } else if creation.world.race.isEmpty || creation.world.origin.isEmpty {
                Button("补充出身（可选）") { navigateWizard(to: .raceAndOrigin) }
            }
            if isDeconstructingWorld {
                Text("世界情报正在整理，可继续整备。")
                    .font(.caption).foregroundStyle(appearance.secondary)
            }
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.accentSoft, in: RoundedRectangle(cornerRadius: 16))
    }

    private var buildSections: some View {
        VStack(alignment: .leading, spacing: 12) {
            StoryBuildDisclosure(section: .attributes, expanded: $expandedBuildSections, summary: creation.world.build.difficulty.title) {
                VStack(alignment: .leading, spacing: 12) {
                    StoryCharacterAttributesAllocatorView(
                        attributes: $creation.world.build.attributes,
                        appearance: appearance,
                        compact: true,
                        useExternalBudget: true,
                        budgetRemaining: currentBuildLedger.remainingPoints,
                        budgetHint: "六维属性（共享 \(creation.world.build.difficulty.title) 难度总预算）",
                        defaultResetAttributes: creation.world.build.difficulty.defaultAttributes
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
            }
            StoryBuildDisclosure(section: .traits, expanded: $expandedBuildSections,
                                 summary: "已选 \(creation.world.build.pickedTraits.count + creation.world.build.rolledTraits.count)") {
                StoryCharacterTraitsBuildPanel(
                    difficulty: creation.world.build.difficulty,
                    ledger: currentBuildLedger,
                    pickedTraits: $creation.world.build.pickedTraits,
                    rolledTraits: $creation.world.build.rolledTraits,
                    rollTicketsSpent: $creation.world.build.rollTicketsSpent,
                    misfortuneCompensation: $creation.world.build.misfortuneCompensation,
                    appearance: appearance
                )
            }
            StoryBuildDisclosure(section: .keepsakes, expanded: $expandedBuildSections,
                                 summary: "已选 \(creation.world.build.pickedKeepsakes.count + creation.world.build.rolledKeepsakes.count)") {
                StoryCharacterKeepsakesBuildPanel(
                    difficulty: creation.world.build.difficulty,
                    ledger: currentBuildLedger,
                    recommendedKeepsakes: worldDeconstruction?.keepsakes ?? [],
                    pickedKeepsakes: $creation.world.build.pickedKeepsakes,
                    rolledKeepsakes: $creation.world.build.rolledKeepsakes,
                    rollTicketsSpent: $creation.world.build.rollTicketsSpent,
                    appearance: appearance
                )
            }
            StoryBuildDisclosure(section: .companion, expanded: $expandedBuildSections,
                                 summary: openingCompanion.enabled ? openingCompanion.name : "未启用") {
                StoryOpeningCompanionCard(companion: $openingCompanion, appearance: appearance)
            }
            Group {
                DisclosureGroup(isExpanded: $isOpeningPreviewExpanded) {
                    immersiveOpeningSection
                        .padding(.top, 10)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: StorySafeSymbol.resolved("text.book.closed", fallback: "book.closed"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(appearance.accent)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("自定义序幕与开篇预览（选填）")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(appearance.foreground)
                            Text(trimmedCustomOpening.isEmpty ? StoryOpeningPreviewCopy.emptyDraft : "已填写自定义序幕（\(trimmedCustomOpening.count) 字）")
                                .font(.caption)
                                .foregroundStyle(appearance.secondary)
                                .fixedSize(horizontal: false, vertical: true)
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
        }
        .tint(appearance.accent)
        .padding(.bottom, 16)
    }

    private var bookSelectionSection: some View {
        let titleCounts = Dictionary(grouping: model.books, by: \.title).mapValues(\.count)
        return VStack(alignment: .leading, spacing: 12) {
            StoryFittingRow(stackedSpacing: 4) {
                sectionHeader(title: selectedBook == nil ? "选择小说" : "已选小说", badge: nil)
                    .frame(maxWidth: .infinity, alignment: .leading)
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

            Toggle(isOn: $autoAnalyzeBook) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("选书后自动联网拆书").font(.subheadline.weight(.medium))
                    Text(autoAnalyzeBook
                         ? "无缓存时会向拆书模型发送书名、目录、开篇和设定片段，可能产生费用。"
                         : "当前使用已有情报或本地推荐，可在第三步手动拆书。开启后会向模型发送书名、目录、开篇和设定片段，可能产生费用。")
                        .font(.caption).foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(appearance.accent)
            .accessibilityIdentifier("story.setup.autoAnalyzeBook")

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

            if let selectedBook {
                bookChoiceRow(
                    selectedBook, selected: true,
                    showsEditionDetails: (titleCounts[selectedBook.title] ?? 0) > 1
                )
            } else if model.books.isEmpty {
                emptyShelfSetupCard
            } else {
                VStack(spacing: 8) {
                    if model.books.count > 3 {
                        Text("最近阅读或入架")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    ForEach(model.books.prefix(3)) { book in
                        bookChoiceRow(
                            book, selected: false,
                            showsEditionDetails: (titleCounts[book.title] ?? 0) > 1
                        )
                    }
                    Button {
                        focusedField = nil
                        isChoosingBook = true
                    } label: {
                        Label("全部小说与搜索（\(model.books.count)）", systemImage: "magnifyingglass")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(appearance.accent)
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isStartingStory || isGeneratingOpening || model.importing)
                }
            }
        }
        .sheet(isPresented: $isChoosingBook) {
            StoryBookPickerSheet(
                appearance: appearance,
                model: model,
                prompt: "选择故事背景。换书保留角色名，出身、整备和序幕按书暂存。",
                selectedBookID: selectedBookID
            ) { book in
                isChoosingBook = false
                chooseBook(book)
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

    private func chooseBook(_ book: LibraryBook) {
        guard !isStartingStory, !isGeneratingOpening, !model.importing,
              let current = model.books.first(where: { $0.id == book.id }), current.versionID == book.versionID else { return }
        focusedField = nil
        startErrorMessage = nil
        importStatusBanner = nil
        if reduceMotion {
            selectSetupBook(current)
        } else {
            withAnimation(ReaderMotion.selectionFeedback) { selectSetupBook(current) }
        }
    }

    private func bookChoiceRow(_ book: LibraryBook, selected: Bool, showsEditionDetails: Bool) -> some View {
        Button {
            if selected {
                focusedField = nil
                isChoosingBook = true
            } else {
                chooseBook(book)
            }
        } label: {
            StoryFittingRow(spacing: 12) {
                StoryBookChoiceLabel(
                    book: book, appearance: appearance, coverLoader: model.coverLoader,
                    showsEditionDetails: showsEditionDetails
                )
                if selected {
                    Label("换书", systemImage: "arrow.triangle.2.circlepath")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(appearance.accent)
                        .frame(minHeight: 44)
                }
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
        .disabled(isStartingStory || isGeneratingOpening || model.importing)
        .accessibilityValue(selected ? "已选择" : "未选择")
        .accessibilityHint(selected ? "换书或搜索全部小说" : "选择这本小说")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("story.setup.book.\(book.id)")
    }

    private var roleSetupSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeader(
                title: "角色铸印",
                badge: adjustedAxes.isEmpty ? nil : compassProgress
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
                            .fixedSize(horizontal: false, vertical: true)
                        Text(selectedBook.map { "即将踏入《\($0.title)》" } ?? "选择一本小说后即可生成星印开局")
                            .font(.caption)
                            .foregroundStyle(appearance.secondary)
                            .fixedSize(horizontal: false, vertical: true)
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
                    StoryFittingRow(stackedSpacing: 2) {
                        Text("角色名（必填）")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(appearance.foreground)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button {
                            focusedField = nil
                            savedCardTemplates = (try? StoryCharacterCardStore.load()) ?? []
                            StoryHaptics.selection()
                            isPresentingCardTemplatePicker = true
                        } label: {
                            Label("载入角色卡", systemImage: "rectangle.stack")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(appearance.accent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(appearance.accentSoft, in: RoundedRectangle(cornerRadius: 12))
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(isStartingStory || isGeneratingOpening)
                        .accessibilityIdentifier("story.setup.loadCardTemplate")
                    }

                    TextField("角色名", text: $roleName)
                    .accessibilityLabel("角色名（必填）")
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
                    Text("开局难度（各难度分别保留整备与序幕）")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(appearance.foreground)
                    let columns = dynamicType.isAccessibilitySize ? 1 : (dynamicType > .large ? 2 : 4)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: columns), spacing: 6) {
                        ForEach(StoryCharacterDifficulty.allCases, id: \.rawValue) { diff in
                            let selected = creation.world.build.difficulty == diff
                            Button {
                                guard creation.world.build.difficulty != diff else { return }
                                StoryHaptics.selection()
                                cancelActiveOpeningGeneration()
                                creation.world.selectDifficulty(diff)
                                openingStatusMessage = nil
                                openingGenerationError = nil
                            } label: {
                                VStack(spacing: 2) {
                                    Text(diff.title)
                                        .font(.caption.weight(.bold))
                                    Text(diff.pointBudget.map { "\($0)点" } ?? "∞")
                                        .font(.caption2.monospacedDigit())
                                }
                                .foregroundStyle(selected ? primaryButtonForeground : appearance.foreground)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.vertical, 6)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(selected ? appearance.accent : appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected ? .isSelected : [])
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
            customOpeningText: Binding(
                get: { streamingOpening ?? creation.world.build.opening },
                set: { text in
                    creation.world.build.opening = text
                    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        creation.world.build.dossier = nil
                        openingStatusMessage = nil
                    }
                }
            ),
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
                creation.world.build.replaceOpening("")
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
        return "先在本地保存故事。\(StoryOpeningPreviewCopy.emptyDraft)"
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
                if active.isStandalone { isPresentingFreeStory = true }
                else { openSetup(preselectedBookID: matchingBook) }
            },
            onRequestDelete: {
                requestDeleteSession(active)
            },
            onForkedSession: { forked in
                handleForkedSession(forked)
            },
            onResolvedRecipeChange: { resolved in
                if case .session(let current) = route, current.id == active.id {
                    navigationTheme = resolved
                    shelfThemes[current.id] = resolved
                }
            }
        )
        .id(active.id)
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
        creation = StoryCreationDraft()
        expandedBuildSections = [.attributes]
        roleKind = .canon
        roleName = ""
        profileGender = ""
        profileAge = ""
        profileAppearanceNote = ""
        profileInitialRelationship = ""
        personalityCompass = StoryPersonalityCompass()
        adjustedAxes = []
        openingCompanion = StoryOpeningCompanion()
        stopBookAnalysis()
        worldIntel = nil
        deconstructionError = nil
        wizardPage = .bookAndIdentity
        wizardTransitionForward = true
        isOpeningPreviewExpanded = false
        profileIdentity = ""
        profilePersonality = ""
        profileBackground = ""
        profileEntryHook = ""
        premise = ""
        openingGenerationError = nil
        openingStatusMessage = nil
        startErrorMessage = nil
        importStatusBanner = nil
        pendingImportTicket = nil
        navigationTheme = nil
        route = .setup
        if let preselectedBookID {
            selectSetupBook(model.books.first { $0.id == preselectedBookID })
        }
    }

    private func applyCardTemplateInSetup(_ template: StoryCharacterCardTemplate) {
        if roleName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            roleName = template.name
        }
        profileGender = template.gender
        profileAge = template.age
        if let templateAttrs = template.attributes {
            creation.world.build.attributes = templateAttrs
        }
        profileIdentity = template.identity
        profilePersonality = template.personality
        profileBackground = template.background
        profileEntryHook = template.entryHook
        StoryHaptics.success()
    }

    private func selectSetupBook(_ book: LibraryBook?) {
        let next = book.map(StoryCreationDraft.BookKey.init)
        guard next != creation.book else { return }
        cancelActiveOpeningGeneration()
        stopBookAnalysis()
        creation.selectBook(next)
        worldIntel = nil
        deconstructionError = nil
        openingStatusMessage = nil
        openingGenerationError = nil
        isOpeningPreviewExpanded = false
        if book != nil { triggerWorldDeconstruction() }
    }

    private func stopBookAnalysis() {
        analysisRequestID = nil
        deconstructionTask?.cancel()
        deconstructionTask = nil
        isDeconstructingWorld = false
    }

    private func triggerWorldDeconstruction(forceRefresh: Bool = false) {
        guard let service = model.service, let book = selectedBook else { return }
        let targetBookID = book.id
        stopBookAnalysis()
        deconstructionError = nil
        if !forceRefresh, let cached = StoryWorldDeconstructionCache.load(bookID: targetBookID) {
            worldIntel = (cached, "已有情报")
            return
        }
        let allowRemote = forceRefresh || autoAnalyzeBook
        let requestID = UUID()
        analysisRequestID = requestID
        isDeconstructingWorld = true
        deconstructionTask = Task { @MainActor in
            defer {
                if analysisRequestID == requestID {
                    isDeconstructingWorld = false
                    analysisRequestID = nil
                    deconstructionTask = nil
                }
            }
            do {
                let context = try await service.storyWorldDeconstructionContext(for: book)
                guard !Task.isCancelled, analysisRequestID == requestID else { return }
                guard allowRemote else {
                    worldIntel = (StoryWorldDeconstructor.offlineFallback(for: context), "本地推荐")
                    return
                }
                let config = StoryModelVault.resolveFeatureConfiguration(
                    for: .deconstruction,
                    fallback: (try? StoryModelVault.loadSummaryConfiguration()) ?? (try? StoryModelVault.load())
                )
                if let config {
                    let draft = try StoryWorldDeconstructor.prepareDraft(context: context, configuration: config)
                    let lease = StoryActiveRequestLifecycle.shared.begin(reason: "后台拆书")
                    let deconstructStart = ProcessInfo.processInfo.systemUptime
                    defer { StoryActiveRequestLifecycle.shared.end(lease) }
                    do {
                        let result = try await StoryWorldDeconstructor.deconstructForUI(draft)
                        let durationMs = Int((ProcessInfo.processInfo.systemUptime - deconstructStart) * 1000)
                        StoryRequestLogCenter.shared.recordSuccess(sessionID: nil, role: .deconstruction, durationMs: durationMs)
                        guard !Task.isCancelled, analysisRequestID == requestID else { return }
                        StoryWorldDeconstructionCache.save(result, bookID: targetBookID)
                        worldIntel = (result, "模型拆书")
                    } catch is CancellationError {
                        let durationMs = Int((ProcessInfo.processInfo.systemUptime - deconstructStart) * 1000)
                        StoryRequestLogCenter.shared.recordCancelled(sessionID: nil, role: .deconstruction, durationMs: durationMs)
                        throw CancellationError()
                    } catch {
                        let durationMs = Int((ProcessInfo.processInfo.systemUptime - deconstructStart) * 1000)
                        StoryRequestLogCenter.shared.recordFailure(sessionID: nil, role: .deconstruction, error: error, durationMs: durationMs)
                        throw error
                    }
                } else {
                    if worldIntel == nil {
                        worldIntel = (StoryWorldDeconstructor.offlineFallback(for: context), "本地推荐")
                    }
                    if forceRefresh { deconstructionError = "尚未配置拆书、摘要或主对话模型。" }
                    return
                }
                if forceRefresh {
                    StoryHaptics.success()
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, analysisRequestID == requestID else { return }
                deconstructionError = "整理世界情报失败：\(Self.safeStoryErrorMessage(error))"
                if worldIntel == nil, let context = try? await service.storyWorldDeconstructionContext(for: book),
                   !Task.isCancelled,
                   analysisRequestID == requestID {
                    worldIntel = (StoryWorldDeconstructor.offlineFallback(for: context), "本地推荐")
                }
            }
        }
    }

    private func openSession(_ session: StorySession) {
        StoryHaptics.selection()
        focusedField = nil
        cancelActiveStart()
        pendingImportTicket = nil
        hubAtmospherePulse &+= 1
        StorySessionPreferences.markPlayed(session.id)
        sessions = StorySessionPreferences.resumeFirst(sessions)
        navigationTheme = StoryWorldTheme.resolve(session: session)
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
        stopBookAnalysis()
        pendingImportTicket = nil
        importStatusBanner = nil
        startErrorMessage = nil
        openingGenerationError = nil
        openingStatusMessage = nil
        navigationTheme = nil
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
        selectSetupBook(event.book)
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

    nonisolated private static func resolveShelfThemes(_ sessions: [StorySession]) async -> [UUID: StoryWorldTheme] {
        var themes: [UUID: StoryWorldTheme] = [:]
        for session in sessions {
            guard !Task.isCancelled else { break }
            themes[session.id] = StoryWorldTheme.resolve(session: session)
        }
        return themes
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
            let drafts = StorySessionDraftCache.shared.snapshot()
            let loaded = try await service.store.storySessions()
            let sequences = (try? await service.store.storyLatestSequences()) ?? [:]
            let themes = await Self.resolveShelfThemes(loaded)
            guard isRouteActive, isViewActive, !Task.isCancelled, loadGeneration == generation else { return }
            StorySessionDraftCache.shared.discardDeleted(since: drafts, keeping: Set(loaded.map(\.id)))
            shelfThemes = themes
            latestSequences = sequences
            sessions = StorySessionPreferences.resumeFirst(loaded)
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
        let presetID = enabledPresetID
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
                    streamingOpening = nil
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
                    streamingOpening = ""
                    let lease = StoryActiveRequestLifecycle.shared.begin(reason: "编撰序幕")
                    let openingStart = ProcessInfo.processInfo.systemUptime
                    defer { StoryActiveRequestLifecycle.shared.end(lease) }
                    let openingResult: (opening: String, polishedDossier: String?)
                    do {
                        openingResult = try await StoryImmersiveOpeningGenerator.generateOpeningWithDossier(draft) { partial in
                            await MainActor.run {
                                guard isRouteActive, isViewActive, activeOpeningRequestID == requestID else { return }
                                let cleaned = partial.trimmingCharacters(in: .whitespacesAndNewlines)
                                if cleaned.isEmpty {
                                    openingStatusMessage = "正在为你打磨人物小传与造型细节…"
                                } else {
                                    streamingOpening = partial
                                    openingStatusMessage = "正在实时编撰专属序幕…"
                                }
                            }
                        }
                        let durationMs = Int((ProcessInfo.processInfo.systemUptime - openingStart) * 1000)
                        StoryRequestLogCenter.shared.recordSuccess(sessionID: nil, role: .opening, durationMs: durationMs)
                    } catch is CancellationError {
                        let durationMs = Int((ProcessInfo.processInfo.systemUptime - openingStart) * 1000)
                        StoryRequestLogCenter.shared.recordCancelled(sessionID: nil, role: .opening, durationMs: durationMs)
                        throw CancellationError()
                    } catch {
                        let durationMs = Int((ProcessInfo.processInfo.systemUptime - openingStart) * 1000)
                        StoryRequestLogCenter.shared.recordFailure(sessionID: nil, role: .opening, error: error, durationMs: durationMs)
                        throw error
                    }
                    guard isRouteActive, isViewActive, !Task.isCancelled, activeOpeningRequestID == requestID else { return }
                    creation.world.build.replaceOpening(openingResult.opening, dossier: openingResult.polishedDossier)
                    openingStatusMessage = openingResult.polishedDossier != nil
                        ? "已完成人物小传润色与专属序幕，可直接微调或进入剧场。"
                        : "已由模型生成专属序幕，可直接微调或进入剧场。"
                    StoryHaptics.success()
                } else {
                    let composed = StoryImmersiveOpeningGenerator.composeOfflineOpening(
                        excerpt: excerpt,
                        roleName: name,
                        premise: summaryPremise,
                        profile: profile
                    )
                    creation.world.build.replaceOpening(composed)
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
        streamingOpening = nil
        if isGeneratingOpening { openingStatusMessage = nil }
        openingTask?.cancel()
        openingTask = nil
        isGeneratingOpening = false
    }

    private func beginStartStory() {
        guard canSubmitStory, startTask == nil, let service = model.service, let book = selectedBook else { return }
        focusedField = nil
        cancelActiveOpeningGeneration()
        stopBookAnalysis()
        let name = trimmedRoleName
        let detail = composedPremiseSummary
        var profile = composedProfile
        if let polishedDossier = creation.world.build.dossier, !polishedDossier.isEmpty {
            profile?.polishedDossier = polishedDossier
        }
        let openingOverride: String? = trimmedCustomOpening.isEmpty ? nil : trimmedCustomOpening
        let kind = roleKind
        let presetID = enabledPresetID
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
                StorySessionPreferences.markPlayed(created.id)
                sessions.insert(created, at: 0)
                hasLoadedSessions = true
                loadErrorMessage = nil
                navigationTheme = StoryWorldTheme.resolve(session: created)
                latestSequences[created.id] = 0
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
                StorySessionDraftCache.shared.forget(target.id)
                StorySessionPreferences.forget(target.id)
                StoryCharacterAutoPortraitCoordinator.shared.cancel(sessionID: target.id)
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
                    navigationTheme = nil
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
        stopBookAnalysis()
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

// MARK: - Immersive Opening Preview Subview

private enum StoryOpeningPreviewCopy {
    static let emptyDraft = "序幕留空时，进入剧场后会自动编撰：已配主模型则联网，否则本地合成。可跳过。"
}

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
            StoryFittingRow {
                Text("沉浸开场白（可选）")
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
                Text(hasConfiguredModel
                     ? "可根据原著开篇与角色档案生成序幕，也可以在下方自行编写。"
                     : "可离线合成序幕，也可以先配置主对话模型再生成。")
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
