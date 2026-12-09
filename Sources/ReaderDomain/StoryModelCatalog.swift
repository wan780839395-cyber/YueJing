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

    public static func url(endpoint: String, approvedLANEndpoint: String? = nil) throws -> URL {
        let checked = try StoryModelVault.configuration(endpoint: endpoint, model: "catalog", approvedLANEndpoint: approvedLANEndpoint)
        return try modelsURL(for: checked.endpoint)
    }

    private static func modelsURL(for checked: URL, allowImagePath: Bool = false) throws -> URL {
        let value = checked.absoluteString.hasSuffix("/") ? String(checked.absoluteString.dropLast()) : checked.absoluteString
        let suffix = allowImagePath && value.hasSuffix("/images/generations") ? "/images/generations" : "/chat/completions"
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

    static func request(endpoint: String, apiKey: String, approvedLANEndpoint: String?,
                        read: () throws -> StoryModelVault.Record?) throws -> URLRequest {
        try request(endpoint: endpoint, apiKey: apiKey, approvedLANEndpoint: approvedLANEndpoint, preferImageVaultKey: false, read: read)
    }

    static func request(endpoint: String, apiKey: String, approvedLANEndpoint: String?, preferImageVaultKey: Bool = false,
                        preferSummaryVaultKey: Bool = false, preferOnboardingVaultKey: Bool = false,
                        reuseSummaryKey: Bool = false, reuseChatKey: Bool = false,
                        imageKey: (URL) throws -> String? = StoryImageModelVault.existingKey(sameOriginAs:),
                        read: () throws -> StoryModelVault.Record?) throws -> URLRequest {
        let chat = try StoryModelVault.configuration(endpoint: endpoint, model: "catalog", approvedLANEndpoint: approvedLANEndpoint).endpoint
        let target = try modelsURL(for: chat, allowImagePath: preferImageVaultKey)
        var key = apiKey
        if key.isEmpty {
            if preferImageVaultKey {
                if let image = try imageKey(chat), !image.isEmpty { key = image }
                else if let record = try read(), StoryImageModelVault.sameOrigin(record.endpoint, chat.absoluteString) {
                    _ = try record.validated()
                    key = record.apiKey
                }
            } else if preferOnboardingVaultKey {
                key = try StoryModelVault.onboardingKey(sameOriginAs: chat.absoluteString, reuseSummaryKey: reuseSummaryKey,
                                                       reuseChatKey: reuseChatKey, readChat: read) ?? ""
            } else if preferSummaryVaultKey {
                key = try StoryModelVault.summaryKey(sameOriginAs: chat.absoluteString, reuseChatKey: reuseChatKey, readChat: read) ?? ""
            } else {
                key = try StoryModelVault.existingKey(endpoint: chat.absoluteString, record: read()) ?? ""
            }
        }
        if !key.isEmpty { try StoryModelVault.validateKey(key) }
        var request = StoryModelSessionPolicy.request(to: target, key: key)
        request.httpMethod = "GET"
        request.timeoutInterval = 25
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    public static func fetch(endpoint: String, apiKey: String, approvedLANEndpoint: String? = nil,
                             preferImageVaultKey: Bool = false, preferSummaryVaultKey: Bool = false,
                             preferOnboardingVaultKey: Bool = false, reuseSummaryKey: Bool = false, reuseChatKey: Bool = false) async throws -> [String] {
        try Task.checkCancellation()
        let request = try Self.request(endpoint: endpoint, apiKey: apiKey, approvedLANEndpoint: approvedLANEndpoint,
                                       preferImageVaultKey: preferImageVaultKey, preferSummaryVaultKey: preferSummaryVaultKey,
                                       preferOnboardingVaultKey: preferOnboardingVaultKey, reuseSummaryKey: reuseSummaryKey,
                                       reuseChatKey: reuseChatKey, read: StoryModelVault.read)
        do {
            return try await StoryModelSessionPolicy.withDeadline(seconds: request.timeoutInterval) {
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
                    return try parse(result)
                } onCancel: { task.cancel() }
            }
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            if let failure = error as? Failure { throw failure }
            throw StoryModelConnectionError(error)
        }
    }
}
