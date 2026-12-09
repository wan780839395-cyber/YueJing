import Darwin
import Foundation
import Security

public struct StoryModelRuntimeSettings: Codable, Equatable, Sendable {
    public var streamEnabled = true
    public var firstTokenTimeoutSeconds: Double = 120 {
        didSet { firstTokenTimeoutSeconds = max(5, firstTokenTimeoutSeconds) }
    }
    public var totalTimeoutSeconds: Double = 300 {
        didSet { totalTimeoutSeconds = max(10, totalTimeoutSeconds) }
    }
    public var contextTurnLimit: Int?
    public var defaultTemperature: Double?
    public var defaultTopP: Double?
    public var defaultMaxTokens: Int?
    public var defaultFrequencyPenalty: Double?
    public var defaultPresencePenalty: Double?
    public var mergeAdjacentSystemMessages = false

    public init(streamEnabled: Bool = true, firstTokenTimeoutSeconds: Double = 120, totalTimeoutSeconds: Double = 300,
                contextTurnLimit: Int? = nil, defaultTemperature: Double? = nil, defaultTopP: Double? = nil,
                defaultMaxTokens: Int? = nil, defaultFrequencyPenalty: Double? = nil, defaultPresencePenalty: Double? = nil,
                mergeAdjacentSystemMessages: Bool = false) {
        self.streamEnabled = streamEnabled
        self.firstTokenTimeoutSeconds = max(5, firstTokenTimeoutSeconds)
        self.totalTimeoutSeconds = max(10, totalTimeoutSeconds)
        self.contextTurnLimit = contextTurnLimit
        self.defaultTemperature = defaultTemperature; self.defaultTopP = defaultTopP
        self.defaultMaxTokens = defaultMaxTokens; self.defaultFrequencyPenalty = defaultFrequencyPenalty
        self.defaultPresencePenalty = defaultPresencePenalty
        self.mergeAdjacentSystemMessages = mergeAdjacentSystemMessages
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            streamEnabled: try c.decodeIfPresent(Bool.self, forKey: .streamEnabled) ?? true,
            firstTokenTimeoutSeconds: try c.decodeIfPresent(Double.self, forKey: .firstTokenTimeoutSeconds) ?? 120,
            totalTimeoutSeconds: try c.decodeIfPresent(Double.self, forKey: .totalTimeoutSeconds) ?? 300,
            contextTurnLimit: try c.decodeIfPresent(Int.self, forKey: .contextTurnLimit),
            defaultTemperature: try c.decodeIfPresent(Double.self, forKey: .defaultTemperature),
            defaultTopP: try c.decodeIfPresent(Double.self, forKey: .defaultTopP),
            defaultMaxTokens: try c.decodeIfPresent(Int.self, forKey: .defaultMaxTokens),
            defaultFrequencyPenalty: try c.decodeIfPresent(Double.self, forKey: .defaultFrequencyPenalty),
            defaultPresencePenalty: try c.decodeIfPresent(Double.self, forKey: .defaultPresencePenalty),
            mergeAdjacentSystemMessages: try c.decodeIfPresent(Bool.self, forKey: .mergeAdjacentSystemMessages) ?? false
        )
    }

    public static let `default` = Self()

    func recentCount(_ count: Int) -> Int {
        guard let contextTurnLimit, contextTurnLimit > 0 else { return count }
        return min(contextTurnLimit, count)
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
}

public struct StoryModelConfiguration: Equatable, Sendable {
    public let endpoint: URL
    public let model: String
    public internal(set) var directStorySend: Bool = false
    public var runtime: StoryModelRuntimeSettings = .default

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.endpoint.absoluteString.utf8.elementsEqual(rhs.endpoint.absoluteString.utf8)
            && lhs.model.utf8.elementsEqual(rhs.model.utf8)
            && lhs.directStorySend == rhs.directStorySend
            && lhs.runtime == rhs.runtime
    }
}

enum StoryModelVaultError: LocalizedError {
    case invalidEndpoint, invalidModel, invalidKey, unavailable, configurationChanged
    case directSendNotApproved
    var errorDescription: String? {
        switch self {
        case .invalidEndpoint: return "地址无效，或尚未明确批准这个完整的 HTTP 聊天地址。"
        case .invalidModel: return "请输入服务商提供的有效模型标识。"
        case .invalidKey: return "密钥格式无效，请重新输入。"
        case .unavailable: return "设备钥匙串不可用，请解锁设备后再试。"
        case .directSendNotApproved: return "直接发送已关闭。请预览本幕，或在模型设置中重新开启。"
        case .configurationChanged: return "模型配置已删除或发生变化，请重新预览后发送。"
        }
    }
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

