import Foundation
import Security

#if DEBUG && targetEnvironment(simulator)
/// The controlled seven-act fixture must never reach a model, including
/// secondary features left enabled by a previous simulator session.
public enum StoryOfflineTurnFixture {
    public static let requested: Bool = {
        let env = ProcessInfo.processInfo.environment
        guard env["YUEJING_UI_TEST_V1"] == "turnRecovery",
              let token = env["YUEJING_UI_TEST_SESSION"] else { return false }
        return UUID(uuidString: token) != nil
    }()
}
#endif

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
        #if DEBUG && targetEnvironment(simulator)
        if StoryOfflineTurnFixture.requested { throw URLError(.notConnectedToInternet) }
        #endif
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

    static func request(to target: URL, key: String, kind: StoryModelProtocol = .chat) -> URLRequest {
        var request = URLRequest(url: target)
        request.httpShouldHandleCookies = false
        if target.scheme?.lowercased() == "https" { request.assumesHTTP3Capable = false }
        if !key.isEmpty {
            if kind == .gemini { request.setValue(key, forHTTPHeaderField: "x-goog-api-key") }
            else { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        }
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
    // Keep existing installations on their previous request allowance until the user changes it.
    public static let toolRoundBudgetKey = "story.tools.continuationBudget"
    public static let initialToolRoundBudget = 4

    static func toolRoundBudget(defaults: UserDefaults = .standard) -> Int? {
        let value = defaults.object(forKey: toolRoundBudgetKey) as? Int ?? initialToolRoundBudget
        if value == 0 { return nil }
        return value > 0 ? value : initialToolRoundBudget
    }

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
        var request = StoryModelSessionPolicy.request(to: configuration.endpoint, key: key,
                                                      kind: configuration.runtime.protocolSettings.kind)
        request.httpMethod = "POST"
        request.timeoutInterval = max(5, configuration.runtime.firstTokenTimeoutSeconds)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream, application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try StoryModelWire.encode(configuration: configuration, body: body)
        return request
    }

    /// Cap per-attempt timeout for background auxiliary tasks (cast review, stage summary,
    /// storyboard director, memory repair) so a stalled primary fails over to backup routes
    /// and enters cooldown instead of hanging up to 300s.
    static let auxiliaryPerAttemptTimeoutSeconds: Double = 75

    /// The frozen preview keeps its first-token setting. The actual exchange also considers
    /// the final wire body (including plugin edits); non-streaming replies have no first token.
    static func exchangeRequest(configuration: StoryModelConfiguration, body: Data, record: StoryModelVault.Record?,
                                requireDirectApproval: Bool = false,
                                perAttemptTimeoutSeconds: Double? = nil) throws -> URLRequest {
        var outgoing = try request(configuration: configuration, body: body, record: record, requireDirectApproval: requireDirectApproval)
        let payload = (try? JSONSerialization.jsonObject(with: outgoing.httpBody ?? body)) as? [String: Any]
        if configuration.runtime.protocolSettings.kind == .chat, let payload, StoryChatToolWire.isMixed(payload) {
            throw StoryModelTransportError.unsupportedTools
        }
        let streams = configuration.runtime.protocolSettings.kind == .gemini
            ? configuration.runtime.streamEnabled : (payload?["stream"] as? Bool == true)
        if !streams {
            outgoing.timeoutInterval = max(outgoing.timeoutInterval, configuration.runtime.totalTimeoutSeconds)
        }
        if let cap = perAttemptTimeoutSeconds, cap > 0 {
            outgoing.timeoutInterval = min(outgoing.timeoutInterval, max(5, cap))
        }
        return outgoing
    }

    /// Re-read authorization for the frozen preview, never from the draft itself.
    public static func complete(
        configuration: StoryModelConfiguration,
        body: Data,
        requireDirectApproval: Bool = false,
        perAttemptTimeoutSeconds: Double? = nil,
        fallbackChatBody: Data? = nil,
        onPartial: @escaping @Sendable (String) async -> Void
    ) async throws -> String {
        try await complete(
            configuration: configuration,
            body: body,
            requireDirectApproval: requireDirectApproval,
            tools: [],
            perAttemptTimeoutSeconds: perAttemptTimeoutSeconds,
            fallbackChatBody: fallbackChatBody,
            onPartial: onPartial
        )
    }

    static func rewritingModel(in body: Data, to model: String) -> Data {
        guard var json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              json["model"] is String else { return body }
        json["model"] = model
        return (try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])) ?? body
    }

    /// Runs `execute` against `primary` (or healthy `fallbacks` first while `primary` is in short-term
    /// outage cooldown), and if a route fails with a fallback-eligible error BEFORE any output has been
    /// emitted, sequentially tries the remaining configured routes (rewriting `"model"` in JSON).
    static func runWithFallbacks(
        primary: StoryModelConfiguration,
        role: StoryModelProfileRole,
        fallbacks: [StoryModelVault.FallbackTextRoute],
        body: Data,
        fallbackChatBody: Data? = nil,
        requireDirectApproval: Bool = false,
        useCooldown: Bool = true,
        onPartial: @escaping @Sendable (String) async -> Void,
        execute: @escaping @Sendable (StoryModelConfiguration, Data, @escaping @Sendable (String) async -> Void) async throws -> String
    ) async throws -> String {
        let outputState = StoryFirstOutput()
        let trackedPartial: @Sendable (String) async -> Void = { partial in
            if !partial.isEmpty { outputState.mark() }
            await onPartial(partial)
        }
        struct Candidate {
            let configuration: StoryModelConfiguration
            let isPrimary: Bool
            let displayName: String
        }
        let eligibleFallbacks = fallbacks.filter { route in
            !requireDirectApproval || route.configuration.directStorySend || primary.directStorySend
        }
        let primaryCandidate = Candidate(configuration: primary, isPrimary: true, displayName: primary.model)
        let fallbackCandidates = eligibleFallbacks.map { Candidate(configuration: $0.configuration, isPrimary: false, displayName: $0.name) }
        let ordered: [Candidate]
        if useCooldown && !fallbackCandidates.isEmpty {
            let now = Date()
            let all = [primaryCandidate] + fallbackCandidates
            let healthy = all.filter { !StoryModelFallbackRouting.isRouteCoolingDown(role: role, endpoint: $0.configuration.endpoint, model: $0.configuration.model, now: now) }
            let cooling = all.filter { StoryModelFallbackRouting.isRouteCoolingDown(role: role, endpoint: $0.configuration.endpoint, model: $0.configuration.model, now: now) }
            ordered = healthy + cooling
        } else {
            ordered = [primaryCandidate] + fallbackCandidates
        }

        var lastError: Error?
        for (idx, candidate) in ordered.enumerated() {
            try Task.checkCancellation()
            let candidateBody: Data
            if candidate.isPrimary {
                candidateBody = body
            } else if candidate.configuration.runtime.protocolSettings.kind == primary.runtime.protocolSettings.kind {
                candidateBody = rewritingModel(in: body, to: candidate.configuration.model)
            } else {
                let source = fallbackChatBody ?? body
                candidateBody = rewritingModel(in: source, to: candidate.configuration.model)
            }
            do {
                let result = try await execute(candidate.configuration, candidateBody, trackedPartial)
                if useCooldown {
                    StoryModelFallbackRouting.clearRouteCooldown(
                        role: role,
                        endpoint: candidate.configuration.endpoint,
                        model: candidate.configuration.model
                    )
                }
                if !candidate.isPrimary {
                    StoryModelFallbackRouting.notifySwitch(role: role, profileName: candidate.displayName, model: candidate.configuration.model)
                }
                return result
            } catch {
                lastError = error
                if useCooldown && outputState.pending && StoryModelFallbackRouting.isCooldownTrigger(error) {
                    StoryModelFallbackRouting.recordRouteFailure(
                        role: role,
                        endpoint: candidate.configuration.endpoint,
                        model: candidate.configuration.model
                    )
                }
                let hasMore = idx + 1 < ordered.count
                guard hasMore, outputState.pending, StoryModelFallbackRouting.shouldFallbackText(error) else {
                    throw error
                }
            }
        }
        throw lastError ?? StoryModelTransportError.unsupportedResponse
    }

    static func complete(configuration: StoryModelConfiguration, body: Data, requireDirectApproval: Bool = false,
                         tools: [StoryBoundTool], completedRounds: Int = 0,
                         perAttemptTimeoutSeconds: Double? = nil,
                         fallbackChatBody: Data? = nil,
                         onPartial: @escaping @Sendable (String) async -> Void) async throws -> String {
        let role: StoryModelProfileRole = (configuration.credentialScope == .summary || configuration.credentialScope == .directorSummary) ? .summary : .chat
        let fallbacks = StoryModelVault.loadFallbackTextRoutes(for: role, excluding: configuration)
        return try await runWithFallbacks(
            primary: configuration,
            role: role,
            fallbacks: fallbacks,
            body: body,
            fallbackChatBody: fallbackChatBody,
            requireDirectApproval: requireDirectApproval,
            onPartial: onPartial
        ) { activeConfig, activeBody, trackedPartial in
            try await completeSingle(
                configuration: activeConfig,
                body: activeBody,
                requireDirectApproval: requireDirectApproval && activeConfig == configuration,
                tools: tools,
                completedRounds: completedRounds,
                perAttemptTimeoutSeconds: perAttemptTimeoutSeconds,
                onPartial: trackedPartial
            )
        }
    }

    private static func completeSingle(configuration: StoryModelConfiguration, body: Data, requireDirectApproval: Bool = false,
                                       tools: [StoryBoundTool], completedRounds: Int = 0,
                                       perAttemptTimeoutSeconds: Double? = nil,
                                       onPartial: @escaping @Sendable (String) async -> Void) async throws -> String {
        let kind = configuration.runtime.protocolSettings.kind
        guard tools.isEmpty || kind != .text else { throw StoryModelWireError.unsupportedTools }
        let first = kind == .gemini && !tools.isEmpty ? try StoryModelWire.encode(configuration: configuration, body: body) : body
        let budget = toolRoundBudget()
        let run: @Sendable () async throws -> String = {
            let accumulator = StoryToolRoundAccumulator()
            return try await conversation(
                body: first, tools: tools, completedRounds: completedRounds, maxToolRounds: budget,
                authorizeGeminiCall: {
                    _ = try StoryModelVault.credential(for: configuration, record: StoryModelVault.readRecord(matching: configuration),
                                                       requireDirectApproval: requireDirectApproval)
                },
                onRoundComplete: { accumulator.appendCompletedRound($0) }
            ) { next in
                try await exchange(configuration: configuration, body: next, requireDirectApproval: requireDirectApproval,
                                   allowsTools: !tools.isEmpty,
                                   perAttemptTimeoutSeconds: perAttemptTimeoutSeconds) { roundPartial in
                    await onPartial(accumulator.combined(with: roundPartial))
                }
            }
        }
        if !tools.isEmpty, budget == nil {
            // A zero budget means time-based control across the whole continuation chain.
            return try await StoryModelSessionPolicy.withDeadline(seconds: configuration.runtime.totalTimeoutSeconds, operation: run)
        }
        return try await run()
    }

    /// The initial frozen request is sent unchanged. Each continuation re-enters the same vault-bound transport.
    static func conversation(body: Data, tools: [StoryBoundTool],
                             send: (Data) async throws -> StoryModelReply) async throws -> String {
        try await conversation(body: body, tools: tools, onRoundComplete: { _ in }, send: send)
    }

    static func conversation(body: Data, tools: [StoryBoundTool], completedRounds: Int = 0,
                             maxToolRounds: Int? = StoryModelTransport.initialToolRoundBudget,
                             authorizeGeminiCall: () throws -> Void = {},
                             onRoundComplete: (String) -> Void,
                             send: (Data) async throws -> StoryModelReply) async throws -> String {
        guard completedRounds >= 0, maxToolRounds.map({ completedRounds <= $0 }) ?? true else {
            throw StoryModelTransportError.toolRoundLimit
        }
        var round = completedRounds
        var next = body
        var accumulatedText = ""
        var consumed = Set<String>()
        while true {
            try Task.checkCancellation()
            let reply = try await send(next)
            try Task.checkCancellation()
            accumulatedText += reply.text
            if reply.calls.isEmpty {
                if reply.geminiParts != nil {
                    if try StoryGeminiTools.requiresCall(next) {
                        StoryRequestTrace.current?.fail(.tools, .selection)
                        throw StoryModelTransportError.toolCallingUnsupported
                    }
                } else if !tools.isEmpty, let fields = try JSONSerialization.jsonObject(with: next) as? [String: Any] {
                    let choice = try StoryChatToolWire(fields).choice
                    if choice is [String: Any] || choice as? String == "required" {
                        StoryRequestTrace.current?.fail(.tools, .selection)
                        throw StoryModelTransportError.toolCallingUnsupported
                    }
                }
                return accumulatedText
            }
            StoryRequestTrace.current?.step(.tools)
            for call in reply.calls where !call.legacy && !call.id.isEmpty {
                guard consumed.insert(call.id).inserted else {
                    StoryRequestTrace.current?.fail(.tools, .invalidArguments)
                    throw StoryModelTransportError.unsupportedTools
                }
            }
            onRoundComplete(reply.text)
            if let maxToolRounds, round >= maxToolRounds { throw StoryModelTransportError.toolRoundLimit }
            if let parts = reply.geminiParts {
                next = try await StoryGeminiTools.continuation(body: next, parts: parts, tools: tools,
                                                              authorize: authorizeGeminiCall)
            } else {
                next = try await appendToolRoundMessages(body: next, replyText: reply.text, calls: reply.calls, tools: tools)
            }
            round += 1
        }
    }

    static func appendToolRoundMessages(
        body: Data,
        replyText: String,
        calls: [StoryToolCall],
        tools: [StoryBoundTool],
        sealedGemini: StoryModelConfiguration? = nil
    ) async throws -> Data {
        guard var payload = try JSONSerialization.jsonObject(with: body) as? [String: Any],
              var messages = payload["messages"] as? [[String: Any]]
        else { throw StoryModelTransportError.unsupportedTools }
        let wire = try StoryChatToolWire(payload)
        try wire.check(calls, requireDeclarations: false)
        let work = try calls.map { call -> (StoryBoundTool, Data) in
            let tool = try StoryBoundTool.resolve(call.name, in: tools)
            return (tool, Data(call.arguments.utf8))
        }
        StoryRequestTrace.current?.tools(.native)
        let prose: String
        if sealedGemini != nil {
            // The adapter already excluded thought parts. Even whitespace is
            // significant for the hash of the original assistant message.
            prose = replyText
        } else {
            let split = StoryThinkingExtractor.extract(from: replyText, allowUnclosed: true)
            prose = split.thinking != nil || split.isStreamingThinking ? split.prose : replyText
        }
        if let call = calls.first, call.legacy {
            // Some gateways answer modern declarations with the single-call
            // legacy protocol. Continue that protocol without replaying the request.
            guard let declarations = wire.declared else { throw StoryModelTransportError.unsupportedTools }
            payload.removeValue(forKey: "tools")
            payload.removeValue(forKey: "tool_choice")
            payload.removeValue(forKey: "parallel_tool_calls")
            payload["functions"] = declarations
            payload["function_call"] = "auto"
            messages.append(["role": "assistant", "content": prose,
                             "function_call": ["name": call.name, "arguments": call.arguments]])
        } else {
            let invocations = calls.map { call -> [String: Any] in
                var item: [String: Any] = ["id": call.id, "type": "function",
                                           "function": ["name": call.name, "arguments": call.arguments]]
                if let signature = call.thoughtSignature {
                    item["extra_content"] = ["google": ["thought_signature": signature]]
                }
                return item
            }
            messages.append(["role": "assistant", "content": prose, "tool_calls": invocations])
            payload["tool_choice"] = "auto"
        }
        if let sealedGemini {
            try StoryTavernWireAdapter.verifyToolPrefix(messages, for: sealedGemini)
        }
        for (call, (tool, args)) in zip(calls, work) {
            try Task.checkCancellation()
            let output = try await tool.handle(args)
            try Task.checkCancellation()
            guard output.utf8.count <= StoryBuffer.maxBytes else { throw StoryGenerationError.budget }
            if call.legacy {
                messages.append(["role": "function", "name": call.name, "content": output])
            } else {
                messages.append(["role": "tool", "tool_call_id": call.id, "content": output])
            }
        }
        payload["messages"] = messages
        let next = try JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])
        guard next.count <= StoryBuffer.maxBytes else { throw StoryGenerationError.budget }
        return next
    }

    /// Retry advice is data, not authority to issue another request. Never
    /// forward an arbitrary upstream string or the complete header dictionary.
    static func safeRetryAfter(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: CharacterSet(charactersIn: " \t")), !value.isEmpty else { return nil }
        if value.utf8.allSatisfy({ (48...57).contains($0) }) { return value }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.isLenient = false
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        guard let date = formatter.date(from: value), formatter.string(from: date) == value else { return nil }
        return value
    }

    /// A plugin sees only the chat frame contract. The reviewed wire and
    /// credentials are always sent by the existing native transport.
    public static func streamTavernExchange(
        _ adapter: StoryTavernWireAdapter,
        requireDirectApproval: Bool = false,
        terminalGraceSeconds: Double = 4.0,
        onHTTPHeaders: @escaping @Sendable (Int, String, String?) async -> Void,
        onChunk: @escaping @Sendable (Data) async -> Void
    ) async throws {
        try Task.checkCancellation()
        if adapter.configuration.runtime.protocolSettings.kind == .chat {
            let relay = StoryTavernChatFraming(stream: adapter.stream, headers: onHTTPHeaders, chunk: onChunk)
            try await streamRawExchange(configuration: adapter.configuration, body: adapter.body,
                requireDirectApproval: requireDirectApproval, terminalGraceSeconds: terminalGraceSeconds,
                onHTTPHeaders: { status, mime, retry in await relay.begin(status, mime, retry) },
                onChunk: { data in await relay.append(data) })
            try Task.checkCancellation()
            return try await relay.finish()
        }
        let writer = StoryTavernReplyWriter(adapter, send: onChunk)
        let mime = adapter.stream ? "text/event-stream" : "application/json"
        let reply = try await exchange(configuration: adapter.configuration, body: adapter.body,
            requireDirectApproval: requireDirectApproval, allowsTools: adapter.supportsCalls, includeReasoning: false,
            terminalGraceSeconds: terminalGraceSeconds, onHeaders: { status, retry in
                await onHTTPHeaders(status, mime, retry)
            }, onPartial: { text in await writer.partial(text) })
        try Task.checkCancellation()
        try await writer.finish(reply)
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
        try await streamRawExchange(configuration: configuration, body: body,
                                    requireDirectApproval: requireDirectApproval, terminalGraceSeconds: terminalGraceSeconds,
                                    onHTTPHeaders: { status, type, _ in await onHeaders(status, type) }, onChunk: onChunk)
    }

    public static func streamRawExchange(
        configuration: StoryModelConfiguration,
        body: Data,
        requireDirectApproval: Bool = false,
        terminalGraceSeconds: Double = 4.0,
        onHTTPHeaders: @escaping @Sendable (_ statusCode: Int, _ contentType: String, _ retryAfter: String?) async -> Void,
        onChunk: @escaping @Sendable (Data) async -> Void
    ) async throws {
        try Task.checkCancellation()
        if configuration.runtime.protocolSettings.kind != .chat {
            let adapter = try StoryTavernWireAdapter(configuration: configuration, chat: body, history: StoryTavernWireHistory.current)
            return try await streamTavernExchange(adapter, requireDirectApproval: requireDirectApproval,
                terminalGraceSeconds: terminalGraceSeconds, onHTTPHeaders: onHTTPHeaders, onChunk: onChunk)
        }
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
                        StoryRequestTrace.current?.step(.network, kind: configuration.runtime.protocolSettings.kind)
                        StoryRequestTrace.current?.dispatched(reasoningEffort: configuration.runtime.protocolSettings.reasoningEffort)
                        let (bytes, response) = try await StoryModelSessionPolicy.bytes(for: request)
                        if let http = response as? HTTPURLResponse { StoryRequestTrace.current?.received(http.statusCode) }
                        let task = bytes.task
                        defer { task.cancel() }
                        try await withTaskCancellationHandler {
                            guard let http = response as? HTTPURLResponse else {
                                throw StoryModelTransportError.unsupportedResponse
                            }
                            guard http.statusCode != 206 else { throw StoryModelTransportError.truncated }
                    let contentType = http.value(forHTTPHeaderField: "Content-Type") ?? (http.mimeType ?? "application/json")
                            let limit = (200..<300).contains(http.statusCode) ? StoryModelSSEParser.maxBytes : (128 * 1024)
                            let retry = Self.safeRetryAfter(http.value(forHTTPHeaderField: "Retry-After"))
                            await onHTTPHeaders(http.statusCode, contentType, retry)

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

    /// A tool-free structured answer. Automatic tasks require separate direct-send consent and
    /// share the same automatic backup-route failover + outage cooldown as `complete(...)`.
    static func structuredAnswer(configuration: StoryModelConfiguration, body: Data,
                                 requireDirectApproval: Bool = false,
                                 perAttemptTimeoutSeconds: Double? = auxiliaryPerAttemptTimeoutSeconds) async throws -> String {
        let role: StoryModelProfileRole = (configuration.credentialScope == .summary || configuration.credentialScope == .directorSummary) ? .summary : .chat
        let fallbacks = StoryModelVault.loadFallbackTextRoutes(for: role, excluding: configuration)
        return try await runWithFallbacks(
            primary: configuration,
            role: role,
            fallbacks: fallbacks,
            body: body,
            requireDirectApproval: requireDirectApproval,
            onPartial: { _ in }
        ) { activeConfig, activeBody, _ in
            let reply = try await exchange(
                configuration: activeConfig,
                body: activeBody,
                requireDirectApproval: requireDirectApproval && activeConfig == configuration,
                allowsTools: false,
                includeReasoning: false,
                perAttemptTimeoutSeconds: perAttemptTimeoutSeconds
            ) { _ in }
            try Task.checkCancellation()
            return reply.text
        }
    }

    private static func exchange(configuration: StoryModelConfiguration, body: Data, requireDirectApproval: Bool,
                                 allowsTools: Bool, includeReasoning: Bool = true, terminalGraceSeconds: Double = 4.0,
                                 perAttemptTimeoutSeconds: Double? = nil,
                                 onHeaders: (@Sendable (Int, String?) async -> Void)? = nil,
                                 onPartial: @escaping @Sendable (String) async -> Void) async throws -> StoryModelReply {
        try Task.checkCancellation()
        let request = try Self.exchangeRequest(configuration: configuration, body: body, record: StoryModelVault.readRecord(matching: configuration), requireDirectApproval: requireDirectApproval, perAttemptTimeoutSeconds: perAttemptTimeoutSeconds)
        let kind = configuration.runtime.protocolSettings.kind
        let stops = StoryModelWire.stopSequences(in: request.httpBody ?? body, for: kind)
        let firstOutput = StoryFirstOutput()
        let totalDeadline = perAttemptTimeoutSeconds.map { max(10, min(configuration.runtime.totalTimeoutSeconds, $0)) }
            ?? max(10, configuration.runtime.totalTimeoutSeconds)
        do {
            return try await StoryModelSessionPolicy.withDeadline(seconds: totalDeadline) {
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
                        StoryRequestTrace.current?.step(.network, kind: configuration.runtime.protocolSettings.kind)
                        StoryRequestTrace.current?.dispatched(reasoningEffort: configuration.runtime.protocolSettings.reasoningEffort)
                        let (bytes, response) = try await StoryModelSessionPolicy.bytes(for: request)
                        if let http = response as? HTTPURLResponse { StoryRequestTrace.current?.received(http.statusCode) }
                        let task = bytes.task
                        defer { task.cancel() }
                        return try await withTaskCancellationHandler {
                            if let http = response as? HTTPURLResponse, let onHeaders {
                                await onHeaders(http.statusCode, Self.safeRetryAfter(http.value(forHTTPHeaderField: "Retry-After")))
                            }
                            return try await receiveReply(bytes, response: response, allowsTools: allowsTools,
                                                   includeReasoning: includeReasoning,
                                                   protocolKind: kind, stopSequences: stops,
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
                                                   includeReasoning: Bool = true,
                                                   protocolKind: StoryModelProtocol = .chat, stopSequences: [String] = [],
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
        return try await parse(bytes, format: responseFormat(response), allowsTools: allowsTools, detectFraming: true,
                               includeReasoning: includeReasoning,
                               protocolKind: protocolKind, stopSequences: stopSequences,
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
                                                   detectFraming: Bool = false, includeReasoning: Bool = true,
                                                   protocolKind: StoryModelProtocol = .chat, stopSequences: [String] = [],
                                                   onFirstOutput: @Sendable () -> Void = {},
                                                   onTerminalSignal: @Sendable (StoryModelReply) -> Void = { _ in },
                                                   onPartial: @Sendable (String) async -> Void) async throws -> StoryModelReply where Bytes.Element == UInt8 {
        var parser = StoryModelSSEParser(format: format, allowsTools: allowsTools, protocolKind: protocolKind,
                                         stopSequences: stopSequences, includeReasoning: includeReasoning)
        defer { StoryTaskUsage.received(parser.receivedUsage) }
        var nextPreview = ContinuousClock.now
        var pending = false
        var awaitingOutput = true
        var recognized = !detectFraming
        for try await byte in bytes {
            try Task.checkCancellation()
            if !recognized { recognized = parser.recognizeHTTPBody(startingWith: byte) }
            let wasTerminal = parser.hasTerminalStop
            let appended = try parser.feed(byte)
            // JSON has no delta framing; count its first body byte. SSE heartbeats do not
            // satisfy the first-token deadline, but reasoning and tool deltas do.
            if awaitingOutput && ((recognized && parser.format == .json) || appended || parser.receivedBody || parser.hasToolOutput) {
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
        if (pending || parser.format == .json) && result.calls.isEmpty { await onPartial(result.text) }
        try Task.checkCancellation()
        return result
    }
}
