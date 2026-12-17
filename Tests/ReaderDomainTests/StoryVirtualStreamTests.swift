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

    // A fetch hook cannot replace the signed assistant content and induce a
    // side effect before the adapter rejects the manufactured continuation.
    @Test func alteredGeminiBatchCannotWriteBeforeItsContinuationIsRejected() async throws {
        let config = StoryModelConfiguration(endpoint: try #require(URL(string: "https://fixture.invalid/v1beta")),
            model: "fixture", runtime: .init(streamEnabled: false, protocolSettings: .init(kind: .gemini)))
        let original = modern, probe = Probe()
        await #expect(throws: StoryModelWireError.unsupportedBridge) {
            try await StoryBridgedToolConversation.complete(sessionID: UUID(), configuration: config, body: original,
                tools: [.init(name: "lookup") { _ in await probe.hit() }], requireDirectApproval: false, limit: 1,
                executor: { _, current, bytes, _, _, _ in
                    let adapter = try StoryTavernWireAdapter(configuration: current, chat: bytes,
                                                            history: StoryTavernWireHistory.current)
                    let call = StoryToolCall(id: "one", name: "lookup", arguments: "{}")
                    let part = StoryGeminiPart(text: nil, thought: nil, signature: "signature", call: call)
                    let packet = try adapter.finish(.init(text: "", calls: [call], geminiParts: [part]))
                    let parsed = try StoryVirtualResponseParser.validatedResponse(
                        rawBody: String(decoding: packet, as: UTF8.self), contentType: nil, allowsTools: true)
                    return .init(text: "display", rawCalls: parsed.toolCalls, nativeContinuationText: "forged")
                }, partial: { _ in })
        }
        #expect(await probe.count == 0)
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

    @Test func onlyCalledToolsNeedALiveHandlerAndScriptDeclarationsLeaveNativeFollowUp() throws {
        let input = Data(#"{"messages":[{"role":"user","content":"go"}],"tools":[{"function":{"name":"lookup"}}],"tool_choice":"auto"}"#.utf8)
        let edited = Data(#"""
        {"messages":[{"role":"user","content":"go"}],"tools":[
          {"function":{"name":"lookup"}},{"function":{"name":"verse"}},
          {"function":{"name":"background"}}],"tool_choice":"auto"}
        """#.utf8)
        let result = StoryToolCoordinationGuard.reconcile(originalBody: input, pluginBody: edited,
                                                          nativeToolNames: ["lookup"], registeredScriptTools: ["verse"])
        #expect(!result.disablesNativeToolLoop && result.nativeToolsPreserved)
        let empty = StoryToolCoordinationGuard.reconcile(originalBody: input, pluginBody: Data(#"{"tools":[]}"#.utf8),
                                                         nativeToolNames: ["lookup"])
        #expect(StoryToolCoordinationGuard.nativeToolNames(fromBody: empty.mergedBody).isEmpty)
        let plan = try StoryTurnToolPolicy(original: input, final: result.mergedBody,
                                           native: ["lookup"], registered: ["verse"])
        let json = #"{"choices":[{"message":{"role":"assistant","reasoning_content":"hidden","tool_calls":[{"id":"a","type":"function","function":{"name":"verse","arguments":"{\"line\":\"north\"}"}}]},"finish_reason":"tool_calls"}]}"#
        let packet = try StoryVirtualResponseParser.validatedResponse(rawBody: json, contentType: "application/json",
                                                                     allowsTools: true, includeReasoning: false)
        let route = try plan.resolve(packet)
        #expect(route.owner == .script && route.outcome.toolCalls.map(\.name) == ["verse"])
        #expect(route.outcome.text.isEmpty && route.formatted.isEmpty)
        let legacy = try StoryVirtualResponseParser.validatedResponse(rawBody: legacyReply, contentType: nil, allowsTools: true)
        #expect(try plan.resolve(legacy).owner == .native)
        let next = try #require(StoryToolCoordinationGuard.nativeFollowUpBody(result.mergedBody, scriptTools: plan.nonNativeNames))
        #expect(StoryToolCoordinationGuard.nativeToolNames(fromBody: next) == ["lookup"])
        let unknown = StoryVirtualResponseParser.ParsedCall(id: "b", name: "background", arguments: "{}")
        let both = packet.toolCalls + [unknown]
        let trace = StoryRequestTrace(kind: .chat)
        #expect(throws: StoryModelTransportError.unsupportedTools) {
            try plan.resolve(.init(text: "", toolCalls: both), trace: trace)
        }
        #expect(trace.evidence().code == .unregistered && trace.evidence().owner == .unknown)
        let preserved = StoryRequestTrace(kind: .chat)
        let text = try plan.resolve(.init(text: "Independent story.", toolCalls: both), trace: preserved)
        preserved.step(.commit)
        #expect(preserved.evidence().stage == .tools && preserved.evidence().code == .savedTextOnly)
        #expect(text.textOnly && text.outcome.toolCalls.isEmpty && text.outcome.text == "Independent story.")
        for unusable in ["<thinking>unfinished", "<think>internal</think>", "{", unknown.arguments] {
            #expect(throws: StoryModelTransportError.unsupportedTools) {
                try plan.resolve(.init(text: unusable, toolCalls: both))
            }
        }
        let unknownName = StoryVirtualResponseParser.ParsedCall(id: "b", name: "not_declared", arguments: "{}")
        let isolated = try plan.resolve(.init(text: "A complete answer.", toolCalls: [unknownName]))
        #expect(isolated.textOnly && isolated.outcome.text == "A complete answer." && isolated.outcome.toolCalls.isEmpty)
        #expect(throws: StoryModelTransportError.unsupportedTools) {
            try plan.resolve(.init(text: "", toolCalls: [unknownName]))
        }
    }

    @Test func disabledForcedConflictAndRestoredResponsesHaveDistinctAuthority() throws {
        let plain = Data(#"{"messages":[{"role":"user","content":"hello"}]}"#.utf8)
        let choice = Data(#"{"tools":[{"function":{"name":"return_text","parameters":{"type":"object","properties":{"line":{"type":"string"}},"required":["line"]}}}],"tool_choice":{"type":"function","function":{"name":"return_text"}}}"#.utf8)
        let prose = StoryVirtualResponseParser.Outcome(text: "returned", toolCalls: [])
        let call = StoryVirtualResponseParser.ParsedCall(id: "v", name: "return_text", arguments: #"{"line":"hello"}"#)
        let claimed = StoryVirtualResponseParser.Outcome(text: "", toolCalls: [call])
        let dynamic = try StoryTurnToolPolicy(original: plain, final: choice, native: [], registered: [])
        #expect(throws: StoryModelTransportError.unsupportedTools) { try dynamic.resolve(prose) }
        #expect(try dynamic.resolve(prose, restored: true).owner == .restored)
        #expect(throws: StoryModelTransportError.unsupportedTools) { try dynamic.resolve(claimed) }
        let wrapper = try StoryTurnToolPolicy(original: plain, final: choice, native: [], registered: [],
                                              formatOnly: ["return_text"])
        let result = try wrapper.resolve(claimed)
        #expect(result.owner == .wrapper && result.formatted == ["return_text"] && result.outcome.text.isEmpty)
        let wrong = StoryVirtualResponseParser.ParsedCall(id: "w", name: "return_text", arguments: #"{"line":7}"#)
        #expect(throws: StoryModelTransportError.unsupportedTools) { try wrapper.resolve(.init(text: "", toolCalls: [wrong])) }
        let original = try StoryTurnToolPolicy(original: choice, final: choice, native: ["return_text"], registered: [])
        #expect(throws: StoryModelTransportError.unsupportedTools) { try original.resolve(prose, restored: true) }
        #expect(throws: StoryModelTransportError.unsupportedTools) {
            try StoryTurnToolPolicy(original: choice, final: choice, native: ["return_text"], registered: ["return_text"])
        }
        #expect(throws: StoryModelTransportError.unsupportedTools) {
            try StoryTurnToolPolicy(original: plain, final: choice, native: [], registered: [], collisions: ["return_text"])
        }
        let off = Data(#"{"functions":[{"name":"return_text"}],"function_call":"none"}"#.utf8)
        let policy = try StoryTurnToolPolicy(original: plain, final: off, native: [], registered: ["return_text"])
        #expect(throws: StoryModelTransportError.unsupportedTools) { try policy.resolve(claimed) }
        #expect(try policy.resolve(prose).outcome == prose)
        let textWhenDisabled = try policy.resolve(.init(text: "Complete.", toolCalls: [call]))
        #expect(textWhenDisabled.textOnly && textWhenDisabled.owner == .disabled && textWhenDisabled.outcome.toolCalls.isEmpty)
        let required = Data(#"{"tools":[{"function":{"name":"return_text"}}],"tool_choice":"required"}"#.utf8)
        #expect(throws: StoryModelTransportError.unsupportedTools) {
            try StoryTurnToolPolicy(original: required, final: plain, native: [], registered: ["return_text"])
        }
    }

    // The player's first edit must never be applied in isolation because the
    // second invocation has a malformed character selector.
    @Test func nestedBatchConstraintsProtectScriptChatAndGeminiBeforeWriting() async throws {
        let input = Data(#"""
        {"model":"fixture","messages":[{"role":"user","content":"go"}],
         "tools":[{"type":"function","function":{"name":"rename_card","parameters":{
          "type":"object","required":["person"],"x-extra":"preserved","properties":{
           "person":{"$ref":"#/$defs/actor"},"mode":{"enum":[true,"keep"]},"note":{"type":["null","string"],"minLength":1}},
          "$defs":{"actor":{"type":"object","required":["ids"],"additionalProperties":false,
           "properties":{"ids":{"type":"array","minItems":1,"uniqueItems":true,
            "items":{"type":"integer","minimum":1,"exclusiveMaximum":9}}}}}}}},
          {"type":"function","function":{"name":"unused","parameters":{"type":"object","required":["anything"]}}}]}
        """#.utf8)
        let plan = try StoryTurnToolPolicy(original: input, final: input, native: [], registered: ["rename_card"])
        let first = StoryVirtualResponseParser.ParsedCall(id: "a", name: "rename_card",
            arguments: #"{"person":{"ids":[1,8]},"mode":true,"note":null,"custom":"allowed"}"#)
        let last = StoryVirtualResponseParser.ParsedCall(id: "b", name: "rename_card",
            arguments: #"{"person":{"ids":[2]},"mode":"keep"}"#)
        let allowed = try plan.resolve(.init(text: "", toolCalls: [first, last]))
        #expect(allowed.owner == .script && allowed.outcome.toolCalls.count == 2)
        let probe = Probe()
        let handlers = [StoryBoundTool(name: "rename_card") { _ in await probe.hit() }]
        let selected = StoryModelConfiguration(endpoint: try #require(URL(string: "https://fixture.invalid/v1beta")),
            model: "fixture", runtime: .init(streamEnabled: false, protocolSettings: .init(kind: .gemini)))
        let native = try StoryModelWire.encode(configuration: selected, body: input)
        for invalid in [#"{"person":{}}"#, #"{"person":{"ids":[]}}"#, #"{"person":{"ids":[2,2]}}"#,
                        #"{"person":{"ids":[true]}}"#, #"{"person":{"ids":[0]}}"#, #"{"person":{"ids":[1,9]}}"#,
                        #"{"person":{"ids":[2],"extra":0}}"#, #"{"person":{"ids":[2]},"mode":1}"#,
                        #"{"person":{"ids":[2]},"note":""}"#] {
            let batch = [first, .init(id: "b", name: "rename_card", arguments: invalid)]
            #expect(throws: StoryModelTransportError.unsupportedTools) {
                try plan.resolve(.init(text: "", toolCalls: batch))
            }
            let prose = try plan.resolve(.init(text: "门外传来脚步声。", toolCalls: batch))
            #expect(prose.textOnly && prose.outcome.text == "门外传来脚步声。" && prose.outcome.toolCalls.isEmpty)
            let calls = batch.map(\.wireCall)
            await #expect(throws: StoryModelTransportError.unsupportedTools) {
                try await StoryModelTransport.appendToolRoundMessages(body: input, replyText: "", calls: calls, tools: handlers)
            }
            let parts = calls.map { StoryGeminiPart(text: nil, thought: nil, signature: nil, call: $0) }
            await #expect(throws: StoryModelTransportError.unsupportedTools) {
                try await StoryGeminiTools.continuation(body: native, parts: parts, tools: handlers, authorize: {})
            }
        }
        #expect(await probe.count == 0)
        _ = try await StoryModelTransport.appendToolRoundMessages(body: input, replyText: "",
            calls: [first.wireCall, last.wireCall], tools: handlers)
        #expect(await probe.count == 2)
    }

    // A generated plugin can refer to its input through a flat table of
    // aliases. No truncation, stack-sized filter or silent bypass of bounds.
    @Test func longToolAliasesPreserveBothBoundsAndRejectCycles() throws {
        func policy(loop: Bool) throws -> StoryTurnToolPolicy {
            var nodes = [String: Any]()
            for index in 0..<4095 {
                nodes["v\(index)"] = ["$ref": "#/$defs/v\(index + 1)"]
            }
            if loop { nodes["v4095"] = ["$ref": "#/$defs/v0"] }
            else { nodes["v4095"] = ["type": "integer", "maximum": 5] as [String: Any] }
            let field: [String: Any] = ["$ref": "#/$defs/v0", "minimum": 2]
            let shape: [String: Any] = ["type": "object", "required": ["v"], "properties": ["v": field], "$defs": nodes]
            let tool: [String: Any] = ["name": "linked_value", "parameters": shape]
            let input = try JSONSerialization.data(withJSONObject: ["tools": [["type": "function", "function": tool] as [String: Any]]])
            return try StoryTurnToolPolicy(original: input, final: input, native: [], registered: ["linked_value"])
        }
        func answer(_ v: String) -> StoryVirtualResponseParser.Outcome {
            .init(text: "", toolCalls: [.init(id: "turn", name: "linked_value", arguments: "{\"v\":\(v)}")])
        }
        let linked = try policy(loop: false)
        let accepted = try linked.resolve(answer("3"))
        #expect(accepted.owner == .script && accepted.outcome.toolCalls.count == 1)
        for invalid in ["1", "6", "3.5"] {
            #expect(throws: StoryModelTransportError.unsupportedTools) { try linked.resolve(answer(invalid)) }
        }
        let cycle = try policy(loop: true)
        #expect(throws: StoryModelTransportError.unsupportedTools) { try cycle.resolve(answer("3")) }
    }

    @Test func invalidLaterArgumentsMixedOwnersAndRepeatedIDsNeverReachAHandler() throws {
        let input = Data(#"{"tools":[{"function":{"name":"lookup"}}]}"#.utf8)
        let final = Data(#"{"tools":[{"function":{"name":"lookup"}},{"function":{"name":"act","parameters":{"type":"object","required":["text"]}}}]}"#.utf8)
        let plan = try StoryTurnToolPolicy(original: input, final: final, native: ["lookup"], registered: ["act"])
        let valid = StoryVirtualResponseParser.ParsedCall(id: "a", name: "act", arguments: #"{"text":"ok"}"#)
        for next in [valid, .init(id: "b", name: "act", arguments: "{"), .init(id: "c", name: "act", arguments: "{}"),
                     .init(id: "d", name: "lookup", arguments: "{}")] {
            #expect(throws: StoryModelTransportError.unsupportedTools) {
                try plan.resolve(.init(text: "", toolCalls: [valid, next]))
            }
            let intact = try plan.resolve(.init(text: "The bell rang.", toolCalls: [valid, next]))
            #expect(intact.textOnly && intact.outcome.toolCalls.isEmpty && intact.outcome.text == "The bell rang.")
            #expect(throws: StoryModelTransportError.unsupportedTools) {
                try plan.resolve(.init(text: #"[ {"arguments":"unfinished"#, toolCalls: [valid, next]))
            }
        }
        for prose in ["[[第一幕]] 风穿过檐下。", #"["门外有人。"] 他轻声说。"#] {
            let answer = try StoryVirtualResponseParser.validatedResponse(
                rawBody: prose, contentType: "text/plain", allowsTools: true, includeReasoning: false)
            #expect(answer.text == prose && answer.toolCalls.isEmpty)
        }
        for raw in ["<think>only internal</think>", #"[{"arguments":"unfinished"}]"#,
                    #"[["not prose"]]"#, #"[[{"arguments":"unfinished"#,
                    #"{"arguments":"unfinished","content":"ambiguous"}"#,
                    #"{"choices":[{"message":{"content":"","reasoning_content":"not an answer"}}]}"#,
                    #"{"choices":[{"message":{"reasoning_content":"not an answer"},"finish_reason":"stop"}]}"#,
                    #"{"choices":[{"message":{"content":"half"},"finish_reason":"length"}]}"#] {
            #expect(throws: StoryModelTransportError.self) {
                try StoryVirtualResponseParser.validatedResponse(rawBody: raw, contentType: nil, allowsTools: true,
                                                                includeReasoning: false)
            }
        }
    }

    @Test func missingOrAmbiguousNativeHandlerStopsBeforeFirstActionAndIDsDoNotReplay() async throws {
        let first = StoryToolCall(id: "1", name: "first", arguments: "{}")
        let next = StoryToolCall(id: "2", name: "next", arguments: "{}")
        let probe = Probe()
        let tool = StoryBoundTool(name: "first") { _ in await probe.hit() }
        let absent = StoryBoundTool(name: "next", hasHandler: false) { _ in await probe.hit() }
        let input = Data(#"{"messages":[{"role":"user","content":"request"}],"tools":[{"function":{"name":"first"}},{"function":{"name":"next"}}]}"#.utf8)
        await #expect(throws: StoryToolExecutionError.missingHandler) {
            try await StoryModelTransport.appendToolRoundMessages(body: input, replyText: "", calls: [first, next],
                                                                  tools: [tool, absent])
        }
        await #expect(throws: StoryModelTransportError.unsupportedTools) {
            try await StoryModelTransport.appendToolRoundMessages(body: input, replyText: "", calls: [first],
                                                                  tools: [tool, tool])
        }
        for selection in [#"{"tool_choice":"required"}"#,
                          #"{"tool_choice":{"type":"function","function":{"name":"first"}}}"#,
                          #"{"function_call":{"name":"first"}}"#] {
            let trace = StoryRequestTrace(kind: .chat)
            await #expect(throws: StoryModelTransportError.toolCallingUnsupported) {
                try await StoryRequestTrace.$current.withValue(trace) {
                    try await StoryModelTransport.conversation(body: Data(selection.utf8), tools: [tool]) { _ in
                        .init(text: "plain", calls: [])
                    }
                }
            }
            let error = StoryModelTransportError.toolCallingUnsupported
            let info = trace.evidence(for: error)
            let failure = StoryAuxiliaryModelFailure(kind: .chat, sessionID: UUID(), taskName: "test", modelName: nil,
                                                      error: error, diagnostic: info)
            #expect(info.code == .selection && failure.message == info.failureMessage)
            #expect(StoryRequestTrace().evidence(for: error).code == .toolUnsupported)
        }
        #expect(await probe.count == 0)
        await #expect(throws: StoryModelTransportError.unsupportedTools) {
            try await StoryModelTransport.conversation(body: input, tools: [tool]) { _ in
                .init(text: "", calls: [first])
            }
        }
        #expect(await probe.count == 1)
    }

    @Test func provisionalNavigationCanRecoverOnceOnlyBeforeAnyScriptOrDispatch() {
        var gate = StoryVirtualGenerationEligibility()
        let id = UUID()
        func recover(_ target: UUID, neverStarted: Bool = true, unchanged: Bool = true,
                     delivery: StoryRequestDiagnostic.Delivery = .notSent) -> Bool {
            gate.recoverProvisionalNavigation(target, neverCommitted: neverStarted,
                                              unchanged: unchanged, delivery: delivery)
        }
        gate.begin(id)
        #expect(!recover(UUID()))
        #expect(!recover(id, neverStarted: false))
        #expect(!recover(id, unchanged: false))
        #expect(!recover(id, delivery: .unknown))
        #expect(!recover(id, delivery: .responded))
        #expect(recover(id))
        #expect(!recover(id))
        gate.bind(id, generation: .normal, page: "active")
        #expect(gate.rejection(id, generation: .normal, page: "stale") == .pageChanged)
        #expect(gate.rejection(id, generation: .swipe, page: "active") == .ticketExpired)
        let claimed = gate.claim(id, generation: .normal, page: "active")
        #expect(claimed && gate.rejection(id, generation: .normal, page: "active") == .busy)
        gate.finishRound(id, awaitingTool: false)
        #expect(!recover(id))
        gate.begin(id)
        gate.bind(id, generation: .normal, page: "already-booted")
        #expect(!recover(id))
    }

    @MainActor @Test func requestLogRecoversStageWithoutMovingSecretsIntoHistoryOrGuessingOldFailures() throws {
        let name = "StoryRequestTraceTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let legacy = StoryRequestLogCenter(defaults: defaults)
        let sensitive = NSError(domain: "https://secret.invalid/fixture", code: 917,
            userInfo: [NSLocalizedDescriptionKey: "private-argument-private-prose"])
        legacy.recordFailure(sessionID: nil, role: .chat, error: sensitive)
        let center = StoryRequestLogCenter(defaults: defaults)
        let chat = StoryRequestTrace(kind: .chat)
        #expect(chat.evidence(for: StoryModelVaultError.directSendNotApproved).code == .directApproval)
        #expect(chat.evidence(for: StoryGenerationError.budget).code == .sizeLimit)
        #expect(chat.evidence(for: StoryTurnError.storage).code == .localStorage)
        #expect(chat.evidence(for: StoryModelTransportError.responseTooLarge).code == .sizeLimit)
        let local = chat.evidence(for: StoryModelTransportError.http(502))
        #expect(local.httpStatus == nil && local.delivery == .notSent)
        #expect(chat.evidence(for: CancellationError()).code == .cancelled)
        chat.fail(.worldInfo, .eventTimeout)
        chat.fail(.handoff, .ticketExpired)
        let stopped = chat.evidence(for: CancellationError())
        #expect(stopped.stage == .worldInfo && stopped.code == .eventTimeout)
        center.recordFailure(sessionID: nil, role: .chat, error: StoryGenerationError.browserUnavailable, trace: chat)
        let pending = StoryRequestTrace(kind: .gemini)
        pending.dispatched()
        center.recordFailure(sessionID: nil, role: .script, error: sensitive, trace: pending)
        pending.received(429)
        center.recordFailure(sessionID: nil, role: .script, error: StoryModelTransportError.http(429), trace: pending)
        let response = StoryRequestTrace(kind: .chat)
        response.dispatched()
        response.received(200)
        let syntheticFailure = response.evidence(for: StoryModelTransportError.http(502))
        #expect(!syntheticFailure.failureMessage.contains("HTTP 200") && syntheticFailure.httpStatus == 200)
        response.tools(.conflict)
        response.fail(.tools, .ambiguous)
        center.recordFailure(sessionID: nil, role: .chat, error: sensitive, trace: response)
        let after = StoryRequestLogCenter(defaults: defaults).entries
        try #require(after.count == 5)
        #expect(after[0].diagnostic?.owner == .conflict && after[0].diagnostic?.httpStatus == 200)
        #expect(after[1].diagnostic?.delivery == .responded && after[1].diagnostic?.httpStatus == 429)
        #expect(after[2].diagnostic?.delivery == .unknown && after[2].diagnostic?.httpStatus == nil)
        #expect(after[2].diagnostic?.kind == .gemini)
        #expect(after[3].diagnostic?.stage == .worldInfo && after[3].diagnostic?.code == .eventTimeout)
        #expect(after[3].diagnostic?.delivery == .notSent && after[4].diagnostic == nil)
        let json = String(decoding: try #require(defaults.data(forKey: "story.requestLog.v1")), as: UTF8.self)
        #expect(!json.contains("secret.invalid") && !json.contains("private-") && !json.contains("https"))
        center.clearAll()
        #expect(StoryRequestLogCenter(defaults: defaults).entries.isEmpty)
    }

    // A player reopening diagnostics must see the failing callback and
    // delivery state, never a raw exception or a private extension address.
    @MainActor @Test func scriptDiagnosticsReopenWithTheFirstCauseAndOnlyObservedDelivery() throws {
        let name = "StoryScriptReceipts." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let room = UUID()
        let raw = "https://private.invalid/tool?key=private-fixture"
        let exception = NSError(domain: raw, code: 4, userInfo: [NSLocalizedDescriptionKey: "private-message"])
        let cause = StoryRequestDiagnostic.ScriptIssue(.event, source: .plugin, position: 2, reason: .type,
                                                        event: .parameters)
        let logs = StoryRequestLogCenter(defaults: defaults)
        let plugin = StoryPluginExecutionLogCenter(defaults: defaults)
        plugin.record(.init(sessionID: room, pluginID: StoryPluginExecutionEntry.browserKey(for: raw),
            pluginName: cause.origin, phase: .preGeneration, engine: .wkWebViewHost,
            status: .failed, detailSummary: cause.summary, scriptIssue: cause))
        let warning = StoryPluginExecutionEntry.uncommittedPreferences
        plugin.record(.init(sessionID: room, pluginID: "browser-preferences", pluginName: "插件设置",
            phase: .postReply, engine: .wkWebViewHost, status: .failed, detailSummary: warning))
        let legacy = StoryPluginExecutionEntry(sessionID: room, pluginID: "browser-preferences", pluginName: "插件设置",
            phase: .postReply, engine: .wkWebViewHost, status: .failed, detailSummary: raw)
        #expect(legacy.browserNotice == nil)
        let trace = StoryRequestTrace(kind: .chat)
        trace.fail(.handoff, .scriptFailure, script: cause)
        trace.fail(.commit, .workspaceChanged)
        logs.recordFailure(sessionID: room, role: .chat, error: exception, trace: trace)
        let stale = StoryRequestTrace(kind: .chat)
        stale.fail(.handoff, .workspaceChanged, script: .init(.lateWrite, reason: .changed))
        logs.recordFailure(sessionID: room, role: .chat, error: exception, trace: stale)
        for confirmed in [false, true] {
            let sent = StoryRequestTrace(kind: .chat)
            sent.dispatched(reasoningEffort: .low)
            if confirmed { sent.received(200) }
            sent.fail(.output, .outputFailed, script: .init(.output, source: .preset, reason: .reference))
            logs.recordFailure(sessionID: room, role: .chat, error: exception, trace: sent)
        }
        let reopened = StoryRequestLogCenter(defaults: defaults).entries
        try #require(reopened.count == 4)
        #expect(reopened[0].diagnostic?.delivery == .responded && reopened[0].diagnostic?.reasoningEffort == .low)
        #expect(reopened[1].diagnostic?.delivery == .unknown)
        #expect(reopened[2].diagnostic?.code == .workspaceChanged && reopened[2].diagnostic?.script?.reason == .changed)
        let first = try #require(reopened[3].diagnostic)
        #expect(first.script == cause && first.code == .scriptFailure && first.stage == .handoff)
        #expect(first.delivery == .notSent && first.reasoningEffort == nil)
        #expect(first.failureMessage.contains("未向模型发送") && first.failureMessage.contains("重新预览"))
        #expect(reopened[3].safeMessage.contains("请求参数就绪"))
        let receipts = StoryPluginExecutionLogCenter(defaults: defaults)
        let saved = receipts.latestEntry(forPluginID: raw, sessionID: room)
        #expect(saved?.scriptIssue == cause && saved?.browserNotice == cause.summary)
        #expect(receipts.latestEntry(forPluginID: "browser-preferences", sessionID: room)?.browserNotice == warning)
        for key in ["story.requestLog.v1", "story.pluginExecutionLog.v1"] {
            let bytes = try #require(defaults.data(forKey: key))
            let text = String(decoding: bytes, as: UTF8.self)
            #expect(!text.contains("private") && !text.contains("https") && !text.contains("fixture"))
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
