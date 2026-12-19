import Darwin
import Foundation
import Security

public struct StoryModelRuntimeSettings: Codable, Equatable, Sendable {
    public var protocolSettings = StoryModelProtocolSettings()
    public var streamEnabled = true
    public var firstTokenTimeoutSeconds: Double = 120 {
        didSet { firstTokenTimeoutSeconds = max(5, firstTokenTimeoutSeconds) }
    }
    public var totalTimeoutSeconds: Double = 300 {
        didSet { totalTimeoutSeconds = max(10, totalTimeoutSeconds) }
    }
    public var contextTurnLimit: Int?
    /// Model-specific context budget in tokens. Nil inherits the preset if supplied.
    public var contextWindow: Int?
    public var defaultTemperature: Double?
    public var defaultTopP: Double?
    public var defaultMaxTokens: Int?
    public var defaultFrequencyPenalty: Double?
    public var defaultPresencePenalty: Double?
    public var mergeAdjacentSystemMessages = false
    public var promptPostProcessing: StoryPromptPostProcessing = .none

    public init(streamEnabled: Bool = true, firstTokenTimeoutSeconds: Double = 120, totalTimeoutSeconds: Double = 300,
                contextTurnLimit: Int? = nil, contextWindow: Int? = nil,
                defaultTemperature: Double? = nil, defaultTopP: Double? = nil,
                defaultMaxTokens: Int? = nil, defaultFrequencyPenalty: Double? = nil, defaultPresencePenalty: Double? = nil,
                mergeAdjacentSystemMessages: Bool = false,
                promptPostProcessing: StoryPromptPostProcessing = .none,
                protocolSettings: StoryModelProtocolSettings = .init()) {
        self.protocolSettings = protocolSettings
        self.streamEnabled = streamEnabled
        self.firstTokenTimeoutSeconds = max(5, firstTokenTimeoutSeconds)
        self.totalTimeoutSeconds = max(10, totalTimeoutSeconds)
        self.contextTurnLimit = contextTurnLimit
        self.contextWindow = contextWindow
        self.defaultTemperature = defaultTemperature; self.defaultTopP = defaultTopP
        self.defaultMaxTokens = defaultMaxTokens; self.defaultFrequencyPenalty = defaultFrequencyPenalty
        self.defaultPresencePenalty = defaultPresencePenalty
        self.mergeAdjacentSystemMessages = mergeAdjacentSystemMessages
        self.promptPostProcessing = promptPostProcessing
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let window = try c.decodeIfPresent(Int.self, forKey: .contextWindow)
        if let window, window <= 0 {
            throw DecodingError.dataCorruptedError(forKey: .contextWindow, in: c,
                                                    debugDescription: "Context window must be positive.")
        }
        self.init(
            streamEnabled: try c.decodeIfPresent(Bool.self, forKey: .streamEnabled) ?? true,
            firstTokenTimeoutSeconds: try c.decodeIfPresent(Double.self, forKey: .firstTokenTimeoutSeconds) ?? 120,
            totalTimeoutSeconds: try c.decodeIfPresent(Double.self, forKey: .totalTimeoutSeconds) ?? 300,
            contextTurnLimit: try c.decodeIfPresent(Int.self, forKey: .contextTurnLimit),
            contextWindow: window,
            defaultTemperature: try c.decodeIfPresent(Double.self, forKey: .defaultTemperature),
            defaultTopP: try c.decodeIfPresent(Double.self, forKey: .defaultTopP),
            defaultMaxTokens: try c.decodeIfPresent(Int.self, forKey: .defaultMaxTokens),
            defaultFrequencyPenalty: try c.decodeIfPresent(Double.self, forKey: .defaultFrequencyPenalty),
            defaultPresencePenalty: try c.decodeIfPresent(Double.self, forKey: .defaultPresencePenalty),
            mergeAdjacentSystemMessages: try c.decodeIfPresent(Bool.self, forKey: .mergeAdjacentSystemMessages) ?? false,
            promptPostProcessing: try c.decodeIfPresent(StoryPromptPostProcessing.self, forKey: .promptPostProcessing) ?? .none,
            protocolSettings: try c.decodeIfPresent(StoryModelProtocolSettings.self, forKey: .protocolSettings) ?? .init()
        )
    }

    public static let `default` = Self()

    func recentCount(_ count: Int) -> Int {
        guard let contextTurnLimit, contextTurnLimit > 0 else { return count }
        return min(contextTurnLimit, count)
    }

    /// The SQL memory boundary uses stored sequence numbers. Invisible lines
    /// have real sequence numbers but never consume a seat in the prompt.
    func recentStart(in turns: [StoryTurn]) -> Int {
        guard let limit = contextTurnLimit, limit > 0 else { return 1 }
        var remaining = limit
        for turn in turns.reversed() where !turn.isSystem {
            remaining -= 1
            if remaining == 0 { return turn.sequence }
        }
        return 1
    }
}

public enum StoryModelProfileRole: String, Codable, CaseIterable, Sendable {
    case chat, summary, image
}

/// Displayable metadata; credentials and HTTP consent never leave the vault through this type.
public struct StoryModelProfile: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public let name: String
    public let role: StoryModelProfileRole
    public let endpoint: String
    public let model: String
    public let size: String?
    public internal(set) var protocolKind: StoryModelProtocol? = nil
}

public struct StoryModelConfiguration: Equatable, Sendable {
    public let endpoint: URL
    public let model: String
    public internal(set) var directStorySend: Bool = false
    public var runtime: StoryModelRuntimeSettings = .default
    // Disambiguates credentials when another role uses the same endpoint and model.
    internal enum CredentialScope: Sendable { case chat, summary, onboarding, directorSummary, directorChat }
    internal var credentialScope: CredentialScope = .chat
    internal var assignedProfileID: UUID?
    internal var assignedProfileRevision: UUID?
    // Active summary and chat credentials can share a URL and model. A queued
    // automatic request must still belong to the same saved selection.
    internal var activeSummaryRevision: UUID?
    // Separate consent for sending historical snippets never follows a replaced chat credential.
    internal var embeddingBindingID: UUID?
    // Legacy saved chat records have no binding ID. Distinguish a snapshot of
    // such a record from an externally supplied, unbound model configuration.
    internal var tracksChatRecord = false
    internal var featureBinding: (slot: StoryFeatureModelSlot, id: UUID)?

    public init(
        endpoint: URL,
        model: String,
        directStorySend: Bool = false,
        runtime: StoryModelRuntimeSettings = .default
    ) {
        self.endpoint = endpoint
        self.model = model
        self.directStorySend = directStorySend
        self.runtime = runtime
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.endpoint.absoluteString.utf8.elementsEqual(rhs.endpoint.absoluteString.utf8)
            && lhs.model.utf8.elementsEqual(rhs.model.utf8)
            && lhs.directStorySend == rhs.directStorySend
            && lhs.runtime == rhs.runtime
            && lhs.assignedProfileID == rhs.assignedProfileID
            && lhs.assignedProfileRevision == rhs.assignedProfileRevision
            && lhs.featureBinding?.id == rhs.featureBinding?.id && lhs.featureBinding?.slot == rhs.featureBinding?.slot
    }

