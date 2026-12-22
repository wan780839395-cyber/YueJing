import Foundation
@testable import ReaderDomain
import Testing
import UIKit
import WebKit
import XCTest
@testable import YueJing

/// A disposable document runs the same JavaScript installed by the resident host.
/// Only the chat shell, native callbacks and in-memory package source are fixtures.
@MainActor
@Suite(.serialized)
struct StoryTavernBrowserTests {
    @Test func retiredPanelWaitsForCommittedResumeOrAnExplicitNewAttempt() {
        var panel = StoryHostPanelState()
        let first = panel.attempt
        panel.receive(.loaded(true), attempt: first)
        #expect(panel.phase == .ready)
        panel.receive(.retired, attempt: first)
        panel.receive(.loaded(true), attempt: first)
        #expect(panel.phase == .retired)
        panel.receive(.resumed, attempt: first)
        #expect(panel.phase == .ready)
        panel.receive(.retired, attempt: first)
        panel.retry()
        let retry = panel.attempt
        panel.receive(.resumed, attempt: first)
        panel.receive(.loaded(true), attempt: first)
        #expect(panel.phase == .loading)
        panel.receive(.loaded(false), attempt: retry)
        panel.receive(.resumed, attempt: retry)
        #expect(panel.phase == .unavailable)
        panel.retry()
        let current = panel.attempt
        panel.receive(.loaded(true), attempt: current)
        panel.receive(.retired, attempt: retry)
        #expect(panel.phase == .ready)
    }

    @MainActor private final class WriteTrace {
        var changes: [Int] = []
        var reads = 0
        var cancelled = false
    }

    @Test func pageSnapshotWaitsForAcceptedAndFollowupWrites() async {
        let writes = StoryTavernPageWrites()
        let trace = WriteTrace()
        writes.enqueue {
            trace.changes.append(1)
            writes.enqueue { trace.changes.append(3) }
        }
        writes.enqueue { trace.changes.append(2) }
        let snapshot: [Int]? = await writes.readSettled {
            trace.reads += 1
            let captured = trace.changes
            if trace.reads == 1 { writes.enqueue { trace.changes.append(4) } }
            return captured
        }
        #expect(snapshot == [1, 2, 3, 4])
        #expect(trace.reads == 2)
    }

    @Test func retiringPageCancelsTheActiveWriteAndItsQueue() async {
        let writes = StoryTavernPageWrites()
        let trace = WriteTrace()
        writes.enqueue {
            trace.changes.append(1)
            writes.cancelAll()
            trace.cancelled = Task.isCancelled
        }
        writes.enqueue { trace.changes.append(2) }
        let oldTail = writes.tail
        await oldTail?.value
        #expect(trace.cancelled)
        #expect(trace.changes == [1])
        #expect(writes.tail == nil)
    }

    @Test func retiredSnapshotDoesNotRetryAgainstTheNextPage() async {
        let writes = StoryTavernPageWrites()
        let trace = WriteTrace()
        let outgoing: Int? = await writes.readSettled {
            trace.reads += 1
            writes.cancelAll()
            writes.enqueue { trace.changes.append(9) }
            return 1
        }
        let incoming: [Int]? = await writes.readSettled { trace.changes }
        #expect(outgoing == nil)
        #expect(trace.reads == 1)
        #expect(incoming == [9])
    }

