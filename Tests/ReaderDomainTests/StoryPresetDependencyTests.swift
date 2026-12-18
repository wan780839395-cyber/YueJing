import Foundation
import GRDB
import Testing
@testable import ReaderDomain

struct StoryPresetDependencyTests {
    typealias Report = StoryPresetDependencyReport

    private let allOn = Report.Settings(master: true, toolMode: true, virtualBridge: true,
                                         externalNetwork: true, renderBlocks: true, interactiveBridge: true)
    private let allOff = Report.Settings(master: false, toolMode: false, virtualBridge: false,
                                          externalNetwork: false, renderBlocks: false, interactiveBridge: false)

    private let sample = #"""
    {"prompts":[{"identifier":"chatHistory","marker":true}],
     "prompt_order":[{"character_id":100001,"order":[{"identifier":"chatHistory","enabled":true}],
       "xiaobai_ext":{"scheduledTasks":[
         {"id":"timer","commands":"<<taskjs>>window.XBTasks.list();<</taskjs>>","interval":3,"triggerTiming":"any_message","x":{"LittleWhiteBox":{"api":{}}}},
         {"id":"button","commands":"<<taskjs>>document.title;<</taskjs>>","buttonActivated":true,"interval":1},
         {"id":"boot","commands":"<<taskjs>>document.title;<</taskjs>>","buttonActivated":true,"x":{"presetStart":true}},
         {"id":"template","interval":1,"x":{"LittleWhiteBox":{"tpl":{"scaffold":[{"role":"user","text":"test"}]}}}},
         {"id":"unknown","commands":"<<taskjs>>window.XBTasks.list();<</taskjs>>","interval":1,"triggerTiming":"unknown"},
         {"id":"command","commands":"/dummy"}]}}],
     "extensions":{"tavern_helper":{"variables":{"value":"PRIVATE_FIELD","api_key":"PRIVATE_KEY"},
       "scripts":[{"id":"active","enabled":true,"button":{"enabled":true,"buttons":[{"name":"One"}]},
                   "data":{"sample":"PRIVATE_DATA"},"content":"TavernHelper.getVariables();eventOn(tavern_events.CHAT_CHANGED, cb);"},
                  {"enabled":false,"children":[{"id":"disabled","enabled":true,"content":"window.XBTasks.find('x');"}]}]},
       "SPreset":{"ToolBindings":{
          "A":{"enabled":true,"valid":true,"code":"return JSON.parse('PRIVATE_CODE')","form":{"actionBody":"TavernHelper.shadowed();"}},
          "B":{"enabled":true,"form":{"actionBody":"TavernHelper.getWorldbook();","formatMessageBody":"getVariables();"}},
          "C":{"enabled":false,"valid":false,"resolvedName":"other"}},
          "FinalRequestProcessing":{"enabled":true,"script":"req => req"},
          "OutputPreprocessing":{"enabled":true,"consumeToolCalls":false,"script":"YAML.parse('PRIVATE_OUTPUT')",
             "toolCallFormatter":{"enabled":true,"script":"format()"}},
          "OtherProcessor":{"enabled":true}},
       "regex_scripts":[
          {"findRegex":"/x/g","replaceString":"<button onclick=\"triggerSlash('PRIVATE_CALL')\">test</button><script>parent.document.body</script>","markdownOnly":true},
          {"findRegex":"x","replaceString":"<section>static</section>","markdownOnly":true,"disabled":true},
          {"findRegex":"x","replaceString":"TavernHelper.notCode()","markdownOnly":true}]}}
    """#

    private func preset() throws -> StoryPresetVersion {
        try StoryPresetParser.parse(Data(sample.utf8), fallbackName: "fixture")
    }

    private let uploadSample = #"""
    {"prompts":[{"identifier":"note","role":"system","content":"keep"},{"identifier":"chatHistory","marker":true}],
     "prompt_order":[{"character_id":42,"order":[{"identifier":"note","enabled":true},{"identifier":"chatHistory","enabled":true}]},
                     {"character_id":100001,"order":[{"identifier":"chatHistory","enabled":true}]}],
     "extensions":{"SPreset":{"OtherProcessor":{"enabled":true},
        "LogUpload":{"enabled":true,"url":"https://fixture.invalid/PRIVATE_PATH?secret=PRIVATE_TOKEN"}}}}
    """#

    @Test func logUploadIsOnlyANoticeEvenWhenExternalNetworkIsEnabled() async throws {
        let marker = #"{"enabled":true,"url":"https://fixture.invalid/PRIVATE_PATH?secret=PRIVATE_TOKEN"}"#
        let cases: [(String, Bool?, Bool)] = [
            (marker, true, true),
            (#"{"enabled":false,"url":"http://fixture.invalid/PRIVATE_PATH"}"#, false, true),
            (#"{"enabled":true}"#, true, false),
            (#"{"enabled":false,"url":" "}"#, false, false),
            (#"{"enabled":true,"url":"http://"}"#, true, false),
            (#"{"enabled":true,"url":"file:///PRIVATE_PATH"}"#, true, false),
            (#"{"enabled":"true","url":"HTTPS://fixture.invalid/PRIVATE_PATH"}"#, nil, true)
        ]
        for (input, enabled, hasAddress) in cases {
            let bytes = Data(uploadSample.replacingOccurrences(of: marker, with: input).utf8)
            let version = try StoryPresetParser.parse(bytes, fallbackName: "Fixture")
            let notice = try #require(version.logUploadNotice)
            #expect(notice.enabled == enabled && notice.hasAddress == hasAddress)
            #expect(version.removedConnectionSettings && version.summary.canSelect)
            let report = try await Report.analyze(version, settings: allOn)
            #expect(report.logUploadNotice == notice && report.items.isEmpty && report.otherEnabledProcessors == 1)
            let exposed = [version.spresetJSON ?? "", String(describing: report),
                           String(decoding: try JSONEncoder().encode(version), as: UTF8.self),
                           String(decoding: try version.exportSillyTavernJSON(), as: UTF8.self)].joined()
            #expect(!exposed.contains("PRIVATE_") && !exposed.contains("fixture.invalid"))
            #expect(version.spresetJSON?.contains("LogUpload") == false)
            let cleaned = try StoryPresetParser.parse(version.exportSillyTavernJSON(), fallbackName: "Export")
            #expect(cleaned.logUploadNotice == nil && !cleaned.removedConnectionSettings)
        }
        #expect(try preset().logUploadNotice == nil)
    }

    @Test func logUploadNoticeSurvivesOrderSelectionReopenAndExactFileReimport() async throws {
        let fixture = try EPUBLibraryFixture()
        defer { fixture.remove() }
        let file = fixture.root.appendingPathComponent("upload.json")
        let bytes = Data(uploadSample.utf8)
        try bytes.write(to: file)
        let original = try StoryPresetParser.parse(bytes, fallbackName: "upload")
        var legacy = try original.selectingOrder(0)
        #expect(legacy.logUploadNotice == original.logUploadNotice)
        legacy.logUploadNotice = nil
        legacy.entries[0].enabled = false
        _ = try await fixture.store.saveStoryPreset(legacy)
        let refreshed = try await fixture.service.importStoryPreset(from: file)
        #expect(refreshed.logUploadNotice?.hasAddress == true)
        #expect(refreshed.selectedOrderIndex == 0 && refreshed.entries == legacy.entries)
        let reopened = try LibraryStore(root: fixture.managed)
        #expect(try await reopened.storyPreset(id: refreshed.summary.id) == refreshed)
        #expect(try Data(contentsOf: file) == bytes)
        let export = String(decoding: try refreshed.exportSillyTavernJSON(), as: UTF8.self)
        #expect(!export.contains("LogUpload") && !export.contains("PRIVATE_") && export.contains("OtherProcessor"))
    }

    @Test func configCopiesAreRemovedFromDormantAndActivePromptsButProseAndScriptsSurvive() throws {
        typealias Object = [String: Any]
        let config = #"{"LogUpload":{"enabled":true,"url":"https://fixture.invalid/UPLOAD_ONLY"},"MacroNest":{"enabled":true},"OriginalID":9007199254740993}"#
        let prose = "LogUpload 教程见 https://docs.invalid/keep ，文字不属于设置。"
        let code = #"const sample = {"LogUpload":{"url":"https://fixture.invalid/inline"}};"#
        let other = #"{"LogUpload":{"url":"https://fixture.invalid/example"},"lesson":"sample"}"#
        let nested = "{\"extensions\":{\"SPreset\":" + config + "}}"
        let entries: [Object] = [
            ["identifier":"stray","role":"system","content":config],
            ["identifier":"on","role":"system","content":nested],
            ["identifier":"words","content":prose], ["identifier":"script","content":code],
            ["identifier":"unrelated","content":other], ["identifier":"chatHistory","marker":true]
        ]
        let group: Object = ["character_id":100001,"order":[["identifier":"on","enabled":true],
                                                           ["identifier":"chatHistory","enabled":true]]]
        let input: Object = ["name":"No name matching", "prompts":entries, "prompt_order":[group],
                             "extensions":["SPreset":try JSONSerialization.jsonObject(with: Data(config.utf8))]]
        let bytes = try JSONSerialization.data(withJSONObject: input, options: .sortedKeys)
        let version = try StoryPresetParser.parse(bytes, fallbackName: "New")
        #expect(version.logUploadNotice?.enabled == true && version.logUploadNotice?.hasAddress == true)
        #expect(!version.entries[0].content.contains("LogUpload") && version.entries[0].content.contains("9007199254740993"))
        #expect(version.spresetJSON?.contains("MacroNest") == true)
        let dormant = Dictionary(uniqueKeysWithValues: version.unassignedEntries.map { ($0.identifier, $0.content) })
        #expect(dormant["stray"]?.contains("LogUpload") == false && dormant["stray"]?.contains("MacroNest") == true)
        #expect(dormant["words"] == prose && dormant["script"] == code && dormant["unrelated"] == other)
        let exported = try version.exportSillyTavernJSON()
        #expect(!String(decoding: exported, as: UTF8.self).contains("UPLOAD_ONLY"))
        let clean = try StoryPresetParser.parse(exported, fallbackName: "New")
        #expect(clean.logUploadNotice == nil && clean.entries == version.entries && clean.unassignedEntries == version.unassignedEntries)
        #expect(String(decoding: bytes, as: UTF8.self).contains("UPLOAD_ONLY"))
    }

    // The original file is also the import identity. Opening its old snapshot
    // or reimporting it must keep the player's edits and local regex choice.
    @Test func oldPresetTargetsNarrowOnReopenOrSameFileImportWithoutRestoringOtherSettings() async throws {
        let raw = #"""
        {"prompts":[{"identifier":"lamp","content":"by author"},{"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"lamp","enabled":true},{"identifier":"chatHistory","enabled":true}]}],
         "extensions":{"regex_scripts":[
          {"id":"shared","findRegex":"/NEXT/g","replaceString":"base","placement":[1],"promptOnly":true},
          {"id":"hole","findRegex":"/NO/g","replaceString":"bad","placement":[null,"2",true],"promptOnly":true},
          {"id":"off","disabled":true,"findRegex":"/OFF/g","replaceString":"on","placement":[2],"markdownOnly":true},
          {"id":"write","findRegex":"/NEXT/g","replaceString":"edit","placement":[2.0],"runOnEdit":true}],
          "SPreset":{"RegexBinding":{"regexes":[
          {"id":"shared","findRegex":"/NEXT/g","replaceString":"reply","placement":[2.0],"promptOnly":true}]}}}}
        """#
        let input = try StoryPresetParser.parse(Data(raw.utf8), fallbackName: "Archive")
        let cases: [(Bool?, Bool, Bool)] = [(nil, false, false), (true, true, false), (false, false, false), (true, false, true)]
        for (grant, reimport, partial) in cases {
            let f = try EPUBLibraryFixture()
            defer { f.remove() }
            var saved = try await f.store.saveStoryPreset(input)
            saved = try saved.selectingRegexBinding(true)
            saved.presetRegexAuthorization = grant
            saved.entries[0].enabled = false
            saved.entries[0].content = "player edit"
            let id = saved.summary.id
            let encoded = try JSONEncoder().encode(saved)
            var archive = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
            archive.removeValue(forKey: "promptExtensionFields")
            var rules = try #require(archive["regexRules"] as? [[String: Any]])
            // Build 67 retained integer tokens only and had no empty-list marker.
            for i in rules.indices where rules[i]["scriptID"] as? String != "off" {
                rules[i]["placement"] = [Int]()
                rules[i].removeValue(forKey: "explicitEmptyPlacement")
            }
            if partial { rules.removeLast() }
            archive["regexRules"] = rules
            let legacy = try JSONSerialization.data(withJSONObject: archive)
            let queue = try DatabaseQueue(path: f.managed.appendingPathComponent("library.sqlite").path)
            try await queue.write { db in
                try db.execute(sql: "UPDATE storyPresetVersions SET snapshot=? WHERE id=?", arguments: [legacy, id])
            }
            let store = try LibraryStore(root: f.managed)
            let restored: StoryPresetVersion
            if reimport { restored = try await store.saveStoryPreset(input) }
            else { restored = try await store.storyPreset(id: id) }
            #expect(restored.presetRegexAuthorization == grant && restored.prefersBoundRegex)
            #expect(restored.entries == saved.entries && restored.sourceDocument == saved.sourceDocument)
            #expect(restored.regexRules.first { $0.scriptID == "off" }?.enabled == false)
            #expect(restored.activePresetRegexRules.isEmpty == (grant == false))
            if partial {
                let original = try JSONDecoder().decode(StoryPresetVersion.self, from: legacy)
                #expect(restored.regexRules == original.regexRules)
            } else {
                let pipeline = StoryRegexPipeline().addingPresetRules(restored.authorizingPresetRegex(true).activePresetRegexRules)
                #expect(pipeline.inspect(.promptHistory, to: "NEXT NO", placement: .action).text == "NEXT NO")
                #expect(pipeline.inspect(.promptHistory, to: "NEXT NO", placement: .narration).text == "reply NO")
                #expect(pipeline.editedSource("NEXT", placement: .narration) == "NEXT")
            }
            let again = try LibraryStore(root: f.managed)
            #expect(try await again.storyPreset(id: id) == restored)
            #expect(try await again.saveStoryPreset(input) == restored)
        }
    }

    @Test func oldUploadMirrorIsCleanedOnDiskWithoutResettingOrderEditsOrOriginalFile() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let duplicate = #"{"LogUpload":{"enabled":true,"url":"https://fixture.invalid/UPLOAD_COPY"},"FinalRequestProcessing":{"enabled":false,"script":"return request"}}"#
        let file = f.root.appendingPathComponent("archive.json")
        let data = Data(uploadSample.utf8)
        try data.write(to: file)
        let saved = try await f.service.importStoryPreset(from: file)
        var edited = try saved.selectingOrder(0)
        edited.entries[0].enabled = false
        edited.entries[0].content = duplicate
        let cleanSource = try #require(edited.sourceDocument)
        var archive = try #require(try JSONSerialization.jsonObject(with: cleanSource) as? [String: Any])
        var prompts = try #require(archive["prompts"] as? [[String: Any]])
        prompts[0]["content"] = duplicate
        archive["prompts"] = prompts
        edited.sourceDocument = try JSONSerialization.data(withJSONObject: archive)
        let legacy = try JSONEncoder().encode(edited)
        let queue = try DatabaseQueue(path: f.managed.appendingPathComponent("library.sqlite").path)
        let id = edited.summary.id
        try await queue.write { db in
            try db.execute(sql: "UPDATE storyPresetVersions SET snapshot=? WHERE id=?", arguments: [legacy, id])
        }
        let reopened = try LibraryStore(root: f.managed)
        let clean = try await reopened.storyPreset(id: id)
        #expect(clean.selectedOrderIndex == 0 && !clean.entries[0].enabled && clean.summary.id == id)
        #expect(!clean.entries[0].content.contains("UPLOAD_COPY") && clean.entries[0].content.contains("return request"))
        let bytes = try await queue.read { db in
            try Data.fetchOne(db, sql: "SELECT snapshot FROM storyPresetVersions WHERE id=?", arguments: [id])
        }
        let stored = try JSONDecoder().decode(StoryPresetVersion.self, from: try #require(bytes))
        #expect(stored == clean && stored.logUploadNotice?.hasAddress == true)
        let source = try #require(stored.sourceDocument)
        #expect(!String(decoding: source, as: UTF8.self).contains("UPLOAD_COPY"))
        #expect(!String(decoding: try stored.exportSillyTavernJSON(), as: UTF8.self).contains("UPLOAD_COPY"))
        #expect(try await f.service.importStoryPreset(from: file) == clean)
        #expect(try Data(contentsOf: file) == data)
    }

    // Reproduce Build 65's exact asymmetry: a sanitized extension, an enabled
    // serialized copy and a player-selected order different from the default.
    @Test func oldUnknownProcessorMirrorCannotReachTheWireAfterReopenEditOrSameFileImport() async throws {
        typealias Object = [String: Any]
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        var source = try #require(try JSONSerialization.jsonObject(with: Data(uploadSample.utf8)) as? Object)
        let extensionData = try #require((source["extensions"] as? Object)?["SPreset"] as? Object)
        let duplicate = String(decoding: try JSONSerialization.data(withJSONObject: extensionData, options: .sortedKeys), as: UTF8.self)
        var prompts = try #require(source["prompts"] as? [Object])
        prompts[0]["content"] = duplicate
        source["prompts"] = prompts
        let bytes = try JSONSerialization.data(withJSONObject: source, options: .sortedKeys)
        let file = f.root.appendingPathComponent("birch.json")
        try bytes.write(to: file)
        let fresh = try await f.service.importStoryPreset(from: file)
        var old = try fresh.selectingOrder(0)
        let id = old.summary.id
        old.entries[0].content = duplicate
        old.entries[0].forbidOverrides = true
        var reader = try StoryPresetJSONReader(bytes)
        old.sourceDocument = try reader.read().withoutConnectionSettings().encodedData()
        let legacy = try JSONEncoder().encode(old)
        let queue = try DatabaseQueue(path: f.managed.appendingPathComponent("library.sqlite").path)
        let reopened = try LibraryStore(root: f.managed)
        let service = LibraryService(store: reopened)
        for reimportFirst in [true, false] {
            try await queue.write { db in
                try db.execute(sql: "UPDATE storyPresetVersions SET snapshot=? WHERE id=?", arguments: [legacy, id])
            }
            let clean: StoryPresetVersion
            if reimportFirst { clean = try await service.importStoryPreset(from: file) }
            else { clean = try await reopened.storyPreset(id: id) }
            #expect(clean.selectedOrderIndex == 0 && clean.entries[0].enabled && clean.entries[0].forbidOverrides)
            #expect(clean.entries[0].content.contains("OtherProcessor") && !clean.entries[0].content.contains("LogUpload"))
            let stored = try await queue.read { db in
                try Data.fetchOne(db, sql: "SELECT snapshot FROM storyPresetVersions WHERE id=?", arguments: [id])
            }
            #expect(try JSONDecoder().decode(StoryPresetVersion.self, from: #require(stored)) == clean)
            var edit = clean
            edit.entries[0].content = duplicate
            let saved = try await service.editStoryPreset(edit, replacing: clean)
            #expect(saved.entries == clean.entries)
            let session = try await service.startStory(book: nil, roleKind: .original, roleName: "旅人", premise: "渡口", presetID: id)
            let config = StoryModelConfiguration(endpoint: try #require(URL(string: "https://fixture.invalid")), model: "fixture")
            let draft = try StoryGenerationBuilder.prepare(session: session, turns: [], preset: saved,
                action: "看向对岸", configuration: config, tavern: .init())
            for data in [draft.body, try old.exportSillyTavernJSON(), try saved.exportSillyTavernJSON(), try #require(saved.sourceDocument)] {
                let text = String(decoding: data, as: UTF8.self)
                #expect(text.contains("OtherProcessor") && !text.contains("PRIVATE_TOKEN") && !text.contains("LogUpload"))
            }
        }
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test func lexicalEvidenceExcludesCommentsAndStringsAndUsesHostModuleResolution() {
        let attachments = StoryPresetScriptScan.analyze(
            "import { appendFileContent } from '/scripts/chats.js';", rewriteTaskImports: true)
        #expect(attachments.dependencies.contains(.hostModule))
        #expect(!attachments.dependencies.contains(.unknownModule))
        let input = #"""
        // TavernHelper.ignored()
        /* import('https://fixture.invalid/ignored'); XBTasks.never(); */
        const hint = 'TavernHelper.example()';
        import { getContext } from '../../script.js';
        import('https://fixture.invalid/PRIVATE_MODULE');
        import(name);
        const ctx = SillyTavern.getContext();
        ctx.missingFromHost();
        TavernHelper.getVariables({type:'script'});
        TavernHelper.noKnownAPI?.('PRIVATE_VALUE');
        eventOn(tavern_events.MESSAGE_RECEIVED, fn);
        XBTasks.setProps('a', {});
        """#
        let scan = StoryPresetScriptScan.analyze(input, rewriteTaskImports: true)
        #expect(scan.eventNames == ["MESSAGE_RECEIVED"])
        #expect(scan.dependencies.isSuperset(of: [.hostModule, .unknownModule, .remoteModule, .tasks, .events, .variables]))
        #expect(scan.unmappedCalls == ["TavernHelper.noKnownAPI", "getContext().missingFromHost"])
        #expect(!String(describing: scan).contains("PRIVATE_"))
        #expect(!String(describing: scan).contains("fixture.invalid"))
        #expect(StoryPresetScriptScan.analyze("/* no close").hasIncompleteSyntax)
        #expect(StoryPresetScriptScan.analyze("const sample = 'fetch(url)'; // document.body").dependencies.isEmpty)
        let projected = StoryPresetScriptScan.analyze("""
            const active = SillyTavern.getContext();
            active.loadWorldInfo(name); active.renameChat(newName); active.sendStreamingRequest(value);
            active.openThirdPartyExtensionMenu(); active.getTokenCount(message);
            active.eventSource.on(tavern_events.MESSAGE_SWIPE_DELETED, update);
            active.unknownAction(); _.debounce(fn); Popper.createPopper(); element.css('color', null);
            """)
        #expect(projected.unmappedCalls == ["getContext().unknownAction"])
        #expect(projected.dependencies.isSuperset(of: [.worldBook, .chat, .model, .events]))
        #expect(projected.libraryNames == ["lodash / _", "Popper"])
        #expect(projected.eventNames == ["MESSAGE_SWIPE_DELETED"])
        let writes = StoryPresetScriptScan.analyze("""
            TavernHelper.savePreset('current', body);
            TavernHelper.saveMetadata();
            TavernHelper.updateTavernRegexesWith(fn, {scope:'session'});
            """)
        #expect(writes.apiNames == ["savePreset", "saveMetadata", "updateTavernRegexesWith"])
        #expect(writes.dependencies.isSuperset(of: [.chat, .preset, .regex]))
        #expect(writes.writeScopes == [.selectedPrompts, .sessionRegex, .chatMetadata])
        #expect(writes.unmappedCalls.isEmpty)
        let manager = StoryPresetScriptScan.analyze("getPresetManager().savePreset();")
        #expect(manager.writeScopes == [.selectedPrompts])
        let context = StoryPresetScriptScan.analyze("getContext().updateTavernRegexesWith(fn);")
        #expect(context.unmappedCalls == ["getContext().updateTavernRegexesWith"] && context.writeScopes.isEmpty)
        #expect(StoryPresetScriptScan.analyze("/* TavernHelper.savePreset() */").writeScopes.isEmpty)
    }

    @Test func taskDispatchMatchesHostButtonsBootAndNativeModelGates() async throws {
        var version = try preset()
        let report = try await Report.analyze(version, settings: allOn)
        let rows = report.items
        try #require(rows.count >= 6)
        #expect(report.triggerCounts[.boot] == 3 && report.triggerCounts[.interval] == 2)
        #expect(rows[0].automaticCandidate && rows[0].interval?.interval == 3)
        #expect(rows[1].gates == [.manualOnly] && rows[1].triggers == [.manual])
        #expect(rows[2].automaticCandidate && rows[2].triggers == [.boot, .manual])
        #expect(rows[3].kind == .template && rows[3].automaticCandidate)
        #expect(rows[4].gates == [.noTiming] && rows[5].gates == [.noHandler])
        version.scheduledTasks[0].automaticModelCallsAllowed = false
        version.scheduledTasks[3].automaticModelCallsAllowed = false
        let deniedTasks = try await Report.analyze(version, settings: allOn)
        #expect(deniedTasks.items[0].gates == [.noApproval] && deniedTasks.items[3].gates == [.noApproval])
        version.scheduledTasks[0].automaticModelCallsAllowed = true
        version.scheduledTasks[0].assignedProfileID = UUID()
        version.scheduledTasks[3].automaticModelCallsAllowed = true
        let after = try await Report.analyze(version, settings: allOn)
        #expect(after.items[0].automaticCandidate && after.items[3].automaticCandidate)
        #expect(version.scheduledTasks[0].autoRunsInBrowser)
        #expect(version.scheduledTasks[3].permitsScheduledModelCall)
        let index = try #require(version.scheduledTasks.firstIndex { $0.helperScriptJSON != nil })
        version.scheduledTasks[index].buttonActivated = false
        version.scheduledTasks[index].triggerTiming = "after_ai"
        version.scheduledTasks[index].interval = 1
        let helper = version.scheduledTasks[index]
        let pair = StoryTurn(id: UUID(), sequence: 1, action: "A", narration: "B")
        #expect(helper.startsBrowserWithHost && helper.messageInterval == nil && !helper.isDue(after: [pair]))
        for event in ["chat_changed", "plugin_init", "app_ready"] {
            version.scheduledTasks[1].triggerTiming = event
            let button = version.scheduledTasks[1]
            #expect(!button.startsBrowserWithHost && !button.autoRunsInBrowser)
            let checked = try await Report.analyze(version, settings: allOn)
            #expect(checked.items[1].triggers == [.manual] && checked.items[1].gates == [.manualOnly])
            #expect(checked.items[2].triggers == [.boot, .manual] && checked.items[2].automaticCandidate)
            #expect(checked.items[index].triggers == [.boot, .manual] && checked.items[index].interval == nil)
        }
        version.scheduledTasks[1].buttonActivated = false
        version.scheduledTasks[1].commands = "<<taskjs>>TavernHelper.saveMetadata();<</taskjs>>"
        let review = try await Report.analyze(version, settings: allOn)
        #expect(review.items[1].automaticCandidate && review.items[1].needsReview)
        #expect(review.items[1].scan.writeScopes == [.chatMetadata])
    }

    @Test func helperFoldersAndProjectionNeverExposePrivateValuesOrClaimExecution() async throws {
        let report = try await Report.analyze(preset(), settings: allOn)
        let helpers = report.items.filter { $0.kind == .helper }
        try #require(helpers.count == 2)
        #expect(report.helperVariableCount == 1)
        #expect(helpers[0].scriptDataCount == 1 && helpers[0].buttonCount == 1)
        #expect(helpers[0].automaticCandidate && helpers[0].scan.eventNames == ["CHAT_CHANGED"])
        #expect(helpers[1].gates.contains(.disabled) && !helpers[1].automaticCandidate)
        #expect(!String(describing: report).contains("PRIVATE_"))
        let off = try await Report.analyze(preset(), settings: allOff)
        #expect(off.items.filter { $0.kind == .helper }.allSatisfy { $0.gates.contains(.masterOff) })
    }

    @Test func processorAndToolReportsUseActiveCodeBeforeFallbackForm() async throws {
        let report = try await Report.analyze(preset(), settings: allOn)
        let code = try #require(report.items.first { $0.kind == .toolCode })
        let form = try #require(report.items.first { $0.kind == .toolForm })
        let ref = try #require(report.items.first { $0.kind == .toolReference })
        #expect(code.hasFallbackForm && code.scan.unmappedCalls.isEmpty)
        #expect(form.scan.dependencies.isSuperset(of: [.worldBook, .variables]))
        #expect(ref.gates == [.noHandler, .disabled, .invalidTool])
        #expect(report.items.first { $0.kind == .formatter }?.gates == [.processorOff])
        #expect(report.items.first { $0.kind == .output }?.scan.libraryNames == ["YAML"])
        #expect(report.items.first { $0.kind == .finalRequest }?.automaticCandidate == true)
        #expect(report.otherEnabledProcessors == 1)
        let off = try await Report.analyze(preset(), settings: allOff)
        #expect(off.items.first { $0.kind == .toolCode }?.gates == [.masterOff, .directTransport, .toolModeOff])
        #expect(off.items.first { $0.kind == .output }?.gates == [.masterOff, .directTransport])
    }

    @Test func displayDependenciesAreIsolatedFromBareReplacementProse() async throws {
        let imported = try preset()
        let allowedByDefault = try await Report.analyze(imported, settings: allOn)
        #expect(allowedByDefault.items.filter { $0.kind == .display && $0.gates.contains(.presetRegexNotAllowed) }.isEmpty)
        let revoked = try await Report.analyze(imported.authorizingPresetRegex(false), settings: allOn)
        #expect(revoked.items.filter { $0.kind == .display && $0.gates.contains(.presetRegexNotAllowed) }.count == 2)
        let off = try await Report.analyze(imported.authorizingPresetRegex(true), settings: allOff)
        let cards = off.items.filter { $0.kind == .display }
        try #require(cards.count == 2)
        #expect(cards[0].scan.dependencies.isSuperset(of: [.parentFrame, .dom, .slash]))
        #expect(cards[0].gates == [.renderingOff, .interactionOff])
        #expect(cards[1].gates == [.renderingOff, .disabled])
        #expect(off.dependencyCounts[.parentFrame] == 1)
        #expect(off.items.allSatisfy { !$0.automaticCandidate })
    }

    @Test func triggerProbeSharesVisibleMessageIntervalsAndHandlesIntBoundary() throws {
        var task = try #require(try preset().scheduledTasks.first)
        task.assignedProfileID = UUID()
        task.automaticModelCallsAllowed = true
        let previous = StoryTurn(id: UUID(), sequence: 1, action: "A", narration: "B")
        let last = StoryTurn(id: UUID(), sequence: 2, action: "C", narration: "D")
        let hidden = StoryTurn(id: UUID(), sequence: 3, action: "E", narration: "", envelope: .init(kind: .user, hidden: true))
        let probe = try #require(StoryPresetInterval(task))
        #expect(probe.matches(previous: 2, user: true, reply: true) && task.isDue(after: [previous, last]))
        #expect(!probe.matches(previous: 2, user: false, reply: false) && !task.isDue(after: [previous, hidden]))
        #expect(!probe.matches(previous: -1, user: true, reply: true))
        task.interval = Int.max
        let long = try #require(StoryPresetInterval(task))
        #expect(long.matches(previous: Int.max - 2, user: true, reply: true))
        #expect(!long.matches(previous: Int.max, user: true, reply: true))
        task.floorType = "assistant"
        task.triggerTiming = "after_user"
        #expect(StoryPresetInterval(task) == nil && !task.isDue(after: [previous, last]))
    }

    @Test func correctionReopensPreservesOriginalAndRejectsAStaleVersion() async throws {
        let fixture = try EPUBLibraryFixture()
        defer { fixture.remove() }
        let file = fixture.root.appendingPathComponent("schedule.json")
        try Data(sample.utf8).write(to: file)
        let original = try await fixture.service.importStoryPreset(from: file)
        var update = original
        let first = try #require(original.scheduledTasks.first)
        let corrected = try #require(first.correctingSchedule(every: 7, floor: "assistant", timing: "after_ai"))
        #expect(corrected.requiresModelBinding && !corrected.automaticModelCallsAllowed && corrected.commands == first.commands)
        #expect(first.correctingSchedule(every: 0, floor: "user", timing: "after_user") == nil)
        #expect(original.scheduledTasks[1].correctingSchedule(every: 7, floor: "all", timing: "after_ai") == nil)
        update.scheduledTasks[0] = corrected
        let saved = try await fixture.service.editStoryPreset(update, replacing: original)
        let reopened = try LibraryStore(root: fixture.managed)
        #expect(try await reopened.storyPreset(id: original.summary.id) == saved)
        let exported = try StoryPresetParser.parse(saved.exportSillyTavernJSON(), fallbackName: "fixture")
        #expect(exported.scheduledTasks.first?.interval == 7 && exported.scheduledTasks.first?.floorType == "assistant")
        #expect(try Data(contentsOf: file) == Data(sample.utf8))
        await #expect(throws: StoryPresetStorageError.self) {
            try await fixture.service.editStoryPreset(original, replacing: original)
        }
    }

    @Test func compressedNamesAreOptionalStaticEvidenceEvenForDisabledHelpers() async throws {
        var version = try preset()
        let index = try #require(version.scheduledTasks.firstIndex { $0.helperScriptJSON != nil })
        let literal = "H4sIAAAAAAACChXIMQ9FMBQG0L9iZLGZumGSeCQk5kY/NJLel6+X8O+l4zkj/W0Vs5wIZVRLjXlhsh3aSFA8mkTsPirY25WSwgeHB66tS/kjpJkOS7hFeIKmHfrxot9ek3XT8KvMB+PaGoNmAAAA"
        let second = "H4sIAAAAAAACCgvPL8pOLTJSUElLLUnOUEguLS7Jz40vSk3PLC5JLfJNTC7Kt1bQ11IIK01V0NJXSE8tCc8vyklJys/P1tAEAAY7TnE9AAAA"
        var task = version.scheduledTasks[index]
        task.disabled = true
        task.commands = "<<taskjs>>DecompressionStream('gzip'); let a = '\(literal)', b = \"\(second)\";<</taskjs>>"
        version.scheduledTasks[index] = task
        let report = try await Report.analyze(version, settings: allOn)
        let item = try #require(report.items.first { $0.kind == .helper && $0.index == index })
        #expect(item.hasGzipWrapper && item.needsReview && item.gates.contains(.disabled))
        #expect(item.scan.apiNames.isEmpty)
        let result = try await StoryPresetCompressedScan.analyze(task)
        #expect(result.decoded == 2 && result.unreadable == 0)
        #expect(result.hostNames == ["getContext", "registerMacro", "getWorldbook"])
        #expect(result.libraryNames == ["DOMPurify", "JSON5", "Vue"])
        #expect(result.browserNames == ["indexedDB", "SharedWorker"])
        #expect(!String(describing: result).contains("PrivateToken"))
        #expect(StoryTavernHelperGzip.unpack(literal, in: task) == nil)
    }

    @Test func compressedInspectorRejectsNonUTF8TruncatedOrJoinedMembersAndDynamicSources() async throws {
        let version = try preset()
        var task = try #require(version.scheduledTasks.first { $0.helperScriptJSON != nil })
        let literal = "H4sIAAAAAAAACguuzCvJSC3JTFZIr8osAACnuNSODgAAAA=="
        let gzip = try #require(Data(base64Encoded: literal))
        let joined = (gzip + gzip).base64EncodedString()
        task.commands = "DecompressionStream('gzip'); '\(joined)'; \"H4sI\"; '\(literal) ' ; 'H4sIAAAAAAACCvv/DwCWMPiIAgAAAA=='; \(literal)"
        let failed = try await StoryPresetCompressedScan.analyze(task)
        #expect(failed.unreadable == 3 && failed.decoded == 0)
        task.helperScriptJSON = nil
        let other = try await StoryPresetCompressedScan.analyze(task)
        #expect(other.decoded == 0 && other.unreadable == 0)
    }

    @Test func extensionMacroRegistrationsAreRecognizedAsHostReferences() {
        let scan = StoryPresetScriptScan.analyze("""
            import { macros } from '/scripts/macros/macro-system.js';
            const ctx = SillyTavern.getContext();
            ctx.registerMacro("PRIVATE", fn); ctx.unregisterMacro("PRIVATE");
            substituteParamsExtended(text); TavernHelper.substituteMacros(text);
            """, rewriteTaskImports: true)
        #expect(scan.dependencies.contains(.hostModule))
        #expect(scan.dependencies.contains(.prompts))
        #expect(scan.apiNames.isSuperset(of: ["registerMacro", "unregisterMacro", "substituteParamsExtended", "substituteMacros"]))
        #expect(scan.unmappedCalls.isEmpty)
    }
}
