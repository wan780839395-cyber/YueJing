import Foundation
import Testing
@testable import ReaderDomain

struct StoryVirtualStreamTests {
    private typealias Object = [String: Any]
    private let modern = Data(#"{"model":"fixture","messages":[{"role":"user","content":"go"}],"tools":[{"type":"function","function":{"name":"lookup"}}],"tool_choice":{"type":"function","function":{"name":"lookup"}}}"#.utf8)
    private let old = Data(#"{"model":"fixture","messages":[{"role":"user","content":"go"}],"functions":[{"name":"lookup"}],"function_call":"auto"}"#.utf8)
    private let legacyReply = #"{"choices":[{"message":{"content":null,"function_call":{"name":"lookup","arguments":"{}"}},"finish_reason":"function_call"}]}"#

    private actor Probe {
        private(set) var count = 0
        func hit() -> String { count += 1; return "done" }
    }

    private func reply(_ raw: String, stream: Bool = false) throws -> StoryModelReply {
        var parser = StoryModelSSEParser(format: stream ? .stream : .json, allowsTools: true)
        for byte in raw.utf8 { _ = try parser.feed(byte) }
        return try parser.finishReply()
    }

    @Test func oldFunctionDeltasUseOneNamedResultAndNoInventedWireID() async throws {
        let first = #"{"choices":[{"delta":{"function_call":{"name":"look","arguments":"{\"id\":"}}}]}"#
        let last = #"{"choices":[{"delta":{"function_call":{"name":"up","arguments":"2}"}},"finish_reason":"function_call"}]}"#
        let parsed = try reply("data: \(first)\n\ndata: \(last)\n\ndata: [DONE]\n\n", stream: true)
        #expect(parsed.calls.count == 1 && parsed.calls.first?.legacy == true)
        for input in [old, modern] {
            let probe = Probe()
            let lookup = StoryBoundTool(name: "lookup") { data in
                #expect(String(decoding: data, as: UTF8.self) == #"{"id":2}"#)
                return await probe.hit()
            }
            var requests = 0
            let text = try await StoryModelTransport.conversation(body: input, tools: [lookup]) { body in
                requests += 1
                if requests == 1 { return parsed }
                let root = try #require(try JSONSerialization.jsonObject(with: body) as? Object)
                #expect(root["tools"] == nil && root["tool_choice"] == nil)
                #expect(root["function_call"] as? String == "auto")
                #expect((root["functions"] as? [Object])?.first?["name"] as? String == "lookup")
                let messages = try #require(root["messages"] as? [Object])
                let action = try #require(messages.dropLast().last)
                #expect(action["tool_calls"] == nil && action["role"] as? String == "assistant")
                #expect((action["function_call"] as? Object)?["name"] as? String == "lookup")
                #expect(messages.last?["role"] as? String == "function")
                #expect(messages.last?["name"] as? String == "lookup")
                #expect(messages.last?["tool_call_id"] == nil && messages.last?["content"] as? String == "done")
                return StoryModelReply(text: "complete", calls: [])
            }
            #expect(text == "complete" && requests == 2)
            #expect(await probe.count == 1)
        }
    }

    @Test func bridgedLegacyReplyKeepsModelConfirmationAndDropsScriptDeclarationsBeforeContinuation() async throws {
        let config = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!, model: "fixture")
        let room = UUID(), original = modern, legacy = legacyReply
        let probe = Probe()
        let result = try await StoryBridgedToolConversation.complete(sessionID: room, configuration: config, body: original,
            tools: [StoryBoundTool(name: "lookup") { _ in await probe.hit() }], requireDirectApproval: true, limit: 1,
            executor: { id, current, body, names, approval, _ in
                #expect(id == room && current == config && approval && names == ["lookup"])
                if body == original {
                    let changed = Data(#"{"model":"fixture","functions":[{"name":"lookup"},{"name":"helper"}],"function_call":{"name":"lookup"},"api_key":"discard"}"#.utf8)
                    let merge = StoryToolCoordinationGuard.reconcile(originalBody: body, pluginBody: changed,
                        nativeToolNames: names, registeredScriptTools: ["helper"])
                    #expect(!merge.disablesNativeToolLoop)
                    let parsed = try StoryVirtualResponseParser.validatedResponse(rawBody: legacy, contentType: nil, allowsTools: true)
                    try StoryToolCoordinationGuard.validateCalls(parsed.toolCalls, in: merge.mergedBody, originalBody: body)
                    return .init(text: parsed.text, rawCalls: parsed.toolCalls,
                        reconciledBody: StoryToolCoordinationGuard.nativeFollowUpBody(merge.mergedBody, scriptTools: ["helper"]))
                }
                let request = String(decoding: body, as: UTF8.self)
                #expect(!request.contains("helper") && !request.contains("discard"))
                let root = try #require(try JSONSerialization.jsonObject(with: body) as? Object)
                #expect((root["messages"] as? [Object])?.last?["role"] as? String == "function")
                return .init(text: "ok")
            }, partial: { _ in })
        #expect(result == "ok")
        #expect(await probe.count == 1)
    }

    @Test func mixedUnauthorizedOrIncompleteFunctionRequestsNeverInvokeABoundHandler() async throws {
        let stream = "data: " + #"{"choices":[{"delta":{"function_call":{"name":"lookup","arguments":"{}"}}}]}"# + "\n\n"
        let other = "data: " + #"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"a"}]},"finish_reason":"tool_calls"}]}"# + "\n\n"
        #expect(throws: StoryModelTransportError.malformed) { try reply(stream + other, stream: true) }
        #expect(throws: StoryModelTransportError.truncated) { try reply(stream, stream: true) }
        #expect(throws: StoryModelTransportError.unsupportedTools) {
            try StoryVirtualResponseParser.validatedResponse(rawBody: legacyReply, contentType: nil, allowsTools: false)
        }
        let calls = try reply(legacyReply).calls
        let probe = Probe()
        let tool = StoryBoundTool(name: "lookup") { _ in await probe.hit() }
        let blocked = [
            #"{"messages":[],"tools":[],"functions":[{"name":"lookup"}]}"#,
            #"{"messages":[],"functions":[{"name":"lookup"}],"function_call":"none"}"#,
            #"{"messages":[],"tools":[{"function":{"name":"lookup"}}],"tool_choice":"none"}"#,
            #"{"messages":[],"functions":[{"name":"lookup"}],"function_call":{"name":"other"}}"#,
            #"{"messages":[],"functions":[{"name":"other"}]}"#, #"{"messages":[]}"#
        ]
        for input in blocked {
            await #expect(throws: StoryModelTransportError.unsupportedTools) {
                try await StoryModelTransport.appendToolRoundMessages(body: Data(input.utf8), replyText: "", calls: calls, tools: [tool])
            }
        }
        let none = StoryToolCoordinationGuard.reconcile(originalBody: Data(blocked[1].utf8), pluginBody: modern, nativeToolNames: ["lookup"])
        #expect(none.disablesNativeToolLoop && StoryToolCoordinationGuard.nativeToolNames(fromBody: none.mergedBody).isEmpty)
        #expect(await probe.count == 0)
    }
    @Test func signedModernCallsStayWithTheOriginalInvocationOnly() async throws {
        let first = #"{"choices":[{"delta":{"reasoning_content":"secret</thinking>hidden","tool_calls":[{"index":1,"id":"b","function":{"name":"lookup","arguments":"{}"}},{"index":0,"id":"a","function":{"name":"lookup","arguments":"{"}}]}}]}"#
        let last = #"{"choices":[{"delta":{"content":"visible","tool_calls":[{"index":0,"function":{"arguments":"}"},"extra_content":{"google":{"thought_signature":"c2ln","other":"discard"},"vendor":{"token":"discard"}}}]},"finish_reason":"tool_calls"}]}"#
        let response = try StoryVirtualResponseParser.validatedResponse(rawBody: "data: \(first)\n\ndata: \(last)\n\n",
                                                                        contentType: "text/event-stream", allowsTools: true)
        #expect(!response.text.contains("c2ln"))
        #expect(response.toolCalls.compactMap(\.thoughtSignature) == ["c2ln"])
        let calls = response.toolCalls.map(\.wireCall)
        let body = try await StoryModelTransport.appendToolRoundMessages(body: modern, replyText: response.text,
            calls: calls, tools: [StoryBoundTool(name: "lookup") { _ in "result" }])
        let text = String(decoding: body, as: UTF8.self)
        #expect(text.contains("visible") && !text.contains("secret") && !text.contains("hidden") && !text.contains("discard"))
        let request = try #require(try JSONSerialization.jsonObject(with: body) as? Object)
        let messages = try #require(request["messages"] as? [Object])
        let action = try #require(messages.first { $0["role"] as? String == "assistant" })
        let batch = try #require(action["tool_calls"] as? [Object])
        #expect(batch.compactMap { $0["id"] as? String } == ["a", "b"])
        #expect(messages.compactMap { $0["tool_call_id"] as? String } == ["a", "b"])
        let extra = try #require(batch.first?["extra_content"] as? Object)
        #expect((extra["google"] as? Object)?["thought_signature"] as? String == "c2ln")
        #expect(batch.last?["extra_content"] == nil)
        let exposed = StoryToolCoordinationGuard.prepareVirtualPluginRequestBody(body)
        let plugin = String(decoding: exposed, as: UTF8.self)
        #expect(!plugin.contains("c2ln") && !plugin.contains("thought_signature"))
        func merged(_ visible: String) -> String {
            let result = StoryToolCoordinationGuard.reconcile(originalBody: body, pluginBody: Data(visible.utf8), nativeToolNames: ["lookup"])
            return String(decoding: result.mergedBody, as: UTF8.self)
        }
        #expect(merged(plugin).contains("c2ln"))
        #expect(!merged(plugin.replacingOccurrences(of: "fixture", with: "other")).contains("c2ln"))
        #expect(!merged(plugin.replacingOccurrences(of: "visible", with: "changed")).contains("c2ln"))
    }

