import Foundation
import ReaderDomain
import SwiftUI

@MainActor
final class StoryModelRoleDraftStore: ObservableObject {
    struct AuxiliaryDraft {
        var isHydrated = false
        var runtime = StoryModelRuntimeSettings.default
        var endpointText = ""
        var modelText = ""
        var apiKeyText = ""
        var approvedHTTPEndpoint: String?
        var preserveKeyAcrossOriginChange = false
        var reuseSummaryKey = false
        var reuseChatKey = false
        var directStorySend = false
    }

    struct ImageDraft {
        var isHydrated = false
        var endpointText = ""
        var modelText = ""
        var apiKeyText = ""
        var approvedHTTPEndpoint: String?
        var reuseChatKeyOnSave = false
        var preserveKeyAcrossOriginChange = false
    }

    @Published var summary = AuxiliaryDraft()
    @Published var image = ImageDraft()
}

/// Native iOS 16.6 SwiftUI BYOK model configuration sheet.
/// Reads/writes only via `StoryModelVault` static synchronous APIs; normalizes HTTP/HTTPS endpoints
/// via `StoryModelVault.normalizedEndpoint(_:)` with explicit per-address HTTP confirmation.
@MainActor
struct StoryModelConfigSheet: View {
    let appearance: LibraryAppearance
    let onSaved: (StoryModelConfiguration?) -> Void

    private enum RoleTab: String, CaseIterable, Identifiable {
        case chat = "主对话"
        case summary = "摘要/任务"
        case image = "生图模型"

        var id: String { rawValue }
    }

    private let startingRole: StoryDirectorRouting.Role?
    @State private var selectedTab: RoleTab

    init(appearance: LibraryAppearance, startingAt role: StoryDirectorRouting.Role? = nil,
         onSaved: @escaping (StoryModelConfiguration?) -> Void) {
        self.appearance = appearance
        self.onSaved = onSaved
        startingRole = role
        let tab: RoleTab
        switch role {
        case .image: tab = .image
        case .director, .summary: tab = .summary
        case .chat, nil: tab = .chat
        }
        _selectedTab = State(initialValue: tab)
    }

    @StateObject private var roleDrafts = StoryModelRoleDraftStore()
    @State private var hasSavedChatKey = false
    @State private var preserveKeyAcrossOriginChange = false
    @State private var roleRefreshID = UUID()
    @State private var summaryModelName: String?
    @State private var imageModelName: String?
    @State private var existingConfig: StoryModelConfiguration?
    @State private var endpointText: String = ""
    @State private var programmaticEndpointSnapshot: String?
    @State private var programmaticModelSnapshot: String?
    @State private var approvedHTTPEndpoint: String?
    @State private var modelNameText: String = ""
    @State private var apiKeyText: String = ""
    @State private var directStorySendEnabled = false
    @State private var streamEnabled = StoryModelRuntimeSettings.default.streamEnabled
    @State private var protocolSettings = StoryModelProtocolSettings()
    @State private var mergeAdjacentSystemMessages = StoryModelRuntimeSettings.default.mergeAdjacentSystemMessages
    @State private var promptPostProcessing = StoryModelRuntimeSettings.default.promptPostProcessing
    @State private var firstTokenTimeoutText = StoryModelConfigSheet.formatDecimal(StoryModelRuntimeSettings.default.firstTokenTimeoutSeconds)
    @State private var totalTimeoutText = StoryModelConfigSheet.formatDecimal(StoryModelRuntimeSettings.default.totalTimeoutSeconds)
    @State private var contextTurnLimitText: String = ""
    @State private var contextWindowText: String = ""
    @State private var showAdvancedSampling = false
    @State private var temperatureText: String = ""
    @State private var topPText: String = ""
    @State private var maxTokensText: String = ""
    @State private var frequencyPenaltyText: String = ""
    @State private var presencePenaltyText: String = ""
    @State private var feedbackMessage: (isError: Bool, text: String)?
    @State private var isConfirmingClear = false
    @State private var showEndpointHelp = false
    @State private var fetchedModels: [String] = []
    @State private var modelFilterText: String = ""
    @State private var showAllFetchedModels = false
    @State private var isFetchingModels = false
    @State private var catalogFeedback: (isError: Bool, text: String)?
    @State private var activeFetchID: UUID?
    @State private var fetchTask: Task<Void, Never>?
    @State private var isCheckingHealth = false
    @State private var healthReport: StoryEndpointHealthReport?
    @State private var activeHealthCheckID: UUID?
    @State private var healthCheckTask: Task<Void, Never>?
    @State private var suppressHealthResetForModel: String?
    @State private var highlightHTTPApprovalCard = false
    @State private var isViewActive = false

    @FocusState private var focusedField: Field?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private enum Field: Hashable {
        case endpoint
        case model
        case apiKey
        case modelFilter
        case firstTokenTimeout
        case totalTimeout
        case contextTurnLimit
        case contextWindow
        case temperature
        case topP
        case maxTokens
        case frequencyPenalty
        case presencePenalty
    }

    private enum OptionalParseResult<Value> {
        case empty
        case valid(Value)
        case invalid

        var value: Value? {
            if case .valid(let v) = self { return v }
            return nil
        }

        var isInvalid: Bool {
            if case .invalid = self { return true }
            return false
        }
    }

    private struct ParsedRuntimeInput {
        let settings: StoryModelRuntimeSettings?
        let firstTokenInvalid: Bool
        let totalTimeoutInvalid: Bool
        let contextLimitInvalid: Bool
        let contextWindowInvalid: Bool
        let temperatureInvalid: Bool
        let topPInvalid: Bool
        let maxTokensInvalid: Bool
        let frequencyPenaltyInvalid: Bool
        let presencePenaltyInvalid: Bool
        let errorMessage: String?
    }

    private var primaryButtonForeground: Color {
        appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white
    }

