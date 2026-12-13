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
