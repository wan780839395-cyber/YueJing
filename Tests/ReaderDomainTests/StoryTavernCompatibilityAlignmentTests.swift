import Foundation
import Testing
@testable import ReaderDomain

struct StoryTavernCompatibilityAlignmentTests {
    private let config = StoryModelConfiguration(
        endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!,
        model: "fixture"
    )

    @Test func presetScheduledTasksParseExecuteAndSyncVariablesAndWorldBook() async throws {
        let menuFixture = #"""
        {"prompts":[{"identifier":"voice","content":"<<<|catgodml|radio:声线:冷静>>>Keep it brief.<<<|catgodml|registerThinkingStep:private-step>>>"},{"identifier":"chatHistory","marker":true}],
        "prompt_order":[{"character_id":100000,"order":[{"identifier":"voice","enabled":true},{"identifier":"chatHistory","enabled":true}]},{"character_id":42,"order":[{"identifier":"chatHistory","enabled":true}]}],
        "extensions":{"tavern_helper":{"scripts":[{"id":"literal","enabled":true,"content":"eventOn('generation_started', () => { TavernHelper.setVar('mode','ready'); TavernHelper.injectPrompts([{id:'one',content:'Native note'}]); }); eventOn('message_received', function(){setVar('seen','yes');});"}]}}}
        """#
        let menu = try StoryPresetParser.parse(Data(menuFixture.utf8), fallbackName: "Menu")
        let voice = try #require(menu.entries.first)
        #expect(voice.menuGroup == "声线" && voice.menuLabel == "冷静" && voice.isRadioMenu)
        let sessionFixture = StorySession(id: UUID(), bookID: "b", versionID: "v", bookTitle: "B", roleKind: .original, roleName: "R", premise: "", opening: "Start", presetID: nil, createdAt: Date())
        let preview = try StoryGenerationBuilder.prepare(session: sessionFixture, turns: [], preset: menu, action: "Go", configuration: config)
        var formatPreset = menu
        formatPreset.chatFormat = .init(assistantPrefill: "Prefill", chatSquash: .init(separator: "|", prefix: "<", suffix: ">"))
        var settings = StoryTavernConfiguration(); settings.illustrationMode = .off
        let ruling = StoryFateDiceRoller.fusedResult(situationScore: 46, luck: 0, mode: .aiRealismOnly, attribute: .body, opposition: .even, profile: nil)
        let ruled = try StoryGenerationBuilder.prepare(session: sessionFixture, turns: [], preset: formatPreset, action: "Go", configuration: config, tavern: settings, diceRuling: ruling)
        let note = try #require(ruled.messages.firstIndex { $0.content.contains(ruling.ruling) })
        #expect(ruled.messages[note].content.hasPrefix("<") && ruled.messages[note].content.hasSuffix(">"))
        #expect(ruled.messages[note + 1].content == "Go" && ruled.messages.last == .init(role: "assistant", content: "Prefill"))
        #expect(ruling.ruling.contains("完全服从当前预设") && ruling.ruling.contains("代价须改变局面"))
        #expect(preview.messages.contains(.init(role: "system", content: "Keep it brief.")) && !preview.messages.contains { $0.content.contains("catgodml") })
        #expect(preview.messages.contains(.init(role: "system", content: "Native note")))
        var attempt = preview.pluginAttempt; attempt.afterModelReply("reply")
        #expect(attempt.context.pendingVariables == ["mode":"ready", "seen":"yes"])
        var inert = try #require(menu.scheduledTasks.first); inert.commands = "<<taskjs>>document.body.append('x')<</taskjs>>"
        #expect(StoryTavernPluginMapper.presetHook(inert) == nil)
        let json = #"""
        {"prompts":[{"identifier":"main","role":"system","content":"Context: {{xbgetvar::EngineMain.summary}}"},
                    {"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"main","enabled":true},{"identifier":"chatHistory","enabled":true}],
           "xiaobai_ext":{"scheduledTasks":[{"id":"t1","name":"EngineMain","interval":3,"commands":"/echo test",
             "x":{"LittleWhiteBox":{
               "tpl":{"specialIndex":1,"historyDepth":1,"includeWorldInfo":true},
               "tplRaw":{"scaffold":[{"role":"system","text":"Previously: {{xbgetvar::EngineMain.summary}}"}]},
               "userPref":{"enabled":true,"role":"user","before":"begin","text":"for {{user}}","after":"end","insertAt":2},
               "clean":{"anchors":["HIDDEN"],"blockTags":["note"],"stripComments":true},
               "archiveCall":{"enabled":true,"autoSync":true,"entries":{"summary":{"enabled":true,"order":42},"style_guide":{"enabled":false}}}
             }}}]}}],
         "extensions":{"LittleWhiteBox":{"scheduledTasks":[{"id":"t1","name":"duplicate"}]},
                       "xiaobai_ext":{"scheduledTasks":[{"name":"manual"}]},
                       "tavern_helper":{"scripts":[
                         {"id":"t1","content":"duplicate();"},
                         {"name":"Menu","button":{"enabled":true},"content":"void 0;"},
                         {"id":"paused","enabled":false,"content":"<<taskjs>>\nvoid 1;\n<</taskjs>>"},
                         {"id":"empty","content":""}]}}}
        """#
        let parsed = try StoryPresetParser.parse(Data(json.utf8), fallbackName: "Fixture")
        #expect(parsed.scheduledTasks.map(\.id) == ["t1", "manual", "tavern-helper-Menu", "paused"])
        let menuTask = try #require(parsed.scheduledTasks.first { $0.name == "Menu" })
        #expect(menuTask.commands == "<<taskjs>>\nvoid 0;\n<</taskjs>>")
        #expect(menuTask.autoEnabled && !menuTask.disabled && menuTask.buttonActivated)
        #expect(menuTask.triggerTiming == "chat_changed" && menuTask.interval == 1 && menuTask.floorType == "all" && menuTask.scaffold.isEmpty)
        let paused = try #require(parsed.scheduledTasks.first { $0.name == "paused" })
        #expect(paused.commands == "<<taskjs>>\nvoid 1;\n<</taskjs>>")
        #expect(paused.disabled && !paused.autoEnabled && !paused.buttonActivated)

        for markup in ["<options>1. 推门\n2. 敲门</options>", "<choices class='actions'>1. 推门<br>2. 敲门</choices>"] {
            let block = StoryActionSuggestions.extractSmallBlock(from: "门前。" + markup + "夜深了。")
            #expect(block.choices == ["推门", "敲门"])
            #expect(block.prose == "门前。夜深了。")
        }
        let task = try #require(parsed.scheduledTasks.first)
        #expect(task.autoEnabled && task.floorType == "all" && task.triggerTiming == "after_ai")
        #expect(task.commands == "/echo test" && task.interval == 3)
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let url = f.root.appendingPathComponent("tasks.json")
        try Data(json.utf8).write(to: url)
        var edited = try await f.service.importStoryPreset(from: url)
        #expect(edited.scheduledTasks == parsed.scheduledTasks)
        #expect(task.assignedProfileID == nil)
        let profileID = UUID()
        edited.scheduledTasks[0].assignedProfileID = profileID
        edited.scheduledTasks[0].interval = 1
        _ = try await f.service.updateStoryPresetVersion(edited)
        let reopened = try LibraryStore(root: f.managed)
        let stored = try await reopened.storyPreset(id: edited.summary.id)
        #expect(stored.scheduledTasks == edited.scheduledTasks)
        #expect(stored.scheduledTasks.first?.assignedProfileID == profileID)

        // Above we checked persistence of an arbitrary profile UUID. It is not
        // a model in the test vault. Select the injected default and opt in locally.
        var authorized = stored
        authorized.scheduledTasks[0].assignedProfileID = nil
        authorized.scheduledTasks[0].automaticModelCallsAllowed = true
        _ = try await f.service.updateStoryPresetVersion(authorized)
        let session = try await f.service.startStory(book: book, roleKind: .original, roleName: "Player", premise: "", presetID: stored.summary.id)
        try await f.service.importStoryVariables(.init(sessionID: session.id, values: ["keep": "yes", "EngineMain.summary": "seed"]))
        try await f.service.saveStoryWorldBookEntry(.init(sessionID: session.id, content: "Local setting"))
        let draft = try await f.service.prepareStoryGeneration(session: session, expectedCount: 0, action: "Explore", configuration: config)
        struct Wire: Decodable { let messages: [StoryModelMessage] }
        _ = try await f.service.runConfirmedStoryGeneration(draft, analysisCompletion: { _, body in
            let messages = try JSONDecoder().decode(Wire.self, from: body).messages
            try #require(messages.count == 3)
            #expect(messages[0] == .init(role: "system", content: "Previously: seed"))
            #expect(messages[1].content.contains("Local setting") && messages[1].content.contains("Player: Explore"))
            #expect(messages[1].content.contains("Found a map") && !messages[1].content.contains("HIDDEN") && !messages[1].content.contains("secret"))
            #expect(messages[2] == .init(role: "user", content: "begin\nfor Player\nend"))
            return "[summary] A map [/summary][style_guide]short[/style_guide]"
        }) { _, _ in "Found a mapHIDDEN<note>secret</note><!--secret-->" }
        let variables = try await f.service.exportStoryVariables(sessionID: session.id).values
        #expect(variables["keep"] == "yes" && variables["EngineMain.summary"] == "A map" && variables["EngineMain.style_guide"] == "short")
        let next = try await f.service.prepareStoryGeneration(session: session, expectedCount: 1, action: "Continue", configuration: config)
        #expect(next.messages.contains { $0.content.contains("Context: A map") })
        let manual = StoryModelTransport(configuration: config) { _, _ in "[summary]Updated[/summary]" }
        let updates = try await f.service.runStoryPresetScheduledTask(sessionID: session.id, taskID: task.name, transport: manual)
        #expect(updates == ["EngineMain.summary": "Updated"])
        let archive = try await f.service.storyWorldBookEntries(sessionID: session.id).filter { $0.groupName == task.name }
        #expect(archive.count == 1 && archive.first?.content == "Updated" && archive.first?.priority == 42)
        #expect(archive.first?.sessionID == session.id.uuidString)

        typealias Custom = StoryCustomScheduledTaskStore
        var custom = edited.scheduledTasks[0]
        custom.name = "CharacterRecap"
        let exported = try Custom.exportTaskJSON(custom)
        let object = String(decoding: exported, as: UTF8.self)
        for input in [object, "[\(object)]", "{\"scheduledTasks\":[\(object)]}"] {
            #expect(try Custom.importTaskJSON(Data(input.utf8)) == [custom])
        }

        custom.assignedProfileID = nil
        custom.automaticModelCallsAllowed = true
        let scope = StoryCustomTaskScope.character(session.id)
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        Custom.save([task], scope: .global, defaults: defaults)
        Custom.save([custom], scope: scope, defaults: defaults)
        #expect(Custom.upsert(custom, scope: .global, defaults: defaults) == [custom])
        #expect(Custom.load(scope: .global, defaults: defaults) == [custom])
        #expect(Custom.delete(id: custom.id, scope: .global, defaults: defaults).isEmpty)
        #expect(Custom.load(scope: scope, defaults: defaults) == [custom])

        Custom.save([custom], scope: scope)
        defer { Custom.save([], scope: scope) }
        var disabledCustom = custom
        disabledCustom.disabled = true
        do {
            _ = try await f.service.runStoryCustomScheduledTask(sessionID: session.id, task: disabledCustom,
                transport: StoryModelTransport(configuration: config) { _, _ in
                    Issue.record("A disabled task must not contact a provider")
                    return "[summary]Unexpected[/summary]"
                })
            Issue.record("A disabled task must not run from a stale panel")
        } catch StoryGenerationError.unsupported {}
        let synced = try await f.service.runStoryCustomScheduledTask(sessionID: session.id, task: custom, transport: manual)
        #expect(synced == ["CharacterRecap.summary": "Updated"])
        let merged = try await f.service.exportStoryVariables(sessionID: session.id).values
        #expect(merged["CharacterRecap.summary"] == "Updated" && merged["keep"] == "yes")
        let fork = try await f.service.forkStory(sessionID: session.id, after: 1, expectedCount: 1)
        defer { Custom.save([], scope: .character(fork.id)) }
        #expect(Custom.load(scope: .character(fork.id)) == [custom])
        #expect(Custom.delete(id: custom.id, scope: .character(fork.id)).isEmpty)
        #expect(Custom.load(scope: .character(fork.id)).isEmpty && Custom.load(scope: scope) == [custom])

        let due = try await f.service.prepareStoryGeneration(session: session, expectedCount: 1, action: "Explore again", configuration: config)
        let turn = try await f.service.runConfirmedStoryGeneration(due, analysisCompletion: { _, _ in "[summary]Automatic[/summary]" }) { _, _ in "Found a key" }
        let afterTurn = try await f.service.exportStoryVariables(sessionID: session.id).values
        #expect(afterTurn["EngineMain.summary"] == "Automatic" && afterTurn["CharacterRecap.summary"] == "Automatic")

        #expect(Custom.isMasterEnabled(defaults: defaults))
        Custom.setMasterEnabled(false, defaults: defaults)
        #expect(!Custom.isMasterEnabled(defaults: defaults))
        await f.store.runDuePresetTasks(session: session, presetID: stored.summary.id, turn: turn,
                                        defaultsSuiteName: suite) { _ in
            Issue.record("A disabled automatic task requested a transport")
            return manual
        }
        #expect(try await f.service.exportStoryVariables(sessionID: session.id).values == afterTurn)
        Custom.setMasterEnabled(true, defaults: defaults)
        #expect(Custom.isMasterEnabled(defaults: defaults))
        await f.store.runDuePresetTasks(session: session, presetID: stored.summary.id, turn: turn,
                                        defaultsSuiteName: suite) { _ in manual }
        let resumed = try await f.service.exportStoryVariables(sessionID: session.id).values
        #expect(resumed["EngineMain.summary"] == "Updated" && resumed["CharacterRecap.summary"] == "Updated")

        edited.scheduledTasks[0].disabled = true
        let disabledPreset = try await f.service.updateStoryPresetVersion(edited)
        let disabled = try #require(disabledPreset.scheduledTasks.first)
        #expect(disabled.disabled && disabled.autoEnabled)
        let nextTransport = StoryModelTransport(configuration: config) { _, _ in "[summary]Next[/summary]" }
        await f.store.runDuePresetTasks(session: session, presetID: disabledPreset.summary.id, turn: turn,
                                        defaultsSuiteName: suite) { candidate in
            #expect(candidate.name != disabled.name)
            return nextTransport
        }
        let filtered = try await f.service.exportStoryVariables(sessionID: session.id).values
        #expect(filtered["EngineMain.summary"] == "Updated" && filtered["CharacterRecap.summary"] == "Next")
    }

    @Test func pluginMapperImportsTavernHelperScriptJSONAndReportsHostDependencies() throws {
        // 1) Standard SillyTavern / JS-Slash-Runner (TavernHelper) script export JSON with UTF-8 BOM.
        let scriptExport = """
        {
          "type": "script",
          "enabled": true,
          "name": "通用酒馆助手脚本",
          "id": "11111111-2222-3333-4444-555555555555",
          "content": "(function(){ 'use strict'; eventOn('message_received', () => { TavernHelper.injectPrompts([]); SillyTavern.getContext(); window.localStorage.getItem('k'); generateRaw({prompt:'x'}); }); })();",
          "info": "社区标准导出格式",
          "button": {
            "enabled": true,
            "buttons": [
              {"name": "打开面板", "visible": true},
              {"name": "隐藏项", "visible": false}
            ]
          },
          "data": {},
          "export_with": {"data": true, "button": true}
        }
        """
        let bomData = Data([0xEF, 0xBB, 0xBF]) + Data(scriptExport.utf8)
        let imported = try StoryTavernPluginMapper.importJSON(bomData, fallbackName: "fallback")
        #expect(imported.count == 1)
        let first = try #require(imported.first)
        #expect(first.format == .tavernHelperScript)
        #expect(first.spec.id == "11111111-2222-3333-4444-555555555555")
        #expect(first.spec.name == "通用酒馆助手脚本")
        #expect(first.spec.enabled)
        #expect(first.spec.scriptSource?.contains("TavernHelper.injectPrompts") == true)
        #expect(first.scriptButtons == ["打开面板"])
        #expect(first.info == "社区标准导出格式")
        #expect(first.unmappedFeatures.contains("TavernHelper"))
        #expect(first.unmappedFeatures.contains("SillyTavern"))
        #expect(first.unmappedFeatures.contains("eventOn"))
        #expect(first.unmappedFeatures.contains("generateRaw"))
        #expect(first.unmappedFeatures.contains("window.localStorage"))

        // 2) Static mappable JS-Slash-Runner script export JSON becomes enabled with mapped tool & rule.
        let staticExport = """
        {
          "type": "script",
          "id": "static-var-script",
          "name": "静态变量脚本",
          "content": "registerFunctionTool({name: 'set_weather', description: '设置天气', action: () => { setVar('weather', '晴'); return getVar('weather'); }});"
        }
        """
        let staticMappings = try StoryTavernPluginMapper.importJSON(Data(staticExport.utf8))
        #expect(staticMappings.count == 1)
        #expect(staticMappings[0].format == .tavernHelperScript)
        #expect(staticMappings[0].spec.id == "static-var-script")
        #expect(staticMappings[0].spec.enabled == true)
        #expect(staticMappings[0].spec.tools.map(\.name) == ["set_weather"])
        #expect(staticMappings[0].spec.rules.count == 1)
        #expect(staticMappings[0].unmappedFeatures.isEmpty)
        let disabled = staticExport.replacingOccurrences(of: "\"type\": \"script\"", with: "\"type\": \"script\", \"enabled\": false")
        #expect(try StoryTavernPluginMapper.importJSON(Data(disabled.utf8))[0].spec.enabled == false)

        // 3) Batch array & local manifest.json import without false JSON parse failure.
        let batchJSON = "[\(scriptExport), \(staticExport)]"
        let batch = try StoryTavernPluginMapper.importJSON(Data(batchJSON.utf8))
        #expect(batch.count == 2)

        let manifestJSON = #"{"display_name":"社区扩展","js":"index.js","requires":["host"]}"#
        let manifestResult = try StoryTavernPluginMapper.importJSON(Data(manifestJSON.utf8))
        #expect(manifestResult.count == 1)
        #expect(manifestResult[0].format == .extensionManifest)
        #expect(manifestResult[0].spec.name == "社区扩展")
        #expect(manifestResult[0].unmappedFeatures.contains("external script entry: index.js"))
        #expect(manifestResult[0].unmappedFeatures.contains("requires"))
    }

    @Test func remoteInstallerAcceptsDirectTavernHelperScriptJSON() async throws {
        let source = "https://example.invalid/community-script.json"
        let payload = """
        {"type":"script","id":"remote-helper","name":"远端助手脚本","content":"TavernHelper.getPreset('default');"}
        """
        let result = try await StoryTavernRemoteInstaller.inspect(from: source) { _ in Data(payload.utf8) }
        #expect(result.spec.id == "remote-helper")
        #expect(result.spec.name == "远端助手脚本")
        #expect(result.spec.enabled)
        #expect(result.spec.scriptSource == "TavernHelper.getPreset('default');")
        #expect(result.unmappedFeatures.contains("TavernHelper"))
        #expect(result.format == .tavernHelperScript)
        try result.requireInstallable()
        let remote = try await StoryTavernRemoteInstaller.install(from: source) { _ in Data(payload.utf8) }
        #expect(remote.spec.enabled && remote.spec.scriptSource == result.spec.scriptSource)
        let emptyScriptPayload = #"{"type":"script","id":"empty-helper","name":"空脚本","content":"   "}"#
        await #expect(throws: StoryPluginInstallError.self) {
            try await StoryTavernRemoteInstaller.install(from: source) { _ in Data(emptyScriptPayload.utf8) }
        }
        let installed = try await StoryTavernRemoteInstaller.install(from: source) { _ in
            Data(#"{"type":"script","name":"变量","content":"setVar('name', 'value');"}"#.utf8)
        }
        #expect(installed.spec.rules.count == 1 && installed.format == .tavernHelperScript)
    }

    @Test func macroExpanderSupportsStandardSillyTavernMacrosAndWorldBookExpansion() throws {
        let fencedDecision = "<thought>{wrong}</thought><think>{also wrong}</think>\n```json\n{\"needsCheck\":true,\"attribute\":\"悟性\",\"relativePower\":\"stronger\",\"reason\":\"含 } 符号\"}\n```\n{extra}"
        let decision = try StoryFateDiceJudge.decision(from: fencedDecision)
        let longDecision = try StoryFateDiceJudge.decision(from: "<think>" + String(repeating: "推演", count: 1200) + "</think>" + fencedDecision)
        #expect(longDecision.needsCheck && longDecision.attribute == .insight)
        #expect(decision.needsCheck && decision.attribute == .insight && decision.relativePower == .stronger)
        func outcome(_ roll: Int) -> String { StoryFateDiceRoller.result(roll: roll, attribute: .luck, opposition: .even, profile: nil).outcome }
        #expect([17, 18, 36, 54, 84].map(outcome) == ["凶险吃瘪", "小挫受阻", "险胜带耗", "顺遂得手", "大成功"])
        #expect(StoryFateDiceRoller.result(roll: 70, attribute: .luck, opposition: .stronger, profile: nil).ruling.contains("巧妙周旋"))
        let suite = UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        StoryGlobalVariablesStore.set("before", forKey: "shared", defaults: defaults)
        var globals = StoryGlobalVariablesStore.load(defaults: defaults), local = ["shared": "local"], room = 4096
        let shared = try StoryMacroExpander.expand("{{getvar::shared}}|{{setglobalvar::shared::after}}{{getglobalvar::shared}}|{{random:x,x}}|{{model}}|{{input}}|{{charIfNotGroup}}", user: "U", character: "C", variables: &local, globalVariables: &globals, context: .init(model: "M", input: "I"), remainingBytes: &room)
        #expect(shared == "local|after|x|M|I|C" && local["shared"] == "local")
        StoryGlobalVariablesStore.save(globals, defaults: defaults)
        #expect(StoryGlobalVariablesStore.get("shared", defaults: defaults) == "after")
        var vars = ["hp": "10"]
        let ctx = StoryMacroExpander.Context(
            persona: "青云外门弟子",
            lastUserMessage: "推开石门",
            lastCharMessage: "石门缓缓开启。",
            lastMessage: "推开石门",
            lastMessageId: 4
        )
        var budget = StoryBuffer.maxBytes
        let template = """
        {{// 注释不应发送给模型}}甲   {{trim}}   乙{{newline}}{{setvar::mood::冷静}}{{getvar::mood}}|{{addvar::hp::5}}{{getvar::hp}}|{{incvar::hp}}|{{decvar::hp}}|{{persona}}|{{lastUserMessage}}|{{lastCharMessage}}|{{lastMessageId}}|{{pick::北::北}}|{{USER}}|{{future::keep}}
        """
        let expanded = try StoryMacroExpander.expand(
            template, user: "林舟", character: "长老", variables: &vars, context: ctx, remainingBytes: &budget
        )
        #expect(!expanded.contains("注释不应发送"))
        #expect(expanded.hasPrefix("甲乙\n冷静|15|16|15|青云外门弟子|推开石门|石门缓缓开启。|4|北|林舟|{{future::keep}}"))

        // WorldBook entries also expand {{user}}/{{char}}/{{getvar::...}} and strip comments during generation.
        let session = StorySession(
            id: UUID(), bookID: "b", versionID: "v", bookTitle: "测试书",
            roleKind: .original, roleName: "林舟", premise: "散修",
            opening: "山雨欲来。", presetID: nil, createdAt: Date()
        )
        var tavern = StoryTavernConfiguration()
        tavern.characterName = "掌门"
        tavern.branchVariables[session.id] = ["宗门": "青云宗"]
        tavern.worldBook = StoryWorldBook(entries: [
            .init("{{// 内部备注}}{{user}}归属{{getvar::宗门}}，拜见{{char}}。", constant: true, position: .beforeHistory)
        ])
        let draft = try StoryGenerationBuilder.prepare(
            session: session, turns: [], preset: nil, action: "行礼",
            configuration: config, tavern: tavern
        )
        let joined = draft.messages.map(\.content).joined(separator: "\n")
        #expect(joined.contains("林舟归属青云宗，拜见掌门。"))
        #expect(!joined.contains("内部备注"))
    }

    @Test func presetNullFieldsRegexMatchTokenDepthAndWorldBookSelectivePositionAlignWithSillyTavern() throws {
        // 1) Preset with explicit JSON null on optional fields & ST regex using {{match}}, $&, minDepth/maxDepth.
        let presetJSON = #"""
        {
          "name": "ST完整对齐样本",
          "temperature": null,
          "top_p": 0.9,
          "openai_max_tokens": null,
          "prompts": [
            {"identifier": "main", "role": "system", "content": "主系统指令", "injection_position": null, "injection_depth": null, "injection_order": null, "marker": null},
            {"identifier": "chatHistory", "marker": true}
          ],
          "prompt_order": [
            {"character_id": 100001, "order": [{"identifier": "main", "enabled": true}, {"identifier": "chatHistory", "enabled": true}]}
          ],
          "extensions": {
            "regex_scripts": [
              {"scriptName": "包装匹配", "findRegex": "/秘密/g", "replaceString": "[{{match}}]", "markdownOnly": true, "placement": [2]},
              {"scriptName": "JS全匹配", "findRegex": "/剑气/g", "replaceString": "《$&》", "markdownOnly": true, "placement": [2]},
              {"scriptName": "深度过滤", "findRegex": "/旧思考/g", "replaceString": "", "promptOnly": true, "placement": [2], "minDepth": 1}
            ]
          }
        }
        """#
        let preset = try StoryPresetParser.parse(Data(presetJSON.utf8), fallbackName: "fallback")
        #expect(preset.summary.canSelect && preset.issues.isEmpty)
        #expect(preset.parameters == ["top_p": "0.9"])
        #expect(preset.regexRules.count == 3)
        #expect(preset.regexRules[2].minDepth == 1)

        let pipeline = StoryRegexPipeline().addingPresetRules(preset.regexRules)
        #expect(pipeline.displayText("发现秘密与剑气") == "发现[秘密]与《剑气》")
        // minDepth = 1: depth 0 (latest turn) keeps text, depth 1 (older turn) strips it.
        #expect(pipeline.apply(.promptHistory, to: "旧思考正文", placement: .narration, depth: 0) == "旧思考正文")
        #expect(pipeline.apply(.promptHistory, to: "旧思考正文", placement: .narration, depth: 1) == "正文")

        // 2) WorldBook position mapping, secondary keys selective logic, regex keyword, and no 2048-char truncation by default.
        let longBody = String(repeating: "灵脉秘录", count: 800) // 3200 chars > old 2048 default cap
        let wbJSON = """
        {
          "name": "修仙设定集",
          "entries": [
            {"comment": "前置", "content": "\(longBody)", "constant": true, "position": 0, "order": 1},
            {"comment": "正则与副词AND", "content": "青云剑阵启动条件", "key": ["/青云.*阵/i"], "keysecondary": ["灵石"], "selective": true, "selectiveLogic": 0, "position": "after_char", "order": 2},
            {"comment": "排除逻辑NOT_ANY", "content": "夜访禁地", "key": ["禁地"], "keysecondary": ["长老"], "selective": true, "selectiveLogic": 2, "position": 3, "order": 3}
          ]
        }
        """
        let entries = try StoryWorldBookEntry.importSillyTavernJSON(Data(wbJSON.utf8))
        #expect(entries.count == 3)
        #expect(entries[0].position == .beforePreset)
        #expect(entries[1].position == .afterPreset)
        #expect(entries[2].position == .afterHistory)

        let wb = StoryWorldBook(entries: entries)
        // Missing secondary key "灵石" should NOT trigger entry 1; "长老" absent should trigger entry 2; 3200-char entry 0 must NOT be dropped.
        let hit1 = wb.references(turns: [], action: "探查青云古阵与禁地")
        #expect(hit1[.beforePreset]?.first?.content == longBody)
        #expect(hit1[.afterPreset] == nil)
        #expect(hit1[.afterHistory]?.first?.content == "夜访禁地")

        // With secondary key "灵石" AND "长老", entry 1 triggers and entry 2 (NOT_ANY) is suppressed.
        let hit2 = wb.references(turns: [], action: "携灵石启青云大阵，遇长老守禁地")
        #expect(hit2[.afterPreset]?.first?.content == "青云剑阵启动条件")
        #expect(hit2[.afterHistory] == nil)

        // Assert the actual wire sequence, not just the in-memory hit categories.
        let depthBook = try StoryWorldBookEntry.importSillyTavernJSON(Data(#"{"entries":[{"content":"DEPTH-PROBE","position":4,"depth":1,"role":2,"constant":true}]}"#.utf8))
        let scene = StorySession(id: UUID(), bookID: "b", versionID: "v", bookTitle: "测试", roleKind: .original,
                                 roleName: "甲", premise: "", opening: "灯亮了。", presetID: nil, createdAt: Date())
        var target = StoryTavernConfiguration()
        target.worldBook.entries = depthBook
        for selected in [Optional(preset), nil] {
            let draft = try StoryGenerationBuilder.prepare(session: scene, turns: [], preset: selected,
                action: "开门", configuration: config, tavern: target)
            struct Wire: Decodable { let messages: [StoryModelMessage] }
            let sent = try JSONDecoder().decode(Wire.self, from: draft.body).messages
            let index = try #require(sent.firstIndex { $0.content == "开门" })
            try #require(index > 0)
            #expect(sent[index - 1] == StoryModelMessage(role: "assistant", content: "DEPTH-PROBE"))
            #expect(sent.filter { $0.content == "DEPTH-PROBE" }.count == 1)
        }

        // 3) V2/V3 Character Card parses extended system_prompt, post_history_instructions, alternate_greetings & regex_scripts.
        let cardJSON = #"""
        {
          "spec": "chara_card_v2",
          "data": {
            "name": "墨尘",
            "description": "剑修",
            "first_mes": "你好。",
            "system_prompt": "保持古风",
            "post_history_instructions": "结尾留白",
            "alternate_greetings": ["初逢于雨夜。", "再会于山门。"],
            "extensions": {
              "regex_scripts": [
                {"scriptName": "卡内显示", "findRegex": "/状态/g", "replaceString": "【{{match}}】", "markdownOnly": true, "placement": [2]}
              ]
            }
          }
        }
        """#
        let card = try StoryTavernCardParser.parse(data: Data(cardJSON.utf8))
        #expect(card.systemPrompt == "保持古风")
        #expect(card.postHistoryInstructions == "结尾留白")
        #expect(card.alternateGreetings == ["初逢于雨夜。", "再会于山门。"])
        #expect(card.regexRules.count == 1 && card.regexRules[0].name == "卡内显示")
        var multiGroupBook = StoryWorldBook()
        var gEntry1 = StoryWorldBook.Entry(
            "高分多组内容",
            keywords: ["灵剑", "剑气"]
        )
        gEntry1.name = "高分多组"
        gEntry1.triggers.scoringGroups = ["alpha", "beta"]
        var gEntry2 = StoryWorldBook.Entry(
            "低分单组内容",
            keywords: ["灵剑"]
        )
        gEntry2.name = "低分单组"
        gEntry2.triggers.scoringGroups = ["beta"]
        multiGroupBook.entries = [gEntry2, gEntry1]
        let multiGroupRefs = multiGroupBook.references(turns: [], action: "灵剑出鞘，剑气纵横")
        #expect(multiGroupRefs.ordinary.values.flatMap { $0 }.map(\.content) == ["高分多组内容"])
    }
    // A literal dotted deletion and a restored key must not be lost or
    // reported as simultaneous writes and removals by the local script engine.
    @Test func scriptVariableChangesDescribeTheFinalRootsAndDiscardFailedEdits() {
        let input = ["boat": "keep", "boat.deck": "old", "visits": "2"]
        let script = """
        TavernHelper.setVar('boat.deck', null);
        TavernHelper.replaceVariables({boat:'keep'});
        TavernHelper.replaceVariables({boat:'keep',visits:'3'});
        """
        let result = StoryTavernScriptRuntime.run(scriptSource: script, variables: input)
        #expect(result.errorMessage == nil)
        #expect(result.removedVariables == ["boat.deck"])
        #expect(result.variableUpdates == ["visits": "3"])
        let onlyDelete = StoryTavernScriptRuntime.run(scriptSource: "TavernHelper.setVar('boat.deck', null);", variables: input)
        #expect(onlyDelete.removedVariables == ["boat.deck"] && onlyDelete.variableUpdates.isEmpty)
        let failed = StoryTavernScriptRuntime.run(scriptSource: script + "\nthrow new Error('interrupted');", variables: input)
        #expect(failed.errorMessage != nil && failed.variableUpdates.isEmpty && failed.removedVariables.isEmpty)
    }

    @Test func tavernScriptRuntimeExecutesEventsVariablesAndBlocksUnsafeAPIs() throws {
        let helpers = StoryTavernScriptRuntime.run(scriptSource: "TavernHelper.updateVariablesWith(v => { v.state = 'ready' }); TavernHelper.setVar('proof', [TavernHelper.getLastMessageId(), TavernHelper.substitudeMacros('{{getvar::state}}'), TavernHelper.getLorebookEntries().length, Object.keys(TavernHelper.getVariables('global')).length].join(':'));", chatMessages: [("user", "question")], worldBookEntries: [("Entry", "Visible", [])])
        #expect(helpers.errorMessage == nil && helpers.variableUpdates["proof"] == "0:ready:1:0")
        let script = """
        eventOn('generation_started', function() {
            TavernHelper.setVar('mood', '冷静');
            TavernHelper.injectPrompts([{ id: 'p1', content: '保持古风修仙口吻' }]);
        });
        eventOn('message_received', function(text) {
            TavernHelper.setVar('lastReplyLen', String((text || '').length));
        });
        """
        let startRes = StoryTavernScriptRuntime.run(
            scriptSource: script,
            eventName: "generation_started",
            variables: ["mood": "紧张"]
        )
        #expect(startRes.errorMessage == nil)
        #expect(startRes.variableUpdates["mood"] == "冷静")
        #expect(startRes.injectedPrompts == ["保持古风修仙口吻"])

        let replyRes = StoryTavernScriptRuntime.run(
            scriptSource: script,
            eventName: "message_received",
            eventPayload: "山风拂过青云门。",
            variables: startRes.variableUpdates
        )
        #expect(replyRes.errorMessage == nil)
        #expect(replyRes.variableUpdates["lastReplyLen"] == "8")

        let blocked = StoryTavernScriptRuntime.run(scriptSource: "fetch('https://example.invalid');")
        #expect(blocked.errorMessage != nil)
        #expect(blocked.variableUpdates.isEmpty)
        let contextPlugin = try StoryDeclarativePlugin(StoryDeclarativePluginSpec(
            id: "ctx-reader",
            name: "上下文读取",
            enabled: true, tools: [], rules: [],
            scriptSource: """
            eventOn('generation_started', function() {
                var msgs = getChatMessages();
                var wb = getWorldbook();
                TavernHelper.setVar('msgCount', String(msgs.length));
                TavernHelper.setVar('wbName', wb.length > 0 ? wb[0].name : '');
            });
            """
        ))
        let host = StoryPluginHost()
        let attempt = host.beforePromptBuild(
            sessionID: UUID(),
            action: "探查",
            plugins: [contextPlugin],
            variables: [:],
            chatMessages: [.init(role: "user", content: "前情")],
            worldBookEntries: [.init(name: "青云门", content: "宗门", keywords: ["青云"])]
        )
        #expect(attempt.context.pendingVariables["msgCount"] == "1")
        #expect(attempt.context.pendingVariables["wbName"] == "青云门")
    }

    @Test func stHostBridgeBroadcastsEventsAndRunsGenerateRawAndMutations() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let service = f.service
        let active = try await service.startStory(book: book, roleKind: .original, roleName: "Player", premise: "")
        let other = try await service.startStory(book: book, roleKind: .original, roleName: "Neighbor", premise: "")
        try await service.importStoryVariables(.init(sessionID: other.id, values: ["private": "untouched"]))
        typealias Prompts = StoryHostPromptInjectionStore
        let before = StoryHostPromptInjection(id: "before", role: "user", content: "Preface")
        Prompts.save([before], sessionID: active.id)
        defer { Prompts.save([], sessionID: active.id) }

        struct Wire: Decodable { let model: String; let messages: [StoryModelMessage] }
        let mock = StoryModelTransport(configuration: config) { config, body in
            let wire = try JSONDecoder().decode(Wire.self, from: body)
            #expect(wire.model == config.model)
            if wire.messages == [.init(role: "user", content: "follow-up")] { return "quiet reply" }
            #expect(wire.messages == [.init(role: "system", content: "instruction"), .init(role: "user", content: "question")])
            return "raw reply"
        }
        let script = """
        eventOn(tavern_events.MESSAGE_SENT, async function(text) {
            setVar('sent', await TavernHelper.generateRaw(text, 'instruction'));
            setVar('quiet', await TavernHelper.generateQuietPrompt('follow-up'));
            TavernHelper.injectPrompts([{id:'depth', role:'assistant', content:'Aside', position:'in_chat', depth:1, order:3}]);
            SillyTavern.getContext().setExtensionPrompt('tail', 'Closing note', 'after_prompt');
        });
        eventOn('MESSAGE_RECEIVED', function(text) { TavernHelper.upsertWorldbookEntry('Harbor', text, ['port']); });
        eventOn('GENERATION_ENDED', function() { TavernHelper.setPresetEntryEnabled('scene', false); });
        """
        await confirmation("worldbook upsert") { upsert in
            await confirmation("preset toggle") { toggle in
                let host = StoryTavernScriptRuntime.HostContext(sessionID: active.id, generateRaw: { prompt, system in
                    try await service.runStoryHostRawGeneration(sessionID: active.id, prompt: prompt, systemPrompt: system, transport: mock)
                }, onUpsertWorldbookEntry: { title, content, keys in
                    #expect(title == "Harbor" && content == "arrival" && keys == ["port"])
                    upsert()
                }, onSetPresetEntryEnabled: { identifier, enabled in
                    #expect(identifier == "scene" && !enabled)
                    toggle()
                })
                for (event, payload): (StoryTavernHostEvent, String) in [(.messageSent, "question"), (.messageReceived, "arrival"), (.generationEnded, "")] {
                    let result = await StoryTavernScriptRuntime.run(scriptSource: script, eventName: event.rawValue,
                                                                    eventPayload: payload, hostContext: host)
                    #expect(result.errorMessage == nil)
                    if event == .messageSent { #expect(result.variableUpdates == ["sent": "raw reply", "quiet": "quiet reply"]) }
                }
                let failed = await StoryTavernScriptRuntime.run(scriptSource: "TavernHelper.setPresetEntryEnabled('scene', false); throw 'abort';",
                                                                hostContext: host)
                #expect(failed.errorMessage != nil) // Must not publish the staged toggle a second time.
            }
        }
        #expect(try await service.exportStoryVariables(sessionID: other.id).values == ["private": "untouched"])
        #expect(try await f.store.storyTurns(sessionID: active.id).isEmpty)
        #expect(try await f.store.storyTurns(sessionID: other.id).isEmpty)

        let items = Prompts.load(sessionID: active.id)
        #expect(items.count == 3 && items.contains(before))
        #expect(items.contains(.init(id: "depth", role: "assistant", content: "Aside", position: "in_chat", depth: 1, order: 3)))
        #expect(Prompts.load(sessionID: other.id).isEmpty)
        let fork = try await service.forkStory(sessionID: active.id, after: 0, expectedCount: 0)
        defer { Prompts.save([], sessionID: fork.id) }
        Prompts.remove(ids: ["tail"], sessionID: active.id)
        #expect(!Prompts.load(sessionID: active.id).contains { $0.id == "tail" })
        #expect(Prompts.load(sessionID: fork.id) == items)
        let draft = try StoryGenerationBuilder.prepare(session: fork, turns: [], preset: nil, action: "Explore", configuration: config)
        let messages = try JSONDecoder().decode(Wire.self, from: draft.body).messages
        #expect(messages.first == .init(role: "user", content: "Preface"))
        #expect(Array(messages.suffix(3)) == [.init(role: "assistant", content: "Aside"),
                                              .init(role: "user", content: "Explore"), .init(role: "system", content: "Closing note")])

        var continuation = StoryTavernConfiguration()
        continuation.generationType = .continue
        let continued = try StoryGenerationBuilder.prepare(session: fork, turns: [], preset: nil,
            action: "Continue", configuration: config, tavern: continuation)
        #expect(continued.virtualGenerationType == .continue)

        let cleanBody = Data(#"{"model":"m","messages":[{"role":"user","content":"original"}],"tools":[{"type":"function","function":{"name":"ping"}}],"tool_choice":"auto","stream":true}"#.utf8)
        let decorated = StoryToolCoordinationGuard.prepareVirtualPluginRequestBody(cleanBody)
        var edited = try #require(try JSONSerialization.jsonObject(with: decorated) as? [String: Any])
        #expect(edited["type"] as? String == "normal")
        #expect(edited["chat_completion_source"] as? String == "custom")
        #expect((edited["messages"] as? [[String: String]])?.first?["content"] == "original")
        #expect(StoryToolCoordinationGuard.nativeToolNames(fromBody: decorated) == ["ping"])
        let metadata = ["type", "chat_completion_source", "custom_prompt_post_processing", "stream_openai",
                        "group_names", "char_name", "user_name"]
        for key in metadata { edited[key] = "plugin-only" }
        edited["api_key"] = "discard"
        edited["messages"] = [["role": "user", "content": "rewritten"]]
        edited["temperature"] = 0.5
        edited["reasoning_effort"] = "high"
        edited["thinking"] = ["type": "enabled"]
        edited["extra_body"] = ["type": "vendor"]
        let rewritten = try JSONSerialization.data(withJSONObject: edited)
        let result = StoryToolCoordinationGuard.reconcile(originalBody: cleanBody, pluginBody: rewritten, nativeToolNames: ["ping"])
        let wire = try #require(try JSONSerialization.jsonObject(with: result.mergedBody) as? [String: Any])
        for key in metadata + ["api_key"] { #expect(wire[key] == nil) }
        #expect((wire["messages"] as? [[String: String]])?.first?["content"] == "rewritten")
        #expect(wire["temperature"] as? Double == 0.5)
        #expect(wire["reasoning_effort"] as? String == "high")
        #expect((wire["thinking"] as? [String: String])?["type"] == "enabled")
        #expect((wire["extra_body"] as? [String: String])?["type"] == "vendor")
        #expect(wire["stream"] as? Bool == true)
        #expect(wire["tool_choice"] as? String == "auto")
        #expect((wire["tools"] as? [[String: Any]])?.first?["type"] as? String == "function")
        #expect(result.nativeToolsPreserved && result.disablesNativeToolLoop == false)
        let fallback = StoryToolCoordinationGuard.reconcile(originalBody: cleanBody, pluginBody: Data(), nativeToolNames: ["ping"])
        #expect(fallback.mergedBody == cleanBody)

        let explicit = Data(#"{"type":"vendor","chat_completion_source":"claude"}"#.utf8)
        let prepared = StoryToolCoordinationGuard.prepareVirtualPluginRequestBody(explicit)
        let existing = try #require(try JSONSerialization.jsonObject(with: prepared) as? [String: String])
        #expect(existing == ["type": "vendor", "chat_completion_source": "claude"])
        let restored = StoryToolCoordinationGuard.reconcile(originalBody: explicit, pluginBody: rewritten, nativeToolNames: [])
        let restoredBody = try #require(try JSONSerialization.jsonObject(with: restored.mergedBody) as? [String: Any])
        #expect(restoredBody["type"] as? String == "vendor")

        let source = Data(#"{"messages":[{"role":"user","content":"初稿"}],"stream":true}"#.utf8)
        let reordered = Data(#"{"api_key":"fixture-secret","type":"normal","stream":true,"messages":[{"content":"初稿","role":"user"}],"chat_completion_source":"custom"}"#.utf8)
        let same = try #require(StoryToolCoordinationGuard.compareRequestBodies(originalBody: source, mergedBody: reordered))
        #expect(same.bodyChanged == false && same.parametersChanged == false)
        let sameLength = Data(#"{"messages":[{"role":"user","content":"改写"}],"stream":true}"#.utf8)
        let change = try #require(StoryToolCoordinationGuard.compareRequestBodies(originalBody: source, mergedBody: sameLength))
        #expect(change.bodyChanged && change.parametersChanged == false && change.netTextCharsDelta == 0)
        let mixed = Data(#"{"messages":[{"role":"user","content":"初稿"},{"role":"system","content":[{"type":"text","text":"补充"},{"type":"image_url","image_url":{"url":"https://fixture.invalid/private"}}]}],"stream":false}"#.utf8)
        let stats = try #require(StoryToolCoordinationGuard.compareRequestBodies(originalBody: source, mergedBody: mixed))
        #expect(stats.messagesBefore == 1 && stats.messagesAfter == 2 && stats.netTextCharsDelta == 2)
        #expect(stats.bodyChanged && stats.parametersChanged)
        let reversed = Data(#"{"messages":[{"role":"system","content":[{"type":"text","text":"补充"},{"type":"image_url","image_url":{"url":"https://fixture.invalid/private"}}]},{"role":"user","content":"初稿"}],"stream":false}"#.utf8)
        let reordering = try #require(StoryToolCoordinationGuard.compareRequestBodies(originalBody: mixed, mergedBody: reversed))
        #expect(reordering.bodyChanged && reordering.netTextCharsDelta == 0 && reordering.parametersChanged == false)
        #expect(StoryToolCoordinationGuard.compareRequestBodies(originalBody: source, mergedBody: Data()) == nil)
        #expect(fallback.comparison == nil)
        let network = StoryPluginNetworkReceipt(stages: [.hookDetected, .enteredBackendBridge, .bodyModified], comparison: stats, attempt: 2)
        let encodedReceipt = try JSONEncoder().encode(network)
        let receiptString = String(decoding: encodedReceipt, as: UTF8.self)
        for sensitive in ["初稿", "补充", "fixture.invalid", "fixture-secret", "image_url", "stream"] {
            #expect(receiptString.contains(sensitive) == false)
        }
        #expect(receiptString.contains("fixture-secret") == false)
        let keyOnly = StoryToolCoordinationGuard.reconcile(originalBody: source, pluginBody: reordered, nativeToolNames: [])
        #expect(keyOnly.comparison == same)
        let numericFlag = Data(#"{"stream":1,"messages":[{"role":"user","content":"初稿"}]}"#.utf8)
        #expect(StoryToolCoordinationGuard.compareRequestBodies(originalBody: source, mergedBody: numericFlag)?.parametersChanged == true)
        let oldEntry = StoryPluginExecutionEntry(sessionID: nil, pluginID: "sample", pluginName: "sample",
                                                 phase: .preGeneration, engine: .wkWebViewHost, status: .noOp)
        let oldBytes = try JSONEncoder().encode(oldEntry)
        #expect(try JSONDecoder().decode(StoryPluginExecutionEntry.self, from: oldBytes).networkReceipt == nil)

        let firstRound = StoryVirtualGenerationResult(text: "first", reconciledBody: result.mergedBody)
        let continuedBody = try await StoryModelTransport.appendToolRoundMessages(
            body: firstRound.reconciledBody ?? cleanBody, replyText: firstRound.text,
            calls: [StoryToolCall(id: "one", name: "ping", arguments: "{}")],
            tools: [StoryBoundTool(name: "ping") { _ in "ok" }]
        )
        let next = try #require(try JSONSerialization.jsonObject(with: continuedBody) as? [String: Any])
        let nextMessages = try #require(next["messages"] as? [[String: Any]])
        #expect(nextMessages.first?["content"] as? String == "rewritten")
        #expect(nextMessages.last?["role"] as? String == "tool")
        #expect(next["type"] == nil && next["chat_completion_source"] == nil)
        let partial = "data: {\"choices\":[{\"delta\":{\"content\":\"partial\"}}]}\n\n"
        #expect(throws: StoryModelTransportError.truncated) {
            try StoryVirtualResponseParser.validatedResponse(rawBody: partial, contentType: nil, allowsTools: false)
        }
        for (reason, expected) in [("length", StoryModelTransportError.length), ("content_filter", .refusal)] {
            let raw = #"{"choices":[{"message":{"content":"partial"},"finish_reason":"\#(reason)"}]}"#
            #expect(throws: expected) {
                try StoryVirtualResponseParser.validatedResponse(rawBody: raw, contentType: "application/json", allowsTools: false)
            }
        }
        let plain = try StoryVirtualResponseParser.validatedResponse(rawBody: "note data: [DONE]", contentType: nil, allowsTools: false)
        #expect(plain.text == "note data: [DONE]")
        let gemini = #"{"candidates":[{"content":{"parts":[{"thought":true,"text":"internal"},{"text":"final(x, more: true)"},{"thought":true,"text":" plan"},{"thought":false,"text":" stays"}]}}]}"#
        let anthropic = #"{"content":[{"type":"thinking","thinking":"internal"},{"type":"redacted_thinking","text":"not visible"},{"type":"thinking","text":" plan"},{"type":"text","text":"final(x, more: true) stays"}]}"#
        for raw in [gemini, anthropic] {
            let reply = try StoryVirtualResponseParser.validatedResponse(rawBody: raw, contentType: "application/json", allowsTools: false)
            let split = StoryThinkingExtractor.extract(from: reply.text)
            #expect(split.thinking == "internal plan")
            #expect(split.prose.trimmingCharacters(in: .whitespacesAndNewlines) == "final(x, more: true) stays")
        }
        let nested = #"{"content":[{"type":"thinking","thinking":"</think>private```"},{"type":"text","text":"<div>Hello</div>"}]}"#
        let nestedReply = try StoryVirtualResponseParser.validatedResponse(rawBody: nested, contentType: nil, allowsTools: false)
        #expect(StoryThinkingExtractor.extract(from: nestedReply.text).prose.trimmingCharacters(in: .whitespacesAndNewlines) == "<div>Hello</div>")
        let onlyThought = #"{"candidates":[{"content":{"parts":[{"thought":true,"text":"private"}]}}]}"#
        #expect(StoryVirtualResponseParser.parse(rawBody: onlyThought, contentType: nil, allowsTools: false) == nil)
        #expect(StoryVirtualResponseParser.isEventStream(": heartbeat\r\ndata: {}", contentType: nil))
        var detector = StorySSEDoneLine()
        var terminalCount = 0
        for fragment in ["not data: [DONE]\n", "data: [DONE] extra\r\n", "data: {\"text\":\"[DONE]\"}\n", "da", "ta:\t[DO", "NE]  \r\n"] {
            for byte in fragment.utf8 where detector.feed(byte) { terminalCount += 1 }
        }
        #expect(terminalCount == 1)

        let url = f.root.appendingPathComponent("bridge.json")
        let json = #"{"prompts":[{"identifier":"scene","role":"system","content":"Setting"},{"identifier":"chatHistory","marker":true}],"prompt_order":[{"character_id":100001,"order":[{"identifier":"scene","enabled":true},{"identifier":"chatHistory","enabled":true}]}]}"#
        try Data(json.utf8).write(to: url)
        let preset = try await service.importStoryPreset(from: url)
        let updated = try await service.updateStoryPresetEntryEnabled(presetID: preset.summary.id, identifier: "scene", enabled: false)
        #expect(updated.entries.first(where: { $0.identifier == "scene" })?.enabled == false)
        #expect(updated.entries.filter(\.isHistory) == preset.entries.filter(\.isHistory))
        #expect(try await f.store.storyPreset(id: preset.summary.id) == updated)
    }

    @Test func largePluginStorageMigratesAndBypassesFourMiBDefaultsLimit() throws {
        let suiteName = "dev.yuejing.tests.pluginstorage.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("PluginStorage-\(UUID().uuidString)", isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let bigPayload = "//" + String(repeating: "a", count: 4 * 1024 * 1024 + 512)
        let bigSpec = StoryDeclarativePluginSpec(id: "big-plugin", name: "Big Script", enabled: true, tools: [], rules: [], scriptSource: bigPayload)
        let plainSpec = StoryDeclarativePluginSpec(id: "plain-plugin", name: "Plain", enabled: false, tools: [], rules: [], scriptSource: nil)

        StoryDeclarativePluginStorage.saveAll([bigSpec, plainSpec], defaults: defaults, directory: tempDir)
        let rawDefaultsCount = defaults.data(forKey: StoryDeclarativePluginStorage.defaultsKey)?.count ?? .max
        #expect(rawDefaultsCount < 4096)

        let light = StoryDeclarativePluginStorage.loadLight(defaults: defaults)
        #expect(light.count == 2)
        #expect(light.allSatisfy { $0.scriptSource == nil })
        #expect(StoryDeclarativePluginStorage.hasExternalScript(forPluginID: "big-plugin", defaults: defaults, directory: tempDir))
        #expect(!StoryDeclarativePluginStorage.hasExternalScript(forPluginID: "plain-plugin", defaults: defaults, directory: tempDir))

        let hydrated = StoryDeclarativePluginStorage.loadAll(defaults: defaults, directory: tempDir)
        #expect(hydrated.first(where: { $0.id == "big-plugin" })?.scriptSource == bigPayload)
        #expect(hydrated.first(where: { $0.id == "plain-plugin" })?.scriptSource == nil)

        let invalidDirectory = tempDir.appendingPathComponent("occupied")
        try Data().write(to: invalidDirectory)
        let replacement = StoryDeclarativePluginSpec(id: "big-plugin", name: "Updated", enabled: true,
                                                     tools: [], rules: [], scriptSource: "export default 1")
        let bundle = StoryPluginBundleStorage.Bundle(pluginID: replacement.id, cssText: ".new {}",
                                                     files: ["index.js": Data("export default 1".utf8)])
        #expect(throws: StoryPluginRemoteFetchError.bundleWriteFailed) {
            try StoryDeclarativePluginStorage.install(replacement, bundle: bundle, defaults: defaults,
                                                       directory: tempDir, bundleDirectory: invalidDirectory)
        }
        #expect(StoryDeclarativePluginStorage.loadAll(defaults: defaults, directory: tempDir).map(\.name) == hydrated.map(\.name))
        #expect(StoryDeclarativePluginStorage.loadAll(defaults: defaults, directory: tempDir).first?.scriptSource == bigPayload)
        #expect(throws: (any Error).self) {
            try StoryDeclarativePluginStorage.install(replacement, defaults: defaults,
                                                       directory: invalidDirectory, bundleDirectory: tempDir)
        }
        #expect(StoryDeclarativePluginStorage.loadAll(defaults: defaults, directory: tempDir).map(\.name) == hydrated.map(\.name))
        #expect(StoryDeclarativePluginStorage.loadAll(defaults: defaults, directory: tempDir).first?.scriptSource == bigPayload)
        try StoryDeclarativePluginStorage.install(replacement, bundle: bundle, defaults: defaults,
                                                   directory: tempDir, bundleDirectory: tempDir)
        #expect(StoryPluginBundleStorage.load(forPluginID: replacement.id, directory: tempDir) == bundle)
        try StoryDeclarativePluginStorage.install(replacement, defaults: defaults,
                                                   directory: tempDir, bundleDirectory: tempDir)
        #expect(StoryPluginBundleStorage.load(forPluginID: replacement.id, directory: tempDir) == nil)
        let installed = StoryDeclarativePluginStorage.loadAll(defaults: defaults, directory: tempDir)
        #expect(installed.map(\.name) == [replacement.name, plainSpec.name])
        #expect(installed.first?.scriptSource == replacement.scriptSource)

        // Legacy inline defaults payload migrates to disk on first loadAll().
        let legacyEncoded = try JSONEncoder().encode([bigSpec])
        defaults.set(legacyEncoded, forKey: StoryDeclarativePluginStorage.defaultsKey)
        try? FileManager.default.removeItem(at: tempDir)
        let migrated = StoryDeclarativePluginStorage.loadAll(defaults: defaults, directory: tempDir)
        #expect(migrated.first?.scriptSource == bigPayload)
        #expect((defaults.data(forKey: StoryDeclarativePluginStorage.defaultsKey)?.count ?? .max) < 4096)
    }

    @Test func mapperKeepsTwintailScriptAndClassifiesBrowserFetchHooks() throws {
        let twintailJSON = #"""
        {
          "type": "script",
          "enabled": true,
          "name": "双马尾插件-v5.4.5",
          "id": "5ded9f42-twintail-test",
          "content": "const API_NAME = '__twintailPlugin__'; const CHAT_ENDPOINT = '/api/backends/chat-completions/generate'; window.fetch = function(){}; eventMakeFirst('GENERATION_STARTED', function(){});",
          "button": { "enabled": true, "buttons": [{ "name": "⚙ 双马尾插件", "visible": true }] }
        }
        """#
        let mappings = try StoryTavernPluginMapper.importJSON(Data(twintailJSON.utf8), fallbackName: "TwinTail")
        #expect(mappings.count == 1)
        let mapping = try #require(mappings.first)
        #expect(mapping.format == .tavernHelperScript)
        #expect(mapping.spec.enabled)
        #expect(mapping.spec.scriptSource?.contains("__twintailPlugin__") == true)
        #expect(mapping.scriptButtons == ["⚙ 双马尾插件"])
        let tier = StoryTavernPluginMapper.compatibilityTier(for: mapping.spec, unmappedFeatures: mapping.unmappedFeatures, format: mapping.format)
        #expect(tier == .partialWithBrowserNetworkHook)
        #expect(!StoryTavernPluginMapper.unsupportedHighlights(for: mapping).isEmpty)

        let pureHostJSON = #"""
        {
          "type": "script",
          "enabled": true,
          "name": "Pure Host Hook",
          "id": "pure-host-1",
          "content": "eventOn('GENERATION_STARTED', function() { setVar('ok', '1'); });"
        }
        """#
        let pure = try #require(try StoryTavernPluginMapper.importJSON(Data(pureHostJSON.utf8), fallbackName: "Pure").first)
        let pureTier = StoryTavernPluginMapper.compatibilityTier(for: pure.spec, unmappedFeatures: pure.unmappedFeatures, format: pure.format)
        #expect(pureTier == .scriptHostCompatible)
    }

    @Test func remoteInstallerSupportsMultiScriptJSONExtensionlessURLsAndDiagnosticHTTP() async throws {
        let bundleJSON = #"""
        [
          {"type":"script","id":"s1","name":"One","enabled":true,"content":"eventOn('MESSAGE_RECEIVED', ()=>{});"},
          {"type":"script","id":"s2","name":"Two","enabled":true,"content":"eventOn('GENERATION_STARTED', ()=>{});"}
        ]
        """#
        let results = try await StoryTavernRemoteInstaller.installAll(from: "https://example.invalid/download/plugin-bundle") { _ in
            Data(bundleJSON.utf8)
        }
        #expect(results.count == 2)
        #expect(results.map(\.spec.id) == ["s1", "s2"])
        #expect(results.allSatisfy { $0.format == .tavernHelperScript && !($0.spec.scriptSource ?? "").isEmpty })

        await #expect(throws: StoryPluginRemoteFetchError.htmlPageReturned(host: "example.invalid")) {
            _ = try await StoryTavernRemoteInstaller.installAll(from: "https://example.invalid/login") { _ in
                Data("<!DOCTYPE html><html><body>Login</body></html>".utf8)
            }
        }
        let expired = StoryPluginRemoteFetchError.httpStatus(403, host: "cdn.discordapp.com")
        #expect((expired.errorDescription ?? "").contains("403"))
        #expect((expired.errorDescription ?? "").contains("Discord"))
    }

    @Test func scriptRuntimePolyfillsLocalStorageMakeFirstAndExecutionLogs() async throws {
        let suiteName = "dev.yuejing.tests.pluginstore.\(UUID().uuidString)"
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("WebStorage-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }

        let script = #"""
        var order = [];
        eventOn('generation_started', function() { order.push('normal'); setVar('order', order.join(',')); });
        eventMakeFirst('generation_started', function() {
            order.push('first');
            var b64 = btoa('Hi');
            var decoded = atob(b64);
            var bytes = new TextEncoder().encode(decoded);
            var round = new TextDecoder().decode(bytes);
            localStorage.setItem('k', round + ':' + String(typeof performance.now() === 'number'));
            setVar('lsPeek', localStorage.getItem('k'));
        });
        """#
        let res = StoryTavernScriptRuntime.run(
            scriptSource: script,
            eventName: "generation_started",
            localStorage: ["existing": "1"]
        )
        #expect(res.errorMessage == nil)
        #expect(res.variableUpdates["order"] == "first,normal")
        #expect(res.variableUpdates["lsPeek"] == "Hi:true")
        #expect(res.localStorageUpdates["k"] == "Hi:true")

        let store = StoryPluginWebStorageStore(directory: tempDir)
        store.replaceLocalStorage(res.localStorageUpdates)
        #expect(store.loadLocalStorage()["k"] == "Hi:true")
        store.saveExtensionSettingsJSONData(Data("{\"demo\":{\"enabled\":true}}".utf8))
        #expect(String(data: store.loadExtensionSettingsJSONData(), encoding: .utf8)?.contains("demo") == true)

        let sid = UUID()
        let summary = await MainActor.run {
            let suiteDefaults = UserDefaults(suiteName: suiteName)!
            suiteDefaults.removePersistentDomain(forName: suiteName)
            defer { suiteDefaults.removePersistentDomain(forName: suiteName) }
            let center = StoryPluginExecutionLogCenter(defaults: suiteDefaults)
            center.record(StoryPluginExecutionEntry(
                sessionID: sid,
                pluginID: "p1",
                pluginName: "Demo",
                phase: .preGeneration,
                engine: .jsCore,
                status: .effective,
                durationMs: 12,
                variableUpdatesCount: 2
            ))
            let latest = center.latestEntry(forPluginID: "p1", sessionID: sid)
            center.clear(sessionID: sid)
            return (latest?.effectsSummary, center.latestEntry(forPluginID: "p1", sessionID: sid))
        }
        #expect(summary.0 == "±2 变量")
        #expect(summary.1 == nil)
    }

    @Test func presetPassthroughFieldsMergeSafelyAndRespectCredentials() throws {
        let json = #"""
        {
          "name": "PassthroughPreset",
          "reasoning_effort": "high",
          "new_chat_prompt": "新开场导语",
          "names_behavior": 2,
          "presence_penalty": 0.6,
          "custom_include_body": "{\"thinking\":{\"type\":\"enabled\",\"budget_tokens\":2048},\"api_key\":\"LEAK\",\"model\":\"OVERRIDE\"}",
          "custom_exclude_body": ["presence_penalty", "model"],
          "api_key": "CANARY_SECRET",
          "prompts": [
            {"identifier": "main", "role": "system", "content": "Setting"},
            {"identifier": "chatHistory", "marker": true}
          ],
          "prompt_order": [
            {"character_id": 100001, "order": [{"identifier": "main", "enabled": true}, {"identifier": "chatHistory", "enabled": true}]}
          ]
        }
        """#
        let preset = try StoryPresetParser.parse(Data(json.utf8), fallbackName: "Pass")
        #expect(preset.chatFormat?.reasoningEffort == "high")
        #expect(preset.chatFormat?.newChatPrompt == "新开场导语")
        #expect(preset.chatFormat?.namesBehavior == 2)
        #expect(preset.chatFormat?.customIncludeBodyJSON?.contains("budget_tokens") == true)
        #expect(preset.chatFormat?.customIncludeBodyJSON?.contains("LEAK") == false)
        #expect(!preset.effectiveIgnoredFields.contains("custom_include_body"))
        #expect(!preset.effectiveIgnoredFields.contains("custom_exclude_body"))
        #expect(!preset.effectiveIgnoredFields.contains("new_chat_prompt"))

        let sessionFixture = StorySession(id: UUID(), bookID: "b", versionID: "v", bookTitle: "B", roleKind: .original, roleName: "R", premise: "", opening: "Start", presetID: preset.summary.id, createdAt: Date())
        let draft = try StoryGenerationBuilder.prepare(session: sessionFixture, turns: [], preset: preset, action: "Go", configuration: config)
        let bodyObj = try #require(try JSONSerialization.jsonObject(with: draft.body) as? [String: Any])
        #expect(bodyObj["reasoning_effort"] as? String == "high")
        #expect((bodyObj["thinking"] as? [String: Any])?["budget_tokens"] as? Int == 2048)
        #expect(bodyObj["presence_penalty"] == nil)
        #expect(bodyObj["model"] as? String == config.model)
        #expect(bodyObj["api_key"] == nil && !String(decoding: draft.body, as: UTF8.self).contains("CANARY_SECRET"))
    }

    @Test func virtualNetworkBridgeReconcilesToolsAndParsesTransformedResponses() throws {
        let suiteName = "dev.yuejing.tests.bridge.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(StoryPluginBridgeSettings.isVirtualFetchBridgeEnabled(defaults: defaults))
        #expect(StoryPluginBridgeSettings.allowsExternalNetwork(defaults: defaults))
        #expect(StoryPluginBridgeSettings.isVirtualFetchBridgeActive(defaults: defaults))
        StoryPluginBridgeSettings.setBypassActive(true, defaults: defaults)
        #expect(!StoryPluginBridgeSettings.isVirtualFetchBridgeActive(defaults: defaults))

        let origObj: [String: Any] = [
            "model": "fixture",
            "messages": [["role": "user", "content": "hi"]],
            "tools": [["type": "function", "function": ["name": "update_affinity", "description": "d", "parameters": ["type": "object"]]]],
            "tool_choice": "auto"
        ]
        let origData = try JSONSerialization.data(withJSONObject: origObj)
        let nativeNames = StoryToolCoordinationGuard.nativeToolNames(fromBody: origData)
        #expect(nativeNames == ["update_affinity"])

        // Plugin strips tools accidentally -> Guard re-attaches native tools and keeps loop active.
        let strippedPluginData = try JSONSerialization.data(withJSONObject: [
            "model": "fixture",
            "messages": [["role": "user", "content": "rewritten"]],
            "api_key": "BAD"
        ])
        let preserved = StoryToolCoordinationGuard.reconcile(originalBody: origData, pluginBody: strippedPluginData, nativeToolNames: nativeNames)
        #expect(preserved.nativeToolsPreserved && !preserved.disablesNativeToolLoop)
        let mergedPreserved = try #require(try JSONSerialization.jsonObject(with: preserved.mergedBody) as? [String: Any])
        #expect(mergedPreserved["api_key"] == nil && (mergedPreserved["tools"] as? [[String: Any]])?.count == 1)

        // Plugin wraps its own foreign tool shell -> Guard yields native loop cleanly with notice.
        let foreignPluginData = try JSONSerialization.data(withJSONObject: [
            "model": "fixture",
            "messages": [["role": "user", "content": "rewritten"]],
            "tools": [["type": "function", "function": ["name": "luke_shell_envelope"]]]
        ])
        let yielded = StoryToolCoordinationGuard.reconcile(originalBody: origData, pluginBody: foreignPluginData, nativeToolNames: nativeNames)
        #expect(!yielded.nativeToolsPreserved && yielded.disablesNativeToolLoop)
        #expect(yielded.conflictNotice?.contains("luke_shell_envelope") == true)

        let sse = """
        data: {"choices":[{"delta":{"reasoning_content":"先推理"}}]}

        data: {"choices":[{"delta":{"content":"再输出正文"}}]}

        data: [DONE]

        """
        let sseParsed = try #require(StoryVirtualResponseParser.parse(rawBody: sse, contentType: "text/event-stream", allowsTools: false))
        #expect(sseParsed.text.contains("<think>") && sseParsed.text.contains("先推理") && sseParsed.text.contains("再输出正文"))

        let jsonAggregated = #"{"choices":[{"message":{"reasoning_content":"Why","content":"Hi"}}]}"#
        let jsonParsed = try #require(StoryVirtualResponseParser.parse(rawBody: jsonAggregated, contentType: "application/json", allowsTools: false))
        #expect(jsonParsed.text == "<think>\nWhy\n</think>\nHi")
    }

    @Test func virtualGenerationBridgeRoutesTurnAndAvoidsForeignToolLoopCrash() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let service = f.service
        let session = try await service.startStory(book: book, roleKind: .original, roleName: "Player", premise: "")

        let draft = try await service.prepareStoryGeneration(
            session: session,
            expectedCount: 0,
            action: "推开木门",
            configuration: config
        )

        let turned = try await service.generateStoryTurn(
            draft,
            virtualExecutor: { sid, _, body, _, _, partial in
                #expect(sid == session.id && !body.isEmpty)
                await partial("门轴轻响。")
                return StoryVirtualGenerationResult(
                    text: "门轴轻响，屋内烛火未熄。",
                    disablesNativeToolLoop: true,
                    conflictNotice: "已避让插件工具外壳"
                )
            },
            onPartial: { _ in }
        )
        #expect(turned.narration == "门轴轻响，屋内烛火未熄。")

        let draft2 = try await service.prepareStoryGeneration(
            session: session,
            expectedCount: 1,
            action: "走近烛台",
            configuration: config
        )
        await #expect(throws: StoryModelTransportError.unsupportedTools) {
            _ = try await service.generateStoryTurn(
                draft2,
                virtualExecutor: { _, _, _, _, _, _ in
                    StoryVirtualGenerationResult(
                        text: "",
                        rawCalls: [.init(id: "c1", name: "foreign_tool", arguments: "{}")],
                        disablesNativeToolLoop: true
                    )
                },
                onPartial: { _ in }
            )
        }
    }

    @Test func openHostRemoteInstallerPreservesManifestScriptsAndRejectsEmptyOnes() async throws {
        let repo = "https://github.com/example/open-ext"
        let manifestURL = "https://raw.githubusercontent.com/example/open-ext/main/manifest.json"
        let entryURL = "https://raw.githubusercontent.com/example/open-ext/main/index.js"
        let items = try await StoryTavernRemoteInstaller.installForOpenHost(from: repo) { url in
            switch url.absoluteString {
            case manifestURL:
                return Data(#"{"name":"open-ext","display_name":"Open Ext","version":"2.0.0","js":"index.js"}"#.utf8)
            case entryURL:
                return Data("window.fetch = function(){};".utf8)
            default:
                throw URLError(.badURL)
            }
        }
        #expect(items.count == 1)
        let first = try #require(items.first)
        #expect(first.format == .extensionManifest && first.spec.enabled)
        #expect(first.spec.scriptSource?.contains("window.fetch") == true)

        await #expect(throws: StoryPluginInstallError.self) {
            _ = try await StoryTavernRemoteInstaller.installForOpenHost(from: repo) { url in
                url.absoluteString == manifestURL
                    ? Data(#"{"name":"empty-ext","js":"index.js"}"#.utf8)
                    : Data("   ".utf8)
            }
        }
    }

    @Test func nestedMacrosDottedVariablePersistenceAndExtendedSTMacros() async throws {
        var vars: [String: String] = ["keyName": "stat_data.hp"]
        var globals: [String: String] = [:]
        var room = StoryBuffer.maxBytes
        let ctx = StoryMacroExpander.Context(
            persona: "P",
            lastUserMessage: "U",
            lastCharMessage: "C",
            lastMessage: "U",
            lastMessageId: 2,
            description: "剑宗弟子",
            personality: "沉稳",
            scenario: "论剑大会",
            mesExamples: "<START>示例",
            original: "CARD_SYS"
        )
        let tpl = "{{setvar::{{keyName}}::88}}{{getvar::stat_data.hp}}|{{calc::(10+2)*3}}|{{roll:d1+4}}|{{roll 2d1}}|{{description}}|{{personality}}|{{scenario}}|{{original}}|{{isMobile}}"
        let expanded = try StoryMacroExpander.expand(tpl, user: "阿明", character: "掌门", variables: &vars, globalVariables: &globals, context: ctx, remainingBytes: &room)
        #expect(expanded == "88|36|5|2|剑宗弟子|沉稳|论剑大会|CARD_SYS|true")
        #expect(StoryVariablePath.read("stat_data.hp", in: vars) == "88")

        let presetJSON = #"""
        {
          "new_chat_prompt": "[NEW_CHAT]",
          "names_behavior": 2,
          "prompts": [
            {"identifier": "main", "role": "system", "content": "{{setvar::realm::筑基}}{{original}}"},
            {"identifier": "chatHistory", "marker": true}
          ],
          "prompt_order": [{"character_id": 100001, "order": [{"identifier": "main", "enabled": true}, {"identifier": "chatHistory", "enabled": true}]}]
        }
        """#
        let preset = try StoryPresetParser.parse(Data(presetJSON.utf8), fallbackName: "MacroTest")
        let card = StoryCardFields(
            name: "掌门",
            description: "Desc",
            personality: "Pers",
            scenario: "Scen",
            firstMessage: "Hi",
            mesExample: "",
            systemPrompt: "BASE_SYS",
            postHistoryInstructions: "",
            alternateGreetings: [],
            regexRules: []
        )
        var profile = StoryCharacterProfile()
        profile.tavernCard = card
        let session = StorySession(id: UUID(), bookID: "b", versionID: "v", bookTitle: "剑宗", roleKind: .original,
                                   roleName: "阿明", premise: "弟子", opening: "山门", presetID: nil, createdAt: Date(), profile: profile)
        let config = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!, model: "fixture")
        let draft = try StoryGenerationBuilder.prepare(session: session, turns: [], preset: preset, action: "行礼", configuration: config)
        #expect(draft.initialToolState.variables["realm"] == "筑基")
        #expect(draft.pluginAttempt.context.pendingVariables["realm"] == "筑基")
        #expect(draft.messages.contains { $0.content.contains("BASE_SYS") })
        #expect(draft.messages.contains { $0.content.contains("[NEW_CHAT]") })
        #expect(draft.messages.contains { $0.role == "user" && $0.content.hasPrefix("阿明: ") })
    }

    @Test func worldBookRecursionControlsPermanentRegexAndAtomicRegenerate() async throws {
        for alias in ["westernFantasy", "western_fantasy", "Western-Fantasy"] {
            #expect(StoryWorldGenre.fromLabel(alias) == .westernFantasy)
        }
        #expect(StoryWorldGenre.fromLabel("sciFi") == .scifiCyber)
        #expect(StoryWorldGenre.fromLabel("urbanFantasy") == .urbanModern)
        #expect(StoryWorldGenre.fromLabel("historicalDrama") == .wuxiaHistorical)
        #expect(StoryWorldGenre.visualMotif(bookTitle: "旧日支配者", excerpt: "") == .eldritch)
        #expect(StoryWorldGenre.visualMotif(bookTitle: "", excerpt: "朝堂上，御史宣读诏书") == .historicalCourt)
        #expect(StoryWorldGenre.visualMotif(bookTitle: "", excerpt: String(repeating: "a", count: 1600) + "克苏鲁") == nil)
        let wbJSON = #"""
        {
          "entries": [
            {"comment": "Seed", "content": "TRIGGER_NEXT", "key": ["山门"], "excludeRecursion": true, "position": 0, "order": 1},
            {"comment": "ExcludedFollowup", "content": "SHOULD_NOT_FIRE", "key": ["TRIGGER_NEXT"], "delayUntilRecursion": true, "position": 0, "order": 2},
            {"comment": "UnblockedSeed", "content": "FIRE_DELAYED", "key": ["石阶"], "position": 0, "order": 3},
            {"comment": "DelayedTarget", "content": "FIRED_IN_ROUND1", "key": ["FIRE_DELAYED"], "delayUntilRecursion": true, "useProbability": false, "probability": 0, "position": 0, "order": 4}
          ]
        }
        """#
        let entries = try StoryWorldBookEntry.importSillyTavernJSON(Data(wbJSON.utf8))
        let wb = StoryWorldBook(entries: entries)
        let hits1 = wb.references(turns: [], action: "山门") { 99 }
        #expect(hits1[.beforePreset]?.map(\.content) == ["TRIGGER_NEXT"])
        let hits2 = wb.references(turns: [], action: "石阶") { 99 }
        #expect(hits2[.beforePreset]?.map(\.content) == ["FIRE_DELAYED", "FIRED_IN_ROUND1"])

        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let session = try await f.service.startStory(book: book, roleKind: .original, roleName: "林", premise: "修")
        let sourceRule = StoryRegexRule(name: "perm", pattern: "旧词", replacement: "新词", enabled: true, stages: [.source], placement: [2])
        var tavern = StoryTavernConfiguration()
        tavern.regex = StoryRegexPipeline().addingPresetRules([sourceRule])
        let config = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!, model: "fixture")

        var directorSettings = StoryTavernConfiguration()
        directorSettings.illustrationMode = .directorAPI
        directorSettings.worldBook = StoryWorldBook(entries: [.init("插图提示词", keywords: ["指定镜头"])])
        let inactive = try StoryGenerationBuilder.prepare(session: session, turns: [], preset: nil,
            action: "进门", configuration: config, tavern: directorSettings)
        let active = try StoryGenerationBuilder.prepare(session: session, turns: [], preset: nil,
            action: "指定镜头", configuration: config, tavern: directorSettings)
        #expect(inactive.permitsIllustrationDirector && inactive.illustrationDirectorSkipReason == nil)
        #expect(active.permitsIllustrationDirector == false)
        #expect(StoryIllustrationDirector.skipReason(for: active)?.contains("避让") == true)

        let d1 = try await f.service.prepareStoryGeneration(session: session, expectedCount: 0, action: "进门", configuration: config, tavern: tavern)
        await #expect(throws: StoryModelTransportError.truncated) {
            _ = try await f.service.runConfirmedStoryGeneration(d1) { _, _ in
                try StoryVirtualResponseParser.validatedResponse(
                    rawBody: "data: {\"choices\":[{\"delta\":{\"content\":\"残文\"}}]}\n\n", contentType: nil, allowsTools: false
                ).text
            }
        }
        #expect(try await f.store.storyTurns(sessionID: session.id).isEmpty)
        let t1 = try await f.service.runConfirmedStoryGeneration(d1) { _, _ in "看见旧词。" }
        #expect(t1.narration == "看见新词。")

        // Atomic regenerate keeps original turn intact if not committed; commits cleanly when runConfirmedStoryGeneration finishes.
        let d2 = try await f.service.prepareStoryGeneration(session: session, expectedCount: 1, action: "重看", configuration: config, tavern: tavern, replacingLatestTurnID: t1.id)
        for (draft, expectedType) in [(d1, "normal"), (d2, "regenerate")] {
            let prepared = StoryToolCoordinationGuard.prepareVirtualPluginRequestBody(
                draft.body, generationType: draft.virtualGenerationType, chatCompletionSource: "makersuite"
            )
            let original = try #require(try JSONSerialization.jsonObject(with: draft.body) as? [String: Any])
            let plugin = try #require(try JSONSerialization.jsonObject(with: prepared) as? [String: Any])
            #expect(original["type"] == nil && original["chat_completion_source"] == nil)
            #expect(plugin["type"] as? String == expectedType)
            #expect(plugin["chat_completion_source"] as? String == "makersuite")
        }
        #expect((try await f.store.storyTurns(sessionID: session.id)).first?.id == t1.id)
        let t2 = try await f.service.runConfirmedStoryGeneration(d2) { _, _ in "改为他处旧词。" }
        let after = try await f.store.storyTurns(sessionID: session.id)
        #expect(after.count == 1 && after.first?.id == t2.id && after.first?.narration == "改为他处新词。")
    }

    @Test func declarativePluginMergesBranchGlobalsAndHydratesNestedObjects() throws {
        StoryGlobalVariablesStore.clear()
        defer { StoryGlobalVariablesStore.clear() }
        StoryGlobalVariablesStore.set("金丹", forKey: "realm")

        let plugin = try StoryDeclarativePlugin(.init(
            id: "nested-check",
            name: "Nested Check",
            enabled: true,
            tools: [],
            rules: [],
            scriptSource: """
            eventOn('generation_started', function() {
                const vars = TavernHelper.getVariables();
                const hp = (vars.stat_data && vars.stat_data.hp) || 0;
                const g = TavernHelper.getGlobalVar('realm');
                TavernHelper.setVar('stat_data.hp', hp + 5);
                TavernHelper.setVar('seen_global', g);
                TavernHelper.setGlobalVar('realm', '元婴');
            });
            """
        ))
        let host = StoryPluginHost()
        let attempt = host.beforePromptBuild(
            sessionID: UUID(),
            action: "探查",
            plugins: [plugin],
            variables: ["stat_data": #"{"hp":10}"#]
        )

        #expect(attempt.context.pendingVariables["seen_global"] == "金丹")
        #expect(StoryVariablePath.read("stat_data.hp", in: attempt.context.pendingVariables) == "15")
        #expect(StoryGlobalVariablesStore.get("realm") == "元婴")
    }

    private func checkLargeManifestAndAtomicFailure(directory: URL) async throws {
        let source = "https://example.invalid/p/manifest.json"
        let imports = (1...35).map { "import './lib/m\($0).js';" }.joined(separator: "\n")
        let entry = "// import './missing.js'\n" + imports + "\nimport{value}from'./extra';"
        let mock: StoryTavernRemoteInstaller.Fetch = { url in
            switch url.lastPathComponent {
            case "manifest.json": return Data(#"{"name":"multi","js":"index.js"}"#.utf8)
            case "index.js": return Data(entry.utf8)
            case "extra.js": return Data("export const value=1".utf8)
            case "m35.js": return Data("import '../index.js'; import('../../script.js');".utf8)
            case "m1.js": return Data(repeating: 32, count: 8 * 1024 * 1024)
            default:
                if url.lastPathComponent.hasPrefix("m"), url.pathExtension == "js", url.lastPathComponent != "missing.js" {
                    return Data("import './m35.js';".utf8)
                }
                throw URLError(.fileDoesNotExist)
            }
        }
        let items = try await StoryTavernRemoteInstaller.installForOpenHost(from: source, bundleDirectory: directory, fetch: mock)
        let id = try #require(items.first).spec.id
        let old = try #require(StoryPluginBundleStorage.load(forPluginID: id, directory: directory))
        #expect(old.files.count == 37 && old.files["lib/m35.js"] != nil)
        let cyclic = try #require(old.files["lib/m35.js"])
        let digest = StoryPluginBundleStorage.pluginDigest(for: id)
        #expect(String(decoding: cyclic, as: UTF8.self).contains("Promise.resolve(window.__yjModuleFor(window.__stScriptModule,'\(digest)'))"))
        let alias = StoryPluginBundleStorage.asset(pluginID: id, path: "extra", directory: directory)
        #expect(alias?.data == Data("export const value=1".utf8))
        await #expect(throws: StoryPluginRemoteFetchError.incompleteBundle) {
            _ = try await StoryTavernRemoteInstaller.installForOpenHost(from: source, bundleDirectory: directory) { url in
                if url.lastPathComponent == "m1.js" { throw URLError(.fileDoesNotExist) }
                return try await mock(url)
            }
        }
        #expect(StoryPluginBundleStorage.load(forPluginID: id, directory: directory) == old)
        let blocked = directory.appendingPathComponent("ordinary-file")
        try Data().write(to: blocked)
        await #expect(throws: StoryPluginRemoteFetchError.bundleWriteFailed) {
            _ = try await StoryTavernRemoteInstaller.installForOpenHost(from: source, bundleDirectory: blocked) { url in
                if url.lastPathComponent == "m1.js" { return Data("export default 1".utf8) }
                return try await mock(url)
            }
        }
    }

    @Test func remoteBundleInstallerAndPipedSTscriptCommands() async throws {
        let suiteDir = FileManager.default.temporaryDirectory.appendingPathComponent("PluginBundle-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: suiteDir) }

        let repo = "https://github.com/example/bundled-ext"
        let manifestURL = "https://raw.githubusercontent.com/example/bundled-ext/main/manifest.json"
        let entryURL = "https://raw.githubusercontent.com/example/bundled-ext/main/index.js"
        let helperURL = "https://raw.githubusercontent.com/example/bundled-ext/main/lib/helper.js"
        let cssURL = "https://raw.githubusercontent.com/example/bundled-ext/main/style.css"

        let results = try await StoryTavernRemoteInstaller.installForOpenHost(from: repo, bundleDirectory: suiteDir) { url in
            switch url.absoluteString {
            case manifestURL:
                return Data(#"{"name":"bundled-ext","version":"1.0.0","js":"index.js","css":"style.css"}"#.utf8)
            case entryURL:
                return Data("import { greet } from './lib/helper.js'; window.extGreet = greet;".utf8)
            case helperURL:
                return Data("export function greet() { return 'ok'; }".utf8)
            case cssURL:
                return Data(".ext-box { color: gold; }".utf8)
            default:
                throw URLError(.badURL)
            }
        }
        let installed = try #require(results.first)
        let loadedBundle = try #require(StoryPluginBundleStorage.load(forPluginID: installed.spec.id, directory: suiteDir))
        #expect(loadedBundle.cssText?.contains(".ext-box") == true)
        #expect(loadedBundle.files["lib/helper.js"] != nil)
        try await checkLargeManifestAndAtomicFailure(directory: suiteDir)

        let piped = StorySTscriptCommandParser.splitCommands("/setvar mood \"Calm | Ready\" | /inject id=a position=chat depth=2 Note | /setlore 门 开 | /setpreset main off | /genraw 续写")
        #expect(piped == [
            .setVariable(key: "mood", value: "\"Calm | Ready\""),
            .inject(id: "a", content: "Note", position: "in_chat", depth: 2),
            .setLorebook(title: "门", content: "开"),
            .setPresetEntryEnabled(identifier: "main", enabled: false),
            .genRaw("续写")
        ])

        // Multi-round tool calling must preserve text emitted before tool calls instead of dropping Round 0 prose.
        let tool = StoryBoundTool(name: "ping") { _ in "ok" }
        let basePayload = try JSONSerialization.data(withJSONObject: ["model": "m", "messages": [["role": "user", "content": "hi"]]])
        var roundIndex = 0
        var completedRounds: [String] = []
        let combined = try await StoryModelTransport.conversation(
            body: basePayload,
            tools: [tool],
            onRoundComplete: { completedRounds.append($0) }
        ) { _ in
            defer { roundIndex += 1 }
            if roundIndex == 0 {
                return StoryModelReply(text: "<section>上半段", calls: [StoryToolCall(id: "c1", name: "ping", arguments: "{}")])
            }
            return StoryModelReply(text: "下半段</section>", calls: [])
        }
        #expect(completedRounds == ["<section>上半段"])
        #expect(combined == "<section>上半段下半段</section>")
        let suite = "StoryToolBudget-\(UUID().uuidString)"
        let settings = try #require(UserDefaults(suiteName: suite))
        defer { settings.removePersistentDomain(forName: suite) }
        #expect(StoryModelTransport.toolRoundBudget(defaults: settings) == 4)
        for configured in [8, 0] {
            settings.set(configured, forKey: StoryModelTransport.toolRoundBudgetKey)
            let budget = StoryModelTransport.toolRoundBudget(defaults: settings)
            let expectedBudget: Int? = configured == 0 ? nil : configured
            #expect(budget == expectedBudget)
            var requests = 0
            let final = try await StoryModelTransport.conversation(
                body: basePayload, tools: [tool], completedRounds: 1, maxToolRounds: budget,
                onRoundComplete: { _ in }
            ) { _ in
                requests += 1
                if requests == 8 { return StoryModelReply(text: "完成", calls: []) }
                return StoryModelReply(text: "续", calls: [.init(id: "id-\(requests)", name: "ping", arguments: "{}")])
            }
            #expect(requests == 8 && final == String(repeating: "续", count: 7) + "完成")
        }
        var remaining = 0
        do {
            _ = try await StoryModelTransport.conversation(body: basePayload, tools: [tool], completedRounds: 1,
                                                           onRoundComplete: { _ in }) { _ in
                remaining += 1
                return StoryModelReply(text: "", calls: [StoryToolCall(id: "call-\(remaining)", name: "ping", arguments: "{}")])
            }
            Issue.record("A virtual first round must count toward the five request limit")
        } catch StoryModelTransportError.toolRoundLimit {
            #expect(remaining == 4)
        }
        var slow = config
        slow.runtime.firstTokenTimeoutSeconds = 17
        slow.runtime.totalTimeoutSeconds = 430
        let record = StoryModelVault.Record(endpoint: slow.endpoint.absoluteString, model: slow.model, apiKey: "", approvedLANEndpoint: nil)
        for (json, expectedTimeout) in [(#"{"stream":false}"#, 430.0), ("{}", 430.0), (#"{"stream":true}"#, 17.0)] {
            let outgoing = try StoryModelTransport.exchangeRequest(configuration: slow, body: Data(json.utf8), record: record)
            #expect(outgoing.timeoutInterval == expectedTimeout)
        }

        // Timeout errors must surface clear timeout wording, and large fetch-hook scripts must not
        // emit false "skip fetch" notices when the ST-Host virtual fetch bridge is active.
        #expect(StoryAuxiliaryModelFailure.safeMessage(for: StoryModelConnectionError.timeout).contains("超时"))
        for code in [URLError.Code.networkConnectionLost, .badServerResponse, .zeroByteResource,
                     .cannotDecodeRawData, .cannotDecodeContentData, .cannotParseResponse] {
            let raw = URLError(code, userInfo: [
                NSLocalizedDescriptionKey: "private-response",
                NSURLErrorFailingURLStringErrorKey: "https://sensitive.invalid:8123/private"
            ])
            let failure = StoryModelConnectionError(raw)
            #expect(failure == .connectionLost)
            let safe = StoryAuxiliaryModelFailure.safeMessage(for: failure)
            #expect(safe.contains("中途断开") && safe.contains("未自动重发"))
            #expect(StoryAuxiliaryModelFailure.safeMessage(for: raw) == safe)
            for token in ["https://", "sensitive.invalid", "8123", "private"] {
                #expect(safe.contains(token) == false)
            }
        }
        for code in [URLError.Code.cannotConnectToHost, .notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff] {
            let failure = StoryModelConnectionError(URLError(code))
            #expect(failure == .unreachable)
            #expect(StoryAuxiliaryModelFailure.safeMessage(for: failure).contains("无法连接"))
        }
        #expect(StoryIllustrationDirector.canIllustrateProse("一段没有插图的序幕正文。"))
        #expect(!StoryIllustrationDirector.canIllustrateProse("已有\n[img: existing illustration]"))
        let bigFetchScript = "window.fetch = function(){}; " + String(repeating: "a", count: 520 * 1024)
        let suiteName = "BridgeLogCheck-\(UUID().uuidString)"
        let bridgeDefaults = UserDefaults(suiteName: suiteName)!
        defer { bridgeDefaults.removePersistentDomain(forName: suiteName) }
        #expect(StoryFateDiceSettings.displayMode(defaults: bridgeDefaults) == .overlay)
        bridgeDefaults.set(false, forKey: StoryFateDiceSettings.showRollBadgeKey)
        #expect(StoryFateDiceSettings.displayMode(defaults: bridgeDefaults) == .hidden)
        StoryFateDiceSettings.setDisplayMode(.badgeOnly, defaults: bridgeDefaults)
        #expect(StoryFateDiceSettings.showRollBadge(defaults: bridgeDefaults))
        #expect(StoryFateDiceSettings.displayMode(defaults: bridgeDefaults) == .badgeOnly)
        StoryFateDiceSettings.setDisplayMode(.hidden, defaults: bridgeDefaults)
        #expect(StoryFateDiceSettings.showRollBadge(defaults: bridgeDefaults) == false)
        #expect(StoryDeclarativePlugin.shouldSkipJSCoreForBrowserFetch(bigFetchScript))
        #expect(!StoryDeclarativePlugin.shouldRecordJSCoreFetchSkipLog(scriptSource: bigFetchScript, defaults: bridgeDefaults))
        StoryPluginBridgeSettings.setBypassActive(true, defaults: bridgeDefaults)
        #expect(StoryDeclarativePlugin.shouldRecordJSCoreFetchSkipLog(scriptSource: bigFetchScript, defaults: bridgeDefaults))
        #expect(StoryPluginCompatibilityTier.partialWithBrowserNetworkHook.resolvedBadgeTitle(virtualBridgeActive: true).contains("虚拟"))
    }

}