    private var trimmedEndpoint: String {
        endpointText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedModel: String {
        modelNameText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedKey: String {
        apiKeyText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isPlaintextHTTPURL(_ value: String) -> Bool {
        URL(string: value)?.scheme?.lowercased() == "http"
    }

    private var normalizedEndpoint: String? {
        guard !trimmedEndpoint.isEmpty else { return nil }
        return StoryModelVault.normalizedEndpoint(trimmedEndpoint, kind: protocolSettings.kind, model: trimmedModel,
                                                 streamEnabled: streamEnabled)
    }

    private var catalogEndpoint: String? {
        if trimmedModel.isEmpty && protocolSettings.kind == .gemini {
            return StoryModelVault.normalizedEndpoint(trimmedEndpoint, kind: .gemini, model: "catalog", streamEnabled: streamEnabled)
        }
        return normalizedEndpoint
    }

    private var protocolBinding: Binding<StoryModelProtocolSettings> {
        Binding(get: { protocolSettings }, set: { value in
            if value.kind != protocolSettings.kind {
                let address = StoryModelVault.baseForSwitch(trimmedEndpoint, from: protocolSettings.kind)
                if address != trimmedEndpoint { endpointText = address }
                approvedHTTPEndpoint = nil
                apiKeyText = ""
                preserveKeyAcrossOriginChange = false
                directStorySendEnabled = false
                cancelModelFetch(clearResults: true)
                cancelChatHealthCheck(clearReport: true)
                catalogFeedback = nil
            }
            protocolSettings = value
        })
    }

    private var isEndpointPlaintextHTTP: Bool {
        guard let normalized = normalizedEndpoint else { return false }
        return Self.isPlaintextHTTPURL(normalized)
    }

    private var isLoopbackInput: Bool {
        let lower = trimmedEndpoint.lowercased()
        if let host = URL(string: lower)?.host {
            return host == "127.0.0.1" || host == "localhost" || host == "::1" || host == "[::1]"
        }
        return lower.hasPrefix("127.0.0.1") || lower.hasPrefix("localhost") || lower.hasPrefix("[::1]")
    }

    private var savedPlaintextHTTPEndpoint: String? {
        guard let saved = existingConfig?.endpoint.absoluteString,
              Self.isPlaintextHTTPURL(saved) else {
            return nil
        }
        return saved
    }

    private var currentApprovedHTTPEndpoint: String? {
        guard let normalized = normalizedEndpoint,
              Self.isPlaintextHTTPURL(normalized),
              approvedHTTPEndpoint == normalized else {
            return nil
        }
        return normalized
    }

    private var matchesSavedEndpointExactly: Bool {
        guard let saved = existingConfig?.endpoint.absoluteString,
              let normalized = normalizedEndpoint else {
            return false
        }
        return normalized == saved && protocolSettings.kind == existingConfig?.runtime.protocolSettings.kind
    }

    private var matchesSavedChatTarget: Bool {
        guard hasSavedChatKey, let saved = existingConfig, let normalized = normalizedEndpoint else { return false }
        return saved.endpoint.absoluteString == normalized && saved.runtime.protocolSettings.kind == protocolSettings.kind
    }

    private var needsOriginKeyDecision: Bool {
        trimmedKey.isEmpty && hasSavedChatKey && !matchesSavedChatTarget && existingConfig != nil
    }

    private var canKeepSavedKey: Bool {
        trimmedKey.isEmpty && hasSavedChatKey && (matchesSavedChatTarget || preserveKeyAcrossOriginChange)
    }

    private var resolvedCatalogURL: URL? {
        guard let normalized = catalogEndpoint else { return nil }
        let runtime = StoryModelRuntimeSettings(streamEnabled: streamEnabled, protocolSettings: protocolSettings)
        return try? StoryModelCatalog.url(endpoint: normalized, approvedLANEndpoint: currentApprovedHTTPEndpoint,
                                          runtime: runtime, model: trimmedModel)
    }

    private var isFetchReady: Bool {
        resolvedCatalogURL != nil && !isFetchingModels
    }

    private var hasValidTarget: Bool {
        guard let normalized = normalizedEndpoint, !trimmedModel.isEmpty else { return false }
        if Self.isPlaintextHTTPURL(normalized) {
            return currentApprovedHTTPEndpoint == normalized
        }
        return true
    }

    private var canSave: Bool {
        hasValidTarget && parsedRuntimeInput.settings != nil
    }

    private var configuredSamplingCount: Int {
        [temperatureText, topPText, maxTokensText, frequencyPenaltyText, presencePenaltyText]
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .count
    }

    private var parsedRuntimeInput: ParsedRuntimeInput {
        let firstToken = Self.parseOptionalDouble(firstTokenTimeoutText)
        let firstTokenVal: Double?
        let firstTokenInvalid: Bool
        switch firstToken {
        case .empty:
            firstTokenVal = StoryModelRuntimeSettings.default.firstTokenTimeoutSeconds
            firstTokenInvalid = false
        case .valid(let value) where value >= 5:
            firstTokenVal = value
            firstTokenInvalid = false
        default:
            firstTokenVal = nil
            firstTokenInvalid = true
        }

        let total = Self.parseOptionalDouble(totalTimeoutText)
        let totalVal: Double?
        let totalInvalid: Bool
        switch total {
        case .empty:
            totalVal = StoryModelRuntimeSettings.default.totalTimeoutSeconds
            totalInvalid = false
        case .valid(let value) where value >= 10:
            totalVal = value
            totalInvalid = false
        default:
            totalVal = nil
            totalInvalid = true
        }

        let contextParsed = Self.parseOptionalPositiveInt(contextTurnLimitText)
        let windowParsed = Self.parseOptionalPositiveInt(contextWindowText)
        let tempParsed = Self.parseOptionalNonNegativeDouble(temperatureText)
        let topPParsed = Self.parseOptionalNonNegativeDouble(topPText)
        let maxTokensParsed = Self.parseOptionalPositiveInt(maxTokensText)
        let freqParsed = Self.parseOptionalDouble(frequencyPenaltyText)
        let presParsed = Self.parseOptionalDouble(presencePenaltyText)

        let errorMessage: String?
        if let issue = protocolSettings.issue {
            errorMessage = issue
        } else if firstTokenInvalid {
            errorMessage = "首字 / 请求超时需为不小于 5 的数字（秒），留空默认 120 秒。"
        } else if totalInvalid {
            errorMessage = "总响应超时需为不小于 10 的数字（秒），留空默认 300 秒。"
        } else if contextParsed.isInvalid {
            errorMessage = "上下文历史幕数留空表示全部，填写时需为正整数。"
        } else if windowParsed.isInvalid {
            errorMessage = "上下文窗口需填正整数，或留空沿用预设。"
        } else if tempParsed.isInvalid {
            errorMessage = "Temperature 需为非负数字，或留空跟随默认。"
        } else if topPParsed.isInvalid {
            errorMessage = "Top-P 需为非负数字，或留空跟随默认。"
        } else if maxTokensParsed.isInvalid {
            errorMessage = "Max Tokens 需为正整数，或留空跟随默认。"
        } else if freqParsed.isInvalid {
            errorMessage = "Frequency Penalty 需为有效数字，或留空跟随默认。"
        } else if presParsed.isInvalid {
            errorMessage = "Presence Penalty 需为有效数字，或留空跟随默认。"
        } else {
            errorMessage = nil
        }

        let settings: StoryModelRuntimeSettings?
        if errorMessage == nil, let firstTokenVal, let totalVal {
            settings = StoryModelRuntimeSettings(
                streamEnabled: streamEnabled,
                firstTokenTimeoutSeconds: firstTokenVal,
                totalTimeoutSeconds: totalVal,
                contextTurnLimit: contextParsed.value,
                contextWindow: windowParsed.value,
                defaultTemperature: tempParsed.value,
                defaultTopP: topPParsed.value,
                defaultMaxTokens: maxTokensParsed.value,
                defaultFrequencyPenalty: freqParsed.value,
                defaultPresencePenalty: presParsed.value,
                mergeAdjacentSystemMessages: mergeAdjacentSystemMessages,
                promptPostProcessing: promptPostProcessing,
                protocolSettings: protocolSettings
            )
        } else {
            settings = nil
        }

        return ParsedRuntimeInput(
            settings: settings,
            firstTokenInvalid: firstTokenInvalid,
            totalTimeoutInvalid: totalInvalid,
            contextLimitInvalid: contextParsed.isInvalid,
            contextWindowInvalid: windowParsed.isInvalid,
            temperatureInvalid: tempParsed.isInvalid,
            topPInvalid: topPParsed.isInvalid,
            maxTokensInvalid: maxTokensParsed.isInvalid,
            frequencyPenaltyInvalid: freqParsed.isInvalid,
            presencePenaltyInvalid: presParsed.isInvalid,
            errorMessage: errorMessage
        )
    }
    private var activeModelQuery: String {
        let explicitFilter = modelFilterText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !explicitFilter.isEmpty { return explicitFilter }
        if showAllFetchedModels { return "" }
        return trimmedModel
    }

    private var filteredModels: [String] {
        let q = activeModelQuery.lowercased()
        guard !q.isEmpty else { return fetchedModels }
        return fetchedModels.filter { $0.lowercased().contains(q) }
    }

    // Keep a single scroll identity across roles. On iOS 16 the form, toolbar and
    // observers must not require decoding one combined SwiftUI type.
    private var roleEditorPage: AnyView {
        AnyView(
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    roleSwitcherSection

                    switch selectedTab {
                    case .chat:
                        chatRoleTabContent
                        StoryModelFallbackRoutingCard(role: .chat, appearance: appearance)
                    case .summary:
                        if startingRole == .director || startingRole == .summary {
                            StoryFeatureModelRoutingCard(appearance: appearance, directorOnly: true)
                        }
                        StorySummaryModelConfigTab(
                            appearance: appearance,
                            draftStore: roleDrafts,
                            chatEndpoint: existingConfig?.endpoint.absoluteString,
                            hasSavedChatKey: hasSavedChatKey,
                            onChanged: { refreshRoleSummaries() }
                        )
                        StoryModelFallbackRoutingCard(role: .summary, appearance: appearance)
                    case .image:
                        StoryImageModelConfigCard(
                            appearance: appearance,
                            draftStore: roleDrafts,
                            hasChatModelConfigured: existingConfig != nil
                        )
                        StoryModelFallbackRoutingCard(role: .image, appearance: appearance)
                    }
                }
                .padding(.horizontal, LibraryAppearance.horizontalInset)
                .padding(.top, 12)
                .padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.interactively)
            .background {
                appearance.page.ignoresSafeArea()
                StoryPaperSurface(dark: appearance.isDarkSurface, tint: appearance.accent).ignoresSafeArea()
            }
            .foregroundStyle(appearance.foreground)
            .tint(appearance.accent)
        )
    }

    var body: some View {
        NavigationStack {
            roleEditorPage
                .navigationTitle("模型配置")
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(appearance.page, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
                .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button("完成") { finishConfiguration() }
                            .font(AppVisualStyle.actionFont)
                            .foregroundStyle(appearance.accent)
                            .accessibilityIdentifier("story.model.close")
                    }
                    ToolbarItemGroup(placement: .keyboard) {
                        Spacer()
                        Button("收起键盘") { focusedField = nil }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(appearance.accent)
                    }
                }
        }
        .storySheetChrome(appearance)
        .confirmationDialog(
            "删除模型配置？",
            isPresented: $isConfirmingClear,
            titleVisibility: .visible
        ) {
            Button("删除配置", role: .destructive) {
                clearConfiguration()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将清除接口、模型、密钥及已保存授权，不影响已有故事记录。")
        }
        .task {
            isViewActive = true
            await loadCurrentConfiguration()
        }
        .onDisappear {
            isViewActive = false
            cancelModelFetch(clearResults: false)
            cancelChatHealthCheck(clearReport: false)
        }
        .onChange(of: endpointText) { newValue in
            highlightHTTPApprovalCard = false
            if programmaticEndpointSnapshot == newValue {
                programmaticEndpointSnapshot = nil
                cancelChatHealthCheck(clearReport: true)
                return
            }
            programmaticEndpointSnapshot = nil
            approvedHTTPEndpoint = nil
            apiKeyText = ""
            preserveKeyAcrossOriginChange = false
            if directStorySendEnabled {
                directStorySendEnabled = false
            }
            cancelModelFetch(clearResults: true)
            cancelChatHealthCheck(clearReport: true)
            catalogFeedback = nil
        }
        .onChange(of: modelNameText) { newValue in
            if protocolSettings.kind == .gemini {
                preserveKeyAcrossOriginChange = false
                cancelModelFetch(clearResults: false)
            }
            if suppressHealthResetForModel == newValue {
                suppressHealthResetForModel = nil
                if directStorySendEnabled {
                    directStorySendEnabled = false
                }
                return
            }
            if programmaticModelSnapshot == newValue {
                programmaticModelSnapshot = nil
                return
            }
            showAllFetchedModels = false
            programmaticModelSnapshot = nil
            if directStorySendEnabled {
                directStorySendEnabled = false
            }
            cancelChatHealthCheck(clearReport: true)
        }
        .onChange(of: apiKeyText) { _ in
            cancelModelFetch(clearResults: true)
            cancelChatHealthCheck(clearReport: true)
            catalogFeedback = nil
        }
        .onChange(of: streamEnabled) { value in
            guard protocolSettings.kind == .gemini, value != existingConfig?.runtime.streamEnabled || !matchesSavedEndpointExactly else { return }
            preserveKeyAcrossOriginChange = false
            directStorySendEnabled = false
            cancelModelFetch(clearResults: false)
            cancelChatHealthCheck(clearReport: true)
        }
        .accessibilityIdentifier("story.model.sheet")
    }

    private var roleSwitcherSection: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(alignment: .top, spacing: 8))
        return layout {
            ForEach(RoleTab.allCases) { tab in
                roleButton(tab)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("模型角色")
        .accessibilityIdentifier("story.model.rolePicker")
    }

    private func roleButton(_ tab: RoleTab) -> some View {
        let selected = tab == selectedTab
        let summary: String
        let icon: String
        switch tab {
        case .chat:
            icon = "bubble.left.and.bubble.right"
            summary = existingConfig?.model ?? "未配置"
        case .summary:
            icon = "doc.text"
            summary = summaryModelName ?? "跟随主对话"
        case .image:
            icon = "photo"
            summary = imageModelName ?? "未配置"
        }
        return Button {
            guard !selected else { return }
            focusedField = nil
            StoryHaptics.selection()
            selectedTab = tab
        } label: {
            VStack(spacing: 6) {
                YueSeal(systemImage: icon, appearance: appearance, selected: selected, size: 32)
                Text(tab.rawValue)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(selected ? appearance.accent : appearance.foreground)
                Text(verbatim: summary)
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    .truncationMode(.middle)
            }
            .multilineTextAlignment(.center)
            .padding(.horizontal, 6)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .yuePaper(appearance, selected: selected, radius: 16)
        }
        .buttonStyle(YuePressStyle())
        .accessibilityLabel(tab.rawValue)
        .accessibilityValue(summary)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder
    private var chatRoleTabContent: some View {
        if let existingConfig {
            activeConfigCard(existingConfig)
            if StoryModelVault.usesLegacyLiteralEndpoint(existingConfig),
               protocolSettings.kind == .chat, trimmedKey.isEmpty, trimmedModel == existingConfig.model,
               trimmedEndpoint == existingConfig.endpoint.absoluteString {
                legacyRuntimeCard(existingConfig)
            }
        }
        StoryModelProtocolEditor(appearance: appearance, settings: protocolBinding)
        formCard
        runtimeSettingsCard
        directStorySendCard
        StoryModelProfileSwitcherCard(
            appearance: appearance,
            currentEndpoint: normalizedEndpoint ?? "",
            currentModel: trimmedModel,
            currentAPIKey: trimmedKey,
            approvedHTTPEndpoint: approvedHTTPEndpoint,
            currentRuntime: parsedRuntimeInput.settings,
            canCopyChatKey: matchesSavedChatTarget,
            onActivated: { activatedRole in
                if activatedRole == .chat, let reloaded = try? StoryModelVault.load() {
                    cancelChatHealthCheck(clearReport: true)
                    existingConfig = reloaded
                    let savedURL = reloaded.endpoint.absoluteString
                    setEndpointProgrammatically(savedURL)
                    setModelProgrammatically(reloaded.model)
                    approvedHTTPEndpoint = Self.isPlaintextHTTPURL(savedURL) ? savedURL : nil
                    directStorySendEnabled = reloaded.directStorySend && !StoryModelVault.usesLegacyLiteralEndpoint(reloaded)
                    applyRuntimeSettings(reloaded.runtime)
                    apiKeyText = ""
                    hasSavedChatKey = StoryModelVault.hasSavedKey()
                    preserveKeyAcrossOriginChange = false
                    onSaved(reloaded)
                } else if activatedRole == .summary {
                    roleDrafts.summary.isHydrated = false
                } else if activatedRole == .image {
                    roleDrafts.image.isHydrated = false
                }
                refreshRoleSummaries()
                feedbackMessage = (false, "已切换\(activatedRole == .chat ? "对话主模型" : (activatedRole == .summary ? "摘要/任务模型" : "生图模型"))配置档。")
            }
        )
        StoryFeatureModelRoutingCard(appearance: appearance)
        StoryEmbeddingModelCard(appearance: appearance)
            .padding(14)
            .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        if let feedbackMessage {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: feedbackMessage.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(feedbackMessage.isError ? appearance.sealAccent : appearance.accent)
                    .accessibilityHidden(true)
                Text(feedbackMessage.text)
                    .font(.footnote)
                    .foregroundStyle(appearance.foreground)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(
                feedbackMessage.isError ? appearance.sealSoft : appearance.accentSoft,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .accessibilityIdentifier("story.model.feedback")
        }

        VStack(spacing: 10) {
            saveButton
            if existingConfig != nil {
                clearButton
            }
        }
        .padding(.top, 4)
    }

    private func refreshRoleSummaries() {
        let id = UUID(); roleRefreshID = id
        Task { @MainActor in
            let (summary, image) = await Task.detached(priority: .userInitiated) {
                (try? StoryModelVault.loadSummaryConfiguration(), (try? StoryImageModelVault.load())?.model)
            }.value
            guard isViewActive, roleRefreshID == id else { return }
            summaryModelName = summary?.model; imageModelName = image
        }
    }

    private func activeConfigCard(_ config: StoryModelConfiguration) -> some View {
        let isSavedHTTP = config.endpoint.scheme?.lowercased() == "http"
        return VStack(alignment: .leading, spacing: 7) {
            Label(isSavedHTTP ? "当前配置 · 明文 HTTP" : "当前配置", systemImage: isSavedHTTP ? "lock.open" : "checkmark.circle")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(isSavedHTTP ? appearance.sealAccent : appearance.accent)
            Text(verbatim: config.model)
                .font(LibraryAppearance.bookTitleFont)
                .foregroundStyle(appearance.foreground)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: StoryModelVault.displayEndpoint(config.endpoint.absoluteString))
                .font(.caption.monospaced())
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Text(Self.runtimeSummaryText(config.runtime))
                .font(.caption.monospacedDigit())
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Image(systemName: config.directStorySend ? "bolt.fill" : "eye")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(config.directStorySend ? appearance.accent : appearance.secondary)
                    .accessibilityHidden(true)
                Text(config.directStorySend ? "普通续写直接发送" : "普通续写前确认")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(config.directStorySend ? appearance.accent : appearance.secondary)
            }
            .padding(.top, 2)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            (isSavedHTTP ? appearance.sealSoft : appearance.accentSoft).opacity(0.72),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .accessibilityIdentifier("story.model.savedSummary")
    }

    // Each boundary owns a fixed stack. Field focus and drafts stay on this sheet.
    private var chatEndpointFields: AnyView {
        AnyView(
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 8) {
                    Text("接口地址")
                        .font(.subheadline.weight(.medium))
                    Spacer(minLength: 4)
                    Button {
                        showEndpointHelp.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Text("格式说明")
                                .font(.caption2.weight(.medium))
                            Image(systemName: showEndpointHelp ? "chevron.up" : "chevron.down")
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(appearance.secondary)
                        .padding(.vertical, 4)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("story.model.lanHelpToggle")
                }

                TextField("", text: $endpointText)
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .focused($focusedField, equals: .endpoint)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .model }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                (!trimmedEndpoint.isEmpty && normalizedEndpoint == nil) ? appearance.sealAccent : appearance.edge.opacity(0.85),
                                lineWidth: 0.85
                            )
                            .allowsHitTesting(false)
                    }
                    .accessibilityIdentifier("story.model.endpoint")

                if showEndpointHelp {
                    Text("支持域名、IP 及常用基址（可省略协议或后缀）。明文 HTTP 需逐地址确认，部分域名可能受系统 ATS 限制。")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("story.model.lanHint")
                }

                if protocolSettings.kind == .gemini && trimmedModel.isEmpty && catalogEndpoint != nil {
                    Text("可先获取模型列表，选择模型后显示实际请求地址。")
                        .font(.caption).foregroundStyle(appearance.secondary)
                } else if !trimmedEndpoint.isEmpty && normalizedEndpoint == nil {
                    Text(isLoopbackInput
                         ? "请填写目标服务地址，而非手机本机地址。"
                         : "请核对协议、地址和模型名称。Gemini 原生需使用 HTTPS 基址。")
                        .font(.caption)
                        .foregroundStyle(appearance.sealAccent)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let normalized = normalizedEndpoint {
                    if isEndpointPlaintextHTTP {
                        httpApprovalCard(normalizedURL: normalized)
                    } else if normalized != trimmedEndpoint {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("实际请求地址")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(appearance.secondary)
                            Text(verbatim: StoryModelVault.displayEndpoint(normalized))
                                .font(.caption2.monospaced())
                                .foregroundStyle(appearance.foreground)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityIdentifier("story.model.normalizedURL")
                    }
                }
            }
        )
    }

    private var chatModelFields: AnyView {
        AnyView(
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .center, spacing: 8) {
                    Text("模型")
                        .font(.subheadline.weight(.medium))
                    Spacer(minLength: 4)
                    if isFetchingModels {
                        Button {
                            cancelModelFetch(clearResults: false)
                            catalogFeedback = (false, "已取消获取列表")
                        } label: {
                            Text("取消")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(appearance.sealAccent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(appearance.sealSoft, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("story.model.cancelFetch")
                    } else {
                        Button {
                            triggerFetchModels()
                        } label: {
                            Label("获取列表", systemImage: "arrow.triangle.2.circlepath")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(isFetchReady ? appearance.accent : appearance.secondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(
                                    isFetchReady ? appearance.accentSoft : appearance.subtleSurface.opacity(0.75),
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("主动获取当前接口的模型列表")
                        .accessibilityIdentifier("story.model.fetchModels")
                    }
                }
                TextField("", text: $modelNameText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .focused($focusedField, equals: .model)
                    .submitLabel(.next)
                    .onSubmit { focusedField = .apiKey }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(appearance.edge.opacity(0.85), lineWidth: 0.85)
                            .allowsHitTesting(false)
                    }
                    .accessibilityIdentifier("story.model.name")

                if let catalogURL = resolvedCatalogURL {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("GET \(catalogURL.absoluteString)")
                            .font(.caption2.monospaced())
                            .foregroundStyle(appearance.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if catalogURL.scheme?.lowercased() == "http" {
                            HStack(alignment: .top, spacing: 5) {
                                Image(systemName: "exclamationmark.shield.fill")
                                    .font(.caption2)
                                    .foregroundStyle(appearance.sealAccent)
                                    .accessibilityHidden(true)
                                Text("明文 HTTP：获取列表时 Token 将明文发送。")
                                    .font(.caption2)
                                    .foregroundStyle(appearance.sealAccent)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .accessibilityIdentifier("story.model.catalogPlaintextNotice")
                        }
                    }
                    .accessibilityIdentifier("story.model.catalogDestination")
                }

                if isFetchingModels {
                    HStack(spacing: 8) {
                        ProgressView()
                            .tint(appearance.accent)
                            .scaleEffect(0.85)
                        Text("正在获取模型列表…")
                            .font(.caption)
                            .foregroundStyle(appearance.secondary)
                    }
                    .padding(.top, 2)
                    .accessibilityIdentifier("story.model.fetching")
                }

                if let catalogFeedback {
                    Text(catalogFeedback.text)
                        .font(.caption)
                        .foregroundStyle(catalogFeedback.isError ? appearance.sealAccent : appearance.accent)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("story.model.catalogFeedback")
                }

                if !fetchedModels.isEmpty {
                    fetchedModelsPickerBlock
                }
            }
        )
    }

    private var chatCredentialFields: AnyView {
        AnyView(
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("API Key（可选）")
                        .font(.subheadline.weight(.medium))
                    Spacer(minLength: 4)
                    Text(hasSavedChatKey ? "已保存密钥 · 留空自动保留" : "尚未保存密钥（本地无鉴权可留空）")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(hasSavedChatKey ? appearance.accent : appearance.secondary)
                }
                SecureField(hasSavedChatKey ? "留空将保留已保存密钥" : "输入新密钥，本地无鉴权可留空", text: $apiKeyText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .focused($focusedField, equals: .apiKey)
                    .submitLabel(.done)
                    .onSubmit { focusedField = nil }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(appearance.edge.opacity(0.85), lineWidth: 0.85)
                            .allowsHitTesting(false)
                    }
                    .accessibilityIdentifier("story.model.apiKey")

                if needsOriginKeyDecision {
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("更换地址后仍保留原密钥", isOn: $preserveKeyAcrossOriginChange)
                            .font(.caption.weight(.medium))
                            .tint(appearance.accent)
                        Text(
                            preserveKeyAcrossOriginChange
                                ? "保存时会将已存密钥迁移至新地址，请确认新地址可信。"
                                : "协议或请求地址已变更。请填写新密钥，或确认仍将原密钥发送给新目标。"
                        )
                        .font(.caption2)
                        .foregroundStyle(preserveKeyAcrossOriginChange ? appearance.accent : appearance.sealAccent)
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .background(
                        (preserveKeyAcrossOriginChange ? appearance.accentSoft : appearance.sealSoft).opacity(0.75),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                }
            }
        )
    }

    private var formCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            chatEndpointFields
            chatModelFields
            chatCredentialFields
            runtimeHairline
            chatHealthCheckSection
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay { cardBorder(appearance.edge.opacity(0.8)) }
    }

    private var saveButton: some View {
        Button {
            saveConfiguration()
        } label: {
            Text("保存配置")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 46)
        }
        .buttonStyle(AppControlButtonStyle(
            foreground: primaryButtonForeground,
            surface: appearance.accent,
            cornerRadius: 14
        ))
        .disabled(!canSave)
        .accessibilityIdentifier("story.model.save")
    }

    private var clearButton: some View {
        Button {
            isConfirmingClear = true
        } label: {
            Text("删除配置")
                .font(.subheadline.weight(.medium))
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(AppControlButtonStyle(
            foreground: appearance.sealAccent,
            surface: appearance.subtleSurface.opacity(0.65),
            border: appearance.sealAccent.opacity(0.28),
            cornerRadius: 14
        ))
        .accessibilityIdentifier("story.model.clear")
    }

    private func httpApprovalCard(normalizedURL: String) -> some View {
        let isApproved = approvedHTTPEndpoint == normalizedURL
        let isPersistedForSameURL = savedPlaintextHTTPEndpoint == normalizedURL
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: isApproved ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(isApproved ? appearance.accent : appearance.sealAccent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(isApproved
                         ? "已授权明文 HTTP"
                         : "明文 HTTP 风险确认")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: StoryModelVault.displayEndpoint(normalizedURL))
                        .font(.caption2.monospaced())
                        .foregroundStyle(appearance.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("story.model.lanNormalizedURL")
                }
            }

            Text("未加密传输可能暴露内容与密钥；仅授权当前精确地址，改址自动重置。")
                .font(.caption2)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if isApproved {
                if isPersistedForSameURL {
                    Button {
                        focusedField = nil
                        isConfirmingClear = true
                    } label: {
                        Text("撤销授权并清除配置")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 40)
                    }
                    .buttonStyle(AppControlButtonStyle(
                        foreground: appearance.sealAccent,
                        surface: appearance.surface,
                        border: appearance.sealAccent.opacity(0.35),
                        cornerRadius: 10
                    ))
                    .accessibilityIdentifier("story.model.revokeSavedLAN")
                } else {
                    Button {
                        cancelModelFetch(clearResults: true)
                        cancelChatHealthCheck(clearReport: true)
                        catalogFeedback = nil
                        approvedHTTPEndpoint = nil
                        highlightHTTPApprovalCard = false
                    } label: {
                        Text("取消本次授权")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 40)
                    }
                    .buttonStyle(AppControlButtonStyle(
                        foreground: appearance.secondary,
                        surface: appearance.surface,
                        border: appearance.edge.opacity(0.8),
                        cornerRadius: 10
                    ))
                    .accessibilityIdentifier("story.model.unapproveLAN")
                }
            } else {
                Button {
                    StoryHaptics.selection()
                    approvedHTTPEndpoint = normalizedURL
                    highlightHTTPApprovalCard = false
                    catalogFeedback = nil
                } label: {
                    Text("确认风险并授权此地址")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 40)
                }
                .buttonStyle(AppControlButtonStyle(
                    foreground: appearance.sealAccent,
                    surface: appearance.surface,
                    border: appearance.sealAccent.opacity(0.45),
                    cornerRadius: 10
                ))
                .accessibilityIdentifier("story.model.approveLAN")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            (isApproved ? appearance.accentSoft : appearance.sealSoft).opacity(0.85),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    (isApproved ? appearance.accent : appearance.sealAccent).opacity(highlightHTTPApprovalCard ? 0.85 : 0.35),
                    lineWidth: highlightHTTPApprovalCard ? 1.4 : 0.8
                )
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier("story.model.lanApprovalCard")
    }

    private func setEndpointProgrammatically(_ raw: String) {
        let newValue = raw.isEmpty ? "" : StoryModelVault.displayEndpoint(raw)
        if endpointText != newValue {
            programmaticEndpointSnapshot = newValue
            endpointText = newValue
        }
    }

    private func cardBorder(_ color: Color) -> some View {
        RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
            .strokeBorder(color, lineWidth: 0.75)
            .allowsHitTesting(false)
    }

    private func loadCurrentConfiguration() async {
        do {
            let (loaded, hasKey) = try await Task.detached(priority: .userInitiated) {
                (try StoryModelVault.load(), StoryModelVault.hasSavedKey())
            }.value
            guard !Task.isCancelled else { return }
            existingConfig = loaded
            if let loaded {
                let savedURL = loaded.endpoint.absoluteString
                setEndpointProgrammatically(savedURL)
                setModelProgrammatically(loaded.model)
                approvedHTTPEndpoint = Self.isPlaintextHTTPURL(savedURL) ? savedURL : nil
                directStorySendEnabled = loaded.directStorySend && !StoryModelVault.usesLegacyLiteralEndpoint(loaded)
                applyRuntimeSettings(loaded.runtime)
            } else {
                approvedHTTPEndpoint = nil
                directStorySendEnabled = false
                applyRuntimeSettings(.default)
            }
            apiKeyText = ""
            hasSavedChatKey = hasKey
            preserveKeyAcrossOriginChange = false
            refreshRoleSummaries()
        } catch {
            feedbackMessage = (true, "读取本地模型配置失败：\(error.localizedDescription)")
        }
    }
    private func legacyRuntimeCard(_ saved: StoryModelConfiguration) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("原配置按上方路径发送。重新保存连接会按下方地址补全聊天路径，原直发授权不会转移到新路径。")
                .font(.caption).foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button("仅更新运行参数，保留原地址与授权") {
                guard let runtime = parsedRuntimeInput.settings else { return }
                do {
                    let active = try StoryModelVault.updateRuntime(runtime, directStorySend: saved.directStorySend, expected: saved)
                    existingConfig = active
                    onSaved(active)
                    feedbackMessage = (false, "已更新运行参数。原地址、密钥和直发授权保持不变。")
                } catch {
                    feedbackMessage = (true, error.localizedDescription)
                }
            }
            .disabled(parsedRuntimeInput.settings == nil)
            .font(.footnote.weight(.medium))
            .accessibilityIdentifier("story.model.legacyRuntimeOnly")
        }
        .padding(12)
        .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 12))
    }

    private func applyRuntimeSettings(_ runtime: StoryModelRuntimeSettings) {
        protocolSettings = runtime.protocolSettings
        streamEnabled = runtime.streamEnabled
        mergeAdjacentSystemMessages = runtime.mergeAdjacentSystemMessages
        promptPostProcessing = runtime.promptPostProcessing
        firstTokenTimeoutText = Self.formatDecimal(runtime.firstTokenTimeoutSeconds)
        totalTimeoutText = Self.formatDecimal(runtime.totalTimeoutSeconds)
        contextTurnLimitText = runtime.contextTurnLimit.map(String.init) ?? ""
        contextWindowText = runtime.contextWindow.map(String.init) ?? ""
        temperatureText = runtime.defaultTemperature.map(Self.formatDecimal) ?? ""
        topPText = runtime.defaultTopP.map(Self.formatDecimal) ?? ""
        maxTokensText = runtime.defaultMaxTokens.map(String.init) ?? ""
        frequencyPenaltyText = runtime.defaultFrequencyPenalty.map(Self.formatDecimal) ?? ""
        presencePenaltyText = runtime.defaultPresencePenalty.map(Self.formatDecimal) ?? ""
    }

    private func clearSamplingInputs() {
        temperatureText = ""
        topPText = ""
        maxTokensText = ""
        frequencyPenaltyText = ""
        presencePenaltyText = ""
    }

    private static func formatDecimal(_ value: Double) -> String {
        if value.isFinite, value.rounded() == value, abs(value) < 1e12 {
            return String(Int(value))
        }
        return String(value)
    }

    private static func runtimeSummaryText(_ runtime: StoryModelRuntimeSettings) -> String {
        let streamLabel = runtime.streamEnabled ? "流式输出" : "非流式"
        let timeoutLabel = "超时 \(formatDecimal(runtime.firstTokenTimeoutSeconds))/\(formatDecimal(runtime.totalTimeoutSeconds))s"
        let turnLabel = runtime.contextTurnLimit.map { "最近 \($0) 幕" } ?? "不限幕数"
        let windowLabel = runtime.contextWindow.map { "窗口 \($0) tokens" } ?? "窗口随预设"
        let mergeLabel = runtime.mergeAdjacentSystemMessages ? " · 合并系统消息" : ""
        let postLabel = runtime.promptPostProcessing != .none ? " · \(runtime.promptPostProcessing.shortLabel)" : ""
        return "\(runtime.protocolSettings.kind.title) · \(streamLabel) · \(timeoutLabel) · \(turnLabel) · \(windowLabel)\(mergeLabel)\(postLabel)"
    }

    private static func parseOptionalDouble(_ raw: String) -> OptionalParseResult<Double> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        guard let value = Double(trimmed), value.isFinite else { return .invalid }
        return .valid(value)
    }

    private static func parseOptionalNonNegativeDouble(_ raw: String) -> OptionalParseResult<Double> {
        switch parseOptionalDouble(raw) {
        case .empty:
            return .empty
        case .valid(let value) where value >= 0:
            return .valid(value)
        default:
            return .invalid
        }
    }

    private static func parseOptionalPositiveInt(_ raw: String) -> OptionalParseResult<Int> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        guard let value = Int(trimmed), value > 0 else { return .invalid }
        return .valid(value)
    }

    private func setModelProgrammatically(_ value: String) {
        if modelNameText == value {
            programmaticModelSnapshot = nil
        } else {
            programmaticModelSnapshot = value
            modelNameText = value
        }
    }

    private var runtimeSettingsCard: some View {
        let parsed = parsedRuntimeInput
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("请求与生成参数")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                Text("控制流式响应、超时等待、上下文范围及默认采样参数。")
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Toggle(isOn: $streamEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("流式输出（Stream）")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(appearance.foreground)
                    Text("开启后实时逐段呈现生成内容；关闭后等待完整返回。")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(appearance.accent)
            .accessibilityIdentifier("story.model.runtime.stream")

            Toggle(isOn: $mergeAdjacentSystemMessages) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("合并相邻系统消息（压缩请求条数）")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(appearance.foreground)
                    Text("开启后将连续的 system 提示块无损合并，缓解预设/世界书消息过多导致的反代或思考超时；不删减任何预设与记忆内容。")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(appearance.accent)
            .accessibilityIdentifier("story.model.runtime.mergeSystemMessages")

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 8) {
                    Text("提示词后处理（Prompt Post-Processing）")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(appearance.foreground)
                    Spacer(minLength: 8)
                    Picker("提示词后处理", selection: $promptPostProcessing) {
                        ForEach(StoryPromptPostProcessing.allCases, id: \.self) { mode in
                            Text(mode.displayTitle).tag(mode)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .tint(appearance.accent)
                    .accessibilityIdentifier("story.model.runtime.promptPostProcessing")
                }
                Text(promptPostProcessing.summary)
                    .font(.caption2)
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            runtimeHairline
            runtimeTimeoutSection(parsed: parsed)
            runtimeContextSection(parsed: parsed)
            runtimeHairline
            advancedSamplingSection(parsed: parsed)

            if let errorMessage = parsed.errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(appearance.sealAccent)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("story.model.runtime.error")
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay { cardBorder(parsed.errorMessage == nil ? appearance.edge.opacity(0.8) : appearance.sealAccent.opacity(0.45)) }
        .accessibilityIdentifier("story.model.runtimeCard")
    }

    private var runtimeHairline: some View {
        Rectangle()
            .fill(appearance.edge.opacity(0.45))
            .frame(height: 0.5)
    }

    private func runtimeTimeoutSection(parsed: ParsedRuntimeInput) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 10) {
                runtimeNumberField(
                    title: "首字 / 请求超时（秒）",
                    placeholder: "默认 120",
                    text: $firstTokenTimeoutText,
                    field: .firstTokenTimeout,
                    keyboard: .decimalPad,
                    isInvalid: parsed.firstTokenInvalid,
                    accessibilityID: "story.model.runtime.firstTokenTimeout"
                )
                runtimeNumberField(
                    title: "总响应超时（秒）",
                    placeholder: "默认 300",
                    text: $totalTimeoutText,
                    field: .totalTimeout,
                    keyboard: .decimalPad,
                    isInvalid: parsed.totalTimeoutInvalid,
                    accessibilityID: "story.model.runtime.totalTimeout"
                )
            }
            VStack(alignment: .leading, spacing: 10) {
                runtimeNumberField(
                    title: "首字 / 请求超时（秒）",
                    placeholder: "默认 120",
                    text: $firstTokenTimeoutText,
                    field: .firstTokenTimeout,
                    keyboard: .decimalPad,
                    isInvalid: parsed.firstTokenInvalid,
                    accessibilityID: "story.model.runtime.firstTokenTimeout"
                )
                runtimeNumberField(
                    title: "总响应超时（秒）",
                    placeholder: "默认 300",
                    text: $totalTimeoutText,
                    field: .totalTimeout,
                    keyboard: .decimalPad,
                    isInvalid: parsed.totalTimeoutInvalid,
                    accessibilityID: "story.model.runtime.totalTimeout"
                )
            }
        }
    }

    private func runtimeContextSection(parsed: ParsedRuntimeInput) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            runtimeNumberField(
                title: "上下文历史幕数",
                placeholder: "默认全部，可填正整数",
                text: $contextTurnLimitText,
                field: .contextTurnLimit,
                keyboard: .numberPad,
                isInvalid: parsed.contextLimitInvalid,
                accessibilityID: "story.model.runtime.contextTurnLimit"
            )
            Text("留空不限幕数。填写后只从最近几幕选取历史，仍会按上下文窗口裁剪。本地记录保持不变。")
                .font(.caption2)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
            runtimeNumberField(
                title: "上下文窗口（tokens）",
                placeholder: "留空沿用预设",
                text: $contextWindowText,
                field: .contextWindow,
                keyboard: .numberPad,
                isInvalid: parsed.contextWindowInvalid,
                accessibilityID: "story.model.runtime.contextWindow"
            )
            Text("按模型能力填正整数，自定义值会覆盖预设窗口。留空且预设未指定时，阅境不额外限制窗口。实际用量由模型服务计算。")
                .font(.caption2)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func advancedSamplingSection(parsed: ParsedRuntimeInput) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                let toggleAction = { showAdvancedSampling.toggle() }
                if reduceMotion {
                    toggleAction()
                } else {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.86), toggleAction)
                }
            } label: {
                HStack(spacing: 8) {
                    Text("高级默认采样参数")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(appearance.foreground)
                    if configuredSamplingCount > 0 {
                        Text("已设 \(configuredSamplingCount) 项")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(appearance.accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(appearance.accentSoft, in: Capsule())
                    }
                    Spacer(minLength: 4)
                    Image(systemName: showAdvancedSampling ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.secondary)
                        .accessibilityHidden(true)
                }
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("story.model.runtime.samplingToggle")

            if showAdvancedSampling {
                advancedSamplingFields(parsed: parsed)
            }
        }
    }

    private func advancedSamplingFields(parsed: ParsedRuntimeInput) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("留空表示跟随叙事预设或服务端默认；若预设已指定同名参数，以预设为准。")
                .font(.caption2)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(alignment: .top, spacing: 10) {
                runtimeNumberField(
                    title: "Temperature",
                    placeholder: "默认",
                    text: $temperatureText,
                    field: .temperature,
                    keyboard: .decimalPad,
                    isInvalid: parsed.temperatureInvalid,
                    accessibilityID: "story.model.runtime.temperature"
                )
                runtimeNumberField(
                    title: "Top-P",
                    placeholder: "默认",
                    text: $topPText,
                    field: .topP,
                    keyboard: .decimalPad,
                    isInvalid: parsed.topPInvalid,
                    accessibilityID: "story.model.runtime.topP"
                )
            }

            runtimeNumberField(
                title: "Max Tokens",
                placeholder: "默认",
                text: $maxTokensText,
                field: .maxTokens,
                keyboard: .numberPad,
                isInvalid: parsed.maxTokensInvalid,
                accessibilityID: "story.model.runtime.maxTokens"
            )

            HStack(alignment: .top, spacing: 10) {
                runtimeNumberField(
                    title: "Frequency Penalty",
                    placeholder: "默认",
                    text: $frequencyPenaltyText,
                    field: .frequencyPenalty,
                    keyboard: .numbersAndPunctuation,
                    isInvalid: parsed.frequencyPenaltyInvalid,
                    accessibilityID: "story.model.runtime.frequencyPenalty"
                )
                runtimeNumberField(
                    title: "Presence Penalty",
                    placeholder: "默认",
                    text: $presencePenaltyText,
                    field: .presencePenalty,
                    keyboard: .numbersAndPunctuation,
                    isInvalid: parsed.presencePenaltyInvalid,
                    accessibilityID: "story.model.runtime.presencePenalty"
                )
            }

            if configuredSamplingCount > 0 {
                Button {
                    clearSamplingInputs()
                    StoryHaptics.selection()
                } label: {
                    Text("清空采样参数")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(appearance.secondary)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("story.model.runtime.clearSampling")
            }
        }
        .padding(.top, 2)
    }

    private func runtimeNumberField(
        title: String,
        placeholder: String,
        text: Binding<String>,
        field: Field,
        keyboard: UIKeyboardType,
        isInvalid: Bool,
        accessibilityID: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
            TextField("", text: text)
                .font(.subheadline.monospacedDigit())
                .keyboardType(keyboard)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .focused($focusedField, equals: field)
                .padding(.horizontal, 11)
                .padding(.vertical, 9)
                .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(
                            isInvalid ? appearance.sealAccent : appearance.edge.opacity(0.85),
                            lineWidth: 0.85
                        )
                        .allowsHitTesting(false)
                }
                .accessibilityIdentifier(accessibilityID)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var directStorySendCard: some View {
        let targetURL = normalizedEndpoint.map(StoryModelVault.displayEndpoint) ?? "请先填写有效接口地址"
        let targetModel = trimmedModel.isEmpty ? "请先填写模型名" : trimmedModel
        let isTargetReady = hasValidTarget
        return VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: $directStorySendEnabled) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Image(systemName: directStorySendEnabled ? "bolt.circle.fill" : "bolt.circle")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(directStorySendEnabled ? appearance.accent : appearance.secondary)
                            .accessibilityHidden(true)
                        Text("续写时直接发送")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(appearance.foreground)
                    }
                    Text("跳过逐次预览弹窗，点击发送后直接请求。")
                        .font(.caption)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(appearance.accent)
            .disabled(!isTargetReady)
            .accessibilityIdentifier("story.model.directSendToggle")

            VStack(alignment: .leading, spacing: 3) {
                Text("目标：\(targetModel) · \(targetURL)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(appearance.foreground.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
                Text("仅限普通续写；修改地址或模型将自动关闭。")
                    .font(.caption2)
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(appearance.subtleSurface.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .yuePaper(appearance, selected: directStorySendEnabled, radius: 16)
        .accessibilityIdentifier("story.model.directSendCard")
    }

    private var fetchedModelsPickerBlock: some View {
        let hasActiveFilter = !activeModelQuery.isEmpty
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(hasActiveFilter ? "匹配 \(filteredModels.count) / \(fetchedModels.count) 个模型" : "共 \(fetchedModels.count) 个模型")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(appearance.secondary)
                Spacer(minLength: 4)
                if hasActiveFilter || filteredModels.count < fetchedModels.count {
                    Button {
                        modelFilterText = ""
                        showAllFetchedModels = true
                        StoryHaptics.selection()
                    } label: {
                        Text("显示全部 (\(fetchedModels.count))")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(appearance.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(appearance.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("story.model.showAll")
                }
            }

            if fetchedModels.count > 6 {
                TextField("筛选模型名（或直接在上方输入）", text: $modelFilterText)
                    .font(.caption)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .focused($focusedField, equals: .modelFilter)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(appearance.subtleSurface.opacity(0.8), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityIdentifier("story.model.filter")
            }

            if filteredModels.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("没有匹配的模型名，可点击「显示全部」或在上方直接手动填写。")
                        .font(.caption)
                        .foregroundStyle(appearance.secondary)
                }
                .padding(.vertical, 4)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(filteredModels, id: \.self) { candidate in
                            let selected = trimmedModel == candidate
                            Button {
                                modelNameText = candidate
                                StoryHaptics.selection()
                                catalogFeedback = (false, "已填入「\(candidate)」，保存后生效。")
                            } label: {
                                HStack(spacing: 8) {
                                    Text(candidate)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(selected ? appearance.accent : appearance.foreground)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer(minLength: 4)
                                    if selected {
                                        Image(systemName: "checkmark")
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(appearance.accent)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                                .background(
                                    selected ? appearance.accentSoft : appearance.subtleSurface.opacity(0.55),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("选择模型 \(candidate)")
                            .accessibilityValue(selected ? "已填入" : "未选择")
                        }
                    }
                }
                .frame(height: min(360, max(120, CGFloat(filteredModels.count) * 46)))
                .accessibilityIdentifier("story.model.catalogList")
            }
        }
        .padding(10)
        .background(appearance.subtleSurface.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func cancelModelFetch(clearResults: Bool) {
        activeFetchID = nil
        fetchTask?.cancel()
        fetchTask = nil
        isFetchingModels = false
        if clearResults {
            fetchedModels = []
            modelFilterText = ""
        }
    }

    private var chatHealthCheckSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                if isCheckingHealth {
                    HStack(spacing: 7) {
                        ProgressView()
                            .tint(appearance.accent)
                            .scaleEffect(0.8)
                        Text("正在联通自检…")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.secondary)
                    }
                    Spacer(minLength: 4)
                    Button {
                        StoryHaptics.selection()
                        cancelChatHealthCheck(clearReport: false)
                    } label: {
                        Text("取消")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(appearance.sealAccent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(appearance.sealSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("story.model.health.cancel")
                } else {
                    Button {
                        StoryHaptics.selection()
                        triggerChatHealthCheck()
                    } label: {
                        Label("联通自检", systemImage: "antenna.radiowaves.left.and.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(trimmedEndpoint.isEmpty ? appearance.secondary : appearance.accent)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                trimmedEndpoint.isEmpty ? appearance.subtleSurface.opacity(0.75) : appearance.accentSoft,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(trimmedEndpoint.isEmpty)
                    .accessibilityLabel("主对话模型一键联通自检")
                    .accessibilityIdentifier("story.model.health.check")

                    Spacer(minLength: 4)
                    Text("零扣费 · 仅检查连通与目录")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                        .lineLimit(1)
                }
            }

            if let healthReport {
                StoryEndpointHealthReportCard(
                    report: healthReport,
                    appearance: appearance,
                    accessibilityPrefix: "story.model.health"
                ) { action in
                    applyChatHealthAction(action)
                }
            }
        }
    }

    private func cancelChatHealthCheck(clearReport: Bool) {
        activeHealthCheckID = nil
        healthCheckTask?.cancel()
        healthCheckTask = nil
        isCheckingHealth = false
        if clearReport {
            healthReport = nil
        }
    }

    private func triggerChatHealthCheck(
        modelOverride: String? = nil,
        approvedOverride: String? = nil
    ) {
        focusedField = nil
        guard isViewActive else { return }
        let requestedEndpoint = trimmedEndpoint
        guard !requestedEndpoint.isEmpty else { return }
        let requestedModel = (modelOverride ?? trimmedModel).trimmingCharacters(in: .whitespacesAndNewlines)
        let requestedKey = trimmedKey
        let requestedApproved = approvedOverride ?? currentApprovedHTTPEndpoint
        let requestedRuntime = StoryModelRuntimeSettings(streamEnabled: streamEnabled, protocolSettings: protocolSettings)
        let requestID = UUID()

        healthCheckTask?.cancel()
        activeHealthCheckID = requestID
        isCheckingHealth = true
        healthReport = nil

        healthCheckTask = Task { @MainActor in
            let lease = StoryActiveRequestLifecycle.shared.begin(reason: "模型自检")
            let startedAt = ProcessInfo.processInfo.systemUptime
            defer { StoryActiveRequestLifecycle.shared.end(lease) }
            defer {
                if activeHealthCheckID == requestID {
                    isCheckingHealth = false
                    activeHealthCheckID = nil
                    healthCheckTask = nil
                }
            }
            do {
                let report = try await StoryModelHealthChecker.checkChat(
                    endpoint: requestedEndpoint,
                    model: requestedModel,
                    apiKey: requestedKey,
                    approvedLANEndpoint: requestedApproved,
                    runtime: requestedRuntime
                )
                let durationMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)
                StoryRequestLogCenter.shared.recordSuccess(sessionID: nil, role: .catalog, durationMs: durationMs)
                guard !Task.isCancelled,
                      activeHealthCheckID == requestID,
                      isViewActive,
                      trimmedEndpoint == requestedEndpoint,
                      trimmedModel == requestedModel,
                      trimmedKey == requestedKey else {
                    return
                }
                healthReport = report
                if report.suggestedAction == .approveHTTP {
                    highlightHTTPApprovalCard = true
                } else {
                    highlightHTTPApprovalCard = false
                }
            } catch is CancellationError {
                let durationMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)
                StoryRequestLogCenter.shared.recordCancelled(sessionID: nil, role: .catalog, durationMs: durationMs)
                return
            } catch {
                let durationMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)
                StoryRequestLogCenter.shared.recordFailure(sessionID: nil, role: .catalog, error: error, durationMs: durationMs)
                guard !Task.isCancelled,
                      activeHealthCheckID == requestID,
                      isViewActive else {
                    return
                }
                feedbackMessage = (true, "联通自检失败：\(error.localizedDescription)")
            }
        }
    }

    private func applyChatHealthAction(_ action: StoryEndpointHealthReport.SuggestedAction) {
        switch action {
        case .useModelSuggestion(let suggested):
            if modelNameText != suggested {
                suppressHealthResetForModel = suggested
                modelNameText = suggested
            }
            triggerChatHealthCheck(modelOverride: suggested)
        case .approveHTTP:
            if let normalized = normalizedEndpoint {
                approvedHTTPEndpoint = normalized
                highlightHTTPApprovalCard = false
                catalogFeedback = nil
                triggerChatHealthCheck(approvedOverride: normalized)
            }
        case .none, .switchImageToChatEndpoint, .switchImageToStandardEndpoint, .reuseChatKey:
            break
        }
    }
    private static func formatCatalogFailure(_ error: Error, isHTTP: Bool) -> String {
        let desc = error.localizedDescription
        if desc.contains("HTTP 401") || desc.contains("HTTP 403") {
            return "认证失败（\(desc)），请检查或填写密钥，仍可手填模型名。"
        }
        if desc.contains("HTTP 404") || desc.contains("HTTP 405") || desc.contains("HTTP 501") {
            return "服务器可能未实现模型列表接口（\(desc)），可直接手填模型名。"
        }
        if desc.contains("格式") || desc.contains("列表为空") || desc.contains("无法从此") {
            return "服务器未返回兼容模型列表（\(desc)），可直接手填模型名。"
        }
        if desc.contains("未能连接") || desc.contains("网络") {
            return isHTTP
                ? "接口不可达（服务未开启、网络不通或明文域名被系统 ATS 拦截），可手填模型名。"
                : "接口不可达（网络不通或证书异常），请检查地址后重试，也可手填模型名。"
        }
        return "获取列表失败（仍可手填模型名）：\(desc)"
    }

    private func triggerFetchModels() {
        focusedField = nil
        guard isViewActive, !isFetchingModels else { return }
        guard !trimmedEndpoint.isEmpty else {
            catalogFeedback = (true, "请先填写接口地址。")
            return
        }
        guard let requestedEndpoint = catalogEndpoint else {
            catalogFeedback = (
                true,
                isLoopbackInput
                    ? "127.0.0.1 / localhost 指手机本机，请改填目标服务地址。"
                    : "接口地址格式无效，请检查后再获取，或直接手填模型名。"
            )
            return
        }
        let isHTTP = Self.isPlaintextHTTPURL(requestedEndpoint)
        let requestedApprovedHTTP = currentApprovedHTTPEndpoint
        if isHTTP && requestedApprovedHTTP == nil {
            catalogFeedback = (true, "请先在上方确认明文 HTTP 风险并授权该精确地址，再点击获取列表。")
            return
        }
        guard resolvedCatalogURL != nil else {
            catalogFeedback = (true, "无法从此地址推导 /models 接口，请直接手填模型名。")
            return
        }

        let requestedKey = trimmedKey
        let requestedRuntime = StoryModelRuntimeSettings(streamEnabled: streamEnabled, protocolSettings: protocolSettings)
        let requestedModel = trimmedModel
        let requestID = UUID()

        activeFetchID = requestID
        isFetchingModels = true
        catalogFeedback = nil
        fetchedModels = []
        modelFilterText = ""
        fetchTask?.cancel()

        fetchTask = Task { @MainActor in
            let lease = StoryActiveRequestLifecycle.shared.begin(reason: "查询模型列表")
            let startedAt = ProcessInfo.processInfo.systemUptime
            defer { StoryActiveRequestLifecycle.shared.end(lease) }
            defer {
                if activeFetchID == requestID {
                    isFetchingModels = false
                    activeFetchID = nil
                    fetchTask = nil
                }
            }
            do {
                let models = try await StoryModelCatalog.fetch(
                    endpoint: requestedEndpoint,
                    apiKey: requestedKey,
                    approvedLANEndpoint: requestedApprovedHTTP,
                    runtime: requestedRuntime,
                    model: requestedModel
                )
                let durationMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)
                StoryRequestLogCenter.shared.recordSuccess(sessionID: nil, role: .catalog, durationMs: durationMs)
                guard !Task.isCancelled,
                      activeFetchID == requestID,
                      isViewActive,
                      catalogEndpoint == requestedEndpoint,
                      trimmedKey == requestedKey,
                      currentApprovedHTTPEndpoint == requestedApprovedHTTP else {
                    return
                }
                fetchedModels = models
                if models.isEmpty {
                    catalogFeedback = (true, "未返回可用模型，可手动填写。")
                } else {
                    catalogFeedback = (false, "已获取 \(models.count) 个模型，选择后需点击保存。")
                }
            } catch is CancellationError {
                let durationMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)
                StoryRequestLogCenter.shared.recordCancelled(sessionID: nil, role: .catalog, durationMs: durationMs)
                return
            } catch {
                let durationMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)
                StoryRequestLogCenter.shared.recordFailure(sessionID: nil, role: .catalog, error: error, durationMs: durationMs)
                guard !Task.isCancelled,
                      activeFetchID == requestID,
                      isViewActive,
                      catalogEndpoint == requestedEndpoint,
                      trimmedKey == requestedKey,
                      currentApprovedHTTPEndpoint == requestedApprovedHTTP else {
                    return
                }
                catalogFeedback = (true, Self.formatCatalogFailure(error, isHTTP: isHTTP))
            }
        }
    }

    private func finishConfiguration() {
        if let saved = existingConfig, matchesSavedEndpointExactly, trimmedModel == saved.model, trimmedKey.isEmpty {
            guard let runtime = parsedRuntimeInput.settings else {
                feedbackMessage = (true, parsedRuntimeInput.errorMessage ?? "请检查运行参数。")
                return
            }
            if runtime != saved.runtime || directStorySendEnabled != saved.directStorySend {
                do {
                    let updated = try StoryModelVault.updateRuntime(runtime, directStorySend: directStorySendEnabled, expected: saved)
                    existingConfig = updated; onSaved(updated)
                } catch {
                    feedbackMessage = (true, "保存运行参数失败：\(error.localizedDescription)")
                    return
                }
            }
        }
        dismiss()
    }

    private func saveConfiguration() {
        focusedField = nil
        guard canSave,
              let targetEndpoint = normalizedEndpoint,
              let runtimeSettings = parsedRuntimeInput.settings else { return }
        if needsOriginKeyDecision && !preserveKeyAcrossOriginChange {
            feedbackMessage = (true, "检测到接口地址已更换：如需继续使用原密钥，请开启「更换地址后仍保留原密钥」；如需使用新密钥请直接填写，或先删除配置。")
            return
        }
        let approvedHTTP = currentApprovedHTTPEndpoint
        let allowDirectSend = directStorySendEnabled
        do {
            if canKeepSavedKey && matchesSavedEndpointExactly {
                try StoryModelVault.saveKeepingKey(
                    endpoint: targetEndpoint, model: trimmedModel, approvedLANEndpoint: approvedHTTP,
                    directStorySend: allowDirectSend, runtime: runtimeSettings
                )
            } else if canKeepSavedKey {
                try StoryModelVault.savePreservingKey(
                    endpoint: targetEndpoint,
                    model: trimmedModel,
                    approvedLANEndpoint: approvedHTTP,
                    directStorySend: allowDirectSend,
                    runtime: runtimeSettings
                )
            } else {
                try StoryModelVault.save(
                    endpoint: targetEndpoint,
                    model: trimmedModel,
                    apiKey: trimmedKey,
                    approvedLANEndpoint: approvedHTTP,
                    directStorySend: allowDirectSend,
                    runtime: runtimeSettings
                )
            }
            let reloaded = try StoryModelVault.load()
            existingConfig = reloaded
            if let reloaded {
                let savedURL = reloaded.endpoint.absoluteString
                setEndpointProgrammatically(savedURL)
                setModelProgrammatically(reloaded.model)
                approvedHTTPEndpoint = Self.isPlaintextHTTPURL(savedURL) ? savedURL : nil
                directStorySendEnabled = reloaded.directStorySend && !StoryModelVault.usesLegacyLiteralEndpoint(reloaded)
                applyRuntimeSettings(reloaded.runtime)
            } else {
                approvedHTTPEndpoint = nil
                directStorySendEnabled = false
                applyRuntimeSettings(.default)
            }
            apiKeyText = ""
            hasSavedChatKey = StoryModelVault.hasSavedKey()
            preserveKeyAcrossOriginChange = false
            refreshRoleSummaries()
            let directNote = (reloaded?.directStorySend == true) ? "已开启直接发送" : "发送前确认"
            feedbackMessage = (
                false,
                approvedHTTP != nil
                    ? "已保存明文 HTTP 配置 · \(directNote)"
                    : "已保存模型配置 · \(directNote)"
            )
            onSaved(reloaded)
        } catch {
            feedbackMessage = (true, "保存配置失败：\(error.localizedDescription)")
        }
    }

    private func clearConfiguration() {
        focusedField = nil
        cancelModelFetch(clearResults: true)
        cancelChatHealthCheck(clearReport: true)
        highlightHTTPApprovalCard = false
        catalogFeedback = nil
        do {
            try StoryModelVault.clear()
            existingConfig = nil
            approvedHTTPEndpoint = nil
            directStorySendEnabled = false
            applyRuntimeSettings(.default)
            showAdvancedSampling = false
            setEndpointProgrammatically("")
            setModelProgrammatically("")
            apiKeyText = ""
            hasSavedChatKey = false
            preserveKeyAcrossOriginChange = false
            refreshRoleSummaries()
            feedbackMessage = (false, "已删除配置。")
            onSaved(nil)
        } catch {
            feedbackMessage = (true, "删除配置失败：\(error.localizedDescription)")
        }
    }
}

