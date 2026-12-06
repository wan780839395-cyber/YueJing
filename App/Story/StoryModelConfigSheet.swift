import Foundation
import ReaderDomain
import SwiftUI

/// Native iOS 16.6 SwiftUI BYOK model configuration sheet.
/// Reads/writes only via `StoryModelVault` static synchronous APIs; normalizes HTTP/HTTPS endpoints
/// via `StoryModelVault.normalizedEndpoint(_:)` with explicit per-address HTTP confirmation.
@MainActor
struct StoryModelConfigSheet: View {
    let appearance: LibraryAppearance
    let onSaved: (StoryModelConfiguration?) -> Void

    @State private var existingConfig: StoryModelConfiguration?
    @State private var endpointText: String = ""
    @State private var programmaticEndpointSnapshot: String?
    @State private var programmaticModelSnapshot: String?
    @State private var approvedHTTPEndpoint: String?
    @State private var modelNameText: String = ""
    @State private var apiKeyText: String = ""
    @State private var directStorySendEnabled = false
    @State private var streamEnabled = StoryModelRuntimeSettings.default.streamEnabled
    @State private var firstTokenTimeoutText = StoryModelConfigSheet.formatDecimal(StoryModelRuntimeSettings.default.firstTokenTimeoutSeconds)
    @State private var totalTimeoutText = StoryModelConfigSheet.formatDecimal(StoryModelRuntimeSettings.default.totalTimeoutSeconds)
    @State private var contextTurnLimitText: String = ""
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
    @State private var isFetchingModels = false
    @State private var catalogFeedback: (isError: Bool, text: String)?
    @State private var activeFetchID: UUID?
    @State private var fetchTask: Task<Void, Never>?
    @State private var isViewActive = false

    @FocusState private var focusedField: Field?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private enum Field: Hashable {
        case endpoint
        case model
        case apiKey
        case modelFilter
        case firstTokenTimeout
        case totalTimeout
        case contextTurnLimit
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
        return StoryModelVault.normalizedEndpoint(trimmedEndpoint)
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
        return normalized == saved
    }

    private var canKeepSavedKey: Bool {
        trimmedKey.isEmpty && matchesSavedEndpointExactly
    }

    private var resolvedCatalogURL: URL? {
        guard let normalized = normalizedEndpoint else { return nil }
        if isEndpointPlaintextHTTP {
            guard let approved = currentApprovedHTTPEndpoint else { return nil }
            return try? StoryModelCatalog.url(endpoint: normalized, approvedLANEndpoint: approved)
        }
        return try? StoryModelCatalog.url(endpoint: normalized, approvedLANEndpoint: nil)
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
        let tempParsed = Self.parseOptionalNonNegativeDouble(temperatureText)
        let topPParsed = Self.parseOptionalNonNegativeDouble(topPText)
        let maxTokensParsed = Self.parseOptionalPositiveInt(maxTokensText)
        let freqParsed = Self.parseOptionalDouble(frequencyPenaltyText)
        let presParsed = Self.parseOptionalDouble(presencePenaltyText)

        let errorMessage: String?
        if firstTokenInvalid {
            errorMessage = "首字 / 请求超时需为不小于 5 的数字（秒），留空默认 60 秒。"
        } else if totalInvalid {
            errorMessage = "总响应超时需为不小于 10 的数字（秒），留空默认 180 秒。"
        } else if contextParsed.isInvalid {
            errorMessage = "上下文历史幕数留空表示全部，填写时需为正整数。"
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
                defaultTemperature: tempParsed.value,
                defaultTopP: topPParsed.value,
                defaultMaxTokens: maxTokensParsed.value,
                defaultFrequencyPenalty: freqParsed.value,
                defaultPresencePenalty: presParsed.value
            )
        } else {
            settings = nil
        }

