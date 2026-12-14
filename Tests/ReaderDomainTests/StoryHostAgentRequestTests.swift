import Foundation
import Testing
@testable import ReaderDomain

struct StoryHostAgentRequestTests {
    private typealias Object = [String: Any]
    private typealias Request = StoryHostAgentRequest
    private let config = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!,
                                                  model: "bound", runtime: .init(streamEnabled: true))
    private let first: Object = ["role": "user", "content": "inventory"]
    private let signedReply = #"{"model":"provider-private","choices":[{"message":{"role":"assistant","content":null,"reasoning_content":"secret","tool_calls":[{"id":"call-1","type":"function","function":{"name":"list_books","arguments":"{}"},"extra_content":{"google":{"thought_signature":"sealed","other":"private"}}}]},"finish_reason":"tool_calls"}]}"#

    private func request(_ fields: Object = [:], config: StoryModelConfiguration? = nil,
                         allow: Bool = false, previous: Request.Continuation? = nil) throws -> Request {
        let tool: Object = ["type": "function", "function": [
            "name": "list_books", "parameters": ["type": "object", "properties": Object()] as Object
        ] as Object]
        var input: Object = ["model": "bound", "messages": [first], "tools": [tool], "tool_choice": "auto",
                             "stream": false, "n": 1, "temperature": 0.4, "max_tokens": 217,
                             "chat_completion_source": "openai", "custom_prompt_post_processing": "",
                             "enable_web_search": false, "request_images": false, "router_unicode_input": ["user_floor": 0]]
        input.merge(fields) { _, replacement in replacement }
        return try Request(payload: JSONSerialization.data(withJSONObject: input), configuration: config ?? self.config,
                           allowCustomEndpoint: allow, previous: previous)
    }

    private func reply(_ raw: String, to request: Request) throws -> Request.Response {
        try request.response(status: 200, mime: "application/json", retryAfter: nil, data: Data(raw.utf8))
    }

    private func message(_ response: Request.Response) throws -> Object {
        let envelope = try #require(try JSONSerialization.jsonObject(with: Data(response.json.utf8)) as? Object)
        let body = try #require(envelope["body"] as? Object)
        let choices = try #require(body["choices"] as? [Object])
        return try #require(choices.first?["message"] as? Object)
    }

    @Test func parametersAndURLAreAssertionsOnlyAndBodyIsTheFinalNonStreamingPayload() throws {
        let fields: Object = ["reverse_proxy": "https://fixture.invalid/v1", "proxy_password": "", "seed": -1]
        let call = try request(fields, allow: true)
        let root = try #require(try JSONSerialization.jsonObject(with: call.body) as? Object)
        #expect(Set(root.keys) == Set(["messages", "model", "tools", "tool_choice", "n", "stream",
                                      "temperature", "max_tokens", "seed"]))
        #expect(root["stream"] as? Bool == false && root["model"] as? String == "bound")
        #expect(root["temperature"] as? Double == 0.4 && root["max_tokens"] as? Int == 217)
        #expect(try StoryModelWire.encode(configuration: config, body: call.body) == call.body)
        #expect(throws: StoryHostGenerationRequest.Failure.disabled) { try request(fields) }
        let wrong: [Object] = [
            ["reverse_proxy": "https://external.invalid"], ["custom_url": "https://fixture.invalid/v1?x=1"],
            ["proxy_password": "blocked"], ["custom_include_headers": "{}"], ["api_key": "blocked"],
            ["model": "different"], ["enable_web_search": true], ["stream": 0], ["stream": "true"],
            ["n": true], ["n": 2], ["temperature": false], ["max_tokens": "300"], ["extra": "test"],
            ["router_unicode_input": ["user_floor": -1]], ["tool_choice": "required", "tools": []], ["functions": []]
        ]
        for input in wrong {
            #expect(throws: (any Error).self) { try request(input, allow: true) }
        }
        var text = config
        text.runtime.protocolSettings.kind = .text
        #expect(throws: StoryModelWireError.unsupportedBridge) { try request(config: text) }
    }

    @Test func independentAgentUsesBoundGeminiOrToolFreeTextWithoutChangingReviewAuthority() throws {
        var selected = config
        selected.runtime.protocolSettings.kind = .gemini
        let agent = try request(config: selected)
        let native = try #require(try JSONSerialization.jsonObject(with: agent.body) as? Object)
        #expect(native["contents"] != nil && native["tools"] != nil && native["messages"] == nil)
        #expect(agent.matches(selected) && !agent.matches(config))
        selected.runtime.protocolSettings.kind = .text
        let text = try request(["tools": [Object]()], config: selected)
        let payload = try #require(try JSONSerialization.jsonObject(with: text.body) as? Object)
        #expect((payload["prompt"] as? String)?.contains("inventory") == true && payload["tools"] == nil)
        #expect(payload["stream"] as? Bool == false)
        let projected = try reply(#"{"choices":[{"message":{"role":"assistant","content":"result"},"finish_reason":"stop"}]}"#, to: text)
        #expect(try message(projected)["content"] as? String == "result")
        #expect(throws: StoryModelWireError.unsupportedBridge) { try request(config: selected) }
    }

    @Test func independentReviewChecksFinalChoiceForBufferedStreamingAndLegacyCalls() throws {
        let stream = try request(["stream":true, "tool_choice":"required"])
        let sent = try #require(try JSONSerialization.jsonObject(with: stream.body) as? Object)
        #expect(sent["stream"] as? Bool == true && sent["tool_choice"] as? String == "required")
        let validated = try reply(signedReply, to: stream)
        #expect(!validated.json.contains("sealed") && !validated.json.contains("secret"))
        let plain = #"{"choices":[{"message":{"role":"assistant","content":"plain"},"finish_reason":"stop"}]}"#
        #expect(throws: StoryModelTransportError.unsupportedTools) { try reply(plain, to: stream) }
        let disabled = try request(["tool_choice":"none"])
        #expect(throws: StoryModelTransportError.unsupportedTools) { try reply(signedReply, to: disabled) }
        #expect(try message(reply(plain, to: disabled))["content"] as? String == "plain")
        let targeted = try request(["tool_choice":["type":"function","function":["name":"list_books"]] as Object])
        #expect(try message(reply(signedReply, to: targeted))["tool_calls"] != nil)
        let definition: Object = ["name":"browse","parameters":["type":"object"]]
        let payload: Object = ["model":"bound","functions":[definition],"function_call":["name":"browse"],"messages":[first]]
        let legacy = try Request(payload: JSONSerialization.data(withJSONObject: payload), configuration: config,
                                 allowCustomEndpoint: false)
        let called = #"{"choices":[{"message":{"role":"assistant","function_call":{"name":"browse","arguments":"{}"}},"finish_reason":"function_call"}]}"#
        let clean = try message(reply(called, to: legacy))
        #expect(clean["function_call"] != nil && clean["tool_calls"] == nil)
        var continuation = payload
        let answer: Object = ["role":"function","name":"browse","content":"result"]
        continuation["messages"] = [first,clean,answer]
        let follow = try Request(payload: JSONSerialization.data(withJSONObject: continuation), configuration: config,
                                 allowCustomEndpoint: false)
        #expect(!String(decoding: follow.body, as: UTF8.self).contains("legacy_function_call"))
        continuation["messages"] = [first,clean]
        #expect(throws: StoryHostGenerationRequest.Failure.messages) {
            try Request(payload: JSONSerialization.data(withJSONObject: continuation), configuration: config,
                        allowCustomEndpoint: false)
        }
    }

    @Test func signedRepliesStayNativeAndOnlyReturnToTheSamePrefixAndCredential() throws {
        let call = try request()
        let response = try reply(signedReply, to: call)
        #expect(!response.json.contains("private") && !response.json.contains("secret") && !response.json.contains("sealed"))
        let action = try message(response)
        let tool: Object = ["role": "tool", "tool_call_id": "call-1", "content": "result"]
        let fields: Object = ["messages": [first, action, tool]]
        let next = try request(fields, previous: response.continuation)
        let wire = String(decoding: next.body, as: UTF8.self)
        #expect(wire.contains("sealed") && wire.contains("result") && !wire.contains("secret") && !wire.contains("private"))
        #expect(throws: StoryModelTransportError.malformed) { try reply(signedReply, to: next) }
        let noLink = try request(fields)
        #expect(!String(decoding: noLink.body, as: UTF8.self).contains("sealed"))
        var changed = config
        changed.embeddingBindingID = UUID()
        #expect(!call.matches(changed))
        let switched = try request(fields, config: changed, previous: response.continuation)
        #expect(!String(decoding: switched.body, as: UTF8.self).contains("sealed"))
        let other: Object = ["role": "user", "content": "modified"]
        #expect(throws: StoryHostGenerationRequest.Failure.messages) {
            try request(["messages": [other, action, tool]], previous: response.continuation)
        }
        let replacement: Object = ["name": "list_books", "description": "changed", "parameters": ["type": "object"]]
        let changedTool: Object = ["type": "function", "function": replacement]
        #expect(throws: StoryHostGenerationRequest.Failure.messages) {
            try request(["messages": [first, action, tool], "tools": [changedTool]], previous: response.continuation)
        }
    }

    @Test func orphanDuplicateInjectedOrUndeclaredToolCallsNeverStartAnotherExchange() throws {
        let call = try request()
        let action = try message(reply(signedReply, to: call))
        let tool: Object = ["role": "tool", "tool_call_id": "call-1", "content": "{}"]
        let wrong: Object = ["role": "tool", "tool_call_id": "call-2", "content": "{}"]
        var extra = action
        var calls = try #require(action["tool_calls"] as? [Object])
        calls[0]["signature"] = "from-page"
        extra["tool_calls"] = calls
        for rows in [[first, action], [first, action, wrong], [tool], [first, action, tool, tool],
                     [first, action, first, tool], [first, extra, tool], [first, action, tool, action, tool]] {
            #expect(throws: StoryHostGenerationRequest.Failure.messages) { try request(["messages": rows]) }
        }
        for raw in [signedReply.replacingOccurrences(of: "list_books", with: "unlisted"),
                    signedReply.replacingOccurrences(of: "call-1", with: " "),
                    signedReply.replacingOccurrences(of: #""arguments":"{}""#, with: #""arguments":"[]""#),
                    signedReply.replacingOccurrences(of: #""finish_reason":"tool_calls""#, with: #""finish_reason":"stop""#)] {
            #expect(throws: (any Error).self) { try reply(raw, to: call) }
        }
        let split = #"{"choices":[{"message":{"role":"assistant","tool_calls":[{"index":0,"type":"function","id":"a","function":{"name":"list_","arguments":"{"}},{"index":0,"type":"function","id":"b","function":{"name":"books","arguments":"}"}}]},"finish_reason":"tool_calls"}]}"#
        #expect(throws: StoryModelTransportError.malformed) { try reply(split, to: call) }
    }

    @Test func compactionUsesAnExplicitlyEmptyToolListAndSafeStatusOnly() throws {
        let call = try request(["tools": []])
        let root = try #require(try JSONSerialization.jsonObject(with: call.body) as? Object)
        #expect(root["tools"] == nil && root["tool_choice"] == nil)
        #expect(throws: StoryModelTransportError.unsupportedTools) { try reply(signedReply, to: call) }
        let answer = try reply(#"{"choices":[{"message":{"role":"assistant","content":"done","reasoning_content":"other"},"finish_reason":"stop"}]}"#, to: call)
        #expect(try message(answer)["content"] as? String == "done")
        #expect(!answer.json.contains("other"))
        #expect(throws: StoryModelTransportError.truncated) {
            try call.response(status: 206, mime: "application/json", retryAfter: nil, data: Data())
        }
        let error = try call.response(status: 429, mime: "application/json", retryAfter: "17", data: Data("private".utf8))
        #expect(!error.json.contains("private") && error.json.contains("429") && error.json.contains("17"))
        let unsafe = try call.response(status: 503, mime: "text/plain", retryAfter: "url=private", data: Data())
        #expect(!unsafe.json.contains("retryAfter") && !unsafe.json.contains("private"))
    }

    @Test func standaloneTextRequestsCheckAllTargetAliasesAndRejectCredentialFields() throws {
        let valid: Object = ["reverse_proxy": "https://fixture.invalid/v1", "model": "bound", "proxy_password": ""]
        let call = try StoryHostGenerationRequest(["prompt": "go", "customAPI": valid])
        let data = try call.body(for: config, allowCustomEndpoint: true)
        #expect(!String(decoding: data, as: UTF8.self).contains("fixture.invalid"))
        let blocked: [Object] = [["url": "https://other.invalid/v1"], ["proxy_password": "x"], ["headers": [:]],
                                 ["custom_include_body": "{}"], ["api_key": "private"], ["other": true]]
        for option in blocked {
            let custom = valid.merging(option) { _, new in new }
            #expect(throws: StoryHostGenerationRequest.Failure.target) {
                try StoryHostGenerationRequest(["prompt": "go", "customAPI": custom])
            }
        }
    }
}