    /// A shared packet can use one saved record through two approved roles.
    func matchesRecord(_ other: Self) -> Bool {
        self == other && activeSummaryRevision == other.activeSummaryRevision
            && embeddingBindingID == other.embeddingBindingID
    }

    /// Rechecking a prior selection also requires the original role.
    func matchesSelection(_ other: Self) -> Bool {
        credentialScope == other.credentialScope && matchesRecord(other)
    }
}

enum StoryModelVaultError: LocalizedError {
    case invalidEndpoint, invalidModel, invalidKey, invalidContextWindow, unavailable, configurationChanged
    case directSendNotApproved
    var errorDescription: String? {
        switch self {
        case .invalidEndpoint: return "地址与所选协议不匹配，或尚未批准完整的 HTTP 地址。Gemini 原生需使用 HTTPS。"
        case .invalidModel: return "请输入服务商提供的有效模型标识。"
        case .invalidContextWindow: return "上下文窗口需填正整数，或留空沿用预设。"
        case .invalidKey: return "密钥格式无效，请重新输入。"
        case .unavailable: return "设备钥匙串不可用，请解锁设备后再试。"
        case .directSendNotApproved: return "直接发送已关闭。请预览本幕，或在模型设置中重新开启。"
        case .configurationChanged: return "模型配置已删除或发生变化，请重新预览后发送。"
        }
    }
}

public extension Notification.Name {
    static let storyModelConfigurationDidChange = Notification.Name("YueJing.StoryModelConfigurationDidChange")
    static let storyTavernSettingsDidChange = Notification.Name("YueJing.StoryTavernSettingsDidChange")
}

