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

enum StoryModelTransport {
    static func request(configuration: StoryModelConfiguration, body: Data, record: StoryModelVault.Record?,
                        requireDirectApproval: Bool = false) throws -> URLRequest {
        let key = try StoryModelVault.credential(for: configuration, record: record, requireDirectApproval: requireDirectApproval)
        var request = StoryModelSessionPolicy.request(to: configuration.endpoint, key: key)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream, application/json", forHTTPHeaderField: "Accept")
        request.httpBody = body
        return request
    }

    /// Re-read authorization for the frozen preview, never from the draft itself.
    static func complete(configuration: StoryModelConfiguration, body: Data, requireDirectApproval: Bool = false,
                         onPartial: @escaping @Sendable (String) async -> Void) async throws -> String {
        try Task.checkCancellation()
        let request = try Self.request(configuration: configuration, body: body, record: StoryModelVault.read(), requireDirectApproval: requireDirectApproval)
        let settings = StoryModelSessionPolicy.settings(for: configuration.endpoint)
        settings.timeoutIntervalForRequest = 45
        settings.timeoutIntervalForResource = 120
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
                let format = try responseFormat(response)
                return try await receive(bytes, format: format, onPartial: onPartial)
            } onCancel: { task.cancel() }
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            if let safe = error as? StoryModelTransportError { throw safe }
            throw StoryModelConnectionError(error)
        }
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
        var parser = StoryModelSSEParser(format: format)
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
        let result = try parser.finish()
        if pending || format == .json { await onPartial(result) }
        try Task.checkCancellation()
        return result
    }
}