        return ParsedRuntimeInput(
            settings: settings,
            firstTokenInvalid: firstTokenInvalid,
            totalTimeoutInvalid: totalInvalid,
            contextLimitInvalid: contextParsed.isInvalid,
            temperatureInvalid: tempParsed.isInvalid,
            topPInvalid: topPParsed.isInvalid,
            maxTokensInvalid: maxTokensParsed.isInvalid,
            frequencyPenaltyInvalid: freqParsed.isInvalid,
            presencePenaltyInvalid: presParsed.isInvalid,
            errorMessage: errorMessage
        )
    }
    private var filteredModels: [String] {
        let q = modelFilterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return fetchedModels }
        return fetchedModels.filter { $0.lowercased().contains(q) }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    StoryModelProfileSwitcherCard(
                        appearance: appearance,
                        currentEndpoint: trimmedEndpoint,
                        currentModel: trimmedModel,
                        currentAPIKey: trimmedKey,
                        approvedHTTPEndpoint: approvedHTTPEndpoint,
                        onActivated: { activatedRole in
                            if activatedRole == .chat, let reloaded = try? StoryModelVault.load() {
                                existingConfig = reloaded
                                endpointText = reloaded.endpoint.absoluteString
                                modelNameText = reloaded.model
                                onSaved(reloaded)
                            }
                            feedbackMessage = (false, "已切换\(activatedRole == .chat ? "对话主模型" : (activatedRole == .summary ? "摘要/提问模型" : "生图模型"))配置档。")
                        }
                    )
                    if let existingConfig {
                        activeConfigCard(existingConfig)
                    }
                    formCard
                    runtimeSettingsCard
                    directStorySendCard
                    StoryImageModelConfigCard(appearance: appearance)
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
                .padding(.horizontal, LibraryAppearance.horizontalInset)
                .padding(.top, 12)
                .padding(.bottom, 32)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(appearance.page.ignoresSafeArea())
            .foregroundStyle(appearance.foreground)
            .tint(appearance.accent)
            .navigationTitle("模型配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(appearance.page, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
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
        .onAppear {
            isViewActive = true
            loadCurrentConfiguration()
        }
        .onDisappear {
            isViewActive = false
            cancelModelFetch(clearResults: false)
        }
        .onChange(of: endpointText) { newValue in
            if programmaticEndpointSnapshot == newValue {
                programmaticEndpointSnapshot = nil
                return
            }
            programmaticEndpointSnapshot = nil
            approvedHTTPEndpoint = nil
            if directStorySendEnabled {
                directStorySendEnabled = false
            }
            if !apiKeyText.isEmpty {
                apiKeyText = ""
            }
            cancelModelFetch(clearResults: true)
            catalogFeedback = nil
        }
        .onChange(of: modelNameText) { newValue in
            if programmaticModelSnapshot == newValue {
                programmaticModelSnapshot = nil
                return
            }
            programmaticModelSnapshot = nil
            if directStorySendEnabled {
                directStorySendEnabled = false
            }
        }
        .onChange(of: apiKeyText) { _ in
            cancelModelFetch(clearResults: true)
            catalogFeedback = nil
        }
        .accessibilityIdentifier("story.model.sheet")
    }

    private func activeConfigCard(_ config: StoryModelConfiguration) -> some View {
        let isSavedHTTP = config.endpoint.scheme?.lowercased() == "http"
        return VStack(alignment: .leading, spacing: 4) {
            Text(isSavedHTTP ? "当前配置 · 明文 HTTP" : "当前配置")
                .font(.caption.weight(.semibold))
                .foregroundStyle(isSavedHTTP ? appearance.sealAccent : appearance.accent)
            Text(config.endpoint.absoluteString)
                .font(.caption.monospaced())
                .foregroundStyle(appearance.foreground)
                .fixedSize(horizontal: false, vertical: true)
            Text("模型 · \(config.model)")
                .font(.caption.monospaced())
                .foregroundStyle(appearance.secondary)
            Text(Self.runtimeSummaryText(config.runtime))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Image(systemName: config.directStorySend ? "bolt.fill" : "eye")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(config.directStorySend ? appearance.accent : appearance.secondary)
                    .accessibilityHidden(true)
                Text(config.directStorySend ? "普通续写：直接发送" : "普通续写：发送前确认")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(config.directStorySend ? appearance.accent : appearance.secondary)
            }
            .padding(.top, 2)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            (isSavedHTTP ? appearance.sealSoft : appearance.accentSoft).opacity(0.72),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .accessibilityIdentifier("story.model.savedSummary")
    }

    private var formCard: some View {
        VStack(alignment: .leading, spacing: 14) {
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

                if !trimmedEndpoint.isEmpty && normalizedEndpoint == nil {
                    Text(isLoopbackInput
                         ? "请填写目标服务地址，而非手机本机地址。"
                         : "地址格式无效，请输入有效域名或 IP。")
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
                            Text(normalized)
                                .font(.caption2.monospaced())
                                .foregroundStyle(appearance.foreground)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityIdentifier("story.model.normalizedURL")
                    }
                }
            }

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

            VStack(alignment: .leading, spacing: 6) {
                Text("API Key（可选）")
                    .font(.subheadline.weight(.medium))
                SecureField("", text: $apiKeyText)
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
            }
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
                    Text(normalizedURL)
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
                        catalogFeedback = nil
                        approvedHTTPEndpoint = nil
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
                    (isApproved ? appearance.accent : appearance.sealAccent).opacity(0.35),
                    lineWidth: 0.8
                )
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier("story.model.lanApprovalCard")
    }

    private func setEndpointProgrammatically(_ newValue: String) {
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

    private func loadCurrentConfiguration() {
        do {
            let loaded = try StoryModelVault.load()
            existingConfig = loaded
            if let loaded {
                let savedURL = loaded.endpoint.absoluteString
                setEndpointProgrammatically(savedURL)
                setModelProgrammatically(loaded.model)
                approvedHTTPEndpoint = Self.isPlaintextHTTPURL(savedURL) ? savedURL : nil
                directStorySendEnabled = loaded.directStorySend
                applyRuntimeSettings(loaded.runtime)
            } else {
                approvedHTTPEndpoint = nil
                directStorySendEnabled = false
                applyRuntimeSettings(.default)
            }
            apiKeyText = ""
        } catch {
            feedbackMessage = (true, "读取本地模型配置失败：\(error.localizedDescription)")
        }
    }

    private func applyRuntimeSettings(_ runtime: StoryModelRuntimeSettings) {
        streamEnabled = runtime.streamEnabled
        firstTokenTimeoutText = Self.formatDecimal(runtime.firstTokenTimeoutSeconds)
        totalTimeoutText = Self.formatDecimal(runtime.totalTimeoutSeconds)
        contextTurnLimitText = runtime.contextTurnLimit.map(String.init) ?? ""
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
        let turnLabel = runtime.contextTurnLimit.map { "上下文最近 \($0) 幕" } ?? "上下文全部"
        return "\(streamLabel) · \(timeoutLabel) · \(turnLabel)"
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
                    placeholder: "默认 60",
                    text: $firstTokenTimeoutText,
                    field: .firstTokenTimeout,
                    keyboard: .decimalPad,
                    isInvalid: parsed.firstTokenInvalid,
                    accessibilityID: "story.model.runtime.firstTokenTimeout"
                )
                runtimeNumberField(
                    title: "总响应超时（秒）",
                    placeholder: "默认 180",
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
                    placeholder: "默认 60",
                    text: $firstTokenTimeoutText,
                    field: .firstTokenTimeout,
                    keyboard: .decimalPad,
                    isInvalid: parsed.firstTokenInvalid,
                    accessibilityID: "story.model.runtime.firstTokenTimeout"
                )
                runtimeNumberField(
                    title: "总响应超时（秒）",
                    placeholder: "默认 180",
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
            Text("留空表示发送全部历史幕；填写正整数则仅携带最近 N 幕，不影响本地记录。")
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
        let targetURL = normalizedEndpoint ?? "请先填写有效接口地址"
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
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    directStorySendEnabled ? appearance.accent.opacity(0.55) : appearance.edge.opacity(0.8),
                    lineWidth: directStorySendEnabled ? 1.1 : 0.75
                )
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier("story.model.directSendCard")
    }

    private var fetchedModelsPickerBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            if fetchedModels.count > 6 {
                TextField("", text: $modelFilterText)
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
                Text("没有匹配的模型名，可清空筛选或在上方直接手动填写。")
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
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
                                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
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
                .frame(maxHeight: 196)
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
        guard let requestedEndpoint = normalizedEndpoint else {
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
        let requestID = UUID()

        activeFetchID = requestID
        isFetchingModels = true
        catalogFeedback = nil
        fetchedModels = []
        modelFilterText = ""
        fetchTask?.cancel()

        fetchTask = Task { @MainActor in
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
                    approvedLANEndpoint: requestedApprovedHTTP
                )
                guard !Task.isCancelled,
                      activeFetchID == requestID,
                      isViewActive,
                      normalizedEndpoint == requestedEndpoint,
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
                return
            } catch {
                guard !Task.isCancelled,
                      activeFetchID == requestID,
                      isViewActive,
                      normalizedEndpoint == requestedEndpoint,
                      trimmedKey == requestedKey,
                      currentApprovedHTTPEndpoint == requestedApprovedHTTP else {
                    return
                }
                catalogFeedback = (true, Self.formatCatalogFailure(error, isHTTP: isHTTP))
            }
        }
    }

    private func saveConfiguration() {
        focusedField = nil
        guard canSave,
              let targetEndpoint = normalizedEndpoint,
              let runtimeSettings = parsedRuntimeInput.settings else { return }
        let approvedHTTP = currentApprovedHTTPEndpoint
        let allowDirectSend = directStorySendEnabled
        do {
            if canKeepSavedKey {
                try StoryModelVault.saveKeepingKey(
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
                directStorySendEnabled = reloaded.directStorySend
                applyRuntimeSettings(reloaded.runtime)
            } else {
                approvedHTTPEndpoint = nil
                directStorySendEnabled = false
                applyRuntimeSettings(.default)
            }
            apiKeyText = ""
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

    @State private var expandedMessageIndices: Set<Int> = []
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
                VStack(alignment: .leading, spacing: 16) {
                    targetSummaryCard
                    if isPlaintextHTTP {
                        plaintextHTTPNoticeCard
                    }
                    billingNoticeCard
                    messagesPreviewSection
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
        VStack(alignment: .leading, spacing: 8) {
            Text(isPlaintextHTTP ? "明文 HTTP 请求确认" : "请求目标")
                .font(.subheadline.weight(.semibold))
            infoRow(label: "完整端点", value: draft.endpoint.absoluteString, monospaced: true)
            infoRow(label: "目标模型", value: draft.model, monospaced: true)
            infoRow(label: "应用预设", value: draft.presetName ?? "未使用预设", monospaced: false)
            infoRow(label: "发送消息", value: "仅本局上下文（共 \(draft.messages.count) 条）", monospaced: false)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous))
        .overlay { cardBorder(appearance.edge.opacity(0.8)) }
        .accessibilityIdentifier("story.genConfirm.summary")
    }

    private func infoRow(label: String, value: String, monospaced: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(appearance.secondary)
            Text(value)
                .font(monospaced ? .caption.monospaced() : .footnote.weight(.medium))
                .foregroundStyle(appearance.foreground)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var plaintextHTTPNoticeCard: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.shield.fill")
                .font(.subheadline)
                .foregroundStyle(appearance.sealAccent)
                .accessibilityHidden(true)
            Text("未加密 HTTP 传输：将向 \(draft.endpoint.absoluteString) 发送本局上下文，路径可能读取内容与密钥。")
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
            Text(isPlaintextHTTP
                 ? "将发起真实网络请求；中途取消不会保存半回合。"
                 : "将发起真实网络请求，可能产生服务商计费；中途取消不会保存半回合。")
                .font(.caption)
                .foregroundStyle(appearance.foreground)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.sealSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityIdentifier("story.genConfirm.billingNotice")
    }

    private var messagesPreviewSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("按序发送的消息（仅本局）")
                .font(LibraryAppearance.sectionTitleFont)
                .accessibilityAddTraits(.isHeader)

            ForEach(Array(draft.messages.enumerated()), id: \.offset) { idx, msg in
                let expanded = expandedMessageIndices.contains(idx)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text("#\(idx + 1)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(appearance.secondary)
                        Text(msg.role)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(appearance.accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(appearance.accentSoft, in: Capsule())
                        Spacer(minLength: 0)
                        Text("\(msg.content.count) 字")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(appearance.secondary)
                    }

                    Button {
                        if expanded {
                            expandedMessageIndices.remove(idx)
                        } else {
                            expandedMessageIndices.insert(idx)
                        }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(msg.content)
                                .font(.footnote)
                                .lineSpacing(4)
                                .foregroundStyle(appearance.foreground)
                                .lineLimit(expanded ? nil : 3)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                            if msg.content.count > 90 {
                                Text(expanded ? "收起" : "展开查看全文")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(appearance.accent)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                }
                .padding(12)
                .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                        .allowsHitTesting(false)
                }
                .accessibilityIdentifier("story.genConfirm.message.\(idx)")
            }
        }
    }

    private var parametersSection: some View {
        DisclosureGroup(isExpanded: $showParameters) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(draft.parameters.keys.sorted(), id: \.self) { key in
                    HStack {
                        Text(key).font(.caption.monospaced()).foregroundStyle(appearance.secondary)
                        Spacer(minLength: 8)
                        Text(draft.parameters[key] ?? "").font(.caption.monospaced()).foregroundStyle(appearance.foreground)
                    }
                }
            }
            .padding(.top, 8)
        } label: {
            Text("请求参数（\(draft.parameters.count)）")
                .font(.subheadline.weight(.semibold))
        }
        .padding(14)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay { cardBorder(appearance.edge.opacity(0.75)) }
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

    private func cardBorder(_ color: Color) -> some View {
        RoundedRectangle(cornerRadius: LibraryAppearance.cardCornerRadius, style: .continuous)
            .strokeBorder(color, lineWidth: 0.75)
            .allowsHitTesting(false)
    }
}

