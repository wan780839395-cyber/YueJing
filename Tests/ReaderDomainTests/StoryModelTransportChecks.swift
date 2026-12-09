import Foundation
#if canImport(ReaderDomain)
@testable import ReaderDomain
#endif

private struct StoryModelCheckFailure: Error { let check: String }
private actor StoryModelPreviews {
    var values: [String] = []
    func add(_ value: String) { values.append(value) }
}

// Synthetic bytes and HTTP metadata only. Never touches the actual vault or URL loading system.
func checkStoryModelTransport() async throws {
    func check(_ ok: Bool, _ label: String) throws {
        if !ok { throw StoryModelCheckFailure(check: label) }
    }
    func rejects(_ expected: StoryModelTransportError, _ label: String, _ operation: () throws -> Void) throws {
        do { try operation() } catch let actual as StoryModelTransportError where actual == expected { return }
        throw StoryModelCheckFailure(check: label)
    }
    func parse(_ input: String, _ format: StoryModelSSEParser.Format = .stream) throws -> String {
        var parser = StoryModelSSEParser(format: format)
        for byte in input.utf8 {
            _ = try parser.feed(byte)
            if parser.done { break }
        }
        return try parser.finish()
    }
    func frame(_ data: String) -> String { "data: \(data)\r\n\r\n" }
    let role = frame(#"{"choices":[{"index":0,"delta":{"role":"assistant","content":null}}]}"#)
    let first = frame(#"{"choices":[{"delta":{"content":"月🌙"}}]}"#)
    let second = frame(#"{"choices":[{"delta":{"content":"光"}}]}"#)
    let stop = frame(#"{"choices":[{"delta":{},"finish_reason":"stop"}]}"#)
    let usage = frame(#"{"usage":{"completion_tokens":3},"choices":[]}"#)
    let done = frame("[DONE]")
    let stream = "\u{FEFF}: heartbeat\r\n\r\n" + role + first + second + stop + usage + done
    let whole = #"{"choices":[{"message":{"role":"assistant","content":"月光"},"finish_reason":"stop"}]}"#
    try check(try parse(first + done) == "月🌙", "terminal sentinel")
    try check(try parse(first + stop + usage) == "月🌙", "finished EOF")
    try check(try parse("data: {\ndata: \"choices\":[{\"delta\":{\"content\":\"x\"}}]}\n\n" + done) == "x", "multiline data")
    try check(try parse(whole, .json) == "月光", "single JSON response")

    try rejects(.empty, "role only") { _ = try parse(role + done) }
    try rejects(.truncated, "no terminal evidence") { _ = try parse(first) }
    try rejects(.truncated, "torn before stop") { _ = try parse(first + "data: [DO") }
    try check(try parse(first + stop + "data: [DO") == "月🌙", "partial trailer after valid stop finishes cleanly")
    try rejects(.truncated, "JSON missing stop") { _ = try parse(whole.replacingOccurrences(of: "\"stop\"", with: "null"), .json) }
    try rejects(.malformed, "bad packet") { _ = try parse(frame("{")) }
    try rejects(.malformed, "text after stop") { _ = try parse(first + stop + second + done) }
    try rejects(.providerError, "error envelope") { _ = try parse(first + frame(#"{"error":{"message":"synthetic"}}"#)) }
    try rejects(.providerError, "named error") { _ = try parse(first + "event: error\n\n") }
    try rejects(.refusal, "refusal delta") { _ = try parse(frame(#"{"choices":[{"delta":{"refusal":"no"}}]}"#)) }
    try rejects(.unsupportedTools, "tools delta") { _ = try parse(frame(#"{"choices":[{"delta":{"tool_calls":[{}]}}]}"#)) }
    try rejects(.length, "truncated by provider") { _ = try parse(first + stop.replacingOccurrences(of: "stop", with: "length")) }
    let longReply = String(repeating: "a", count: 2 * 1024 * 1024 + 1)
    try check(try parse(first.replacingOccurrences(of: "月🌙", with: longReply) + stop + done) == longReply,
              "long single-line SSE event preserved")

    let endpoint = "https://example.invalid/v1/chat/completions"
    let config = try StoryModelVault.configuration(endpoint: endpoint, model: "test/model")
    let changed = try StoryModelVault.configuration(endpoint: endpoint + "/", model: config.model)
    let composed = try StoryModelVault.configuration(endpoint: endpoint, model: "caf\u{E9}")
    let decomposed = try StoryModelVault.configuration(endpoint: endpoint, model: "cafe\u{301}")
    try check(config != changed && composed != decomposed, "credential binding uses exact bytes")
    try check(try StoryModelVault.configuration(endpoint: "https://example.invalid", model: config.model) == config, "HTTPS base expands")
    for bad in ["http://example.invalid/chat", endpoint + "?", endpoint + "#x", "https://a:b@example.invalid/chat",
                "ftp://example.invalid/v1", "https://[::1", "https://a.invalid/%2e%2e/v1", "https://a.invalid/x%2fy",
                "https://a.invalid\\@b.invalid/v1", "a.invalid,b.invalid", "a.invalid b.invalid", "https://a.invalid:0/v1"] {
        do { _ = try StoryModelVault.configuration(endpoint: bad, model: config.model) }
        catch StoryModelVaultError.invalidEndpoint { continue }
        throw StoryModelCheckFailure(check: "endpoint validation")
    }
    // raw input → previewed POST → actual GET, without URL loading or keychain access.
    for (raw, chat, models) in [
        ("localhost:8080", "http://localhost:8080/v1/chat/completions", "http://localhost:8080/v1/models"),
        ("office/v1", "http://office/v1/chat/completions", "http://office/v1/models"),
        ("router.local/models", "http://router.local/chat/completions", "http://router.local/models"),
        ("pc.tail.ts.net/t/v1/", "http://pc.tail.ts.net/t/v1/chat/completions", "http://pc.tail.ts.net/t/v1/models"),
        ("[2001:db8::1]:123/v1/models", "http://[2001:db8::1]:123/v1/chat/completions", "http://[2001:db8::1]:123/v1/models"),
        ("203.0.113.4", "http://203.0.113.4/v1/chat/completions", "http://203.0.113.4/v1/models"),
        ("http://public.invalid/api/models", "http://public.invalid/api/chat/completions", "http://public.invalid/api/models"),
        ("gateway.invalid:443/t/v1", "https://gateway.invalid:443/t/v1/chat/completions", "https://gateway.invalid:443/t/v1/models"),
        ("https://localhost/v1/models", "https://localhost/v1/chat/completions", "https://localhost/v1/models")
    ] {
        try check(StoryModelVault.normalizedEndpoint(raw) == chat, "preview \(raw)")
        let approval = chat.hasPrefix("http://") ? chat : nil
        if approval != nil {
            do {
                _ = try StoryModelCatalog.request(endpoint: raw, apiKey: "entered", approvedLANEndpoint: nil) { nil }
                throw StoryModelCheckFailure(check: "unapproved GET")
            } catch StoryModelVaultError.invalidEndpoint {}
        }
        let get = try StoryModelCatalog.request(endpoint: raw, apiKey: "", approvedLANEndpoint: approval) { nil }
        try check(get.httpMethod == "GET" && get.url?.absoluteString == models && get.value(forHTTPHeaderField: "Authorization") == nil, "GET \(raw)")
        let saved = StoryModelVault.Record(endpoint: chat, model: "m", apiKey: "", approvedLANEndpoint: approval)
        let post = try StoryModelTransport.request(configuration: saved.validated(), body: Data(), record: saved)
        try check(post.httpMethod == "POST" && post.url?.absoluteString == chat && post.value(forHTTPHeaderField: "Authorization") == nil, "POST \(raw)")
    }
    for path in ["/v1", "/tenant/custom%20model:generate/"] {
        let literal = "https://old.invalid" + path
        let old = StoryModelVault.Record(endpoint: literal, model: "m", apiKey: "old", approvedLANEndpoint: nil)
        let post = try StoryModelTransport.request(configuration: old.validated(), body: Data(), record: old)
        try check(post.url?.absoluteString == literal && post.value(forHTTPHeaderField: "Authorization") == "Bearer old", "literal legacy POST")
        if path == "/v1" {
            let expanded = try StoryModelVault.configuration(endpoint: literal, model: "m")
            let get = try StoryModelCatalog.request(endpoint: literal, apiKey: "", approvedLANEndpoint: nil) { old }
            try check(get.url?.absoluteString == literal + "/models" && get.value(forHTTPHeaderField: "Authorization") == nil, "no legacy key on expanded GET")
            do {
                _ = try StoryModelTransport.request(configuration: expanded, body: Data(), record: old)
                throw StoryModelCheckFailure(check: "legacy key moved to expanded POST")
            } catch StoryModelVaultError.configurationChanged {}
        } else {
            try check(StoryModelVault.normalizedEndpoint(literal) == literal, "preserve custom HTTPS POST")
        }
    }
    for (code, hint) in [(URLError.Code.appTransportSecurityRequiresSecureConnection, "ATS"), (.serverCertificateUntrusted, "证书"),
                          (.cannotFindHost, "DNS"), (.timedOut, "超时"), (.cannotConnectToHost, "无法连接")] {
        let unsafe = NSError(domain: NSURLErrorDomain, code: code.rawValue, userInfo: [NSLocalizedDescriptionKey: "secret-fixture"])
        let safe = StoryModelConnectionError(unsafe).localizedDescription
        try check(safe.contains(hint) && !safe.contains("secret-fixture"), "safe connection diagnosis")
    }
    do {
        _ = try StoryModelVault.configuration(endpoint: endpoint, model: "\r\n")
        throw StoryModelCheckFailure(check: "model validation")
    } catch StoryModelVaultError.invalidModel {}
    do {
        try StoryModelVault.validateKey("test\r\nInjected: test")
        throw StoryModelCheckFailure(check: "header injection")
    } catch StoryModelVaultError.invalidKey {}
    if let oversized = HTTPURLResponse(url: config.endpoint, statusCode: 200, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json", "Content-Length": String(StoryBuffer.maxBytes + 1)]) {
        try rejects(.responseTooLarge, "declared response exceeds buffer") { _ = try StoryModelTransport.responseFormat(oversized) }
    }
    for status in [307, 401, 403, 404, 429, 500] {
        guard let response = HTTPURLResponse(url: config.endpoint, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)
        else { throw StoryModelCheckFailure(check: "HTTP fixture") }
        try rejects(.http(status), "HTTP status") { _ = try StoryModelTransport.responseFormat(response) }
    }

    func bytes(_ input: String) -> AsyncStream<UInt8> {
        AsyncStream { continuation in
            for byte in input.utf8 { continuation.yield(byte) }
            continuation.finish()
        }
    }
    let previews = StoryModelPreviews()
    let result = try await StoryModelTransport.receive(bytes(stream), format: .stream) { await previews.add($0) }
    let snapshots = await previews.values
    try check(result == "月🌙光" && snapshots == ["月🌙", result], "cumulative UTF-8 previews and final flush")

    // Cancel the child task from the first preview, not the test caller. Even with all
    // remaining bytes already buffered, receive must not turn this into a successful turn.
    let buffered = bytes(stream)
    let child = Task {
        try await StoryModelTransport.receive(buffered, format: .stream) { _ in
            withUnsafeCurrentTask { $0?.cancel() }
        }
    }
    do {
        _ = try await child.value
        throw StoryModelCheckFailure(check: "cancellation")
    } catch is CancellationError {}
}