        func validated() throws -> StoryModelConfiguration {
            // Older HTTPS records bound the key to a literal POST path, even /v1.
            // Validate it, but never reinterpret a saved destination as shorthand.
            let url = try StoryModelVault.checkedURL(endpoint, approval: approvedLANEndpoint, stored: true)
            if !apiKey.isEmpty { try StoryModelVault.validateKey(apiKey) }
            var config = try StoryModelVault.configuration(url: url, model: model)
            config.directStorySend = directStorySend == true
            config.runtime = runtime ?? .default
            return config
        }
    }

    /// Pure preview for the UI: this does not approve HTTP, read a credential or send a request.
    public static func normalizedEndpoint(_ input: String) -> String? {
        parsedEndpoint(input, stored: false)
    }

    /// Compatibility name for the existing per-URL HTTP confirmation sheet (not a subnet test).
    public static func lanEndpointCandidate(_ input: String) -> String? {
        guard let value = normalizedEndpoint(input), value.hasPrefix("http://") else { return nil }
        return value
    }

    private static func parsedEndpoint(_ input: String, stored: Bool) -> String? {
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
        if stored && explicit == "https" {
            guard path.count > 1 else { return nil }
            candidate = input
        } else {
            // Keep literal HTTPS spelling for existing key bindings. HTTP approvals
            // have always used a lowercase scheme, including for an uppercase input.
            let schemeText = explicit == "https" ? String(input.prefix(5)) : scheme
            let prefix = schemeText + "://" + String(authority)
            let bare = path.hasSuffix("/") ? String(path.dropLast()) : path
            if bare.isEmpty { candidate = prefix + "/v1/chat/completions" }
            else if bare.hasSuffix("/v1") { candidate = prefix + bare + "/chat/completions" }
            else if bare.hasSuffix("/models") { candidate = prefix + String(bare.dropLast("/models".count)) + "/chat/completions" }
            else if scheme == "http" && bare.hasSuffix("/chat/completions") { candidate = prefix + bare }
            else { candidate = prefix + path }
        }
        guard candidate.utf8.count <= 4096, !stored || candidate == input,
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

    private static func checkedURL(_ endpoint: String, approval: String?, stored: Bool = false) throws -> URL {
        guard let value = parsedEndpoint(endpoint, stored: stored), let url = URL(string: value),
              url.scheme?.lowercased() == "https" || approval?.utf8.elementsEqual(value.utf8) == true
        else { throw StoryModelVaultError.invalidEndpoint }
        return url
    }

    static func configuration(endpoint: String, model: String, approvedLANEndpoint: String? = nil) throws -> StoryModelConfiguration {
        try configuration(url: checkedURL(endpoint, approval: approvedLANEndpoint), model: model)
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
        guard data.count <= 64 * 1024, let record = try? JSONDecoder().decode(Record.self, from: data)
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

    public static func load() throws -> StoryModelConfiguration? {
        try read()?.validated()
    }

    static func credential(for expected: StoryModelConfiguration, record: Record?, requireDirectApproval: Bool = false) throws -> String {
        guard let record else { throw StoryModelVaultError.configurationChanged }
        let actual = try record.validated()
        guard expected.endpoint.baseURL == nil,
              expected.endpoint.absoluteString.utf8.elementsEqual(actual.endpoint.absoluteString.utf8),
              expected.model.utf8.elementsEqual(actual.model.utf8) else { throw StoryModelVaultError.configurationChanged }
        if requireDirectApproval && !actual.directStorySend { throw StoryModelVaultError.directSendNotApproved }
        return record.apiKey
    }

    static func existingKey(endpoint: String, record: Record?) throws -> String? {
        guard let record, record.endpoint.utf8.elementsEqual(endpoint.utf8) else { return nil }
        _ = try record.validated()
        return record.apiKey
    }

    static func hasSavedKey(sameOriginAs endpoint: String, readRecord: () throws -> Record? = read) -> Bool {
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
        let config = try configuration(endpoint: endpoint, model: model, approvedLANEndpoint: approvedLANEndpoint)
        let record = try read()
        guard let key = try existingKey(endpoint: config.endpoint.absoluteString, record: record) else { throw StoryModelVaultError.configurationChanged }
        try save(endpoint: endpoint, model: model, apiKey: key, approvedLANEndpoint: approvedLANEndpoint,
                 directStorySend: directStorySend, runtime: runtime ?? record?.runtime ?? .default)
    }

    public static func save(endpoint: String, model: String, apiKey: String, approvedLANEndpoint: String? = nil, directStorySend: Bool = false) throws {
        try save(endpoint: endpoint, model: model, apiKey: apiKey, approvedLANEndpoint: approvedLANEndpoint,
                 directStorySend: directStorySend, runtime: .default)
    }

    public static func save(endpoint: String, model: String, apiKey: String, approvedLANEndpoint: String? = nil,
                            directStorySend: Bool = false, runtime: StoryModelRuntimeSettings) throws {
        let config = try configuration(endpoint: endpoint, model: model, approvedLANEndpoint: approvedLANEndpoint)
        let record = Record(endpoint: config.endpoint.absoluteString, model: model, apiKey: apiKey,
                            approvedLANEndpoint: config.endpoint.scheme == "http" ? approvedLANEndpoint : nil, directStorySend: directStorySend, runtime: runtime)
        _ = try record.validated()
        guard let data = try? JSONEncoder().encode(record) else { throw StoryModelVaultError.unavailable }
        try writeData(data, identity: identity)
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
        let status = SecItemDelete(identity as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw StoryModelVaultError.unavailable }
    }
}

extension StoryModelVault {
    private struct SavedProfile: Codable {
        let metadata: StoryModelProfile
        let apiKey: String
        let approvedLANEndpoint: String?

        var textRecord: Record {
            Record(endpoint: metadata.endpoint, model: metadata.model, apiKey: apiKey, approvedLANEndpoint: approvedLANEndpoint)
        }
    }

    private struct Profiles: Codable {
        var entries: [SavedProfile] = []
        // Activation takes a snapshot; editing a preset alone must not retarget a credential.
        var activeSummary: SavedProfile?
    }

    private static var profilesIdentity: [String: Any] {
        var query = identity
        query[kSecAttrService as String] = "YueJing.ReaderDomain.StoryModelProfiles.v1"
        return query
    }

    private static let profilesLock = NSLock()

    private static func readProfiles() throws -> Profiles {
        guard let data = try readData(profilesIdentity) else { return Profiles() }
        guard let profiles = try? JSONDecoder().decode(Profiles.self, from: data) else { throw StoryModelVaultError.unavailable }
        return profiles
    }

    private static func writeProfiles(_ profiles: Profiles) throws {
        try writeData(JSONEncoder().encode(profiles), identity: profilesIdentity)
    }

    public static func listProfiles() throws -> [StoryModelProfile] {
        try readProfiles().entries.map(\.metadata)
    }

    @discardableResult
    public static func saveProfile(id: UUID = UUID(), name: String, role: StoryModelProfileRole, endpoint: String,
                                   model: String, apiKey: String, approvedLANEndpoint: String? = nil, size: String? = nil) throws -> StoryModelProfile {
        let url: URL
        switch role {
        case .chat, .summary:
            url = try configuration(endpoint: endpoint, model: model, approvedLANEndpoint: approvedLANEndpoint).endpoint
            if !apiKey.isEmpty { try validateKey(apiKey) }
        case .image:
            guard let value = StoryImageModelVault.normalizedEndpoint(endpoint), let normalized = URL(string: value) else {
                throw StoryModelVaultError.invalidEndpoint
            }
            let image = StoryImageModelConfiguration(endpoint: normalized, model: model, size: size ?? "1024x1024")
            url = try StoryImageModelVault.Record(configuration: image, apiKey: apiKey, approvedLANEndpoint: approvedLANEndpoint).validated().endpoint
        }
        let metadata = StoryModelProfile(id: id, name: name, role: role, endpoint: url.absoluteString, model: model, size: size)
        let entry = SavedProfile(metadata: metadata, apiKey: apiKey, approvedLANEndpoint: url.scheme == "http" ? approvedLANEndpoint : nil)
        profilesLock.lock(); defer { profilesLock.unlock() }
        var profiles = try readProfiles()
        if let index = profiles.entries.firstIndex(where: { $0.metadata.id == id }) {
            profiles.entries[index] = entry
        } else {
            profiles.entries.append(entry)
        }
        try writeProfiles(profiles)
        return metadata
    }

    public static func activateProfile(id: UUID) throws {
        profilesLock.lock(); defer { profilesLock.unlock() }
        var profiles = try readProfiles()
        guard let saved = profiles.entries.first(where: { $0.metadata.id == id }) else { throw StoryModelVaultError.configurationChanged }
        let p = saved.metadata
        switch p.role {
        case .chat:
            try save(endpoint: p.endpoint, model: p.model, apiKey: saved.apiKey, approvedLANEndpoint: saved.approvedLANEndpoint)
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
    }

    public static func loadConfiguration(forProfileID id: UUID) throws -> StoryModelConfiguration? {
        let saved = try readProfiles().entries.first {
            $0.metadata.id == id && ($0.metadata.role == .chat || $0.metadata.role == .summary)
        }
        return try saved?.textRecord.validated()
    }

    public static func loadSummaryConfiguration() throws -> StoryModelConfiguration? {
        try readProfiles().activeSummary?.textRecord.validated()
    }

    /// Prefer active credentials before searching other saved text profiles for the same endpoint and model.
    static func readRecord(matching expected: StoryModelConfiguration) throws -> Record? {
        func matches(_ record: Record) -> Bool {
            guard let validated = try? record.validated() else { return false }
            return expected.endpoint.absoluteString.utf8.elementsEqual(validated.endpoint.absoluteString.utf8)
                && expected.model.utf8.elementsEqual(validated.model.utf8)
        }
        let primary = try read()
        if let primary, matches(primary) { return primary }
        let profiles = try readProfiles()
        if let summary = profiles.activeSummary?.textRecord, matches(summary) { return summary }
        for saved in profiles.entries where saved.metadata.role == .chat || saved.metadata.role == .summary {
            if matches(saved.textRecord) { return saved.textRecord }
        }
        return primary
    }
}