// MARK: - 生图模型独立配置卡（可选）

@MainActor
struct StoryImageModelConfigCard: View {
    let appearance: LibraryAppearance

    @State private var existingConfig: StoryImageModelConfiguration?
    @State private var endpointText: String = ""
    @State private var modelText: String = ""
    @State private var apiKeyText: String = ""
    @State private var approvedHTTPEndpoint: String?
    @State private var feedback: (isError: Bool, text: String)?
    @State private var fetchedModels: [String] = []
    @State private var modelFilterText: String = ""
    @State private var isFetchingModels = false
    @State private var catalogFeedback: (isError: Bool, text: String)?
    @State private var activeFetchID: UUID?
    @State private var fetchTask: Task<Void, Never>?
    @State private var isViewActive = false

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

    private var filteredModels: [String] {
        let query = modelFilterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return fetchedModels }
        return fetchedModels.filter { $0.localizedCaseInsensitiveContains(query) }
    }

    private var isPlaintextHTTP: Bool {
        guard let normalized = normalizedEndpoint else { return false }
        return URL(string: normalized)?.scheme?.lowercased() == "http"
    }

    private var matchesSavedEndpoint: Bool {
        guard let saved = existingConfig?.endpoint.absoluteString,
              let normalized = normalizedEndpoint else { return false }
        return saved == normalized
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
        VStack(alignment: .leading, spacing: 12) {
            headerRow
            endpointField
            modelField
            apiKeyField
            if let feedback {
                Text(feedback.text)
                    .font(.caption)
                    .foregroundStyle(feedback.isError ? appearance.sealAccent : appearance.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }
            actionButtonsRow
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.8), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .onAppear {
            isViewActive = true
            loadConfig()
        }
        .onDisappear {
            isViewActive = false
            cancelModelFetch(clearResults: false)
        }
        .onChange(of: endpointText) { _ in
            cancelModelFetch(clearResults: true)
            catalogFeedback = nil
        }
        .accessibilityIdentifier("story.imageModel.card")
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
            Text("接口地址")
                .font(.caption.weight(.medium))
                .foregroundStyle(appearance.secondary)
            TextField("", text: $endpointText)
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
                Text("请输入有效的接口地址，支持 /v1/chat/completions（对话出图）或 /v1/images/generations（标准生图）。")
                    .font(.caption2)
                    .foregroundStyle(appearance.sealAccent)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("支持 /v1/chat/completions（对话出图）与 /v1/images/generations（标准生图）两种端点。")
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

            TextField("", text: $modelText)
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
        VStack(alignment: .leading, spacing: 8) {
            if fetchedModels.count > 6 {
                TextField("筛选模型名", text: $modelFilterText)
                    .font(.caption)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(appearance.subtleSurface.opacity(0.8), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityIdentifier("story.imageModel.filter")
            }

            if filteredModels.isEmpty {
                Text("没有匹配的模型名，可清空筛选或在上方直接手动填写。")
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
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
                                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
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
                .frame(maxHeight: 180)
                .accessibilityIdentifier("story.imageModel.catalogList")
            }
        }
        .padding(10)
        .background(appearance.subtleSurface.opacity(0.35), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var apiKeyField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("API Key（可选）")
                .font(.caption.weight(.medium))
                .foregroundStyle(appearance.secondary)
            SecureField("", text: $apiKeyText)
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
        }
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
        guard let saved = try? StoryImageModelVault.load() else { return }
        existingConfig = saved
        endpointText = saved.endpoint.absoluteString
        modelText = saved.model
        if saved.endpoint.scheme?.lowercased() == "http" {
            approvedHTTPEndpoint = saved.endpoint.absoluteString
        }
    }

    private func saveConfig() {
        feedback = nil
        guard let normalized = normalizedEndpoint else {
            feedback = (true, "请输入有效的接口地址。")
            return
        }
        let approved = isPlaintextHTTP ? approvedHTTPEndpoint : nil
        do {
            if trimmedKey.isEmpty && matchesSavedEndpoint {
                try StoryImageModelVault.saveKeepingKey(
                    endpoint: normalized,
                    model: trimmedModel,
                    approvedLANEndpoint: approved
                )
            } else {
                try StoryImageModelVault.save(
                    endpoint: normalized,
                    model: trimmedModel,
                    apiKey: trimmedKey,
                    approvedLANEndpoint: approved
                )
            }
            existingConfig = try? StoryImageModelVault.load()
            apiKeyText = ""
            feedback = (false, "已保存生图模型配置。")
        } catch {
            feedback = (true, "保存生图配置失败，请检查地址与参数。")
        }
    }

    private func clearConfig() {
        feedback = nil
        do {
            try StoryImageModelVault.clear()
            existingConfig = nil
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
                    approvedLANEndpoint: approved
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
private struct StoryModelProfileSwitcherCard: View {
    let appearance: LibraryAppearance
    let currentEndpoint: String
    let currentModel: String
    let currentAPIKey: String
    let approvedHTTPEndpoint: String?
    let onActivated: (StoryModelProfileRole) -> Void

    @State private var profiles: [StoryModelProfile] = []
    @State private var activeSummaryModel: String?
    @State private var newProfileName: String = ""
    @State private var selectedSaveRole: StoryModelProfileRole = .chat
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
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                Spacer(minLength: 4)
                Button(isShowingSaveRow ? "收起" : "存为新档") {
                    isShowingSaveRow.toggle()
                    if isShowingSaveRow && newProfileName.isEmpty && !currentModel.isEmpty {
                        newProfileName = currentModel
                    }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(appearance.accent)
                .buttonStyle(.plain)
                .accessibilityIdentifier("story.model.profiles.toggleSave")
            }

            if let activeSummaryModel, !activeSummaryModel.isEmpty {
                Text("当前摘要/提问模型：\(activeSummaryModel)")
                    .font(.caption2)
                    .foregroundStyle(appearance.secondary)
            }

            if isShowingSaveRow {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("配置档名称（例如：主力对话 / 轻量摘要）", text: $newProfileName)
                        .font(.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    HStack(spacing: 8) {
                        Picker("用途", selection: $selectedSaveRole) {
                            Text("对话主模型").tag(StoryModelProfileRole.chat)
                            Text("摘要/提问模型").tag(StoryModelProfileRole.summary)
                        }
                        .pickerStyle(.segmented)

                        Button("保存") {
                            saveCurrentAsProfile()
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(appearance.accentSoft, in: Capsule())
                        .buttonStyle(.plain)
                        .disabled(currentEndpoint.isEmpty || currentModel.isEmpty)
                    }
                }
                .padding(10)
                .background(appearance.page.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if profiles.isEmpty {
                Text("尚未保存多模型预设档。填写下方接口后可点击「存为新档」，快速切换对话主模型与摘要/提问模型。")
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(profiles) { profile in
                            profileChip(profile)
                        }
                    }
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
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.65), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .onAppear {
            reloadProfiles()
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
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(appearance.accent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(appearance.accentSoft, in: Capsule())
                    }
                    Text(profile.model)
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                        .lineLimit(1)
                }
            }
            .buttonStyle(.plain)

            Button {
                delete(profile)
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(appearance.secondary.opacity(0.7))
            }
            .buttonStyle(.plain)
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

    private func saveCurrentAsProfile() {
        let trimmedName = newProfileName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmedName.isEmpty ? currentModel : trimmedName
        do {
            _ = try StoryModelVault.saveProfile(
                name: finalName,
                role: selectedSaveRole,
                endpoint: currentEndpoint,
                model: currentModel,
                apiKey: currentAPIKey,
                approvedLANEndpoint: approvedHTTPEndpoint
            )
            newProfileName = ""
            isShowingSaveRow = false
            statusMessage = nil
            reloadProfiles()
        } catch {
            statusMessage = "保存配置档失败：\(error.localizedDescription)"
        }
    }

    private func activate(_ profile: StoryModelProfile) {
        do {
            try StoryModelVault.activateProfile(id: profile.id)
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