    @Test func repeatedOrMismatchedToolFragmentsAreNotReplayed() throws {
        let first = #"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c","function":{"name":"lookup","arguments":"{}"},"extra_content":{"google":{"thought_signature":"first"}}}]}}]}"#
        let next = #"{"choices":[{"delta":{"tool_calls":[{"index":0,"extra_content":{"google":{"thought_signature":"other"}}}]},"finish_reason":"tool_calls"}]}"#
        #expect(throws: StoryModelTransportError.malformed) {
            try reply("data: \(first)\n\ndata: \(next)\n\n", stream: true)
        }
        let wrong = legacyReply.replacingOccurrences(of: #""finish_reason":"function_call""#, with: #""finish_reason":"tool_calls""#)
        #expect(throws: StoryModelTransportError.malformed) { try reply(wrong) }
        let input = try reply(legacyReply)
        let duplicate = input.calls + input.calls
        let root = try #require(try JSONSerialization.jsonObject(with: old) as? Object)
        #expect(throws: StoryModelTransportError.unsupportedTools) {
            try StoryChatToolWire(root).check(duplicate, requireDeclarations: true)
        }
    }

    @Test func retryAdviceAcceptsHTTPDatesOrDecimalSecondsOnly() {
        let date = "Wed, 21 Oct 2015 07:28:00 GMT"
        #expect(StoryModelTransport.safeRetryAfter(date) == date)
        #expect(StoryModelTransport.safeRetryAfter("\t 0 ") == "0")
        #expect(StoryModelTransport.safeRetryAfter("30") == "30")
        #expect(StoryModelTransport.safeRetryAfter(nil) == nil)
        for value in ["", " ", "-1", "1.5", "1\r\nX-Untrusted: data", "invalid",
                      "Wed, 31 Feb 2015 07:28:00 GMT", "Fri, 21 Oct 2015 07:28:00 GMT"] {
            #expect(StoryModelTransport.safeRetryAfter(value) == nil)
        }
    }
}