public enum StoryModelVault {
    // Identity is constant: neither secrets nor endpoint/model go in searchable attributes.
    private static var identity: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "YueJing.ReaderDomain.StoryModel.v1",
         kSecAttrAccount as String: "configuration",
         kSecAttrSynchronizable as String: false]
    }

    struct Record: Codable, Sendable {
        let endpoint: String
        let model: String
        let apiKey: String
        let approvedLANEndpoint: String?
        // Optional for backwards decoding: absence of consent is never consent.
        var directStorySend: Bool? = nil
        var runtime: StoryModelRuntimeSettings? = nil
        var embeddingBindingID: UUID? = nil

        func validated(scope: StoryModelConfiguration.CredentialScope = .chat) throws -> StoryModelConfiguration {
            // Older HTTPS records bound the key to a literal POST path, even /v1.
            // Validate it, but never reinterpret a saved destination as shorthand.
            let url = try StoryModelVault.checkedURL(endpoint, approval: approvedLANEndpoint, stored: true,
                                                      model: model, runtime: runtime ?? .default)
            if !apiKey.isEmpty { try StoryModelVault.validateKey(apiKey) }
            var config = try StoryModelVault.configuration(url: url, model: model)
            config.directStorySend = directStorySend == true
            config.runtime = runtime ?? .default
            config.credentialScope = scope
            config.embeddingBindingID = embeddingBindingID
            config.tracksChatRecord = scope == .chat
            return config
        }
    }

    /// Pure preview for the UI: this does not approve HTTP, read a credential or send a request.
    public static func normalizedEndpoint(_ input: String) -> String? {
        parsedEndpoint(input, stored: false)
    }

    public static func usesLegacyLiteralEndpoint(_ saved: StoryModelConfiguration) -> Bool {
        guard saved.runtime.protocolSettings.kind == .chat, saved.endpoint.scheme?.lowercased() == "https",
              let expanded = normalizedEndpoint(saved.endpoint.absoluteString) else { return false }
        return expanded != saved.endpoint.absoluteString
    }

    public static func normalizedEndpoint(_ input: String, kind: StoryModelProtocol, model: String,
                                          streamEnabled: Bool) -> String? {
        parsedEndpoint(input, stored: false, kind: kind, model: model, streamEnabled: streamEnabled)
    }

    /// For an explicit protocol change in an unsaved form only. Do not reinterpret stored addresses.
    public static func baseForSwitch(_ input: String, from kind: StoryModelProtocol) -> String {
        let value = input.hasSuffix("/") ? String(input.dropLast()) : input
        switch kind {
        case .chat:
            if value.hasSuffix("/v1/chat/completions") { return String(value.dropLast("/chat/completions".count)) }
        case .text:
            if value.hasSuffix("/v1/completions") { return String(value.dropLast("/completions".count)) }
            if value.hasSuffix("/completions"), !value.hasSuffix("/chat/completions") {
                return String(value.dropLast("/completions".count)) + "/chat/completions"
            }
        case .gemini:
            if let range = value.range(of: "/models/", options: .backwards) {
                let base = String(value[..<range.lowerBound])
                if base.hasSuffix("/v1beta") { return String(base.dropLast("/v1beta".count)) + "/v1" }
                return base
            }
        }
        return input
    }

    /// Compatibility name for the existing per-URL HTTP confirmation sheet (not a subnet test).
    public static func lanEndpointCandidate(_ input: String) -> String? {
        guard let value = normalizedEndpoint(input), value.hasPrefix("http://") else { return nil }
        return value
    }

    static func validGeminiModel(_ model: String) -> Bool {
        (1...256).contains(model.utf8.count) && model != "." && model != ".."
            && model.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0)
                || (97...122).contains($0) || [45, 46, 95].contains($0) }
    }

    private static func parsedEndpoint(_ rawInput: String, stored: Bool, kind: StoryModelProtocol = .chat,
                                       model: String = "", streamEnabled: Bool = true) -> String? {
        // Gemini's SSE selector is the only permitted query. Never accept a caller-supplied key.
        let input = kind == .gemini && rawInput.hasSuffix(":streamGenerateContent?alt=sse")
            ? String(rawInput.dropLast("?alt=sse".count)) : rawInput
        guard (1...4096).contains(input.utf8.count), input.utf8.allSatisfy({ (33...126).contains($0) }),
              !input.contains("\\"), !input.contains("?"), !input.contains("#") else { return nil }
        var rest = input[...]
        var explicit: String?
        if let delimiter = rest.range(of: "://") {
            explicit = String(rest[..<delimiter.lowerBound]).lowercased()
            guard explicit == "http" || explicit == "https" else { return nil }
            rest = rest[delimiter.upperBound...]
        }
        let authority = rest.prefix { $0 != "/" }
        guard let localDefault = defaultHTTP(authority) else { return nil }
        let scheme = explicit ?? (localDefault ? "http" : "https")
        let path = String(rest.dropFirst(authority.count))
        guard validPath(path, https: scheme == "https") else { return nil }
        let candidate: String
        if kind == .gemini {
            guard scheme == "https", validGeminiModel(model) else { return nil }
            var base = path.hasSuffix("/") ? String(path.dropLast()) : path
            if base.hasSuffix(":generateContent") || base.hasSuffix(":streamGenerateContent") {
                guard let range = base.range(of: "/models/", options: .backwards),
                      !base[range.upperBound...].contains("/") else { return nil }
                base = String(base[..<range.lowerBound])
            } else if base.hasSuffix("/models") { base.removeLast("/models".count) }
            if base.isEmpty { base = "/v1beta" }
            guard ["/v1beta", "/v1", "/v1alpha"].contains(where: { base.hasSuffix($0) }) else { return nil }
            let method = streamEnabled ? ":streamGenerateContent?alt=sse" : ":generateContent"
            candidate = "https://" + String(authority) + base + "/models/" + model + method
        } else if stored && explicit == "https" && kind == .chat {
            guard path.count > 1 else { return nil }
            candidate = input
        } else {
            // Keep literal HTTPS spelling for existing key bindings. HTTP approvals
            // have always used a lowercase scheme, including for an uppercase input.
            let schemeText = explicit == "https" ? String(input.prefix(5)) : scheme
            let prefix = schemeText + "://" + String(authority)
            let bare = path.hasSuffix("/") ? String(path.dropLast()) : path
            let method = kind == .text ? "/completions" : "/chat/completions"
            if bare.isEmpty { candidate = prefix + "/v1" + method }
            else if bare.hasSuffix("/v1") { candidate = prefix + bare + method }
            else if bare.hasSuffix("/models") { candidate = prefix + String(bare.dropLast("/models".count)) + method }
            else if kind == .text && bare.hasSuffix("/chat/completions") {
                candidate = prefix + String(bare.dropLast("/chat/completions".count)) + method
            }
            else if scheme == "http" && bare.hasSuffix(method) { candidate = prefix + bare }
            else { candidate = prefix + path }
        }
        guard candidate.utf8.count <= 4096, !stored || candidate == rawInput,
              let url = URL(string: candidate), url.absoluteString == candidate else { return nil }
        return candidate
    }

    // nil = invalid authority. Validate the literal bytes before Foundation can repair them.
    private static func defaultHTTP(_ authority: Substring) -> Bool? {
        let host: Substring
        let tail: Substring
        if authority.first == "[" {
            guard let close = authority.firstIndex(of: "]") else { return nil }
            host = authority[authority.index(after: authority.startIndex)..<close]
            var address = in6_addr()
            guard inet_pton(AF_INET6, String(host), &address) == 1 else { return nil }
            tail = authority[authority.index(after: close)...]
        } else {
            host = authority.prefix { $0 != ":" }
            tail = authority.dropFirst(host.count)
        }
        if !tail.isEmpty {
            let digits = tail.dropFirst()
            guard tail.first == ":", (1...5).contains(digits.count), digits.first != "0",
                  digits.allSatisfy(\.isNumber), let port = Int(digits), port <= 65535 else { return nil }
        }
        if authority.first == "[" { return true }
        let name = host.hasSuffix(".") ? host.dropLast() : host
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...253).contains(name.count), labels.allSatisfy({ label in
            (1...63).contains(label.count) && label.first != "-" && label.last != "-" &&
                label.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" }
        }), let last = labels.last else { return nil }
        // Numeric final labels can be interpreted as legacy octal, hex or short IPv4.
        if last.allSatisfy(\.isNumber) || (last.lowercased().hasPrefix("0x") && last.dropFirst(2).allSatisfy(\.isHexDigit)) {
            guard name == host, labels.count == 4, labels.allSatisfy({
                $0.allSatisfy(\.isNumber) && ($0 == "0" || $0.first != "0") && UInt8($0) != nil
            }) else { return nil }
            return true
        }
        return labels.count == 1 || name.lowercased().hasSuffix(".local") || name.lowercased().hasSuffix(".ts.net")
    }

    private static func validPath(_ path: String, https: Bool) -> Bool {
        guard !path.contains("//") else { return false }
        return path.split(separator: "/").allSatisfy { segment in
            // Permit provider-specific HTTPS path syntax and benign percent escapes. Reject
            // escaped separators, double encoding and dot segments before URL resolution.
            let pattern = https ? #"^(?:[A-Za-z0-9._~!$&'()*+,;=:@-]|%[0-9A-Fa-f]{2})+$"# : #"^[A-Za-z0-9._~-]+$"#
            guard segment.range(of: pattern, options: .regularExpression) != nil,
                  let decoded = String(segment).removingPercentEncoding,
                  decoded != ".", decoded != "..", decoded.rangeOfCharacter(from: .controlCharacters) == nil,
                  !decoded.contains(where: { "/\\?#%".contains($0) }) else { return false }
            return true
        }
    }

    private static func checkedURL(_ endpoint: String, approval: String?, stored: Bool = false,
                                   model: String = "", runtime: StoryModelRuntimeSettings = .default) throws -> URL {
        if let window = runtime.contextWindow, window <= 0 { throw StoryModelVaultError.invalidContextWindow }
        guard runtime.protocolSettings.issue == nil else { throw StoryModelWireError.format }
        guard let value = parsedEndpoint(endpoint, stored: stored, kind: runtime.protocolSettings.kind,
                                         model: model, streamEnabled: runtime.streamEnabled), let url = URL(string: value),
              url.scheme?.lowercased() == "https" || approval?.utf8.elementsEqual(value.utf8) == true
        else { throw StoryModelVaultError.invalidEndpoint }
        return url
    }

    static func configuration(endpoint: String, model: String, approvedLANEndpoint: String? = nil,
                              runtime: StoryModelRuntimeSettings = .default) throws -> StoryModelConfiguration {
        let target = try checkedURL(endpoint, approval: approvedLANEndpoint, model: model, runtime: runtime)
        var result = try configuration(url: target, model: model)
        result.runtime = runtime
        return result
    }

    private static func configuration(url: URL, model: String) throws -> StoryModelConfiguration {
        guard (1...256).contains(model.utf8.count),
              model.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.union(.controlCharacters)) == nil
        else { throw StoryModelVaultError.invalidModel }
        return StoryModelConfiguration(endpoint: url, model: model)
    }

    static func validateKey(_ key: String) throws {
        guard (1...4096).contains(key.utf8.count), key.utf8.allSatisfy({ (33...126).contains($0) })
        else { throw StoryModelVaultError.invalidKey }
    }

    static func read() throws -> Record? {
        guard let data = try readData(identity) else { return nil }
        guard let record = try? JSONDecoder().decode(Record.self, from: data)
        else { throw StoryModelVaultError.unavailable }
        return record
    }

    private static func readData(_ identity: [String: Any]) throws -> Data? {
        var query = identity
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw StoryModelVaultError.unavailable }
        return data
    }

    // A nil slot is a cache miss; an empty snapshot is a confirmed missing record.
    struct Metadata: Sendable {
        let configuration: StoryModelConfiguration?
        let hasKey: Bool
        init(_ record: Record?, scope: StoryModelConfiguration.CredentialScope, summaryRevision: UUID? = nil) throws {
            var selected = try record?.validated(scope: scope)
            selected?.activeSummaryRevision = summaryRevision
            configuration = selected
            hasKey = record?.apiKey.isEmpty == false
        }
        func hasKey(for endpoint: String) -> Bool {
            hasKey && configuration.map { StoryImageModelVault.sameOrigin($0.endpoint.absoluteString, endpoint) } == true
        }
    }
    // Each instance belongs to one vault and is always accessed inside that vault's cacheLock.
    final class ConfigCache: @unchecked Sendable {
        var chat: Metadata?, summary: Metadata?, onboarding: Metadata?
        func value(_ slot: ReferenceWritableKeyPath<ConfigCache, Metadata?>, _ scope: StoryModelConfiguration.CredentialScope, read: () throws -> Record?) throws -> Metadata {
            if let existing = self[keyPath: slot] { return existing }
            let result = try Metadata(read(), scope: scope)
            self[keyPath: slot] = result
            return result
        }
    }
    private static let cacheLock = NSLock()
    private static let configCache = ConfigCache()
    static func notifyConfigurationChange() {
        StoryModelFallbackRouting.resetAllCooldowns()
        Task { @MainActor in NotificationCenter.default.post(name: .storyModelConfigurationDidChange, object: nil) }
    }
    private static func chatMetadata() throws -> Metadata {
        try cacheLock.withLock { try configCache.value(\.chat, .chat, read: read) }
    }
    private static func summaryMetadata() throws -> Metadata {
        try cacheLock.withLock {
            if let cached = configCache.summary { return cached }
            let active = try readProfiles().activeSummary
            let value = try Metadata(active?.textRecord, scope:.summary, summaryRevision:active?.selection)
            configCache.summary = value
            return value
        }
    }
    private static func onboardingMetadata() throws -> Metadata {
        try cacheLock.withLock { try configCache.value(\.onboarding, .onboarding) { try readProfiles().activeOnboarding?.textRecord } }
    }
    public static func load() throws -> StoryModelConfiguration? { try chatMetadata().configuration }

    static func credential(for expected: StoryModelConfiguration, record: Record?, requireDirectApproval: Bool = false) throws -> String {
        guard let record else { throw StoryModelVaultError.configurationChanged }
        let actual = try record.validated()
        guard expected.endpoint.baseURL == nil,
              expected.endpoint.absoluteString.utf8.elementsEqual(actual.endpoint.absoluteString.utf8),
              expected.runtime.protocolSettings == actual.runtime.protocolSettings,
              expected.model.utf8.elementsEqual(actual.model.utf8) else { throw StoryModelVaultError.configurationChanged }
        if requireDirectApproval && !actual.directStorySend { throw StoryModelVaultError.directSendNotApproved }
        return record.apiKey
    }

    static func existingKey(endpoint: String, record: Record?) throws -> String? {
        guard let record, record.endpoint.utf8.elementsEqual(endpoint.utf8) else { return nil }
        _ = try record.validated()
        return record.apiKey
    }

    public static func hasSavedKey() -> Bool {
        (try? chatMetadata().hasKey) == true
    }

    public static func hasSavedKey(sameOriginAs endpoint: String) -> Bool {
        (try? chatMetadata().hasKey(for: endpoint)) == true
    }

    static func hasSavedKey(sameOriginAs endpoint: String, readRecord: () throws -> Record?) -> Bool {
        guard let record = try? readRecord(), !record.apiKey.isEmpty,
              StoryImageModelVault.sameOrigin(record.endpoint, endpoint) else { return false }
        return (try? record.validated()) != nil
    }

    public static func saveKeepingKey(endpoint: String, model: String, approvedLANEndpoint: String? = nil, directStorySend: Bool = false) throws {
        try saveKeepingKey(endpoint: endpoint, model: model, approvedLANEndpoint: approvedLANEndpoint,
                          directStorySend: directStorySend, runtime: nil)
    }

    public static func saveKeepingKey(endpoint: String, model: String, approvedLANEndpoint: String? = nil,
                                      directStorySend: Bool = false, runtime: StoryModelRuntimeSettings?) throws {
        let record = try read()
        let config = try configuration(endpoint: endpoint, model: model, approvedLANEndpoint: approvedLANEndpoint,
                                       runtime: runtime ?? record?.runtime ?? .default)
        guard config.runtime.protocolSettings.kind == (record?.runtime ?? .default).protocolSettings.kind,
              let key = try existingKey(endpoint: config.endpoint.absoluteString, record: record) else {
            throw StoryModelVaultError.configurationChanged
        }
        try save(endpoint: endpoint, model: model, apiKey: key, approvedLANEndpoint: approvedLANEndpoint,
                 directStorySend: directStorySend, runtime: runtime ?? record?.runtime ?? .default)
    }

    /// Explicitly retain the current credential even when moving to a different provider.
    public static func savePreservingKey(endpoint: String, model: String, approvedLANEndpoint: String? = nil,
                                         directStorySend: Bool = false, runtime: StoryModelRuntimeSettings? = nil) throws {
        try savePreservingKey(endpoint: endpoint, model: model, approvedLANEndpoint: approvedLANEndpoint,
                              directStorySend: directStorySend, runtime: runtime, readRecord: read, writeRecord: write)
    }

    static func savePreservingKey(endpoint: String, model: String, approvedLANEndpoint: String? = nil,
                                  directStorySend: Bool = false, runtime: StoryModelRuntimeSettings? = nil,
                                  readRecord: () throws -> Record?, writeRecord: (Record) throws -> Void) throws {
        guard let existing = try readRecord() else { throw StoryModelVaultError.configurationChanged }
        try writeRecord(validatedRecord(endpoint: endpoint, model: model, apiKey: existing.apiKey,
                                        approvedLANEndpoint: approvedLANEndpoint, directStorySend: directStorySend,
                                        runtime: runtime ?? existing.runtime ?? .default))
    }

    public static func save(endpoint: String, model: String, apiKey: String, approvedLANEndpoint: String? = nil, directStorySend: Bool = false) throws {
        try save(endpoint: endpoint, model: model, apiKey: apiKey, approvedLANEndpoint: approvedLANEndpoint,
                 directStorySend: directStorySend, runtime: .default)
    }

    public static func save(endpoint: String, model: String, apiKey: String, approvedLANEndpoint: String? = nil,
                            directStorySend: Bool = false, runtime: StoryModelRuntimeSettings) throws {
        try write(validatedRecord(endpoint: endpoint, model: model, apiKey: apiKey, approvedLANEndpoint: approvedLANEndpoint,
                                  directStorySend: directStorySend, runtime: runtime))
    }

    private static func validatedRecord(endpoint: String, model: String, apiKey: String, approvedLANEndpoint: String?,
                                        directStorySend: Bool, runtime: StoryModelRuntimeSettings) throws -> Record {
        let config = try configuration(endpoint: endpoint, model: model, approvedLANEndpoint: approvedLANEndpoint, runtime: runtime)
        let record = Record(endpoint: config.endpoint.absoluteString, model: model, apiKey: apiKey,
                            approvedLANEndpoint: config.endpoint.scheme == "http" ? approvedLANEndpoint : nil, directStorySend: directStorySend, runtime: runtime)
        _ = try record.validated()
        return record
    }

    static func updatingRuntime(_ runtime: StoryModelRuntimeSettings, directStorySend: Bool,
                                expected: StoryModelConfiguration, record: Record?) throws -> Record {
        guard var record, try record.validated().matchesSelection(expected),
              runtime.protocolSettings.kind == expected.runtime.protocolSettings.kind else {
            throw StoryModelVaultError.configurationChanged
        }
        record.runtime = runtime
        record.directStorySend = directStorySend
        if expected.directStorySend != directStorySend { record.embeddingBindingID = UUID() }
        return record
    }

    /// Apply only runtime changes against the same saved configuration. Never move or replace credentials.
    public static func updateRuntime(_ runtime: StoryModelRuntimeSettings, directStorySend: Bool,
                                     expected: StoryModelConfiguration) throws -> StoryModelConfiguration {
        let updated = try cacheLock.withLock {
            let record = try updatingRuntime(runtime, directStorySend: directStorySend, expected: expected, record: read())
            let metadata = try Metadata(record, scope: .chat)
            try writeData(JSONEncoder().encode(record), identity: identity)
            configCache.chat = metadata
            var result = expected
            result.runtime = runtime; result.directStorySend = directStorySend
            result.embeddingBindingID = record.embeddingBindingID
            result.tracksChatRecord = true
            return result
        }
        notifyConfigurationChange()
        return updated
    }

    private static func write(_ record: Record) throws {
        var replacement = record
        replacement.embeddingBindingID = UUID()
        guard let data = try? JSONEncoder().encode(replacement) else { throw StoryModelVaultError.unavailable }
        try cacheLock.withLock {
            try writeData(data, identity: identity)
            configCache.chat = nil
        }
        notifyConfigurationChange()
    }

    private static func writeData(_ data: Data, identity: [String: Any]) throws {
        let values: [String: Any] = [kSecValueData as String: data,
                                     kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let query = identity as CFDictionary
        var status = SecItemUpdate(query, values as CFDictionary)
        if status == errSecItemNotFound {
            let item = identity.merging(values) { _, new in new }
            status = SecItemAdd(item as CFDictionary, nil)
            if status == errSecDuplicateItem { status = SecItemUpdate(query, values as CFDictionary) }
        }
        guard status == errSecSuccess else { throw StoryModelVaultError.unavailable }
    }

    public static func clear() throws {
        try cacheLock.withLock {
            let status = SecItemDelete(identity as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw StoryModelVaultError.unavailable }
            configCache.chat = nil
        }
        notifyConfigurationChange()
    }
}

