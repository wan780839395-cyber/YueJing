import Foundation
import Testing
@testable import ReaderDomain

struct StoryHostGenerationRequestTests {
    private typealias Object = [String: Any]
    private typealias Failure = StoryHostGenerationRequest.Failure
    private let messages = [["role": "system", "content": "Setting"], ["role": "user", "content": "First"],
                            ["role": "assistant", "content": "Reply"], ["role": "user", "content": "Last"]]

    private func config(_ kind: StoryModelProtocol = .chat, stream: Bool = true) throws -> StoryModelConfiguration {
        let path = try #require(StoryModelVault.normalizedEndpoint("https://fixture.invalid", kind: kind,
                                                                   model: "bound", streamEnabled: stream))
        return .init(endpoint: try #require(URL(string: path)), model: "bound",
                     runtime: .init(streamEnabled: stream, protocolSettings: .init(kind: kind, stopSequences: ["profile"])))
    }

    private actor Frames {
        var data = Data()
        var headers: [String] = []
        func append(_ chunk: Data) { data.append(chunk) }
        func begin(_ mime: String) { headers.append(mime) }
    }

    @Test func chatFacingAdapterReturnsOneAnswerForStreamingWholeAndBufferedReplies() async throws {
        let originals = messages
        for kind in [StoryModelProtocol.text, .gemini] {
            for stream in [true, false] {
                let selected = try config(kind, stream: stream)
                let chat: Object = ["model": "bound", "messages": originals, "stream": stream, "max_tokens": 80]
                let adapter = try StoryTavernWireAdapter(configuration: selected, chat: JSONSerialization.data(withJSONObject: chat))
                #expect(try StoryModelWire.encode(configuration: selected, body: adapter.body) == adapter.body)
                let payload = try #require(try JSONSerialization.jsonObject(with: adapter.body) as? Object)
                #expect(payload["messages"] == nil && payload[kind == .text ? "prompt" : "contents"] != nil)
                let packets = Frames()
                let writer = StoryTavernReplyWriter(adapter) { await packets.append($0) }
                await writer.partial("A")
                await writer.partial("A\u{301}")
                await writer.partial("A\u{301}")
                try await writer.finish(.init(text: "A\u{301}🌙", calls: []))
                let bytes = await packets.data
                let packet = String(decoding: bytes, as: UTF8.self)
                #expect(packet.components(separatedBy: "[DONE]").count == (stream ? 2 : 1))
                let decoded = try StoryVirtualResponseParser.validatedResponse(rawBody: packet, contentType: nil,
                    allowsTools: true, includeReasoning: false)
                #expect(decoded.text.utf8.elementsEqual("A\u{301}🌙".utf8) && decoded.toolCalls.isEmpty)
                // JSON returned by a gateway despite stream:true.
                let whole = kind == .gemini
                    ? #"{"candidates":[{"content":{"role":"model","parts":[{"thought":true,"text":"private"},{"text":"buffered"}]},"finishReason":"STOP"}]}"#
                    : #"{"choices":[{"index":0,"text":"buffered","finish_reason":"stop"}]}"#
                var parser = StoryModelSSEParser(format: .json, protocolKind: kind, includeReasoning: false)
                for byte in whole.utf8 { _ = try parser.feed(byte) }
                let projected = String(decoding: try adapter.finish(parser.finishReply()), as: UTF8.self)
                #expect(!projected.contains("private"))
                #expect(try StoryVirtualResponseParser.validatedResponse(rawBody: projected,
                    contentType: nil, allowsTools: false).text == "buffered")
            }
        }
    }

    @Test func mislabeledHTTPRepliesUseOneEnvelopeAndStillRequireACompleteAnswer() async throws {
        let url = try #require(URL(string: "https://fixture.invalid/unused"))
        func receive(_ value: String, kind: StoryModelProtocol, labeled mime: String) async throws -> StoryModelReply {
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                       headerFields: ["Content-Type": mime]))
            let (bytes, source) = AsyncStream<UInt8>.makeStream()
            for byte in value.utf8 { source.yield(byte) }
            source.finish()
            return try await StoryModelTransport.receiveReply(bytes, response: response, allowsTools: false,
                                                               includeReasoning: false, protocolKind: kind) { _ in }
        }
        for kind in [StoryModelProtocol.chat, .text, .gemini] {
            let whole: String
            switch kind {
            case .chat: whole = #"{"choices":[{"message":{"content":"光","reasoning_content":"private"},"finish_reason":"stop"}]}"#
            case .text: whole = #"{"choices":[{"text":"光","finish_reason":"stop"}]}"#
            case .gemini:
                whole = #"{"candidates":[{"content":{"role":"model","parts":[{"thought":true,"text":"private"},{"text":"光"}]},"finishReason":"STOP"}]}"#
            }
            let json = try await receive("\u{feff}\n" + whole, kind: kind, labeled: "text/event-stream")
            #expect(json.text == "光" && json.calls.isEmpty)
            let packet = kind == .chat ? whole.replacingOccurrences(of: "message", with: "delta") : whole
            let events = try await receive(": ping\r\n\r\ndata: \(packet)\r\n\r\ndata: [DONE]\r\n\r\n",
                                           kind: kind, labeled: "application/json")
            #expect(events.text == json.text && events.calls.isEmpty)
        }
        await #expect(throws: StoryModelTransportError.truncated) {
            try await receive("data: {\"choices\":[{\"text\":\"partial\"}]}\n\n",
                              kind: .text, labeled: "application/json")
        }
    }

    @Test func chatGatewayFramingPreservesStreamingAndConvertsOnlyMismatchedEnvelopes() async throws {
        let plain = #"{"choices":[{"index":0,"message":{"role":"assistant","content":"雾散了"},"finish_reason":"stop"}]}"#
        let stream = "data: " + #"{"choices":[{"delta":{"content":"雾散了"},"finish_reason":"stop","index":0}]}"# + "\n\ndata: [DONE]\n\n"
        for requested in [true, false] {
            for supplied in [true, false] {
                let received = Frames()
                let relay = StoryTavernChatFraming(stream: requested,
                    headers: { _, mime, _ in await received.begin(mime) }, chunk: { await received.append($0) })
                // Deliberately mislabel both replies. Use one byte chunks to
                // cover a UTF-8 scalar and a split SSE field name.
                await relay.begin(200, supplied ? "application/json" : "text/event-stream", nil)
                let source = supplied ? stream : plain
                for byte in source.utf8 { await relay.append(Data([byte])) }
                if requested && supplied { #expect(await received.data == Data(source.utf8)) }
                try await relay.finish()
                try await relay.finish()
                let output = await received.data
                let mime = requested ? "text/event-stream" : "application/json"
                #expect(await received.headers == [mime])
                if supplied == requested { #expect(output == Data(source.utf8)) }
                let reply = try StoryVirtualResponseParser.validatedResponse(rawBody: String(decoding: output, as: UTF8.self),
                    contentType: mime, allowsTools: true, includeReasoning: false)
                #expect(reply.text == "雾散了" && reply.toolCalls.isEmpty)
            }
        }
        let invoked = #"{"choices":[{"message":{"role":"assistant","content":null,"tool_calls":[{"type":"function","id":"call","function":{"name":"ink","arguments":"{}"}}]},"finish_reason":"tool_calls"}]}"#
        let received = Frames()
        let relay = StoryTavernChatFraming(stream: true, headers: { _, _, _ in }, chunk: { await received.append($0) })
        await relay.begin(200, "application/json", nil)
        await relay.append(Data(invoked.utf8))
        try await relay.finish()
        let output = await received.data
        let text = String(decoding: output, as: UTF8.self)
        let reply = try StoryVirtualResponseParser.validatedResponse(rawBody: text, contentType: nil, allowsTools: true)
        #expect(reply.toolCalls.map(\.name) == ["ink"] && reply.text.isEmpty)
        let included = try StoryVirtualResponseParser.validatedResponse(rawBody: plain, contentType: "text/event-stream", allowsTools: true)
        #expect(included.text == "雾散了")
        let incomplete = Frames()
        let reverse = StoryTavernChatFraming(stream: false, headers: { _, _, _ in }, chunk: { await incomplete.append($0) })
        await reverse.begin(200, "text/event-stream", nil)
        await reverse.append(Data("data: {\"choices\":[{\"delta\":{\"content\":\"partial\"}}]}\n\n".utf8))
        await #expect(throws: StoryModelTransportError.truncated) { try await reverse.finish() }
        #expect(await incomplete.data.isEmpty)
        for streaming in [true, false] {
            let partial = Frames()
            let rejected = StoryTavernChatFraming(stream: streaming, headers: { _, _, _ in },
                                                  chunk: { await partial.append($0) })
            await rejected.begin(206, "application/json", nil)
            await rejected.append(Data(plain.utf8))
            await #expect(throws: StoryModelTransportError.truncated) { try await rejected.finish() }
            #expect(await partial.data.isEmpty)
        }
    }

    @Test func geminiContinuationRestoresOnlyOriginalPartsForTheSameAccountAndPrefix() async throws {
        let selected = try config(.gemini)
        let chat = Data(#"""
        {"model":"bound","stream":true,"messages":[{"role":"user","content":"ask"}],"tools":[
          {"type":"function","function":{"name":"visit","parameters":{"type":"object"}}}],"tool_choice":"required"}
        """#.utf8)
        let session = StoryTavernWireHistory()
        let adapter = try StoryTavernWireAdapter(configuration: selected, chat: chat, history: session)
        #expect(try StoryGeminiTools.requiresCall(adapter.body))
        var parser = StoryModelSSEParser(format: .stream, allowsTools: true, protocolKind: .gemini, includeReasoning: false)
        let raw = #"{"candidates":[{"content":{"role":"model","parts":[{"text":"private","thought":true,"thoughtSignature":"alpha"},{"functionCall":{"name":"visit","args":{}},"thoughtSignature":"beta"}]},"finishReason":"STOP"}]}"#
        for byte in "data: \(raw)\n\n".utf8 { _ = try parser.feed(byte) }
        let frame = String(decoding: try adapter.finish(parser.finishReply()), as: UTF8.self)
        #expect(!frame.contains("private") && !frame.contains("alpha") && !frame.contains("beta"))
        let reply = try StoryVirtualResponseParser.validatedResponse(rawBody: frame, contentType: nil, allowsTools: true)
        let call = try #require(reply.toolCalls.first)
        #expect(call.name == "visit" && !call.id.isEmpty && call.thoughtSignature == nil)
        let next = try await StoryModelTransport.appendToolRoundMessages(body: chat, replyText: reply.text,
            calls: [call.wireCall], tools: [.init(name: "visit") { _ in "success" }])
        let continuation = try StoryTavernWireAdapter(configuration: selected, chat: next, history: session)
        let wire = String(decoding: continuation.body, as: UTF8.self)
        #expect(wire.contains("alpha") && wire.contains("beta") && wire.contains("functionResponse") && wire.contains("success"))
        #expect(!wire.contains(call.id))
        let changed = Data(String(decoding: next, as: UTF8.self).replacingOccurrences(of: "ask", with: "changed").utf8)
        #expect(throws: StoryModelWireError.unsupportedBridge) {
            try StoryTavernWireAdapter(configuration: selected, chat: changed, history: session)
        }
        var other = selected
        other.embeddingBindingID = UUID()
        #expect(throws: StoryModelWireError.unsupportedBridge) {
            try StoryTavernWireAdapter(configuration: other, chat: next, history: session)
        }
        #expect(throws: StoryModelWireError.unsupportedBridge) {
            try StoryTavernWireAdapter(configuration: selected, chat: next, history: StoryTavernWireHistory())
        }
    }

    // Enabling an output processor must not change a working text preset.
    @Test func textPresetSamplingSurvivesBothTheStoryBridgeAndAnIndependentRequest() throws {
        let preset = try StoryPresetParser.parse(Data(#"""
        {"name":"Birch","min_p":0.13,"top_a":0,"top_k":17,"repetition_penalty":1.06,
         "prompts":[{"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"chatHistory","enabled":true}]}]}
        """#.utf8), fallbackName: "fixture")
        let selected = try config(.text, stream: false)
        let settings = try StoryRequestParameters(runtime: selected.runtime, preset: preset)
        var body: Object = ["model":"bound", "stream":false, "messages":messages]
        settings.apply(to: &body)
        let chat = try JSONSerialization.data(withJSONObject: body, options: .sortedKeys)
        let direct = try StoryModelWire.encode(configuration: selected, body: chat)
        let bridged = try StoryTavernWireAdapter(configuration: selected, chat: chat).body
        #expect(direct == bridged)
        let independent = try StoryHostGenerationRequest(["messages": messages, "parameters": ["min_p": 0.13, "top_a": 0]])
        for bytes in [bridged, try independent.body(for: selected, allowCustomEndpoint: false)] {
            let sent = try #require(try JSONSerialization.jsonObject(with: bytes) as? Object)
            #expect(sent["min_p"] as? Double == 0.13 && sent["top_a"] as? Int == 0)
            #expect(sent["prompt"] is String && sent["messages"] == nil)
        }
        let native = try config(.gemini, stream: false)
        #expect(throws: StoryModelWireError.unsupportedBridge) {
            try independent.body(for: native, allowCustomEndpoint: false)
        }
    }

    @Test func unrepresentableEditsNeverBecomeLossyProviderRequests() throws {
        let base: Object = ["model":"bound", "stream":false, "messages":messages]
        let bad: [Object] = [
            ["n": 2], ["model": "unreviewed"], ["stream": "true"], ["extra_argument": true],
            ["stream_options":["include_usage":true]], ["stream_options":["include_usage":0]],
            ["messages":[["role":"user","content":"text","name":"incompatible"]]],
            ["response_format":["type":"unsupported"]], ["max_tokens":20,"max_completion_tokens":21]
        ]
        for kind in [StoryModelProtocol.gemini, .text] {
            let selected = try config(kind)
            var noUsage = base
            noUsage["stream_options"] = ["include_usage": false]
            let allowed = try JSONSerialization.data(withJSONObject: noUsage)
            _ = try StoryTavernWireAdapter(configuration: selected, chat: allowed)
            for patch in bad {
                let bytes = try JSONSerialization.data(withJSONObject: base.merging(patch) { _, new in new })
                #expect(throws: StoryModelWireError.self) { try StoryTavernWireAdapter(configuration: selected, chat: bytes) }
            }
        }
        let legacy = Data(#"{"model":"bound","messages":[{"role":"user","content":"go"}],"functions":[{"name":"north"}],"function_call":{"name":"north"}}"#.utf8)
        let gemini = try StoryTavernWireAdapter(configuration: config(.gemini), chat: legacy)
        #expect(try StoryGeminiTools.requiresCall(gemini.body))
        let text = try config(.text)
        #expect(throws: StoryModelWireError.unsupportedBridge) { try StoryTavernWireAdapter(configuration: text, chat: legacy) }
    }

    @Test func reviewedWireRetainsAllOrderedMessagesAndSupportedNumbersWithoutConnectionMetadata() throws {
        let parameters: Object = ["model": "bound", "temperature": 0.25, "top_p": 0.9, "top_k": 12,
                                  "max_completion_tokens": 512, "frequency_penalty": 0.2, "presence_penalty": -1,
                                  "reasoning_effort": "high", "stop": ["end", "profile"]]
        let request = try StoryHostGenerationRequest(["messages": messages, "parameters": parameters,
            "taskID": "a", "scope": "preset", "customAPI": ["apiurl": "https://fixture.invalid/v1", "model": "bound"]])
        let selected = try config(stream: false)
        let bytes = try request.body(for: selected, allowCustomEndpoint: true)
        #expect(try StoryModelWire.encode(configuration: selected, body: bytes) == bytes)
        let root = try #require(try JSONSerialization.jsonObject(with: bytes) as? Object)
        #expect(root["messages"] as? [[String: String]] == messages)
        #expect(root["stream"] as? Bool == false && root["model"] as? String == "bound")
        #expect(root["temperature"] as? Double == 0.25 && root["top_p"] as? Double == 0.9)
        #expect(root["max_completion_tokens"] as? Int == 512 && root["top_k"] as? Int == 12)
        #expect(root["frequency_penalty"] as? Double == 0.2 && root["presence_penalty"] as? Int == -1)
        #expect(root["reasoning_effort"] as? String == "high")
        #expect(root["stop"] as? [String] == ["end", "profile"])
        #expect(request.taskID == "a" && request.scope == "preset")
        #expect(root["customAPI"] == nil && root["scope"] == nil && root["taskID"] == nil)
        #expect(!String(decoding: bytes, as: UTF8.self).contains("fixture.invalid"))
    }

    @Test func textAndGeminiUseTheReviewedProtocolAndNativeOutputLimits() throws {
        let input: Object = ["max_completion_tokens": 200, "stop": "script", "top_k": 8]
        let request = try StoryHostGenerationRequest(["messages": messages, "parameters": input])
        for kind in [StoryModelProtocol.text, .gemini] {
            let selected = try config(kind)
            let bytes = try request.body(for: selected, allowCustomEndpoint: false)
            #expect(try StoryModelWire.encode(configuration: selected, body: bytes) == bytes)
            let root = try #require(try JSONSerialization.jsonObject(with: bytes) as? Object)
            #expect(root["messages"] == nil && root["max_completion_tokens"] == nil)
            if kind == .text {
                #expect((root["prompt"] as? String)?.contains("assistant: Reply\nuser: Last") == true)
                #expect(root["stream"] as? Bool == true && root["max_tokens"] as? Int == 200)
                #expect((root["stop"] as? [String])?.contains("script") == true)
            } else {
                let generation = try #require(root["generationConfig"] as? Object)
                #expect(generation["maxOutputTokens"] as? Int == 200 && generation["topK"] as? Int == 8)
                #expect(generation["stopSequences"] as? [String] == ["script", "profile"])
                #expect(root["stream"] == nil && root["model"] == nil && root["systemInstruction"] != nil)
                #expect((root["contents"] as? [Object])?.compactMap { $0["role"] as? String } == ["user", "model", "user"])
            }
        }
        let unsupported = try StoryHostGenerationRequest(["messages": messages, "parameters": ["reasoning_effort": "low"]])
        let gemini = try config(.gemini)
        #expect(throws: Failure.effort) { try unsupported.body(for: gemini, allowCustomEndpoint: false) }
        let compatible = try unsupported.body(for: config(.text), allowCustomEndpoint: false)
        let plain = try #require(try JSONSerialization.jsonObject(with: compatible) as? Object)
        #expect(plain["reasoning_effort"] as? String == "low")
    }

    @Test func malformedNumbersRolesAndTransportOptionsCannotBecomeAnIndependentRequest() throws {
        let invalid: [Object] = [
            ["temperature": true], ["temperature": NSNumber(value: false)], ["temperature": Double.infinity],
            ["frequency_penalty": Double.nan], ["presence_penalty": "0"], ["top_p": ["x"]],
            ["max_tokens": false], ["max_tokens": 1.5], ["max_completion_tokens": -2], ["top_k": 1.25],
            ["max_tokens": 1, "max_completion_tokens": 2], ["stop": [1]], ["stop": ""] , ["reasoning_effort": true],
            ["headers": ["X": "ignored"]], ["api_key": "forbidden"], ["model": true], ["url": "https://fixture.invalid"],
            ["stream": true], ["tools": []], ["n": 2]
        ]
        for parameters in invalid {
            #expect(throws: Failure.parameters) { try StoryHostGenerationRequest(["messages": messages, "parameters": parameters]) }
        }
        #expect(throws: Failure.messages) {
            try StoryHostGenerationRequest(["messages": messages + [["role": "tool", "content": "not allowed"]]])
        }
        #expect(throws: Failure.messages) {
            try StoryHostGenerationRequest(["prompt": "no fallback", "messages": [["role": "user", "content": false]]])
        }
        #expect(throws: Failure.target) {
            try StoryHostGenerationRequest(["messages": messages, "customAPI": ["apiurl": "https://fixture.invalid", "key": "forbidden"]])
        }
    }

    @Test func assertedTargetsCannotChangeProfileMethodPathOrModel() throws {
        let selected = try config(), gemini = try config(.gemini)
        let ok = try StoryHostGenerationRequest(["prompt": "go", "customAPI": ["url": selected.endpoint.absoluteString]])
        #expect(throws: Failure.disabled) { try ok.body(for: selected, allowCustomEndpoint: false) }
        let binding = try #require(StoryHostGenerationRequest.modelBinding(for: selected))
        let bound = try StoryHostGenerationRequest(["messages": messages, "modelBinding": binding,
                                                    "customAPI": ["apiurl": selected.endpoint.absoluteString]])
        #expect(!ok.checksBinding && bound.checksBinding)
        for request in [ok, bound] {
            // Permissions may change after the review body has been prepared.
            _ = try request.body(for: selected, allowCustomEndpoint: true)
            try request.recheckBinding(approved: selected, current: selected, allowCustomEndpoint: true)
            #expect(throws: Failure.disabled) {
                try request.recheckBinding(approved: selected, current: selected, allowCustomEndpoint: false)
            }
        }
        let local = try StoryHostGenerationRequest(["prompt": "go"])
        try local.recheckBinding(approved: selected, current: selected, allowCustomEndpoint: false)
        var replacement = selected
        replacement.credentialScope = .summary
        #expect(throws: Failure.target) {
            try local.recheckBinding(approved: selected, current: replacement, allowCustomEndpoint: false)
        }
        let mismatches: [Object] = [
            ["parameters": ["model": "changed"]],
            ["parameters": ["model": "bound"], "customAPI": ["apiurl": selected.endpoint.absoluteString, "model": "other"]],
            ["customAPI": ["apiurl": "https://elsewhere.invalid/v1"]],
            ["customAPI": ["apiurl": "http://fixture.invalid/v1"]],
            ["customAPI": ["apiurl": "https://fixture.invalid/other/v1"]],
            ["customAPI": ["apiurl": "https://someone@fixture.invalid/v1"]],
            ["customAPI": ["apiurl": "https://fixture.invalid/v1?param=1"]]
        ]
        for var candidate in mismatches {
            candidate["prompt"] = "go"
            let request = try StoryHostGenerationRequest(candidate)
            #expect(throws: Failure.target) { try request.body(for: selected, allowCustomEndpoint: true) }
        }
        let alternate = gemini.endpoint.absoluteString.replacingOccurrences(of: "/bound:", with: "/other:")
        let wrong = try StoryHostGenerationRequest(["messages": messages, "customAPI": ["apiurl": alternate]])
        #expect(throws: Failure.target) { try wrong.body(for: gemini, allowCustomEndpoint: true) }
    }

    @Test func projectedProfileAssertionRejectsSameModelOtherAccountAndStaleRevision() throws {
        var selected = try config()
        selected.assignedProfileID = UUID()
        selected.assignedProfileRevision = UUID()
        let binding = try #require(StoryHostGenerationRequest.modelBinding(for: selected))
        #expect(Set(binding.keys) == Set(["id", "revision", "kind", "model"]))
        #expect(binding["id"] == selected.assignedProfileID?.uuidString)
        #expect(binding["revision"] == selected.assignedProfileRevision?.uuidString)
        let request = try StoryHostGenerationRequest(["messages": messages, "modelBinding": binding])
        #expect(request.checksBinding)
        let data = try request.body(for: selected, allowCustomEndpoint: false)
        let root = try #require(try JSONSerialization.jsonObject(with: data) as? Object)
        #expect(root["modelBinding"] == nil && root["messages"] as? [[String: String]] == messages)
        let identifier = try #require(binding["id"])
        #expect(!String(decoding: data, as: UTF8.self).contains(identifier))

        var other = selected
        other.assignedProfileID = UUID()
        #expect(throws: Failure.target) { try request.body(for: other, allowCustomEndpoint: true) }
        var changed = selected
        changed.assignedProfileRevision = UUID()
        #expect(throws: Failure.target) { try request.body(for: changed, allowCustomEndpoint: true) }
        let sameNameWithoutProfile = try config()
        #expect(throws: Failure.target) { try request.body(for: sameNameWithoutProfile, allowCustomEndpoint: false) }
        try request.recheckBinding(approved: selected, current: selected)
        #expect(throws: Failure.target) { try request.recheckBinding(approved: selected, current: changed) }
        var legacy = selected
        legacy.assignedProfileRevision = nil
        let legacyBinding = try #require(StoryHostGenerationRequest.modelBinding(for: legacy))
        let legacyCall = try StoryHostGenerationRequest(["messages": messages, "modelBinding": legacyBinding])
        try legacyCall.recheckBinding(approved: legacy, current: legacy)
        #expect(throws: Failure.target) { try legacyCall.body(for: selected, allowCustomEndpoint: false) }

        let local = try #require(StoryHostGenerationRequest.modelBinding(for: sameNameWithoutProfile))
        let localCall = try StoryHostGenerationRequest(["messages": messages, "modelBinding": local])
        var replacement = sameNameWithoutProfile
        replacement.credentialScope = .summary
        #expect(throws: Failure.target) { try localCall.recheckBinding(approved: sameNameWithoutProfile, current: replacement) }
        replacement = sameNameWithoutProfile
        replacement.embeddingBindingID = UUID()
        #expect(StoryHostGenerationRequest.modelBinding(for: replacement) == local)
        #expect(throws: Failure.target) { try localCall.recheckBinding(approved: sameNameWithoutProfile, current: replacement) }
        let bad: [Any] = [NSNull(), ["id": "unbound"], ["kind": "chat", "model": "bound", "url": "forbidden"]]
        for assertion in bad {
            #expect(throws: Failure.target) { try StoryHostGenerationRequest(["messages": messages, "modelBinding": assertion]) }
        }
    }

    // A plugin may supply a literal prompt or separate chat rows. Both must
    // honor the reviewed profile, without mutating the prompt or model name.
    @Test func independentScriptEffortUsesTheSelectedProfileOnBothRequestPaths() throws {
        for kind in [StoryModelProtocol.chat, .text] {
            var selected = try config(kind)
            selected.runtime.protocolSettings.template = .chatML
            let binding = try #require(StoryHostGenerationRequest.modelBinding(for: selected))
            let literal = "手写模板\n{{user}}  "
            let request = try StoryHostGenerationRequest(["prompt": literal, "modelBinding": binding,
                "textCompletion": kind == .text, "parameters": ["reasoning_effort": "high"]])
            for effort: StoryReasoningEffort? in [nil, .low, .providerDefault] {
                selected.runtime.protocolSettings.reasoningEffort = effort
                let bytes = try request.body(for: selected, allowCustomEndpoint: false)
                let payload = try #require(try JSONSerialization.jsonObject(with: bytes) as? Object)
                let expected = effort == .providerDefault ? nil : effort?.rawValue ?? "high"
                #expect(payload["reasoning_effort"] as? String == expected)
                #expect(payload["model"] as? String == selected.model)
                if kind == .text {
                    #expect(payload["prompt"] as? String == literal)
                    #expect(payload["stop"] as? [String] == selected.runtime.protocolSettings.stops)
                } else {
                    #expect((payload["messages"] as? [Object])?.last?["content"] as? String == literal)
                }
            }
        }
    }

    @Test func textCompletionUsesExactPromptOnlyOnBoundTextProtocol() throws {
        var selected = try config(.text, stream: false)
        selected.runtime.protocolSettings.template = .chatML
        let templateStops = selected.runtime.protocolSettings.stops
        let binding = try #require(StoryHostGenerationRequest.modelBinding(for: selected))
        let literal = "<user>\n{{content}}\n<assistant> "
        let parameters: Object = ["max_completion_tokens": 81, "stop": ["caller"]]
        let request = try StoryHostGenerationRequest(["prompt": literal, "modelBinding": binding,
            "textCompletion": true, "parameters": parameters])
        let bytes = try request.body(for: selected, allowCustomEndpoint: false)
        let body = try #require(try JSONSerialization.jsonObject(with: bytes) as? Object)
        #expect(body["prompt"] as? String == literal && body["max_tokens"] as? Int == 81)
        #expect(body["stop"] as? [String] == ["caller"] + templateStops)
        #expect(body["stream"] as? Bool == false && body["modelBinding"] == nil && body["textCompletion"] == nil)
        #expect(try StoryModelWire.encode(configuration: selected, body: bytes) == bytes)
        let chat = try config(.chat)
        #expect(throws: Failure.target) { try request.body(for: chat, allowCustomEndpoint: false) }
        #expect(throws: Failure.target) { try StoryHostGenerationRequest(["prompt": literal, "textCompletion": true]) }
        #expect(throws: Failure.messages) {
            try StoryHostGenerationRequest(["messages": messages, "modelBinding": binding, "textCompletion": true])
        }
        #expect(throws: Failure.parameters) {
            try StoryHostGenerationRequest(["prompt": literal, "modelBinding": binding, "textCompletion": 1])
        }
    }

    @Test func injectedTransportReceivesOnlyFinalReviewedBytesAndNoBranchHistory() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await f.service.startStory(book: nil, roleKind: .original, roleName: "访客", premise: "不发送本局设定")
        let selected = try config(.text, stream: false)
        let stringCall = try StoryHostGenerationRequest(["prompt": "go", "systemPrompt": "brief",
                                                          "parameters": ["max_tokens": 15]])
        let ordered = try StoryHostGenerationRequest(["messages": messages])
        let binding = try #require(StoryHostGenerationRequest.modelBinding(for: selected))
        let literal = try StoryHostGenerationRequest(["prompt": "already formatted\n", "textCompletion": true,
                                                      "modelBinding": binding])
        for request in [stringCall, ordered, literal] {
            let expected = try request.body(for: selected, allowCustomEndpoint: false)
            let stub = StoryModelTransport(configuration: selected) { target, bytes in
                #expect(target == selected && bytes == expected)
                #expect(!String(decoding: bytes, as: UTF8.self).contains("不发送本局设定"))
                return "stub"
            }
            let output = try await request.perform(service: f.service, sessionID: session.id, transport: stub, allowCustomEndpoint: false)
            #expect(output == "stub")
        }
        #expect(try await f.store.storyTurns(sessionID: session.id).isEmpty)
    }
}