/// Pre-flight confirmation sheet shown before sending a real BYOK network request.
/// Displays full target endpoint, model, preset name (or none), billing warning,
/// ordered session-only messages, and parameters.
@MainActor
struct StoryGenerationConfirmSheet: View {
    let draft: StoryGenerationDraft
    let appearance: LibraryAppearance
    let onConfirm: (StoryGenerationDraft) -> Void
    let onCancel: () -> Void

    @State private var showParameters = false

    private var primaryButtonForeground: Color {
        appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white
    }

    private var isPlaintextHTTP: Bool {
        draft.endpoint.scheme?.lowercased() == "http"
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    targetSummaryCard
                    if isPlaintextHTTP {
                        plaintextHTTPNoticeCard
                    }
                    if !draft.requiresBrowserProcessing, let notice = draft.browserNotice {
                        Label(notice, systemImage: "exclamationmark.triangle")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(appearance.foreground)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(appearance.sealSoft, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .accessibilityIdentifier("story.genConfirm.browserSkipped")
                    }
                    billingNoticeCard
                    StoryModelWirePreview(draft: draft, appearance: appearance)
                    StoryGenerationDetailsView(draft: draft, appearance: appearance)
                    messagesPreviewSection
                    if !draft.unmappedPresetControls.isEmpty {
                        Text("阅境直连 Gemini 时暂不发送 \(draft.unmappedPresetControls.joined(separator: "、"))。预设原值已保留。")
                            .font(.footnote)
                            .foregroundStyle(appearance.secondary)
                    }
                    if !draft.parameters.isEmpty {
                        parametersSection
                    }
                }
                .padding(.horizontal, LibraryAppearance.horizontalInset)
                .padding(.top, 12)
                .padding(.bottom, 24)
            }
            .safeAreaInset(edge: .bottom) {
                confirmFooterBar
            }
            .background(appearance.page.ignoresSafeArea())
            .foregroundStyle(appearance.foreground)
            .tint(appearance.accent)
            .navigationTitle("发送前确认")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(appearance.page, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { onCancel() }
                        .font(AppVisualStyle.actionFont)
                        .foregroundStyle(appearance.secondary)
                        .accessibilityIdentifier("story.genConfirm.cancelTop")
                }
            }
        }
        .accessibilityIdentifier("story.genConfirm.sheet")
    }

    private var targetSummaryCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                YueSeal(systemImage: isPlaintextHTTP ? "lock.open" : "paperplane", appearance: appearance, selected: true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(isPlaintextHTTP ? "明文 HTTP 请求确认" : "目标模型")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(isPlaintextHTTP ? appearance.sealAccent : appearance.secondary)
                    Text(verbatim: draft.model)
                        .font(LibraryAppearance.sectionTitleFont)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
            Divider()
            infoRow(label: "请求地址", value: StoryModelVault.displayEndpoint(draft.endpoint.absoluteString), monospaced: true)
            StoryFittingRow(spacing: 18, stackedSpacing: 8) {
                infoRow(label: "应用预设", value: draft.presetName ?? "未使用预设", monospaced: false)
                infoRow(label: "发送内容", value: "\(draft.messages.count) 条消息 · \(draft.modelRequestBytes) 字节", monospaced: false)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .yuePaper(appearance, selected: true)
        .accessibilityIdentifier("story.genConfirm.summary")
    }

    private func infoRow(label: String, value: String, monospaced: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(appearance.secondary)
            Text(verbatim: value)
                .font(monospaced ? .caption.monospaced() : .footnote.weight(.medium))
                .foregroundStyle(appearance.foreground)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
    }

    private var plaintextHTTPNoticeCard: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.shield.fill")
                .font(.subheadline)
                .foregroundStyle(appearance.sealAccent)
                .accessibilityHidden(true)
            Text("未加密 HTTP 传输：将向 \(StoryModelVault.displayEndpoint(draft.endpoint.absoluteString)) 发送本局上下文，路径可能读取内容与密钥。")
                .font(.caption)
                .foregroundStyle(appearance.foreground)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.sealSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(appearance.sealAccent.opacity(0.38), lineWidth: 0.8)
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier("story.genConfirm.plaintextNotice")
    }

    private var billingNoticeCard: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "network")
                .font(.subheadline)
                .foregroundStyle(appearance.sealAccent)
                .accessibilityHidden(true)
            Text("确认后会向服务商发送请求，可能产生费用。中途取消不会保存半回合。")
                .font(.footnote)
                .foregroundStyle(appearance.foreground)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.sealSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityIdentifier("story.genConfirm.billingNotice")
    }

    @ViewBuilder
    private var messagesPreviewSection: some View {
        YueSectionTitle(title: "按序发送的消息", detail: "展开查看完整内容与来源。", appearance: appearance)
        let costs = draft.contextReport.messageTokens
        ForEach(draft.messages.indices, id: \.self) { index in
            StoryRequestMessagePreview(
                appearance: appearance, index: index, message: draft.messages[index],
                estimatedTokens: costs.indices.contains(index) ? costs[index] : nil
            )
        }
    }

    private var parametersSection: some View {
        DisclosureGroup(isExpanded: $showParameters) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(draft.parameters.keys.sorted(), id: \.self) { key in
                    StoryFittingRow {
                        Text(key).font(.caption.monospaced()).foregroundStyle(appearance.secondary)
                        Text(verbatim: draft.parameters[key] ?? "")
                            .font(.caption.monospaced()).foregroundStyle(appearance.foreground)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                            .textSelection(.enabled)
                    }
                }
            }
            .padding(.top, 8)
        } label: {
            Text("请求参数（\(draft.parameters.count)）")
                .font(.subheadline.weight(.semibold))
        }
        .padding(14)
        .yuePaper(appearance, selected: showParameters, radius: 16)
        .accessibilityIdentifier("story.genConfirm.parameters")
    }

    private var confirmFooterBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) {
                cancelBtn
                confirmBtn
            }
            VStack(spacing: 8) {
                confirmBtn
                cancelBtn
            }
        }
        .padding(.horizontal, LibraryAppearance.horizontalInset)
        .padding(.vertical, 12)
        .background(appearance.surface.opacity(0.96))
        .overlay(alignment: .top) {
            Rectangle().fill(appearance.edge.opacity(0.75)).frame(height: 0.6)
        }
    }

    private var cancelBtn: some View {
        Button {
            onCancel()
        } label: {
            Text("取消")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 46)
        }
        .buttonStyle(AppControlButtonStyle(
            foreground: appearance.secondary,
            surface: appearance.subtleSurface,
            border: appearance.edge.opacity(0.8),
            cornerRadius: 14
        ))
        .accessibilityIdentifier("story.genConfirm.cancel")
    }

    private var confirmBtn: some View {
        Button {
            onConfirm(draft)
        } label: {
            Text("确认发送")
                .font(.subheadline.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 46)
        }
        .buttonStyle(AppControlButtonStyle(
            foreground: primaryButtonForeground,
            surface: appearance.accent,
            cornerRadius: 14
        ))
        .accessibilityIdentifier("story.genConfirm.send")
    }

}

