import Foundation

public enum StoryModelCatalog {
    enum Failure: LocalizedError {
        case path, status(Int), format
        var errorDescription: String? {
            switch self {
            case .path: return "无法从此聊天地址确定模型列表，请手动填写模型名。"
            case .status(401), .status(403): return "模型列表拒绝授权，请检查密钥和访问权限。"
            case .status(404): return "模型列表接口不存在（HTTP 404），可手动填写模型名。"
            case .status(let code): return "模型列表返回 HTTP \(code)，仍可手动填写模型名。"
            case .format: return "列表为空、格式不兼容或超出上限，仍可手动填写模型名。"
            }
        }
    }
    static let limit = StoryBuffer.maxBytes

    public static func url(endpoint: String, approvedLANEndpoint: String? = nil,
                           runtime: StoryModelRuntimeSettings = .default, model: String = "") throws -> URL {
        let checked = try StoryModelVault.configuration(endpoint: endpoint, model: catalogModel(model, runtime: runtime),
                                                        approvedLANEndpoint: approvedLANEndpoint, runtime: runtime)
        return try modelsURL(for: checked.endpoint, kind: runtime.protocolSettings.kind)
    }

    private static func catalogModel(_ model: String, runtime: StoryModelRuntimeSettings) -> String {
        runtime.protocolSettings.kind == .gemini && !model.isEmpty ? model : "catalog"
    }

    private static func modelsURL(for checked: URL, allowImagePath: Bool = false, kind: StoryModelProtocol = .chat) throws -> URL {
        let value = checked.absoluteString.hasSuffix("/") ? String(checked.absoluteString.dropLast()) : checked.absoluteString
        let suffix: String
        switch kind {
        case .text: suffix = "/completions"
        case .chat: suffix = allowImagePath && value.hasSuffix("/images/generations") ? "/images/generations" : "/chat/completions"
        case .gemini:
            guard let range = value.range(of: "/models/", options: .backwards) else { throw Failure.path }
            suffix = String(value[range.lowerBound...])
        }
        guard value.hasSuffix(suffix), let result = URL(string: String(value.dropLast(suffix.count)) + "/models"),
              result.host == checked.host, result.port == checked.port, result.scheme == checked.scheme else { throw Failure.path }
        return result
    }

    static func parse(_ bytes: Data) throws -> [String] {
        struct Item: Decodable { let id: String }
        struct List: Decodable { let data: [Item] }
        guard bytes.count <= limit, let items = try? JSONDecoder().decode(List.self, from: bytes).data else { throw Failure.format }
        let ids = Set(items.map(\.id).filter { (1...256).contains($0.utf8.count) && $0.rangeOfCharacter(from: CharacterSet.whitespacesAndNewlines.union(.controlCharacters)) == nil })
        guard !ids.isEmpty else { throw Failure.format }
        return ids.sorted()
    }

    static func geminiPage(_ bytes: Data) throws -> (models: [String], next: String?) {
        struct Item: Decodable { let name: String; let supportedGenerationMethods: [String]? }
        struct List: Decodable { let models: [Item]?; let nextPageToken: String? }
        guard bytes.count <= limit, let page = try? JSONDecoder().decode(List.self, from: bytes) else { throw Failure.format }
        let ids = (page.models ?? []).compactMap { item -> String? in
            guard item.name.hasPrefix("models/"), item.supportedGenerationMethods?.contains("generateContent") != false else { return nil }
            let id = String(item.name.dropFirst("models/".count))
            guard StoryModelVault.validGeminiModel(id) else { return nil }
            return id
        }
        return (ids, page.nextPageToken?.isEmpty == false ? page.nextPageToken : nil)
    }

    static func pageRequest(_ original: URLRequest, token: String) throws -> URLRequest {
        guard let base = original.url, var parts = URLComponents(url: base, resolvingAgainstBaseURL: false),
              base.scheme == "https", base.query == nil, base.path.hasSuffix("/models") else { throw Failure.path }
        parts.queryItems = [URLQueryItem(name: "pageToken", value: token)]
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url, url.scheme == base.scheme, url.host == base.host,
              url.port == base.port, url.path == base.path else { throw Failure.path }
        var request = original
        request.url = url
        return request
    }

    static func request(endpoint: String, apiKey: String, approvedLANEndpoint: String?,
                        read: () throws -> StoryModelVault.Record?) throws -> URLRequest {
        try request(endpoint: endpoint, apiKey: apiKey, approvedLANEndpoint: approvedLANEndpoint, preferImageVaultKey: false, read: read)
    }

