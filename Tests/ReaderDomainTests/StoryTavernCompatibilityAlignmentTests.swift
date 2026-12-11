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

        let url = f.root.appendingPathComponent("bridge.json")
        let json = #"{"prompts":[{"identifier":"scene","role":"system","content":"Setting"},{"identifier":"chatHistory","marker":true}],"prompt_order":[{"character_id":100001,"order":[{"identifier":"scene","enabled":true},{"identifier":"chatHistory","enabled":true}]}]}"#
        try Data(json.utf8).write(to: url)
        let preset = try await service.importStoryPreset(from: url)
        let updated = try await service.updateStoryPresetEntryEnabled(presetID: preset.summary.id, identifier: "scene", enabled: false)
        #expect(updated.entries.first(where: { $0.identifier == "scene" })?.enabled == false)
        #expect(updated.entries.filter(\.isHistory) == preset.entries.filter(\.isHistory))
        #expect(try await f.store.storyPreset(id: preset.summary.id) == updated)
    }

}
