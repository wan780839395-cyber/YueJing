import Foundation
import Security

/// A request configuration, never a credential or proof of HTTP approval.
public struct StoryImageModelConfiguration: Codable, Equatable, Sendable {
    public let endpoint: URL
    public let model: String
    public var size: String
    public var quality: String?
    public var style: String?

    public init(endpoint: URL, model: String, size: String = "1024x1024", quality: String? = nil, style: String? = nil) {
        self.endpoint = endpoint
        self.model = model
        self.size = size
        self.quality = quality
        self.style = style
    }
}

public enum StoryImageModelVault {
    private static var identity: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "YueJing.ReaderDomain.StoryImageModel.v1",
         kSecAttrAccount as String: "configuration", kSecAttrSynchronizable as String: false]
    }

    /// Reuse the chat vault's literal authority/path validation and local scheme defaults, not its key or approvals.
    public static func normalizedEndpoint(_ input: String) -> String? {
        guard let checked = StoryModelVault.normalizedEndpoint(input), var parts = URLComponents(string: checked) else { return nil }
        var path = parts.percentEncodedPath
        if path.hasSuffix("/") { path.removeLast() }
        if !path.hasSuffix("/images/generations") {
            let chat = "/chat/completions"
            if path.hasSuffix(chat) { path.removeLast(chat.count) }
            if !path.hasSuffix("/v1") { path += "/v1" }
            path += "/images/generations"
        }
        parts.percentEncodedPath = path
        return parts.string
    }

    struct Record: Codable {
        let configuration: StoryImageModelConfiguration
        let apiKey: String
        let approvedLANEndpoint: String?

        func validated() throws -> StoryImageModelConfiguration {
            let url = configuration.endpoint
            let value = url.absoluteString
            guard url.baseURL == nil, normalizedEndpoint(value) == value,
                  url.scheme?.lowercased() == "https" || approvedLANEndpoint?.utf8.elementsEqual(value.utf8) == true
            else { throw StoryModelVaultError.invalidEndpoint }
            guard !configuration.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw StoryModelVaultError.invalidModel }
            if !apiKey.isEmpty { try StoryModelVault.validateKey(apiKey) }
            return configuration
        }
    }

    private static func read() throws -> Record? {
        var query = identity
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data,
              let record = try? JSONDecoder().decode(Record.self, from: bytes) else { throw StoryModelVaultError.unavailable }
        return record
    }

    public static func load() throws -> StoryImageModelConfiguration? { try read()?.validated() }

    public static func save(endpoint: String, model: String, apiKey: String, approvedLANEndpoint: String? = nil, size: String = "1024x1024") throws {
        guard let value = normalizedEndpoint(endpoint), let url = URL(string: value) else { throw StoryModelVaultError.invalidEndpoint }
        let record = Record(configuration: .init(endpoint: url, model: model, size: size), apiKey: apiKey,
                            approvedLANEndpoint: url.scheme == "http" ? approvedLANEndpoint : nil)
        _ = try record.validated()
        let values: [String: Any] = [kSecValueData as String: try JSONEncoder().encode(record),
                                     kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        let query = identity as CFDictionary
        var status = SecItemUpdate(query, values as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(identity.merging(values) { _, new in new } as CFDictionary, nil)
            if status == errSecDuplicateItem { status = SecItemUpdate(query, values as CFDictionary) }
        }
        guard status == errSecSuccess else { throw StoryModelVaultError.unavailable }
    }

    public static func saveKeepingKey(endpoint: String, model: String, approvedLANEndpoint: String? = nil, size: String = "1024x1024") throws {
        guard let value = normalizedEndpoint(endpoint), let record = try read(),
              try record.validated().endpoint.absoluteString.utf8.elementsEqual(value.utf8) else { throw StoryModelVaultError.configurationChanged }
        try save(endpoint: value, model: model, apiKey: record.apiKey, approvedLANEndpoint: approvedLANEndpoint, size: size)
    }

    public static func clear() throws {
        let status = SecItemDelete(identity as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw StoryModelVaultError.unavailable }
    }

    fileprivate static func credential(for configuration: StoryImageModelConfiguration) throws -> String {
        guard let record = try read() else { throw StoryModelVaultError.configurationChanged }
        let saved = try record.validated()
        guard configuration.endpoint.baseURL == nil,
              configuration.endpoint.absoluteString.utf8.elementsEqual(saved.endpoint.absoluteString.utf8),
              configuration.model.utf8.elementsEqual(saved.model.utf8) else { throw StoryModelVaultError.configurationChanged }
        return record.apiKey
    }
}

public enum StoryImageSegment: Equatable, Sendable {
    case text(String), imagePrompt(String)
}