extension StoryModelVault {
    private struct SavedProfile: Codable {
        let metadata: StoryModelProfile
        let apiKey: String
        let approvedLANEndpoint: String?
        var directStorySend: Bool? = nil
        var runtime: StoryModelRuntimeSettings? = nil
        var revision: UUID? = nil
        var selection: UUID { revision ?? metadata.id }

        var textRecord: Record {
            Record(endpoint: metadata.endpoint, model: metadata.model, apiKey: apiKey,
                   approvedLANEndpoint: approvedLANEndpoint, directStorySend: directStorySend, runtime: runtime ?? .default)
        }
    }

    private struct Profiles: Codable {
        var entries: [SavedProfile] = []
        // Activation takes a snapshot; editing a preset alone must not retarget a credential.
        var activeSummary: SavedProfile?
        var activeOnboarding: SavedProfile?
    }

    private static var profilesIdentity: [String: Any] {
        var query = identity
        query[kSecAttrService as String] = "YueJing.ReaderDomain.StoryModelProfiles.v1"
        return query
    }

    private static let profilesLock = NSLock()

    struct ProfileStorage {
        let read: () throws -> Data?
        let write: (Data) throws -> Void
        var isDefault: Bool = false
    }

    private static var keychainProfiles: ProfileStorage {
        ProfileStorage(read: { try readData(profilesIdentity) }, write: { try writeData($0, identity: profilesIdentity) }, isDefault: true)
    }

