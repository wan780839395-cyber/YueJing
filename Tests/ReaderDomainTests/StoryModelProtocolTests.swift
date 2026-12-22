import Foundation
import Testing
@testable import ReaderDomain

/// Only synthetic byte streams, URLs and in-memory vault images. No URLSession or Keychain access.
struct StoryModelProtocolTests {
    private typealias Vault = StoryModelVault
    private typealias Parser = StoryModelSSEParser
    private typealias Object = [String: Any]
    private let root = "https://models.invalid:9443/tenant/v1"
    private let model = "studio-2.5"

    private func object(_ data: Data) throws -> Object {
        try #require(try JSONSerialization.jsonObject(with: data) as? Object)
    }

    private func record(_ settings: StoryModelProtocolSettings, stream: Bool = true) throws -> Vault.Record {
        let runtime = StoryModelRuntimeSettings(streamEnabled: stream, protocolSettings: settings)
        let target = try Vault.configuration(endpoint: root, model: model, runtime: runtime)
        return Vault.Record(endpoint: target.endpoint.absoluteString, model: model, apiKey: "fixture-secret",
                            approvedLANEndpoint: nil, runtime: runtime)
    }

    private func body(_ extra: Object = [:]) throws -> Data {
        var request: Object = ["model": model, "stream": true, "messages": [
            ["role": "system", "content": "准则"],
            ["role": "user", "content": "  {{role}} {{content}}  "],
            ["role": "assistant", "content": "灯亮"],
            ["role": "system", "content": "雨停"],
            ["role": "user", "content": "继续"]
        ]]
        request.merge(extra) { _, new in new }
        return try JSONSerialization.data(withJSONObject: request, options: .sortedKeys)
    }

    private func frame(_ payload: String) -> String { "data: \(payload)\r\n\r\n" }

    private func parse(_ text: String, _ kind: StoryModelProtocol, format: Parser.Format = .stream,
                       stops: [String] = []) throws -> String {
        var parser = Parser(format: format, protocolKind: kind, stopSequences: stops)
        for byte in text.utf8 { _ = try parser.feed(byte) }
        return try parser.finish()
    }