// MARK: - 生图模型独立配置卡（可选）

@MainActor
struct StoryImageModelConfigCard: View {
    let appearance: LibraryAppearance
    @ObservedObject var draftStore: StoryModelRoleDraftStore
    var hasChatModelConfigured: Bool = false

    @ObservedObject private var imageStyleStore = StoryImageStyleObservableStore.shared
    @State private var existingConfig: StoryImageModelConfiguration?
    @State private var hasSavedImageKey = false
    @State private var isPresentingStylePicker = false
    @State private var feedback: (isError: Bool, text: String)?

    private var endpointText: String {
        get { draftStore.image.endpointText }
        nonmutating set { draftStore.image.endpointText = newValue }
    }

    private var modelText: String {
        get { draftStore.image.modelText }
        nonmutating set { draftStore.image.modelText = newValue }
    }

    private var apiKeyText: String {
        get { draftStore.image.apiKeyText }
        nonmutating set { draftStore.image.apiKeyText = newValue }
    }

    private var approvedHTTPEndpoint: String? {
        get { draftStore.image.approvedHTTPEndpoint }
        nonmutating set { draftStore.image.approvedHTTPEndpoint = newValue }
    }

    private var reuseChatKeyOnSave: Bool {
        get { draftStore.image.reuseChatKeyOnSave }
        nonmutating set { draftStore.image.reuseChatKeyOnSave = newValue }
    }

    private var preserveKeyAcrossOriginChange: Bool {
        get { draftStore.image.preserveKeyAcrossOriginChange }
        nonmutating set { draftStore.image.preserveKeyAcrossOriginChange = newValue }
    }
    @State private var fetchedModels: [String] = []
    @State private var modelFilterText: String = ""
    @State private var showAllFetchedModels = false
    @State private var isFetchingModels = false
    @State private var catalogFeedback: (isError: Bool, text: String)?
    @State private var activeFetchID: UUID?
    @State private var fetchTask: Task<Void, Never>?
    @State private var isCheckingHealth = false
    @State private var activeCheckIsProbe = false
    @State private var healthReport: StoryEndpointHealthReport?
    @State private var activeHealthCheckID: UUID?
    @State private var healthCheckTask: Task<Void, Never>?
    @State private var suppressHealthResetForEndpoint: String?
    @State private var suppressHealthResetForApprovedNil = false
    @State private var suppressHealthResetForModel: String?
    @AppStorage(StoryImageRuntimeSettings.autoGenerateKey) private var autoGenerateImages = true
    @State private var maxConcurrentImages: Int = StoryImageRuntimeSettings.maxConcurrent()
    @State private var isViewActive = false
    private enum ImageEndpointMode: Equatable {
        case standardImages
        case chatCompletions
    }