    private static var embeddingIdentity: [String: Any] {
        var query = identity
        query[kSecAttrService as String] = "YueJing.ReaderDomain.StoryEmbeddings.v1"
        return query
    }

    static var embeddingStorage: ProfileStorage {
        ProfileStorage(read: { try readData(embeddingIdentity) }, write: { try writeData($0, identity: embeddingIdentity) })
    }

    private static func readProfiles(_ storage: ProfileStorage = keychainProfiles) throws -> Profiles {
        guard let data = try storage.read() else { return Profiles() }
        guard let profiles = try? JSONDecoder().decode(Profiles.self, from: data) else { throw StoryModelVaultError.unavailable }
        return profiles
    }

    private static func writeProfiles(_ profiles: Profiles, to storage: ProfileStorage = keychainProfiles) throws {
        let data = try JSONEncoder().encode(profiles)
        guard storage.isDefault else { return try storage.write(data) }
        try cacheLock.withLock {
            try storage.write(data)
            configCache.summary = nil
            configCache.onboarding = nil
        }
        notifyConfigurationChange()
    }

    public static func listProfiles() throws -> [StoryModelProfile] {
        try readProfiles().entries.map(\.metadata)
    }

    @discardableResult
    public static func saveProfile(id: UUID = UUID(), name: String, role: StoryModelProfileRole, endpoint: String,
                                   model: String, apiKey: String, approvedLANEndpoint: String? = nil, size: String? = nil,
                                   preserveSavedKeyIfEmpty: Bool = false, runtime: StoryModelRuntimeSettings? = nil, directStorySend: Bool = false,
                                   copyCurrentChatKey: Bool = false) throws -> StoryModelProfile {
        try saveProfile(id: id, name: name, role: role, endpoint: endpoint, model: model, apiKey: apiKey,
                        approvedLANEndpoint: approvedLANEndpoint, size: size, preserveSavedKeyIfEmpty: preserveSavedKeyIfEmpty,
                        runtime: runtime, directStorySend: directStorySend, copyCurrentChatKey: copyCurrentChatKey,
                        storage: keychainProfiles, readChat: read)
    }

    @discardableResult
    static func saveProfile(id: UUID = UUID(), name: String, role: StoryModelProfileRole, endpoint: String,
                            model: String, apiKey: String, approvedLANEndpoint: String? = nil, size: String? = nil,
                            preserveSavedKeyIfEmpty: Bool = false, runtime: StoryModelRuntimeSettings? = nil,
                            directStorySend: Bool = false, copyCurrentChatKey: Bool = false,
                            storage: ProfileStorage, readChat: () throws -> Record?) throws -> StoryModelProfile {
        profilesLock.lock(); defer { profilesLock.unlock() }
        var profiles = try readProfiles(storage)
        let previous = profiles.entries.first { $0.metadata.id == id }
        if let previous, previous.metadata.role != role { throw StoryModelVaultError.configurationChanged }
        let settings = runtime ?? previous?.runtime ?? .default
        var key = apiKey
        let url: URL
        switch role {
        case .chat, .summary:
            url = try configuration(endpoint: endpoint, model: model, approvedLANEndpoint: approvedLANEndpoint, runtime: settings).endpoint
        case .image:
            guard let value = StoryImageModelVault.normalizedEndpoint(endpoint), let normalized = URL(string: value) else {
                throw StoryModelVaultError.invalidEndpoint
            }
            let image = StoryImageModelConfiguration(endpoint: normalized, model: model, size: size ?? "1024x1024")
            url = try StoryImageModelVault.Record(configuration: image, apiKey: "", approvedLANEndpoint: approvedLANEndpoint).validated().endpoint
        }
        if key.isEmpty && (preserveSavedKeyIfEmpty || copyCurrentChatKey) {
            switch role {
            case .chat, .summary:
                // Editing an actor's profile never picks up a different role's active key.
                let source: Record?
                if copyCurrentChatKey { source = try readChat() }
                else if let previous { source = previous.textRecord }
                else if role == .summary { source = profiles.activeSummary?.textRecord }
                else { source = try readChat() }
                guard let source, source.endpoint.utf8.elementsEqual(url.absoluteString.utf8),
                      try source.validated().runtime.protocolSettings.kind == settings.protocolSettings.kind else {
                    throw StoryModelVaultError.configurationChanged
                }
                key = source.apiKey
            case .image:
                if let saved = try? StoryImageModelVault.read(), StoryImageModelVault.sameOrigin(saved.configuration.endpoint.absoluteString, url.absoluteString) {
                    key = saved.apiKey
                }
            }
        }
        if !key.isEmpty { try validateKey(key) }
        var metadata = StoryModelProfile(id: id, name: name, role: role, endpoint: url.absoluteString, model: model, size: size)
        if role != .image { metadata.protocolKind = settings.protocolSettings.kind }
        let entry = SavedProfile(metadata: metadata, apiKey: key, approvedLANEndpoint: url.scheme == "http" ? approvedLANEndpoint : nil,
                                 directStorySend: role != .image && directStorySend, runtime: role == .image ? nil : settings, revision: UUID())
        if let index = profiles.entries.firstIndex(where: { $0.metadata.id == id }) {
            profiles.entries[index] = entry
        } else {
            profiles.entries.append(entry)
        }
        try writeProfiles(profiles, to: storage)
        return metadata
    }

