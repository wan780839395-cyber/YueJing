import Foundation

public struct StoryEndpointHealthReport: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable { case chat, image }
    public enum Status: String, Equatable, Sendable { case ok, warning, failed }
    public enum SuggestedAction: Equatable, Sendable {
        case none, switchImageToChatEndpoint, switchImageToStandardEndpoint, reuseChatKey, approveHTTP
        case useModelSuggestion(String)
    }
    public let kind: Kind
    public let status: Status
    public let latencyMs: Int?
    public let headline: String
    public let detail: String
    public let matchedModelInCatalog: Bool?
    public let suggestedModelName: String?
    public let suggestedAction: SuggestedAction
}

public enum StoryModelHealthChecker: Sendable {
    public static func checkChat(endpoint: String, model: String, apiKey: String, approvedLANEndpoint: String?,
                                 runtime: StoryModelRuntimeSettings = .default) async throws -> StoryEndpointHealthReport {
        try await check(.chat, endpoint: endpoint, model: model, approvedLANEndpoint: approvedLANEndpoint, runtime: runtime) { target in
            try await StoryModelCatalog.fetch(endpoint: target, apiKey: apiKey, approvedLANEndpoint: approvedLANEndpoint,
                                              runtime: runtime, model: model)
        }
    }

    public static func checkSummary(endpoint: String, model: String, apiKey: String, approvedLANEndpoint: String?,
                                    reuseChatKey: Bool = false, runtime: StoryModelRuntimeSettings = .default) async throws -> StoryEndpointHealthReport {
        try await check(.chat, endpoint: endpoint, model: model, approvedLANEndpoint: approvedLANEndpoint, runtime: runtime) { target in
            try await StoryModelCatalog.fetch(endpoint: target, apiKey: apiKey, approvedLANEndpoint: approvedLANEndpoint,
                                              preferSummaryVaultKey: true, reuseChatKey: reuseChatKey, runtime: runtime, model: model)
        }
    }

    public static func checkOnboarding(endpoint: String, model: String, apiKey: String, approvedLANEndpoint: String?,
                                       reuseSummaryKey: Bool = false, reuseChatKey: Bool = false,
                                       runtime: StoryModelRuntimeSettings = .default) async throws -> StoryEndpointHealthReport {
        try await check(.chat, endpoint: endpoint, model: model, approvedLANEndpoint: approvedLANEndpoint, runtime: runtime) { target in
            try await StoryModelCatalog.fetch(endpoint: target, apiKey: apiKey, approvedLANEndpoint: approvedLANEndpoint,
                                              preferOnboardingVaultKey: true, reuseSummaryKey: reuseSummaryKey, reuseChatKey: reuseChatKey,
                                              runtime: runtime, model: model)
        }
    }

    public static func checkImage(endpoint: String, model: String, apiKey: String, approvedLANEndpoint: String?,
                                  runMinimalGenerationProbe: Bool = false) async throws -> StoryEndpointHealthReport {
        let probe: Probe? = runMinimalGenerationProbe ? { @Sendable config in
            try await StoryImageGenerator.probe(config, apiKey: apiKey, approval: approvedLANEndpoint)
        } : nil
        return try await check(.image, endpoint: endpoint, model: model, approvedLANEndpoint: approvedLANEndpoint,
                               probeFetch: probe) { target in
            try await StoryModelCatalog.fetch(endpoint: target, apiKey: apiKey, approvedLANEndpoint: approvedLANEndpoint,
                                              preferImageVaultKey: true)
        }
    }

    typealias Probe = @Sendable (StoryImageModelConfiguration) async throws -> Void
    typealias Report = StoryEndpointHealthReport

