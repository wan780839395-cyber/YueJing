import Foundation

final class StoryModelSessionPolicy: NSObject, URLSessionTaskDelegate {
    static func settings(for target: URL) -> URLSessionConfiguration {
        let settings = URLSessionConfiguration.ephemeral
        settings.httpCookieStorage = nil
        settings.httpShouldSetCookies = false
        settings.urlCache = nil
        settings.requestCachePolicy = .reloadIgnoringLocalCacheData
        settings.urlCredentialStorage = nil
        if target.scheme == "http" {
            // Non-nil per-session CFNetwork proxy settings instead of system defaults.
            settings.connectionProxyDictionary = ["HTTPEnable": false, "HTTPSEnable": false, "SOCKSEnable": false,
                                                  "ProxyAutoConfigEnable": false, "ProxyAutoDiscoveryEnable": false]
        }
        return settings
    }

    static func request(to target: URL, key: String) -> URLRequest {
        var request = URLRequest(url: target)
        request.httpShouldHandleCookies = false
        if !key.isEmpty { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        return request
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? { nil }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        // Use the OS trust policy, but never resubmit using another HTTP credential.
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            return (.performDefaultHandling, nil)
        }
        return (.rejectProtectionSpace, nil)
    }
}

// Classify only system error codes. Never surface the failing URL, userInfo or server body.
enum StoryModelConnectionError: LocalizedError {
    case ats, tls, dns, timeout, unreachable

    init(_ error: Error) {
        let ns = error as NSError
        guard ns.domain == NSURLErrorDomain else { self = .unreachable; return }
        switch URLError.Code(rawValue: ns.code) {
        case .appTransportSecurityRequiresSecureConnection: self = .ats
        case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
             .clientCertificateRejected, .clientCertificateRequired: self = .tls
        case .cannotFindHost, .dnsLookupFailed: self = .dns
        case .timedOut: self = .timeout
        default: self = .unreachable
        }
    }

    var errorDescription: String? {
        switch self {
        case .ats: return "系统 ATS 拒绝此连接，请使用受信任的 HTTPS 接口。"
        case .tls: return "TLS 握手或证书验证失败，请检查服务端证书及系统信任。"
        case .dns: return "无法解析主机名，请检查地址与 DNS。"
        case .timeout: return "连接或响应超时，未自动重发。"
        case .unreachable: return "无法连接服务或连接已中断，请检查网络、地址和端口；未自动重发。"
        }
    }
}

public enum StoryModelTransport {
    public typealias Fetch = @Sendable (StoryModelConfiguration, Data) async throws -> String

    static func request(configuration: StoryModelConfiguration, body: Data, record: StoryModelVault.Record?,
                        requireDirectApproval: Bool = false) throws -> URLRequest {
        let key = try StoryModelVault.credential(for: configuration, record: record, requireDirectApproval: requireDirectApproval)
        var request = StoryModelSessionPolicy.request(to: configuration.endpoint, key: key)
        request.httpMethod = "POST"
        request.timeoutInterval = max(5, configuration.runtime.firstTokenTimeoutSeconds)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream, application/json", forHTTPHeaderField: "Accept")
        request.httpBody = body
        return request
    }

    /// Re-read authorization for the frozen preview, never from the draft itself.
    static func complete(configuration: StoryModelConfiguration, body: Data, requireDirectApproval: Bool = false,
                         tools: [StoryBoundTool] = [], onPartial: @escaping @Sendable (String) async -> Void) async throws -> String {
        try await conversation(body: body, tools: tools) { next in
            try await exchange(configuration: configuration, body: next, requireDirectApproval: requireDirectApproval,
                               allowsTools: !tools.isEmpty, onPartial: onPartial)
        }
    }

    /// The initial frozen request is sent unchanged. Each continuation re-enters the same vault-bound transport.
    static func conversation(body: Data, tools: [StoryBoundTool],
                             send: (Data) async throws -> StoryModelReply) async throws -> String {
        var next = body
        for round in 0...4 {
            try Task.checkCancellation()
            let reply = try await send(next)
            try Task.checkCancellation()
            if reply.calls.isEmpty { return reply.text }
            guard round < 4 else { throw StoryModelTransportError.toolRoundLimit }
            guard var payload = try JSONSerialization.jsonObject(with: next) as? [String: Any],
                  var messages = payload["messages"] as? [[String: Any]], payload["tool_choice"] as? String != "none"
            else { throw StoryModelTransportError.unsupportedTools }
            let forced = (payload["tool_choice"] as? [String: Any])?["function"] as? [String: String]
            let work = try reply.calls.map { call -> (StoryBoundTool, Data) in
                let arguments = Data(call.arguments.utf8)
                guard let tool = tools.first(where: { $0.name == call.name }), forced == nil || forced?["name"] == call.name
                else { throw StoryModelTransportError.unsupportedTools }
                guard (try? JSONSerialization.jsonObject(with: arguments)) is [String: Any] else { throw StoryModelTransportError.malformed }
                return (tool, arguments)
            }
            messages.append(["role": "assistant", "content": reply.text, "tool_calls": reply.calls.map {
                ["id": $0.id, "type": "function", "function": ["name": $0.name, "arguments": $0.arguments]] as [String: Any]
            }])
            for (call, (tool, args)) in zip(reply.calls, work) {
                try Task.checkCancellation()
                let output = try await tool.handle(args)
                guard output.utf8.count <= StoryBuffer.maxBytes else { throw StoryGenerationError.budget }
                messages.append(["role": "tool", "tool_call_id": call.id, "content": output])
            }
            payload["messages"] = messages
            payload["tool_choice"] = "auto" // A forced first call must still allow a final text response.
            next = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
            guard next.count <= StoryBuffer.maxBytes else { throw StoryGenerationError.budget }
        }
        throw StoryModelTransportError.toolRoundLimit
    }