public enum StoryImageTagParser {
    // Escape delimiters in tool-produced tags so arbitrary prompt text round-trips.
    static func tag(for prompt: String) -> String {
        let escaped = prompt.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
        return "[img: \(escaped)]"
    }

    public static func split(_ text: String) -> [StoryImageSegment] {
        var segments: [StoryImageSegment] = []
        var prose = text.startIndex
        var cursor = prose
        while let open = text.range(of: "[img:", options: .caseInsensitive, range: cursor..<text.endIndex) {
            cursor = open.upperBound
            var depth = 1
            var prompt = ""
            while cursor < text.endIndex {
                let ch = text[cursor]
                text.formIndex(after: &cursor)
                if ch == "\\", cursor < text.endIndex, "\\[]".contains(text[cursor]) {
                    prompt.append(text[cursor]); text.formIndex(after: &cursor); continue
                }
                if ch == "[" { depth += 1 }
                if ch == "]" { depth -= 1; if depth == 0 { break } }
                prompt.append(ch)
            }
            prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
            guard depth == 0, !prompt.isEmpty else { continue }
            if prose < open.lowerBound { segments.append(.text(String(text[prose..<open.lowerBound]))) }
            segments.append(.imagePrompt(prompt))
            prose = cursor
        }
        if prose < text.endIndex { segments.append(.text(String(text[prose...]))) }
        return segments
    }
}

public enum StoryImageGenerator {
    /// Injected transports receive credential-free requests. Only the built-in transport reads the image key for the POST.
    public typealias Fetch = @Sendable (URLRequest) async throws -> Data

    public static func generate(prompt: String, configuration: StoryImageModelConfiguration, fetch: Fetch? = nil) async throws -> Data {
        try Task.checkCancellation()
        let endpoint = configuration.endpoint
        guard endpoint.baseURL == nil, StoryImageModelVault.normalizedEndpoint(endpoint.absoluteString) == endpoint.absoluteString
        else { throw StoryModelVaultError.invalidEndpoint }
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw StoryModelTransportError.malformed }
        let needsApproval = endpoint.scheme?.lowercased() == "http"
        let key = fetch == nil || needsApproval ? try StoryImageModelVault.credential(for: configuration) : ""
        let send: Fetch = fetch ?? networkFetch
        var request = StoryModelSessionPolicy.request(to: endpoint, key: fetch == nil ? key : "")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body = ["prompt": prompt, "model": configuration.model, "size": configuration.size]
        body["quality"] = configuration.quality
        body["style"] = configuration.style
        request.httpBody = try JSONEncoder().encode(body)
        // Let each model use its default output format (some do not accept response_format).
        struct Item: Decodable { let b64_json: String?; let url: URL? }
        struct Result: Decodable { let data: [Item] }
        let response = try await send(request)
        try Task.checkCancellation()
        guard let result = try? JSONDecoder().decode(Result.self, from: response), let item = result.data.first
        else { throw StoryModelTransportError.malformed }
        if let encoded = item.b64_json, let image = Data(base64Encoded: encoded), !image.isEmpty { return image }
        guard let url = item.url, !(url.host ?? "").isEmpty, url.user == nil, url.password == nil,
              url.scheme?.lowercased() == "https" || (needsApproval && url.absoluteString == endpoint.absoluteString)
        else { throw StoryModelTransportError.malformed }
        // A URL response is a separate GET (often a signed CDN URL), never a replay of the authorized POST.
        let image = try await send(StoryModelSessionPolicy.request(to: url, key: ""))
        try Task.checkCancellation()
        guard !image.isEmpty else { throw StoryModelTransportError.malformed }
        return image
    }

    private static func networkFetch(_ request: URLRequest) async throws -> Data {
        guard let target = request.url else { throw StoryModelVaultError.invalidEndpoint }
        let session = URLSession(configuration: StoryModelSessionPolicy.settings(for: target), delegate: StoryModelSessionPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw StoryModelTransportError.malformed }
            guard (200..<300).contains(http.statusCode) else { throw StoryModelTransportError.http(http.statusCode) }
            // Reuse the existing in-memory transport budget, including for chunked responses.
            var data = Data()
            guard response.expectedContentLength <= Int64(StoryBuffer.maxBytes) else { throw StoryModelTransportError.responseTooLarge }
            for try await byte in bytes {
                try Task.checkCancellation()
                guard data.count < StoryBuffer.maxBytes else { throw StoryModelTransportError.responseTooLarge }
                data.append(byte)
            }
            return data
        } catch let error as StoryModelTransportError { throw error }
        catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            throw StoryModelConnectionError(error)
        }
    }
}