    public static func activateProfile(id: UUID) throws {
        profilesLock.lock(); defer { profilesLock.unlock() }
        var profiles = try readProfiles()
        guard let saved = profiles.entries.first(where: { $0.metadata.id == id }) else { throw StoryModelVaultError.configurationChanged }
        let p = saved.metadata
        switch p.role {
        case .chat:
            // A legacy HTTPS record can have a literal /v1 POST path. Never normalize it again.
            var active = saved.textRecord
            _ = try active.validated()
            active.directStorySend = false
            try write(active)
        case .image:
            try StoryImageModelVault.save(endpoint: p.endpoint, model: p.model, apiKey: saved.apiKey,
                                         approvedLANEndpoint: saved.approvedLANEndpoint, size: p.size ?? "1024x1024")
        case .summary:
            _ = try saved.textRecord.validated()
            profiles.activeSummary = saved
            try writeProfiles(profiles)
        }
    }

    public static func deleteProfile(id: UUID) throws {
        profilesLock.lock(); defer { profilesLock.unlock() }
        var profiles = try readProfiles()
        profiles.entries.removeAll { $0.metadata.id == id }
        if profiles.activeSummary?.metadata.id == id { profiles.activeSummary = nil }
        try writeProfiles(profiles)
        StoryModelFallbackRouting.removeProfileID(id)
    }

    public static func resolveFeatureConfiguration(for slot: StoryFeatureModelSlot, fallback: StoryModelConfiguration? = nil) -> StoryModelConfiguration? {
        try? selectFeatureConfiguration(for:slot, fallback:fallback) { try? loadSummaryConfiguration() }
    }

    /// For unattended work, failure to read a saved selection must remain
    /// distinguishable from the user choosing to follow the story model.
    static func selectFeatureConfiguration(for slot: StoryFeatureModelSlot, fallback: StoryModelConfiguration?,
                                           defaults: UserDefaults = .standard,
                                           readSummary: () throws -> StoryModelConfiguration?) throws -> StoryModelConfiguration? {
        if let id = StoryFeatureModelRouting.profileID(for: slot, defaults:defaults) {
            guard var chosen = try loadConfiguration(forProfileID: id) else { throw StoryModelVaultError.configurationChanged }
            chosen.featureBinding = (slot, id)
            return chosen
        }
        if var summary = try readSummary() {
            summary.credentialScope = .directorSummary // Only the active summary credential, not a matching chat profile.
            return summary
        }
        return fallback
    }

    public static func loadConfiguration(forProfileID id: UUID) throws -> StoryModelConfiguration? {
        try loadConfiguration(forProfileID: id, storage: keychainProfiles)
    }

    static func loadConfiguration(forProfileID id: UUID, storage: ProfileStorage) throws -> StoryModelConfiguration? {
        let saved = try readProfiles(storage).entries.first {
            $0.metadata.id == id && ($0.metadata.role == .chat || $0.metadata.role == .summary)
        }
        guard let saved else { return nil }
        var config = try saved.textRecord.validated(scope: saved.metadata.role == .summary ? .summary : .chat)
        config.assignedProfileID = id
        config.assignedProfileRevision = saved.revision
        return config
    }

    public struct FallbackTextRoute: Sendable, Equatable {
        public let id: UUID
        public let name: String
        public let configuration: StoryModelConfiguration
    }

    public struct FallbackImageRoute: Sendable, Equatable {
        public let id: UUID
        public let name: String
        public let configuration: StoryImageModelConfiguration
        public let apiKey: String
    }

    public static func loadFallbackTextRoutes(for role: StoryModelProfileRole,
                                              excluding primary: StoryModelConfiguration,
                                              defaults: UserDefaults = .standard) -> [FallbackTextRoute] {
        guard role == .chat || role == .summary else { return [] }
        let ids = StoryModelFallbackRouting.profileIDs(for: role, defaults: defaults)
        guard !ids.isEmpty, let profiles = try? readProfiles() else { return [] }
        let byID = Dictionary(profiles.entries.map { ($0.metadata.id, $0) }, uniquingKeysWith: { first, _ in first })
        var routes: [FallbackTextRoute] = []
        for id in ids {
            guard let saved = byID[id], saved.metadata.role == role,
                  var config = try? saved.textRecord.validated(scope: role == .summary ? .summary : .chat) else { continue }
            config.assignedProfileID = id
            config.assignedProfileRevision = saved.revision
            if config.endpoint == primary.endpoint && config.model == primary.model { continue }
            routes.append(FallbackTextRoute(id: id, name: saved.metadata.name, configuration: config))
        }
        return routes
    }

    public static func loadFallbackImageRoutes(excluding primary: StoryImageModelConfiguration,
                                               defaults: UserDefaults = .standard) -> [FallbackImageRoute] {
        let ids = StoryModelFallbackRouting.profileIDs(for: .image, defaults: defaults)
        guard !ids.isEmpty, let profiles = try? readProfiles() else { return [] }
        let byID = Dictionary(profiles.entries.map { ($0.metadata.id, $0) }, uniquingKeysWith: { first, _ in first })
        var routes: [FallbackImageRoute] = []
        for id in ids {
            guard let saved = byID[id], saved.metadata.role == .image,
                  let normalized = StoryImageModelVault.normalizedEndpoint(saved.metadata.endpoint),
                  let url = URL(string: normalized) else { continue }
            let rawConfig = StoryImageModelConfiguration(
                endpoint: url,
                model: saved.metadata.model,
                size: saved.metadata.size ?? primary.size,
                quality: primary.quality,
                style: primary.style
            )
            let record = StoryImageModelVault.Record(
                configuration: rawConfig,
                apiKey: saved.apiKey,
                approvedLANEndpoint: saved.approvedLANEndpoint
            )
            guard let valid = try? record.validated() else { continue }
            if valid.endpoint == primary.endpoint && valid.model == primary.model { continue }
            routes.append(FallbackImageRoute(id: id, name: saved.metadata.name, configuration: valid, apiKey: saved.apiKey))
        }
        return routes
    }