    @Test func legacyChatKeepsExactBytesAndLiteralStoredPath() throws {
        let old = try JSONDecoder().decode(Vault.Record.self, from: Data(#"{"endpoint":"https://old.invalid/v1","model":"other","apiKey":"fixture","runtime":{"streamEnabled":false}}"#.utf8))
        let target = try old.validated()
        #expect(target.endpoint.absoluteString == old.endpoint)
        #expect(Vault.usesLegacyLiteralEndpoint(target))
        #expect(target.runtime.protocolSettings == StoryModelProtocolSettings() && !target.runtime.streamEnabled)
        let bytes = Data(#"{ "messages" : [], "stream":false }"#.utf8)
        let request = try StoryModelTransport.exchangeRequest(configuration: target, body: bytes, record: old)
        #expect(request.httpBody == bytes && request.timeoutInterval == target.runtime.totalTimeoutSeconds)
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
        #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == nil)
        let configured = try record(.init(stopSequences: ["边界"]))
        let config = try configured.validated()
        #expect(!Vault.usesLegacyLiteralEndpoint(config))
        let frozen = try StoryModelWire.encode(configuration: config, body: body(["stop": "原停词"]))
        #expect(try object(frozen)["stop"] as? [String] == ["原停词", "边界"])
        #expect(try StoryModelTransport.request(configuration: config, body: frozen, record: configured).httpBody == frozen)
    }

    @Test func localTextApprovalDoesNotCoverChatOrNeighborPaths() throws {
        let host = "100.80.1.2:2048/tenant/v1"
        let chat = "http://" + host + "/chat/completions"
        let text = "http://" + host + "/completions"
        let runtime = StoryModelRuntimeSettings(protocolSettings: .init(kind: .text))
        for input in [host, host + "/", chat, text, text + "/"] {
            let value = try Vault.configuration(endpoint: input, model: model, approvedLANEndpoint: text, runtime: runtime)
            #expect(value.endpoint.absoluteString == text)
            #expect(try StoryModelCatalog.url(endpoint: input, approvedLANEndpoint: text, runtime: runtime).absoluteString == "http://" + host + "/models")
        }
        for wrong in [nil, chat, text + "/", text.replacingOccurrences(of: "tenant", with: "other")] as [String?] {
            #expect(throws: StoryModelVaultError.self) {
                try Vault.configuration(endpoint: host, model: model, approvedLANEndpoint: wrong, runtime: runtime)
            }
        }
        #expect(Vault.baseForSwitch(text, from: .text) == "http://" + host)
        #expect(Vault.baseForSwitch(chat, from: .chat) == "http://" + host)
    }

    @Test func geminiUsesBoundHTTPSMethodAndHeaderOnly() throws {
        let saved = try record(.init(kind: .gemini))
        let target = try saved.validated()
        let request = try StoryModelTransport.exchangeRequest(configuration: target, body: body(), record: saved)
        let endpoint = root + "/models/" + model + ":streamGenerateContent?alt=sse"
        #expect(request.url?.absoluteString == endpoint)
        #expect(request.value(forHTTPHeaderField: "x-goog-api-key") == saved.apiKey)
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.timeoutInterval == target.runtime.firstTokenTimeoutSeconds && !request.httpShouldHandleCookies)
        let plain = try record(.init(kind: .gemini), stream: false)
        let single = try StoryModelTransport.exchangeRequest(configuration: plain.validated(), body: body(), record: plain)
        #expect(single.url?.absoluteString == root + "/models/" + model + ":generateContent")
        #expect(single.timeoutInterval == target.runtime.totalTimeoutSeconds)
        #expect(throws: StoryModelVaultError.self) { try Vault.credential(for: target, record: plain) }
        for bad in ["http://models.invalid", root + "?key=bad", endpoint + "&key=bad", "https://auth@models.invalid/v1", root + "#path"] {
            #expect(Vault.normalizedEndpoint(bad, kind: .gemini, model: model, streamEnabled: true) == nil)
        }
        for bad in ["", "..", "models/other", "bad?key=x", "a:generateContent", "%2e"] {
            #expect(Vault.normalizedEndpoint(root, kind: .gemini, model: bad, streamEnabled: true) == nil)
        }
        #expect(Vault.displayEndpoint("https://guest:fixture@models.invalid:9443/tenant/v1?p=hidden#note") == root)
        #expect(Vault.displayEndpoint(endpoint) == root + "/models/" + model + ":streamGenerateContent")
    }

    @Test func textTemplatesMergeStopsAndLeaveUserMarkersLiteral() throws {
        for template in StoryTextTemplate.allCases {
            var settings = StoryModelProtocolSettings(kind: .text, template: template, stopSequences: ["额外", "旧", ""])
            settings.lineFormat = "[{{role}}]{{content}}\n"
            settings.responsePrefix = "[待续]"
            let config = try record(settings).validated()
            let input = try body(["stop": ["旧", "旧"], "max_completion_tokens": 333, "api_key": "unused",
                                  "base_url": "https://unused.invalid", "headers": ["Authorization": "unused"]])
            let frozen = try StoryModelWire.encode(configuration: config, body: input)
            let result = try object(frozen)
            let prompt = try #require(result["prompt"] as? String)
            #expect(prompt.contains("  {{role}} {{content}}  "))
            #expect(result["model"] as? String == model && result["messages"] == nil)
            #expect(result["max_tokens"] as? Int == 333 && result["max_completion_tokens"] == nil)
            #expect(result["api_key"] == nil && result["base_url"] == nil && result["headers"] == nil)
            #expect(StoryModelWire.stopSequences(in: frozen, for: .text) == ["旧"] + template.stops + ["额外"])
            switch template {
            case .roleLines: #expect(prompt.hasSuffix("user: 继续\nassistant: "))
            case .chatML: #expect(prompt.hasSuffix("<|im_end|>\n<|im_start|>assistant\n"))
            case .alpaca: #expect(prompt.hasSuffix("### Instruction:\n继续\n\n### Response:\n"))
            case .llama3: #expect(prompt.hasPrefix("<|begin_of_text|>") && prompt.hasSuffix("<|start_header_id|>assistant<|end_header_id|>\n\n"))
            case .custom: #expect(prompt == "[system]准则\n[user]  {{role}} {{content}}  \n[assistant]灯亮\n[system]雨停\n[user]继续\n[待续]")
            }
            #expect(try StoryModelWire.encode(configuration: config, body: frozen) == frozen)
        }
    }

    @Test func actualDraftFreezesTemplateMethodAndPostBody() throws {
        let session = StorySession(id: UUID(), bookID: "", versionID: "", bookTitle: "样例", roleKind: .original,
                                   roleName: "访客", premise: "", opening: "", presetID: nil, createdAt: Date(),
                                   profile: StoryCast(playerName: "访客").applying(to: .init()))
        for kind in [StoryModelProtocol.text, .gemini] {
            let settings = StoryModelProtocolSettings(kind: kind, template: .chatML)
            let saved = try record(settings)
            let config = try saved.validated()
            let draft = try StoryGenerationBuilder.prepare(session: session, turns: [], preset: nil, action: "开门",
                                                           configuration: config)
            #expect(draft.modelProtocolSettings == settings)
            let updated = draft.withUpdatedRuntime(.init(streamEnabled: false, totalTimeoutSeconds: 600))
            #expect(updated.configuration.runtime.streamEnabled && updated.modelProtocolSettings == settings)
            #expect(draft.matchesFrozenConfiguration(config) && !updated.matchesFrozenConfiguration(config))
            let post = try StoryModelTransport.exchangeRequest(configuration: updated.configuration, body: updated.body, record: saved)
            #expect(post.httpBody == Data(draft.modelRequestJSON.utf8))
            #expect(!draft.modelRequestJSON.contains(saved.apiKey))
            let wire = try object(updated.body)
            #expect(wire["messages"] == nil && wire[kind == .text ? "prompt" : "contents"] != nil)
        }
    }

    @Test func geminiKeepsHistoryOrderAndMapsSamplingAndJSONSchema() throws {
        let settings = StoryModelProtocolSettings(kind: .gemini, stopSequences: ["结束"])
        let config = try record(settings).validated()
        let extra: Object = ["top_k": 7, "top_p": 0.8, "max_tokens": 777, "stop": "停", "temperature": 0.5,
                             "response_format": ["type": "json_schema", "json_schema": ["schema": ["type": "object"]]] as Object]
        let frozen = try StoryModelWire.encode(configuration: config, body: body(extra))
        let wire = try object(frozen)
        let system = try #require(wire["systemInstruction"] as? Object)
        let leading = try #require(system["parts"] as? [[String: String]])
        #expect(leading == [["text": "准则"]])
        let contents = try #require(wire["contents"] as? [Object])
        #expect(contents.compactMap { $0["role"] as? String } == ["user", "model", "user"])
        let parts = try #require(contents.last?["parts"] as? [[String: String]])
        #expect(parts == [["text": "[System]\n雨停"], ["text": "\n继续"]])
        #expect(wire["messages"] == nil && wire["stream"] == nil && wire["model"] == nil)
        let generation = try #require(wire["generationConfig"] as? Object)
        #expect(generation["topK"] as? Int == 7 && generation["maxOutputTokens"] as? Int == 777)
        #expect(generation["topP"] as? Double == 0.8 && generation["responseMimeType"] as? String == "application/json")
        #expect(generation["responseJsonSchema"] as? [String: String] == ["type": "object"])
        #expect(StoryModelWire.stopSequences(in: frozen, for: .gemini) == ["停", "结束"])
        #expect(try StoryModelWire.encode(configuration: config, body: frozen) == frozen)

        let cast = StoryCast(playerName: "旅人", characterName: "守门人")
        let session = StorySession(id: UUID(), bookID: "", versionID: "", bookTitle: "样例", roleKind: .original,
                                   roleName: "旅人", premise: "巷口", opening: "", presetID: nil, createdAt: Date(),
                                   profile: cast.applying(to: .init()))
        var tavern = StoryTavernConfiguration()
        tavern.requestSpeakerOnly = true
        tavern.illustrationMode = .off
        let draft = try StoryGenerationBuilder.prepare(session: session, turns: [], preset: nil, action: "",
                                                       configuration: config, tavern: tavern)
        let finalInstruction = try #require(draft.messages.last?.content)
        #expect(draft.action.isEmpty && draft.messages.allSatisfy { $0.role == "system" })
        let opening = try object(draft.body)
        let sent = try #require(opening["contents"] as? [Object])
        #expect(sent.count == 1 && sent.first?["role"] as? String == "user")
        let firstParts = try #require(sent.first?["parts"] as? [[String: String]])
        #expect(firstParts == [["text": "[System]\n" + finalInstruction]])
        let firstSystem = opening["systemInstruction"] as? Object
        let earlier = firstSystem?["parts"] as? [[String: String]] ?? []
        #expect(earlier.compactMap { $0["text"] } == draft.messages.dropLast().map(\.content))
        #expect(try StoryModelWire.encode(configuration: config, body: draft.body) == draft.body)
    }

    // A Tavern preset may store inactive samplers. Keep the same preview,
    // virtual chat and final HTTP bytes without changing the imported values.
    @Test func inheritedGeminiSamplersFollowTheSelectedProtocolThroughPreviewAndHooks() throws {
        let record = try record(.init(kind: .gemini), stream: false)
        let config = try record.validated()
        let source = #"""
        {"temperature":0.9,"top_p":1,"top_k":0,"seed":-1,"min_p":0,"top_a":0,"repetition_penalty":1,
         "reasoning_effort":"high","openai_max_tokens":512,
         "prompts":[{"identifier":"main","content":"Keep order."},{"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"main","enabled":true},{"identifier":"chatHistory","enabled":true}]}]}
        """#
        func final(_ json: String) throws -> Object {
            let preset = try StoryPresetParser.parse(Data(json.utf8), fallbackName: "Alias")
            try #require(preset.summary.canSelect)
            let cast = StoryCast(playerName: "旅人", characterName: "守门人")
            let session = StorySession(id: UUID(), bookID: "", versionID: "", bookTitle: "样例", roleKind: .original,
                roleName: "旅人", premise: "巷口", opening: "", presetID: preset.summary.id, createdAt: Date(),
                profile: cast.applying(to: .init()))
            var tavern = StoryTavernConfiguration()
            tavern.webHookRequestID = UUID()
            let draft = try StoryGenerationBuilder.prepare(session: session, turns: [], preset: preset, action: "敲门",
                configuration: config, tavern: tavern)
            let chat = try #require(draft.virtualChatBody)
            let bridged = try StoryTavernWireAdapter(configuration: config, chat: chat)
            let request = try StoryModelTransport.exchangeRequest(configuration: config, body: draft.body, record: record)
            #expect(request.url?.absoluteString == root + "/models/" + model + ":generateContent")
            #expect(request.httpBody == draft.body && draft.body == bridged.body)
            let wire = try object(try #require(request.httpBody))
            let settings = try #require(wire["generationConfig"] as? Object)
            #expect(settings["maxOutputTokens"] as? Int == 512)
            #expect(Set(draft.parameters.keys) == Set(settings.keys))
            return settings
        }
        let inherited = try final(source)
        #expect(inherited["temperature"] as? Double == 0.9 && inherited["topP"] as? Double == 1)
        #expect(inherited["topK"] == nil && inherited["seed"] == nil)
        let active = try final(source.replacingOccurrences(of: #""top_k":0,"seed":-1"#, with: #""top_k":23,"seed":0"#))
        #expect(active["topK"] as? Int == 23 && active["seed"] as? Int == 0)
        let excluded = try final(source.replacingOccurrences(of: #""top_k":0"#,
            with: #""top_k":23,"custom_exclude_body":"temperature,top_p,top_k""#))
        #expect(excluded["temperature"] == nil && excluded["topP"] == nil && excluded["topK"] == nil)

        let imported = try StoryPresetParser.parse(Data(source.utf8), fallbackName: "Alias")
        let params = try StoryRequestParameters(runtime: .init(protocolSettings: .init(kind: .text)), preset: imported)
        var message: Object = [:]
        params.apply(to: &message)
        #expect(message["seed"] as? Int == -1 && message["top_k"] as? Int == 0)
        #expect(message["min_p"] as? Double == 0 && message["top_a"] as? Double == 0)
        #expect(message["repetition_penalty"] as? Double == 1 && message["reasoning_effort"] as? String == "high")
    }

    @Test func chatProxyGetsOnlyEnabledSamplersAndKeepsExplicitBodyOverrides() throws {
        let credential = try record(.init(kind: .chat))
        let config = try credential.validated()
        func request(_ extra: Object) throws -> Object {
            var fixture: Object = ["temperature": 0.9, "top_p": 1, "seed": -1, "top_k": 0, "min_p": 0,
                "top_a": 0, "repetition_penalty": 1, "reasoning_effort": "high",
                "prompts": [["identifier": "chatHistory", "marker": true] as Object],
                "prompt_order": [["character_id": 100001, "order": [["identifier": "chatHistory", "enabled": true] as Object]] as Object]]
            fixture.merge(extra) { _, new in new }
            let preset = try StoryPresetParser.parse(JSONSerialization.data(withJSONObject: fixture), fallbackName: "Studio")
            try #require(preset.summary.canSelect)
            let session = StorySession(id: UUID(), bookID: "", versionID: "", bookTitle: "样例", roleKind: .original,
                roleName: "旅人", premise: "巷口", opening: "", presetID: preset.summary.id, createdAt: Date())
            var tavern = StoryTavernConfiguration()
            tavern.webHookRequestID = UUID()
            let draft = try StoryGenerationBuilder.prepare(session: session, turns: [], preset: preset, action: "敲门",
                configuration: config, tavern: tavern)
            let bridge = try StoryTavernWireAdapter(configuration: config, chat: draft.virtualChatBody ?? draft.body)
            let http = try StoryModelTransport.exchangeRequest(configuration: config, body: bridge.body, record: credential)
            #expect(http.httpBody == draft.body)
            let fields = try object(try #require(http.httpBody))
            #expect(fields["messages"] != nil && fields["model"] as? String == model && fields["generationConfig"] == nil)
            #expect(fields["min_p"] as? Double == 0 && fields["top_a"] as? Double == 0)
            #expect(fields["repetition_penalty"] as? Double == 1 && fields["reasoning_effort"] as? String == "high")
            for key in ["seed", "top_k", "temperature", "top_p"] {
                #expect((draft.parameters[key] != nil) == (fields[key] != nil))
            }
            return fields
        }
        let inherited = try request([:])
        #expect(inherited["seed"] == nil && inherited["top_k"] == nil)
        #expect(inherited["temperature"] as? Double == 0.9 && inherited["top_p"] as? Double == 1)
        let active = try request(["seed": 0, "top_k": 18])
        #expect(active["seed"] as? Int == 0 && active["top_k"] as? Int == 18)
        let explicit = try request(["custom_include_body": #"{"seed":-1,"top_k":0}"#])
        #expect(explicit["seed"] as? Int == -1 && explicit["top_k"] as? Int == 0)
        let excluded = try request(["seed": 3, "top_k": 7, "custom_exclude_body": "seed,top_k,temperature,top_p"])
        #expect(excluded["seed"] == nil && excluded["top_k"] == nil)
        #expect(excluded["temperature"] == nil && excluded["top_p"] == nil)
    }

    // A local choice must survive an editor round trip and the *last* hook,
    // including providers whose configured stop list is already in the draft.
    @Test func selectedEffortSurvivesProfileReopenAndFinalRequestEdits() throws {
        let raw = #"""
        {"reasoning_effort":"high","top_p":0.91,
         "prompts":[{"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"chatHistory","enabled":true}]}]}
        """#
        let preset = try StoryPresetParser.parse(Data(raw.utf8), fallbackName: "Moon")
        let session = StorySession(id: UUID(), bookID: "", versionID: "", bookTitle: "", roleKind: .original,
            roleName: "旅人", premise: "", opening: "", presetID: preset.summary.id, createdAt: Date(),
            profile: StoryCast(playerName: "旅人", characterName: "船夫").applying(to: .init()))
        let old = try JSONDecoder().decode(StoryModelRuntimeSettings.self, from: Data("{}".utf8))
        #expect(old.protocolSettings.reasoningEffort == nil)
        var setting = old.protocolSettings
        for kind in [StoryModelProtocol.chat, .text] {
            setting.kind = kind
            #expect(setting.reasoningEffort == nil)
            for effort: StoryReasoningEffort? in [nil, .providerDefault, .low, .medium, .high] {
                setting.reasoningEffort = effort
                setting.stopSequences = effort == .medium ? ["END"] : []
                let stored = try record(setting)
                let credential = try JSONDecoder().decode(Vault.Record.self, from: JSONEncoder().encode(stored))
                let selected = try credential.validated()
                #expect(selected.runtime.protocolSettings == setting)
                var options = StoryTavernConfiguration()
                options.webHookRequestID = UUID()
                let draft = try StoryGenerationBuilder.prepare(session: session, turns: [], preset: preset,
                    action: "等候", configuration: selected, tavern: options)
                let expected = effort == .providerDefault ? nil : effort?.rawValue ?? "high"
                #expect(draft.parameters["reasoning_effort"] == expected)
                let preview = try object(draft.body)
                #expect(preview["reasoning_effort"] as? String == expected)
                var changed = try object(draft.virtualChatBody ?? draft.body)
                if effort == .providerDefault { changed["reasoning_effort"] = "medium" }
                else { changed.removeValue(forKey: "reasoning_effort") }
                let edited = try JSONSerialization.data(withJSONObject: changed)
                let adapter = try StoryTavernWireAdapter(configuration: selected, chat: edited)
                let http = try StoryModelTransport.exchangeRequest(configuration: selected, body: adapter.body, record: credential)
                #expect(http.httpBody == adapter.body)
                let posted = try object(try #require(http.httpBody))
                #expect(posted["reasoning_effort"] as? String == (effort == nil ? nil : expected))
                #expect(posted["model"] as? String == model)
                #expect(posted["top_p"] as? Double == 0.91)
                #expect(posted["stop"] as? [String] == preview["stop"] as? [String])
            }
        }
        setting.kind = .gemini
        #expect(setting.reasoningEffort == nil)
        let native = try record(setting).validated()
        let packet = try object(StoryModelWire.encode(configuration: native, body: body()))
        #expect(packet["reasoning_effort"] == nil && (packet["generationConfig"] as? Object)?["reasoning_effort"] == nil)
        setting.kind = .chat
        #expect(setting.reasoningEffort == .high)
    }

    // A preset's exclusion list still owns the inherited path. An explicit
    // profile override must also survive a tool follow-up and an edited body.
    @Test func effortChoiceOverridesPresetExclusionsWithoutRewritingUnrelatedFields() throws {
        let raw = #"""
        {"reasoning_effort":"high","custom_exclude_body":"reasoning_effort",
         "prompts":[{"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"chatHistory","enabled":true}]}]}
        """#
        let preset = try StoryPresetParser.parse(Data(raw.utf8), fallbackName: "Dawn")
        var selection = StoryModelProtocolSettings(stopSequences: ["END"])
        let previous = try StoryRequestParameters(runtime: .init(protocolSettings: selection), preset: preset)
        #expect(previous.preview(for: .chat)["reasoning_effort"] == nil)
        selection.reasoningEffort = .low
        let credential = try record(selection)
        let selected = try credential.validated()
        let parameters = try StoryRequestParameters(runtime: selected.runtime, preset: preset)
        var payload = try object(body(["stop":["END"], "reasoning_effort":"high", "extra":["keep":true]]))
        parameters.apply(to: &payload)
        #expect(payload["reasoning_effort"] as? String == "low")
        var messages = try #require(payload["messages"] as? [Object])
        messages.append(["role":"assistant", "tool_calls":[["id":"t", "type":"function",
            "function":["name":"clock", "arguments":"{}"]]]])
        messages.append(["role":"tool", "tool_call_id":"t", "content":"noon"])
        payload["messages"] = messages
        payload["reasoning_effort"] = "high"
        let packet = try JSONSerialization.data(withJSONObject: payload)
        let http = try StoryModelTransport.exchangeRequest(configuration: selected, body: packet, record: credential)
        let sent = try object(try #require(http.httpBody))
        #expect(sent["reasoning_effort"] as? String == "low")
        #expect((sent["extra"] as? Object)?["keep"] as? Bool == true)
        #expect((sent["messages"] as? [Object])?.last?["tool_call_id"] as? String == "t")
        #expect(sent["stop"] as? [String] == ["END"])
    }

    // Enabling a read-only processor must not turn a valid story preview into
    // a rejected request. An explicit, incompatible edit must still be reported.
    @Test func unchangedBrowserDraftUsesTheSameProviderControlsAndBudgetAsPreview() throws {
        let raw = #"""
        {"min_p":0.05,"top_a":0.14,"repetition_penalty":1.04,"seed":0,"top_k":12,
         "custom_include_body":{"max_tokens":4,"max_completion_tokens":41},
         "prompts":[{"identifier":"main","role":"system","content":"Budget {{maxResponse}}"},{"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"main","enabled":true},{"identifier":"chatHistory","enabled":true}]}]}
        """#
        let preset = try StoryPresetParser.parse(Data(raw.utf8), fallbackName: "River")
        let session = StorySession(id: UUID(), bookID: "", versionID: "", bookTitle: "", roleKind: .original,
            roleName: "旅人", premise: "", opening: "", presetID: preset.summary.id, createdAt: Date(),
            profile: StoryCast(playerName: "旅人", characterName: "船夫").applying(to: .init()))
        for kind in [StoryModelProtocol.chat, .text, .gemini] {
            let credential = try record(.init(kind: kind), stream: false)
            let config = try credential.validated()
            var options = StoryTavernConfiguration()
            options.illustrationMode = .off
            let direct = try StoryGenerationBuilder.prepare(session: session, turns: [], preset: preset,
                action: "渡河", configuration: config, tavern: options)
            options.webHookRequestID = UUID()
            let hooked = try StoryGenerationBuilder.prepare(session: session, turns: [], preset: preset,
                action: "渡河", configuration: config, tavern: options)
            #expect(hooked.body == direct.body && hooked.messages == direct.messages)
            #expect(hooked.contextReport.responseReserved == 41 && hooked.messages.first?.content == "Budget 41")
            let chat = hooked.virtualChatBody ?? hooked.body
            var fields = try object(chat)
            #expect((fields["max_tokens"] != nil) == (kind == .chat))
            #expect(fields["max_completion_tokens"] as? Int == 41)
            let active = ["min_p", "repetition_penalty", "top_a"]
            #expect(hooked.unmappedPresetControls == (kind == .gemini ? active : []))
            #expect(active.allSatisfy { (fields[$0] != nil) == (kind != .gemini) })
            let bridged = try StoryTavernWireAdapter(configuration: config, chat: chat)
            let http = try StoryModelTransport.exchangeRequest(configuration: config, body: bridged.body, record: credential)
            #expect(http.httpBody == direct.body)
            let wire = try object(try #require(http.httpBody))
            if kind == .gemini {
                let settings = try #require(wire["generationConfig"] as? Object)
                #expect(settings["maxOutputTokens"] as? Int == 41 && settings["seed"] as? Int == 0 && settings["topK"] as? Int == 12)
                fields["min_p"] = 0.05
                let edited = try JSONSerialization.data(withJSONObject: fields)
                #expect(throws: StoryModelWireError.unsupportedBridge) {
                    try StoryTavernWireAdapter(configuration: config, chat: edited)
                }
            } else {
                #expect(wire["min_p"] as? Double == 0.05 && wire["top_a"] as? Double == 0.14)
                #expect(wire["repetition_penalty"] as? Double == 1.04 && wire["seed"] as? Int == 0)
                #expect(wire["max_tokens"] as? Int == (kind == .text ? 41 : 4))
            }
            // Preset body overrides take priority, then exclusions. A control
            // explicitly excluded by the player needs no compatibility notice.
            let modified = raw.replacingOccurrences(of: #""max_tokens":4"#,
                with: #""min_p":0.54,"reasoning_effort":"high","max_tokens":4"#)
                .replacingOccurrences(of: #""prompts":"#, with: #""custom_exclude_body":"top_a","prompts":"#)
            let edited = try StoryPresetParser.parse(Data(modified.utf8), fallbackName: "Hill")
            let next = try StoryGenerationBuilder.prepare(session: session, turns: [], preset: edited,
                action: "渡河", configuration: config, tavern: options)
            let changed = try StoryTavernWireAdapter(configuration: config, chat: next.virtualChatBody ?? next.body)
            let posted = try StoryModelTransport.exchangeRequest(configuration: config, body: changed.body, record: credential)
            #expect(posted.httpBody == next.body)
            let packet = try object(next.body)
            let sent = packet["generationConfig"] as? Object ?? packet
            #expect(sent["top_a"] == nil)
            if kind == .gemini {
                #expect(next.unmappedPresetControls == ["min_p", "reasoning_effort", "repetition_penalty"])
                #expect(sent["min_p"] == nil && sent["reasoning_effort"] == nil)
            } else {
                #expect(next.unmappedPresetControls.isEmpty)
                #expect(sent["min_p"] as? Double == 0.54 && sent["reasoning_effort"] as? String == "high")
            }
        }
        #expect(preset.parameters["min_p"] == "0.05" && preset.parameters["top_a"] == "0.14")
    }

    // Empty OpenAI stop values must not become a scalar or null stopSequences.
    @Test func providerStopConversionOmitsEmptyValuesButKeepsConfiguredAndLiteralStops() throws {
        for kind in [StoryModelProtocol.chat, .text, .gemini] {
            var settings = StoryModelProtocolSettings(kind: kind)
            settings.includeTemplateStops = false
            let config = try record(settings).validated()
            let key = kind == .gemini ? "stopSequences" : "stop"
            let empty: [Any] = [NSNull(), "", [String](), ["", ""]]
            for value in empty {
                let input = try body(["stop": value])
                let sent = try StoryModelWire.encode(configuration: config, body: input)
                let wire = try object(sent)
                if kind == .chat {
                    #expect(input == sent)
                } else {
                    let controls = wire["generationConfig"] as? Object ?? wire
                    #expect(controls[key] == nil)
                    #expect(try StoryTavernWireAdapter(configuration: config, chat: input).body == sent)
                }
            }
            settings.stopSequences = ["END", "  "]
            let merged = try record(settings).validated()
            let input = try body(["stop": ["!", "", "END", "!"]])
            let wire = try object(StoryModelWire.encode(configuration: merged, body: input))
            let controls = wire["generationConfig"] as? Object ?? wire
            #expect(controls[key] as? [String] == ["!", "END", "  "])
        }
    }

    @Test func manualPresetTaskUsesTheTaskProtocolAndRespectsExcludedSampling() async throws {
        let fixture = try EPUBLibraryFixture()
        defer { fixture.remove() }
        let file = fixture.root.appendingPathComponent("notes.json")
        let source = #"""
        {"temperature":0,"top_p":0.7,"top_k":0,"seed":-1,"custom_exclude_body":"top_p",
         "prompts":[{"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"chatHistory","enabled":true}],
          "xiaobai_ext":{"scheduledTasks":[{"id":"recap","name":"Notes","interval":1,
            "x":{"LittleWhiteBox":{"tplRaw":{"scaffold":[{"role":"user","text":"Recap"}]}}}}]}}]}
        """#
        try Data(source.utf8).write(to: file)
        let preset = try await fixture.service.importStoryPreset(from: file)
        let session = try await fixture.service.startStory(book: nil, roleKind: .original, roleName: "访客",
            premise: "雨停", presetID: preset.summary.id)
        let target = try record(.init(kind: .gemini), stream: false).validated()
        let transport = StoryModelTransport(configuration: target) { selected, data in
            let wire = try StoryModelWire.encode(configuration: selected, body: data)
            let payload = try #require(try JSONSerialization.jsonObject(with: wire) as? [String: Any])
            let settings = try #require(payload["generationConfig"] as? [String: Any])
            #expect(settings["temperature"] as? Double == 0)
            #expect(settings["topP"] == nil && settings["topK"] == nil && settings["seed"] == nil)
            return "[summary]one[/summary]"
        }
        let result = try await fixture.service.runStoryPresetScheduledTask(sessionID: session.id, taskID: "recap",
                                                                          transport: transport)
        #expect(result == ["Notes.summary": "one"])
    }

    @Test func unsupportedToolsAndInvalidTemplatesRejectBeforeDispatch() throws {
        for kind in [StoryModelProtocol.text, .gemini] {
            let saved = try record(.init(kind: kind))
            let config = try saved.validated()
            let tools = try body(["tools": [["type": "function"]]])
            #expect(throws: StoryModelWireError.unsupportedTools) {
                try StoryModelTransport.request(configuration: config, body: tools, record: saved)
            }
            let invalid = try body(["messages": [["role": "tool", "content": "orphan"]]])
            #expect(throws: StoryModelWireError.messages) { try StoryModelWire.encode(configuration: config, body: invalid) }
            let malformedStops = try body(["stop": ["unexpected": true]])
            #expect(throws: StoryModelWireError.stops) { try StoryModelWire.encode(configuration: config, body: malformedStops) }
        }
        var settings = StoryModelProtocolSettings(kind: .text, template: .custom)
        settings.lineFormat = "missing"
        #expect(settings.issue != nil)
        #expect(throws: StoryModelWireError.format) { try record(settings) }

        // A complete batch must work in both OpenAI formats, even when SSE
        // fragments arrive out of order. Impossible indices still fail closed.
        func calls(_ indices: [Int], stream: Bool) throws -> [String] {
            let fragments = indices.map { index -> Object in
                var item: Object = ["id": "call-\(index)", "type": "function",
                                    "function": ["name": "fixture", "arguments": "{}"]]
                if stream { item["index"] = index }
                return item
            }
            let key = stream ? "delta" : "message"
            let choice: Object = [key: ["tool_calls": fragments], "finish_reason": "tool_calls"]
            let data = try JSONSerialization.data(withJSONObject: ["choices": [choice]])
            let json = String(decoding: data, as: UTF8.self)
            let input = stream ? frame(json) : json
            var parser = Parser(format: stream ? .stream : .json, allowsTools: true)
            for byte in input.utf8 { _ = try parser.feed(byte) }
            return try parser.finishReply().calls.map(\.id)
        }
        let indices = Array(0...32)
        let ids = indices.map { "call-\($0)" }
        #expect(try calls(indices, stream: false) == ids)
        #expect(try calls(Array(indices.reversed()), stream: true) == ids)
        for malformed in [[-1], [0, 2], [Int.max]] {
            #expect(throws: StoryModelTransportError.malformed) { try calls(malformed, stream: true) }
        }
    }

    @Test func matchingAcrossUnicodeChunksNeverLeaksTentativeStop() {
        var matcher = StoryStopMatcher(["", "雨🌙停", "雨🌙过", "雪", "avab", "ba"])
        let visible = ["灯雨", "🌙", "落，雨🌙", "停在这里"].map { matcher.append($0) }
        let tail = matcher.finish()
        #expect(visible == ["灯", "", "雨🌙落，", ""])
        #expect(tail.isEmpty && matcher.stopped)
        var overlap = StoryStopMatcher(["abcd", "bc"])
        let held = overlap.append("a")
        let emitted = overlap.append("bcdef")
        #expect(held.isEmpty && emitted == "a" && overlap.stopped)
        var canonical = StoryStopMatcher(["é"])
        let decomposed = canonical.append("e\u{301}")
        #expect(decomposed == "é" && !canonical.stopped)
        #expect(StoryModelProtocolSettings(stopSequences: ["é"]) != StoryModelProtocolSettings(stopSequences: ["e\u{301}"]))
        let long = String(repeating: "A", count: 4097)
        var repeated = StoryStopMatcher([long + "Z"])
        let extra = repeated.append(long + "AA")
        let incomplete = repeated.finish()
        #expect(extra == "AA" && incomplete == long)
    }

    @Test func textCompletionJSONAndStreamRespectTerminalEvidence() throws {
        let part = frame(#"{"choices":[{"index":0,"text":"北岸<|"}]}"#)
        let ending = frame(#"{"choices":[{"text":"end|>不应显示"}]}"#)
        let marker = ["<|end|>"]
        #expect(try parse(part + ending, .text, stops: marker) == "北岸")
        #expect(try parse(part + frame("[DONE]"), .text, stops: marker) == "北岸<|")
        #expect(throws: StoryModelTransportError.truncated) { try parse(part, .text, stops: marker) }
        let whole = #"{"choices":[{"index":0,"text":"答复<|end|>后续","finish_reason":"stop"}]}"#
        #expect(try parse(whole, .text, format: .json, stops: marker) == "答复")
        let tooLong = whole.replacingOccurrences(of: "\"stop\"", with: "\"length\"")
        #expect(throws: StoryModelTransportError.length) { try parse(tooLong, .text, format: .json, stops: marker) }
        #expect(throws: StoryModelTransportError.malformed) { try parse(part, .chat) }
        #expect(throws: StoryModelTransportError.malformed) { try parse(frame(#"{"choices":[{"text":"a"},{"text":"b"}]}"#), .text) }
    }

    @Test func geminiStreamDistinguishesThoughtsSafetyAndIncompleteReplies() throws {
        let thought = frame(#"{"candidates":[{"content":{"parts":[{"thought":true,"text":"想停"}]}}]}"#)
        let prose = frame(#"{"candidates":[{"index":0,"content":{"role":"model","parts":[{"text":"天"},{"text":"明"}]}}]}"#)
        let terminal = frame(#"{"candidates":[{"finishReason":"STOP"}]}"#)
        let usage = frame(#"{"usageMetadata":{"totalTokenCount":10}}"#)
        #expect(try parse(thought + prose + terminal + usage, .gemini, stops: ["停"]) == "<thinking>\n想停\n</thinking>\n\n天明")
        #expect(throws: StoryModelTransportError.truncated) { try parse(prose + usage, .gemini) }
        #expect(throws: StoryModelTransportError.truncated) { try parse(prose + frame("[DONE]"), .gemini) }
        #expect(throws: StoryModelTransportError.empty) { try parse(thought + terminal, .gemini) }
        let full = #"{"candidates":[{"content":{"parts":[{"text":"天明"}]},"finishReason":"STOP"}]}"#
        #expect(try parse(full, .gemini, format: .json) == "天明")
        #expect(throws: StoryModelTransportError.refusal) { try parse(#"{"promptFeedback":{"blockReason":"SAFETY"}}"#, .gemini, format: .json) }
        #expect(throws: StoryModelTransportError.length) { try parse(full.replacingOccurrences(of: "STOP", with: "MAX_TOKENS"), .gemini, format: .json) }
        let call = #"{"candidates":[{"content":{"parts":[{"functionCall":{"name":"unused"}}]},"finishReason":"STOP"}]}"#
        #expect(throws: StoryModelTransportError.unsupportedTools) { try parse(call, .gemini, format: .json) }
    }

    @Test func catalogKeysStayBoundAndPaginationCannotChangeAuthority() throws {
        let saved = try record(.init(kind: .gemini))
        let runtime = try #require(saved.runtime)
        let first = try StoryModelCatalog.request(endpoint: root, apiKey: "", approvedLANEndpoint: nil,
                                                  runtime: runtime, model: model, read: { saved })
        #expect(first.url?.absoluteString == root + "/models" && first.httpMethod == "GET")
        #expect(first.value(forHTTPHeaderField: "x-goog-api-key") == saved.apiKey)
        let other = try StoryModelCatalog.request(endpoint: root, apiKey: "", approvedLANEndpoint: nil,
                                                  runtime: runtime, model: "different", read: { saved })
        #expect(other.value(forHTTPHeaderField: "x-goog-api-key") == nil)
        let page = try StoryModelCatalog.geminiPage(Data(#"{"models":[{"name":"models/ok","supportedGenerationMethods":["generateContent"]},{"name":"models/skip","supportedGenerationMethods":["embedContent"]},{"name":"models/../other"}],"nextPageToken":"https://other.invalid/?a=b&c=d#f"}"#.utf8))
        #expect(page.models == ["ok"])
        let token = try #require(page.next)
        let next = try StoryModelCatalog.pageRequest(first, token: token)
        let url = try #require(next.url)
        #expect(url.host == first.url?.host && url.path == first.url?.path && url.fragment == nil)
        let parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(parts.queryItems == [URLQueryItem(name: "pageToken", value: token)])
        #expect(throws: StoryModelCatalog.Failure.self) { try StoryModelCatalog.pageRequest(next, token: token) }
    }

    @Test func contextWindowSurvivesProfileEditsAndRejectsInvalidValues() throws {
        let decoder = JSONDecoder()
        let legacy = try decoder.decode(StoryModelRuntimeSettings.self, from: Data(#"{"contextTurnLimit":5}"#.utf8))
        #expect(legacy.contextTurnLimit == 5 && legacy.contextWindow == nil)
        var data: Data?
        let storage = Vault.ProfileStorage(read: { data }, write: { data = $0 })
        let id = UUID()
        func save(_ runtime: StoryModelRuntimeSettings?) throws {
            _ = try Vault.saveProfile(id: id, name: "独立窗口", role: .chat, endpoint: root, model: model,
                                      apiKey: "fixture", runtime: runtime, storage: storage, readChat: { nil })
        }
        func saved() throws -> StoryModelConfiguration {
            try #require(try Vault.loadConfiguration(forProfileID: id, storage: storage))
        }
        var runtime = StoryModelRuntimeSettings(contextTurnLimit: 3, contextWindow: 32768, defaultMaxTokens: 512)
        var main = try record(.init())
        main.runtime = runtime
        let bytes = try JSONEncoder().encode(main)
        let restored = try decoder.decode(Vault.Record.self, from: bytes)
        #expect(try restored.validated().runtime == runtime)
        try save(runtime)
        try save(nil) // editing only metadata preserves all existing runtime options
        #expect(try saved().runtime == runtime)
        let prior = data
        for bad in [0, -1] {
            runtime.contextWindow = bad
            #expect(throws: StoryModelVaultError.self) { try save(runtime) }
            #expect(data == prior)
            #expect(throws: DecodingError.self) {
                try decoder.decode(StoryModelRuntimeSettings.self, from: JSONEncoder().encode(runtime))
            }
        }
        runtime.contextWindow = Int.max
        try save(runtime)
        #expect(try saved().runtime.contextWindow == Int.max)
        runtime.contextWindow = nil
        try save(runtime)
        let cleared = try saved().runtime
        #expect(cleared.contextWindow == nil && cleared.contextTurnLimit == 3 && cleared.defaultMaxTokens == 512)
    }

    @Test func updatingOneActorProfileCannotRetargetAnExistingPreview() throws {
        var data: Data?
        let storage = Vault.ProfileStorage(read: { data }, write: { data = $0 })
        let runtime = StoryModelRuntimeSettings(protocolSettings: .init(kind: .text, template: .alpaca))
        let first = try Vault.saveProfile(name: "甲", role: .chat, endpoint: root, model: model, apiKey: "first",
                                          runtime: runtime, storage: storage, readChat: { nil })
        let second = try Vault.saveProfile(name: "乙", role: .chat, endpoint: root, model: model, apiKey: "second",
                                           runtime: runtime, storage: storage, readChat: { nil })
        let a = try #require(try Vault.loadConfiguration(forProfileID: first.id, storage: storage))
        let b = try #require(try Vault.loadConfiguration(forProfileID: second.id, storage: storage))
        func boundKey(_ config: StoryModelConfiguration) throws -> String? {
            try Vault.readRecord(matching: config, storage: storage, readChat: { throw StoryModelVaultError.unavailable })?.apiKey
        }
        #expect(first.protocolKind == .text && a != b && a.runtime == runtime)
        #expect(try boundKey(a) == "first")
        #expect(try boundKey(b) == "second")
        try Vault.saveProfile(id: first.id, name: "甲", role: .chat, endpoint: root, model: model, apiKey: "rotated",
                              runtime: runtime, storage: storage, readChat: { nil })
        #expect(try boundKey(a) == nil)
        let changed = try #require(try Vault.loadConfiguration(forProfileID: first.id, storage: storage))
        #expect(try boundKey(changed) == "rotated")
        let moved = "https://elsewhere.invalid/v1"
        #expect(throws: StoryModelVaultError.self) {
            try Vault.saveProfile(id: first.id, name: "甲", role: .chat, endpoint: moved, model: model, apiKey: "",
                                  preserveSavedKeyIfEmpty: true, runtime: runtime, storage: storage, readChat: { nil })
        }
        try Vault.saveProfile(id: first.id, name: "甲", role: .chat, endpoint: moved, model: model, apiKey: "moved",
                              runtime: runtime, storage: storage, readChat: { nil })
        #expect(try boundKey(changed) == nil)
        #expect(try boundKey(b) == "second")
        let oldPrimary = try Vault.configuration(endpoint: root, model: model)
        try Vault.saveProfile(name: "非主档", role: .chat, endpoint: root, model: model, apiKey: "other",
                              storage: storage, readChat: { nil })
        let replacement = Vault.Record(endpoint: moved + "/chat/completions", model: model, apiKey: "new", approvedLANEndpoint: nil)
        #expect(try Vault.readRecord(matching: oldPrimary, storage: storage, readChat: { replacement }) == nil)
        data = nil
        #expect(try boundKey(b) == nil)
    }

    @Test func summaryAndOnboardingPersistTheirOwnProtocolAndApproval() throws {
        var data: Data?
        let storage = Vault.ProfileStorage(read: { data }, write: { data = $0 })
        let primary = try record(.init(kind: .gemini))
        let runtime = try #require(primary.runtime)
        let summary = try Vault.saveSummaryConfiguration(endpoint: root, model: model, apiKey: "summary",
                                                         runtime: runtime, storage: storage, readChat: { primary })
        let opening = try Vault.saveOnboardingConfiguration(endpoint: root, model: model, apiKey: "opening",
                                                            runtime: runtime, storage: storage, readChat: { primary })
        let loaded = try #require(try Vault.loadOnboardingConfiguration(storage: storage))
        #expect(opening == loaded && opening.runtime.protocolSettings.kind == .gemini)
        let record = try #require(try Vault.readRecord(matching: summary, storage: storage, readChat: { primary }))
        #expect(try Vault.credential(for: summary, record: record) == "summary")
        #expect(throws: StoryModelVaultError.self) { try Vault.credential(for: summary, record: record, requireDirectApproval: true) }
        #expect(throws: StoryModelVaultError.self) { try Vault.updateSummaryDirectSend(true, expected: opening, storage: storage) }
        try Vault.updateSummaryDirectSend(true, expected: summary, storage: storage)
        let approved = try #require(try Vault.readRecord(matching: summary, storage: storage, readChat: { primary }))
        #expect(try Vault.credential(for: summary, record: approved, requireDirectApproval: true) == "summary")
        #expect(try Vault.readRecord(matching: loaded, storage: storage, readChat: { primary })?.apiKey == "opening")
        try Vault.clearOnboardingConfiguration(storage: storage)
        #expect(try Vault.readRecord(matching: loaded, storage: storage, readChat: { primary }) == nil)
        let copied = try Vault.saveProfile(name: "同址", role: .summary, endpoint: root, model: model, apiKey: "",
                                           runtime: runtime, copyCurrentChatKey: true, storage: storage, readChat: { primary })
        let config = try #require(try Vault.loadConfiguration(forProfileID: copied.id, storage: storage))
        #expect(try Vault.readRecord(matching: config, storage: storage, readChat: { nil })?.apiKey == primary.apiKey)
        try Vault.saveSummaryConfiguration(endpoint: "https://other.invalid", model: model, apiKey: "changed",
                                           runtime: runtime, storage: storage, readChat: { nil })
        #expect(throws: StoryModelVaultError.self) { try Vault.updateSummaryDirectSend(true, expected: summary, storage: storage) }
    }

    @Test func healthCheckUsesSelectedRouteAndNeverProbesUnapprovedHTTP() async throws {
        let text = StoryModelRuntimeSettings(protocolSettings: .init(kind: .text))
        let blocked = try await StoryModelHealthChecker.check(.chat, endpoint: "10.0.0.1:9000", model: model,
                                                              approvedLANEndpoint: nil, runtime: text) { _ in
            Issue.record("Unapproved target reached catalog closure")
            return []
        }
        #expect(blocked.suggestedAction == .approveHTTP)
        let gemini = StoryModelRuntimeSettings(streamEnabled: false, protocolSettings: .init(kind: .gemini))
        let ok = try await StoryModelHealthChecker.check(.chat, endpoint: root, model: model, approvedLANEndpoint: nil,
                                                         runtime: gemini) { target in
            #expect(target == root + "/models/" + model + ":generateContent")
            return [model]
        }
        #expect(ok.status == .ok && ok.matchedModelInCatalog == true)
    }

    private actor Preview {
        private var values: [String] = []
        func append(_ text: String) { values.append(text) }
        func snapshot() -> [String] { values }
    }

    @Test func transportBreaksAtLocalStopBeforeUntrustedTrailer() async throws {
        let url = try #require(URL(string: root + "/completions"))
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                                   headerFields: ["Content-Type": "text/event-stream"]))
        let raw = frame(#"{"choices":[{"text":"灯光<"}]}"#) + frame(#"{"choices":[{"text":"STOP>越界"}]}"#)
            + frame(#"{"error":{"message":"trailing"}}"#)
        let (bytes, source) = AsyncStream<UInt8>.makeStream()
        for byte in raw.utf8 { source.yield(byte) }
        source.finish()
        let preview = Preview()
        let reply = try await StoryModelTransport.receiveReply(bytes, response: response, allowsTools: false,
                                                                protocolKind: .text, stopSequences: ["<STOP>"]) {
            await preview.append($0)
        }
        let values = await preview.snapshot()
        #expect(reply.text == "灯光" && reply.calls.isEmpty)
        #expect(!values.isEmpty && values.allSatisfy { $0 == "灯光" })
    }

    @Test func styleGenerationKeepsTheSelectedActorAndProtocol() async throws {
        let session = StorySession(id: UUID(), bookID: "", versionID: "", bookTitle: "画面", roleKind: .original,
                                   roleName: "访客", premise: "", opening: "渡口的夜雨", presetID: nil, createdAt: Date())
        var data: Data?
        let storage = Vault.ProfileStorage(read: { data }, write: { data = $0 })
        for kind in [StoryModelProtocol.text, .gemini] {
            let runtime = StoryModelRuntimeSettings(streamEnabled: false, protocolSettings: .init(kind: kind, template: .chatML))
            let saved = try Vault.saveProfile(name: "画面", role: .summary, endpoint: root, model: model, apiKey: "style-only",
                                              runtime: runtime, storage: storage, readChat: { nil })
            let config = try #require(try Vault.loadConfiguration(forProfileID: saved.id, storage: storage))
            let draft = StoryStyleDirector.prepare(session: session, configuration: config)
            let expected = try StoryStyleDirector.body(draft)
            let wire = try object(expected)
            #expect(wire["messages"] == nil && wire[kind == .text ? "prompt" : "contents"] != nil)
            let recipe = try await StoryStyleDirector.generate(draft) { received, bytes in
                #expect(received == config && received.assignedProfileID == saved.id)
                #expect(received.credentialScope == .summary && bytes == expected)
                return #"{"palette":"deepOrbit","atmosphere":"rainFog","typography":"classicSerif"}"#
            }
            #expect(recipe.palette == "deepOrbit" && recipe.atmosphere == "rainFog")
        }
    }

    @Test func automaticFallbackRechecksTheSelectedChatOrSpeakerWithoutRerouting() throws {
        var data: Data?
        let storage = Vault.ProfileStorage(read: { data }, write: { data = $0 })
        var saved = try record(.init(kind: .chat))
        saved.directStorySend = true
        saved.embeddingBindingID = UUID()
        let original = try saved.validated()
        func checkChat(_ active: StoryModelConfiguration?) throws {
            try Vault.verifyAutomaticFallback(original, fallback: original, storage: storage, currentChat: { active })
        }
        try checkChat(original)
        var runtime = original.runtime
        runtime.contextWindow = 4096
        let reduced = try Vault.updatingRuntime(runtime, directStorySend: true, expected: original, record: saved)
        #expect(reduced.embeddingBindingID == original.embeddingBindingID)
        #expect(throws: StoryModelVaultError.self) { try checkChat(reduced.validated()) }
        #expect(throws: StoryModelVaultError.self) { try checkChat(nil) }
        saved.embeddingBindingID = UUID()
        #expect(throws: StoryModelVaultError.self) { try checkChat(saved.validated()) }

        // A speaker can use a different saved profile on the very same route.
        // Do not look up the default chat or silently fall back to it after an edit.
        let profile = try Vault.saveProfile(name: "讲述者", role: .chat, endpoint: root, model: model,
            apiKey: "speaker-A", directStorySend: true, storage: storage, readChat: { nil })
        let speaker = try #require(try Vault.loadConfiguration(forProfileID: profile.id, storage: storage))
        func checkSpeaker() throws {
            try Vault.verifyAutomaticFallback(speaker, fallback: speaker, storage: storage) {
                Issue.record("Unexpected fallback to the default chat")
                return original
            }
        }
        try checkSpeaker()
        try Vault.saveProfile(id: profile.id, name: "讲述者", role: .chat, endpoint: root, model: model,
            apiKey: "speaker-B", directStorySend: true, storage: storage, readChat: { nil })
        #expect(throws: StoryModelVaultError.self) { try checkSpeaker() }
        let summary = try Vault.saveSummaryConfiguration(endpoint: root, model: model, apiKey: "summary",
            directStorySend: true, storage: storage, readChat: { nil })
        try Vault.verifyAutomaticFallback(summary, fallback: speaker, storage: storage) {
            throw StoryModelVaultError.configurationChanged
        }
    }

    @Test func staleChatSettingsCannotApproveAReplacementWithMatchingParameters() throws {
        var old = try record(.init(kind: .chat))
        let replacement = Vault.Record(endpoint: old.endpoint, model: old.model, apiKey: "changed",
            approvedLANEndpoint: nil, runtime: old.runtime, embeddingBindingID: UUID())
        let oldBindings: [UUID?] = [nil, UUID()]
        for binding in oldBindings {
            old.embeddingBindingID = binding
            let expected = try old.validated()
            let current = try replacement.validated()
            #expect(expected == current && !current.matchesSelection(expected))
            #expect(throws: StoryModelVaultError.self) {
                _ = try Vault.updatingRuntime(expected.runtime, directStorySend: true, expected: expected, record: replacement)
            }
            let approved = try Vault.updatingRuntime(current.runtime, directStorySend: true, expected: current, record: replacement)
            #expect(approved.directStorySend == true && approved.apiKey == replacement.apiKey)
            #expect(approved.embeddingBindingID != current.embeddingBindingID)
        }
    }

    @Test func directorFollowsTheApprovedRecordAndRejectsChangedKeysBeforeSending() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var data: Data?
        let storage = Vault.ProfileStorage(read: { data }, write: { data = $0 })
        var saved = try record(.init(kind: .chat))
        saved.directStorySend = true
        func selected() throws -> StoryModelConfiguration {
            try StoryIllustrationDirector.selectedModel(summary: nil, chat: saved.validated(), follow: true)
        }
        func allowed(_ route: StoryModelConfiguration) throws -> Bool {
            try Vault.readRecord(matching: route, storage: storage, defaults: defaults, readChat: { saved }) != nil
        }
        let legacy = try selected()
        defaults.set(true, forKey: StoryInlineImageGuidance.directorFollowChatKey)
        #expect(try allowed(legacy))
        saved.embeddingBindingID = UUID()
        let bound = try selected()
        #expect(try !allowed(legacy))
        #expect(try allowed(bound))
        saved.embeddingBindingID = UUID()
        let current = try selected()
        #expect(try !allowed(bound))
        #expect(throws: StoryModelVaultError.self) {
            try StoryIllustrationDirector.validateRoute(bound, current: current, automatic: true)
        }
        try StoryIllustrationDirector.validateRoute(current, current: current, automatic: true)
        defaults.set(false, forKey: StoryInlineImageGuidance.directorFollowChatKey)
        #expect(try !allowed(current))

        func summary(_ key: String) throws -> StoryModelConfiguration {
            let configuration = try Vault.saveSummaryConfiguration(endpoint: root, model: model, apiKey: key,
                directStorySend: true, storage: storage, readChat: { nil })
            return try StoryIllustrationDirector.selectedModel(summary: configuration, chat: nil, follow: false)
        }
        let first = try summary("summary-A")
        let next = try summary("summary-B")
        #expect(throws: StoryModelVaultError.self) {
            try StoryIllustrationDirector.validateRoute(first, current: next, automatic: true)
        }
        #expect(try !allowed(first))
        #expect(try allowed(next))
    }
}