    // Inject operations rather than sessions: a test transport never receives a key or request body.
    static func check(_ kind: Report.Kind, endpoint: String, model: String, approvedLANEndpoint: String?,
                      runtime: StoryModelRuntimeSettings = .default,
                      probeFetch: Probe? = nil, canReuseChatKey: (String) -> Bool = {
                          !StoryImageModelVault.hasSavedKey() && StoryModelVault.hasSavedKey(sameOriginAs: $0)
                      }, catalogFetch: (String) async throws -> [String]) async throws -> Report {
        try Task.checkCancellation()
        var start: UInt64?
        func report(_ status: Report.Status, _ headline: String, _ detail: String,
                    _ action: Report.SuggestedAction = .none, matched: Bool? = nil) -> Report {
            let latency = start.map { Int((DispatchTime.now().uptimeNanoseconds - $0) / 1_000_000) }
            let suggestion: String?
            if case .useModelSuggestion(let name) = action { suggestion = name } else { suggestion = nil }
            return .init(kind: kind, status: status, latencyMs: latency, headline: headline, detail: detail,
                         matchedModelInCatalog: matched, suggestedModelName: suggestion, suggestedAction: action)
        }
        let normalized = kind == .image ? StoryImageModelVault.normalizedEndpoint(endpoint)
            : StoryModelVault.normalizedEndpoint(endpoint, kind: runtime.protocolSettings.kind,
                                                 model: model.isEmpty ? "catalog" : model, streamEnabled: runtime.streamEnabled)
        guard let target = normalized, let url = URL(string: target) else {
            return report(.failed, "地址无效", "请检查服务商的接口地址。")
        }
        if url.scheme?.lowercased() == "http", approvedLANEndpoint?.utf8.elementsEqual(target.utf8) != true {
            return report(.warning, "需要批准明文 HTTP", "尚未发送请求。请确认此完整地址，或改用 HTTPS。", .approveHTTP)
        }
        func mismatch(chatRequired: Bool, matched: Bool? = nil) -> Report {
            report(.warning, "生图模型与端点协议不匹配", chatRequired ? "请尝试使用 /v1/chat/completions。" : "请尝试使用 /v1/images/generations。",
                   chatRequired ? .switchImageToChatEndpoint : .switchImageToStandardEndpoint, matched: matched)
        }
        func authFailure() -> Report {
            let reuse = kind == .image && canReuseChatKey(target)
            return report(.failed, "服务拒绝授权", reuse ? "请检查密钥与权限；也可选择复用同源主模型密钥。" : "请检查密钥及其模型访问权限。",
                          reuse ? .reuseChatKey : .none)
        }
        do {
            if let probeFetch {
                guard !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return report(.failed, "未填写模型名", "请先填写试画使用的生图模型。")
                }
                start = DispatchTime.now().uptimeNanoseconds
                try await probeFetch(.init(endpoint: url, model: model))
                try Task.checkCancellation()
                return report(.ok, "试画成功", "服务已返回图像，未更改已保存的配置。")
            }
            start = DispatchTime.now().uptimeNanoseconds
            let models = try await catalogFetch(target)
            try Task.checkCancellation()
            let scope = kind == .chat ? "本次只查询模型目录，尚未验证生成、流式或工具调用。" : ""
            guard !model.isEmpty else { return report(.ok, "连通成功", "模型列表包含 \(models.count) 项。" + scope) }
            let exact = models.contains(model)
            if !exact, let best = suggestion(for: model, in: models) {
                return report(.warning, "发现相近的模型名", "输入的名称不在列表中，可采用建议的注册名称。", .useModelSuggestion(best), matched: false)
            }
            if kind == .image {
                let name = model.lowercased()
                if url.path.hasSuffix("/images/generations"), (name.hasPrefix("gemini-") && name.contains("-image")) || name.hasPrefix("nano-banana") {
                    return mismatch(chatRequired: true, matched: exact)
                }
                if url.path.hasSuffix("/chat/completions"), ["gpt-image-", "grok-imagine-", "dall-e-"].contains(where: name.hasPrefix) {
                    return mismatch(chatRequired: false, matched: exact)
                }
                if exact, name.hasPrefix("gpt-image-"), url.path.hasSuffix("/images/generations") {
                    return report(.ok, "连通成功", "模型列表中有此模型；本次未生图。如需验证网关是否转发 /v1/images/generations，请点「试画测试」。", matched: true)
                }
            }
            return exact ? report(.ok, "连通成功", "在模型列表中找到完全匹配的名称。" + scope, matched: true)
                         : report(.warning, "未找到此模型名", "模型列表可访问，请核对填写的模型名。" + scope, matched: false)
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            switch error {
            case StoryModelCatalog.Failure.status(401), StoryModelCatalog.Failure.status(403),
                 StoryModelTransportError.http(401), StoryModelTransportError.http(403): return authFailure()
            case StoryModelCatalog.Failure.status(404):
                return report(.warning, "接口可访问", "接口可访问，但服务端未提供 /models 列表（HTTP 404），可正常保存并手动填写模型名。")
            case StoryImageGenerator.ProbeMismatch.chatRequired: return mismatch(chatRequired: true)
            case StoryImageGenerator.ProbeMismatch.standardRequired: return mismatch(chatRequired: false)
            case let failure as StoryModelVaultError: return report(.failed, "配置不可用", failure.localizedDescription)
            case let failure as StoryModelCatalog.Failure: return report(.failed, "读取模型列表失败", failure.localizedDescription)
            case StoryImageGenerator.ProbeDownloadError.notFound:
                return report(.failed, "图像下载失败（HTTP 404）", "生图接口已响应，但返回的图像文件不可用。")
            case StoryModelTransportError.http(404) where kind == .image && probeFetch != nil && url.path.hasSuffix("/images/generations"):
                return report(.failed, "标准生图路径未开放（HTTP 404）", "当前域名或反向代理的 /v1/images/generations 路径返回 404。请求可能被网关或 Cloudflare 路径规则拦截，未到达反代后端。请检查反向代理或 Cloudflare Tunnel 是否转发 /v1/images/*（或根路径 *），或在同机局域网直连测试。")
            case StoryModelTransportError.http(let code): return report(.failed, "试画失败", "服务返回 HTTP \(code)。")
            case is StoryModelTransportError: return report(.failed, "试画失败", "未收到可读取的图像。")
            default:
                let safe = error as? StoryModelConnectionError ?? StoryModelConnectionError(error)
                return report(.failed, "连接失败", safe.localizedDescription)
            }
        }
    }

    private static func suggestion(for model: String, in names: [String]) -> String? {
        func tokens(_ value: String) -> Set<Substring> {
            Set(value.lowercased().split(whereSeparator: { "-_.".contains($0) }))
        }
        let input = tokens(model)
        guard !input.isEmpty else { return nil }
        var best: String?, score = 0.0
        for name in names {
            let candidate = tokens(name)
            let similarity = Double(input.intersection(candidate).count) / Double(input.union(candidate).count)
            if similarity >= 0.75, similarity > score || (similarity == score && name < (best ?? name)) {
                score = similarity; best = name
            }
        }
        return best
    }
}