    // Start at file import. Feed the actual serialized page to the production runtime
    // and pass its unmodified bridge messages through the final native wire builder.
    @Test func webKitImportedSamplingReachesIndependentChatAndTextRequests() async throws {
        typealias Coordinator = StoryTaskJSWebViewRepresentable.Coordinator
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = LibraryService(store: try LibraryStore(root: root))
        let file = root.appendingPathComponent("willow.json")
        try Data(Self.samplerPreset.utf8).write(to: file)
        let imported = try await service.importStoryPreset(from: file)
        let preset = try await service.store.storyPreset(id: imported.summary.id)
        try #require(preset.summary.canSelect)
        let session = try await service.startStory(book: nil, roleKind: .original, roleName: "访客",
                                                   premise: "PRIVATE_STORY", presetID: preset.summary.id)
        for kind in [StoryModelProtocol.chat, .text] {
            let url = try #require(StoryModelVault.normalizedEndpoint("https://fixture.invalid", kind: kind,
                                                                      model: "willow", streamEnabled: false))
            var profile = StoryModelConfiguration(endpoint: try #require(URL(string: url)), model: "willow",
                runtime: .init(streamEnabled: false, defaultTemperature: 0.9, defaultTopP: 0.75,
                               defaultPresencePenalty: 0.7, protocolSettings: .init(kind: kind)))
            profile.assignedProfileID = UUID()
            let selected = profile
            let page = Coordinator.serializeOAISettingsForJS(preset, modelName: selected.model, runtime: selected.runtime,
                modelBinding: StoryHostGenerationRequest.modelBinding(for: selected))
            #expect(!page.contains("NOT_PROJECTED"))
            let script = "const page=\(page), presetName=\(Coordinator.jsonLiteral(preset.summary.name));\n"
            let paths = try await exercise(script + Self.samplerRequests) { web in
                let json = try await withCheckedThrowingContinuation { (reply: CheckedContinuation<String, Error>) in
                    web.evaluateJavaScript("JSON.stringify(window.samplerRequests)") { result, error in
                        if let error { reply.resume(throwing: error) }
                        else { reply.resume(returning: result as? String ?? "") }
                    }
                }
                let requests = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
                try #require(requests.count == 4)
                let backend = FirstTurnBackend()
                let transport = StoryModelTransport(configuration: selected) { target, body in
                    #expect(target == selected)
                    await backend.accept(body)
                    return "answer"
                }
                for payload in requests {
                    let request = try StoryHostGenerationRequest(payload)
                    let reply = try await request.perform(service: service, sessionID: session.id,
                                                          transport: transport, allowCustomEndpoint: false)
                    #expect(reply == "answer")
                }
                let sent = await backend.requests
                try #require(sent.count == 4)
                for (index, final) in sent.enumerated() {
                    let body = try #require(try JSONSerialization.jsonObject(with: final) as? [String: Any])
                    #expect(body["model"] as? String == "willow")
                    if kind == .text {
                        #expect((body["prompt"] as? String)?.contains("ferry") == true && body["messages"] == nil)
                    } else {
                        let messages = try #require(body["messages"] as? [[String: String]])
                        #expect(messages == [["role": "user", "content": "ferry"]] && body["prompt"] == nil)
                    }
                    #expect(body["presence_penalty"] == nil)
                    let wire = String(decoding: final, as: UTF8.self)
                    #expect(!wire.contains("NOT_PROJECTED") && !wire.contains("PRIVATE_STORY"))
                    if index == 3 {
                        #expect(body["reasoning_effort"] == nil)
                        #expect(body["min_p"] == nil && body["top_a"] == nil && body["repetition_penalty"] == nil)
                        #expect(body["seed"] == nil && body["top_k"] == nil && body["temperature"] == nil)
                    } else {
                        #expect(body["reasoning_effort"] as? String == (index == 1 ? "low" : "medium"))
                        #expect(body["min_p"] as? Double == (index == 1 ? 0.21 : 0.13))
                        #expect(body["top_a"] as? Int == 0 && body["top_k"] as? Int == 17)
                        #expect(body["repetition_penalty"] as? Double == 1.06 && body["seed"] as? Int == 0)
                        #expect(body["temperature"] as? Double == 0.4 && body["top_p"] as? Double == 0.75)
                        if index == 1 && kind == .chat {
                            #expect(body["max_completion_tokens"] as? Int == 31 && body["max_tokens"] == nil)
                        } else {
                            #expect(body["max_tokens"] as? Int == (index == 1 ? 31 : 96))
                        }
                    }
                }
            }
            #expect(paths.isEmpty)
        }
        #expect(try await service.store.storyTurns(sessionID: session.id).isEmpty)
    }

    // Inherit from a real preset in the WebKit page. Suppressing an inactive
    // sampler must not mutate the page or erase a one-shot explicit override.
    @Test func webKitGeminiDefaultsAndOneShotOverridesReachTheNativeAdapter() async throws {
        typealias Coordinator = StoryTaskJSWebViewRepresentable.Coordinator
        let source = #"""
        {"name":"Brook","temperature":0,"top_p":1,"top_k":0,"seed":-1,"min_p":0,"top_a":0,"repetition_penalty":1,"reasoning_effort":"high",
         "prompts":[{"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"chatHistory","enabled":true}]}]}
        """#
        let preset = try StoryPresetParser.parse(Data(source.utf8), fallbackName: "Brook")
        let runtime = StoryModelRuntimeSettings(streamEnabled: false, protocolSettings: .init(kind: .gemini))
        let endpoint = try #require(StoryModelVault.normalizedEndpoint("https://fixture.invalid", kind: .gemini,
                                                                      model: "brook", streamEnabled: false))
        let model = StoryModelConfiguration(endpoint: try #require(URL(string: endpoint)), model: "brook", runtime: runtime)
        let page = Coordinator.serializeOAISettingsForJS(preset, modelName: model.model, runtime: runtime,
            modelBinding: StoryHostGenerationRequest.modelBinding(for: model))
        let config = StoryTavernBrowserRuntime.configuration(preset: preset, sessionID: UUID(), automatic: false, scriptState: [:])
        let scenario = "const settings=\(page), config=\(config);\n" + #"""
        step='independent Gemini requests';
        window.__stOpenAIModule={oai_settings:settings};
        context.chatCompletionSettings=settings;
        window.TavernHelper.getLoadedPresetName=()=> 'Brook';
        const sent=window.sentGemini=[];
        window.__yjInstall(config,[],[],item=>receipts.push(item),async payload=>{
          check(payload.type==='generateRaw','only independent generation');
          sent.push(payload);
          return 'ok';
        });
        const api=window.SillyTavern.getContext(), messages=[{role:'user',content:'ferry'}];
        await window.__stOpenAIModule.sendOpenAIRequest('quiet',messages);
        await api.ChatCompletionService.processRequest({messages,seed:0,top_k:15},{presetName:'Brook'});
        await api.generateRawData({prompt:'ferry',api:'openai'});
        check(sent.length===3 && settings.seed===-1 && settings.top_k_openai===0,'preset retained without a retry');
        """#
        let paths = try await exercise(scenario) { web in
            let raw = try await web.evaluateJavaScript("JSON.stringify(window.sentGemini)")
            let text = try #require(raw as? String)
            let requests = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [[String: Any]])
            try #require(requests.count == 3)
            for (index, message) in requests.enumerated() {
                #expect((message["parameters"] as? [String: Any])?["reasoning_effort"] == nil)
                let request = try StoryHostGenerationRequest(message)
                let wire = try request.body(for: model, allowCustomEndpoint: false)
                let json = try #require(try JSONSerialization.jsonObject(with: wire) as? [String: Any])
                let fields = try #require(json["generationConfig"] as? [String: Any])
                #expect(fields["temperature"] as? Double == 0 && fields["topP"] as? Double == 1)
                if index == 1 {
                    #expect(fields["seed"] as? Int == 0 && fields["topK"] as? Int == 15)
                } else {
                    #expect(fields["seed"] == nil && fields["topK"] == nil)
                }
            }
        }
        #expect(paths.isEmpty)
    }

    private static let samplerPreset = #"""
    {"name":"Willow","temperature":0.4,"min_p":0.13,"top_a":0,"top_k":17,"repetition_penalty":1.06,"seed":0,"reasoning_effort":"medium",
     "presence_penalty":0.25,"custom_exclude_body":"presence_penalty","openai_max_tokens":96,
     "custom_url":"https://example.invalid/NOT_PROJECTED","custom_include_body":"{\"extra\":\"NOT_PROJECTED\"}",
     "prompts":[{"identifier":"chatHistory","marker":true}],
     "prompt_order":[{"character_id":100001,"order":[{"identifier":"chatHistory","enabled":true}]}]}
    """#

    private static let samplerRequests = #"""
    step='imported sampling';
    const binding=page.yj_model_binding, text=binding.kind==='text';
    window.__stOpenAIModule={oai_settings:page};
    context.chatCompletionSettings=page;
    window.TavernHelper.getLoadedPresetName=()=>presetName;
    const profiles=[{id:binding.id,name:'Selected',role:'chat',model:binding.model}];
    context.savedModelProfiles=profiles;
    context.extensionSettings.connectionManager={enabled:true,profiles};
    const sent=window.samplerRequests=[];
    const runtime=window.__yjInstall({session:'synthetic',manual:text},[],[],item=>receipts.push(item),async payload=>{
      check(payload.type==='generateRaw','only independent generation');
      sent.push(payload);
      return 'answer';
    });
    const api=window.SillyTavern.getContext(), service=api.ConnectionManagerRequestService;
    const messages=[{role:'user',content:'ferry'}];
    check(!('presence_penalty' in page) && !('pres_pen_openai' in page),'exclude both names even with a profile default');
    await service.sendRequest(binding.id,messages);
    if(text)await api.TextCompletionService.processRequest({prompt:messages,min_p:0.21,max_new_tokens:31,reasoning_effort:'low'},{presetName});
    else await api.ChatCompletionService.processRequest({messages,min_p:0.21,max_completion_tokens:31,reasoning_effort:'low'},{presetName});
    await api.generateRawData({prompt:'ferry',api:text?'textgenerationwebui':'openai'});
    await service.sendRequest(binding.id,messages,undefined,{includePreset:false});
    check(sent.length===4 && page.min_p===0.13 && page.openai_max_tokens===96,'one per call, no preset mutation');
    """#

    // Address an image and a whitespace-only user line through the real host.
    // Neither a stale page nor a guessed side may write the other reply.
    @Test func webKitPersistsVariablesOnAttachmentAndBlankFloorsWithoutShiftingTheReply() async throws {
        let defaults = UserDefaults.standard
        let keys = [StoryCustomScheduledTaskStore.masterEnabledKey, StoryPluginBridgeSettings.allowExternalNetworkKey,
                    "story.globalPresetID", "story.globalPresetDisabled"]
        let prior = keys.map { ($0, defaults.object(forKey: $0)) }
        defer { for (key, value) in prior { defaults.set(value, forKey: key) } }
        defaults.set(true, forKey: StoryCustomScheduledTaskStore.masterEnabledKey)
        defaults.set(false, forKey: "story.globalPresetDisabled")
        StoryPluginBridgeSettings.setAllowExternalNetwork(false)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = LibraryService(store: try LibraryStore(root: root))
        let file = root.appendingPathComponent("floors.json")
        try Data(#"""
        {"name":"Floors","prompts":[{"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"chatHistory","enabled":true}]}],
         "extensions":{"SPreset":{"FinalRequestProcessing":{"enabled":true,"script":"return request;"}}}}
        """#.utf8).write(to: file)
        let preset = try await service.importStoryPreset(from: file)
        defaults.set(preset.summary.id, forKey: "story.globalPresetID")
        let input = try StoryChatJSONL.inspect(Data(#"""
        {"user_name":"Lee","character_name":"Anne"}
        {"name":"Anne","mes":"","extra":{"image":"lamp.png","token":"private-key"}}
        {"name":"Anne","mes":"hidden-note","is_system":true}
        {"name":"Lee","is_user":true,"mes":"   "}
        {"name":"Anne","mes":"waiting","variables":[{"reply":1}]}
        """#.utf8))
        let room = try await service.store.importStoryChat(input, title: "Floors")
        let before = try await service.store.storyTurns(sessionID: room.id)
        try #require(before.count == 3)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }
        let host = StoryPersistentWebHost(sessionID: room.id)
        defer { host.teardown() }
        host.attach(to: controller.view, interactive: true)
        await host.prewarmIfNeeded(session: room, presetID: preset.summary.id, service: service)
        let script = #"""
        const ctx=SillyTavern.getContext(), rows=getChatMessages('0-last');
        if(rows.length!==3 || rows[0].extra.image!=='lamp.png' || rows[0].message!=='' ||
           rows[1].message!=='   ' || !rows[1].is_user || rows[2].message!=='waiting' ||
           JSON.stringify(rows).includes('private-key') || JSON.stringify(rows).includes('hidden-note'))return 'projection';
        let refused=false;
        try {
          setChatMessages([{message_id:0,data:{partial:true}},{message_id:2,message:'   ',data:{bad:1}}]);
        } catch { refused=true; }
        if(!refused || !await ctx.saveChat() || ctx.chat[2].mes!=='waiting' ||
           ctx.chat[0].data.partial || ctx.chat[2].data.bad)return 'partial';
        setChatMessages([{message_id:0,message:'',data:{lamp:true}},
                         {message_id:1,message:'   ',data:{player:2}}]);
        if(!await ctx.saveChat())return 'rejected';
        return getChatMessages('0-last').map(m=>Object.keys(m.data).join()).join('|');
        """#
        let result = try await withCheckedThrowingContinuation { (reply: CheckedContinuation<String, Error>) in
            host.webView.__callAsyncJavaScript(script, arguments: [:], inFrame: nil, in: .page) { value, error in
                if let error { reply.resume(throwing: error) }
                else { reply.resume(returning: value as? String ?? "") }
            }
        }
        #expect(result == "lamp|player|reply")
        func write(_ turn: StoryTurn, user: Bool) throws -> StoryHostMessageWrite {
            try #require(StoryHostMessageWrite(["callId": "old", "turn_id": turn.id.uuidString, "is_user": user,
                                               "swipe_id": turn.messageSwipeIndex(isUser: user),
                                               "previous": [String: Any](), "variables": ["late": 1]]))
        }
        let late = try write(before[0], user: false)
        let receipt = try await late.save(expected: before[0], sessionID: room.id, service: service)
        #expect(!receipt.saved && receipt.turn.messageVariables(isUser: false)["lamp"] as? Bool == true)
        for (turn, user) in [(before[0], true), (before[1], false)] {
            do {
                _ = try await write(turn, user: user).save(expected: turn, sessionID: room.id, service: service)
                Issue.record("An absent or private side accepted the write")
            } catch StoryTurnError.staleCount {}
        }
        let reopened = try LibraryStore(root: root)
        let saved = try await reopened.storyTurns(sessionID: room.id)
        #expect(saved.map(\.id) == before.map(\.id))
        try #require(saved.count == 3)
        #expect(saved[0].messageVariables(isUser: false)["lamp"] as? Bool == true && saved[1] == before[1])
        #expect(saved[2].messageVariables(isUser: true)["player"] as? Int == 2)
        #expect(saved[2].messageVariablesJSON(isUser: false) == before[2].messageVariablesJSON(isUser: false))
    }

    // A real resident page, its message handler and the same SQLite store as
    // the theater. No imported helper or model endpoint participates.
    @Test func webKitSwitchesPromptPacksThroughBothAliasesAndReloadsTheActualRequest() async throws {
        let defaults = UserDefaults.standard
        let keys = [StoryCustomScheduledTaskStore.masterEnabledKey, StoryPluginBridgeSettings.allowExternalNetworkKey,
                    "story.globalPresetID", "story.globalPresetDisabled"]
        let prior = keys.map { ($0, defaults.object(forKey: $0)) }
        defer { for (key, value) in prior { defaults.set(value, forKey: key) } }
        for key in keys { defaults.removeObject(forKey: key) }
        defaults.set(true, forKey: StoryCustomScheduledTaskStore.masterEnabledKey)
        StoryPluginBridgeSettings.setAllowExternalNetwork(false)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = LibraryService(store: try LibraryStore(root: root))
        let file = root.appendingPathComponent("alternate.json")
        let bytes = Data(#"""
        {"name":"Season","prompts":[{"identifier":"one","role":"system","content":"MORNING"},
          {"identifier":"two","role":"system","content":"OLD_HIDDEN"},
          {"identifier":"three","role":"system","content":"EARLY"},
          {"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"one","enabled":true},
          {"identifier":"two","enabled":false},{"identifier":"three","enabled":true},{"identifier":"chatHistory","enabled":true}]}],
         "extensions":{"weather":{"choice":"east","bundles":{"east":{"one":"MORNING","two":"OLD_HIDDEN","three":"EARLY"},
          "west":{"one":"NEW_HIDDEN","two":"NIGHT","three":"LATE"}},"password":"OMIT_PASSWORD"},
          "other":{"unrelated":"OMIT_OTHER"},
          "regex_scripts":[{"scriptName":"Suffix","findRegex":"/dawn/g","replaceString":"dawn!","placement":[2],"markdownOnly":true}],
          "SPreset":{"FinalRequestProcessing":{"enabled":true,"script":"return request;"}}}}
        """#.utf8)
        try bytes.write(to: file)
        let imported = try await service.importStoryPreset(from: file)
        let preset = try await service.editStoryPreset(imported.authorizingPresetRegex(true), replacing: imported)
        let room = try await service.startStory(book: nil, roleKind: .original, roleName: "旅人", premise: "渡口",
                                                presetID: preset.summary.id)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }
        let configuration = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!,
                                                    model: "fixture")
        for west in [true, false] {
            let host = StoryPersistentWebHost(sessionID: room.id)
            defer { host.teardown() }
            host.attach(to: controller.view, interactive: true)
            await host.prewarmIfNeeded(session: room, presetID: preset.summary.id, service: service)
            let result = try await runPromptSwitch(host.webView, west: west)
            #expect(result == (west ? "west" : "east"))

            let reopened = try LibraryStore(root: root)
            let current = try await reopened.storyPreset(id: preset.summary.id)
            let settings = try #require(current.promptExtensionsForHost["weather"] as? [String: Any])
            #expect(settings["choice"] as? String == result)
            #expect(current.entries.map(\.enabled) == [!west, west, true, true])
            let draft = try StoryGenerationBuilder.prepare(session: room, turns: [], preset: current,
                                                          action: "wait", configuration: configuration)
            struct Wire: Decodable { let messages: [StoryModelMessage] }
            let text = try JSONDecoder().decode(Wire.self, from: draft.body).messages.map(\.content).joined(separator: "\n")
            let first = try #require(text.range(of: west ? "NIGHT" : "MORNING"))
            let second = try #require(text.range(of: west ? "LATE" : "EARLY"))
            #expect(first.lowerBound < second.lowerBound)
            #expect(!text.contains("HIDDEN") && !text.contains(west ? "MORNING" : "NIGHT"))
            #expect(!text.contains("OMIT_") && !text.contains("bundles"))
            if west {
                let revoked = try await service.editStoryPreset(current.authorizingPresetRegex(false), replacing: current)
                #expect(revoked.activePresetRegexRules.isEmpty && revoked.regexRules == preset.regexRules)
                await host.prewarmIfNeeded(session: room, presetID: preset.summary.id, service: service)
                try await requireInlineJS(host.webView, """
                    !SillyTavern.getContext().extensionSettings.preset_allowed_regex.openai.length &&
                    getRegexedString('dawn',2,{isMarkdown:true})==='dawn'
                    """)
            }
        }
        #expect(try Data(contentsOf: file) == bytes)
    }

    private func runPromptSwitch(_ web: WKWebView, west: Bool) async throws -> String {
        let script = #"""
        const ctx=SillyTavern.getContext(),pm=ctx.getPresetManager('openai'),name=pm.getSelectedPresetName();
        const next=TavernHelper.getPreset('in_use'),weather=next.extensions.weather;
        if(JSON.stringify(next).includes('OMIT_') || next.extensions.SPreset ||
           weather.choice!==(west?'east':'west') || pm.readPresetExtensionField({path:'weather.choice'})!==weather.choice ||
           ctx.extensionSettings.preset_allowed_regex.openai.includes(name)!==west ||
           getRegexedString('dawn',2,{isMarkdown:true})!==(west?'dawn!':'dawn'))return 'bad projection';
        weather.choice=west?'west':'east';
        for(const row of next.prompts) {
          const body=weather.bundles[weather.choice][row.identifier];
          if(typeof body==='string')row.content=body;
          if(row.identifier==='one')row.enabled=!west;
          if(row.identifier==='two')row.enabled=west;
        }
        for(const key of ['in_use',name]) {
          const ack=await TavernHelper.replacePreset(key,JSON.parse(JSON.stringify(next)),{render:'debounced'});
          if(!ack.saved || ack.pending)return 'missing commit';
        }
        await ctx.saveSettingsDebounced();
        return pm.getCompletionPresetByName(name).extensions.weather.choice;
        """#
        return try await withCheckedThrowingContinuation { (reply: CheckedContinuation<String, Error>) in
            web.__callAsyncJavaScript(script, arguments: ["west": west], inFrame: nil, in: .page) { value, error in
                if let error { reply.resume(throwing: error) }
                else { reply.resume(returning: value as? String ?? "") }
            }
        }
    }

    @Test func promptSaveSurvivesReopeningAndRejectsAStaleReceipt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = LibraryService(store: try LibraryStore(root: root))
        let file = root.appendingPathComponent("synthetic.json")
        let bytes = Data(#"""
        {"name":"Initial","prompts":[{"identifier":"tone","name":"Tone","role":"system","content":"old"},
        {"identifier":"worldInfoBefore","name":"World","marker":true},
        {"identifier":"chatHistory","name":"History","marker":true,"system_prompt":true}],
        "prompt_order":[{"character_id":100001,"order":[{"identifier":"tone","enabled":true},
        {"identifier":"worldInfoBefore","enabled":true},
        {"identifier":"chatHistory","enabled":true}]}]}
        """#.utf8)
        try bytes.write(to: file)
        let original = try await service.importStoryPreset(from: file)
        let serialized = StoryTaskJSWebViewRepresentable.Coordinator.serializeOAISettingsForJS(original, modelName: "fixture")
        let settings = try #require(JSONSerialization.jsonObject(with: Data(serialized.utf8)) as? [String: Any])
        var prompts = try #require(settings["prompts"] as? [[String: Any]])
        let group = try #require((settings["prompt_order"] as? [[String: Any]])?.first)
        let order = try #require(group["order"] as? [[String: Any]])
        let roundTrip = StoryTaskJSWebViewRepresentable.Coordinator.mergedPresetEntries(
            existing: original.entries, order: order, prompts: prompts
        )
        #expect(!roundTrip.changed)
        let index = try #require(prompts.firstIndex { $0["identifier"] as? String == "tone" })
        prompts[index]["content"] = "revised"
        var payload: [String: Any] = ["name": "current", "prompts": prompts, "order": order]
        let request = try #require(StoryTavernPresetWrite(payload, version: original))
        payload["name"] = "Other"
        #expect(StoryTavernPresetWrite(payload, version: original) == nil)
        let changes = StoryTaskJSWebViewRepresentable.Coordinator.mergedPresetEntries(
            existing: original.entries, order: request.order, prompts: request.prompts
        )
        #expect(changes.changed)
        var edited = original
        edited.entries = changes.entries
        let saved = try await StoryTavernPresetWrite.persist(edited, replacing: original, service: service)
        let reopened = try LibraryStore(root: root)
        let current = try await reopened.storyPreset(id: original.summary.id)
        #expect(current == saved)
        #expect(current.summary.canSelect && current.entries.filter(\.isHistory).count == 1)
        #expect(current.entries.first(where: { $0.identifier == "worldInfoBefore" })?.isBuiltinSlot == true)
        #expect(current.entries.first(where: { $0.identifier == "tone" })?.content == "revised")
        do {
            _ = try await StoryTavernPresetWrite.persist(original, replacing: original, service: service)
            Issue.record("A stale unchanged page received a successful save acknowledgement")
        } catch StoryPresetStorageError.changed {}
        let retained = try await reopened.storyPreset(id: original.summary.id)
        #expect(retained == current)
        #expect(try Data(contentsOf: file) == bytes)
    }

    private actor FirstTurnBackend {
        var requests: [Data] = []
        var openings = 0
        var lookups = 0
        func lookup() -> String { lookups += 1; return "answer" }
        func accept(_ body: Data) { requests.append(body) }
        func opening() -> String {
            openings += 1
            return """
            <thinking>待选项不属于玩家发言。</thinking>
            <opening_prose>门外有雾。</opening_prose>
            <options><option>靠近门铃</option><option>等候</option></options>
            """
        }
    }

    // Exercise the real editor -> resident page -> model boundary -> commit
    // path. The disposable host can only reach the in-memory backend below.
    @Test func webKitFirstTurnAfterOpeningUsesOneLiveProcessorForChoiceAndTypedInput() async throws {
        try await exerciseFirstTurn(failInitialNavigation: false)
    }

    // A cold first choice must run with the same libraries even when WebKit
    // refuses to start the first navigation. Never run the processor twice.
    @Test func webKitColdFirstTurnRestoresBuiltinsAfterProvisionalFailure() async throws {
        try await exerciseFirstTurn(failInitialNavigation: true)
    }

    // The output filter trims both messages. Only the displayed strings may
    // change. The next request needs the original signed model parts.
    @Test func webKitGeminiNativeToolSurvivesOutputPreprocessingOnce() async throws {
        try await exerciseFirstTurn(failInitialNavigation: false, gemini: true)
    }

    // Retrying a failed first turn recreates a document but must not resend
    // until confirmation, lose the opening or commit rejected script writes.
    @Test func webKitExplicitRetryRestoresTheChatAfterGatewayAndConnectionFailures() async throws {
        try await exerciseFirstTurn(failInitialNavigation: false, retry: true)
    }

    // Pressing an option and typing the same text must carry the same
    // annotation into the next turn, even after an explicit failed retry.
    @Test func webKitReopenedDraftSavesThePlayerAnnotationAndOnlySendsAfterAValidProcessor() async throws {
        try await exerciseFirstTurn(failInitialNavigation: false, annotated: true)
    }

    // ID collisions and error messages supplied by scripts must never identify
    // a different extension, or move the underlying input into durable logs.
    @Test func browserIssueAttributionRequiresAnUnambiguousDocumentBinding() throws {
        let sources = StoryTavernBrowserRuntime.ScriptSources()
        let id = "private-shared-identifier"
        sources.tasks = [(id, "preset"), (id, "global"), ("other", "preset")]
        sources.plugins = [("peer", false), ("peer-card", true), (id, false)]
        var fields = ["pluginID": id, "event": "private-event", "cause": "private-exception"]
        let unknown = sources.issue(.event, fields: fields)
        #expect(unknown.source == .unknown && unknown.reason == .exception && unknown.event == nil)
        fields["scope"] = "plugin"
        let plugin = sources.issue(.event, fields: fields)
        #expect(plugin.source == .plugin && plugin.position == 2)
        fields["scope"] = "preset"
        let task = sources.issue(.task, fields: fields)
        #expect(task.source == .presetTask && task.position == 1)
        sources.tasks.append((id, "preset"))
        #expect(sources.issue(.task, fields: fields).source == .unknown)
        fields["scope"] = "global"
        #expect(sources.issue(.task, fields: fields).source == .globalTask)
        let encoded = try JSONEncoder().encode([unknown, plugin, task])
        #expect(!String(decoding: encoded, as: UTF8.self).contains("private"))
    }

    private func exerciseFirstTurn(failInitialNavigation: Bool, gemini: Bool = false,
                                   retry: Bool = false, annotated: Bool = false) async throws {
        let defaults = UserDefaults.standard
        let settings = [StoryTavernToolModeSettings.enabledKey, StoryCustomScheduledTaskStore.masterEnabledKey,
                        StoryPluginBridgeSettings.virtualFetchBridgeEnabledKey, StoryPluginBridgeSettings.bypassVirtualBridgeKey,
                        StoryPluginBridgeSettings.allowExternalNetworkKey, "story.globalPresetID", "story.globalPresetDisabled"]
        let saved = settings.map { ($0, defaults.object(forKey: $0)) }
        defer { for (key, value) in saved { defaults.set(value, forKey: key) } }
        for key in settings { defaults.removeObject(forKey: key) }
        defaults.set(true, forKey: StoryTavernToolModeSettings.enabledKey)
        StoryPluginBridgeSettings.setAllowExternalNetwork(false)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root)
        let service = LibraryService(store: store)
        let file = root.appendingPathComponent("renamed.json")
        let template = #"""
        {"name":"North","prompts":[{"identifier":"chatHistory","marker":true}],
        "prompt_order":[{"character_id":100001,"order":[{"identifier":"chatHistory","enabled":true}]}],
        "extensions":{"SPreset":{
          "ToolBindings":{"line":{"enabled":true,"valid":true,"code":"await Promise.resolve(); window.starts=0; window.worldEvents=0; window.chatOpens=0; window.eventOn('chat_changed',()=>window.chatOpens++); window.eventOn('generation_started',async()=>{window.starts++; if(window.chatOpens!==1) throw new Error('missing chat'); await window.STscript('/setvar key=door ready');}); window.eventOn('world_info_activated',()=>{window.worldEvents++; context.registerFunctionTool({name:'from_world',parameters:{type:'object'},action:()=>{throw new Error('unexpected');}});}); return {name:'echo_line',parameters:{type:'object'}, action:a=>{window.calls=(window.calls||0)+1;return a.line;}}"}},
          "FinalRequestProcessing":{"enabled":true,"script":"request.tools.push({type:'function',function:{name:'context_only',parameters:{type:'object'}}});return request;"},
          "OutputPreprocessing":{"enabled":true,"script":"return output.trim();","consumeToolCalls":true,
            "toolCallFormatter":{"enabled":true,"script":"return tool_calls[0].result;"}}
        }}}
        """#
        // The observer is allowed to fail without writing. The final request
        // hook is required and can abort after staging a ledger change.
        let sample = annotated ? template
            .replacingOccurrences(of: #""character_id":100001"#, with:
                #""character_id":100001,"xiaobai_ext":{"scheduledTasks":[{"id":"startup","name":"Bell","interval":1,"triggerTiming":"plugin_init","commands":"<<taskjs>>window.bells=(window.bells||0)+1;<</taskjs>>\n/echo Ready"}]}"#)
            .replacingOccurrences(of: "window.starts=0;", with:
                "window.eventOn('chat_completion_settings_ready',async()=>{await Promise.resolve();throw new Error('observer');}); window.starts=0;")
            .replacingOccurrences(of: "request.tools.push(", with:
                "const row=context.chat.at(-1); context.chatMetadata.ledger={step:1}; context.saveMetadataDebounced(); row.extra.note={step:1}; " +
                "if(window.failJournal) throw new TypeError('private-fixture-value'); delete request.reasoning_effort; request.tools.push(")
            : template
        try Data(sample.utf8).write(to: file)
        let preset = try await service.importStoryPreset(from: file)
        var protocolSettings = StoryModelProtocolSettings()
        if annotated { protocolSettings.reasoningEffort = .low }
        let configuration = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!,
            model: "fixture", runtime: .init(protocolSettings: protocolSettings))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }
        // A late notification must not invalidate the next prepared
        // workspace. Real writes must still reach its edit checks.
        for event in ["virtualTurnChunk", "virtualTurnError", "processedReply", "processedPartial", "virtualTurnDone",
                      "virtualBackendFetch", "requestEventBoundary"] {
            let old = ["turnReqId": "earlier"]
            #expect(!StoryPersistentWebHost.acceptsCallback(event, fields: old, phase: nil, turn: nil))
            #expect(!StoryPersistentWebHost.acceptsCallback(event, fields: old, phase: nil, turn: "new"))
            #expect(StoryPersistentWebHost.acceptsCallback(event, fields: old, phase: nil, turn: "earlier"))
        }
        #expect(!StoryPersistentWebHost.acceptsCallback("scriptError", fields: ["phaseID":"old"], phase: "new", turn: nil))
        #expect(StoryPersistentWebHost.acceptsCallback("setChatMessages", fields: [:], phase: nil, turn: nil))
        for fromCard in (failInitialNavigation || gemini || retry) ? [true] : [true, false] {
            let seed = try await service.startStory(book: nil, roleKind: .original, roleName: "旅人", premise: "北门初遇",
                                                    presetID: preset.summary.id)
            let backend = FirstTurnBackend()
            let openingDraft = try StoryImmersiveOpeningGenerator.prepareOpeningDraft(
                session: seed, configuration: configuration, preset: preset)
            let prologue = try await StoryImmersiveOpeningGenerator.generateOpening(openingDraft, completion: { _, _ in
                await backend.opening()
            })
            let parent = try await service.updateStoryOpening(sessionID: seed.id, customOpening: prologue, profile: seed.profile)
            let reopened = retry ? try LibraryStore(root: root) : store
            let current = retry ? LibraryService(store: reopened) : service
            let room = retry ? try await current.forkStory(sessionID: parent.id, after: 0, expectedCount: 0) : parent
            #expect(room.customOpening == parent.customOpening)
            let savedOpening = try #require(room.customOpening)
            let visible = StoryThinkingExtractor.extract(from: savedOpening).prose
            let options = StoryActionSuggestions.extractSmallBlock(from: visible).choices
            try #require(options == ["靠近门铃", "等候"])
            #expect(await backend.openings == 1)
            #expect(try await store.storyTurns(sessionID: room.id).isEmpty)
            var controllers: [WKUserContentController] = []
            let host = StoryPersistentWebHost(sessionID: room.id, loadDocument: { view, html, url in
                controllers.append(view.configuration.userContentController)
                if failInitialNavigation && controllers.count == 1 { return nil }
                return view.loadHTMLString(html, baseURL: url)
            }) { adapter, _, headers, chunks in
                await backend.accept(adapter.body)
                if retry {
                    StoryRequestTrace.current?.dispatched()
                    let index = await backend.requests.count
                    if index == 2 { throw URLError(.networkConnectionLost) }
                    let status = index == 1 ? 503 : index == 3 ? 502 : 200
                    StoryRequestTrace.current?.received(status)
                    if status != 200 {
                        await headers(status, "application/json", nil)
                        await chunks(Data(#"{"error":"gateway unavailable"}"#.utf8))
                        return
                    }
                }
                await headers(200, "application/json", nil)
                if gemini {
                    let first = await backend.requests.count == 1
                    let raw = first
                        ? #"{"candidates":[{"content":{"role":"model","parts":[{"thought":true,"text":"internal","thoughtSignature":"secret-a"},{"text":"  雾起。 "},{"functionCall":{"name":"lookup","args":{}},"thoughtSignature":"secret-b"}]},"finishReason":"STOP"}]}"#
                        : #"{"candidates":[{"content":{"role":"model","parts":[{"text":" 雾散。 "}]},"finishReason":"STOP"}]}"#
                    var parser = StoryModelSSEParser(format: .json, allowsTools: true, protocolKind: .gemini, includeReasoning: false)
                    for byte in raw.utf8 { _ = try parser.feed(byte) }
                    let packet = try adapter.finish(parser.finishReply())
                    #expect(!String(decoding: packet, as: UTF8.self).contains("secret-"))
                    await chunks(packet)
                    return
                }
                await chunks(Data(#"""
                {"choices":[{"index":0,"message":{"role":"assistant","content":"","tool_calls":[
                  {"id":"unique","type":"function","function":{"name":"echo_line","arguments":"{\"line\":\"雾散了。\"}"}}
                ]},"finish_reason":"tool_calls"}]}
                """#.utf8))
            }
            let theater = StoryHostPageMount(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
            controller.view.addSubview(theater)
            defer { theater.removeFromSuperview() }
            host.attachIfNotPresented(to: theater.document)
            #expect(theater.window != nil && host.webView.window == nil)
            let requestID = UUID()
            defer {
                host.finishGeneration(requestID: requestID)
                host.teardown()
            }
            let cache = StorySessionDraftCache()
            var editor = StoryActionDraftStore(cache: cache)
            editor.open(room.id)
            let warm = Task { @MainActor in
                guard !failInitialNavigation else { return }
                await host.prewarmIfNeeded(session: room, presetID: preset.summary.id, service: service)
            }
            if fromCard {
                #expect(editor.insertChoice(options[0], from: .init(sessionID: room.id, sourceID: room.id, previousInput: "")))
            } else {
                editor.text = "靠近门铃"
            }
            await warm.value
            if !failInitialNavigation {
                _ = await host.runHooks(session: room, preset: preset, turns: [], modelName: "fixture",
                                        service: service, phase: .chatChanged)
            }
            if retry {
                try await exerciseGatewayFailures(room: room, preset: preset, service: current, host: host, editor: editor,
                                                  configuration: configuration, backend: backend)
                #expect(try await store.storyTurns(sessionID: parent.id).isEmpty)
                #expect(try await service.storyTavernVariables(sessionID: parent.id)["door"] == nil)
                editor.close(room.id)
                continue
            }
            if annotated && fromCard {
                for _ in 0..<2 {
                    try await rejectPlayerAnnotation(room: room, preset: preset, service: service, host: host,
                        editor: editor, configuration: configuration, backend: backend)
                }
                editor.close(room.id)
                editor = StoryActionDraftStore(cache: cache)
                editor.open(room.id)
                try #require(editor.text == "靠近门铃")
                // No new tap and no explicit save. An edit arriving after
                // preview must be distinguished from a broken processor.
                try await rejectPlayerAnnotation(room: room, preset: preset, service: service, host: host,
                    editor: editor, configuration: configuration, backend: backend, lateMetadata: true)
            }
            host.prepareGeneration(session: room, requestID: requestID, usesHooks: true)
            let frame = try await store.storyTavernHookWorkspace(for: room, requestID: requestID, turns: [],
                rewindingLast: nil, action: editor.text, preset: preset, runtime: configuration.runtime)
            let trace = StoryRequestTrace(kind: .chat)
            frame.requestTrace = trace
            frame.requiresBrowserProcessing = true
            host.prepareGeneration(session: room, requestID: requestID, usesHooks: true)
            let ready = await host.runHooks(session: room, preset: preset, turns: [], modelName: "fixture",
                service: service, phase: .preGeneration(.normal, requestID: requestID), workspace: frame)
            try #require(!frame.isSealed)
            if failInitialNavigation {
                try #require(controllers.count == 2)
                #expect(controllers[0] !== controllers[1])
                let libraries = StoryTavernBuiltins.resources + [StoryTavernBuiltins.tokenizerResource,
                                                               StoryTavernBuiltins.classicResource]
                let installed = controllers[1].userScripts.filter { $0.injectionTime == .atDocumentStart }
                for name in libraries {
                    #expect(installed.filter { $0.source.hasPrefix("// YueJing built-in \(name)\n") }.count == 1)
                }
                let loaded = try await host.webView.evaluateJavaScript(
                    "typeof _.debounce==='function' && typeof $.fn.select2==='function' && !!window.SillyTavern")
                #expect(loaded as? Bool == true)
            }
            var tavern = StoryTavernConfiguration()
            if gemini {
                let selected = StoryModelConfiguration(endpoint: try #require(URL(string: "https://fixture.invalid/v1beta")),
                    model: "fixture", runtime: .init(streamEnabled: false, protocolSettings: .init(kind: .gemini)))
                let body = Data(#"""
                {"model":"fixture","stream":false,"messages":[{"role":"user","content":"靠近门铃"}],
                 "tools":[{"type":"function","function":{"name":"lookup","parameters":{"type":"object"}}}]}
                """#.utf8)
                let answer = try await StoryBridgedToolConversation.complete(sessionID: room.id, configuration: selected,
                    body: body, tools: [.init(name: "lookup") { _ in await backend.lookup() }],
                    requireDirectApproval: false, limit: 1, executor: { _, config, bytes, names, approval, partial in
                        try await host.performVirtualGeneration(requestID: requestID, configuration: config, body: bytes,
                            generationType: .normal, nativeToolNames: names, requireDirectApproval: approval, onPartial: partial)
                    }, partial: { _ in })
                #expect(answer == "雾起。雾散。")
                #expect(await backend.lookups == 1)
                let requests = await backend.requests
                try #require(requests.count == 2)
                let wire = String(decoding: requests[1], as: UTF8.self)
                #expect(wire.contains("  雾起。 ") && wire.contains("secret-a") && wire.contains("secret-b"))
                #expect(wire.contains("functionResponse") && wire.contains("answer"))
                editor.close(room.id)
                continue
            }
            tavern.webHookRequestID = requestID
            tavern.hookWorkspace = frame
            tavern.requiresBrowserProcessing = true
            tavern.toolModeEnabled = true
            tavern.worldBook.entries = [.init("铜铃挂在门边", keywords: ["门铃"])]
            let draft = try await service.prepareStoryGeneration(session: room, expectedCount: 0, action: editor.text,
                configuration: configuration, preset: ready.preset, tavern: tavern)
            #expect(await backend.requests.isEmpty)
            let turn = try await service.runConfirmedStoryGeneration(draft, trace: trace, analysisCompletion: { _, _ in
                Issue.record("No secondary request belongs to the first turn")
                throw CancellationError()
            }) { config, bytes, tools in
                let answer = try await StoryBridgedToolConversation.complete(sessionID: room.id, configuration: config,
                    body: bytes, tools: tools, requireDirectApproval: false, executor: { _, config, body, names, approval, partial in
                        try await host.performVirtualGeneration(requestID: requestID, configuration: config, body: body,
                            generationType: .normal, nativeToolNames: names, requireDirectApproval: approval, onPartial: partial)
                    }, partial: { _ in })
                return try #require(answer)
            }
            let requests = await backend.requests
            let wire = String(decoding: try #require(requests.first), as: UTF8.self)
            #expect(requests.count == 1 && wire.contains("context_only") && wire.contains("echo_line") && wire.contains("from_world"))
            #expect(turn.sequence == 1 && turn.action == "靠近门铃" && turn.narration == "雾散了。")
            #expect(await backend.openings == 1)
            #expect(wire.contains("门外有雾。"))
            #expect(try await store.storyTurns(sessionID: room.id).map(\.id) == [turn.id])
            #expect(trace.evidence().owner == .script)
            let counts = try await host.webView.evaluateJavaScript("[window.starts,window.worldEvents,window.calls].join(',')")
            #expect(counts as? String == "1,1,1")
            if annotated {
                let starts = try await host.webView.evaluateJavaScript("window.bells")
                #expect(starts as? Int == 1)
                let body = try #require(try JSONSerialization.jsonObject(with: requests[0]) as? [String: Any])
                #expect(body["reasoning_effort"] as? String == "low")
                let reloaded = try LibraryStore(root: root)
                let history = try await reloaded.storyTurns(sessionID: room.id)
                let json = StoryTavernChatProjection.json(turns: history, name1: "旅人", name2: "守门人")
                let rows = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
                let extra = try #require(rows.first?["extra"] as? [String: Any])
                #expect((extra["note"] as? [String: Int])?["step"] == 1)
                #expect((rows.last?["extra"] as? [String: Any])?["note"] == nil)
                let next = try await reloaded.storyTavernHookWorkspace(for: room, requestID: UUID(),
                    turns: history, rewindingLast: nil, action: "再等一会", preset: preset, runtime: configuration.runtime)
                let ledger = try #require(try JSONSerialization.jsonObject(with: next.metadata.json) as? [String: Any])
                #expect((ledger["ledger"] as? [String: Int])?["step"] == 1)
                #expect(next.pendingUser?.envelope?.originalUser == nil)
                #expect(await backend.requests.count == 1)
                next.cancel()
            }
            editor.close(room.id)
        }
    }

    private func rejectPlayerAnnotation(room: StorySession, preset: StoryPresetVersion, service: LibraryService,
                                        host: StoryPersistentWebHost, editor: StoryActionDraftStore,
                                        configuration: StoryModelConfiguration, backend: FirstTurnBackend,
                                        lateMetadata: Bool = false) async throws {
        let request = UUID(), trace = StoryRequestTrace(kind: .chat)
        let original = try await service.store.storyTavernMetadata(sessionID: room.id)
        host.prepareGeneration(session: room, requestID: request, usesHooks: true)
        defer { host.finishGeneration(requestID: request) }
        let frame = try await service.store.storyTavernHookWorkspace(for: room, requestID: request, turns: [],
            rewindingLast: nil, action: editor.text, preset: preset, runtime: configuration.runtime)
        frame.requestTrace = trace
        frame.requiresBrowserProcessing = true
        let ready = await host.runHooks(session: room, preset: preset, turns: [], modelName: "fixture",
            service: service, phase: .preGeneration(.normal, requestID: request), workspace: frame)
        try #require(!frame.isSealed)
        var tavern = StoryTavernConfiguration()
        tavern.webHookRequestID = request
        tavern.hookWorkspace = frame
        tavern.requiresBrowserProcessing = true
        tavern.toolModeEnabled = true
        let draft = try await service.prepareStoryGeneration(session: room, expectedCount: 0, action: editor.text,
            configuration: configuration, preset: ready.preset, tavern: tavern)
        _ = try await host.webView.evaluateJavaScript(lateMetadata
            ? "window.SillyTavern.getContext().chatMetadata.afterPreview = true; void 0"
            : "window.failJournal=true; void 0")
        editor.sending(editor.text, as: draft.id)
        do {
            _ = try await service.runConfirmedStoryGeneration(draft, trace: trace, analysisCompletion: { _, _ in
                Issue.record("Unexpected secondary request")
                throw CancellationError()
            }) { config, bytes, tools in
                let reply = try await StoryBridgedToolConversation.complete(sessionID: room.id, configuration: config,
                    body: bytes, tools: tools, requireDirectApproval: false, executor: { _, model, body, names, approval, partial in
                        try await host.performVirtualGeneration(requestID: request, configuration: model, body: body,
                            generationType: .normal, nativeToolNames: names, requireDirectApproval: approval, onPartial: partial)
                    }, partial: { _ in })
                return try #require(reply)
            }
            Issue.record("An incomplete processor or a stale preview must not be accepted")
        } catch {
            let details = trace.evidence(for: error)
            #expect(details.delivery == .notSent)
            if lateMetadata {
                #expect(details.stage == .handoff && details.code == .workspaceChanged)
                #expect(details.script == StoryRequestDiagnostic.ScriptIssue(.metadata, reason: .changed))
            } else {
                #expect(details.code == .scriptFailure)
                #expect(details.script == StoryRequestDiagnostic.ScriptIssue(.request, source: .preset, reason: .type))
            }
            #expect(!details.failureMessage.contains("private-fixture-value"))
        }
        let rows = try await service.store.storyTurns(sessionID: room.id)
        _ = editor.reconcileAfterInterruption { id in rows.contains { $0.id == id } }
        #expect(rows.isEmpty && editor.text == "靠近门铃")
        #expect(await backend.requests.isEmpty)
        #expect(try await service.store.storyTavernMetadata(sessionID: room.id) == original)
        #expect(try await service.storyTavernVariables(sessionID: room.id)["door"] == nil)
    }

    private func exerciseGatewayFailures(room: StorySession, preset: StoryPresetVersion, service: LibraryService,
                                         host: StoryPersistentWebHost, editor: StoryActionDraftStore,
                                         configuration: StoryModelConfiguration, backend: FirstTurnBackend) async throws {
        for (index, expected) in [503, nil, 502, 200].enumerated() {
            let request = UUID(), trace = StoryRequestTrace(kind: .chat)
            host.prepareGeneration(session: room, requestID: request, usesHooks: true)
            defer { host.finishGeneration(requestID: request) }
            let frame = try await service.store.storyTavernHookWorkspace(for: room, requestID: request, turns: [],
                rewindingLast: nil, action: editor.text, preset: preset, runtime: configuration.runtime)
            frame.requestTrace = trace
            frame.requiresBrowserProcessing = true
            let ready = await host.runHooks(session: room, preset: preset, turns: [], modelName: "fixture",
                service: service, phase: .preGeneration(.normal, requestID: request), workspace: frame)
            try #require(!frame.isSealed)
            #expect(frame.variables["door"] == "ready")
            var tavern = StoryTavernConfiguration()
            tavern.webHookRequestID = request
            tavern.hookWorkspace = frame
            tavern.requiresBrowserProcessing = true
            tavern.toolModeEnabled = true
            tavern.worldBook.entries = [.init("铜铃挂在门边", keywords: ["门铃"])]
            let draft = try await service.prepareStoryGeneration(session: room, expectedCount: 0, action: editor.text,
                configuration: configuration, preset: ready.preset, tavern: tavern)
            #expect(await backend.requests.count == index)
            #expect(try await service.storyTavernVariables(sessionID: room.id)["door"] == nil)
            editor.sending(editor.text, as: draft.id)
            do {
                let turn = try await service.runConfirmedStoryGeneration(draft, trace: trace, analysisCompletion: { _, _ in
                    Issue.record("Unexpected secondary request")
                    throw CancellationError()
                }) { config, bytes, tools in
                    let reply = try await StoryBridgedToolConversation.complete(sessionID: room.id, configuration: config,
                        body: bytes, tools: tools, requireDirectApproval: false, executor: { _, model, body, names, approval, partial in
                            try await host.performVirtualGeneration(requestID: request, configuration: model, body: body,
                                generationType: .normal, nativeToolNames: names, requireDirectApproval: approval, onPartial: partial)
                        }, partial: { _ in })
                    return try #require(reply)
                }
                #expect(expected == 200 && turn.id == draft.id && turn.narration == "雾散了。")
            } catch {
                if expected == 200 { throw error }
                let details = trace.evidence(for: error)
                #expect(details.code == (expected == nil ? .network : .http))
                #expect(details.httpStatus == expected)
                #expect(details.delivery == (expected == nil ? .unknown : .responded))
            }
            let sent = await backend.requests
            try #require(sent.count == index + 1)
            let wire = String(decoding: sent[index], as: UTF8.self)
            #expect(wire.components(separatedBy: "门外有雾。").count == 2)
            #expect(wire.contains("靠近门铃") && wire.contains("from_world") && wire.contains("context_only"))
            let counts = try await host.webView.evaluateJavaScript("[window.chatOpens,window.starts,window.worldEvents,window.calls||0].join(',')")
            #expect(counts as? String == (expected == 200 ? "1,1,1,1" : "1,1,1,0"))
            let rows = try await service.store.storyTurns(sessionID: room.id)
            _ = editor.reconcileAfterInterruption { id in rows.contains { $0.id == id } }
            #expect(rows.map(\.id) == (expected == 200 ? [draft.id] : []))
            #expect(editor.text == (expected == 200 ? "" : "靠近门铃"))
            #expect(try await service.storyTavernVariables(sessionID: room.id)["door"] == (expected == 200 ? "ready" : nil))
        }
        #expect(await backend.openings == 1)
    }

    // An optional Swift protocol method with a mismatched actor annotation can
    // compile without exporting the Objective-C entry point WebKit calls.
    @Test func webKitCanDispatchStoryDialogsAndBuilderPermissionPolicies() {
        let delegates: [NSObject.Type] = [
            StorySandboxedWKWebView.Coordinator.self,
            StoryPersistentWebHost.self,
            StoryOfflineBuilderHost.self
        ]
        let panels = [
            "webView:runJavaScriptAlertPanelWithMessage:initiatedByFrame:completionHandler:",
            "webView:runJavaScriptConfirmPanelWithMessage:initiatedByFrame:completionHandler:",
            "webView:runJavaScriptTextInputPanelWithPrompt:defaultText:initiatedByFrame:completionHandler:"
        ]
        for delegate in delegates {
            for panel in panels {
                let registered = delegate.instancesRespond(to: NSSelectorFromString(panel))
                #expect(registered, "Missing \(panel) on \(delegate)")
            }
        }
        for policy in [
            "webView:requestDeviceOrientationAndMotionPermissionForOrigin:initiatedByFrame:decisionHandler:",
            "webView:requestMediaCapturePermissionForOrigin:initiatedByFrame:type:decisionHandler:"
        ] {
            let registered = StoryOfflineBuilderHost.instancesRespond(to: NSSelectorFromString(policy))
            #expect(registered, "Missing builder policy \(policy)")
        }
    }

    @Test func residentPageDialogsWaitForTheRightSessionAndReturnTheSelectedValues() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        window.isHidden = false
        let sessionID = UUID()
        let host = StoryPersistentWebHost(sessionID: sessionID)
        host.isInteractivePresented = true
        host.attach(to: controller.view, interactive: true)
        let web = host.webView
        let ready = Probe()
        let probe = Probe()
        let center = StoryHostPopupCenter.shared
        // Supply only this inline document, without a story boot or server.
        // Retain the actual UI delegate connected by the production host.
        web.navigationDelegate = nil
        web.configuration.userContentController.add(ready, name: "dialogReady")
        web.configuration.userContentController.add(probe, name: "testReceipt")
        defer {
            web.configuration.userContentController.removeScriptMessageHandler(forName: "dialogReady")
            web.configuration.userContentController.removeScriptMessageHandler(forName: "testReceipt")
            host.teardown()
            window.isHidden = true
            window.rootViewController = nil
        }
        let connected = (web.uiDelegate as? StoryPersistentWebHost) === host
        try #require(connected)
        // Cold WebContent/GPU process startup and the three dialog round trips
        // are separate operations. Only start the dialog clock on a live page.
        web.loadHTMLString("""
        <!doctype html><meta charset="utf-8"><script>
        window.webkit.messageHandlers.dialogReady.postMessage("ready");
        </script>
        """, baseURL: nil)
        let boot = await XCTWaiter.fulfillment(of: [ready.finished], timeout: 60)
        try #require(boot == .completed)
        try #require(ready.status == "ready")
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        web.evaluateJavaScript("""
        alert("notice");
        const chosen = confirm("continue");
        const response = prompt("name", "initial");
        window.webkit.messageHandlers.testReceipt.postMessage(
          chosen === true && response === "edited" ? "ok" : "wrong response");
        """, completionHandler: nil)
        for message in ["notice", "continue", "name"] {
            while center.activePopup == nil && probe.status == nil && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            let request = try #require(center.activePopup, "WebKit did not present the expected \(message) dialog")
            try #require(request.sessionID == sessionID)
            #expect(request.presentWhenInteractive)
            #expect(request.message == message)
            #expect(probe.status == nil)
            switch request.kind {
            case .text: #expect(message == "notice")
            case .confirm: #expect(message == "continue")
            case .input:
                #expect(message == "name")
                #expect(request.defaultInput == "initial")
            default: Issue.record("Unexpected dialog kind")
            }
            center.cancelSession(UUID())
            #expect(center.activePopup?.id == request.id)
            center.finishCurrent(accepted: true, input: message == "name" ? "edited" : nil)
        }
        let done = await XCTWaiter.fulfillment(of: [probe.finished], timeout: 15)
        try #require(done == .completed)
        #expect(probe.status == "ok")
        #expect(center.activePopup == nil)
    }

    @Test func webKitBootsTavernTasksMacrosAndReviewedCommands() async throws {
        let paths = try await exercise(Self.tasksAndCommands)
        #expect(paths.isEmpty)
    }

    @Test func webKitLoadsIsolatedTavernLibrariesAndRejectsMissingExports() async throws {
        let paths = try await exercise(Self.libraries, mountClassic: true)
        #expect(paths == ["/test/box.js"])
    }

    @Test func webKitPluginControlsShareRealFormEventsWithTheOriginalPanel() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let paths = try await exercise(Self.pluginForms, includeDOM: true) { web in
            let before = try await readPluginForm(web, edit: nil)
            let control = try #require(before.rows.first { $0.title == "跟随新消息" })
            #expect(control.kind == .toggle && control.values == ["0"])
            let edit = StoryPluginControl.Edit(id: control.id, revision: control.revision, values: ["1"])
            let after = try await readPluginForm(web, edit: edit)
            #expect(after.result == "applied" && after.rows.contains { $0.id == control.id && $0.values == ["1"] })
            try await requireInlineJS(web, "window.__yjExtensionPreferences().sparrow.enabled === true")
            let stale = try await readPluginForm(web, edit: edit)
            #expect(stale.result == "stale")
            let payload = try await withCheckedThrowingContinuation { (reply: CheckedContinuation<String, Error>) in
                web.evaluateJavaScript("JSON.stringify(window.__yjExtensionPreferences())") { result, error in
                    if let error { reply.resume(throwing: error) }
                    else { reply.resume(returning: result as? String ?? "") }
                }
            }
            let store = StoryPluginWebStorageStore(directory: directory)
            var page = StoryPluginWebStorageStore.Page()
            page.load(from: store)
            let values = try #require(JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any])
            let saved = StoryTaskJSWebViewRepresentable.Coordinator.persistExtensionSettingsFromJS(
                values, page: &page, to: store
            )
            try #require(saved)
        }
        #expect(paths.isEmpty)
        var reopened = StoryPluginWebStorageStore.Page()
        reopened.load(from: StoryPluginWebStorageStore(directory: directory))
        let seed = StoryTaskJSWebViewRepresentable.Coordinator.serializePersistedExtensionSettingsForJS(reopened.settings)
        let next = try await exercise("window.__testPreferences=" + seed + ";" + Self.restoredForms, includeDOM: true)
        #expect(next.isEmpty)
    }

    // Use the real task document, message handler and close action. The
    // toolbar can dismiss while a second save is waiting for the first reply.
    @Test func webKitManualSettingsCloseWaitsForBothSaveReceipts() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StoryPluginWebStorageStore(directory: directory)
        let initial = Data(#"{"orchard":{"a":1,"b":1},"neighbour":{"visible":true}}"#.utf8)
        try #require(store.saveExtensionSettingsJSONData(initial))
        let script = #"""
        <<taskjs>>
        import {getContext as context} from '/scripts/extensions.js';
        const settings=context().extensionSettings;
        const loaded=settings.orchard.a===1 && settings.orchard.b===1;
        const partial=fetch('/api/settings/save',{method:'POST',
          body:JSON.stringify({extension_settings:{orchard:{a:2}}})});
        settings.orchard.b=3;
        const full=context().saveSettings();
        window.webkit.messageHandlers.dismissPanel.postMessage('closing');
        const response=await partial,receipt=await full;
        const ok=loaded && response.status===200 && (await response.json()).saved && receipt.saved &&
          settings.orchard.a===2 && settings.orchard.b===3;
        window.webkit.messageHandlers.testReceipt.postMessage(ok?'ok':'unexpected save result');
        <</taskjs>>
        """#
        let task = StoryPresetScheduledTask(
            id: "synthetic-close", name: "Orchard", commands: script, interval: 1, floorType: "all",
            triggerTiming: "manual", disabled: false, buttonActivated: false, autoEnabled: false,
            extractRegex: "", scaffold: []
        )
        let presetJSON = #"""
        {"name":"Brook","prompts":[{"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"chatHistory","enabled":true}]}]}
        """#
        var preset = try StoryPresetParser.parse(Data(presetJSON.utf8), fallbackName: "Brook")
        try #require(preset.summary.canSelect)
        preset.scheduledTasks = [task]
        let closed = XCTestExpectation(description: "Task panel finished its saves before dismissal")
        var atClose: Data?
        let panel = StoryTaskJSWebViewRepresentable(
            sessionID: UUID(), task: task, version: preset, variables: [:], service: nil,
            onNotice: { _ in }, onRunningChanged: { _ in }, onVersionUpdated: { _ in }, onVariablesUpdated: { _ in },
            onClose: {
                atClose = store.loadExtensionSettingsJSONData()
                closed.fulfill()
            }
        )
        try await runClosingTask(panel, store: store, closed: closed)
        let reopened = StoryPluginWebStorageStore(directory: directory).loadExtensionSettingsJSONData()
        #expect(atClose == reopened)
        let data = try #require(JSONSerialization.jsonObject(with: reopened) as? [String: Any])
        #expect(data["orchard"] as? [String: Int] == ["a": 2, "b": 3])
        #expect(data["neighbour"] as? [String: Bool] == ["visible": true])
    }

    // Close from the toolbar immediately after two preset taps. Both native
    // receipts must arrive, and reopening the database must show the last tap.
    @Test func webKitManualClosePersistsTheLastQueuedPromptChoice() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = LibraryService(store: try LibraryStore(root: root))
        let script = #"""
        <<taskjs>>
        const choose=(mode,body)=>{
          const value=TavernHelper.getPreset('in_use');
          value.extensions.weather.mode=mode;
          value.prompts.find(row=>row.identifier==='lead').content=body;
          return TavernHelper.replacePreset('in_use',value);
        };
        const first=choose('rain','Rain at noon');
        const last=choose('mist','Mist at dusk');
        window.webkit.messageHandlers.dismissPanel.postMessage('closing');
        const receipts=await Promise.all([first,last]);
        const ok=receipts.every(r=>r.saved && !r.pending) &&
          TavernHelper.getPreset('in_use').extensions.weather.mode==='mist';
        window.webkit.messageHandlers.testReceipt.postMessage(ok?'ok':'missing preset receipt');
        <</taskjs>>
        """#
        let task = StoryPresetScheduledTask(
            id: "synthetic-choice", name: "Weather", commands: script, interval: 1, floorType: "all",
            triggerTiming: "manual", disabled: false, buttonActivated: false, autoEnabled: false,
            extractRegex: "", scaffold: []
        )
        let original = #"""
        {"name":"Harbor","prompts":[{"identifier":"lead","role":"system","content":"Sun at dawn"},
          {"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"lead","enabled":true},
          {"identifier":"chatHistory","enabled":true}]}],
         "extensions":{"weather":{"mode":"sun","packs":{"sun":{"lead":"Sun at dawn"},
          "rain":{"lead":"Rain at noon"},"mist":{"lead":"Mist at dusk"}}}}}
        """#
        var parsed = try StoryPresetParser.parse(Data(original.utf8), fallbackName: "Harbor")
        try #require(parsed.summary.canSelect)
        parsed.scheduledTasks = [task]
        let preset = try await service.store.saveStoryPreset(parsed)
        let session = try await service.startStory(book: nil, roleKind: .original, roleName: "旅人", premise: "港口",
                                                   presetID: preset.summary.id)
        let closed = XCTestExpectation(description: "Both preset choices finished before dismissal")
        var committed: [String] = []
        var atClose: [String] = []
        let panel = StoryTaskJSWebViewRepresentable(
            sessionID: session.id, task: task, version: preset, variables: [:], service: service,
            onNotice: { _ in }, onRunningChanged: { _ in },
            onVersionUpdated: { version in
                if let lead = version.entries.first(where: { $0.identifier == "lead" }) {
                    committed.append(lead.content)
                }
            }, onVariablesUpdated: { _ in },
            onClose: {
                atClose = committed
                closed.fulfill()
            }
        )
        let store = StoryPluginWebStorageStore(directory: root.appendingPathComponent("preferences"))
        try await runClosingTask(panel, store: store, closed: closed)
        #expect(atClose == ["Rain at noon", "Mist at dusk"])
        #expect(atClose == committed)
        let reopened = try LibraryStore(root: root)
        let saved = try await reopened.storyPreset(id: preset.summary.id)
        let weather = try #require(saved.promptExtensionsForHost["weather"] as? [String: Any])
        #expect(weather["mode"] as? String == "mist")
        #expect(saved.entries.first(where: { $0.identifier == "lead" })?.content == "Mist at dusk")
        #expect(saved.entries.map(\.identifier) == ["lead", "chatHistory"])
    }

    private func runClosingTask(_ panel: StoryTaskJSWebViewRepresentable, store: StoryPluginWebStorageStore,
                                closed: XCTestExpectation) async throws {
        let coordinator = StoryTaskJSWebViewRepresentable.Coordinator(parent: panel, preferenceStore: store)
        let dismiss = Probe(), done = Probe()
        dismiss.onReceipt = { coordinator.requestClose() }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let controller = config.userContentController
        controller.add(coordinator, name: "xbTaskBridge")
        controller.add(dismiss, name: "dismissPanel")
        controller.add(done, name: "testReceipt")
        let web = WKWebView(frame: window.bounds, configuration: config)
        window.rootViewController = host
        window.isHidden = false
        host.view.addSubview(web)
        coordinator.webView = web
        web.navigationDelegate = coordinator
        defer {
            StoryTaskJSWebViewRepresentable.dismantleUIView(web, coordinator: coordinator)
            controller.removeScriptMessageHandler(forName: "dismissPanel")
            controller.removeScriptMessageHandler(forName: "testReceipt")
            web.removeFromSuperview()
            window.isHidden = true
            window.rootViewController = nil
        }
        coordinator.loadScriptHTML(into: web)
        let result = await XCTWaiter.fulfillment(of: [dismiss.finished, done.finished, closed], timeout: 60)
        try #require(result == .completed)
        #expect(dismiss.status == "closing")
        #expect(done.status == "ok")
    }

    // Saving one panel must not discard another panel's options with the
    // same property names, or promote the preview's context into preferences.
    @Test func sharedPluginPreferencesKeepTheirOwnersOnReopenAndRejectConflictingSaves() throws {
        typealias Coordinator = StoryTaskJSWebViewRepresentable.Coordinator
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = StoryPluginWebStorageStore(directory: directory)
        var first = StoryPluginWebStorageStore.Page()
        first.load(from: store)
        let data: [String: Any] = [
            "LittleWhiteBox": ["profiles": ["lake"], "scheduledTasks": ["book"], "presetTasks": ["page"], "tasksEnabled": false],
            "xiaobai_ext": ["profiles": ["ink"], "scheduledTasks": ["page"], "presetTasks": ["page"], "tasksEnabled": true],
            "connectionManager": ["scheduledTasks": ["dawn"], "presetTasks": ["shore"], "enabled": false, "profiles": ["page"]],
            "orchard": ["night": true, "tone": 1, "token": "omit"], "variables": ["global": ["test": "page"], "mode": "normal"],
            "preset_allowed_regex": ["page"], "regexBinding_scriptId": "page", "apiKey": "omit"
        ]
        let saved = Coordinator.persistExtensionSettingsFromJS(data, page: &first, to: store)
        try #require(saved)
        var second = StoryPluginWebStorageStore.Page()
        second.load(from: StoryPluginWebStorageStore(directory: directory))
        let json = Coordinator.serializePersistedExtensionSettingsForJS(second.settings)
        let values = StoryTavernHostData.object(json)
        let box = try #require(values["LittleWhiteBox"] as? [String: [String]])
        #expect(box == ["profiles": ["lake"], "scheduledTasks": ["book"]])
        let sibling = try #require(values["xiaobai_ext"] as? [String: [String]])
        #expect(sibling == ["profiles": ["ink"]])
        let manager = try #require(values["connectionManager"] as? [String: Any])
        #expect(manager["scheduledTasks"] as? [String] == ["dawn"])
        #expect(manager["presetTasks"] as? [String] == ["shore"])
        #expect(manager["enabled"] as? Bool == false)
        #expect(values["variables"] as? [String: String] == ["mode": "normal"])
        let disk = String(decoding: second.settings, as: UTF8.self)
        #expect(disk.contains("page") == false)
        #expect(disk.contains("omit") == false)
        #expect(disk.contains("tasksEnabled") == false)
        let rewind = Coordinator.serializePersistedExtensionSettingsForJS(second.settings, rewindSessionID: UUID())
        let flags = StoryTavernHostData.object(rewind)
        #expect(flags["orchard"] as? [String: Bool] == ["night": true])
        // A partial POST must keep siblings, including changes staged only
        // for the current preview. Abandoning the preview leaves disk intact.
        let patch: [String: Any] = ["patch": true, "data": ["orchard": ["tone": 2]]]
        let a = try #require(Coordinator.extensionSettingsRequest(patch, page: first))
        let preview = try #require(Coordinator.extensionSettingsRequest(
            ["patch": true, "data": ["orchard": ["night": false]]], page: first, staged: a
        ))
        let pending = try #require(preview["orchard"] as? [String: Any])
        #expect(pending["night"] as? Bool == false)
        #expect(pending["tone"] as? Int == 2)
        #expect(first.isCurrent(in: store))
        let changedElsewhere: [String: Any] = ["patch": true, "data": ["orchard": ["tone": 3, "night": false]]]
        let b = try #require(Coordinator.extensionSettingsRequest(changedElsewhere, page: second))
        let changed = Coordinator.persistExtensionSettingsFromJS(a, page: &first, to: store)
        let conflict = Coordinator.persistExtensionSettingsFromJS(b, page: &second, to: store)
        #expect(changed)
        #expect(conflict == false)
        #expect(second.isCurrent(in: store) == false)
        second.load(from: store)
        let fresh = StoryTavernHostData.object(Coordinator.serializePersistedExtensionSettingsForJS(second.settings))
        #expect(fresh["LittleWhiteBox"] as? [String: [String]] == box)
        let restored = try #require(fresh["orchard"] as? [String: Any])
        #expect(restored["tone"] as? Int == 2)
        #expect(restored["night"] as? Bool == true)
    }

    @Test func manualSaveKeepsSameNamedTasksAndRejectsReplacedIDs() {
        func task(_ id: String, _ name: String, _ interval: Int) -> StoryPresetScheduledTask {
            .init(id: id, name: name, commands: "<<taskjs>>", interval: interval, floorType: "all",
                  triggerTiming: "manual", disabled: false, buttonActivated: false, autoEnabled: false,
                  extractRegex: "", scaffold: [])
        }
        var tasks = [task("left", "灯", 1), task("right", "灯", 2), task("now", "书", 3), task("old", "纸", 4)]
        StoryTaskJSWebViewRepresentable.Coordinator.mergeTaskSettings([
            ["id": "right", "name": "灯", "interval": 5, "autoEnabled": true],
            ["id": "replaced", "name": "书", "interval": 9],
            ["scope": "character", "id": "now", "name": "书", "interval": 8],
            ["name": "灯", "interval": 7], ["name": "纸", "interval": 6]
        ], into: &tasks)
        #expect(tasks.map(\.interval) == [1, 5, 3, 6])
        #expect(tasks.contains(where: \.autoEnabled) == false)
    }

    // Read actual DOM receipts, including a rejected number and a replaced text control.
    // Neither an old success nor a second page with the same IDs owns newer input.
    @Test func webKitSettingDraftsOnlyClearForTheirConfirmedEdit() async throws {
        let paths = try await exercise(Self.pluginForms, includeDOM: true) { web in
            let model = StoryPluginFormModel()
            let drafts = model.drafts
            let before = try await readPluginForm(web, edit: nil)
            let number = try #require(before.rows.first { $0.title == "间隔" })
            let name = try #require(before.rows.first { $0.title == "别名" })
            let interval = StoryPluginFormDrafts.Field(document: "first", row: number)
            let nickname = StoryPluginFormDrafts.Field(document: "first", row: name)
            drafts.text[interval] = "3"
            drafts.text[nickname] = "旧稿"
            let bad = StoryPluginControl.Edit(id: number.id, revision: number.revision, values: ["3"])
            let refused = try await readPluginForm(web, edit: bad)
            try #require(refused.result == "refused")
            drafts.acknowledge(interval, edit: bad, readback: refused)
            #expect(drafts.text[interval] == "3" && drafts.text[nickname] == "旧稿")

            let good = StoryPluginControl.Edit(id: number.id, revision: number.revision, values: ["6"])
            drafts.text[interval] = "6"
            let applied = try await readPluginForm(web, edit: good)
            try #require(applied.result == "applied")
            drafts.acknowledge(interval, edit: good, readback: applied)
            #expect(drafts.text[interval] == nil && drafts.text[nickname] == "旧稿")
            drafts.text[interval] = "4"
            drafts.acknowledge(interval, edit: good, readback: applied)
            #expect(drafts.text[interval] == "4")

            try await requireInlineJS(web, "(()=>{const n=document.getElementById('nickname');n.replaceWith(n.cloneNode(true));return !n.isConnected;})()")
            let old = StoryPluginControl.Edit(id: name.id, revision: name.revision, values: ["旧稿"])
            let stale = try await readPluginForm(web, edit: old)
            try #require(stale.result == "stale")
            drafts.acknowledge(nickname, edit: old, readback: stale)
            let fresh = try #require(stale.rows.first { $0.title == "别名" })
            #expect(fresh.value == name.value)
            #expect(drafts.text[.init(document: "first", row: fresh)] == nil)
            model.disconnect()
            #expect(drafts.text[nickname] == "旧稿")
            #expect(drafts.text[.init(document: "second", row: name)] == nil)
            #expect(StoryPluginFormModel().drafts.text.isEmpty)
        }
        #expect(paths.isEmpty)
    }

    // Reading mounted tabs must not run a tab action. A lazy page appears
    // only after the user opens it in the original panel.
    @Test func webKitPluginFormsKeepMountedTabsAndRespectLazyContentAndDependencies() async throws {
        let paths = try await exercise(Self.tabbedForms, includeDOM: true) { web in
            let form = try await self.readPluginForm(web, edit: nil)
            let pages = try #require(form.tabs)
            #expect(pages.map(\.title) == ["书页", "书签", "手札", "朝", "夕", "霜"])
            let notes = try #require(pages.first { $0.title == "手札" })
            #expect(form.rows.first { $0.title == "抄录" }?.tab == notes.id)
            #expect(form.rows.first { $0.title == "标记" }?.value == "1")
        }
        #expect(paths.isEmpty)
    }

    @Test func webKitPluginSettingsRespectLateMountsDeclarationsAndRefusedEdits() async throws {
        let paths = try await exercise(Self.declaredForms, includeDOM: true)
        #expect(paths.isEmpty)
    }

    // Returning to a cached page should restore a working helper. Re-running
    // it or leaving for good must retire callbacks held by the previous frame.
    @Test func webKitHelperFrameSurvivesCacheAndRetiresWithItsDocument() async throws {
        let paths = try await exercise(Self.cachedHelper, includeDOM: true)
        #expect(paths.isEmpty)
    }

    // Opening the orb, moving between the author's controls and returning
    // to the same page must never press a button or reload a plugin.
    @Test func webKitPluginNavigationLeavesExecutionToThePlayer() async throws {
        let paths = try await exercise(Self.authorPanelNavigation, includeDOM: true)
        #expect(paths.isEmpty)
    }

    // A plugin can repurpose the same input without replacing it. Never attach
    // a draft to a control that has left the public form and later returned.
    @Test func webKitPluginFormRetiresEditsWhenAFieldBecomesPrivate() async throws {
        let paths = try await exercise(Self.changingPrivacy, includeDOM: true) { web in
            let before = try await self.readPluginForm(web, edit: nil)
            let row = try #require(before.rows.first { $0.title == "附言" })
            let drafts = StoryPluginFormDrafts()
            let field = StoryPluginFormDrafts.Field(document: "panel", row: row)
            drafts.text[field] = "未确认"
            try await self.requireInlineJS(web, "document.getElementById('memo').type='password'; true")
            let hidden = try await self.readPluginForm(web, edit: nil)
            #expect(hidden.rows.allSatisfy { $0.id != row.id })
            try await self.requireInlineJS(web, "document.getElementById('memo').type='text'; true")
            let edit = StoryPluginControl.Edit(id: row.id, revision: row.revision, values: ["未确认"])
            let reply = try await self.readPluginForm(web, edit: edit)
            #expect(reply.result == "stale")
            drafts.acknowledge(field, edit: edit, readback: reply)
            let restored = try #require(reply.rows.first { $0.title == "附言" })
            #expect(restored.value == row.value)
            #expect(drafts.text[field] == "未确认")
            #expect(drafts.text[.init(document: "panel", row: restored)] == nil)
        }
        #expect(paths.isEmpty)
    }

    // An earlier callback must not give the next package control of its
    // settings. Check the live DOM before and after each attempted edit.
    @Test func webKitInterleavedPanelsAndIndividualRadioRestrictionsStayWithTheirOwner() async throws {
        let paths = try await exercise(Self.interleavedForms, includeDOM: true)
        #expect(paths.isEmpty)
    }

    // The workshop may borrow a page without a theater. Dismissal must end
    // that page, but a late completion cannot tear down a newer presentation.
    @Test func workshopDismissalReleasesOnlyAnUnclaimedTemporaryHost() async throws {
        let pool = StoryPersistentWebHostPool.shared
        let id = UUID()
        defer { pool.release(sessionID: id) }
        let borrowed = pool.host(for: id)
        let sheet = UIView()
        borrowed.isInteractivePresented = true
        borrowed.attach(to: sheet, interactive: true)
        let close = try #require(borrowed.reclaimToBackgroundIfNeeded(temporary: true))
        await close.value
        #expect(pool.existingHost(for: id) == nil)
        #expect(borrowed.webView.superview == nil && borrowed.webView.navigationDelegate == nil)

        let shared = pool.host(for: id)
        shared.isInteractivePresented = true
        shared.attach(to: sheet, interactive: true)
        let late = try #require(shared.reclaimToBackgroundIfNeeded(temporary: true))
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true; window.rootViewController = nil }
        let panel = StoryHostPageMount(frame: controller.view.bounds)
        controller.view.addSubview(panel)
        let otherSheet = panel.document
        shared.isInteractivePresented = true
        shared.attach(to: otherSheet, interactive: true)
        panel.showOriginal(true)
        await late.value
        #expect(pool.existingHost(for: id) === shared && shared.webView.superview === otherSheet)
        let anchor = StoryHostPageMount(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        controller.view.addSubview(anchor)
        let theater = anchor.document
        shared.attachIfNotPresented(to: theater)
        #expect(shared.webView.superview === otherSheet)
        let page = shared.webView
        try #require(page.window === window)
        // Keep one real document through the handoffs. A surviving Swift
        // reference alone cannot prove that listeners and timers still work.
        let ready = Probe(), receipt = Probe()
        page.navigationDelegate = nil
        page.configuration.userContentController.add(ready, name: "mountReady")
        page.configuration.userContentController.add(receipt, name: "mountReceipt")
        defer {
            page.configuration.userContentController.removeScriptMessageHandler(forName: "mountReady")
            page.configuration.userContentController.removeScriptMessageHandler(forName: "mountReceipt")
        }
        page.loadHTMLString("""
        <!doctype html><input value="in progress"><script>
        window.invocations = 0;
        window.addEventListener('shore', () => setTimeout(() => {
          window.invocations++;
          window.webkit.messageHandlers.mountReceipt.postMessage(document.querySelector('input').value);
        }, 25));
        window.webkit.messageHandlers.mountReady.postMessage('ready');
        </script>
        """, baseURL: nil)
        let boot = await XCTWaiter.fulfillment(of: [ready.finished], timeout: 60)
        try #require(boot == .completed && ready.status == "ready")
        let relinquished = shared.reclaimToBackgroundIfNeeded(temporary: true)
        #expect(relinquished == nil && pool.existingHost(for: id) === shared && shared.webView.superview === theater)
        // A parked page must not appear in the theater's reading order.
        // Presenting the original panel must retain that page and expose its controls.
        #expect(theater.isHidden && theater.accessibilityElementsHidden && !page.isUserInteractionEnabled)
        #expect(page.isHidden && page.window == nil && anchor.window === window)
        try await requireInlineJS(page, "window.dispatchEvent(new Event('shore'))")
        let triggered = await XCTWaiter.fulfillment(of: [receipt.finished], timeout: 10)
        try #require(triggered == .completed && receipt.status == "in progress")
        shared.isInteractivePresented = true
        shared.attach(to: otherSheet, interactive: true)
        panel.showOriginal(true)
        #expect(shared.webView === page && page.superview === otherSheet)
        #expect(!otherSheet.isHidden && !page.isHidden && page.window === window)
        #expect(!otherSheet.accessibilityElementsHidden && !page.accessibilityElementsHidden && page.isUserInteractionEnabled)
        try await requireInlineJS(page, "window.invocations === 1")
        _ = shared.reclaimToBackgroundIfNeeded(temporary: false)
        #expect(page.superview === theater && theater.isHidden && theater.accessibilityElementsHidden)
        #expect(page.isHidden && page.window == nil)
        shared.isInteractivePresented = true
        panel.showOriginal(false)
        shared.attach(to: otherSheet, interactive: true, covered: true)
        #expect(page.superview === otherSheet && page.isHidden && otherSheet.accessibilityElementsHidden)
        #expect(page.window == nil)
        _ = shared.reclaimToBackgroundIfNeeded(temporary: false)
        shared.isInteractivePresented = true
        shared.attach(to: otherSheet, interactive: true)
        panel.showOriginal(true)
        #expect(page.superview === otherSheet && !page.isHidden && !otherSheet.accessibilityElementsHidden)
        #expect(page.window === window)
        try await requireInlineJS(page, "window.invocations === 1 && document.querySelector('input').value === 'in progress'")
    }

    @Test func webKitMountsPanelToolsOnProjectedMessagesOnly() async throws {
        let paths = try await exercise(Self.panels, includeDOM: true)
        #expect(paths.isEmpty)
    }

    /// Exercise the actual card coordinator and WKWebView, including a new
    /// host for the same DOM after a scroll off screen and back.
    @Test func branchVariableRemovalRespectsLiteralKeysAndNestedSiblings() throws {
        typealias Branch = StoryBranchVariableAccessor
        var values = ["bag": #"{"day":[4,7],"label":"moon"}"#, "bag.label": "literal", "home": "A"]
        try Branch.write("new", at: "bag.label", in: &values)
        #expect(Branch.read("bag.label", in: values) == "new")
        try Branch.write(nil, at: "bag.label", in: &values)
        #expect(Branch.read("bag.label", in: values) == "moon")
        try Branch.write(nil, at: "bag.label", in: &values)
        #expect(Branch.read("bag.label", in: values) == nil)
        try Branch.write(nil, at: "bag.day.0", in: &values)
        #expect(Branch.read("bag.day.0", in: values) == "null")
        #expect(Branch.read("bag.day.1", in: values) == "7")
        try Branch.write("9", at: "bag.day.2", in: &values)
        #expect(Branch.read("bag.day", in: values) == "[null,7,9]")
        let original = values
        #expect(throws: Branch.WriteError.self) { try Branch.write("1", at: "bag.day.12", in: &values) }
        #expect(throws: Branch.WriteError.self) { try Branch.write("1", at: "home.score", in: &values) }
        try Branch.write(nil, at: "missing.key", in: &values)
        try Branch.write(nil, at: "bag.day.9", in: &values)
        #expect(values == original)
        try Branch.write(nil, at: "bag", in: &values)
        #expect(values == ["home": "A"])
    }

    @Test func webKitInlineCardReusesThePageButRenewsTapAccessAndRespectsHearing() async throws {
        let member = StoryCastMember(name: "Reader")
        var cast = StoryCast(playerName: "Player")
        cast.add(member)
        cast.speakerID = member.id
        let session = StorySession(id: UUID(), bookID: "", versionID: "", bookTitle: "Inline", roleKind: .original,
            roleName: "Player", premise: "", opening: "", presetID: nil, createdAt: Date(), profile: cast.applying(to: .init()))
        let key = member.id.uuidString
        let hidden = StoryTurn(id: UUID(), sequence: 1, action: "private", narration: "private",
            envelope: .init(kind: .pair, userHearing: [key: .absent], replyHearing: [key: .report("report")]))
        let visible = StoryTurn(id: UUID(), sequence: 2, action: "question", narration: "visible",
            envelope: .init(kind: .pair, userVariables: Data(#"{"room":"player"}"#.utf8),
                            replyVariables: Data(#"{"room":"reply"}"#.utf8), swipeIndex: 2))
        let turns = [hidden, visible]
        let cache = StoryInlineChatCache()
        let chat = cache.snapshot(session: session, turns: turns, allowsSharing: true)
        let same = cache.snapshot(session: session, turns: turns, allowsSharing: true)
        #expect(chat === same)
        #expect(!chat.allowsCardBridge(sessionID: session.id, sequence: 1))
        #expect(!chat.allowsCardBridge(sessionID: UUID(), sequence: 2))
        #expect(chat.allowsCardBridge(sessionID: session.id, sequence: 2))

        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        let first = StoryWKHostContainerView(frame: window.bounds)
        let second = StoryWKHostContainerView(frame: window.bounds)
        root.view.addSubview(first)
        let style = StoryResolvedStyle.resolve(recipe: .standard, base: LibraryAppearance(colorScheme: .light, appAppearance: .mist))
        let tokens = StoryHTMLStyleTokens.cached(for: style)
        let html = """
        <div id="panel" style="height:180px">Panel</div>
        <script>
          window.signals = 0;
          eventOn('variables_updated', () => {
            window.signals += 1;
            window.postMessage({type:'resizeIframe', height:500 + window.signals}, '*');
          });
        </script>
        """
        let ready = XCTestExpectation(description: "First projection installed after the page subscribed")
        let remounted = XCTestExpectation(description: "Reused DOM reports its height to the new owner")
        let changed = XCTestExpectation(description: "Same sequence edit synchronized without a reload")
        let initial = StorySandboxedWKWebView.Coordinator(interactiveBridgeEnabled: true, minHeight: 80, maxHeight: 2400,
            onHeightChange: { if $0 == 501 { ready.fulfill() } }, onBridgeCommand: { _ in "" })
        var receivedHeight = false
        let resumed = StorySandboxedWKWebView.Coordinator(interactiveBridgeEnabled: true, minHeight: 80, maxHeight: 2400,
            onHeightChange: { height in
                if !receivedHeight { receivedHeight = true; remounted.fulfill() }
                if height == 502 { changed.fulfill() }
            }, onBridgeCommand: { _ in "" })
        defer {
            initial.detachToPool(from: first)
            resumed.detachToPool(from: second)
            cache.clear()
            StoryLiveWKWebViewPool.shared.retireChatPages(sessionID: session.id)
            window.isHidden = true
            window.rootViewController = nil
        }
        @MainActor func mount(_ coordinator: StorySandboxedWKWebView.Coordinator, _ host: StoryWKHostContainerView,
                   _ snapshot: StoryInlineChatSnapshot) {
            coordinator.attachOrReload(in: host, sessionID: session.id, blockID: "panel", html: html, tokens: tokens,
                interactiveBridgeEnabled: true, branchVariables: ["room": "A"], globalVariables: ["room": "B"],
                latestFloor: 2, projection: snapshot)
        }
        let deadline = Date().addingTimeInterval(15)
        @MainActor func waitFor(_ expectation: XCTestExpectation) async throws {
            let result = await XCTWaiter.fulfillment(of: [expectation], timeout: max(0, deadline.timeIntervalSinceNow))
            try #require(result == .completed)
        }
        mount(initial, first, chat)
        initial.detachToPool(from: first)
        #expect(first.attachedWebView == nil)
        mount(initial, first, chat)
        mount(initial, first, same)
        try await waitFor(ready)
        let web = try #require(first.attachedWebView)
        let originalMount = try await requireMatchingMount(web)
        try await requireInlineJS(web, """
            window.firstMount = window.__yjInlineMount;
            signals === 1 && typeof firstMount === 'string' && firstMount.length > 0
              && getCurrentMessageId() === 2 && getContext().chat.length === 3
              && getContext().chat[0].mes === '【转述，非亲历】report'
              && getContext().chat[0].is_hearing_projection === true
              && getContext().chat[2].mes === 'visible' && !JSON.stringify(getContext().chat).includes('private')
              && Object.keys(getVariables({type:'message',message_id:0})).length === 0
              && getChatMessages('0-last',{role:'user'})[0].message_id === 1
              && getChatMessages(-1,{include_swipes:true})[0].swipes_data[2].room === 'reply'
              && getVariables({type:'message',message_id:1}).room === 'player'
              && getVariables('message').room === 'reply'
              && getVariables().room === 'A' && getVariables('global').room === 'B'
              && getContext().variables.local.get('room') === 'A' && getContext().variables.global.get('room') === 'B'
              && getContext().variables.local.has('room') && !getContext().variables.global.has('missing')
            """)
        initial.detachToPool(from: first)
        first.removeFromSuperview()
        root.view.addSubview(second)
        mount(resumed, second, chat)
        try await waitFor(remounted)
        #expect(second.attachedWebView === web)
        try await requireInlineJS(web, "signals === 1 && firstMount !== window.__yjInlineMount")
        let renewedMount = try await requireMatchingMount(web)
        #expect(renewedMount != originalMount)
        let edit = StoryTurn(id: visible.id, sequence: 2, action: "question", narration: "edited")
        let updated = cache.snapshot(session: session, turns: [hidden, edit], allowsSharing: true)
        #expect(!chat.isCurrent && updated !== chat)
        mount(resumed, second, updated)
        try await waitFor(changed)
        #expect(second.attachedWebView === web)
        try await requireInlineJS(web, "signals === 2 && getContext().chat[2].mes === 'edited'")
        let denied = cache.snapshot(session: session, turns: [hidden, edit], allowsSharing: false)
        #expect(!updated.isCurrent && !denied.allowsCardBridge(sessionID: session.id, sequence: 2))
        mount(resumed, second, denied)
        #expect(!resumed.interactiveBridgeEnabled && second.attachedWebView !== web)
        cache.clear()
        #expect(!denied.isCurrent)
    }

    // Empty dynamic panels share their script and style. A stale or failed
    // navigation must not initialize the panel again or affect its successor.
    @Test func twoLiveOptionPanelsReleaseTheNativeBarOnlyAfterTheLastOneLeaves() async throws {
        let scope = try #require(StoryActionSuggestions.scope(sessionID: UUID(), turns: []))
        let panels = StoryInlineActionPanels()
        let first = UUID(), second = UUID()
        panels.update(first, in: scope, available: true)
        panels.update(second, in: scope, available: true)
        panels.update(first, in: scope, available: false)
        let deadline = ContinuousClock.now.advanced(by: .seconds(1))
        while panels.presented == nil && ContinuousClock.now < deadline { await Task.yield() }
        try #require(panels.presented == scope)
        panels.update(second, in: scope, available: false)
        while panels.presented != nil && ContinuousClock.now < deadline { await Task.yield() }
        #expect(panels.presented == nil)
    }

    @Test func webKitChoicesFollowLiveControlsAndCannotCrossCandidateOrMount() async throws {
        let session = StorySession(id: UUID(), bookID: "", versionID: "", bookTitle: "Choices", roleKind: .original,
            roleName: "Player", premise: "", opening: "", presetID: nil, createdAt: Date())
        let html = """
        <style>main {height:120px} main[data-tab=log] .option-region, input:checked ~ .option-region {visibility:hidden}</style>
        <main><input type="checkbox">
        <div class="option-region"><button type="button">Go</button></div>
        </main>
        <script>window.opens=(window.opens||0)+1</script>
        """
        let turn = StoryTurn(id: UUID(), sequence: 1, action: "ask", narration: html)
        let other = StoryTurn(id: UUID(), sequence: 1, action: "ask", narration: html)
        let cache = StoryInlineChatCache()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        let view = StoryWKHostContainerView(frame: window.bounds)
        root.view.addSubview(view)
        let style = StoryResolvedStyle.resolve(recipe: .standard, base: LibraryAppearance(colorScheme: .light, appAppearance: .mist))
        var commands: [StorySTscriptBridgeRequest] = []
        let coordinator = StorySandboxedWKWebView.Coordinator(interactiveBridgeEnabled: true, minHeight: 80, maxHeight: 2400,
            onHeightChange: { _ in }, onBridgeCommand: { commands.append($0); return "accepted" })
        defer {
            coordinator.detachToPool(from: view)
            cache.clear()
            StoryLiveWKWebViewPool.shared.retireChatPages(sessionID: session.id)
            window.isHidden = true
            window.rootViewController = nil
        }
        @MainActor func show(_ reply: StoryTurn) {
            let chat = cache.snapshot(session: session, turns: [reply], allowsSharing: true)
            coordinator.attachOrReload(in: view, sessionID: session.id, blockID: "action", html: html,
                tokens: StoryHTMLStyleTokens.cached(for: style), interactiveBridgeEnabled: true, branchVariables: [:],
                globalVariables: [:], latestFloor: 1, projection: chat, tracksActionOptions: true)
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        @MainActor func expectPanel(_ turnID: UUID?, at stage: String) async throws {
            while cache.options.presented?.turnID != turnID && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(20))
            }
            try #require(cache.options.presented?.turnID == turnID, "Option availability at \(stage)")
        }
        show(turn)
        try await expectPanel(turn.id, at: "first document")
        let web = try #require(view.attachedWebView)
        let firstMount = try await requireMatchingMount(web)
        try await requireInlineJS(web, """
            window.control=document.querySelector('button'); control.disabled=true;
            window.oldMount=window.__yjInlineMount; window.opens===1 && typeof window.__yjWatchOptions==='undefined'
            """)
        try await expectPanel(nil, at: "disabled")
        try await requireInlineJS(web, "control.disabled=false; true")
        try await expectPanel(turn.id, at: "enabled")
        try await requireInlineJS(web, "control.remove(); true")
        try await expectPanel(nil, at: "empty")
        try await requireInlineJS(web, "document.querySelector('.option-region').append(control); true")
        try await expectPanel(turn.id, at: "late insertion")
        try await requireInlineJS(web, "document.querySelector('main').dataset.tab='log'; true")
        try await expectPanel(nil, at: "custom tab without resizing")
        try await requireInlineJS(web, "document.querySelector('main').dataset.tab='play'; true")
        try await expectPanel(turn.id, at: "return to play")
        try await requireInlineJS(web, """
            window.flag=document.querySelector('main input'); flag.checked=true;
            flag.dispatchEvent(new Event('change',{bubbles:true})); true
            """)
        try await expectPanel(nil, at: "checked CSS state")
        try await requireInlineJS(web, "flag.checked=false; flag.dispatchEvent(new Event('input',{bubbles:true})); true")
        try await expectPanel(turn.id, at: "unchecked CSS state")
        try await requireInlineJS(web, """
            window.region=control.parentElement; region.style.cssText='max-height:0;overflow:hidden';
            control.getBoundingClientRect().height>0 && region.clientHeight===0
            """)
        try await expectPanel(nil, at: "collapsed panel with full-sized child")
        try await requireInlineJS(web, "region.style.removeProperty('max-height'); true")
        try await expectPanel(turn.id, at: "expanded panel")
        #expect(commands.isEmpty)
        coordinator.detachToPool(from: view)
        try await expectPanel(nil, at: "unmounted")
        show(turn)
        try await expectPanel(turn.id, at: "reused document")
        #expect(view.attachedWebView === web)
        let nextMount = try await requireMatchingMount(web)
        #expect(nextMount != firstMount)
        try await requireInlineJS(web, """
            window.webkit.messageHandlers.yjSTscript.postMessage({id:99,mount:oldMount,command:'/setinput old'});
            window.triggerSlash('/setinput current'); window.opens===1
            """)
        while commands.isEmpty && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(commands == [.command(.setInput("current"))])
        show(other)
        try await expectPanel(other.id, at: "same markup, different candidate")
        let next = try #require(view.attachedWebView)
        #expect(next !== web)
        try await requireInlineJS(next, "window.opens===1 && window.oldMount===undefined")
        coordinator.webViewWebContentProcessDidTerminate(web)
        #expect(cache.options.presented?.turnID == other.id)
        coordinator.webViewWebContentProcessDidTerminate(next)
        try await expectPanel(nil, at: "current page failed")
        #expect(commands == [.command(.setInput("current"))])
    }

    @Test func webKitDynamicPanelKeepsOneDocumentAndReportsOnlyItsOwnFailure() async throws {
        let mount = "<div id='guest'></div>"
        let script = "<script>window.opens=(window.opens||0)+1; document.getElementById('guest').textContent='灯火'</script>"
        let scene = mount + "\n<style>#guest{font-size:18px}</style>\n" + script
        #expect(StoryFrontendBlockParser.split(scene) == [.html(scene)])
        #expect(StoryInlinePanelContent(scene).isVisible)
        let dormant = "<div hidden id='guest'></div><script>document.getElementById('guest').hidden=false</script>"
        #expect(StoryInlinePanelContent(dormant).isVisible)
        let raw = #"<div title="[img: sample]"><b hidden>[img: masked]</b><script>let x='[img: literal]'</script>"#
        let gallery = StoryInlinePanelContent(raw + "[img: moon]</div>")
        #expect(gallery.cleanedHTML == raw + "</div>" && gallery.prompts == ["moon"])
        let marked = "<span title='[img: 提示]'>夜 [img: 山 [月] 色] 幕</span><span hidden>[img: 私密]</span>"
        let pieces = StoryFrontendBlockParser.split(marked)
        try #require(pieces.count == 1)
        guard case let .inlineHTML(source, fallback) = pieces[0] else {
            Issue.record("The author’s emphasis should stay in one paragraph")
            return
        }
        let card = StoryInlinePanelContent(source, inlineFallback: fallback)
        #expect(card.prompts == ["山 [月] 色"] && card.fallback == "夜  幕…")
        #expect(card.cleanedHTML == "<span title='[img: 提示]'>夜  幕</span><span hidden>[img: 私密]</span>")
        for hidden in [mount, script, mount + "<!--\(script)-->", mount + "<template>\(script)</template>",
                       mount + "<script type='application/json'>{}</script>"] {
            #expect(!StoryInlinePanelContent(hidden).isVisible)
        }
        let windowScene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: windowScene)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        let host = StoryWKHostContainerView(frame: window.bounds)
        root.view.addSubview(host)
        let style = StoryResolvedStyle.resolve(recipe: .standard, base: LibraryAppearance(colorScheme: .light, appAppearance: .mist))
        let session = UUID()
        let loaded = XCTestExpectation(description: "Dynamic content measured")
        var didMeasure = false
        var failures = 0
        let coordinator = StorySandboxedWKWebView.Coordinator(interactiveBridgeEnabled: false, minHeight: 1, maxHeight: 2400,
            onHeightChange: { height in
                if height > 0 && !didMeasure { didMeasure = true; loaded.fulfill() }
            }, onBridgeCommand: { _ in Issue.record("A local rendering requested a host write"); return "" })
        coordinator.onPageFailure = { failures += 1 }
        defer {
            coordinator.detachToPool(from: host)
            window.isHidden = true
            window.rootViewController = nil
        }
        @MainActor func show() {
            coordinator.attachOrReload(in: host, sessionID: session, blockID: "guest", html: scene,
                tokens: StoryHTMLStyleTokens.cached(for: style), interactiveBridgeEnabled: false,
                branchVariables: [:], globalVariables: [:], latestFloor: 0, projection: nil)
        }
        show()
        let result = await XCTWaiter.fulfillment(of: [loaded], timeout: 20)
        try #require(result == .completed)
        let web = try #require(host.attachedWebView)
        try await requireInlineJS(web, "opens === 1 && document.querySelector('#guest').textContent === '灯火'")
        show()
        #expect(host.attachedWebView === web)
        try await requireInlineJS(web, "opens === 1")
        // Measured height of 90 consecutive annotated lines at an 18px base.
        // They scroll with the reader, unlike a full independent application.
        let prose = StoryHTMLBlockWebView(html: "正文", style: style, interactiveBridgeEnabled: false, inline: true,
                                           onBridgeCommand: { _ in "" })
        let panel = StoryHTMLBlockWebView(html: scene, style: style, interactiveBridgeEnabled: false,
                                           onBridgeCommand: { _ in "" })
        coordinator.maxHeight = panel.maxHeight
        coordinator.syncScrollCapability(in: web, measuredHeight: 2672)
        #expect(web.scrollView.isScrollEnabled)
        coordinator.maxHeight = prose.maxHeight
        coordinator.syncScrollCapability(in: web, measuredHeight: 2672)
        #expect(!web.scrollView.isScrollEnabled)
        coordinator.syncScrollCapability(in: web, measuredHeight: 23750)
        #expect(web.scrollView.isScrollEnabled)
        coordinator.webViewWebContentProcessDidTerminate(WKWebView(frame: .zero, configuration: WKWebViewConfiguration()))
        #expect(failures == 0)
        coordinator.webViewWebContentProcessDidTerminate(web)
        coordinator.webViewWebContentProcessDidTerminate(web)
        #expect(failures == 1)
        coordinator.detachToPool(from: host)
        coordinator.webViewWebContentProcessDidTerminate(web)
        #expect(failures == 1)
    }

    @Test func theaterPluginMenuSeparatesNamesSessionsAndReplacementTickets() async throws {
        let first = "fixture-" + UUID().uuidString
        let second = "fixture-" + UUID().uuidString
        let session = UUID()
        let installation = UUID()
        let entries = [StoryDeclarativePluginStorage.PanelEntry(id: first, title: "工具"),
                       StoryDeclarativePluginStorage.PanelEntry(id: second, title: "工具")]
        StoryDeclarativePluginSettings.installationIDs[first] = installation
        defer { StoryDeclarativePluginSettings.installationIDs[first] = nil }
        let shortcuts = StoryTheaterPluginShortcut.shortcuts(for: entries, in: session, versions: [first: installation])
        #expect(shortcuts.map(\.title) == ["工具 · 1", "工具 · 2"])
        #expect(shortcuts.map(\.id) == [.plugin(first), .plugin(second)])
        let combined = shortcuts + [.buttons(in: session), .tools(in: session)]
        #expect(Set(combined.map(\.id)).count == 4)
        #expect(Set(combined.map(\.accessibilityID)).count == 4)
        let item = try #require(shortcuts.first)
        #expect(item.isCurrent)
        #expect(item != StoryTheaterPluginShortcut.shortcuts(for: entries, in: UUID(), versions: [first: installation]).first)
        StoryDeclarativePluginSettings.installationIDs[first] = UUID()
        #expect(!item.isCurrent)
        let target = await item.resolve()
        #expect(target == nil)
    }

    // Identical text and variables do not give a late web write ownership of
    // a different candidate. The paired player's message remains shared.
    @Test func messageVariableReviewTracksTheCandidateMountSessionAndHearingScope() throws {
        let member = StoryCastMember(name: "Watch")
        var cast = StoryCast(playerName: "Reader")
        cast.add(member)
        cast.speakerID = member.id
        let session = StorySession(id: UUID(), bookID: "", versionID: "", bookTitle: "Lamp", roleKind: .original,
            roleName: "Reader", premise: "", opening: "", presetID: nil, createdAt: Date(), profile: cast.applying(to: .init()))
        let id = UUID()
        func row(_ index: Int) -> StoryTurn {
            StoryTurn(id: id, sequence: 4, action: "Look", narration: "Sky", envelope: .init(kind: .pair, swipeIndex: index))
        }
        let hidden = StoryTurn(id: id, sequence: 4, action: "Look", narration: "Sky",
            envelope: .init(kind: .pair, swipeIndex: 2, replyHearing: [member.id.uuidString: .report("Clouds")]))
        let form: [String: Any] = ["mount": "one", "turn_id": id.uuidString, "swipe_id": 2, "is_user": false,
                                   "previous": [String: Any](), "variables": ["sky": "blue"]]
        let change = try #require(StoryInlineMessageChange(form, sessionID: session.id, mount: "one"))
        #expect(change.original(in: [row(2)], session: session) == row(2))
        #expect(change.original(in: [row(1)], session: session) == nil)
        #expect(change.original(in: [hidden], session: session) == nil)
        #expect(StoryInlineMessageChange(form, sessionID: session.id, mount: "two") == nil)
        let other = try #require(StoryInlineMessageChange(form, sessionID: UUID(), mount: "one"))
        #expect(other.original(in: [row(2)], session: session) == nil)
        var player = form
        player["is_user"] = true
        player["swipe_id"] = 0
        let shared = try #require(StoryInlineMessageChange(player, sessionID: session.id, mount: "one"))
        #expect(shared.original(in: [row(1)], session: session) == row(1))
        #expect(shared.original(in: [row(2)], session: session) == row(2))
    }

    // A card embedded in an imported reply is not an enabled extension. Reading
    // needs no dialogue. Only the approved change may survive a database reopen.
    @Test func webKitInlineStateEditRequiresReviewAndKeepsTheBranchOnReopen() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let service = LibraryService(store: try LibraryStore(root: root))
        let chat = try StoryChatJSONL.inspect(Data(#"""
        {"user_name":"River","character_name":"Oak"}
        {"name":"River","is_user":true,"mes":"walk","variables":[{"room":"player"}]}
        {"name":"Oak","mes":"welcome","variables":[{"room":"reply","n":1}]}
        """#.utf8))
        let session = try await service.store.importStoryChat(chat, title: "Panel")
        let turns = try await service.store.storyTurns(sessionID: session.id)
        let turn = try #require(turns.last)
        let variables = try await service.store.updateStoryVariables(sessionID: session.id) { $0["room"] = "branch" }
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        window.isHidden = false
        let view = StoryWKHostContainerView(frame: window.bounds)
        controller.view.addSubview(view)
        let cache = StoryInlineChatCache()
        let snapshot = cache.snapshot(session: session, turns: turns, allowsSharing: true)
        let style = StoryResolvedStyle.resolve(recipe: .standard, base: LibraryAppearance(colorScheme: .light, appAppearance: .mist))
        let center = StoryHostPopupCenter.shared
        try #require(center.activePopup == nil)
        var attempts = 0
        let coordinator = StorySandboxedWKWebView.Coordinator(interactiveBridgeEnabled: true, minHeight: 80, maxHeight: 2400,
            onHeightChange: { _ in }, onBridgeCommand: { request in
                guard case .messageVariables(let change) = request else {
                    Issue.record("A message edit was sent as a branch command")
                    return ""
                }
                attempts += 1
                do {
                    let saved = try await change.reviewAndSave(service: service) {
                        change.original(in: turns, session: session)
                    }
                    return saved ? "ok" : ""
                } catch {
                    Issue.record(error)
                    return ""
                }
            })
        defer {
            center.cancelSession(session.id)
            coordinator.detachToPool(from: view)
            cache.clear()
            StoryLiveWKWebViewPool.shared.retireChatPages(sessionID: session.id)
            window.isHidden = true
        }
        let html = """
        <div>Panel</div><script>
          window.result = 'reading';
          const options={type:'message',message_id:getCurrentMessageId()};
          async function edit(value) {
            try { await setVariable('room',value,options); window.result='saved'; }
            catch { window.result='rejected'; }
          }
          if (getVariables(options).room==='reply' && getVariables().room==='branch') edit('ignored');
        </script>
        """
        coordinator.attachOrReload(in: view, sessionID: session.id, blockID: "state", html: html,
            tokens: StoryHTMLStyleTokens.cached(for: style), interactiveBridgeEnabled: true, branchVariables: variables,
            globalVariables: [:], latestFloor: turn.sequence, projection: snapshot)
        for (allow, value) in [(false, "ignored"), (true, "kept")] {
            let deadline = ContinuousClock.now.advanced(by: .seconds(15))
            while center.activePopup == nil && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
            let review = try #require(center.activePopup)
            try #require(review.kind == .transcript && review.sessionID == session.id)
            #expect(review.message.contains(value))
            #expect(try await service.store.storyTurns(sessionID: session.id) == turns)
            center.finishCurrent(accepted: allow, input: nil)
            let web = try #require(view.attachedWebView)
            let state = try await withCheckedThrowingContinuation { (reply: CheckedContinuation<String, Error>) in
                web.__callAsyncJavaScript("""
                    while(window.result==='reading' && Date.now()<end) await new Promise(r=>setTimeout(r,20));
                    return [window.result,getVariables('message').room,getVariables().room].join('|');
                    """, arguments: ["end": Date().addingTimeInterval(10).timeIntervalSince1970 * 1000],
                    inFrame: nil, in: .page) { result, error in
                        if let error { reply.resume(throwing: error) }
                        else { reply.resume(returning: result as? String ?? "") }
                    }
            }
            #expect(state == (allow ? "saved|kept|branch" : "rejected|reply|branch"))
            if !allow { try await requireInlineJS(web, "window.result='reading'; edit('kept'); true") }
        }
        #expect(attempts == 2)
        let reopened = try LibraryStore(root: root)
        let saved = try await reopened.storyTurns(sessionID: session.id)
        let last = try #require(saved.last)
        #expect(last.id == turn.id && last.narration == turn.narration)
        #expect(last.messageVariables(isUser: false)["room"] as? String == "kept")
        #expect(last.messageVariables(isUser: false)["n"] as? Int == 1)
        #expect(saved.first?.messageVariables(isUser: true)["room"] as? String == "player")
        #expect(try await reopened.exportStoryVariables(sessionID: session.id).values == variables)
    }

    /// A cached page is usable only if the click observer and the page's
    /// command bridge agree on the new owner. A page-side update alone is insufficient.
    private func requireMatchingMount(_ web: WKWebView) async throws -> String {
        @MainActor func mount(in world: WKContentWorld) async throws -> String {
            let value: String? = try await withCheckedThrowingContinuation { continuation in
                web.__evaluateJavaScript("window.__yjInlineMount", inFrame: nil, in: world) { result, error in
                    if let error { continuation.resume(throwing: error) }
                    else { continuation.resume(returning: result as? String) }
                }
            }
            return try #require(value)
        }
        let visible = try await mount(in: .page)
        let observer = try await mount(in: .defaultClient)
        try #require(!visible.isEmpty && visible == observer)
        return visible
    }

    private func readPluginForm(_ web: WKWebView, edit: StoryPluginControl.Edit?) async throws -> StoryPluginForm {
        let request = StoryPluginForm.Request(plugin: "orchard-47", edit: edit)
        let json = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
        let raw = try await withCheckedThrowingContinuation { (reply: CheckedContinuation<String, Error>) in
            web.__callAsyncJavaScript("return await window.__yjPluginForm(request);",
                                      arguments: ["request": json], inFrame: nil, in: .page) { value, error in
                if let error { reply.resume(throwing: error) }
                else { reply.resume(returning: value as? String ?? "") }
            }
        }
        return try JSONDecoder().decode(StoryPluginForm.self, from: Data(raw.utf8))
    }

    private func requireInlineJS(_ web: WKWebView, _ expression: String) async throws {
        let valid = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Bool, Error>) in
            web.evaluateJavaScript(expression) { value, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: value as? Bool == true) }
            }
        }
        try #require(valid)
    }

    /// A fresh scheme handler receives only this test's in-memory extension.
    /// The old classic-library fixture uses its own fixed, non-digest URL.
    @MainActor
    private final class Probe: NSObject, WKScriptMessageHandler, WKURLSchemeHandler {
        var onReceipt: (() -> Void)?
        let finished = XCTestExpectation(description: "Tavern runtime completed its synthetic work")
        private(set) var status: String?
        private(set) var paths: [String] = []
        let mounted = StoryPluginBundleSchemeHandler()
        private let bundle = StoryPluginBundleStorage.Bundle(
            pluginID: "test", entryPath: "box.js",
            files: ["box.js": Data("window.TestBox = {wrap: value => '[' + value + ']'};".utf8)]
        )

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, status == nil else { return }
            status = message.body as? String ?? "invalid receipt"
            onReceipt?()
            finished.fulfill()
        }

        func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
            if !mounted.bundles.isEmpty || task.request.url?.host == StoryTavernFrameLibrary.host {
                if let path = task.request.url?.path { paths.append(path) }
                mounted.webView(webView, start: task)
                return
            }
            guard let url = task.request.url, url.scheme == "yuejing-st", url.host == "bundle",
                  url.path == "/test/box.js", url.query == nil, url.fragment == nil,
                  let asset = StoryPluginBundleStorage.asset(in: bundle, path: url.lastPathComponent),
                  let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1",
                      headerFields: ["Content-Type": asset.mimeType, "Content-Length": String(asset.data.count),
                                     "Access-Control-Allow-Origin": "*", "Cache-Control": "no-store"]) else {
                task.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
            paths.append(url.path)
            task.didReceive(response)
            task.didReceive(asset.data)
            task.didFinish()
        }

        func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {
            mounted.webView(webView, stop: task)
        }
    }

    private func exercise(_ scenario: String, includeDOM: Bool = false, mountClassic: Bool = false,
                          bundle: StoryPluginBundleStorage.Bundle? = nil, builtins: Bool = false,
                          inspect: (@MainActor (WKWebView) async throws -> Void)? = nil) async throws -> [String] {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        let probe = Probe()
        if let bundle {
            probe.mounted.bundles[StoryPluginBundleStorage.pluginDigest(for: bundle.pluginID)] = bundle
        }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(probe, forURLScheme: "yuejing-st")
        let controller = configuration.userContentController
        if builtins {
            await StoryTavernBuiltins.prepare()
            let installed = StoryTavernBuiltins.install(into: controller)
            try #require(installed)
            StoryTavernBuiltins.install(into: controller)
            let extras = [StoryTavernBuiltins.tokenizerResource, StoryTavernBuiltins.classicResource]
            #expect(controller.userScripts.count == StoryTavernBuiltins.resources.count + extras.count)
            for name in extras {
                #expect(controller.userScripts.filter { $0.source.hasPrefix("// YueJing built-in " + name + "\n") }.count == 1)
            }
        }
        controller.add(probe, name: "testReceipt")
        let web = WKWebView(frame: window.bounds, configuration: configuration)
        window.rootViewController = host
        window.isHidden = false
        host.view.addSubview(web)
        defer {
            controller.removeScriptMessageHandler(forName: "testReceipt")
            web.stopLoading()
            web.removeFromSuperview()
            window.isHidden = true
            window.rootViewController = nil
        }
        let hasBundles = mountClassic || bundle != nil
        let pageAddress = StoryTavernBrowserRuntime.pageAddress(hasBundles: hasBundles)
        let panelSource = includeDOM ? StoryTaskJSWebViewRepresentable.Coordinator.jQueryShimJS() : ""
        let document = """
        <!doctype html><html><head><meta charset="utf-8">
        \(StoryTavernBrowserRuntime.networkPolicy(allowExternal: false, hasBundles: hasBundles))
        <script>\(panelSource)</script></head><body><textarea id="send_textarea"></textarea>
        <div id="extensions_settings2"></div><div id="yj-current-settings" hidden></div>
        <div id="yj-message-tools" hidden><button id="yj-previous-message"></button>
          <span id="yj-message-label"></span><button id="yj-next-message"></button></div>
        <div id="chat"></div>
        <script>\(StoryTavernBrowserRuntime.javascript)</script>
        <script>
        (async function () {
          let step = 'startup';
          function check(value, stage) {
            step = stage;
            if (!value) throw new Error(stage);
          }
          try {
            const events = {on(){}, once(){}, off(){}, async emit(){}};
            const context = {eventSource:events, event_types:{}, extensionSettings:{},
                             name1:'Player', name2:'Guide', chat:[]};
            window.SillyTavern = {getContext:()=>context};
            window.__stScriptModule = {};
            window.__stEventSource = events;
            window.TavernHelper = {getVariables:()=>({})};
            const receipts = [];
            let calls = 0;
            const install = (config,tasks,items) => window.__yjInstall(
              {session:'synthetic', ...config}, tasks, items, item=>receipts.push(item),
              async ()=>{ calls++; throw new Error('no native operations'); }
            );
            \(scenario)
            check(calls===0 && !receipts.some(row=>row.type==='composeInput'), 'no native writes or proposed drafts');
            window.webkit.messageHandlers.testReceipt.postMessage('ok');
          } catch (error) {
            const kind = error instanceof Event ? error.type : error?.name;
            window.webkit.messageHandlers.testReceipt.postMessage('failed at ' + step + ' (' + (kind || 'unknown') + ')');
          }
        })();
        </script></body></html>
        """
        // Separate simulator process startup from the 15 s navigation and
        // scenario deadline. The mounted view still has its empty document.
        let start = ContinuousClock.now
        try #require(web.window === window)
        try await requireInlineJS(web, "document.nodeType === 9 && typeof window.__yjInstall === 'undefined'")
        try #require(probe.status == nil && probe.paths.isEmpty)
        print("TAVERN_FIXTURE stage=navigate webContent=\(start.duration(to: ContinuousClock.now))")
        // Matches the resident document's base. No URLRequest is loaded.
        web.loadHTMLString(document, baseURL: URL(string: pageAddress))
        let done = await XCTWaiter.fulfillment(of: [probe.finished], timeout: 15)
        try #require(done == .completed)
        #expect(probe.status == "ok")
        if probe.status == "ok" { try await inspect?(web) }
        return probe.paths
    }

    @Test func webKitLoadsBundledToolsBeforeExtensionsAndKeepsDialogsLocal() async throws {
        let paths = try await exercise(#"""
        check(_.get({branch:[{id:'a'}]},'branch[0].id')==='a' && typeof _.debounce==='function','first script');
        const runtime=install({automatic:false},[],[]);
        runtime.setPanelPresented(true);
        await runtime.boot();
        const c=window.SillyTavern.getContext();
        const api=await window.__yjImportHost('/lib.js');
        check(api.lodash===_ && _.VERSION==='4.18.1' && api.default.lodash===window.SillyTavern.libs.lodash,'shared library');
        const seen=[];const delayed=_.debounce(x=>seen.push(x),1);
        delayed(1);delayed(2);delayed.flush();
        check(seen.length===1 && seen[0]===2,'real debounce');
        check(!!$.ui && typeof $.fn.select2==='function' && api.hljs.getLanguage('swift'),'offline widgets');
        check(api.yaml.parse('answer: 7').answer===7 && !api.DOMPurify.sanitize('<img onerror="bad()">').includes('onerror'),
          'parser and sanitizer');
        check(c.getTextTokens(c.tokenizers.OPENAI,'hello world','gpt-4o').join(',')==='24912,2375','local vocabulary');
        const sheet=new c.Popup('Local',c.POPUP_TYPE.INPUT,'first');
        const pending=sheet.show();
        check(sheet.dlg.open,'opened real dialog');
        sheet.mainInput.value='changed';
        sheet.okButton.click();
        check(await pending==='changed' && !c.Popup.util.isPopupOpen(),'input completion');
        const waiting=c.Popup.show.confirm('Close','Return');
        runtime.setPanelPresented(false);
        check(await waiting===null && !document.querySelector('dialog[open]') && calls===0,'cancelled on dismissal');
        const selected={get:()=>37};
        window._=selected;
        check(api.lodash===selected && api.default.lodash===selected,'explicit page override');
        """#, includeDOM: true, builtins: true)
        #expect(paths.isEmpty)
    }

    @Test func webKitEmbeddedPagesLoadOnlyBundledFrameAssetsOffline() async throws {
        // Also exercise an HTTPS document with no installed package. Its
        // dynamic dependencies must work without a scheme request or network.
        let plain = try await exercise(#"""
        step='standalone installation';
        const ref='https://testingcf.jsdelivr.net/npm/vue/dist/vue.runtime.global.prod.min.js';
        install({builtinScripts:{[ref]:'yuejing-st://builtin/v1/vue.js'}},[],[]);
        const script=document.createElement('script');
        script.src=ref;
        check(script.src.startsWith('blob:https://localhost/'),'standalone document origin');
        const second=document.createElement('script');
        second.src=ref;
        check(second.src===script.src,'page-local reuse');
        for(const [type,integrity,url] of [['module','',ref],['','sha384-example',ref],['','',ref+'?v=1']]) {
          const untouched=document.createElement('script');
          untouched.type=type;
          if(integrity)untouched.integrity=integrity;
          untouched.src=url;
          check(untouched.src===url,'preserve module, integrity and pinned URLs');
        }
        step='standalone loading';
        const ready=new Promise((ok,no)=>{script.onload=ok;script.onerror=no;});
        document.head.appendChild(script);
        await ready;
        check(window.Vue?.version==='3.5.47','standalone Vue');
        """#, builtins: true)
        #expect(plain.isEmpty)

        // URL/ZIP extensions use the mounted origin. Exercise the actual
        // handler for every projected asset, including both child page kinds.
        let paths = try await exercise(#"""
        step='package installation';
        const root='yuejing-st://builtin/v1/';
        const ref='https://testingcf.jsdelivr.net/npm/vue/dist/vue.runtime.global.prod.min.js';
        install({builtinScripts:{[ref]:root+'vue.js'}},[],[]);
        const script=document.createElement('script');
        script.type='text/javascript';
        script.src=ref;
        check(script.src===root+'vue.js','mounted script address');
        step='mounted script loading';
        const loaded=new Promise((ok,no)=>{script.onload=ok;script.onerror=no;});
        document.head.appendChild(script);
        await loaded;
        check(window.Vue?.version==='3.5.47','dynamic panel dependency');
        const files=['fontawesome.css','jquery.js','jquery-ui.js','jquery-ui.css','touch.js','vue.js','vue-router.js','frame-console.js'];
        const tags=files.map(name=>name.endsWith('.css')?'<link rel="stylesheet" href="'+root+name+'">':
          '<script src="'+root+name+'"><\/script>').join('');
        const init='<script>window.frameEvents=[];window.getIframeName=()=>"frame";window._th_impl={'+
          '_init:key=>frameEvents.push(key),_log:(key,level,value)=>frameEvents.push(value)};<\/script>';
        const html='<!doctype html><meta charset="utf-8">'+init+tags+'<div id="target"></div>';
        for (const kind of ['srcdoc','blob']) {
          step=kind;
          const frame=document.createElement('iframe');
          const ready=new Promise(resolve=>{frame.onload=resolve;});
          if(kind==='srcdoc')frame.srcdoc=html;
          else frame.src=URL.createObjectURL(new Blob([html],{type:'text/html'}));
          document.body.append(frame);
          await ready;
          const realm=frame.contentWindow;
          check(realm.jQuery?.ui && realm.jQuery('#target').length===1 && realm.jQuery!==window.jQuery,kind+' document');
          check(realm.Vue?.version==='3.5.47' && typeof realm.VueRouter?.createRouter==='function',kind+' framework');
          realm.console.info('fixture');
          check(realm.frameEvents.join()==='frame,fixture' && realm.Vue!==window.Vue,kind+' child isolation');
          const vue=realm.Vue;
          const app=vue.createApp({render:()=>vue.h('button',{onClick:()=>realm.selected=true},'First')});
          app.mount('#target');
          realm.document.querySelector('#target button').click();
          check(realm.selected===true && !window.selected,kind+' child event');
          app.unmount();
          if(kind==='blob')URL.revokeObjectURL(frame.src);
          frame.remove();
        }
        """#, mountClassic: true, builtins: true)
        let expected = Set(StoryTavernFrameLibrary.names.map { "/v1/" + $0 })
        #expect(Set(paths) == expected)
    }

    @Test func bundledNoticesPreserveAllComponentsIncludingTheLastOne() async throws {
        let result = await LibraryTavernNotices.load()
        let index = try #require(result)
        #expect(index.entries.count == 39)
        let lodash = try #require(index.entries.first { $0.id.hasPrefix("lodash ") })
        #expect(lodash.body.contains("OpenJS Foundation"))
        #expect(index.entries.contains { $0.id.hasPrefix("vue-router ") })
        let url = try #require(Bundle.main.url(forResource: "YueJingTavern-LICENSE", withExtension: "txt"))
        let text = try String(contentsOf: url, encoding: .utf8)
        let full = index.preamble + index.entries.map { "\n==== " + $0.id + " ====\n" + $0.body }.joined()
        #expect(full == text)
    }

    @Test func builtinsReadAsAGroupRetryAndSkipTokenizerOnInlinePages() async throws {
        let retry = StoryTavernBuiltins.Group(names: StoryTavernBuiltins.resources)
        await retry.prepare(bundle: Bundle(for: NSString.self))
        #expect(retry.scripts.isEmpty)
        await retry.prepare()
        #expect(retry.scripts.count == StoryTavernBuiltins.resources.count)
        // A failed group must recover with every *complete* packaged script,
        // even if a different bundle was inspected on the first opening.
        let root = try #require(Bundle.main.resourceURL)
        for (index, name) in StoryTavernBuiltins.resources.enumerated() {
            let file = root.appendingPathComponent(name + ".js", isDirectory: false)
            let bytes = try Data(contentsOf: file)
            let decoded = try #require(String(data: bytes, encoding: .utf8), "脚本编码异常 \(name)")
            let expected = "// YueJing built-in \(name)\n" + decoded
            let identical = retry.scripts.indices.contains(index) && retry.scripts[index].source.utf8.elementsEqual(expected.utf8)
            #expect(identical, "重试后脚本缺失、顺序或内容异常 \(name)")
            // Diagnostic comparison only. Never log a path or script body.
            let named = Bundle.main.url(forResource: name, withExtension: "js")
            let legacy = named.flatMap { try? String(contentsOf: $0, encoding: .utf8) }
            print("BundledScript \(name) named=\(named != nil) fileString=\(legacy == decoded) bytes=\(bytes.count) installed=\(identical)")
        }
        let incomplete = StoryTavernBuiltins.Group(names: ["YueJingTavernCore", "missing-fixture"])
        await incomplete.prepare()
        #expect(incomplete.scripts.isEmpty)
        // A successful navigation with unavailable dependencies must not
        // pin the degraded page for the next visit to this exact block.
        let pool = StoryLiveWKWebViewPool.shared
        let sessionID = UUID()
        defer { pool.retireChatPages(sessionID: sessionID) }
        let style = StoryResolvedStyle.resolve(recipe: .standard, base: LibraryAppearance(colorScheme: .light, appAppearance: .mist))
        let key = StoryLiveWKWebViewPool.Key(sessionID: sessionID, blockID: "library-retry", htmlDigest: .init("<b>ok</b>"),
                                             tokens: .cached(for: style), interactiveBridgeEnabled: false,
                                             hearingScope: nil, accessID: nil)
        let degraded = pool.checkout(key)
        _ = pool.materialize(degraded)
        degraded.hasLoadedContent = true
        degraded.builtinsInstalled = !incomplete.scripts.isEmpty
        pool.release(degraded)
        let replaced = pool.checkout(key)
        #expect(replaced !== degraded)
        pool.release(replaced)
        let license = try #require(Bundle.main.url(forResource: "YueJingTavern-LICENSE", withExtension: "txt"))
        let legal = try String(contentsOf: license, encoding: .utf8)
        #expect(legal.contains("lodash 4.18.1") && legal.contains("fontawesome-free 6.5.2"))
        await StoryTavernBuiltins.prepare(inline: true)
        let controller = WKUserContentController()
        for _ in 0..<2 {
            let ready = StoryTavernBuiltins.install(into: controller, inline: true)
            try #require(ready)
            #expect(controller.userScripts.count == StoryTavernBuiltins.resources.count)
            #expect(controller.userScripts.allSatisfy { $0.injectionTime == .atDocumentStart && $0.isForMainFrameOnly })
            controller.removeAllUserScripts()
        }
    }

    @Test func workshopSuggestionRequiresTheSamePanelThroughDownloadAndCommit() throws {
        let owner = StoryPluginFileExport()
        var active = true
        var completed: [Bool] = []
        let url = "https://example.invalid/demo"
        try owner.presentWorkshop(suggestion: url, authorize: {
            if !active { throw StoryPluginCommandIssue.changed }
        }, completion: { completed.append($0) })
        let first = try #require(owner.workshop)
        #expect(first.suggestion == url && completed.isEmpty && owner.workshopSaved == 0)
        #expect(throws: StoryPluginCommandIssue.self) {
            try owner.presentWorkshop(suggestion: "", authorize: {}, completion: { _ in })
        }
        try first.authorize()
        active = false
        #expect(throws: StoryPluginCommandIssue.self) { try first.authorize() }
        owner.cancel()
        try owner.presentWorkshop(suggestion: "", authorize: {}, completion: { completed.append($0) })
        let second = try #require(owner.workshop)
        first.recordSave()
        first.complete(true)
        #expect(throws: StoryPluginCommandIssue.self) { try first.authorize() }
        #expect(owner.workshop?.id == second.id && owner.workshopSaved == 0 && completed == [false])
        try second.authorize()
        second.recordSave()
        second.complete(true)
        second.complete(false)
        #expect(owner.workshop == nil && completed == [false, true])
        try owner.presentWorkshop(suggestion: "", authorize: {}, completion: { completed.append($0) })
        let replacing = try #require(owner.workshop)
        replacing.recordSave()
        owner.cancel()
        replacing.complete(true)
        #expect(owner.workshopSaved == 1 && completed == [false, true, false])
    }

    @Test func webKitStartsAPackagedWorkerFromTheTrustedPageUsingOnlyItsOwnImports() async throws {
        let paths = try await exercise(Self.packageWorker)
        #expect(paths.isEmpty)
    }

    @Test func webKitActivatesAnInstalledModuleThroughTheProductionSchemeAndStartsItsRelativeWorker() async throws {
        // Read the attachment from an imported, reopened conversation.
        // Count each floor once even when both file formats are present.
        let source = try StoryChatJSONL.inspect(Data(#"""
        {"name":"Guide","is_user":false,"mes":"story","extra":{"files":[{"text":"memo","api_key":"OMIT_INLINE"}]}}
        {"name":"Player","is_user":true,"mes":"plain","extra":{"files":[]}}
        {"name":"Guide","is_user":false,"mes":"both","extra":{"file":{"text":"same"},"files":[{"text":"same"}]}}
        """#.utf8))
        #expect(source.linkedMediaCount == 2)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root)
        let session = try await store.importStoryChat(source, title: "Files")
        let reopened = try LibraryStore(root: root)
        let turns = try await reopened.storyTurns(sessionID: session.id)
        let projection = StoryTavernChatProjection.json(turns: turns, name1: source.playerName, name2: source.characterName)
        #expect(!projection.contains("OMIT_INLINE"))
        let fixture = [
            "/sample/manifest.json": #"{"name":"Synthetic","js":"dist/host/start.js","hooks":{"activate":"start"}}"#,
            "/sample/dist/host/start.js": #"export {start} from "../shared/lazy.js";"#,
            "/sample/dist/shared/lazy.js": #"""
                import{appendFileContent as addText}from"../../../../../chats.js";
                import{setFloatingPrompt as setNote}from"../../../../../authors-note.js";
                import{eventSource as bus,event_types as types}from"../../../../../script.js";
                import{getContext as live}from"../../../../../scripts/extensions.js";
                import context from "/scripts/st-context.js";
                import {default as anotherContext} from "/scripts/st-context.js";
            bus.on(types.EXTENSION_SETTINGS_LOADED,()=>{
              window.panelReady++;
              window.sharedBus=live().eventSource===bus && context().eventSource===bus && context===anotherContext && bus!==window.eventSource;
            });
            export function start() {
                    setNote();
              const floor=JSON.parse(JSON.stringify(SillyTavern.getContext().chat[0]));
              window.floorPreview=addText(floor,floor.mes);
              window.started++;
              window.entryURL=import.meta.url;
              const url=new URL("../assets/compute.js",import.meta.url);
              const worker=window.worker=new Worker(url,{type:'module'});
              window.result=new Promise((resolve,reject)=>{
                worker.onmessage=e=>resolve(e.data);
                worker.onerror=()=>reject(new Error("worker unavailable"));
                worker.postMessage(5);
              });
            }
            """#,
            "/sample/dist/assets/compute.js": "self.onmessage=e=>self.postMessage(e.data*3);"
        ]
        let plan = try await StoryTavernRemoteInstaller.prepareForOpenHost(
            from: "https://fixture.invalid/sample/manifest.json"
        ) { url in
            guard url.host == "fixture.invalid", let text = fixture[url.path] else { throw URLError(.badURL) }
            return Data(text.utf8)
        }
        let bundle = try #require(plan.first?.bundle)
        let mount = StoryTavernBundleMount(bundle)
        let entry = try #require(mount.address(bundle.entryPath))
        let manifest = try #require(bundle.manifest)
        let workers = try #require(bundle.workerPaths)
        #expect(workers == ["dist/assets/compute.js"])
        #expect(bundle.workerSources["dist/assets/compute.js"] == fixture["/sample/dist/assets/compute.js"])
        let item: [String: Any] = [
            "id": bundle.pluginID, "bundleRoot": mount.root, "moduleURL": entry,
            "manifest": try JSONSerialization.jsonObject(with: JSONEncoder().encode(manifest)),
            "digest": StoryPluginBundleStorage.pluginDigest(for: bundle.pluginID),
            "workerPaths": workers, "workerSources": bundle.workerSources
        ]
        let scenario = """
        window.started=0;
        window.panelReady=0;
        events.__yjBusMode='resident';
        context.chat=\(projection);
        const source=\(StoryTavernBrowserRuntime.payload(item));
        const host=install({automatic:false},[],[source]);
        step='load mounted entry and relative re-export';
        try {
          await host.boot(); await host.boot();
          await host.announceSettings();
          check(window.panelReady===1 && window.sharedBus,'one settings notification on the shared mounted event source');
          check(window.started===1 && receipts.filter(m=>m.event==='extension_activate').length===1,
            'single named activation from mounted package');
          check(window.entryURL===source.bundleRoot+'dist/shared/lazy.js','re-export target keeps its own package URL');
          check(await window.floorPreview==='memo\\n\\nstory','mounted imports compose actual attachment content');
          check(context.chat[0].mes==='story' && !('fileLength' in context.chat[0].extra),'original floor is unchanged');
          step='mounted module Worker reply';
          check(await window.result===15 && !receipts.some(m=>m.type==='runtimeIssue'),'mounted worker completed');
        } finally { window.worker?.terminate(); }
        """
        let paths = try await exercise(scenario, bundle: bundle)
        let expected = [bundle.entryPath, "dist/shared/lazy.js"].compactMap { path in
            mount.address(path).flatMap { URL(string: $0)?.path }
        }
        #expect(expected.count == 2 && Set(paths) == Set(expected))
    }

    private static let packageWorker = #"""
    const root='yuejing-st://bundle/worker/scripts/extensions/third-party/Test/';
    const text='// 🍂\nimport {next} from "./step.js"; self.onmessage=e=>postMessage(next(e.data));';
    const source={
      id:'packaged',name:'Test',source:'void 0',folder:'Test',bundleRoot:root,digest:'worker',
      workerPaths:['run.js'],workerSources:{'run.js':text,'step.js':'export const next=x=>x+1;'},
      workerImports:{'run.js':[{start:text.indexOf('./step.js'),length:'./step.js'.length,path:'step.js'}]}
    };
    const host=install({automatic:false},[],[source]);
    await host.boot();
    step='worker constructor';
    const worker=new Worker(new URL('run.js',root),{type:'module',name:'local-test'});
    try {
      step='worker dependency and reply';
      const reply=await new Promise((resolve,reject)=>{
        worker.onmessage=e=>resolve(e.data);
        worker.onerror=()=>reject(new Error('worker'));
        worker.postMessage(13);
      });
      check(reply===14 && !receipts.some(item=>item.kind==='worker'),'same-page Worker round trip');
    } finally { worker.terminate(); }
    """#

    private static let tasksAndCommands = #"""
    step='install and boot';
    window.starts=0;
    window.invocations=0;
    const task={id:'boot',name:'Boot',scope:'preset',autoRuns:true,presetStart:true,
                commands:'<<taskjs>>window.starts += 1;<</taskjs>>'};
    const button={id:8,set:'Menu',label:'Say',message:'/greet {{arg::target}}',
                  preferred:true,scopes:['chat'],index:0};
    const plugin={id:'sample',name:'Sample',source:[
      "registerMacro('fixture','local');",
      "registerSlashCommand('greet',async (_args,text)=>{window.invocations++;return '['+text+']';},['hello'],'Greet');"
    ].join('\n')};
    const runtime=install({automatic:true,quickReplies:[button]},[task],[plugin]);
    await Promise.all([runtime.boot(), runtime.boot()]);
    check(window.starts===1 && window.invocations===0,'single startup and no implicit command');
    step='host module imports';
    const ctx=await window.__yjImportHost('/scripts/st-context.js');
    const macros=await window.__yjImportHost('/scripts/macros.js');
    check(ctx.getContext().chat.length===0 && macros.MacrosParser.has('fixture') &&
          ctx.getContext().substituteParams('{{fixture}}')==='local','empty chat and macro lookup');
    step='command registration';
    const row=window.__yjPluginCommands().find(item=>item.name==='greet');
    check(row && row.registrationID && row.aliases.includes('hello'),'command registration');
    step='reviewed command';
    const output=await window.__yjRunPluginCommand(row.name,'"A | B"',row.registrationID);
    check(!output.isError && output.pipe==='[A | B]','quoted argument');
    step='quick reply';
    const qr=await window.quickReplyApi.executeQuickReply('Menu',8,{target:'river'});
    check(qr==='[river]' && window.invocations===2,'shared quick reply');
    step='rejected requests';
    const denied=await window.__yjRunPluginCommand(row.name,'one | /greet two',row.registrationID);
    const stale=await window.__yjRunPluginCommand(row.name,'repeat','stale');
    check(denied.isError && stale.isError && window.invocations===2,'reject pipeline and stale registration');
    """#

    private static let libraries = #"""
    step='local library installation';
    check(!window.TestBox && !window.starts,'fresh document');
    step='local module URL creation';
    const moduleURL=URL.createObjectURL(new Blob(['export const decorate = value => value + "!";'],
                                                {type:'application/javascript'}));
    try {
      const items=[
        {id:'client',manifest:{loadingOrder:-1,dependencies:['box','module']},
         source:"const api=await window.__yjImportHost('/lib.js');window.output=api.FixtureES(api.FixtureBox.wrap('book'));"},
        {id:'box',moduleURL:'yuejing-st://bundle/test/box.js',library:{name:'FixtureBox',style:'classic',symbol:'TestBox'}},
        {id:'module',moduleURL,library:{name:'FixtureES',style:'namedExport',symbol:'decorate'}},
        {id:'missing',moduleURL,library:{name:'Absent',style:'namedExport',symbol:'unknown'}},
        {id:'blocked',manifest:{dependencies:['missing']},source:'window.unexpected=true;'}
      ];
      step='library boot';
      const runtime=install({automatic:false},[],items);
      await runtime.boot();
      step='host library import';
      const api=await window.__yjImportHost('/lib.js');
      check(typeof window.TestBox?.wrap==='function' && window.TestBox.wrap('ok')==='[ok]' &&
            receipts.some(r=>r.type==='libraryLoaded' && r.pluginID==='box'),'classic package loaded');
      check(api.FixtureBox===window.TestBox && !window.FixtureBox &&
            !document.querySelector('script[src]'),'classic package and temporary script cleanup');
      check(typeof api.FixtureES==='function' && api.FixtureES('ok')==='ok!' &&
            receipts.some(r=>r.type==='libraryLoaded' && r.pluginID==='module'),'named export loaded');
      check(window.output==='[book]!' && api.default.FixtureES===api.FixtureES &&
            receipts.filter(r=>r.type==='libraryLoaded').length===2,'local ES export and dependent extension');
      check(!window.unexpected && !api.Absent && receipts.some(r=>r.pluginID==='missing' && r.kind==='library') &&
            receipts.some(r=>r.pluginID==='blocked' && r.kind==='dependency'),'missing export and dependency refusal');
      step='relative resident API on local package page';
      const status=await window.__yjServiceFetch(new URL('/api/backends/chat-completions/status',location.href),
                                                 {method:'POST'});
      check(status?.status===503 && (await status.json()).error==='offline','local status stays on the virtual bridge');
    } finally { URL.revokeObjectURL(moduleURL); }
    """#

    private static let pluginForms = #"""
    step='live settings boot';
    await window.__yjHostDOMReady;
    const container=document.getElementById('extensions_settings2');
    const store={mode:'quiet',enabled:false}, effects=[], disk=[];
    context.extensionSettings.sparrow=store;
    context.saveSettingsDebounced=()=>disk.push(JSON.stringify(context.extensionSettings));
    window.mountSynthetic=()=>{
      const panel=document.createElement('div');
      panel.className='inline-drawer';
      panel.innerHTML=[
        '<div class="inline-drawer-toggle inline-drawer-header"><b>山雀</b></div>',
        '<div class="inline-drawer-content synthetic-spacing">',
        '<fieldset><legend>阅读</legend>',
        '<div class="setting-row"><div><div class="fixture--title">跟随新消息</div><small>只影响阅读</small></div>',
        '<div><div class="switch-wrap"><input type="checkbox" class="peer sr-only" id="follow">',
        '<label for="follow"></label></div></div></div>',
        '<label>音量<input data-setting-scope="chat" id="volume" type="range" min="0" max="10" step="2" value="4" disabled></label>',
        '<label>间隔<input type="number" id="interval" min="2" max="8" step="2" value="4"></label>',
        '<label>别名<input type="text" id="nickname" value="甲" maxlength="3"></label>',
        '<label>题注<textarea readonly>原文</textarea></label>',
        '<label>方案<select id="plan"><option value="quiet">安静</option><option value="loud">热烈</option>',
        '<option value="reserved" disabled>锁定</option></select></label>',
        '<label>频道<select multiple id="bands"><option selected>一</option><option>二</option></select></label>',
        '<label>锁定<input disabled type="checkbox"></label>',
        '<label>密钥<input type="text" id="api_key" value="DO_NOT_COPY"></label>',
        '<label>密码<input type="password" value="DO_NOT_COPY"></label>',
        '<label>授权外部联网<input type="checkbox"></label>',
        '<label data-private>特别选项<input type="text" value="DO_NOT_COPY"></label>',
        '<input type="hidden" value="DO_NOT_COPY"><input type="checkbox" id="unlabelled">',
        '<label hidden id="conditional">进阶<input type="checkbox"></label></fieldset>',
        '<fieldset><legend>方位</legend><label><input type="radio" name="position" checked>左</label>',
        '<label><input type="radio" name="position">右</label></fieldset>',
        '<i class="fa-solid fa-toggle-off"></i><button id="editor">复杂编辑器</button></div>'
      ].join('');
      container.appendChild(panel);
      const box=panel.querySelector('#follow');
      box.checked=store.enabled;
      box.addEventListener('change',()=>{
        effects.push(box.checked?'start':'stop');
        panel.querySelector('#conditional').hidden=!box.checked;
        panel.querySelector('#volume').disabled=!box.checked;
        store.enabled=box.checked;
        window.SillyTavern.getContext().saveSettingsDebounced();
      });
      panel.querySelector('#plan').addEventListener('change',event=>{
        store.mode=event.target.value;
        effects.push(store.mode);
        window.SillyTavern.getContext().saveSettingsDebounced();
      });
      panel.querySelector('#editor').onclick=()=>effects.push('editor');
    };
    const theme=document.createElement('style');
    theme.textContent='.synthetic-spacing{--spacing:var(--mainFontSize)}.switch-wrap{position:relative;display:inline-block;width:calc(2 * var(--spacing));height:var(--spacing)}.peer.sr-only{position:absolute;clip:rect(0,0,0,0)}.switch-wrap label{position:absolute;inset:0}';
    document.head.appendChild(theme);
    let flushes=0;
    const runtime=install({automatic:false,flushSettingsStorage:()=>{flushes++;}},[],[
      {id:'orchard-47',name:'山雀',source:'window.mountSynthetic()'},
      {id:'second',name:'海风',source:'document.getElementById("extensions_settings2").insertAdjacentHTML("beforeend", "<section><label>旁人<input type=checkbox></label></section>")'},
      {id:'sleeping',disabled:true,source:'throw Error("disabled")'}
    ]);
    runtime.setPanelPresented(true);
    await runtime.boot();
    await window.__yjFlushDocumentReady();
    runtime.setPanelPresented(false);
    const query=async (edit,plugin='orchard-47')=>JSON.parse(await window.__yjPluginForm(JSON.stringify({plugin,edit})));
    const row=(snapshot,title)=>snapshot.rows.find(item=>item.title===title);
    const update=(control,...values)=>query({id:control.id,revision:control.revision,values});
    let snap=await query();
    check(snap.state==='ready' && snap.rows.length===9 && effects.length===0 && disk.length===0 && flushes===0,'collapsed current controls without side effects');
    check(!JSON.stringify(snap).includes('DO_NOT_COPY') && !row(snap,'旁人') && !row(snap,'授权外部联网'),'no private or foreign fields');
    const toggle=row(snap,'跟随新消息');
    check(toggle && toggle.group==='阅读' && toggle.note==='只影响阅读' && toggle.values[0]==='0','real neighbouring title');
    check(row(snap,'题注').readOnly && row(snap,'音量').disabled && row(snap,'音量').step===2 && row(snap,'音量').scope==='chat','bounds and read-only');
    check((await update(row(snap,'锁定'),'1')).result==='stale','disabled protection');
    const header=document.querySelector('.inline-drawer-toggle');
    let headers=0;header.addEventListener('click',()=>headers++);
    runtime.setPanelPresented(true);
    runtime.revealSettings('orchard-47');
    check(headers===0 && header.getAttribute('aria-expanded')==='true','original panel revealed without forwarding a click');
    header.click();await Promise.resolve();
    check(getComputedStyle(document.querySelector('.inline-drawer-content')).display==='none','original drawer can close');
    header.click();await Promise.resolve();
    const painted=document.querySelector('label[for="follow"]');
    const rect=painted.getBoundingClientRect();
    const icon=document.querySelector('.fa-toggle-off');
    check(rect.width>0 && rect.height>0 && getComputedStyle(painted,'::after').content!=='none','visible switch track and thumb');
    check(icon.getBoundingClientRect().width>0 && getComputedStyle(icon,'::before').content.includes('关'),'font-independent indicator');
    const before=getComputedStyle(painted).backgroundColor;
    runtime.setPanelPresented(false);
    snap=await update(toggle,'1');
    check(snap.result==='applied' && effects.join()==='start' && store.enabled && disk.length===1 && JSON.parse(disk[0]).sparrow.enabled && flushes>=1,'single plugin change and save');
    check(!row(snap,'音量').disabled && row(snap,'进阶') && getComputedStyle(painted).backgroundColor!==before,'dependent controls and original page agree');
    check((await update(toggle,'0')).result==='stale' && disk.length===1,'stale control cannot overwrite');
    snap=await update(row(snap,'音量'),'6.0');
    check(snap.result==='applied' && document.getElementById('volume').value==='6','slider change');
    check((await update(row(snap,'间隔'),'3')).result==='refused' && document.getElementById('interval').value==='4','invalid step rejected before events');
    snap=await update(row(snap,'间隔'),'8');
    check(row(snap,'间隔').values[0]==='8','valid number');
    check((await update(row(snap,'别名'),'甲乙丙丁')).result==='refused' &&
      document.getElementById('nickname').value==='甲','programmatic edits respect the text limit');
    snap=await update(row(snap,'别名'),'甲乙');
    check(document.getElementById('nickname').value==='甲乙','text update');
    check((await update(row(snap,'方案'),'2')).result==='refused' && store.mode==='quiet','disabled option');
    snap=await update(row(snap,'方案'),'1');
    check(store.mode==='loud' && effects.join()==='start,loud' && disk.length===2,'real plugin value from opaque index');
    snap=await update(row(snap,'频道'),'0','1');
    check(document.getElementById('bands').selectedOptions.length===2,'multiple choice');
    snap=await update(row(snap,'方位'),'1');
    check(document.getElementsByName('position')[1].checked && row(snap,'方位').values[0]==='1','radio group');
    runtime.stopSettings();
    runtime.setPanelPresented(true);
    painted.click();
    await Promise.resolve();
    await Promise.resolve();
    runtime.setPanelPresented(false);
    snap=await query();
    check(row(snap,'跟随新消息').values[0]==='0' && !row(snap,'进阶') && disk.length===3 && effects.join()==='start,loud,stop','original to native synchronisation');
    const old=row(snap,'别名'),oldNode=document.getElementById('nickname');
    oldNode.replaceWith(oldNode.cloneNode(true));
    check((await update(old,'无效')).result==='stale','even an identical replacement invalidates the ticket');
    document.getElementById('editor').click();
    check(effects.at(-1)==='editor' && !row(snap,'复杂编辑器'),'custom editor stays original');
    check((await query(null,'sleeping')).state==='unavailable' && (await query(null,'second')).rows.length===1,'separate owners and disabled extension');
    runtime.stopSettings();
    check(!receipts.some(item=>item.type==='runtimeIssue') && calls===0,'no new native calls');
    """#

    private static let restoredForms = #"""
    step='fresh settings document';
    await window.__yjHostDOMReady;
    context.extensionSettings=window.__testPreferences;
    const origin=context.extensionSettings.sparrow;
    let writes=0;
    context.saveSettingsDebounced=()=>{writes++;};
    window.mountReopened=()=>{
      const root=document.createElement('section');
      root.id='orchard-47';
      root.innerHTML='<label>跟随新消息<input type="checkbox"></label><label>方案<select><option value="quiet">安静</option><option value="loud">热烈</option></select></label>';
      root.querySelector('input').checked=origin.enabled;
      root.querySelector('select').value=origin.mode;
      document.getElementById('extensions_settings2').appendChild(root);
    };
    const runtime=install({automatic:false,flushSettingsStorage:()=>{writes++;}},[],[
      {id:'orchard-47',name:'山雀',source:'window.mountReopened()'}
    ]);
    await runtime.boot();
    runtime.setPanelPresented(true);
    const restored=JSON.parse(await window.__yjPluginForm(JSON.stringify({plugin:'orchard-47'})));
    check(origin.mode==='loud' && typeof origin.enabled==='boolean','saved non-default selection');
    check(restored.rows.length===2 && restored.rows[0].values[0]===(origin.enabled?'1':'0') &&
      restored.rows[1].values[0]==='1' && writes===0 && calls===0,'new page reads both settings without a write');
    runtime.stopSettings();
    """#

    private static let declaredForms = #"""
    step='late panels and declarations';
    await window.__yjHostDOMReady;
    const runtime=install({automatic:false},[],[
      {id:'ridge',name:'Mountain Rain',folder:'rain-drops',source:'window.ridgeLoaded=true;',
       manifest:{settingsFields:[{id:'paper',label:'纸张',group:'外观',readOnly:true,scope:'preset'},
                                 {id:'concealed',hidden:true},{id:'unused',label:'无控件'}]}},
      {id:'valley',name:'Orchid',source:'window.valleyLoaded=true;'}
    ]);
    runtime.setPanelPresented(true);
    await runtime.boot();
    const query=edit=>runtime.pluginSettings({plugin:'ridge',edit});
    check((await query()).state==='missing','unmounted form');
    const root=document.createElement('section');
    root.id='rain_drops_settings';
    root.innerHTML='<label>延时出现<input type="checkbox" id="later"></label><section style="display:none"><label>未显示<input type="checkbox"></label></section>';
    const box=root.querySelector('input');
    let clicks=0;
    box.addEventListener('click',e=>{clicks++;e.preventDefault();});
    document.getElementById('extensions_settings2').appendChild(root);
    await new Promise(resolve=>setTimeout(resolve,120));
    check(receipts.some(event=>event.type==='pluginSettingsChanged'),'observes a delayed mount');
    let snap=await query();
    check(snap.rows.length===1 && snap.rows[0].title==='延时出现','alias match and condition');
    const edit=(control,...values)=>query({id:control.id,revision:control.revision,values});
    snap=await edit(snap.rows[0],'1');
    check(snap.result==='refused' && !box.checked && clicks===1 && snap.rows[0].values[0]==='0','cancelled click read back without replay');
    let writes=0;
    const option={id:'shade',type:'select',label:'纸张',group:'外观',value:'cream',requiresReload:true,
      options:[{label:'米黄',value:'cream'},{label:'蓝灰',value:'mist'}],
      async onChange(value){writes++;await Promise.resolve();this.value=value;}};
    const veto={id:'autumn',label:'秋天',type:'toggle',value:false,onChange(){throw new Error('not saved');}};
    const config=window.SillyTavern.getContext().registerExtensionSettings('rain-drops',{fields:[
      {id:'later',label:'风声',description:'天气',group:'环境'},option,veto,
      {id:'token',type:'text',label:'保留',value:'NEVER_EXPOSE',onChange(){}}
    ]});
    snap=await query();
    check(snap.rows.length===3 && snap.rows[0].title==='风声' && snap.rows[0].note==='天气' && !JSON.stringify(snap).includes('NEVER_EXPOSE'),'declarations and safe metadata');
    snap=await edit(snap.rows[1],'1');
    check(snap.result==='applied' && option.value==='mist' && writes===1 && snap.rows[1].reload,'await declared update once');
    snap=await edit(snap.rows[2],'1');
    check(snap.result==='refused' && snap.rows[2].values[0]==='0','declared failure and old state');
    option.disabled=true;config.refresh();
    check((await edit(snap.rows[1],'0')).result==='stale' && writes===1,'late disabled change');
    config.remove();
    check((await query()).rows.length===1,'declaration removed');
    root.insertAdjacentHTML('beforeend','<input type="text" id="paper" value="蓝"><label>跳过<input id="concealed" type="text" value="EXCLUDED"></label>');
    snap=await query();
    check(snap.rows.length===2 && snap.rows[1].title==='纸张' && snap.rows[1].readOnly &&
      snap.rows[1].scope==='preset' && !JSON.stringify(snap).includes('EXCLUDED'),'manifest hints pair only with real public fields');
    root.querySelector('#paper').remove();
    const custom=document.createElement('button');
    custom.type='button';custom.setAttribute('role','switch');custom.setAttribute('aria-checked','false');
    custom.textContent='无边模式';custom.onclick=()=>custom.setAttribute('aria-checked','true');
    root.appendChild(custom);
    snap=await query();
    check(snap.rows[1].title==='无边模式' && snap.rows[1].kind==='toggle','explicit accessible control');
    snap=await edit(snap.rows[1],'1');
    check(snap.result==='applied' && custom.getAttribute('aria-checked')==='true','native to original ARIA switch');
    const other=document.createElement('section');
    other.dataset.pluginId='valley';
    other.innerHTML='<label>别的扩展<input type="checkbox"></label>';
    document.getElementById('extensions_settings2').appendChild(other);
    await new Promise(resolve=>setTimeout(resolve,100));
    snap=await query();
    const unchanged=receipts.length;
    other.className='new-log';
    other.querySelector('input').click();
    await new Promise(resolve=>setTimeout(resolve,100));
    check(unchanged===receipts.length && snap.rows.length===2,'other panel activity stays outside this observer');
    runtime.stopSettings();
    const count=receipts.length;
    root.appendChild(document.createElement('section'));
    await new Promise(resolve=>setTimeout(resolve,100));
    check(count===receipts.length && calls===0,'no idle observation after leaving');
    """#

    private static let cachedHelper = #"""
    step='mount helper';
    await window.__yjHostDOMReady;
    events.__yjBusMode='resident';
    const runtime=install({automatic:false},[],[]);
    await runtime.boot();
    window.hits=0;
    const src="const own=window.frameElement; eventOn('action',()=>parent.hits++);parent.previous=eventOn;";
    const item={id:'installed',scope:'preset',commands:src,helper:{id:'frameunit'}};
    const emit=()=>events.emit('action');
    const hide=(target,persisted)=>{
      const event=new Event('pagehide');
      Object.defineProperty(event,'persisted',{value:persisted});
      target.dispatchEvent(event);
    };
    const child=()=>document.querySelector('iframe[name="script-frameunit"]');
    await runtime.execute(item,src);
    const original=child(),register=window.previous;
    await emit();
    check(original && window.hits===1,'first invocation');
    step='cache then restore';
    hide(original.contentWindow,true);
    hide(window,true);
    await emit();
    check(child()===original && window.hits===2,'cache keeps the same active frame');
    step='run again then dispose';
    await runtime.execute(item,src);
    register('action',()=>window.hits++);
    await emit();
    check(!original.isConnected && child() && window.hits===3,'only the replacement responds');
    hide(window,false);
    window.previous('action',()=>window.hits++);
    await emit();
    check(!child() && window.hits===3,'retired frames cannot register again');
    """#

    private static let authorPanelNavigation = #"""
    step='author shortcuts';
    await window.__yjHostDOMReady;
    const destinations=[], actions=[], boots=[];
    const make=(parent,id,caption='')=>{
      const node=document.createElement(caption?'button':'div');
      node.id=id;node.textContent=caption;
      if(caption)node.onclick=()=>actions.push(id);
      node.scrollIntoView=()=>destinations.push(id);
      parent.append(node);
      return node;
    };
    const menu=make(document.body,'extensionsMenu');
    const bar=make(document.body,'xb-script-buttons-bar');
    const settings=document.getElementById('extensions_settings2');
    const anonymous=make(menu,'anonymous','工具');
    const shared=make(bar,'shared','命令');
    window.mountPanel=id=>{
      boots.push(id);
      make(settings,id+'-prefs','选项').dataset.pluginId=id;
      if(id==='north')make(menu,'north-tool','工具');
    };
    const runtime=install({},[],[
      {id:'north',name:'同名',source:"window.mountPanel('north')"},
      {id:'south',name:'同名',source:"window.mountPanel('south')"}
    ]);
    await runtime.boot();
    runtime.setPanelPresented(true);
    const late=make(document.body,'floating','工具');
    late.dataset.pluginId='south';
    const jump=(id,section,target)=>{
      const count=destinations.length;
      check(runtime.revealSettings(id,section)===true && destinations.length===count+1 &&
        destinations.at(-1)===target,'only locate '+target);
    };
    jump('north','author','north-tool');
    jump('south','author','floating');
    late.hidden=true;
    jump('south','author','south-prefs');
    jump('north','settings','north-prefs');
    jump(null,'tools','anonymous');
    jump(null,'buttons','shared');
    shared.remove();
    check(!runtime.revealSettings(null,'buttons') && !runtime.revealSettings('gone','author'),'removed entries stay absent');
    runtime.setPanelPresented(false);runtime.setPanelPresented(true);
    jump(null,'tools','anonymous');
    check(!actions.length && boots.length===2 && new Set(boots).size===2,'no clicks or repeated startup');
    anonymous.click();
    jump(null,'tools','anonymous');
    check(actions.join()==='anonymous' && calls===0,'one explicit press');
    """#

    private static let changingPrivacy = #"""
    step='mount public controls';
    await window.__yjHostDOMReady;
    const root=document.createElement('section');
    window.mountPublic=()=>{
      root.id='orchard-47';
      root.innerHTML='<label>附言<input id="memo" value="morning"></label><label>旁注<input></label>'+
        '<label>章节<select><optgroup label="季节"><option>春</option><option>夏</option></optgroup></select></label>';
      document.getElementById('extensions_settings2').appendChild(root);
    };
    const runtime=install({automatic:false,flushSettingsStorage:()=>{}},[],[{id:'orchard-47',source:[
      'if(window!==self || window!==top || window!==document.defaultView) throw Error("not the panel document");',
      'window.SillyTavern.showPanel=window.mountPublic;',
      'window.SillyTavern.showPanel();'
    ].join('\n')}]);
    await runtime.boot();await window.__yjFlushDocumentReady();
    check(window.SillyTavern.showPanel===window.mountPublic,'a standalone extension can publish its panel helper');
    const query=async edit=>JSON.parse(await window.__yjPluginForm(JSON.stringify({plugin:'orchard-47',edit})));
    const input=root.querySelector('#memo'), initial=await query(), other=initial.rows[1];
    check(initial.rows.length===3 && other.title==='旁注','start with public fields');
    let edits=0;
    root.addEventListener('input',()=>edits++);
    const update=async change=>{
      const notices=()=>receipts.filter(m=>m.type==='pluginSettingsChanged').length;
      const before=notices(),start=performance.now();
      change();
      while(notices()===before && performance.now()-start<1500)await new Promise(resolve=>setTimeout(resolve,20));
      check(notices()>before,step+' notifies without a click or manual refresh');
      return query();
    };
    for(const [node,key,value] of [
      [input.parentElement,'inert',''],[root,'data-sensitive',''],[input,'data-private',''],
      [input.parentElement,'data-native-settings','off'],[input.parentElement,'contenteditable',''],
      [input,'type','password'],[input,'autocomplete','current-password']
    ]) {
      step='observe '+key;
      const original=(await query()).rows[0];
      const off=await update(()=>node.setAttribute(key,value));
      check(!off.rows.some(row=>row.id===original.id) && !JSON.stringify(off).includes('morning'),'remove '+key);
      const on=await update(()=>node.removeAttribute(key));
      const late=await query({id:original.id,revision:original.revision,values:['outdated']});
      check(on.rows[0]?.values[0]==='morning' && late.result==='stale' && edits===0,'reject recovered '+key);
    }
    const select=root.querySelector('optgroup');
    const restricted=await update(()=>select.setAttribute('data-private',''));
    check(restricted.rows.length===2 && !JSON.stringify(restricted).includes('夏'),'protect grouped choices');
    const fresh=await update(()=>select.removeAttribute('data-private'));
    const memo=fresh.rows[0];
    input.type='password';input.type='text';
    const late=await query({id:memo.id,revision:memo.revision,values:['stale']});
    check(late.result==='stale' && late.rows[0].values[0]==='morning' && edits===0,'rapid transition before refresh');
    input.type='text';root.id='orchard-47';
    const same=await query();
    check(same.rows[0].id===late.rows[0].id && same.rows[0].revision===late.rows[0].revision,'unchanged rendering keeps drafts');
    const kept=await query({id:fresh.rows[1].id,revision:fresh.rows[1].revision,values:['current']});
    check(kept.result==='applied' && edits===1,'fresh neighbouring field stays usable');
    root.dataset.pluginId='elsewhere';delete root.dataset.pluginId;
    const previous=same.rows[0];
    const moved=await query({id:previous.id,revision:previous.revision,values:['outdated']});
    check(moved.result==='stale' && edits===1 && input.value==='morning','a change of panel owner retires previous edits');
    step='borrow the document for the original panel';
    const returned=moved.rows[0];
    runtime.pauseSettings();
    runtime.setPanelPresented(true);
    runtime.revealSettings('orchard-47');
    runtime.setPanelPresented(false);
    const unchanged=(await query()).rows[0];
    check(unchanged.id===returned.id && unchanged.revision===returned.revision && edits===1,'unchanged control keeps its draft');
    const previousEdit={id:returned.id,revision:returned.revision,values:['outdated']};
    runtime.pauseSettings();
    input.setAttribute('data-private','');input.removeAttribute('data-private');
    const privateAgain=await query(previousEdit);
    check(privateAgain.result==='stale' && edits===1 && input.value==='morning','privacy round trip while paused retires the draft');
    const last=privateAgain.rows[0];
    root.dataset.pluginId='elsewhere';delete root.dataset.pluginId;
    runtime.pauseSettings();
    const reassigned=await query({id:last.id,revision:last.revision,values:['late']});
    check(reassigned.result==='stale' && edits===1,'pending owner mutations are drained before detaching');
    const final=reassigned.rows[0];
    runtime.stopSettings();
    const closed=await query({id:final.id,revision:final.revision,values:['late']});
    check(closed.result==='stale' && edits===1 && input.value==='morning','closing the panel ends the prior edit');
    """#

    private static let tabbedForms = #"""
    step='read mounted, inactive and lazy pages';
    await window.__yjHostDOMReady;
    let switches=0, edits=0;
    const root=document.createElement('section');
    window.mountTabs=()=>{
      root.id='orchard-47';
      root.innerHTML=[
        '<div><div class="cursor-pointer">书页</div><div class="cursor-pointer">书签</div><div class="cursor-pointer">手札</div></div>',
        '<div>有更新</div><div id="panes">',
        '<div><label>折角<input type=checkbox></label></div>',
        '<div><label>标记<input id="mark" type=checkbox></label><label hidden>不要读取<input></label>',
        '<label style="display:none">作者折叠<input></label><label>颜色<input disabled></label></div>',
        '<div><label>抄录<input></label><label data-private>内部<input></label></div></div>',
        '<div role="tablist"><button role="tab" aria-selected="true" aria-controls="morning">朝</button>',
        '<button role="tab" aria-selected="false" aria-controls="dusk">夕</button>',
        '<button role="tab" aria-controls="frost">霜</button></div>',
        '<div id="morning" role="tabpanel"><label>晨曦<input></label></div>',
        '<div id="dusk" role="tabpanel" hidden aria-hidden="true"><label>夕照<input></label>',
        '<div aria-hidden="true"><label>不可见<input></label></div><label>密钥<input></label></div>',
        '<div hidden role="tabpanel"><label>无关<input></label></div>',
        '<label>通用<input></label>'].join('');
      const marker=Symbol('_vsh'), panes=Array.from(root.querySelector('#panes').children);
      const choose=index=>panes.forEach((node,i)=>{node[marker]=i!==index;node.style.display=i===index?'':'none';});
      choose(0);
      root.querySelectorAll('.cursor-pointer').forEach((t,i)=>t.onclick=()=>{switches++;choose(i);});
      root.querySelector('#mark').onchange=()=>{edits++;panes[1].querySelector('[disabled]')?.removeAttribute('disabled');};
      root.querySelector('[aria-controls="frost"]').onclick=()=>{
        switches++;
        root.insertAdjacentHTML('beforeend','<div id="frost" role="tabpanel"><label>晨霜<input></label></div>');
      };
      document.getElementById('extensions_settings2').appendChild(root);
    };
    const runtime=install({automatic:false,flushSettingsStorage:()=>{}},[],[{id:'orchard-47',name:'枫叶',source:'window.mountTabs()'}]);
    await runtime.boot();await window.__yjFlushDocumentReady();
    const query=async edit=>JSON.parse(await window.__yjPluginForm(JSON.stringify({plugin:'orchard-47',edit})));
    let snap=await query();
    const row=title=>snap.rows.find(r=>r.title===title);
    const page=title=>snap.tabs.find(t=>t.title===title);
    check(snap.tabs?.length===6 && snap.rows.map(r=>r.title).join()==='折角,标记,颜色,抄录,晨曦,夕照,通用','all and only mounted settings');
    check(!row('通用').tab && row('夕照').tab===page('夕').id && page('书页').selected && !page('书签').selected &&
      row('颜色').disabled && !row('晨霜') && switches===0 && edits===0,'no implicit actions, privacy and dependencies');
    const mark=row('标记'), edit={id:mark.id,revision:mark.revision,values:['1']};
    snap=await query(edit);
    check(snap.result==='applied' && !row('颜色').disabled && switches===0 && edits===1,'one explicit edit on a mounted inactive page');
    root.querySelectorAll('.cursor-pointer')[1].click();
    snap=await query(edit);
    check(snap.result==='stale' && page('书签').selected && row('标记').values[0]==='1' && edits===1,'original tab sees the edit, stale retry refused');
    root.querySelector('[aria-controls="frost"]').click();
    snap=await query();
    check(row('晨霜').tab===page('霜').id && switches===2,'lazy mounting only on explicit original action');
    const strip=root.querySelector('[role="tablist"]'), next=strip.nextElementSibling, frost=page('霜').id;
    check(snap.tabs.map(t=>t.title).join()==='书页,书签,手札,朝,夕,霜','mixed tabs in document order');
    root.prepend(strip);
    snap=await query();
    check(snap.tabs.map(t=>t.title).join()==='朝,夕,霜,书页,书签,手札' && row('晨霜').tab===frost &&
          switches===2 && edits===1,'moving a strip preserves links and does not click anything');
    root.insertBefore(strip,next);
    """#

    private static let interleavedForms = #"""
    step='interleaved settings';
    await window.__yjHostDOMReady;
    const area=document.getElementById('extensions_settings2');
    const add=html=>{const root=document.createElement('section');root.innerHTML=html;area.appendChild(root);return root;};
    let release,delayed,clicks=0;
    const gate=new Promise(resolve=>release=resolve);
    window.mountA=()=>{delayed=gate.then(()=>{
      window.lateRoot=add('<label>迟到的设置<input type="checkbox"></label>');
      window.lateRoot.querySelector('input').onclick=()=>clicks++;
      add('<label>有归属的设置<input type="checkbox"></label>').dataset.pluginId='east';
    });};
    window.mountB=async()=>{
      add('<label>同步控件<input type="checkbox"></label>');
      release();await delayed;
      const row=add('<fieldset><legend>场次</legend>'+
        '<label>日<input id="day" type="radio" name="scene" checked></label>'+
        '<label>夜<input id="night" type="radio" name="scene"></label>'+
        '<label>雾<input id="mist" type="radio" name="scene"></label>'+
        '<label>不得显示<input id="cloudyScene" type="radio" name="scene"></label>'+
        '<label>雨<input id="rain" type="radio" name="scene"></label></fieldset>');
      row.dataset.extension='west';
      row.addEventListener('click',()=>clicks++);
    };
    const runtime=install({automatic:false},[],[
      {id:'east',name:'Dawn',source:'window.mountA();'},
      {id:'west',name:'Dusk',source:'await window.mountB();',manifest:{settingsFields:[
        {id:'night',readOnly:true},{id:'cloudyScene',hidden:true}]}}
    ]);
    runtime.setPanelPresented(true);
    await runtime.boot();
    const get=(plugin,edit)=>runtime.pluginSettings({plugin,edit});
    const east=await get('east'), west=await get('west');
    check(east.rows.length===1 && east.rows[0].title==='有归属的设置','named delayed root retains explicit owner');
    check(west.rows.some(r=>r.title==='同步控件') && !west.rows.some(r=>r.title==='迟到的设置'),
      'no timing-based ownership across an await');
    const mist={id:'mist',disabled:true};
    const metadata=window.SillyTavern.getContext().registerExtensionSettings('west',{fields:[mist]});
    const scan=async()=> (await get('west')).rows.find(r=>r.title==='场次');
    const apply=(field,i)=>get('west',{id:field.id,revision:field.revision,values:[String(i)]});
    let row=await scan();
    check(!!row,'visible radio group');
    check(row.options.map(o=>o.title).join()==='日,夜,雾,雨' && row.options[1].disabled &&
      row.options[2].disabled && !row.options[3].disabled,'radio hints, live restrictions and hidden choices');
    for(const i of [1,2,4])check((await apply(row,i)).result==='refused' && clicks===0,'locked radio cannot be clicked');
    mist.disabled=false;metadata.refresh();
    check((await apply(row,2)).result==='stale' && clicks===0,'changed restriction invalidates a prior edit');
    row=await scan();
    check((await apply(row,3)).result==='applied' && clicks===1 && document.getElementById('rain').checked,
      'indices map to the visible original, one click only');
    const beforeChange=await scan();
    document.getElementById('cloudyScene').checked=true;
    check(!await scan() && (await apply(beforeChange,0)).result==='stale' && clicks===1 &&
      document.getElementById('cloudyScene').checked,'never clear a hidden selection via a visible sibling');
    document.getElementById('night').checked=true;
    const locked=await scan();
    check(locked.readOnly && (await apply(locked,0)).result==='stale' && clicks===1 &&
      document.getElementById('night').checked,'a selected read-only option cannot be cleared via another option');
    document.getElementById('day').checked=true;
    check(!(await scan()).readOnly,'author unlocking the selection restores the group');
    const claim=window.SillyTavern.getContext().registerExtensionSettings('east',{root:window.lateRoot,fields:[]});
    const owned=(await get('east')).rows.find(r=>r.title==='迟到的设置');
    check(owned && !(await get('west')).rows.some(r=>r.title===owned.title),'an explicit root can resolve ambiguity');
    claim.remove();
    check((await get('east',{id:owned.id,revision:owned.revision,values:['1']})).result==='stale' && clicks===1,
      'removed root declaration cannot be replayed');
    runtime.stopSettings();
    check(calls===0 && !receipts.some(item=>item.type==='runtimeIssue'),'no model or installation side effects');
    """#

    private static let panels = #"""
    step='mount panel runtime';
    const runtime=install({automatic:false},[],[]);
    const $=window.jQuery;
    let prepared=false,hits=0;
    $(function(api){prepared=api===$ && document.readyState!=='loading';});
    await window.__yjHostDOMReady;
    await runtime.boot();
    await window.__yjFlushDocumentReady();
    check(prepared,'document ready');
    $('<button>',{class:'action',text:'inspect'}).appendTo('#extensions_settings2');
    const holder=$('#extensions_settings2');
    holder.on('click.test','.action',function(e){if(e.currentTarget===this)hits++;});
    holder.find('.action').trigger('click.test');
    holder.off('.test');
    holder.find('.action').trigger('click');
    check(hits===1,'delegated event and namespace cleanup');
    const player={turn_id:'a',name:'Player',is_user:true,mes:'<b>text</b>',message_id:0};
    const actor={turn_id:'a',name:'Speaker',is_user:false,mes:'account',message_id:1,is_hearing_projection:true};
    window.__yjReplaceChat([player,actor]);
    check($('#chat > .mes').length===2 && $('.mes[is_user="true"] .mes_text').text()==='<b>text</b>' &&
          !document.querySelector('.mes_text b') && $('.mes[mesid="1"] .avatar img').attr('alt')==='Speaker',
          'projected text stays inert and uses both sides of a turn');
    const text=$('#chat .mes_text').last().get(0);
    $('<button>',{class:'extra',text:'local'}).appendTo('.mes[mesid="1"] .mes_buttons');
    await Promise.resolve();
    check(text.hidden && !document.getElementById('yj-message-tools').hidden &&
          $('.mes[data-yj-selected] .extra').length===1,'message buttons without visible history');
    window.__yjReplaceChat([{...player,mes:'edit'},actor]);
    check($('#chat .mes_text').last().get(0)===text && $('.extra').length===1,'retain unchanged controls');
    window.__yjReplaceChat([{...player,mes:'edit'}, {is_system:true,mes:'not in scope'}]);
    check(!text.isConnected && text.textContent==='' && $('.extra').length===0 &&
          $('#chat .mes_text').text()==='edit' && document.getElementById('yj-message-tools').hidden,
          'remove hidden rows and stale controls');
    """#
}
