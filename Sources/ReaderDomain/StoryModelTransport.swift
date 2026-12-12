import Foundation
import Security

// No response is not proof that a billable POST was never sent.
private final class StoryHandshakeEvidence: StoryModelSessionPolicy, @unchecked Sendable {
    private let lock = NSLock()
    private var unsent = false
    var confirmedUnsent: Bool { lock.withLock { unsent } }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        let transactions = metrics.transactionMetrics
        let preflight = !transactions.isEmpty && transactions.allSatisfy {
            $0.secureConnectionStartDate != nil && $0.secureConnectionEndDate == nil && $0.requestStartDate == nil &&
            $0.response == nil && $0.countOfRequestHeaderBytesSent == 0 && $0.countOfRequestBodyBytesSent == 0
        }
        lock.withLock { unsent = preflight }
    }
}

private final class StoryFirstOutput: @unchecked Sendable {
    private let lock = NSLock()
    private var started = false
    func mark() { lock.withLock { started = true } }
    var pending: Bool { lock.withLock { !started } }
}

class StoryModelSessionPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private static func makeSession(for target: URL, timeout: TimeInterval = 180) -> URLSession {
        URLSession(configuration: settings(for: target, timeout: timeout), delegate: StoryModelSessionPolicy(), delegateQueue: nil)
    }
    static let sharedHTTPSSession = makeSession(for: URL(string: "https://localhost")!)
    static let sharedHTTPSession = makeSession(for: URL(string: "http://localhost")!)

    /// Only establishment can retry, never status checks, body iteration or parsing.
    static func bytes(for request: URLRequest) async throws -> (URLSession.AsyncBytes, URLResponse) {
        guard let target = request.url else { throw URLError(.badURL) }
        let https = target.scheme?.lowercased() == "https"
        let extended = request.timeoutInterval > 180
        let session = extended ? makeSession(for: target, timeout: request.timeoutInterval) : (https ? sharedHTTPSSession : sharedHTTPSession)
        defer { if extended { session.finishTasksAndInvalidate() } }
        let evidence = StoryHandshakeEvidence()
        return try await retryOpeningHandshake(https: https, safeToReplay: { request.httpMethod == "GET" || evidence.confirmedUnsent }) {
            try await session.bytes(for: request, delegate: evidence)
        } retry: {
            let fresh = makeSession(for: target, timeout: request.timeoutInterval)
            defer { fresh.finishTasksAndInvalidate() }
            return try await fresh.bytes(for: request)
        }
    }

    static func retryOpeningHandshake<T>(https: Bool, safeToReplay: () -> Bool,
                                         open: () async throws -> T, retry: () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        do { return try await open() } catch {
            guard https, StoryModelConnectionError(error) == .tlsHandshake, safeToReplay() else { throw error }
            try await Task.sleep(for: .milliseconds(350))
            try Task.checkCancellation()
            return try await retry()
        }
    }

    static func withDeadline<T: Sendable>(seconds: Double, operation: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw URLError(.timedOut)
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw CancellationError() }
            return first
        }
    }

    static func settings(for target: URL, timeout: TimeInterval = 180) -> URLSessionConfiguration {
        let settings = URLSessionConfiguration.ephemeral
        settings.httpCookieStorage = nil
        settings.httpShouldSetCookies = false
        settings.urlCache = nil
        settings.requestCachePolicy = .reloadIgnoringLocalCacheData
        settings.urlCredentialStorage = nil
        settings.tlsMinimumSupportedProtocolVersion = .TLSv12
        settings.timeoutIntervalForRequest = max(180, timeout)
        // Absolute timeouts are applied per operation, including to long user-configured generations.
        settings.timeoutIntervalForResource = TimeInterval(Int32.max)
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
        if target.scheme?.lowercased() == "https" { request.assumesHTTP3Capable = false }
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
enum StoryModelConnectionError: LocalizedError, Equatable {
    case ats, tlsHandshake, tlsCertificate, dns, timeout, connectionLost, unreachable

    init(_ error: Error) {
        let ns = error as NSError
        guard ns.domain == NSURLErrorDomain else { self = .unreachable; return }
        switch URLError.Code(rawValue: ns.code) {
        case .appTransportSecurityRequiresSecureConnection: self = .ats
        case .secureConnectionFailed:
            // A wrapped trust failure is not a transient handshake interruption.
            var cause = ns.userInfo[NSUnderlyingErrorKey] as? NSError
            var seen = Set<ObjectIdentifier>()
            while let current = cause, seen.insert(ObjectIdentifier(current)).inserted {
                if current.domain == NSURLErrorDomain, Self.isCertificateCode(current.code) { self = .tlsCertificate; return }
                cause = current.userInfo[NSUnderlyingErrorKey] as? NSError
            }
            self = .tlsHandshake
        case .serverCertificateHasBadDate, .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
             .clientCertificateRejected, .clientCertificateRequired: self = .tlsCertificate
        case .cannotFindHost, .dnsLookupFailed: self = .dns
        case .timedOut: self = .timeout
        case .networkConnectionLost, .badServerResponse, .zeroByteResource,
             .cannotDecodeRawData, .cannotDecodeContentData, .cannotParseResponse:
            self = .connectionLost
        default: self = .unreachable
        }
    }

    private static func isCertificateCode(_ code: Int) -> Bool {
        switch URLError.Code(rawValue: code) {
        case .serverCertificateHasBadDate, .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid, .clientCertificateRejected, .clientCertificateRequired: return true
        default: return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .ats: return "系统 ATS 拒绝此连接，请使用受信任的 HTTPS 接口。"
        case .tlsHandshake: return "TLS 握手中断，可能由网络抖动或代理链路不稳定引起，请稍后重试。"
        case .tlsCertificate: return "服务端证书校验未通过，请检查服务端 HTTPS 证书及系统时间/信任设置。"
        case .dns: return "无法解析主机名，请检查地址与 DNS。"
        case .timeout: return "连接或响应超时，未自动重发。"
        case .connectionLost: return "连接中途断开或响应异常，未收到完整可用的回复；未自动重发。"
        case .unreachable: return "无法连接服务，请检查网络、地址和端口；未自动重发。"
        }
    }
}

/// Recognize a complete SSE data line across arbitrary URLSession or WebKit chunk boundaries.
struct StorySSEDoneLine {
    private static let prefix = Array("data:".utf8)
    private static let terminal = Array("[DONE]".utf8)
    private var cursor = 0

    mutating func feed(_ byte: UInt8) -> Bool {
        let prefix = Self.prefix, terminal = Self.terminal
        if byte == 10 || byte == 13 {
            defer { cursor = 0 }
            return cursor == prefix.count + terminal.count
        }
        guard cursor >= 0 else { return false }
        if cursor < prefix.count {
            cursor = byte == prefix[cursor] ? cursor + 1 : -1
        } else if (cursor == prefix.count || cursor == prefix.count + terminal.count), byte == 32 || byte == 9 {
            return false
        } else {
            let index = cursor - prefix.count
            cursor = index < terminal.count && terminal[index] == byte ? cursor + 1 : -1
        }
        return false
    }
}

private final class StoryToolRoundAccumulator: @unchecked Sendable {
    private let lock = NSLock()
    private var prefix = ""

    func combined(with currentRoundText: String) -> String {
        lock.withLock { prefix + currentRoundText }
    }

    func appendCompletedRound(_ text: String) {
        guard !text.isEmpty else { return }
        lock.withLock { prefix += text }
    }
}

public struct StoryModelTransport: Sendable {
    public typealias Fetch = @Sendable (StoryModelConfiguration, Data) async throws -> String
    let configuration: StoryModelConfiguration
    public let fetch: Fetch

    public init(configuration: StoryModelConfiguration, fetch: @escaping Fetch) {
        self.configuration = configuration
        self.fetch = fetch
    }

    static func direct() throws -> Self {
        guard let configuration = try StoryModelVault.load() else { throw StoryModelVaultError.configurationChanged }
        return .init(configuration: configuration) { config, body in
            try await complete(configuration: config, body: body, requireDirectApproval: true) { _ in }
        }
    }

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

    /// The frozen preview keeps its first-token setting. The actual exchange also considers
    /// the final wire body (including plugin edits); non-streaming replies have no first token.
    static func exchangeRequest(configuration: StoryModelConfiguration, body: Data, record: StoryModelVault.Record?,
                                requireDirectApproval: Bool = false) throws -> URLRequest {
        var outgoing = try request(configuration: configuration, body: body, record: record, requireDirectApproval: requireDirectApproval)
        let payload = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        if payload?["stream"] as? Bool != true {
            outgoing.timeoutInterval = max(outgoing.timeoutInterval, configuration.runtime.totalTimeoutSeconds)
        }
        return outgoing
    }

    /// Re-read authorization for the frozen preview, never from the draft itself.
    public static func complete(
        configuration: StoryModelConfiguration,
        body: Data,
        requireDirectApproval: Bool = false,
        onPartial: @escaping @Sendable (String) async -> Void
    ) async throws -> String {
        try await complete(
            configuration: configuration,
            body: body,
            requireDirectApproval: requireDirectApproval,
            tools: [],
            onPartial: onPartial
        )
    }

    static func complete(configuration: StoryModelConfiguration, body: Data, requireDirectApproval: Bool = false,
                         tools: [StoryBoundTool], completedRounds: Int = 0,
                         onPartial: @escaping @Sendable (String) async -> Void) async throws -> String {
        let accumulator = StoryToolRoundAccumulator()
        return try await conversation(
            body: body,
            tools: tools,
            completedRounds: completedRounds,
            onRoundComplete: { roundText in
                accumulator.appendCompletedRound(roundText)
            }
        ) { next in
            try await exchange(configuration: configuration, body: next, requireDirectApproval: requireDirectApproval,
                               allowsTools: !tools.isEmpty) { roundPartial in
                await onPartial(accumulator.combined(with: roundPartial))
            }
        }
    }

    /// The initial frozen request is sent unchanged. Each continuation re-enters the same vault-bound transport.
    static func conversation(body: Data, tools: [StoryBoundTool],
                             send: (Data) async throws -> StoryModelReply) async throws -> String {
        try await conversation(body: body, tools: tools, onRoundComplete: { _ in }, send: send)
    }

    static func conversation(body: Data, tools: [StoryBoundTool], completedRounds: Int = 0,
                             onRoundComplete: (String) -> Void,
                             send: (Data) async throws -> StoryModelReply) async throws -> String {
        guard (0...4).contains(completedRounds) else { throw StoryModelTransportError.toolRoundLimit }
        var next = body
        var accumulatedText = ""
        for round in completedRounds...4 {
            try Task.checkCancellation()
            let reply = try await send(next)
            try Task.checkCancellation()
            accumulatedText += reply.text
            if reply.calls.isEmpty { return accumulatedText }
            onRoundComplete(reply.text)
            guard round < 4 else { throw StoryModelTransportError.toolRoundLimit }
            next = try await appendToolRoundMessages(body: next, replyText: reply.text, calls: reply.calls, tools: tools)
        }
        throw StoryModelTransportError.toolRoundLimit
    }

    static func appendToolRoundMessages(
        body: Data,
        replyText: String,
        calls: [StoryToolCall],
        tools: [StoryBoundTool]
    ) async throws -> Data {
        guard var payload = try JSONSerialization.jsonObject(with: body) as? [String: Any],
              var messages = payload["messages"] as? [[String: Any]], payload["tool_choice"] as? String != "none"
        else { throw StoryModelTransportError.unsupportedTools }
        let forced = (payload["tool_choice"] as? [String: Any])?["function"] as? [String: String]
        let work = try calls.map { call -> (StoryBoundTool, Data) in
            let arguments = Data(call.arguments.utf8)
            guard let tool = tools.first(where: { $0.name == call.name }), forced == nil || forced?["name"] == call.name
            else { throw StoryModelTransportError.unsupportedTools }
            guard (try? JSONSerialization.jsonObject(with: arguments)) is [String: Any] else { throw StoryModelTransportError.malformed }
            return (tool, arguments)
        }
        messages.append(["role": "assistant", "content": replyText, "tool_calls": calls.map {
            ["id": $0.id, "type": "function", "function": ["name": $0.name, "arguments": $0.arguments]] as [String: Any]
        }])
        for (call, (tool, args)) in zip(calls, work) {
            try Task.checkCancellation()
            let output = try await tool.handle(args)
            guard output.utf8.count <= StoryBuffer.maxBytes else { throw StoryGenerationError.budget }
            messages.append(["role": "tool", "tool_call_id": call.id, "content": output])
        }
        payload["messages"] = messages
        payload["tool_choice"] = "auto" // A forced first call must still allow a final text response.
        let next = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        guard next.count <= StoryBuffer.maxBytes else { throw StoryGenerationError.budget }
        return next
    }

    /// Streams raw upstream HTTP status + SSE/JSON byte chunks for the ST-Host virtual `/api/backends/...` bridge.
    /// Vault credentials are attached strictly inside this native call and are never exposed to WebKit JS.
    public static func streamRawExchange(
        configuration: StoryModelConfiguration,
        body: Data,
        requireDirectApproval: Bool = false,
        terminalGraceSeconds: Double = 4.0,
        onHeaders: @escaping @Sendable (_ statusCode: Int, _ contentType: String) async -> Void,
        onChunk: @escaping @Sendable (Data) async -> Void
    ) async throws {
        try Task.checkCancellation()
        struct VirtualTerminalGraceDone: Error {}
        let request = try Self.exchangeRequest(
            configuration: configuration,
            body: body,
            record: StoryModelVault.readRecord(matching: configuration),
            requireDirectApproval: requireDirectApproval
        )
        let firstOutput = StoryFirstOutput()
        do {
            try await StoryModelSessionPolicy.withDeadline(seconds: max(10, configuration.runtime.totalTimeoutSeconds)) {
                try await withThrowingTaskGroup(of: Bool.self) { group in
                    defer { group.cancelAll() }
                    let (doneSignal, signalCont) = AsyncStream<Void>.makeStream()
                    defer { signalCont.finish() }

                    group.addTask {
                        for await _ in doneSignal {
                            try await Task.sleep(for: .seconds(terminalGraceSeconds))
                            throw VirtualTerminalGraceDone()
                        }
                        return false
                    }
                    group.addTask {
                        try await Task.sleep(for: .seconds(request.timeoutInterval))
                        if firstOutput.pending { throw URLError(.timedOut) }
                        return false
                    }
                    group.addTask {
                        let (bytes, response) = try await StoryModelSessionPolicy.bytes(for: request)
                        let task = bytes.task
                        defer { task.cancel() }
                        try await withTaskCancellationHandler {
                            guard let http = response as? HTTPURLResponse else {
                                throw StoryModelTransportError.unsupportedResponse
                            }
                            let contentType = http.value(forHTTPHeaderField: "Content-Type") ?? (http.mimeType ?? "application/json")
                            let limit = (200..<300).contains(http.statusCode) ? StoryModelSSEParser.maxBytes : (128 * 1024)
                            await onHeaders(http.statusCode, contentType)

                            var total = 0
                            var buffer = Data()
                            var nextFlush = ContinuousClock.now
                            var sawDone = false
                            var line = StorySSEDoneLine()

                            for try await byte in bytes {
                                try Task.checkCancellation()
                                guard total < limit else {
                                    throw StoryModelTransportError.responseTooLarge
                                }
                                if total == 0 { firstOutput.mark() }
                                total += 1
                                buffer.append(byte)

                                if !sawDone, line.feed(byte) {
                                    sawDone = true
                                    signalCont.yield(())
                                }

                                let now = ContinuousClock.now
                                if byte == 10 || buffer.count >= 1024 || now >= nextFlush {
                                    let chunk = buffer
                                    buffer.removeAll(keepingCapacity: true)
                                    nextFlush = now.advanced(by: .milliseconds(45))
                                    await onChunk(chunk)
                                }
                            }
                            if !buffer.isEmpty {
                                await onChunk(buffer)
                            }
                        } onCancel: { task.cancel() }
                        return true
                    }

                    for try await completed in group where completed {
                        group.cancelAll()
                        return
                    }
                }
            }
        } catch is VirtualTerminalGraceDone {
            // Stream cleanly completed after `[DONE]` and terminal grace expired.
        } catch let transportError as StoryModelTransportError {
            throw transportError
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            throw StoryModelConnectionError(error)
        }
    }

    private static func exchange(configuration: StoryModelConfiguration, body: Data, requireDirectApproval: Bool,
                                 allowsTools: Bool, terminalGraceSeconds: Double = 4.0,
                                 onPartial: @escaping @Sendable (String) async -> Void) async throws -> StoryModelReply {
        try Task.checkCancellation()
        let request = try Self.exchangeRequest(configuration: configuration, body: body, record: StoryModelVault.readRecord(matching: configuration), requireDirectApproval: requireDirectApproval)
        let firstOutput = StoryFirstOutput()
        do {
            return try await StoryModelSessionPolicy.withDeadline(seconds: max(10, configuration.runtime.totalTimeoutSeconds)) {
                try await withThrowingTaskGroup(of: StoryModelReply?.self) { group in
                    defer { group.cancelAll() }
                    let (terminal, signal) = AsyncStream<StoryModelReply>.makeStream()
                    defer { signal.finish() }
                    group.addTask {
                        for await reply in terminal {
                            try await Task.sleep(for: .seconds(terminalGraceSeconds))
                            // Winning the race cancels the outstanding AsyncBytes read via its task handler.
                            return reply
                        }
                        return nil
                    }
                    group.addTask {
                        try await Task.sleep(for: .seconds(request.timeoutInterval))
                        if firstOutput.pending { throw URLError(.timedOut) }
                        return nil
                    }
                    group.addTask {
                        let (bytes, response) = try await StoryModelSessionPolicy.bytes(for: request)
                        let task = bytes.task
                        defer { task.cancel() }
                        return try await withTaskCancellationHandler {
                            try await receiveReply(bytes, response: response, allowsTools: allowsTools,
                                                   onFirstOutput: { firstOutput.mark() },
                                                   onTerminalSignal: { signal.yield($0) }, onPartial: onPartial)
                        } onCancel: { task.cancel() }
                    }
                    for try await reply in group { if let reply { return reply } }
                    throw CancellationError()
                }
            }
        } catch {
            if Task.isCancelled || error is CancellationError { throw CancellationError() }
            if let safe = error as? StoryModelTransportError { throw safe }
            throw StoryModelConnectionError(error)
        }
    }

    static func receiveReply<Bytes: AsyncSequence>(_ bytes: Bytes, response: URLResponse, allowsTools: Bool,
                                                   onFirstOutput: @Sendable () -> Void = {},
                                                   onTerminalSignal: @Sendable (StoryModelReply) -> Void = { _ in },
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
        return try await parse(bytes, format: responseFormat(response), allowsTools: allowsTools,
                               onFirstOutput: onFirstOutput, onTerminalSignal: onTerminalSignal, onPartial: onPartial)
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
                                                   onFirstOutput: @Sendable () -> Void = {},
                                                   onTerminalSignal: @Sendable (StoryModelReply) -> Void = { _ in },
                                                   onPartial: @Sendable (String) async -> Void) async throws -> StoryModelReply where Bytes.Element == UInt8 {
        var parser = StoryModelSSEParser(format: format, allowsTools: allowsTools)
        var nextPreview = ContinuousClock.now
        var pending = false
        var awaitingOutput = true
        for try await byte in bytes {
            try Task.checkCancellation()
            let wasTerminal = parser.hasTerminalStop
            let appended = try parser.feed(byte)
            // JSON has no delta framing; count its first body byte. SSE heartbeats do not
            // satisfy the first-token deadline, but reasoning and tool deltas do.
            if awaitingOutput && (format == .json || appended || parser.hasToolOutput) {
                awaitingOutput = false
                onFirstOutput()
            }
            if !wasTerminal && parser.hasTerminalStop {
                onTerminalSignal(try parser.finishReply())
            }
            if appended { pending = true }
            if appended || (pending && !wasTerminal && parser.hasTerminalStop) {
                let now = ContinuousClock.now
                if now >= nextPreview || parser.hasTerminalStop {
                    await onPartial(parser.text)
                    pending = false
                    nextPreview = now.advanced(by: .milliseconds(66))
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
