import Foundation
import Testing
@testable import ReaderDomain

/// In-memory handler stubs only. Transport receives synthetic HTTP headers and bytes.
struct StoryGeminiToolTests {
    private typealias Object = [String: Any]
    private typealias Transport = StoryModelTransport
    private typealias Failure = StoryModelTransportError

    private func request(_ choice: StoryToolChoice, stream: Bool = true) throws -> (StoryGenerationDraft, StoryModelVault.Record) {
        let runtime = StoryModelRuntimeSettings(streamEnabled: stream, protocolSettings: .init(kind: .gemini))
        let configuration = try StoryModelVault.configuration(endpoint: "https://model.invalid", model: "fixture", runtime: runtime)
        let saved = StoryModelVault.Record(endpoint: configuration.endpoint.absoluteString, model: configuration.model,
                                           apiKey: "synthetic-only", approvedLANEndpoint: nil, directStorySend: true, runtime: runtime)
        var tavern = StoryTavernConfiguration()
        tavern.illustrationMode = .off
        tavern.toolModeEnabled = true
        tavern.toolChoice = choice
        let session = StorySession(id: UUID(), bookID: "", versionID: "", bookTitle: "样例", roleKind: .original,
                                   roleName: "旅人", premise: "", opening: "", presetID: nil, createdAt: Date(),
                                   profile: StoryCast(playerName: "旅人").applying(to: .init()))
        let draft = try StoryGenerationBuilder.prepare(session: session, turns: [], preset: nil, action: "查询",
                                                        configuration: saved.validated(), tavern: tavern)
        return (draft, saved)
    }

    private func object(_ data: Data) throws -> Object {
        try #require(try JSONSerialization.jsonObject(with: data) as? Object)
    }

    private func parserReply(_ raw: String, stream: Bool = false, stops: [String] = []) throws -> StoryModelReply {
        var parser = StoryModelSSEParser(format: stream ? .stream : .json, allowsTools: true, protocolKind: .gemini,
                                         stopSequences: stops)
        for byte in raw.utf8 { _ = try parser.feed(byte) }
        return try parser.finishReply()
    }

    private func event(_ part: String) -> String { "data: \(part)\r\n\r\n" }

    private func receive(_ raw: String, at url: URL, stream: Bool, status: Int = 200) async throws -> StoryModelReply {
        let mime = stream ? "text/event-stream" : "application/json"
        let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": mime]))
        let (bytes, source) = AsyncStream<UInt8>.makeStream()
        for byte in raw.utf8 { source.yield(byte) }
        source.finish()
        return try await Transport.receiveReply(bytes, response: response, allowsTools: true, protocolKind: .gemini) { _ in }
    }

    private actor Recorder {
        var names: [String] = []
        func run(_ name: String, args: Data) throws -> String {
            guard try JSONSerialization.jsonObject(with: args) is [String: Any] else { throw Failure.malformed }
            names.append(name)
            return name == "get_branch_variables" ? #"{"灯":"亮"}"# : #"["渡口"]"#
        }
        func snapshot() -> [String] { names }
    }

    private func stubs(_ recorder: Recorder) -> [StoryBoundTool] {
        ["get_branch_variables", "list_worldbook_keys"].map { name in
            StoryBoundTool(name: name) { args in try await recorder.run(name, args: args) }
        }
    }

    private let completed = #"{"candidates":[{"content":{"role":"model","parts":[{"text":"灯亮。"}]},"finishReason":"STOP"}]}"#
    private let parallel = #"{"candidates":[{"content":{"role":"model","parts":[{"functionCall":{"name":"get_branch_variables","args":{},"id":"c1"},"thoughtSignature":"c2ln"},{"functionCall":{"name":"list_worldbook_keys","args":{},"id":"c2"}}]},"finishReason":"STOP"}]}"#