    public static func loadSummaryConfiguration() throws -> StoryModelConfiguration? {
        try summaryMetadata().configuration
    }

    public static func hasSavedSummaryKey() -> Bool {
        (try? summaryMetadata().hasKey) == true
    }

    public static func hasSavedSummaryKey(sameOriginAs endpoint: String) -> Bool {
        (try? summaryMetadata().hasKey(for: endpoint)) == true
    }

    public static func loadOnboardingConfiguration() throws -> StoryModelConfiguration? {
        try onboardingMetadata().configuration
    }

    static func loadOnboardingConfiguration(storage: ProfileStorage) throws -> StoryModelConfiguration? {
        try readProfiles(storage).activeOnboarding?.textRecord.validated(scope: .onboarding)
    }

    public static func hasSavedOnboardingKey() -> Bool {
        (try? onboardingMetadata().hasKey) == true
    }

    public static func hasSavedOnboardingKey(sameOriginAs endpoint: String) -> Bool {
        (try? onboardingMetadata().hasKey(for: endpoint)) == true
    }

    static func onboardingKey(sameOriginAs endpoint: String, reuseSummaryKey: Bool = false, reuseChatKey: Bool = false,
                              exactKind: StoryModelProtocol? = nil,
                              storage: ProfileStorage = keychainProfiles, readChat: () throws -> Record? = read) throws -> String? {
        let profiles = try readProfiles(storage)
        if !reuseSummaryKey && !reuseChatKey, let own = profiles.activeOnboarding?.textRecord, !own.apiKey.isEmpty,
           exactKind == nil || (own.endpoint == endpoint && (own.runtime ?? .default).protocolSettings.kind == exactKind),
           StoryImageModelVault.sameOrigin(own.endpoint, endpoint) {
            _ = try own.validated()
            return own.apiKey
        }
        if reuseSummaryKey, let summary = profiles.activeSummary?.textRecord, !summary.apiKey.isEmpty {
            _ = try summary.validated()
            return summary.apiKey
        }
        guard reuseChatKey, let chat = try readChat(), !chat.apiKey.isEmpty else { return nil }
        _ = try chat.validated()
        return chat.apiKey
    }

    static func summaryKey(sameOriginAs endpoint: String, reuseChatKey: Bool = false,
                           exactKind: StoryModelProtocol? = nil,
                           storage: ProfileStorage = keychainProfiles, readChat: () throws -> Record? = read) throws -> String? {
        if !reuseChatKey, let summary = try readProfiles(storage).activeSummary?.textRecord, !summary.apiKey.isEmpty,
           exactKind == nil || (summary.endpoint == endpoint && (summary.runtime ?? .default).protocolSettings.kind == exactKind),
           StoryImageModelVault.sameOrigin(summary.endpoint, endpoint) {
            _ = try summary.validated()
            return summary.apiKey
        }
        guard reuseChatKey, let chat = try readChat(), !chat.apiKey.isEmpty else { return nil }
        _ = try chat.validated()
        return chat.apiKey
    }

    @discardableResult
    public static func saveSummaryConfiguration(endpoint: String, model: String, apiKey: String, keepExistingKey: Bool = false,
                                                reuseChatKey: Bool = false, approvedLANEndpoint: String? = nil,
                                                runtime: StoryModelRuntimeSettings = .default, name: String? = nil, directStorySend: Bool = false) throws -> StoryModelConfiguration {
        try saveSummaryConfiguration(endpoint: endpoint, model: model, apiKey: apiKey, keepExistingKey: keepExistingKey,
                                     reuseChatKey: reuseChatKey, approvedLANEndpoint: approvedLANEndpoint, runtime: runtime,
                                     name: name, directStorySend: directStorySend, storage: keychainProfiles, readChat: read)
    }

    @discardableResult
    static func saveSummaryConfiguration(endpoint: String, model: String, apiKey: String, keepExistingKey: Bool = false,
                                         reuseChatKey: Bool = false, approvedLANEndpoint: String? = nil,
                                         runtime: StoryModelRuntimeSettings = .default, name: String? = nil, directStorySend: Bool = false,
                                         storage: ProfileStorage, readChat: () throws -> Record?) throws -> StoryModelConfiguration {
        try saveTextConfiguration(slot: \.activeSummary, endpoint: endpoint, model: model, apiKey: apiKey,
                                  keepExistingKey: keepExistingKey, reuseSummaryKey: false, reuseChatKey: reuseChatKey,
                                  approvedLANEndpoint: approvedLANEndpoint, runtime: runtime, name: name, directStorySend: directStorySend, storage: storage, readChat: readChat)
    }

    @discardableResult
    public static func saveOnboardingConfiguration(endpoint: String, model: String, apiKey: String, keepExistingKey: Bool = false,
                                                   reuseChatKey: Bool = false, reuseSummaryKey: Bool = false, approvedLANEndpoint: String? = nil,
                                                   runtime: StoryModelRuntimeSettings = .default, name: String? = nil) throws -> StoryModelConfiguration {
        try saveOnboardingConfiguration(endpoint: endpoint, model: model, apiKey: apiKey, keepExistingKey: keepExistingKey,
                                        reuseChatKey: reuseChatKey, reuseSummaryKey: reuseSummaryKey, approvedLANEndpoint: approvedLANEndpoint,
                                        runtime: runtime, name: name, storage: keychainProfiles, readChat: read)
    }

    @discardableResult
    static func saveOnboardingConfiguration(endpoint: String, model: String, apiKey: String, keepExistingKey: Bool = false,
                                            reuseChatKey: Bool = false, reuseSummaryKey: Bool = false, approvedLANEndpoint: String? = nil,
                                            runtime: StoryModelRuntimeSettings = .default, name: String? = nil,
                                            storage: ProfileStorage, readChat: () throws -> Record?) throws -> StoryModelConfiguration {
        try saveTextConfiguration(slot: \.activeOnboarding, endpoint: endpoint, model: model, apiKey: apiKey,
                                  keepExistingKey: keepExistingKey, reuseSummaryKey: reuseSummaryKey, reuseChatKey: reuseChatKey,
                                  approvedLANEndpoint: approvedLANEndpoint, runtime: runtime, name: name, storage: storage, readChat: readChat)
    }