    private var trimmedEndpoint: String {
        endpointText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedModel: String {
        modelText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedKey: String {
        apiKeyText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var normalizedEndpoint: String? {
        guard !trimmedEndpoint.isEmpty else { return nil }
        return StoryImageModelVault.normalizedEndpoint(trimmedEndpoint)
    }

    private var currentEndpointMode: ImageEndpointMode {
        let candidate = (normalizedEndpoint ?? trimmedEndpoint).lowercased()
        if candidate.hasSuffix("/chat/completions") || candidate.hasSuffix("/chat/completions/") {
            return .chatCompletions
        }
        return .standardImages
    }

    private static func catalogEndpoint(from normalizedImageEndpoint: String) -> String {
        let trimmed = normalizedImageEndpoint.hasSuffix("/")
            ? String(normalizedImageEndpoint.dropLast())
            : normalizedImageEndpoint
        for suffix in ["/images/generations", "/images/edits", "/images/variations", "/images"] {
            if trimmed.hasSuffix(suffix) {
                return String(trimmed.dropLast(suffix.count)) + "/chat/completions"
            }
        }
        if trimmed.hasSuffix("/chat/completions") {
            return trimmed
        }
        return trimmed + "/chat/completions"
    }

    private static func rewriteEndpoint(_ raw: String, to mode: ImageEndpointMode) -> String? {
        let base = StoryImageModelVault.normalizedEndpoint(raw) ?? raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty, var components = URLComponents(string: base) else { return nil }
        var path = components.percentEncodedPath
        while path.hasSuffix("/") {
            path.removeLast()
        }
        let removableSuffixes = [
            "/images/generations",
            "/images/edits",
            "/images/variations",
            "/images",
            "/chat/completions",
            "/models"
        ]
        for suffix in removableSuffixes where path.lowercased().hasSuffix(suffix) {
            path.removeLast(suffix.count)
            break
        }
        while path.hasSuffix("/") {
            path.removeLast()
        }
        if !path.lowercased().hasSuffix("/v1") {
            path += "/v1"
        }
        switch mode {
        case .standardImages:
            path += "/images/generations"
        case .chatCompletions:
            path += "/chat/completions"
        }
        components.percentEncodedPath = path
        return components.string
    }

    private var catalogCompatibleEndpoint: String? {
        guard let normalized = normalizedEndpoint else { return nil }
        return Self.catalogEndpoint(from: normalized)
    }

    private var catalogApprovedHTTPEndpoint: String? {
        guard isPlaintextHTTP,
              let normalized = normalizedEndpoint,
              approvedHTTPEndpoint == normalized else { return nil }
        return Self.catalogEndpoint(from: normalized)
    }

    private var resolvedCatalogURL: URL? {
        guard let endpoint = catalogCompatibleEndpoint else { return nil }
        return try? StoryModelCatalog.url(
            endpoint: endpoint,
            approvedLANEndpoint: catalogApprovedHTTPEndpoint
        )
    }

    private var isFetchReady: Bool {
        resolvedCatalogURL != nil
    }

    private var activeModelQuery: String {
        let explicitFilter = modelFilterText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !explicitFilter.isEmpty { return explicitFilter }
        if showAllFetchedModels { return "" }
        return trimmedModel
    }

    private var filteredModels: [String] {
        let query = activeModelQuery
        guard !query.isEmpty else { return fetchedModels }
        return fetchedModels.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    private var isPlaintextHTTP: Bool {
        guard let normalized = normalizedEndpoint else { return false }
        return URL(string: normalized)?.scheme?.lowercased() == "http"
    }

    private var isSameOriginAsSaved: Bool {
        guard let saved = existingConfig?.endpoint.absoluteString,
              let normalized = normalizedEndpoint else { return false }
        return StoryImageModelVault.sameOrigin(saved, normalized)
    }

    private var canKeepSavedKey: Bool {
        trimmedKey.isEmpty && hasSavedImageKey && isSameOriginAsSaved
    }

    @State private var hasSavedChatModelInVault = false

    private var effectiveChatModelConfigured: Bool {
        hasChatModelConfigured || hasSavedChatModelInVault
    }

    private var canSave: Bool {
        guard let normalized = normalizedEndpoint, !trimmedModel.isEmpty else { return false }
        if isPlaintextHTTP {
            return approvedHTTPEndpoint == normalized
        }
        return true
    }

    private var primaryButtonForeground: Color {
        appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white
    }

    var body: some View {
        cardContent
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(appearance.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(appearance.edge.opacity(0.8), lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
            .sheet(isPresented: $isPresentingStylePicker) {
                StoryImageStylePickerSheet(appearance: appearance)
            }
            .onAppear {
                isViewActive = true
                loadConfig()
                imageStyleStore.reload()
                maxConcurrentImages = StoryImageRuntimeSettings.maxConcurrent()
            }
            .onDisappear {
                isViewActive = false
                cancelModelFetch(clearResults: false)
                cancelHealthCheck(clearReport: false)
            }
            .onChange(of: endpointText) { newValue in
                reuseChatKeyOnSave = false
                preserveKeyAcrossOriginChange = false
                cancelModelFetch(clearResults: true)
                catalogFeedback = nil
                if suppressHealthResetForEndpoint == newValue {
                    suppressHealthResetForEndpoint = nil
                } else {
                    cancelHealthCheck(clearReport: true)
                }
            }
            .onChange(of: modelText) { newValue in
                if suppressHealthResetForModel == newValue {
                    suppressHealthResetForModel = nil
                } else {
                    showAllFetchedModels = false
                    cancelHealthCheck(clearReport: true)
                }
            }
            .onChange(of: apiKeyText) { _ in
                if !trimmedKey.isEmpty && reuseChatKeyOnSave {
                    reuseChatKeyOnSave = false
                }
                cancelHealthCheck(clearReport: true)
            }
            .onChange(of: approvedHTTPEndpoint) { newValue in
                if newValue == nil {
                    if suppressHealthResetForApprovedNil {
                        suppressHealthResetForApprovedNil = false
                    } else {
                        cancelHealthCheck(clearReport: true)
                    }
                }
            }
            .onChange(of: autoGenerateImages) { newValue in
                StoryImageRuntimeSettings.setAutoGenerateEnabled(newValue)
            }
            .accessibilityIdentifier("story.imageModel.card")
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerRow
            endpointField
            AnyView(modelField)
            apiKeyField
            defaultImageStyleRow
            imageRuntimeControlsSection
            imageHealthCheckSection
            if let feedback {
                Text(feedback.text)
                    .font(.caption)
                    .foregroundStyle(feedback.isError ? appearance.sealAccent : appearance.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }
            actionButtonsRow
        }
    }

    private var headerRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(appearance.accent)
                .accessibilityHidden(true)
            Text("生图模型（可选）")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(appearance.foreground)
            Spacer(minLength: 4)
            if let existingConfig {
                Text(existingConfig.model)
                    .font(.caption2.monospaced())
                    .foregroundStyle(appearance.accent)
                    .lineLimit(1)
            }
        }
    }

    private var endpointField: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("接口地址")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(appearance.secondary)
                Spacer(minLength: 4)
                endpointModeSwitcher
            }
            TextField("", text: $draftStore.image.endpointText)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(
                            (!trimmedEndpoint.isEmpty && normalizedEndpoint == nil) ? appearance.sealAccent : appearance.edge.opacity(0.85),
                            lineWidth: 0.85
                        )
                        .allowsHitTesting(false)
                }
                .accessibilityIdentifier("story.imageModel.endpoint")
            if !trimmedEndpoint.isEmpty && normalizedEndpoint == nil {
                Text("请输入有效的接口地址，支持 /v1/images/generations（标准生图）或 /v1/chat/completions（对话出图）。")
                    .font(.caption2)
                    .foregroundStyle(appearance.sealAccent)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let normalized = normalizedEndpoint, normalized != trimmedEndpoint {
                VStack(alignment: .leading, spacing: 2) {
                    Text("实际请求地址")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(appearance.secondary)
                    Text(verbatim: StoryModelVault.displayEndpoint(normalized))
                        .font(.caption2.monospaced())
                        .foregroundStyle(appearance.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(currentEndpointMode == .chatCompletions
                     ? "当前为对话出图模式（/v1/chat/completions），适用于多模态对话出图与反代。"
                     : "当前为标准生图模式（/v1/images/generations），可一键切换至对话出图。")
                    .font(.caption2)
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let normalized = normalizedEndpoint, isPlaintextHTTP {
                let approved = approvedHTTPEndpoint == normalized
                Toggle(isOn: Binding(
                    get: { approved },
                    set: { approvedHTTPEndpoint = $0 ? normalized : nil }
                )) {
                    Text("确认使用明文 HTTP：\(normalized)")
                        .font(.caption2)
                        .foregroundStyle(appearance.sealAccent)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .tint(appearance.sealAccent)
            }
        }
    }

    private var endpointModeSwitcher: some View {
        let hasHost = normalizedEndpoint != nil
        return HStack(spacing: 2) {
            endpointModeChip(
                title: "标准生图",
                isSelected: currentEndpointMode == .standardImages,
                disabled: !hasHost
            ) {
                switchEndpointMode(to: .standardImages)
            }
            .accessibilityIdentifier("story.imageModel.mode.standard")

            endpointModeChip(
                title: "对话出图",
                isSelected: currentEndpointMode == .chatCompletions,
                disabled: !hasHost
            ) {
                switchEndpointMode(to: .chatCompletions)
            }
            .accessibilityIdentifier("story.imageModel.mode.chat")
        }
        .padding(2)
        .background(appearance.subtleSurface.opacity(0.75), in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(appearance.edge.opacity(0.55), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
        .opacity(hasHost ? 1 : 0.5)
    }

    private func endpointModeChip(
        title: String,
        isSelected: Bool,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption2.weight(isSelected ? .semibold : .medium))
                .foregroundStyle(isSelected ? appearance.accent : appearance.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(isSelected ? appearance.accentSoft : Color.clear, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func switchEndpointMode(to mode: ImageEndpointMode) {
        guard let rewritten = Self.rewriteEndpoint(trimmedEndpoint, to: mode) else { return }
        guard rewritten != trimmedEndpoint else { return }
        StoryHaptics.selection()
        endpointText = rewritten
        if URL(string: rewritten)?.scheme?.lowercased() == "http" {
            approvedHTTPEndpoint = nil
        }
        feedback = nil
    }

    private var modelField: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("模型")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(appearance.secondary)
                Spacer(minLength: 4)
                if isFetchingModels {
                    Button {
                        cancelModelFetch(clearResults: false)
                        catalogFeedback = (false, "已取消获取模型列表。")
                    } label: {
                        Label("取消", systemImage: "xmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(appearance.sealAccent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(appearance.sealSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("story.imageModel.cancelFetch")
                } else {
                    Button {
                        triggerFetchModels()
                    } label: {
                        Label("获取模型列表", systemImage: "arrow.triangle.2.circlepath")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isFetchReady ? appearance.accent : appearance.secondary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(
                                isFetchReady ? appearance.accentSoft : appearance.subtleSurface.opacity(0.75),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(!isFetchReady)
                    .accessibilityLabel("主动获取当前生图接口的模型列表")
                    .accessibilityIdentifier("story.imageModel.fetchModels")
                }
            }

            TextField("", text: $draftStore.image.modelText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(appearance.edge.opacity(0.85), lineWidth: 0.85)
                        .allowsHitTesting(false)
                }
                .accessibilityIdentifier("story.imageModel.model")

            if let catalogURL = resolvedCatalogURL {
                Text("GET \(catalogURL.absoluteString)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if isFetchingModels {
                HStack(spacing: 8) {
                    ProgressView()
                        .tint(appearance.accent)
                        .scaleEffect(0.85)
                    Text("正在获取模型列表…")
                        .font(.caption)
                        .foregroundStyle(appearance.secondary)
                }
                .padding(.top, 2)
                .accessibilityIdentifier("story.imageModel.fetching")
            }

            if let catalogFeedback {
                Text(catalogFeedback.text)
                    .font(.caption)
                    .foregroundStyle(catalogFeedback.isError ? appearance.sealAccent : appearance.accent)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("story.imageModel.catalogFeedback")
            }

            if !fetchedModels.isEmpty {
                fetchedModelsPickerBlock
            }
        }
    }

    private var fetchedModelsPickerBlock: some View {
        let hasActiveFilter = !activeModelQuery.isEmpty
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(hasActiveFilter ? "匹配 \(filteredModels.count) / \(fetchedModels.count) 个模型" : "共 \(fetchedModels.count) 个模型")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(appearance.secondary)
                Spacer(minLength: 4)
                if hasActiveFilter || filteredModels.count < fetchedModels.count {
                    Button {
                        modelFilterText = ""
                        showAllFetchedModels = true
                        StoryHaptics.selection()
                    } label: {
                        Text("显示全部 (\(fetchedModels.count))")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(appearance.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(appearance.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("story.imageModel.showAll")
                }
            }

            if fetchedModels.count > 6 {
                TextField("筛选模型名（或直接在上方输入）", text: $modelFilterText)
                    .font(.caption)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(appearance.subtleSurface.opacity(0.8), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityIdentifier("story.imageModel.filter")
            }

            if filteredModels.isEmpty {
                Text("没有匹配的模型名，可点击「显示全部」或在上方直接手动填写。")
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
                    .padding(.vertical, 4)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(filteredModels, id: \.self) { candidate in
                            let selected = trimmedModel == candidate
                            Button {
                                modelText = candidate
                                StoryHaptics.selection()
                                catalogFeedback = (false, "已填入「\(candidate)」，保存后生效。")
                            } label: {
                                HStack(spacing: 8) {
                                    Text(candidate)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(selected ? appearance.accent : appearance.foreground)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer(minLength: 4)
                                    if selected {
                                        Image(systemName: "checkmark")
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(appearance.accent)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                                .background(
                                    selected ? appearance.accentSoft : appearance.subtleSurface.opacity(0.55),
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("选择生图模型 \(candidate)")
                            .accessibilityValue(selected ? "已填入" : "未选择")
                        }
                    }
                }
                .frame(height: min(360, max(120, CGFloat(filteredModels.count) * 46)))
                .accessibilityIdentifier("story.imageModel.catalogList")
            }
        }
        .padding(10)
        .background(appearance.subtleSurface.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var apiKeyField: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("API Key（可选）")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(appearance.secondary)
                Spacer(minLength: 4)
                if canKeepSavedKey {
                    Text("已存密钥 · 留空保留")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(appearance.accentSoft, in: Capsule())
                        .accessibilityIdentifier("story.imageModel.keyStatusSaved")
                } else if hasSavedImageKey && trimmedKey.isEmpty && normalizedEndpoint != nil && !isSameOriginAsSaved {
                    Text("已更换域名 · 需重填")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(appearance.sealAccent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(appearance.sealSoft, in: Capsule())
                } else if reuseChatKeyOnSave && trimmedKey.isEmpty {
                    Text("保存时沿用主模型密钥")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(appearance.accentSoft, in: Capsule())
                }
            }
            SecureField("", text: $draftStore.image.apiKeyText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(appearance.edge.opacity(0.85), lineWidth: 0.85)
                        .allowsHitTesting(false)
                }
                .accessibilityIdentifier("story.imageModel.apiKey")

            if canKeepSavedKey {
                Text("留空保存将保持已存密钥（同源切换标准生图与对话出图路径同样保留）；填写新密钥则覆盖。")
                    .font(.caption2)
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if hasSavedImageKey && trimmedKey.isEmpty && normalizedEndpoint != nil && !isSameOriginAsSaved {
                Text("接口域名或端口与已存配置不同，不会自动携带旧密钥；请填写新密钥或开启下方沿用主模型密钥。")
                    .font(.caption2)
                    .foregroundStyle(appearance.sealAccent)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !canKeepSavedKey && effectiveChatModelConfigured && trimmedKey.isEmpty {
                Toggle(isOn: $draftStore.image.reuseChatKeyOnSave) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("沿用主模型密钥")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(appearance.foreground)
                        Text("保存时主动复制对话主模型已存密钥到生图配置")
                            .font(.caption2)
                            .foregroundStyle(appearance.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .tint(appearance.accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(appearance.subtleSurface.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityIdentifier("story.imageModel.reuseChatKey")
            }
        }
    }

    private var defaultImageStyleRow: some View {
        let selected = imageStyleStore.selectedPreset
        return Button {
            StoryHaptics.selection()
            isPresentingStylePicker = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "paintpalette")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .frame(width: 26, height: 26)
                    .background(appearance.accentSoft, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text("默认生图画风")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                    Text(selected.subtitle.isEmpty ? "管理内置与自定义画风提示词" : selected.subtitle)
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 6)

                Text(selected.name)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(appearance.accentSoft, in: Capsule())
                    .lineLimit(1)

                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.secondary.opacity(0.6))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(appearance.subtleSurface.opacity(0.55), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(appearance.edge.opacity(0.6), lineWidth: 0.65)
                    .allowsHitTesting(false)
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("story.imageModel.defaultStyle")
    }

    private var imageRuntimeControlsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: $autoGenerateImages) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("正文自动生图")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                    Text("关闭后浏览历史或新幕不自动联网绘图；已缓存插画仍即时展示，未缓存可手动点「生成画面」。")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(appearance.accent)
            .accessibilityIdentifier("story.imageModel.autoGenerate")

            StoryPortraitAutoToggle()
                .tint(appearance.accent)

            Rectangle()
                .fill(appearance.edge.opacity(0.4))
                .frame(height: 0.5)
                .accessibilityHidden(true)

            StoryInlineImageGuidanceSettingsCard(
                appearance: appearance,
                accessibilityPrefix: "story.imageModel.inlineImageGuidance"
            )

            Rectangle()
                .fill(appearance.edge.opacity(0.4))
                .frame(height: 0.5)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("同时绘制上限")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                    Spacer(minLength: 4)
                    Text("最多 \(maxConcurrentImages) 张并发")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(appearance.secondary)
                }
                HStack(spacing: 6) {
                    ForEach(1...4, id: \.self) { count in
                        let selected = maxConcurrentImages == count
                        Button {
                            StoryHaptics.selection()
                            maxConcurrentImages = count
                            StoryImageRuntimeSettings.setMaxConcurrent(count)
                        } label: {
                            Text("\(count)")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(selected ? primaryButtonForeground : appearance.foreground)
                                .frame(maxWidth: .infinity, minHeight: 32)
                                .background(
                                    selected ? appearance.accent : appearance.surface,
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                )
                                .overlay {
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(
                                            selected ? appearance.accent : appearance.edge.opacity(0.65),
                                            lineWidth: 0.75
                                        )
                                        .allowsHitTesting(false)
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("同时绘制上限 \(count) 张")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .accessibilityIdentifier("story.imageModel.maxConcurrent.\(count)")
                    }
                }
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.subtleSurface.opacity(0.48), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.55), lineWidth: 0.65)
                .allowsHitTesting(false)
        }
    }

    private var imageHealthCheckSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isCheckingHealth {
                HStack(spacing: 8) {
                    ProgressView()
                        .tint(activeCheckIsProbe ? appearance.sealAccent : appearance.accent)
                        .scaleEffect(0.8)
                    Text(activeCheckIsProbe ? "正在试画测试（发起 1 次生图请求）…" : "正在联通自检…")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button {
                        StoryHaptics.selection()
                        cancelHealthCheck(clearReport: false)
                    } label: {
                        Text("取消")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(appearance.sealAccent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(appearance.sealSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("story.imageModel.health.cancel")
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        imageZeroCostCheckButton
                        imageProbeTestButton
                    }
                    VStack(spacing: 8) {
                        imageZeroCostCheckButton
                        imageProbeTestButton
                    }
                }
                Text("联通自检零扣费；「试画测试」将发起 1 次真实生图请求并可能产生服务商计费。")
                    .font(.caption2)
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let healthReport {
                StoryEndpointHealthReportCard(
                    report: healthReport,
                    appearance: appearance,
                    accessibilityPrefix: "story.imageModel.health",
                    reuseChatKeyLabel: canSave ? "沿用主模型密钥并保存复测" : "启用「沿用主模型密钥」"
                ) { action in
                    applyImageHealthAction(action)
                }
            }
        }
    }

    private var imageZeroCostCheckButton: some View {
        Button {
            StoryHaptics.selection()
            triggerImageHealthCheck(runProbe: false)
        } label: {
            Label("联通自检", systemImage: "antenna.radiowaves.left.and.right")
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(AppControlButtonStyle(
            foreground: trimmedEndpoint.isEmpty ? appearance.secondary : appearance.accent,
            surface: trimmedEndpoint.isEmpty ? appearance.subtleSurface.opacity(0.65) : appearance.accentSoft,
            border: trimmedEndpoint.isEmpty ? appearance.edge.opacity(0.55) : appearance.accent.opacity(0.32),
            cornerRadius: 10
        ))
        .disabled(trimmedEndpoint.isEmpty)
        .accessibilityLabel("生图模型联通自检（零扣费）")
        .accessibilityIdentifier("story.imageModel.health.check")
    }

    private var imageProbeTestButton: some View {
        let disabled = trimmedEndpoint.isEmpty || trimmedModel.isEmpty
        return Button {
            StoryHaptics.selection()
            triggerImageHealthCheck(runProbe: true)
        } label: {
            Label("试画测试", systemImage: "paintbrush.pointed")
                .font(.caption.weight(.semibold))
                .frame(maxWidth: .infinity, minHeight: 36)
        }
        .buttonStyle(AppControlButtonStyle(
            foreground: disabled ? appearance.secondary : appearance.sealAccent,
            surface: disabled ? appearance.subtleSurface.opacity(0.65) : appearance.sealSoft,
            border: disabled ? appearance.edge.opacity(0.55) : appearance.sealAccent.opacity(0.35),
            cornerRadius: 10
        ))
        .disabled(disabled)
        .accessibilityLabel("发起单次试画探测请求")
        .accessibilityIdentifier("story.imageModel.health.probe")
    }

    private func cancelHealthCheck(clearReport: Bool) {
        activeHealthCheckID = nil
        healthCheckTask?.cancel()
        healthCheckTask = nil
        isCheckingHealth = false
        activeCheckIsProbe = false
        if clearReport {
            healthReport = nil
        }
    }

    private func triggerImageHealthCheck(
        runProbe: Bool,
        endpointOverride: String? = nil,
        modelOverride: String? = nil,
        approvedOverride: String?? = nil
    ) {
        guard isViewActive else { return }
        let requestedEndpoint = (endpointOverride ?? trimmedEndpoint).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !requestedEndpoint.isEmpty else { return }
        let requestedModel = (modelOverride ?? trimmedModel).trimmingCharacters(in: .whitespacesAndNewlines)
        let requestedKey = trimmedKey
        let requestedNormalized = StoryImageModelVault.normalizedEndpoint(requestedEndpoint)
        let effectiveApproved: String? = {
            if let approvedOverride { return approvedOverride }
            guard let requestedNormalized,
                  URL(string: requestedNormalized)?.scheme?.lowercased() == "http",
                  approvedHTTPEndpoint == requestedNormalized else {
                return nil
            }
            return requestedNormalized
        }()
        let requestID = UUID()

        healthCheckTask?.cancel()
        activeHealthCheckID = requestID
        isCheckingHealth = true
        activeCheckIsProbe = runProbe
        healthReport = nil

        healthCheckTask = Task { @MainActor in
            let lease = StoryActiveRequestLifecycle.shared.begin(reason: "模型自检")
            defer { StoryActiveRequestLifecycle.shared.end(lease) }
            defer {
                if activeHealthCheckID == requestID {
                    isCheckingHealth = false
                    activeCheckIsProbe = false
                    activeHealthCheckID = nil
                    healthCheckTask = nil
                }
            }
            do {
                let report = try await StoryModelHealthChecker.checkImage(
                    endpoint: requestedEndpoint,
                    model: requestedModel,
                    apiKey: requestedKey,
                    approvedLANEndpoint: effectiveApproved,
                    runMinimalGenerationProbe: runProbe
                )
                guard !Task.isCancelled,
                      activeHealthCheckID == requestID,
                      isViewActive,
                      trimmedEndpoint == requestedEndpoint,
                      trimmedModel == requestedModel,
                      trimmedKey == requestedKey else {
                    return
                }
                healthReport = report
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled,
                      activeHealthCheckID == requestID,
                      isViewActive else {
                    return
                }
                feedback = (true, "生图自检失败：\(error.localizedDescription)")
            }
        }
    }

    private func applyImageHealthAction(_ action: StoryEndpointHealthReport.SuggestedAction) {
        StoryHaptics.selection()
        switch action {
        case .switchImageToChatEndpoint:
            applyEndpointRewriteAndRecheck(mode: .chatCompletions)
        case .switchImageToStandardEndpoint:
            applyEndpointRewriteAndRecheck(mode: .standardImages)
        case .reuseChatKey:
            reuseChatKeyOnSave = true
            apiKeyText = ""
            if canSave {
                if let normalized = normalizedEndpoint, endpointText != normalized {
                    suppressHealthResetForEndpoint = normalized
                }
                saveConfig()
                if feedback?.isError != true {
                    triggerImageHealthCheck(runProbe: false, endpointOverride: existingConfig?.endpoint.absoluteString)
                }
            } else {
                cancelHealthCheck(clearReport: true)
                feedback = (false, "已勾选「沿用主模型密钥」，请补全配置并点击「保存生图配置」后复测。")
            }
        case .useModelSuggestion(let suggested):
            if modelText != suggested {
                suppressHealthResetForModel = suggested
                modelText = suggested
            }
            triggerImageHealthCheck(runProbe: false, modelOverride: suggested)
        case .approveHTTP:
            if let normalized = normalizedEndpoint {
                approvedHTTPEndpoint = normalized
                triggerImageHealthCheck(runProbe: false, approvedOverride: .some(normalized))
            }
        case .none:
            break
        }
    }

    private func applyEndpointRewriteAndRecheck(mode: ImageEndpointMode) {
        guard let rewritten = Self.rewriteEndpoint(trimmedEndpoint, to: mode) else { return }
        let isHTTP = URL(string: rewritten)?.scheme?.lowercased() == "http"
        if isHTTP, approvedHTTPEndpoint != nil {
            suppressHealthResetForApprovedNil = true
            approvedHTTPEndpoint = nil
        }
        if endpointText != rewritten {
            suppressHealthResetForEndpoint = rewritten
            endpointText = rewritten
        }
        feedback = nil
        triggerImageHealthCheck(
            runProbe: false,
            endpointOverride: rewritten,
            approvedOverride: .some(nil)
        )
    }
    private var actionButtonsRow: some View {
        HStack(spacing: 10) {
            Button {
                saveConfig()
            } label: {
                Text("保存生图配置")
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 38)
            }
            .buttonStyle(AppControlButtonStyle(
                foreground: primaryButtonForeground,
                surface: appearance.accent,
                cornerRadius: 11
            ))
            .disabled(!canSave)
            .accessibilityIdentifier("story.imageModel.save")

            if existingConfig != nil {
                Button {
                    clearConfig()
                } label: {
                    Text("清除")
                        .font(.caption.weight(.medium))
                        .frame(minWidth: 64, minHeight: 38)
                }
                .buttonStyle(AppControlButtonStyle(
                    foreground: appearance.sealAccent,
                    surface: appearance.sealSoft,
                    border: appearance.sealAccent.opacity(0.35),
                    cornerRadius: 11
                ))
                .accessibilityIdentifier("story.imageModel.clear")
            }
        }
    }

    private func loadConfig() {
        Task {
            let loaded: (hasKey: Bool, saved: StoryImageModelConfiguration?, hasChat: Bool) = await Task.detached(priority: .userInitiated) {
                let hasKey = StoryImageModelVault.hasSavedKey()
                let saved = try? StoryImageModelVault.load()
                let hasChat = (try? StoryModelVault.load()) != nil
                return (hasKey, saved, hasChat)
            }.value
            await MainActor.run {
                guard isViewActive else { return }
                hasSavedImageKey = loaded.hasKey
                existingConfig = loaded.saved
                hasSavedChatModelInVault = loaded.hasChat
                guard !draftStore.image.isHydrated else { return }
                draftStore.image.isHydrated = true
                guard let saved = loaded.saved else { return }
                endpointText = saved.endpoint.absoluteString
                modelText = saved.model
                if saved.endpoint.scheme?.lowercased() == "http" {
                    approvedHTTPEndpoint = saved.endpoint.absoluteString
                }
            }
        }
    }
    private func saveConfig() {
        feedback = nil
        guard let normalized = normalizedEndpoint else {
            feedback = (true, "请输入有效的接口地址。")
            return
        }
        let approved = isPlaintextHTTP ? approvedHTTPEndpoint : nil
        let savedEndpoint = existingConfig?.endpoint.absoluteString
        let shouldKeepKey = trimmedKey.isEmpty
            && StoryImageModelVault.hasSavedKey()
            && savedEndpoint.map { StoryImageModelVault.sameOrigin($0, normalized) } == true

        if trimmedKey.isEmpty && hasSavedImageKey && !shouldKeepKey && !reuseChatKeyOnSave {
            feedback = (true, "更换生图地址后，请填写新密钥、勾选「沿用主模型密钥」，或先清除原配置再保存。")
            return
        }

        do {
            let note: String
            if shouldKeepKey {
                try StoryImageModelVault.saveKeepingKey(
                    endpoint: normalized,
                    model: trimmedModel,
                    approvedLANEndpoint: approved
                )
                note = "已保存生图模型配置（已保留原有密钥）。"
            } else if trimmedKey.isEmpty && reuseChatKeyOnSave {
                try StoryImageModelVault.saveReusingChatKey(
                    endpoint: normalized,
                    model: trimmedModel,
                    approvedLANEndpoint: approved
                )
                note = "已保存生图模型配置（已沿用主模型密钥）。"
            } else {
                try StoryImageModelVault.save(
                    endpoint: normalized,
                    model: trimmedModel,
                    apiKey: trimmedKey,
                    approvedLANEndpoint: approved
                )
                note = "已保存生图模型配置。"
            }
            let reloaded = try? StoryImageModelVault.load()
            existingConfig = reloaded
            hasSavedImageKey = StoryImageModelVault.hasSavedKey()
            if let reloaded {
                endpointText = reloaded.endpoint.absoluteString
                if reloaded.endpoint.scheme?.lowercased() == "http" {
                    approvedHTTPEndpoint = reloaded.endpoint.absoluteString
                }
            }
            apiKeyText = ""
            reuseChatKeyOnSave = false
            feedback = (false, note)
        } catch {
            feedback = (true, "保存生图配置失败：\(error.localizedDescription)")
        }
    }

    private func clearConfig() {
        feedback = nil
        cancelHealthCheck(clearReport: true)
        do {
            try StoryImageModelVault.clear()
            existingConfig = nil
            hasSavedImageKey = false
            reuseChatKeyOnSave = false
            endpointText = ""
            modelText = ""
            apiKeyText = ""
            approvedHTTPEndpoint = nil
            feedback = (false, "已清除生图模型配置。")
        } catch {
            feedback = (true, "清除生图配置失败。")
        }
    }
    private func cancelModelFetch(clearResults: Bool) {
        activeFetchID = nil
        fetchTask?.cancel()
        fetchTask = nil
        isFetchingModels = false
        if clearResults {
            fetchedModels = []
            modelFilterText = ""
        }
    }

    private func triggerFetchModels() {
        guard let endpoint = catalogCompatibleEndpoint else {
            catalogFeedback = (true, "请先填写有效的生图接口地址。")
            return
        }
        let approved = catalogApprovedHTTPEndpoint
        if isPlaintextHTTP && approved == nil {
            catalogFeedback = (true, "请先勾选确认使用明文 HTTP。")
            return
        }
        let requestedKey = trimmedKey
        let requestID = UUID()
        activeFetchID = requestID
        isFetchingModels = true
        catalogFeedback = nil
        fetchedModels = []
        modelFilterText = ""
        fetchTask?.cancel()

        fetchTask = Task { @MainActor in
            let lease = StoryActiveRequestLifecycle.shared.begin(reason: "查询模型列表")
            defer { StoryActiveRequestLifecycle.shared.end(lease) }
            defer {
                if activeFetchID == requestID {
                    isFetchingModels = false
                    activeFetchID = nil
                    fetchTask = nil
                }
            }
            do {
                let models = try await StoryModelCatalog.fetch(
                    endpoint: endpoint,
                    apiKey: requestedKey,
                    approvedLANEndpoint: approved,
                    preferImageVaultKey: true
                )
                guard !Task.isCancelled,
                      activeFetchID == requestID,
                      isViewActive,
                      catalogCompatibleEndpoint == endpoint,
                      trimmedKey == requestedKey else {
                    return
                }
                fetchedModels = models
                if models.isEmpty {
                    catalogFeedback = (true, "未返回可用模型，可手动填写。")
                } else {
                    catalogFeedback = (false, "已获取 \(models.count) 个模型，点击即可填入。")
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled,
                      activeFetchID == requestID,
                      isViewActive,
                      catalogCompatibleEndpoint == endpoint,
                      trimmedKey == requestedKey else {
                    return
                }
                catalogFeedback = (true, "获取模型列表失败：\(error.localizedDescription)")
            }
        }
    }
}

// MARK: - Multi-Model Profile Switcher Card

@MainActor
private struct StoryFeatureModelRoutingCard: View {
    let appearance: LibraryAppearance
    var directorOnly = false
    @AppStorage(StoryInlineImageGuidance.directorFollowChatKey) private var followChat = false
    @State private var profiles: [StoryModelProfile] = []
    @State private var selectedProfileIDs: [StoryFeatureModelSlot: UUID?] = [:]
    @State private var directSendBySlot: [StoryFeatureModelSlot: Bool] = [:]
    @State private var routingErrorMessage: String?
    @State private var routingRevision = UUID()
    @State private var routingLoaded = false
    @State private var invalidDirectorBinding = false

    private var textProfiles: [StoryModelProfile] {
        profiles.filter { $0.role != .image }
    }

    private func slotTitle(_ slot: StoryFeatureModelSlot) -> String {
        switch slot {
        case .deconstruction: return "原著拆书"
        case .illustrationDirector: return "正文画面导演"
        case .fateDiceJudge: return "命运骰子裁判"
        case .stageSummary: return "阶段摘要"
        }
    }

    private struct Routes: Sendable {
        let profiles: [StoryModelProfile]
        var ids: [StoryFeatureModelSlot: UUID?] = [:]
        var permissions: [StoryFeatureModelSlot: Bool] = [:]
        var invalidDirector = false
    }

    // Reading a saved text profile may touch the keychain. A shortcut from
    // the prologue needs just the director selection, never every module.
    private nonisolated static func loadRoutes(directorOnly: Bool) async throws -> Routes {
        var result = Routes(profiles: try StoryModelVault.listProfiles())
        let slots = directorOnly ? [StoryFeatureModelSlot.illustrationDirector] : StoryFeatureModelSlot.allCases
        for slot in slots {
            try Task.checkCancellation()
            let id = StoryFeatureModelRouting.profileID(for: slot)
            result.ids[slot] = id
            if let id {
                result.permissions[slot] = (try? StoryModelVault.loadConfiguration(forProfileID: id))?.directStorySend
            } else if slot == .illustrationDirector {
                result.invalidDirector = StoryDirectorRouting.dedicated
            }
        }
        return result
    }

    private func reloadRoutingState() {
        routingLoaded = false
        routingRevision = UUID()
    }

    private func choose(_ id: UUID?, for slot: StoryFeatureModelSlot) {
        selectedProfileIDs[slot] = id
        StoryFeatureModelRouting.setProfileID(id, for: slot)
        routingErrorMessage = nil
        NotificationCenter.default.post(name: .storyModelConfigurationDidChange, object: nil)
        StoryHaptics.selection()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(directorOnly ? "序幕与正文导演" : "功能模型分流")
                .accessibilityIdentifier(directorOnly ? "story.model.directorDestination" : "story.model.featureRoutes")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(appearance.foreground)
            Text(directorOnly ? "选择已保存的文字档案，或用下方摘要模型。返回故事后点「补画序幕」才会发送。"
                              : "可为每项功能指定文字档案。导演跟随默认时优先用摘要模型，只有未设置摘要且允许跟随时才用主对话。")
                .font(.caption2)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ForEach(directorOnly ? [StoryFeatureModelSlot.illustrationDirector] : StoryFeatureModelSlot.allCases, id: \.self) { slot in
                let boundID = selectedProfileIDs[slot] ?? nil
                let boundProfile = boundID.flatMap { id in textProfiles.first(where: { $0.id == id }) }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(slotTitle(slot))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.foreground)
                        Spacer(minLength: 8)
                        Picker(
                            slotTitle(slot),
                            selection: Binding<UUID?>(
                                get: { selectedProfileIDs[slot] ?? nil },
                                set: { newID in choose(newID, for: slot) }
                            )
                        ) {
                            Text("跟随默认").tag(UUID?.none)
                            if let boundID, boundProfile == nil {
                                Text("原档案不可用").tag(Optional(boundID))
                            }
                            ForEach(textProfiles) { profile in
                                Text("\(profile.name) · \(profile.model)").tag(Optional(profile.id))
                            }
                        }
                        .pickerStyle(.menu)
                        .labelsHidden()
                        .tint(appearance.accent)
                        .accessibilityIdentifier("story.model.featureRouting.\(slot.rawValue)")
                    }

                    if slot == .illustrationDirector, invalidDirectorBinding {
                        Text("原导演档案标识无法读取，请重新选择。").font(.footnote)
                        Button("清除失效选择，跟随默认") { choose(nil, for: slot) }
                    }
                    if directorOnly && boundID == nil && !invalidDirectorBinding {
                        Toggle("未配置摘要时允许跟随主对话", isOn: $followChat)
                            .font(.footnote)
                    }
                    if let boundProfile, let isApproved = directSendBySlot[slot] {
                        HStack(alignment: .center, spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(boundProfile.model) · \(StoryModelVault.displayEndpoint(boundProfile.endpoint))")
                                    .font(.caption2)
                                    .foregroundStyle(appearance.secondary)
                                    .lineLimit(1)
                                Text(isApproved ? "已授权后台/分流直发" : "未授权后台/分流直发（可能被拦截）")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(isApproved ? appearance.accent : appearance.sealAccent)
                            }
                            Spacer(minLength: 4)
                            Button(isApproved ? "撤销直发" : "授权直发") {
                                do {
                                    try StoryModelVault.updateProfileDirectSend(!isApproved, profileID: boundProfile.id)
                                    routingErrorMessage = nil
                                    reloadRoutingState()
                                    StoryHaptics.selection()
                                } catch {
                                    routingErrorMessage = "更新配置档授权失败：\(error.localizedDescription)"
                                }
                            }
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(isApproved ? appearance.secondary : appearance.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background((isApproved ? appearance.subtleSurface : appearance.accentSoft), in: Capsule())
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("story.model.featureRouting.directSend.\(slot.rawValue)")
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(appearance.subtleSurface.opacity(0.55), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    } else if routingLoaded && boundID != nil {
                        Text("档案不可用，请重新选择可读取的文字档案。")
                            .font(.caption).foregroundStyle(appearance.sealAccent)
                    }
                }
                .disabled(!routingLoaded)
            }

            if let routingErrorMessage {
                Text(routingErrorMessage)
                    .font(.caption2)
                    .foregroundStyle(appearance.sealAccent)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .task(id: routingRevision) {
            let revision = routingRevision
            do {
                let fresh = try await Self.loadRoutes(directorOnly: directorOnly)
                guard !Task.isCancelled, revision == routingRevision else { return }
                profiles = fresh.profiles
                selectedProfileIDs = fresh.ids
                invalidDirectorBinding = fresh.invalidDirector
                directSendBySlot = fresh.permissions
                routingLoaded = true
                routingErrorMessage = nil
            } catch {
                guard !Task.isCancelled, revision == routingRevision else { return }
                routingErrorMessage = "暂时读不到已保存的档案。请稍后重新打开模型配置。"
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .storyModelConfigurationDidChange)) { _ in
            reloadRoutingState()
        }
    }
}

@MainActor
private struct StoryModelProfileSwitcherCard: View {
    let appearance: LibraryAppearance
    let currentEndpoint: String
    let currentModel: String
    let currentAPIKey: String
    let approvedHTTPEndpoint: String?
    let currentRuntime: StoryModelRuntimeSettings?
    let canCopyChatKey: Bool
    let onActivated: (StoryModelProfileRole) -> Void
    @State private var profiles: [StoryModelProfile] = []
    @State private var activeSummaryModel: String?
    @State private var newProfileName: String = ""
    @State private var selectedSaveRole: StoryModelProfileRole = .chat
    @State private var saveProfileDirectSend = false
    @State private var pendingReplacement: StoryModelProfile?
    @State private var pendingDeletion: StoryModelProfile?
    @State private var isShowingSaveRow = false
    @State private var statusMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "square.stack.3d.up")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .accessibilityHidden(true)
                Text("多模型预设档")
                    .font(LibraryAppearance.bookTitleFont)
                    .foregroundStyle(appearance.foreground)
                Spacer(minLength: 4)
                Button {
                    isShowingSaveRow.toggle()
                    if isShowingSaveRow && newProfileName.isEmpty && !currentModel.isEmpty {
                        newProfileName = currentModel
                    }
                } label: {
                    Label(isShowingSaveRow ? "收起" : "存为新档", systemImage: isShowingSaveRow ? "chevron.up" : "plus")
                        .frame(minHeight: 44)
                }
                .font(.footnote.weight(.semibold))
                .foregroundStyle(appearance.accent)
                .buttonStyle(YuePressStyle())
                .accessibilityIdentifier("story.model.profiles.toggleSave")
            }

            if let activeSummaryModel, !activeSummaryModel.isEmpty {
                Text("当前摘要/任务模型：\(activeSummaryModel)")
                    .font(.caption2)
                    .foregroundStyle(appearance.secondary)
            }

            if isShowingSaveRow {
                VStack(alignment: .leading, spacing: 8) {
                    Text("配置档名称")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(appearance.secondary)
                    TextField("默认使用模型名", text: $newProfileName)
                        .font(.callout)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .frame(minHeight: 44)
                        .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    StoryFittingRow {
                        Picker("用途", selection: $selectedSaveRole) {
                            Text("对话主模型").tag(StoryModelProfileRole.chat)
                            Text("摘要/任务模型").tag(StoryModelProfileRole.summary)
                        }
                        .pickerStyle(.segmented)

                        Button {
                            saveCurrentAsProfile()
                        } label: {
                            Text("保存")
                                .font(.subheadline.weight(.semibold))
                                .frame(minWidth: 54, minHeight: 44)
                                .background(appearance.accentSoft, in: Capsule())
                        }
                        .foregroundStyle(appearance.accent)
                        .buttonStyle(YuePressStyle())
                        .disabled(currentEndpoint.isEmpty || currentModel.isEmpty || currentRuntime == nil)
                    }

                    Text(credentialDescription)
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if profiles.contains(where: { $0.role == selectedSaveRole }) {
                        Menu("用当前表单更新已有配置档") {
                            ForEach(profiles.filter { $0.role == selectedSaveRole }) { profile in
                                Button("\(profile.name) · \(profile.model)") { pendingReplacement = profile }
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .disabled(currentEndpoint.isEmpty || currentModel.isEmpty || currentRuntime == nil)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Toggle(isOn: $saveProfileDirectSend) {
                            Text("允许作为后台任务/分流直发档")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(appearance.foreground)
                        }
                        .tint(appearance.accent)
                        .accessibilityIdentifier("story.model.profiles.saveDirectSend")

                        Text("目标：\(currentEndpoint.isEmpty ? "当前地址" : StoryModelVault.displayEndpoint(currentEndpoint))（\(currentModel.isEmpty ? "当前模型" : currentModel)）。开启后若将该档用于后台摘要、周期任务或功能分流，可无需逐次确认直接发送，可能产生费用。")
                            .font(.caption2)
                            .foregroundStyle(appearance.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(8)
                    .background(appearance.subtleSurface.opacity(0.55), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .padding(10)
                .background(appearance.page.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .yueRevealTransition()
            }

            if profiles.isEmpty {
                Text("填写上方接口和模型后，轻点「存为新档」。之后可切换主对话、摘要或任务模型。")
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView(.horizontal, showsIndicators: true) {
                    LazyHStack(spacing: 8) {
                        ForEach(profiles) { profile in
                            profileChip(profile)
                        }
                    }
                    .padding(.bottom, 6)
                }
                .confirmationDialog(
                    "删除「\(pendingDeletion?.name ?? "")」？",
                    isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
                    titleVisibility: .visible, presenting: pendingDeletion
                ) { profile in
                    Button("删除配置档", role: .destructive) { delete(profile) }
                    Button("取消", role: .cancel) {}
                } message: { profile in
                    Text("使用 \(profile.model) 的这份配置档将从本机移除。请核对使用它的角色和任务。")
                }
            }

            if let statusMessage {
                Text(statusMessage)
                    .font(.caption2)
                    .foregroundStyle(appearance.sealAccent)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .yuePaper(appearance, selected: isShowingSaveRow, radius: 16)
        .onChange(of: currentEndpoint) { _ in
            if saveProfileDirectSend {
                saveProfileDirectSend = false
            }
        }
        .onChange(of: currentModel) { _ in
            if saveProfileDirectSend {
                saveProfileDirectSend = false
            }
        }
        .onChange(of: currentRuntime?.protocolSettings.kind) { _ in
            saveProfileDirectSend = false
            pendingReplacement = nil
        }
        .confirmationDialog(
            "更新「\(pendingReplacement?.name ?? "")」？",
            isPresented: Binding(get: { pendingReplacement != nil }, set: { if !$0 { pendingReplacement = nil } }),
            titleVisibility: .visible,
            presenting: pendingReplacement
        ) { profile in
            Button("确认更新", role: .destructive) { saveCurrentAsProfile(replacing: profile) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("绑定该配置档的角色和任务下次会使用 \(StoryModelVault.displayEndpoint(currentEndpoint))（\(currentModel)）。\(credentialDescription)")
        }
        .task {
            let (saved, summary) = await Task.detached(priority: .userInitiated) {
                ((try? StoryModelVault.listProfiles()) ?? [], (try? StoryModelVault.loadSummaryConfiguration())?.model)
            }.value
            guard !Task.isCancelled else { return }; profiles = saved; activeSummaryModel = summary
        }
        .accessibilityIdentifier("story.model.profiles.card")
    }

    private func profileChip(_ profile: StoryModelProfile) -> some View {
        HStack(spacing: 6) {
            Button {
                activate(profile)
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(profile.name)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(appearance.foreground)
                            .lineLimit(1)
                        Text(roleBadge(profile.role))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(appearance.accent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(appearance.accentSoft, in: Capsule())
                    }
                    Text(profile.role == .image ? profile.model : "\((profile.protocolKind ?? .chat).title) · \(profile.model)")
                        .font(.caption)
                        .foregroundStyle(appearance.secondary)
                        .lineLimit(1)
                    Text(verbatim: StoryModelVault.displayEndpoint(profile.endpoint))
                        .font(.caption2.monospaced()).foregroundStyle(appearance.secondary)
                        .lineLimit(1)
                }
                .frame(minHeight: 44)
            }
            .buttonStyle(YuePressStyle())
            .accessibilityHint("切换到这份配置档")

            Button {
                pendingDeletion = profile
            } label: {
                Image(systemName: "trash")
                    .font(.subheadline)
                    .foregroundStyle(appearance.sealAccent)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(YuePressStyle())
            .accessibilityLabel("删除配置档 \(profile.name)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.55), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    private func roleBadge(_ role: StoryModelProfileRole) -> String {
        switch role {
        case .chat: return "对话"
        case .summary: return "摘要"
        case .image: return "生图"
        }
    }

    private func reloadProfiles() {
        profiles = (try? StoryModelVault.listProfiles()) ?? []
        activeSummaryModel = (try? StoryModelVault.loadSummaryConfiguration())?.model
    }

    private var credentialDescription: String {
        if !currentAPIKey.isEmpty { return "配置档将保存上方新输入的密钥。可在群聊成员里为每个角色指定配置档。" }
        if canCopyChatKey { return "配置档将复制此地址已保存的主模型密钥。可在群聊成员里为每个角色指定配置档。" }
        return "此地址没有可自动沿用的主模型密钥。留空将保存无密钥配置。"
    }

    private func saveCurrentAsProfile(replacing previous: StoryModelProfile? = nil) {
        guard let currentRuntime else { return }
        let trimmedName = newProfileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmedName.isEmpty ? currentModel : trimmedName
        do {
            _ = try StoryModelVault.saveProfile(
                id: previous?.id ?? UUID(),
                name: previous?.name ?? finalName,
                role: selectedSaveRole,
                endpoint: currentEndpoint,
                model: currentModel,
                apiKey: currentAPIKey,
                approvedLANEndpoint: approvedHTTPEndpoint,
                runtime: currentRuntime,
                directStorySend: saveProfileDirectSend,
                copyCurrentChatKey: canCopyChatKey && currentAPIKey.isEmpty
            )
            saveProfileDirectSend = false
            statusMessage = previous == nil ? "配置档已保存。" : "已保留档案编号，后续发言会使用更新后的模型。"
            StoryHaptics.commitSuccess()
            reloadProfiles()
        } catch {
            statusMessage = "保存配置档失败：\(error.localizedDescription)"
        }
    }

    private func activate(_ profile: StoryModelProfile) {
        do {
            try StoryModelVault.activateProfile(id: profile.id)
            StoryHaptics.selection()
            statusMessage = nil
            reloadProfiles()
            onActivated(profile.role)
        } catch {
            statusMessage = "切换配置档失败：\(error.localizedDescription)"
        }
    }

    private func delete(_ profile: StoryModelProfile) {
        do {
            try StoryModelVault.deleteProfile(id: profile.id)
            statusMessage = nil
            reloadProfiles()
        } catch {
            statusMessage = "删除配置档失败：\(error.localizedDescription)"
        }
    }
}

// MARK: - Shared Endpoint Health Report Card

@MainActor
private struct StoryEndpointHealthReportCard: View {
    let report: StoryEndpointHealthReport
    let appearance: LibraryAppearance
    let accessibilityPrefix: String
    var reuseChatKeyLabel: String = "启用「沿用主模型密钥」"
    let onApplySuggestedAction: (StoryEndpointHealthReport.SuggestedAction) -> Void

    private var statusColor: Color {
        switch report.status {
        case .ok:
            return appearance.isDarkSurface
                ? Color(red: 0.34, green: 0.78, blue: 0.56)
                : Color(red: 0.14, green: 0.54, blue: 0.36)
        case .warning:
            return appearance.sealAccent
        case .failed:
            return appearance.sealAccent
        }
    }

    private var statusSurface: Color {
        switch report.status {
        case .ok:
            return statusColor.opacity(appearance.isDarkSurface ? 0.16 : 0.11)
        case .warning:
            return appearance.sealSoft.opacity(0.78)
        case .failed:
            return appearance.sealSoft.opacity(0.95)
        }
    }

    private var statusIcon: String {
        switch report.status {
        case .ok:
            return "checkmark.circle.fill"
        case .warning:
            return "exclamationmark.triangle.fill"
        case .failed:
            return "xmark.octagon.fill"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 6) {
                Image(systemName: statusIcon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(statusColor)
                    .accessibilityHidden(true)

                Text(report.headline)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                    .lineLimit(2)

                Spacer(minLength: 4)

                if let matched = report.matchedModelInCatalog {
                    Text(matched ? "目录匹配" : "目录未命中")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(matched ? statusColor : appearance.sealAccent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            matched ? statusColor.opacity(0.14) : appearance.sealSoft,
                            in: Capsule()
                        )
                }

                if let latencyMs = report.latencyMs {
                    Text("\(latencyMs) ms")
                        .font(.caption2.monospacedDigit().weight(.medium))
                        .foregroundStyle(appearance.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(appearance.surface.opacity(0.85), in: Capsule())
                        .accessibilityIdentifier("\(accessibilityPrefix).latency")
                }
            }

            Text(report.detail)
                .font(.caption)
                .foregroundStyle(appearance.foreground.opacity(0.9))
                .fixedSize(horizontal: false, vertical: true)

            if let actionSpec = suggestedActionSpec {
                Button {
                    onApplySuggestedAction(report.suggestedAction)
                } label: {
                    Label(actionSpec.title, systemImage: actionSpec.icon)
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(AppControlButtonStyle(
                    foreground: appearance.accent,
                    surface: appearance.surface,
                    border: appearance.accent.opacity(0.45),
                    cornerRadius: 10
                ))
                .accessibilityIdentifier("\(accessibilityPrefix).action.\(actionSpec.id)")
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(statusSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(statusColor.opacity(0.38), lineWidth: 0.85)
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier("\(accessibilityPrefix).report")
    }

    private var suggestedActionSpec: (id: String, title: String, icon: String)? {
        switch report.suggestedAction {
        case .none:
            return nil
        case .useModelSuggestion(let suggested):
            return ("useModel", "一键替换为 \(suggested) 并重测", "wand.and.stars")
        case .approveHTTP:
            return ("approveHTTP", "一键确认明文 HTTP 并重测", "checkmark.shield")
        case .switchImageToChatEndpoint:
            return ("switchToChat", "切换至 /v1/chat/completions 并复测", "arrow.triangle.swap")
        case .switchImageToStandardEndpoint:
            return ("switchToStandard", "切换至 /v1/images/generations 并复测", "arrow.triangle.swap")
        case .reuseChatKey:
            return ("reuseChatKey", reuseChatKeyLabel, "key.fill")
        }
    }
}

// MARK: - Summary Role Config Tab

@MainActor
private struct StorySummaryModelConfigTab: View {
    let appearance: LibraryAppearance
    @ObservedObject var draftStore: StoryModelRoleDraftStore
    let chatEndpoint: String?
    let hasSavedChatKey: Bool
    let onChanged: () -> Void

    var body: some View {
        StoryAuxiliaryRoleModelTab(
            role: .summary,
            appearance: appearance,
            draftStore: draftStore,
            summaryEndpoint: nil,
            hasSavedSummaryKey: false,
            chatEndpoint: chatEndpoint,
            hasSavedChatKey: hasSavedChatKey,
            onChanged: onChanged
        )
    }
}

@MainActor
private struct StoryAuxiliaryRoleModelTab: View {
    enum Role {
        case summary

        var title: String {
            switch self {
            case .summary: return "摘要/任务模型"
            }
        }

        var explanation: String {
            switch self {
            case .summary:
                return "用于章节摘要、阶段记忆整理与后台循环任务，建议配置响应快、费用低的轻量模型；未配置时默认跟随「主对话模型」。"
            }
        }

        var resetButtonTitle: String {
            switch self {
            case .summary: return "恢复跟随主模型"
            }
        }

        var accessibilityPrefix: String {
            switch self {
            case .summary: return "story.summaryModel"
            }
        }
    }

    let role: Role
    let appearance: LibraryAppearance
    @ObservedObject var draftStore: StoryModelRoleDraftStore
    let summaryEndpoint: String?
    let hasSavedSummaryKey: Bool
    let chatEndpoint: String?
    let hasSavedChatKey: Bool
    let onChanged: () -> Void

    @State private var existingConfig: StoryModelConfiguration?
    @State private var programmaticEndpointSnapshot: String?
    @State private var programmaticModelSnapshot: String?
    @State private var hasSavedOwnKey = false
    @State private var fetchedModels: [String] = []
    @State private var modelFilterText: String = ""
    @State private var showAllFetchedModels = false

    private var activeModelQuery: String {
        let explicitFilter = modelFilterText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !explicitFilter.isEmpty { return explicitFilter }
        if showAllFetchedModels { return "" }
        return trimmedModel
    }

    private var filteredModels: [String] {
        let query = activeModelQuery
        guard !query.isEmpty else { return fetchedModels }
        return fetchedModels.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    private var draft: StoryModelRoleDraftStore.AuxiliaryDraft {
        get {
            switch role {
            case .summary: return draftStore.summary
            }
        }
        nonmutating set {
            switch role {
            case .summary: draftStore.summary = newValue
            }
        }
    }

    private var endpointText: String {
        get { draft.endpointText }
        nonmutating set { draft.endpointText = newValue }
    }

    private var modelText: String {
        get { draft.modelText }
        nonmutating set { draft.modelText = newValue }
    }

    private var apiKeyText: String {
        get { draft.apiKeyText }
        nonmutating set { draft.apiKeyText = newValue }
    }

    private var approvedHTTPEndpoint: String? {
        get { draft.approvedHTTPEndpoint }
        nonmutating set { draft.approvedHTTPEndpoint = newValue }
    }

    private var preserveKeyAcrossOriginChange: Bool {
        get { draft.preserveKeyAcrossOriginChange }
        nonmutating set { draft.preserveKeyAcrossOriginChange = newValue }
    }

    private var reuseSummaryKey: Bool {
        get { draft.reuseSummaryKey }
        nonmutating set { draft.reuseSummaryKey = newValue }
    }

    private var reuseChatKey: Bool {
        get { draft.reuseChatKey }
        nonmutating set { draft.reuseChatKey = newValue }
    }

    private func draftBinding<Value>(_ keyPath: WritableKeyPath<StoryModelRoleDraftStore.AuxiliaryDraft, Value>) -> Binding<Value> {
        Binding(
            get: { draft[keyPath: keyPath] },
            set: { draft[keyPath: keyPath] = $0 }
        )
    }
    private var auxiliaryProtocol: Binding<StoryModelProtocolSettings> {
        Binding(get: { draft.runtime.protocolSettings }, set: { value in
            if value.kind != draft.runtime.protocolSettings.kind {
                let base = StoryModelVault.baseForSwitch(trimmedEndpoint, from: draft.runtime.protocolSettings.kind)
                invalidateTarget()
                if base != trimmedEndpoint { endpointText = base }
            }
            draft.runtime.protocolSettings = value
        })
    }

    private var auxiliaryStream: Binding<Bool> {
        Binding(get: { draft.runtime.streamEnabled }, set: { value in
            if draft.runtime.protocolSettings.kind == .gemini && value != draft.runtime.streamEnabled {
                invalidateTarget()
            }
            draft.runtime.streamEnabled = value
        })
    }

    private func cancelAuxiliaryRequests() {
        currentFetchID = nil
        currentCheckID = nil
        fetchTask?.cancel()
        healthTask?.cancel()
        isFetchingModels = false
        isCheckingHealth = false
    }

    private func invalidateTarget() {
        cancelAuxiliaryRequests()
        approvedHTTPEndpoint = nil
        apiKeyText = ""
        preserveKeyAcrossOriginChange = false
        reuseChatKey = false
        reuseSummaryKey = false
        draft.directStorySend = false
        fetchedModels = []
        catalogFeedback = nil
        healthReport = nil
    }
    @State private var currentFetchID: UUID?
    @State private var currentCheckID: UUID?
    @State private var isFetchingModels = false
    @State private var catalogFeedback: (isError: Bool, text: String)?
    @State private var fetchTask: Task<Void, Never>?
    @State private var isCheckingHealth = false
    @State private var healthReport: StoryEndpointHealthReport?
    @State private var healthTask: Task<Void, Never>?
    @State private var feedbackMessage: (isError: Bool, text: String)?
    @State private var isConfirmingClear = false

    private var primaryButtonForeground: Color {
        appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white
    }

    private var trimmedEndpoint: String {
        endpointText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedModel: String {
        modelText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedKey: String {
        apiKeyText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var normalizedEndpoint: String? {
        guard !trimmedEndpoint.isEmpty else { return nil }
        return StoryModelVault.normalizedEndpoint(trimmedEndpoint, kind: draft.runtime.protocolSettings.kind, model: trimmedModel,
                                                 streamEnabled: draft.runtime.streamEnabled)
    }

    private var catalogEndpoint: String? {
        if trimmedModel.isEmpty && draft.runtime.protocolSettings.kind == .gemini {
            return StoryModelVault.normalizedEndpoint(trimmedEndpoint, kind: .gemini, model: "catalog", streamEnabled: draft.runtime.streamEnabled)
        }
        return normalizedEndpoint
    }

    private var isPlaintextHTTP: Bool {
        guard let normalized = normalizedEndpoint else { return false }
        return URL(string: normalized)?.scheme?.lowercased() == "http"
    }

    private var currentApprovedHTTP: String? {
        guard let normalized = normalizedEndpoint, isPlaintextHTTP, approvedHTTPEndpoint == normalized else {
            return nil
        }
        return normalized
    }

    private var matchesSavedSummaryTarget: Bool {
        guard hasSavedOwnKey, let saved = existingConfig, let normalized = normalizedEndpoint else { return false }
        return saved.endpoint.absoluteString == normalized && saved.runtime.protocolSettings.kind == draft.runtime.protocolSettings.kind
    }

    private var needsOriginKeyDecision: Bool {
        trimmedKey.isEmpty && hasSavedOwnKey && !matchesSavedSummaryTarget && !reuseSummaryKey && !reuseChatKey && existingConfig != nil
    }

    private var canSave: Bool {
        guard let normalized = normalizedEndpoint, !trimmedModel.isEmpty, draft.runtime.protocolSettings.issue == nil else { return false }
        if URL(string: normalized)?.scheme?.lowercased() == "http" {
            return currentApprovedHTTP == normalized
        }
        return true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            explanationCard
            if let existingConfig {
                activeStatusCard(existingConfig)
            }
            StoryModelProtocolEditor(appearance: appearance, settings: auxiliaryProtocol)
            formCard
            .onChange(of: modelText) { _ in
                showAllFetchedModels = false
            }
            if let feedbackMessage {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: feedbackMessage.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(feedbackMessage.isError ? appearance.sealAccent : appearance.accent)
                    Text(feedbackMessage.text)
                        .font(.footnote)
                        .foregroundStyle(appearance.foreground)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(14)
                .background(
                    feedbackMessage.isError ? appearance.sealSoft : appearance.accentSoft,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
            }
            VStack(spacing: 10) {
                Button {
                    saveConfiguration()
                } label: {
                    Text("保存\(role.title)")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 46)
                }
                .buttonStyle(AppControlButtonStyle(
                    foreground: primaryButtonForeground,
                    surface: appearance.accent,
                    cornerRadius: 14
                ))
                .disabled(!canSave)
                .accessibilityIdentifier("\(role.accessibilityPrefix).save")

                if existingConfig != nil {
                    Button {
                        isConfirmingClear = true
                    } label: {
                        Text(role.resetButtonTitle)
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(AppControlButtonStyle(
                        foreground: appearance.sealAccent,
                        surface: appearance.subtleSurface.opacity(0.65),
                        border: appearance.sealAccent.opacity(0.28),
                        cornerRadius: 14
                    ))
                    .accessibilityIdentifier("\(role.accessibilityPrefix).clear")
                }
            }
        }
        .task {
            await loadCurrent()
        }
        .onDisappear {
            cancelAuxiliaryRequests()
        }
        .onChange(of: endpointText) { newValue in
            if programmaticEndpointSnapshot == newValue {
                programmaticEndpointSnapshot = nil
                return
            }
            programmaticEndpointSnapshot = nil
            invalidateTarget()
        }
        .onChange(of: modelText) { newValue in
            if programmaticModelSnapshot == newValue {
                programmaticModelSnapshot = nil
                return
            }
            programmaticModelSnapshot = nil
            healthTask?.cancel()
            healthReport = nil
            if draft.runtime.protocolSettings.kind == .gemini {
                fetchTask?.cancel()
                preserveKeyAcrossOriginChange = false
                reuseChatKey = false
            }
            draftBinding(\.directStorySend).wrappedValue = false
        }
        .onChange(of: apiKeyText) { _ in
            cancelAuxiliaryRequests()
            healthReport = nil
            fetchedModels = []
            catalogFeedback = nil
        }
        .onChange(of: reuseChatKey) { _ in
            cancelAuxiliaryRequests()
            healthReport = nil
            fetchedModels = []
            catalogFeedback = nil
        }
        .confirmationDialog(
            "\(role.resetButtonTitle)？",
            isPresented: $isConfirmingClear,
            titleVisibility: .visible
        ) {
            Button(role.resetButtonTitle, role: .destructive) {
                clearConfiguration()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将清除该角色的独立接口与密钥，改为自动回退。")
        }
    }

    private var explanationCard: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: role == .summary ? "text.book.closed" : "sparkles")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(appearance.accent)
                .padding(.top, 1)
            Text(role.explanation)
                .font(.footnote)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.65), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    private func activeStatusCard(_ config: StoryModelConfiguration) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Circle()
                    .fill(appearance.accent)
                    .frame(width: 7, height: 7)
                Text("\(config.runtime.protocolSettings.kind.title) · \(config.model)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
            }
            Text(verbatim: StoryModelVault.displayEndpoint(config.endpoint.absoluteString))
                .font(.caption)
                .foregroundStyle(appearance.secondary)
                .lineLimit(2)
            if let config = existingConfig, !config.directStorySend {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(appearance.sealAccent)
                        .padding(.top, 2)
                        .accessibilityHidden(true)
                    Text("后台摘要与周期任务尚未开启直接发送授权，回合结束后将无法自动运行。")
                        .font(.caption)
                        .foregroundStyle(appearance.sealAccent)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button("立即开启") {
                        do {
                            try StoryModelVault.updateSummaryDirectSend(true, expected: config)
                            if normalizedEndpoint == config.endpoint.absoluteString, trimmedModel == config.model,
                               draft.runtime.protocolSettings.kind == config.runtime.protocolSettings.kind,
                               trimmedKey.isEmpty, !reuseChatKey {
                                draftBinding(\.directStorySend).wrappedValue = true
                            }
                            existingConfig = try StoryModelVault.loadSummaryConfiguration()
                            feedbackMessage = (false, "已开启摘要与周期任务直接发送授权。")
                            onChanged()
                        } catch {
                            feedbackMessage = (true, "开启失败：\(error.localizedDescription)")
                        }
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(appearance.accentSoft, in: Capsule())
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("story.summaryModel.enableDirectSendNow")
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(appearance.sealSoft.opacity(0.82), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.accentSoft.opacity(0.55), in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
                .strokeBorder(appearance.accent.opacity(0.35), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    private var directSendSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle(isOn: draftBinding(\.directStorySend)) {
                Text("允许摘要与周期任务在回合后直接发送")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
            }
            .tint(appearance.accent)
            .accessibilityIdentifier("story.summaryModel.directSend")

            Text("开启后，每当本幕结束自动生成阶段摘要、防吃书事实与周期任务时，将向 \(normalizedEndpoint.map(StoryModelVault.displayEndpoint) ?? "当前地址")（\(trimmedModel.isEmpty ? "当前模型" : trimmedModel)）发送近期剧情与设定摘要，无需逐次确认，可能产生费用。")
                .font(.caption2)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.subtleSurface.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var formCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            quickSyncRow
            Toggle("流式输出", isOn: auxiliaryStream)
                .font(.subheadline)
                .tint(appearance.accent)
            endpointSection
            modelSection
            apiKeySection
            directSendSection
            healthCheckSection
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.8), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var quickSyncRow: some View {
        let hasSummary = false
        let hasChat = chatEndpoint != nil
        if hasSummary || hasChat {
            HStack(spacing: 8) {
                if hasSummary, let summaryEndpoint {
                    Button {
                        endpointText = summaryEndpoint
                        if URL(string: summaryEndpoint)?.scheme?.lowercased() == "http" {
                            approvedHTTPEndpoint = summaryEndpoint
                        }
                    } label: {
                        Label("同步摘要模型地址", systemImage: "arrow.down.doc")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(appearance.accentSoft, in: Capsule())
                            .foregroundStyle(appearance.accent)
                    }
                    .buttonStyle(.plain)
                }
                if hasChat, let chatEndpoint {
                    Button {
                        if let active = try? StoryModelVault.load(), active.endpoint.absoluteString == chatEndpoint {
                            invalidateTarget()
                            draft.runtime.protocolSettings = active.runtime.protocolSettings
                            draft.runtime.streamEnabled = active.runtime.streamEnabled
                            endpointText = StoryModelVault.displayEndpoint(chatEndpoint)
                        }
                    } label: {
                        Label("同步主模型协议与地址", systemImage: "arrow.down.doc")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(appearance.accentSoft, in: Capsule())
                            .foregroundStyle(appearance.accent)
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }
        }
    }

    private var endpointSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("接口地址")
                .font(.subheadline.weight(.medium))
            TextField("https://api.example.com/v1/chat/completions", text: draftBinding(\.endpointText))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .keyboardType(.URL)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(appearance.edge.opacity(0.85), lineWidth: 0.85)
                        .allowsHitTesting(false)
                }
                .accessibilityIdentifier("\(role.accessibilityPrefix).endpoint")

            if let normalized = normalizedEndpoint, normalized != trimmedEndpoint || isPlaintextHTTP {
                Text(verbatim: StoryModelVault.displayEndpoint(normalized))
                    .textSelection(.enabled)
                    .font(.caption.monospaced())
                    .foregroundStyle(appearance.secondary)
            } else if !trimmedEndpoint.isEmpty && catalogEndpoint == nil {
                Text("请核对协议、地址和模型名称。Gemini 原生需使用 HTTPS 基址。")
                    .font(.caption)
                    .foregroundStyle(appearance.sealAccent)
            }
            if isPlaintextHTTP, let normalized = normalizedEndpoint {
                HStack(spacing: 8) {
                    Toggle(isOn: Binding(
                        get: { approvedHTTPEndpoint == normalized },
                        set: { approvedHTTPEndpoint = $0 ? normalized : nil }
                    )) {
                        Text("确认使用明文 HTTP 地址")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.foreground)
                    }
                    .tint(appearance.accent)
                }
                .padding(10)
                .background(appearance.sealSoft.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }

    private var modelSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("模型名称")
                    .font(.subheadline.weight(.medium))
                Spacer(minLength: 8)
                Button {
                    fetchModels()
                } label: {
                    HStack(spacing: 4) {
                        if isFetchingModels {
                            ProgressView().controlSize(.mini)
                        }
                        Text(isFetchingModels ? "获取中…" : "获取列表")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(appearance.accent)
                }
                .buttonStyle(.plain)
                .disabled(catalogEndpoint == nil || (isPlaintextHTTP && currentApprovedHTTP == nil) || isFetchingModels)
            }

            TextField("例如：gpt-4o-mini / deepseek-chat", text: draftBinding(\.modelText))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(appearance.edge.opacity(0.85), lineWidth: 0.85)
                        .allowsHitTesting(false)
                }
                .accessibilityIdentifier("\(role.accessibilityPrefix).model")

            if let catalogFeedback {
                Text(catalogFeedback.text)
                    .font(.caption)
                    .foregroundStyle(catalogFeedback.isError ? appearance.sealAccent : appearance.secondary)
            }

            if !fetchedModels.isEmpty {
                let hasActiveFilter = !activeModelQuery.isEmpty
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text(hasActiveFilter ? "匹配 \(filteredModels.count) / \(fetchedModels.count) 个模型" : "共 \(fetchedModels.count) 个模型")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(appearance.secondary)
                        Spacer(minLength: 4)
                        if hasActiveFilter || filteredModels.count < fetchedModels.count {
                            Button {
                                modelFilterText = ""
                                showAllFetchedModels = true
                                StoryHaptics.selection()
                            } label: {
                                Text("显示全部 (\(fetchedModels.count))")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(appearance.accent)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(appearance.accentSoft, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    if fetchedModels.count > 6 {
                        TextField("筛选模型名（或直接在上方输入）", text: $modelFilterText)
                            .font(.caption)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled(true)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(appearance.subtleSurface.opacity(0.8), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    if filteredModels.isEmpty {
                        Text("没有匹配的模型名，可点击「显示全部」或在上方直接手动填写。")
                            .font(.caption)
                            .foregroundStyle(appearance.secondary)
                            .padding(.vertical, 4)
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 6) {
                                ForEach(filteredModels, id: \.self) { candidate in
                                    let selected = trimmedModel == candidate
                                    Button {
                                        modelText = candidate
                                        StoryHaptics.selection()
                                        catalogFeedback = (false, "已填入「\(candidate)」，保存后生效。")
                                    } label: {
                                        HStack(spacing: 8) {
                                            Text(candidate)
                                                .font(.caption.monospaced())
                                                .foregroundStyle(selected ? appearance.accent : appearance.foreground)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                            Spacer(minLength: 4)
                                            if selected {
                                                Image(systemName: "checkmark")
                                                    .font(.caption2.weight(.bold))
                                                    .foregroundStyle(appearance.accent)
                                                    .accessibilityHidden(true)
                                            }
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 8)
                                        .frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                                        .background(
                                            selected ? appearance.accentSoft : appearance.subtleSurface.opacity(0.55),
                                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .frame(height: min(360, max(120, CGFloat(filteredModels.count) * 46)))
                    }
                }
                .padding(10)
                .background(appearance.subtleSurface.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }

    private var apiKeySection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("API Key（可选）")
                    .font(.subheadline.weight(.medium))
                Spacer(minLength: 4)
                Text(hasSavedOwnKey ? "已保存密钥 · 留空自动保留" : "尚未保存密钥（本地无鉴权可留空）")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(hasSavedOwnKey ? appearance.accent : appearance.secondary)
            }

            SecureField(hasSavedOwnKey ? "留空将保留已保存密钥" : "输入新密钥，或开启下方沿用开关", text: draftBinding(\.apiKeyText))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(appearance.edge.opacity(0.85), lineWidth: 0.85)
                        .allowsHitTesting(false)
                }
                .accessibilityIdentifier("\(role.accessibilityPrefix).apiKey")

            if needsOriginKeyDecision {
                VStack(alignment: .leading, spacing: 6) {
                    Toggle("更换地址后仍保留原密钥", isOn: draftBinding(\.preserveKeyAcrossOriginChange))
                        .font(.caption.weight(.medium))
                        .tint(appearance.accent)
                    Text(
                        preserveKeyAcrossOriginChange
                            ? "保存时会将原密钥迁移至新地址。"
                            : "接口地址已变更：请开启此开关、开启下方沿用开关，或输入新密钥。"
                    )
                    .font(.caption2)
                    .foregroundStyle(preserveKeyAcrossOriginChange ? appearance.accent : appearance.sealAccent)
                }
                .padding(10)
                .background(
                    (preserveKeyAcrossOriginChange ? appearance.accentSoft : appearance.sealSoft).opacity(0.75),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
            }

            if trimmedKey.isEmpty {
                if hasSavedChatKey {
                    Toggle("沿用主模型密钥", isOn: draftBinding(\.reuseChatKey))
                        .font(.caption.weight(.medium))
                        .tint(appearance.accent)
                }
            }
        }
    }

    private var healthCheckSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                runHealthCheck()
            } label: {
                HStack(spacing: 6) {
                    if isCheckingHealth {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "stethoscope")
                    }
                    Text(isCheckingHealth ? "正在自检…" : "接口自检")
                        .font(.caption.weight(.semibold))
                }
                .frame(maxWidth: .infinity, minHeight: 38)
            }
            .buttonStyle(AppControlButtonStyle(
                foreground: appearance.accent,
                surface: appearance.accentSoft,
                cornerRadius: 10
            ))
            .disabled(trimmedEndpoint.isEmpty || isCheckingHealth)

            if let healthReport {
                StoryEndpointHealthReportCard(
                    report: healthReport,
                    appearance: appearance,
                    accessibilityPrefix: "\(role.accessibilityPrefix).health"
                ) { action in
                    switch action {
                    case .useModelSuggestion(let suggested):
                        modelText = suggested
                        runHealthCheck()
                    case .approveHTTP:
                        if let normalized = normalizedEndpoint {
                            approvedHTTPEndpoint = normalized
                            runHealthCheck()
                        }
                    case .reuseChatKey:
                        reuseChatKey = true
                        runHealthCheck()
                    default:
                        break
                    }
                }
            }
        }
    }

    private func setEndpointProgrammatically(_ raw: String) {
        let value = raw.isEmpty ? "" : StoryModelVault.displayEndpoint(raw)
        if endpointText != value {
            programmaticEndpointSnapshot = value
            endpointText = value
        }
    }

    private func setModelProgrammatically(_ value: String) {
        if modelText != value {
            programmaticModelSnapshot = value
            modelText = value
        }
    }

    private func loadCurrent() async {
        let (loaded, hasKey, runtime) = await Task.detached(priority: .userInitiated) {
            let saved = try? StoryModelVault.loadSummaryConfiguration()
            let runtime = saved?.runtime ?? (try? StoryModelVault.load())?.runtime ?? .default
            return (saved, StoryModelVault.hasSavedSummaryKey(), runtime)
        }.value
        guard !Task.isCancelled else { return }
        hasSavedOwnKey = hasKey
        existingConfig = loaded
        guard !draft.isHydrated else { return }
        draft.isHydrated = true
        draft.runtime = runtime
        if let loaded {
            let url = loaded.endpoint.absoluteString
            setEndpointProgrammatically(url)
            setModelProgrammatically(loaded.model)
            approvedHTTPEndpoint = URL(string: url)?.scheme?.lowercased() == "http" ? url : nil
            draftBinding(\.directStorySend).wrappedValue = loaded.directStorySend && !StoryModelVault.usesLegacyLiteralEndpoint(loaded)
        } else {
            approvedHTTPEndpoint = nil
            draftBinding(\.directStorySend).wrappedValue = false
        }
        apiKeyText = ""
        preserveKeyAcrossOriginChange = false
    }

    private func fetchModels() {
        guard let target = catalogEndpoint else { return }
        let runtime = draft.runtime
        let requestedModel = trimmedModel
        let key = trimmedKey
        let approved = currentApprovedHTTP
        let reuseChat = reuseChatKey
        fetchTask?.cancel()
        let requestID = UUID()
        currentFetchID = requestID
        isFetchingModels = true
        catalogFeedback = nil
        fetchTask = Task { @MainActor in
            let lease = StoryActiveRequestLifecycle.shared.begin(reason: "查询模型列表")
            let startedAt = ProcessInfo.processInfo.systemUptime
            defer { StoryActiveRequestLifecycle.shared.end(lease) }
            defer {
                if currentFetchID == requestID {
                    currentFetchID = nil
                    isFetchingModels = false
                }
            }
            do {
                let models = try await StoryModelCatalog.fetch(
                    endpoint: target,
                    apiKey: key,
                    approvedLANEndpoint: approved,
                    preferSummaryVaultKey: true,
                    preferOnboardingVaultKey: false,
                    reuseSummaryKey: false,
                    reuseChatKey: reuseChat,
                    runtime: runtime,
                    model: requestedModel
                )
                let durationMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)
                StoryRequestLogCenter.shared.recordSuccess(sessionID: nil, role: .catalog, durationMs: durationMs)
                guard !Task.isCancelled, currentFetchID == requestID, target == catalogEndpoint, key == trimmedKey, approved == currentApprovedHTTP,
                      reuseChat == reuseChatKey, runtime.protocolSettings.kind == draft.runtime.protocolSettings.kind else { return }
                fetchedModels = models
                catalogFeedback = (false, models.isEmpty ? "接口返回空模型列表。" : "已获取 \(models.count) 个模型，点选后请保存。")
            } catch is CancellationError {
                let durationMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)
                StoryRequestLogCenter.shared.recordCancelled(sessionID: nil, role: .catalog, durationMs: durationMs)
                return
            } catch {
                let durationMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)
                StoryRequestLogCenter.shared.recordFailure(sessionID: nil, role: .catalog, error: error, durationMs: durationMs)
                guard !Task.isCancelled, currentFetchID == requestID else { return }
                catalogFeedback = (true, "获取模型列表失败：\(error.localizedDescription)")
            }
        }
    }

    private func runHealthCheck() {
        guard !trimmedEndpoint.isEmpty else { return }
        let runtime = draft.runtime
        let target = trimmedEndpoint
        let model = trimmedModel
        let key = trimmedKey
        let approved = currentApprovedHTTP
        let reuseChat = reuseChatKey
        healthTask?.cancel()
        let requestID = UUID()
        currentCheckID = requestID
        isCheckingHealth = true
        healthReport = nil
        healthTask = Task { @MainActor in
            let lease = StoryActiveRequestLifecycle.shared.begin(reason: "模型自检")
            let startedAt = ProcessInfo.processInfo.systemUptime
            defer { StoryActiveRequestLifecycle.shared.end(lease) }
            defer {
                if currentCheckID == requestID {
                    currentCheckID = nil
                    isCheckingHealth = false
                }
            }
            do {
                let report = try await StoryModelHealthChecker.checkSummary(
                    endpoint: target,
                    model: model,
                    apiKey: key,
                    approvedLANEndpoint: approved,
                    reuseChatKey: reuseChat,
                    runtime: runtime
                )
                let durationMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)
                StoryRequestLogCenter.shared.recordSuccess(sessionID: nil, role: .catalog, durationMs: durationMs)
                guard !Task.isCancelled, currentCheckID == requestID, target == trimmedEndpoint, model == trimmedModel, key == trimmedKey,
                      approved == currentApprovedHTTP, reuseChat == reuseChatKey,
                      runtime.protocolSettings.kind == draft.runtime.protocolSettings.kind else { return }
                healthReport = report
            } catch is CancellationError {
                let durationMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)
                StoryRequestLogCenter.shared.recordCancelled(sessionID: nil, role: .catalog, durationMs: durationMs)
                return
            } catch {
                let durationMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)
                StoryRequestLogCenter.shared.recordFailure(sessionID: nil, role: .catalog, error: error, durationMs: durationMs)
                guard !Task.isCancelled, currentCheckID == requestID else { return }
                feedbackMessage = (true, "接口自检失败：\(error.localizedDescription)")
            }
        }
    }

    private func saveConfiguration() {
        guard let target = normalizedEndpoint, !trimmedModel.isEmpty else { return }
        if needsOriginKeyDecision && !preserveKeyAcrossOriginChange {
            feedbackMessage = (true, "接口地址已更换：请开启「更换地址后仍保留原密钥」、开启沿用开关，或填写新密钥。")
            return
        }
        let wantsReuseOtherRoleKey = trimmedKey.isEmpty && reuseChatKey
        let canKeepSavedKey = trimmedKey.isEmpty && hasSavedOwnKey && (matchesSavedSummaryTarget || preserveKeyAcrossOriginChange)
        let keepExisting = !wantsReuseOtherRoleKey && canKeepSavedKey
        do {
            let runtime = draft.runtime
            let saved = try StoryModelVault.saveSummaryConfiguration(
                endpoint: target,
                model: trimmedModel,
                apiKey: trimmedKey,
                keepExistingKey: keepExisting,
                reuseChatKey: trimmedKey.isEmpty && !keepExisting && reuseChatKey,
                approvedLANEndpoint: currentApprovedHTTP,
                runtime: runtime,
                directStorySend: draft.directStorySend
            )
            hasSavedOwnKey = StoryModelVault.hasSavedSummaryKey()
            existingConfig = saved
            setEndpointProgrammatically(saved.endpoint.absoluteString)
            setModelProgrammatically(saved.model)
            apiKeyText = ""
            preserveKeyAcrossOriginChange = false
            reuseChatKey = false
            reuseSummaryKey = false
            feedbackMessage = (false, "已保存\(role.title)：\(saved.model)")
            onChanged()
        } catch {
            feedbackMessage = (true, "保存失败：\(error.localizedDescription)")
        }
    }

    private func clearConfiguration() {
        do {
            try StoryModelVault.clearSummaryConfiguration()
            draft.runtime = .default
            existingConfig = nil
            setEndpointProgrammatically("")
            setModelProgrammatically("")
            apiKeyText = ""
            approvedHTTPEndpoint = nil
            hasSavedOwnKey = false
            preserveKeyAcrossOriginChange = false
            reuseSummaryKey = false
            reuseChatKey = false
            draftBinding(\.directStorySend).wrappedValue = false
            fetchedModels = []
            healthReport = nil
            feedbackMessage = (false, "已\(role.resetButtonTitle)。")
            onChanged()
        } catch {
            feedbackMessage = (true, "清除失败：\(error.localizedDescription)")
        }
    }
}

/// Extensible fallback route card shared across Chat, Summary/Director/Cast, and Image tabs.
/// Shows a single clean backup slot by default; once configured, reveals "+ 添加下一级备用"
/// so users can add Backup 2 / Backup 3 on demand while reusing saved profile credentials.
@MainActor
private struct StoryModelFallbackRoutingCard: View {
    let role: StoryModelProfileRole
    let appearance: LibraryAppearance

    @State private var profiles: [StoryModelProfile] = []
    @State private var selectedIDs: [UUID] = []
    @State private var extraSlotVisible = false
    @State private var imageFallbackOn400 = StoryModelFallbackRouting.imageFallbackOn400()
    @State private var imageArtisticRetryOn400 = StoryModelFallbackRouting.imageArtisticRetryOn400()

    private var roleTitle: String {
        switch role {
        case .chat: return "主对话"
        case .summary: return "摘要 / 导演 / 人物场记"
        case .image: return "生图模型"
        }
    }

    private var availableProfiles: [StoryModelProfile] {
        profiles.filter { $0.role == role }
    }

    private var slotCount: Int {
        max(1, selectedIDs.count + (extraSlotVisible ? 1 : 0))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.branch")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                Text("备用路由（自动故障切换）")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                Spacer(minLength: 4)
                if !selectedIDs.isEmpty {
                    Text("已配 \(selectedIDs.count) 级")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(appearance.accent)
                }
            }

            if availableProfiles.isEmpty {
                Text("保存至少 2 套「\(roleTitle)」方案后，可在此指定备用路由；主路由遇 429 限流、5xx 异常或超时时自动切换。")
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
            } else {
                ForEach(0..<slotCount, id: \.self) { index in
                    let currentID: UUID? = index < selectedIDs.count ? selectedIDs[index] : nil
                    let usedElsewhere = Set(selectedIDs.enumerated().compactMap { $0.offset == index ? nil : $0.element })
                    let options = availableProfiles.filter { !usedElsewhere.contains($0.id) }
                    HStack(spacing: 8) {
                        Text(slotCount == 1 ? "备用路由" : "备用 \(index + 1)")
                            .font(.subheadline)
                            .foregroundStyle(appearance.foreground)
                        Spacer(minLength: 8)
                        Picker(slotCount == 1 ? "备用路由" : "备用 \(index + 1)", selection: Binding<UUID?>(
                            get: { currentID },
                            set: { picked in
                                updateSlot(at: index, to: picked)
                            }
                        )) {
                            Text("不启用").tag(UUID?.none)
                            ForEach(options) { profile in
                                Text("\(profile.name) · \(profile.model)").tag(Optional(profile.id))
                            }
                        }
                        .pickerStyle(.menu)
                        .tint(appearance.accent)
                        .accessibilityIdentifier("story.model.fallback.\(role.rawValue).slot\(index)")

                        if index > 0 {
                            Button {
                                removeSlot(at: index)
                            } label: {
                                Image(systemName: "minus.circle")
                                    .font(.subheadline)
                                    .foregroundStyle(appearance.secondary)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("移除备用 \(index + 1)")
                        }
                    }
                    .padding(.vertical, 2)
                }

                if !selectedIDs.isEmpty && !extraSlotVisible && selectedIDs.count < availableProfiles.count {
                    Button {
                        extraSlotVisible = true
                    } label: {
                        Label("添加下一级备用", systemImage: "plus.circle")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.accent)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("story.model.fallback.\(role.rawValue).addSlot")
                }
            }

            if role == .image {
                Divider().overlay(appearance.edge.opacity(0.6))
                Toggle("主生图 400 误拦时自动切换备用生图", isOn: $imageFallbackOn400)
                    .font(.subheadline)
                    .onChange(of: imageFallbackOn400) { value in
                        StoryModelFallbackRouting.setImageFallbackOn400(value)
                    }
                    .accessibilityIdentifier("story.model.fallback.image.on400")
                Toggle("400 误拦时自动艺术化换机位重绘", isOn: $imageArtisticRetryOn400)
                    .font(.subheadline)
                    .onChange(of: imageArtisticRetryOn400) { value in
                        StoryModelFallbackRouting.setImageArtisticRetryOn400(value)
                    }
                    .accessibilityIdentifier("story.model.fallback.image.artisticRetry")
            }

            Text(role == .image
                 ? "自动复用已保存方案密钥；遇 429/5xx/超时故障的线路会自动冷却 3 分钟以跳过反复等待；艺术化换机位重绘仅调整景别与光影语境，绝不改动角色原定外貌与穿搭。"
                 : "涵盖主对话及人物建档、阶段总结等后台任务：主路由遇 429、5xx、断连或超时自动切换（主对话仅在吐字前切换，手动取消不触发），故障线路自动冷却 3 分钟以减少重复等待。")
                .font(.caption)
                .foregroundStyle(appearance.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .onAppear { reload() }
        .onReceive(NotificationCenter.default.publisher(for: .storyModelConfigurationDidChange)
            .receive(on: DispatchQueue.main)) { _ in
            reload()
        }
        .accessibilityIdentifier("story.model.fallback.\(role.rawValue)")
    }

    private func reload() {
        profiles = (try? StoryModelVault.listProfiles()) ?? []
        let validIDs = Set(availableProfiles.map(\.id))
        let stored = StoryModelFallbackRouting.profileIDs(for: role).filter { validIDs.contains($0) }
        selectedIDs = stored
        if stored.isEmpty { extraSlotVisible = false }
        imageFallbackOn400 = StoryModelFallbackRouting.imageFallbackOn400()
        imageArtisticRetryOn400 = StoryModelFallbackRouting.imageArtisticRetryOn400()
    }

    private func updateSlot(at index: Int, to picked: UUID?) {
        var next = selectedIDs
        if let picked {
            if index < next.count {
                next[index] = picked
            } else {
                next.append(picked)
            }
            extraSlotVisible = false
        } else if index < next.count {
            next.remove(at: index)
            if next.isEmpty { extraSlotVisible = false }
        } else {
            extraSlotVisible = false
        }
        selectedIDs = next
        StoryModelFallbackRouting.setProfileIDs(next, for: role)
    }

    private func removeSlot(at index: Int) {
        var next = selectedIDs
        if index < next.count {
            next.remove(at: index)
        }
        extraSlotVisible = false
        selectedIDs = next
        StoryModelFallbackRouting.setProfileIDs(next, for: role)
    }
}