    @Test func declaredToolsAndFourPoliciesReachTheFrozenRequest() async throws {
        let choices: [(StoryToolChoice, String)] = [(.auto, "AUTO"), (.none, "NONE"), (.required, "ANY"),
                                                    (.function("get_branch_variables"), "ANY")]
        for (choice, mode) in choices {
            let (draft, saved) = try request(choice)
            let post = try Transport.exchangeRequest(configuration: draft.configuration, body: draft.body, record: saved)
            #expect(post.httpBody == draft.body && !draft.modelRequestJSON.contains(saved.apiKey))
            let root = try object(draft.body)
            #expect(root["tool_choice"] == nil && root["messages"] == nil)
            let config = try #require(root["toolConfig"] as? Object)
            let policy = try #require(config["functionCallingConfig"] as? Object)
            #expect(policy["mode"] as? String == mode)
            if case .function(let name) = choice { #expect(policy["allowedFunctionNames"] as? [String] == [name]) }
            else { #expect(policy["allowedFunctionNames"] == nil) }
            let declarations = try #require((root["tools"] as? [Object])?.first?["functionDeclarations"] as? [Object])
            let names = Set(declarations.compactMap { $0["name"] as? String })
            #expect(names.contains("get_branch_variables") && names.contains("set_branch_variable"))
            #expect(names.contains("list_worldbook_keys") && names.contains("upsert_worldbook_entry"))
            let write = try #require(declarations.first { $0["name"] as? String == "set_branch_variable" })
            let parameters = try #require(write["parametersJsonSchema"] as? Object)
            #expect(parameters["required"] as? [String] == ["key", "value"])
            #expect(Set(draft.advertisedTools.map(\.id)) == names)
            let preview = try #require(draft.advertisedTools.first { $0.id == "set_branch_variable" })
            #expect(preview.schema.contains("required") && preview.canSimulate)
            let trial = try await draft.simulateTool(preview.id, arguments: preview.sampleArguments)
            #expect(trial.changes == ["天气  未设置 → 晴"])
        }
    }

    @Test func streamPreservesSignaturesOrderIDsAndReauthorizesEachCall() async throws {
        let (draft, saved) = try request(.required)
        let thought = event(#"{"candidates":[{"content":{"parts":[{"text":"想法","thought":true,"thoughtSignature":"YWJj"}]}}]}"#)
        let visible = event(#"{"candidates":[{"content":{"parts":[{"text":"看。"}]}}]}"#)
        let signature = event(#"{"candidates":[{"content":{"parts":[{"thoughtSignature":"eHl6"}]}}]}"#)
        let input = thought + visible + signature + event(parallel)
        let recorder = Recorder()
        var posted: [Data] = []
        var approvals = 0
        let output = try await Transport.conversation(body: draft.body, tools: stubs(recorder), authorizeGeminiCall: {
            _ = try StoryModelVault.credential(for: draft.configuration, record: saved, requireDirectApproval: true)
            approvals += 1
        }, onRoundComplete: { _ in }) { bytes in
            let post = try Transport.exchangeRequest(configuration: draft.configuration, body: bytes, record: saved,
                                                       requireDirectApproval: true)
            #expect(post.httpBody == bytes && post.url == draft.endpoint)
            #expect(post.value(forHTTPHeaderField: "x-goog-api-key") == saved.apiKey)
            #expect(post.value(forHTTPHeaderField: "Authorization") == nil)
            posted.append(bytes)
            guard posted.count <= 2 else { throw Failure.toolRoundLimit }
            return try await receive(posted.count == 1 ? input : event(completed), at: draft.endpoint, stream: true)
        }
        let performed = await recorder.snapshot()
        #expect(approvals == 2 && performed == ["get_branch_variables", "list_worldbook_keys"])
        #expect(output == "<thinking>\n想法\n</thinking>\n\n看。灯亮。")
        #expect(!output.contains("YWJj") && !output.contains("c2ln"))
        try #require(posted.count == 2)
        let followup = try object(posted[1])
        let config = try #require(followup["toolConfig"] as? Object)
        let policy = try #require(config["functionCallingConfig"] as? Object)
        #expect(policy["mode"] as? String == "AUTO" && policy["allowedFunctionNames"] == nil)
        let messages = try #require(followup["contents"] as? [Object])
        let last = Array(messages.suffix(2))
        #expect(last.compactMap { $0["role"] as? String } == ["model", "user"])
        let modelParts = try #require(last.first?["parts"] as? [Object])
        #expect(modelParts.compactMap { $0["thoughtSignature"] as? String } == ["YWJj", "eHl6", "c2ln"])
        let responses = try #require(last.last?["parts"] as? [Object])
        let functions = responses.compactMap { $0["functionResponse"] as? Object }
        #expect(functions.compactMap { $0["id"] as? String } == ["c1", "c2"])
        #expect(functions.compactMap { $0["name"] as? String } == performed)
        #expect(functions.first?["response"] as? [String: String] == ["灯": "亮"])
        #expect(functions.last?["response"] as? [String: [String]] == ["result": ["渡口"]])
    }

    @Test func nonStreamingAnonymousCallKeepsItsOptionalIDAbsent() async throws {
        let (draft, saved) = try request(.function("get_branch_variables"), stream: false)
        let input = #"{"candidates":[{"content":{"role":"model","parts":[{"functionCall":{"name":"get_branch_variables"}}]},"finishReason":"STOP"}]}"#
        let recorder = Recorder()
        var posted: [Data] = []
        let result = try await Transport.conversation(body: draft.body, tools: stubs(recorder)) { bytes in
            let post = try Transport.exchangeRequest(configuration: draft.configuration, body: bytes, record: saved)
            #expect(post.timeoutInterval == draft.configuration.runtime.totalTimeoutSeconds)
            #expect(post.url?.absoluteString.hasSuffix(":generateContent") == true)
            posted.append(bytes)
            guard posted.count <= 2 else { throw Failure.toolRoundLimit }
            return try await receive(posted.count == 1 ? input : completed, at: draft.endpoint, stream: false)
        }
        #expect(result == "灯亮。")
        try #require(posted.count == 2)
        let messages = try #require(try object(posted[1])["contents"] as? [Object])
        let parts = try #require(messages.last?["parts"] as? [Object])
        let receipt = try #require(parts.first?["functionResponse"] as? Object)
        #expect(receipt["id"] == nil && receipt["name"] as? String == "get_branch_variables")
    }

    @Test func ambiguousOrUnfinishedArgumentsNeverBecomeAnInvocation() throws {
        let duplicate = parallel.replacingOccurrences(of: "c2\"", with: "c1\"")
        #expect(throws: Failure.malformed) { try parserReply(duplicate) }
        for invalid in [#""args":[]"#, #""args":"bad""#, #""willContinue":true"#, #""partialArgs":[{}]"#] {
            let packet = parallel.replacingOccurrences(of: #""args":{}"#, with: invalid)
            #expect(throws: Failure.malformed) { try parserReply(packet) }
        }
        let open = event(parallel.replacingOccurrences(of: #","finishReason":"STOP""#, with: ""))
        #expect(throws: Failure.truncated) { try parserReply(open, stream: true) }
        #expect(throws: Failure.truncated) { try parserReply(open + event("[DONE]"), stream: true) }
        let rejected = parallel.replacingOccurrences(of: "STOP", with: "SAFETY")
        #expect(throws: Failure.refusal) { try parserReply(rejected) }
        #expect(throws: Failure.malformed) { try parserReply(open + event(completed), stream: true, stops: ["亮"]) }
        let responsePart = parallel.replacingOccurrences(of: "functionCall", with: "functionResponse")
        #expect(throws: Failure.unsupportedTools) { try parserReply(responsePart) }
    }

    @Test func forbiddenBatchesRevokedAuthorizationAndLimitsRunNoHandlers() async throws {
        let recorder = Recorder()
        let handlers = stubs(recorder)
        let first = try parserReply(parallel)
        for choice in [StoryToolChoice.none, .function("get_branch_variables")] {
            let (draft, _) = try request(choice)
            await #expect(throws: Failure.unsupportedTools) {
                try await Transport.conversation(body: draft.body, tools: handlers) { _ in first }
            }
        }
        let (draft, saved) = try request(.required)
        let noCall = try parserReply(completed)
        await #expect(throws: Failure.toolCallingUnsupported) {
            try await Transport.conversation(body: draft.body, tools: handlers) { _ in noCall }
        }
        let unknown = try parserReply(parallel.replacingOccurrences(of: "list_worldbook_keys", with: "unknown"))
        await #expect(throws: Failure.unsupportedTools) {
            try await Transport.conversation(body: draft.body, tools: handlers) { _ in unknown }
        }
        await #expect(throws: Failure.toolRoundLimit) {
            try await Transport.conversation(body: draft.body, tools: handlers, maxToolRounds: 0, onRoundComplete: { _ in }) { _ in first }
        }
        var revoked = saved
        revoked.directStorySend = false
        await #expect(throws: StoryModelVaultError.self) {
            try await Transport.conversation(body: draft.body, tools: handlers, authorizeGeminiCall: {
                _ = try StoryModelVault.credential(for: draft.configuration, record: revoked, requireDirectApproval: true)
            }, onRoundComplete: { _ in }) { _ in first }
        }
        let performed = await recorder.snapshot()
        #expect(performed.isEmpty)
    }

    @Test func capabilityDiagnosticsSeparateCatalogFromGenerationAndRedactDetails() async throws {
        let (draft, _) = try request(.auto)
        let diagnosis = try await StoryModelHealthChecker.check(.chat, endpoint: draft.endpoint.absoluteString, model: draft.model,
                                                                 approvedLANEndpoint: nil, runtime: draft.configuration.runtime) { _ in
            [draft.model]
        }
        #expect(diagnosis.status == .ok && diagnosis.detail.contains("尚未验证生成"))
        let unsupported = #"{"error":{"message":"functionDeclarations not supported: fake-sensitive-field"}}"#
        await #expect(throws: Failure.toolCallingUnsupported) {
            try await receive(unsupported, at: draft.endpoint, stream: false, status: 400)
        }
        let unclassified = #"{"error":{"message":"invalid request: fake-sensitive-field"}}"#
        await #expect(throws: Failure.http(400)) {
            try await receive(unclassified, at: draft.endpoint, stream: false, status: 400)
        }
        let display = StoryAuxiliaryModelFailure.safeMessage(for: Failure.toolCallingUnsupported)
        #expect(!display.contains("fake-sensitive-field"))
    }
}