    static func request(endpoint: String, apiKey: String, approvedLANEndpoint: String?, preferImageVaultKey: Bool = false,
                        preferSummaryVaultKey: Bool = false, preferOnboardingVaultKey: Bool = false,
                        reuseSummaryKey: Bool = false, reuseChatKey: Bool = false,
                        runtime: StoryModelRuntimeSettings = .default, model: String = "",
                        imageKey: (URL) throws -> String? = StoryImageModelVault.existingKey(sameOriginAs:),
                        read: () throws -> StoryModelVault.Record?) throws -> URLRequest {
        let kind = runtime.protocolSettings.kind
        guard !preferImageVaultKey || kind == .chat else { throw Failure.path }
        let chat = try StoryModelVault.configuration(endpoint: endpoint, model: catalogModel(model, runtime: runtime),
                                                      approvedLANEndpoint: approvedLANEndpoint, runtime: runtime).endpoint
        let target = try modelsURL(for: chat, allowImagePath: preferImageVaultKey, kind: kind)
        var key = apiKey
        if key.isEmpty {
            if preferImageVaultKey {
                if let image = try imageKey(chat), !image.isEmpty { key = image }
                else if let record = try read(), (record.runtime ?? .default).protocolSettings.kind == .chat,
                        StoryImageModelVault.sameOrigin(record.endpoint, chat.absoluteString) {
                    _ = try record.validated()
                    key = record.apiKey
                }
            } else if preferOnboardingVaultKey {
                key = try StoryModelVault.onboardingKey(sameOriginAs: chat.absoluteString, reuseSummaryKey: reuseSummaryKey,
                                                       reuseChatKey: reuseChatKey, exactKind: kind, readChat: read) ?? ""
            } else if preferSummaryVaultKey {
                key = try StoryModelVault.summaryKey(sameOriginAs: chat.absoluteString, reuseChatKey: reuseChatKey, exactKind: kind, readChat: read) ?? ""
            } else {
                if let saved = try read(), (saved.runtime ?? .default).protocolSettings.kind == kind {
                    key = try StoryModelVault.existingKey(endpoint: chat.absoluteString, record: saved) ?? ""
                }
            }
        }
        if !key.isEmpty { try StoryModelVault.validateKey(key) }
        var request = StoryModelSessionPolicy.request(to: target, key: key, kind: kind)
        request.httpMethod = "GET"
        request.timeoutInterval = 25
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    public static func fetch(endpoint: String, apiKey: String, approvedLANEndpoint: String? = nil,
                             preferImageVaultKey: Bool = false, preferSummaryVaultKey: Bool = false,
                             preferOnboardingVaultKey: Bool = false, reuseSummaryKey: Bool = false, reuseChatKey: Bool = false,
                             runtime: StoryModelRuntimeSettings = .default, model: String = "") async throws -> [String] {
        try Task.checkCancellation()
        let request = try Self.request(endpoint: endpoint, apiKey: apiKey, approvedLANEndpoint: approvedLANEndpoint,
                                       preferImageVaultKey: preferImageVaultKey, preferSummaryVaultKey: preferSummaryVaultKey,
                                       preferOnboardingVaultKey: preferOnboardingVaultKey, reuseSummaryKey: reuseSummaryKey,
                                       reuseChatKey: reuseChatKey, runtime: runtime, model: model, read: StoryModelVault.read)
        do {
            return try await StoryModelSessionPolicy.withDeadline(seconds: request.timeoutInterval) {
                if runtime.protocolSettings.kind != .gemini { return try parse(await fetchPage(request)) }
                var current = request
                var tokens = Set<String>()
                var models = Set<String>()
                while true {
                    let page = try geminiPage(await fetchPage(current))
                    models.formUnion(page.models)
                    guard let token = page.next else { break }
                    guard tokens.insert(token).inserted else { throw Failure.format }
                    current = try pageRequest(request, token: token)
                }
                guard !models.isEmpty else { throw Failure.format }
                return models.sorted()
            }
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            if let failure = error as? Failure { throw failure }
            throw StoryModelConnectionError(error)
        }
    }

    private static func fetchPage(_ request: URLRequest) async throws -> Data {
        try Task.checkCancellation()
        let (bytes, response) = try await StoryModelSessionPolicy.bytes(for: request)
        let task = bytes.task
        defer { task.cancel() }
        return try await withTaskCancellationHandler {
            guard let http = response as? HTTPURLResponse else { throw Failure.format }
            guard http.statusCode == 200 else { throw Failure.status(http.statusCode) }
            guard response.expectedContentLength <= Int64(limit) else { throw Failure.format }
            var result = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                guard result.count < limit else { throw Failure.format }
                result.append(byte)
            }
            try Task.checkCancellation()
            return result
        } onCancel: { task.cancel() }
    }
}