    private static func exchange(configuration: StoryModelConfiguration, body: Data, requireDirectApproval: Bool,
                                 allowsTools: Bool, onPartial: @escaping @Sendable (String) async -> Void) async throws -> StoryModelReply {
        try Task.checkCancellation()
        let request = try Self.request(configuration: configuration, body: body, record: StoryModelVault.read(), requireDirectApproval: requireDirectApproval)
        let settings = StoryModelSessionPolicy.settings(for: configuration.endpoint)
        settings.timeoutIntervalForRequest = max(5, configuration.runtime.firstTokenTimeoutSeconds)
        settings.timeoutIntervalForResource = max(10, configuration.runtime.totalTimeoutSeconds)
        let session = URLSession(configuration: settings, delegate: StoryModelSessionPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            try Task.checkCancellation()
            // The native async request handles cancellation while awaiting headers. Once it
            // returns, explicitly cancel its task even if the byte reader/callback is suspended.
            let (bytes, response) = try await session.bytes(for: request)
            let task = bytes.task
            return try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await receiveReply(bytes, response: response, allowsTools: allowsTools, onPartial: onPartial)
            } onCancel: { task.cancel() }
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            if let safe = error as? StoryModelTransportError { throw safe }
            throw StoryModelConnectionError(error)
        }
    }

    static func receiveReply<Bytes: AsyncSequence>(_ bytes: Bytes, response: URLResponse, allowsTools: Bool,
                                                   onPartial: @Sendable (String) async -> Void) async throws -> StoryModelReply where Bytes.Element == UInt8 {
        if allowsTools, let http = response as? HTTPURLResponse, [400, 404, 415, 422, 500, 501].contains(http.statusCode) {
            var diagnostic = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                diagnostic.append(byte)
                if diagnostic.count == 16 * 1024 { break }
            }
            if StoryModelTransportError.rejectsTools(diagnostic) { throw StoryModelTransportError.toolCallingUnsupported }
            throw StoryModelTransportError.http(http.statusCode)
        }
        return try await parse(bytes, format: responseFormat(response), allowsTools: allowsTools, onPartial: onPartial)
    }

    static func responseFormat(_ response: URLResponse) throws -> StoryModelSSEParser.Format {
        guard let http = response as? HTTPURLResponse else { throw StoryModelTransportError.unsupportedResponse }
        guard (200..<300).contains(http.statusCode) else { throw StoryModelTransportError.http(http.statusCode) }
        guard http.statusCode != 206 else { throw StoryModelTransportError.truncated }
        guard response.expectedContentLength <= Int64(StoryModelSSEParser.maxBytes) else {
            throw StoryModelTransportError.responseTooLarge
        }
        switch http.mimeType?.lowercased() {
        case "text/event-stream": return .stream
        case "application/json": return .json
        default: throw StoryModelTransportError.unsupportedResponse
        }
    }

    static func receive<Bytes: AsyncSequence>(_ bytes: Bytes, format: StoryModelSSEParser.Format,
                                              onPartial: @Sendable (String) async -> Void) async throws -> String
        where Bytes.Element == UInt8 {
        try await parse(bytes, format: format, allowsTools: false, onPartial: onPartial).text
    }

    private static func parse<Bytes: AsyncSequence>(_ bytes: Bytes, format: StoryModelSSEParser.Format, allowsTools: Bool,
                                                   onPartial: @Sendable (String) async -> Void) async throws -> StoryModelReply where Bytes.Element == UInt8 {
        var parser = StoryModelSSEParser(format: format, allowsTools: allowsTools)
        var nextPreview = ContinuousClock.now
        var pending = false
        for try await byte in bytes {
            try Task.checkCancellation()
            if try parser.feed(byte) {
                pending = true
                let now = ContinuousClock.now
                if now >= nextPreview {
                    await onPartial(parser.text)
                    pending = false
                    nextPreview = now.advanced(by: .milliseconds(100))
                }
            }
            if parser.done { break }
        }
        try Task.checkCancellation()
        let result = try parser.finishReply()
        if (pending || format == .json) && result.calls.isEmpty { await onPartial(result.text) }
        try Task.checkCancellation()
        return result
    }
}