    private static func saveTextConfiguration(slot: WritableKeyPath<Profiles, SavedProfile?>, endpoint: String, model: String,
                                              apiKey: String, keepExistingKey: Bool, reuseSummaryKey: Bool, reuseChatKey: Bool,
                                              approvedLANEndpoint: String?, runtime: StoryModelRuntimeSettings, name: String?, directStorySend: Bool = false,
                                              storage: ProfileStorage, readChat: () throws -> Record?) throws -> StoryModelConfiguration {
        profilesLock.lock(); defer { profilesLock.unlock() }
        var profiles = try readProfiles(storage)
        let previous = profiles[keyPath: slot]
        let url = try checkedURL(endpoint, approval: approvedLANEndpoint, model: model, runtime: runtime)
        let key: String
        if !apiKey.isEmpty { key = apiKey }
        else if keepExistingKey, let existing = previous?.apiKey, !existing.isEmpty { key = existing }
        else if reuseSummaryKey, let summary = profiles.activeSummary?.apiKey, !summary.isEmpty { key = summary }
        else if reuseChatKey, let chat = try readChat()?.apiKey, !chat.isEmpty { key = chat }
        else if keepExistingKey || reuseSummaryKey || reuseChatKey { throw StoryModelVaultError.invalidKey }
        else { key = "" }

        var metadata = StoryModelProfile(id: previous?.metadata.id ?? UUID(), name: name ?? previous?.metadata.name ?? model,
                                         role: .summary, endpoint: url.absoluteString, model: model, size: nil)
        metadata.protocolKind = runtime.protocolSettings.kind
        let isSummary = slot == \Profiles.activeSummary
        let rotated = isSummary && previous?.apiKey != key
        let saved = SavedProfile(metadata: metadata, apiKey: key, approvedLANEndpoint: url.scheme == "http" ? approvedLANEndpoint : nil,
                                 directStorySend: directStorySend, runtime: runtime, revision:rotated ? UUID() : previous?.revision)
        var configuration = try saved.textRecord.validated(scope: isSummary ? .summary : .onboarding)
        if isSummary { configuration.activeSummaryRevision = saved.selection }
        profiles[keyPath: slot] = saved
        try writeProfiles(profiles, to: storage)
        return configuration
    }

    public static func updateSummaryDirectSend(_ enabled: Bool, expected: StoryModelConfiguration? = nil) throws {
        try updateSummaryDirectSend(enabled, expected: expected, storage: keychainProfiles)
    }

    static func updateSummaryDirectSend(_ enabled: Bool, expected: StoryModelConfiguration?, storage: ProfileStorage) throws {
        profilesLock.lock(); defer { profilesLock.unlock() }
        var profiles = try readProfiles(storage)
        guard let summary = profiles.activeSummary else { throw StoryModelVaultError.configurationChanged }
        if let expected {
            guard expected.credentialScope == .summary,
                  expected.activeSummaryRevision == nil || expected.activeSummaryRevision == summary.selection,
                  try summary.textRecord.validated(scope: .summary) == expected else {
                throw StoryModelVaultError.configurationChanged
            }
        }
        profiles.activeSummary?.directStorySend = enabled
        try writeProfiles(profiles, to: storage)
    }

    public static func updateProfileDirectSend(_ enabled: Bool, profileID: UUID) throws {
        profilesLock.lock(); defer { profilesLock.unlock() }
        var profiles = try readProfiles()
        guard let index = profiles.entries.firstIndex(where: { $0.metadata.id == profileID && $0.metadata.role != .image }) else { throw StoryModelVaultError.configurationChanged }
        profiles.entries[index].directStorySend = enabled
        try writeProfiles(profiles)
    }

    public static func clearSummaryConfiguration() throws {
        try clearSummaryConfiguration(storage: keychainProfiles)
    }

    static func clearSummaryConfiguration(storage: ProfileStorage) throws {
        try clearTextConfiguration(\.activeSummary, storage: storage)
    }

    public static func clearOnboardingConfiguration() throws {
        try clearOnboardingConfiguration(storage: keychainProfiles)
    }

    static func clearOnboardingConfiguration(storage: ProfileStorage) throws {
        try clearTextConfiguration(\.activeOnboarding, storage: storage)
    }

    private static func clearTextConfiguration(_ slot: WritableKeyPath<Profiles, SavedProfile?>, storage: ProfileStorage) throws {
        profilesLock.lock(); defer { profilesLock.unlock() }
        var profiles = try readProfiles(storage)
        profiles[keyPath: slot] = nil
        try writeProfiles(profiles, to: storage)
    }

    /// Resolving a fallback returns the committed story's original snapshot.
    /// Revalidate its own source, including a speaker's explicitly assigned
    /// profile, before spending an attempt and again before publishing.
    static func verifyAutomaticFallback(_ selected: StoryModelConfiguration, fallback: StoryModelConfiguration?,
                                        storage: ProfileStorage = keychainProfiles, defaults: UserDefaults = .standard,
                                        currentChat: () throws -> StoryModelConfiguration? = load) throws {
        guard let fallback, selected.matchesSelection(fallback) else { return }
        if fallback.assignedProfileID != nil || fallback.featureBinding != nil || fallback.activeSummaryRevision != nil {
            guard let record = try readRecord(matching: fallback, storage: storage, defaults: defaults, readChat: { nil }),
                  (record.directStorySend == true) == fallback.directStorySend,
                  (record.runtime ?? .default) == fallback.runtime else {
                throw StoryModelVaultError.configurationChanged
            }
        } else if fallback.credentialScope == .chat, fallback.tracksChatRecord || fallback.embeddingBindingID != nil {
            guard let current = try currentChat(), current.matchesSelection(fallback) else {
                throw StoryModelVaultError.configurationChanged
            }
        }
    }

    /// Never let a switched or deleted primary model silently borrow a matching actor's credential.
    static func readRecord(matching expected: StoryModelConfiguration) throws -> Record? {
        try readRecord(matching: expected, storage: keychainProfiles, readChat: read)
    }

    static func readRecord(matching expected: StoryModelConfiguration, storage: ProfileStorage, defaults: UserDefaults = .standard,
                           readChat: () throws -> Record?) throws -> Record? {
        func matches(_ record: Record) -> Bool {
            guard let validated = try? record.validated() else { return false }
            return expected.endpoint.absoluteString.utf8.elementsEqual(validated.endpoint.absoluteString.utf8)
                && expected.runtime.protocolSettings == validated.runtime.protocolSettings
                && expected.model.utf8.elementsEqual(validated.model.utf8)
        }
        if let binding = expected.featureBinding, StoryFeatureModelRouting.profileID(for: binding.slot, defaults: defaults) != binding.id { return nil }
        if let id = expected.featureBinding?.id ?? expected.assignedProfileID {
            guard let saved = try readProfiles(storage).entries.first(where: { $0.metadata.id == id && $0.metadata.role != .image }),
                  expected.assignedProfileID == nil || (expected.assignedProfileID == id && expected.assignedProfileRevision == saved.revision),
                  matches(saved.textRecord) else { return nil }
            return saved.textRecord
        }
        switch expected.credentialScope {
        case .directorSummary, .summary:
            guard let saved = try readProfiles(storage).activeSummary,
                  expected.activeSummaryRevision == nil || expected.activeSummaryRevision == saved.selection,
                  matches(saved.textRecord) else { return nil }
            return saved.textRecord
        case .chat, .directorChat:
            if expected.credentialScope == .directorChat,
               !defaults.bool(forKey: StoryInlineImageGuidance.directorFollowChatKey) { return nil }
            guard let primary = try readChat(), matches(primary),
                  (!expected.tracksChatRecord && expected.embeddingBindingID == nil)
                    || primary.embeddingBindingID == expected.embeddingBindingID else { return nil }
            return primary
        case .onboarding:
            if let record = try readProfiles(storage).activeOnboarding?.textRecord { return matches(record) ? record : nil }
            // Older, cleared onboarding configurations can still follow the selected chat model.
            guard expected.credentialScope == .onboarding, expected.runtime.protocolSettings.kind == .chat,
                  let primary = try readChat(), matches(primary) else { return nil }
            return primary
        }
    }
}
