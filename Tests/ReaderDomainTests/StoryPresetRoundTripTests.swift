import Foundation
import Testing
@testable import ReaderDomain

struct StoryPresetRoundTripTests {
    private let seasonal = #"""
    {"name":"Twin","prompts":[{"identifier":"lamp","content":"first"},{"identifier":"chatHistory","marker":true}],
     "prompt_order":[{"character_id":42,"order":[{"identifier":"lamp","enabled":false},{"identifier":"chatHistory","enabled":true}]},
       {"character_id":100001,"order":[{"identifier":"lamp","enabled":true},{"identifier":"chatHistory","enabled":true}]}],
     "extensions":{
       "wardrobe":{"active":"cool","layers":{"cool":{"lamp":"first"},"warm":{"lamp":"second"}},
         "overrides":{"cool":{},"private":"storedOnly"},"script":"originalScript","id":18446744073709551619,
         "profile":{"api_key":"hiddenKey","endpoint":"https://fixture.invalid/private","choice":true}},
       "other":{"note":"unrelatedSettings"},"tavern_helper":{"variables":{"lamp":"separateVariables"}},
       "preset_allowed_regex":{"openai":["Twin"]},
       "regex_scripts":[{"id":"one","findRegex":"/first/g","replaceString":"first!","placement":[2],"markdownOnly":true},
         {"id":"two","disabled":true,"findRegex":"/first/g","replaceString":"never","placement":[2],"markdownOnly":true}]}}
    """#

    // The visible import choice applies once to this version. A later tap on
    // the picker must preserve a refusal, even from another window or launch.
    @Test func firstImportAndManualSelectionRespectPresetRegexDecisions() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root)
        let service = LibraryService(store: store)
        let file = root.appendingPathComponent("Twin.json")
        try Data(seasonal.utf8).write(to: file)
        let initial = try await service.importStoryPreset(from: file, allowNewRegex: true)
        #expect(initial.presetRegexAuthorization == true)
        #expect(initial.activePresetRegexRules.map(\.enabled) == [true, false])
        let same = try await service.importStoryPreset(from: file, allowNewRegex: false)
        #expect(same == initial)
        let revoked = try await service.editStoryPreset(initial.authorizingPresetRegex(false), replacing: initial)
        let reopened = LibraryService(store: try LibraryStore(root: root))
        let kept = try await reopened.importStoryPreset(from: file, allowNewRegex: true)
        let selected = try await reopened.storyPresetForPlayerSelection(id: kept.summary.id, allowNewRegex: true)
        #expect(selected == revoked && selected.activePresetRegexRules.isEmpty)

        try Data(seasonal.replacingOccurrences(of: "first", with: "next").utf8).write(to: file)
        let other = try await reopened.importStoryPreset(from: file, allowNewRegex: false)
        #expect(other.summary.id != initial.summary.id && other.summary.name == initial.summary.name)
        #expect(other.presetRegexAuthorization == false && other.activePresetRegexRules.isEmpty)
        try Data(seasonal.replacingOccurrences(of: "first", with: "older").utf8).write(to: file)
        let legacy = try await reopened.importStoryPreset(from: file, allowNewRegex: nil)
        let stillPending = try await reopened.store.storyPreset(id: legacy.summary.id)
        #expect(stillPending.presetRegexAuthorization == nil && stillPending.activePresetRegexRules.map(\.enabled) == [true, false])
        let chosen = try await reopened.storyPresetForPlayerSelection(id: legacy.summary.id, allowNewRegex: true)
        #expect(chosen == stillPending.authorizingPresetRegex(true))
        let readAgain = try await reopened.store.storyPreset(id: chosen.summary.id)
        #expect(readAgain == chosen && readAgain.activePresetRegexRules.map(\.enabled) == [true, false])
    }

    @Test func oldPresetRetainsEditedPromptsAndLocalConsentIsNotSharedByNameOrExport() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(root: root)
        let service = LibraryService(store: store)
        let parsed = try StoryPresetParser.parse(Data(seasonal.utf8), fallbackName: "A")
        var previous = parsed
        previous.promptExtensionFields = nil
        previous.entries[0].content = "player edit"
        let migrated = try await store.saveStoryPreset(previous)
        #expect(migrated.entries[0].content == "player edit" && migrated.promptExtensionFields == parsed.promptExtensionFields)
        #expect(migrated.presetRegexAuthorization == nil && migrated.activePresetRegexRules.map(\.enabled) == [true, false])
        #expect(migrated.regexRules.map(\.enabled) == [true, false])
        let denied = try await service.editStoryPreset(migrated.authorizingPresetRegex(false), replacing: migrated)
        #expect(denied.activePresetRegexRules.isEmpty)
        let allowed = try await service.editStoryPreset(denied.authorizingPresetRegex(true), replacing: denied)
        let switched = try await service.editStoryPreset(allowed, replacing: allowed, selectingOrder: 0)
        #expect(switched.activePresetRegexRules == migrated.regexRules && switched.entries[0].content == "player edit")
        let reopened = try LibraryStore(root: root)
        let saved = try await reopened.storyPreset(id: migrated.summary.id)
        #expect(saved == switched)
        let reimported = try await reopened.saveStoryPreset(parsed)
        #expect(reimported == switched)
        let untrusted = try StoryPresetParser.parse(saved.exportSillyTavernJSON(), fallbackName: "B")
        #expect(untrusted.summary.name == saved.summary.name && untrusted.summary.id != saved.summary.id)
        #expect(untrusted.presetRegexAuthorization == nil && untrusted.activePresetRegexRules.map(\.enabled) == [true, false])
        let twin = try await store.saveStoryPreset(untrusted)
        #expect(twin.activePresetRegexRules.map(\.enabled) == [true, false])
        let revoked = try await service.editStoryPreset(saved.authorizingPresetRegex(false), replacing: saved)
        let afterCommand = try await reopened.updateStoryPresetEntryEnabled(presetID: saved.summary.id,
                                                                          identifier: "lamp", enabled: true)
        #expect(revoked.presetRegexAuthorization == false && afterCommand.activePresetRegexRules.isEmpty)
        #expect(afterCommand.presetRegexAuthorization == false && afterCommand.regexRules == migrated.regexRules)
        do {
            _ = try await service.editStoryPreset(allowed, replacing: saved)
            Issue.record("A stale page restored an authorization revoked elsewhere")
        } catch StoryPresetStorageError.changed {}
    }

    @Test func promptPackEditsPreservePrivateSiblingsAndRejectMixedAuthorityChanges() throws {
        var preset = try StoryPresetParser.parse(Data(seasonal.utf8), fallbackName: "A")
        let projection = preset.promptExtensionsForHost
        #expect(Set(projection.keys) == ["wardrobe"])
        let encoded = String(decoding: try JSONSerialization.data(withJSONObject: projection), as: UTF8.self)
        #expect(encoded.contains("first") && encoded.contains("second"))
        for hidden in ["hiddenKey", "storedOnly", "originalScript", "fixture.invalid", "separateVariables", "unrelatedSettings"] {
            #expect(!encoded.contains(hidden))
        }
        let prior = preset
        for patch: [String: Any] in [
            ["wardrobe": ["active": "warm"], "other": ["note": "overwritten"]],
            ["wardrobe": ["active": "warm", "settings": ["token": "never"]] as [String: Any]],
            ["wardrobe": ["script": "run()"]], ["preset_allowed_regex": ["openai": ["Twin"]]],
            ["wardrobe": ["__proto__": ["enabled": true]]]
        ] {
            #expect(throws: StoryPresetStorageError.self) { try preset.applyPromptExtensionChanges(patch) }
            #expect(preset == prior)
        }
        try preset.applyPromptExtensionChanges(["wardrobe": [
            "active": "warm", "overrides": ["cool": ["lamp": "edited"]]
        ] as [String: Any]])
        let output = try preset.exportSillyTavernJSON()
        let text = String(decoding: output, as: UTF8.self)
        for retained in ["storedOnly", "originalScript", "unrelatedSettings", "18446744073709551619", "separateVariables"] {
            #expect(text.contains(retained))
        }
        let check = try StoryPresetParser.parse(output, fallbackName: "B")
        #expect(check.promptExtensionFields == preset.promptExtensionFields)
        #expect(check.entries == prior.entries && check.regexRules == prior.regexRules)
    }

    @Test func exportMirrorsChangedSwitchesWithoutRewritingOtherOrdersOrUneditedDefinitions() throws {
        let document = #"""
        {"prompts":[{"identifier":"one","enabled":true,"content":"first"},
                    {"identifier":"two","content":"second"},{"identifier":"shared","enabled":true,"content":"both"},
                    {"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":42,"order":[{"identifier":"shared","enabled":true},{"identifier":"chatHistory","enabled":true}]},
            {"character_id":100001,"order":[{"identifier":"one","enabled":true},{"identifier":"two","enabled":false},
                                             {"identifier":"shared","enabled":true},{"identifier":"chatHistory","enabled":true}]}]}
        """#
        let original = Data(document.utf8)
        var preset = try StoryPresetParser.parse(original, fallbackName: "Modes")
        #expect(try preset.exportSillyTavernJSON() == original)
        for i in preset.entries.indices where !preset.entries[i].isHistory { preset.entries[i].enabled.toggle() }
        var reader = try StoryPresetJSONReader(preset.exportSillyTavernJSON())
        let root = try #require(try reader.read().object)
        let definitions = try #require(root["prompts"]?.array)
        #expect(definitions.map { $0.object?["enabled"]?.bool } == [false, true, true, nil])
        let groups = try #require(root["prompt_order"]?.array)
        #expect(groups[0].object?["order"]?.array?.first?.object?["enabled"]?.bool == true)
        #expect(groups[1].object?["order"]?.array?.compactMap { $0.object?["enabled"]?.bool } == [false, true, false, true])
        let other = try preset.selectingOrder(0)
        #expect(other.entries.first?.enabled == true)
        #expect(try other.selectingOrder(1).entries == preset.entries)
        for i in preset.entries.indices where !preset.entries[i].isHistory { preset.entries[i].enabled.toggle() }
        #expect(try preset.exportSillyTavernJSON() == original)
    }

    @Test func protectedControllerRowsFollowStableIDsOnReorderAndCannotBeSilentlyReassigned() throws {
        let json = #"""
        {"prompts":[{"identifier":"lamp","content":"first"}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"lamp","enabled":true}]}],
         "extensions":{
           "other":{"lamp":"ordinary preference","extra":"unrelated"},
           "wardrobe":{"active":"cool","layers":{"cool":{"lamp":"first"}},
             "rows":[{"id":"a","label":"old","private":"hiddenA"},{"id":"b","label":"two","private":"hiddenB"}],
             "anonymous":[{"label":"old","private":"hiddenC"},{"label":"other"}],
             "options":{"details":{"color":"red","private":"hiddenD"}},"provider":"hiddenE","numbers":[1,2]}}}
        """#
        var preset = try StoryPresetParser.parse(Data(json.utf8), fallbackName: "Array")
        #expect(Set(preset.promptExtensionsForHost.keys) == ["wardrobe"])
        let visible = try JSONSerialization.data(withJSONObject: preset.promptExtensionsForHost)
        #expect(!String(decoding: visible, as: UTF8.self).contains("hidden"))
        try preset.applyPromptExtensionChanges(["wardrobe": [
            "rows": [["id": "b", "label": "second"], ["id": "new"], ["id": "a", "label": "first"]],
            "anonymous": [["label": "other"], ["label": "old"]], "numbers": [3, 1, 1, 2]
        ] as [String: Any]])
        let saved = try JSONDecoder().decode(StoryPresetVersion.self, from: JSONEncoder().encode(preset))
        var reader = try StoryPresetJSONReader(saved.exportSillyTavernJSON())
        let space = try #require(try reader.read().object?["extensions"]?.object?["wardrobe"]?.object)
        let rows = try #require(space["rows"]?.array)
        #expect(rows.map { $0.object?["id"]?.string } == ["b", "new", "a"])
        #expect(rows.map { $0.object?["label"]?.string } == ["second", nil, "first"])
        #expect(rows.map { $0.object?["private"]?.string } == ["hiddenB", nil, "hiddenA"])
        #expect(space["anonymous"]?.array?.map { $0.object?["private"]?.string } == [nil, "hiddenC"])
        #expect(space["numbers"]?.array?.compactMap(\.integer) == [3, 1, 1, 2])
        for var edit: [String: Any] in [
            ["rows": [["id": "a"], ["id": "a"], ["id": "b"]]], ["rows": [["id": "b"]]],
            ["anonymous": [["label": "edited"]]], ["options": ["color": "blue"]],
            ["options": "replaced"], ["provider": ["name": "other"]]
        ] {
            edit["active"] = "warm"
            var attempt = saved
            do {
                try attempt.applyPromptExtensionChanges(["wardrobe": edit])
                Issue.record("A protected row was lost or reassigned")
            } catch StoryPresetStorageError.protectedExtensionEdit {}
            #expect(attempt == saved)
        }
    }

    private let source = #"""
    {"name":"Fixture","opaque":{"integer":18446744073709551619,"decimal":4.00,"ext":[null,true]},
     "prompts":[{"identifier":"line","content":"start","future":{"one":7},"forbid_overrides":true},
                {"identifier":"other","role":"user","content":"dormant"},
                {"identifier":"divider","content":"---"},
                {"identifier":"chatHistory","marker":true}],
     "prompt_order":[{"character_id":42,"order":[{"identifier":"line","enabled":false},{"identifier":"chatHistory","enabled":true}]},
                     {"character_id":100001,"custom":8,"order":[{"identifier":"line","enabled":true,"vendor":true},
                       {"identifier":"divider","enabled":true},{"identifier":"chatHistory","enabled":true}]}]}
    """#

    @Test func presetOrderArchivePreservesOpaqueNumbersRowsAndEdits() throws {
        let bytes = Data(source.utf8)
        var version = try StoryPresetParser.parse(bytes, fallbackName: "fallback")
        #expect(try version.exportSillyTavernJSON() == bytes)
        #expect(version.selectedOrderIndex == 1)
        #expect(version.orderGroups.map(\.characterID) == [42, 100001])
        #expect(version.unassignedEntries.map(\.identifier) == ["other"])
        #expect(version.entries.map(\.identifier) == ["line", "chatHistory"])
        version.entries[0] = .init(identifier: "line", name: "edit", role: "assistant", enabled: true,
                                    content: "changed", isHistory: false, injectionDepth: 9, forbidOverrides: true)
        version.addToOrder(identifier: "other")
        #expect(version.entries.last?.enabled == false)
        version.entries.swapAt(0, 2)
        let exported = try version.exportSillyTavernJSON()
        let text = String(decoding: exported, as: UTF8.self)
        #expect(text.contains("18446744073709551619") && text.contains("4.00"))
        #expect(text.contains(#""vendor":true"#) && text.contains(#""future":{"one":7}"#))
        var reader = try StoryPresetJSONReader(exported)
        let groups = try #require(try reader.read().object?["prompt_order"]?.array)
        let ids = groups[1].object?["order"]?.array?.compactMap { $0.object?["identifier"]?.string }
        #expect(ids == ["other", "divider", "chatHistory", "line"])
        let second = try version.selectingOrder(0)
        #expect(second.summary.id == version.summary.id && second.entries.first?.enabled == false)
        #expect(second.entries.first?.content == "changed" && second.entries.first?.forbidOverrides == true)
        let restored = try second.selectingOrder(1)
        #expect(restored.entries == version.entries)
    }

    @Test func presetOrderEditsReopenAndRejectStaleUpdates() async throws {
        let fixture = try EPUBLibraryFixture()
        defer { fixture.remove() }
        let file = fixture.root.appendingPathComponent("orders.json")
        try Data(source.utf8).write(to: file)
        let original = try await fixture.service.importStoryPreset(from: file)
        let changed = try await fixture.service.editStoryPreset(original, replacing: original, selectingOrder: 0)
        #expect(changed.summary.id == original.summary.id)
        #expect(changed.selectedOrderIndex == 0)
        let reopened = try LibraryStore(root: fixture.managed)
        let stored = try await reopened.storyPreset(id: original.summary.id)
        #expect(stored == changed)
        await #expect(throws: StoryPresetStorageError.self) {
            try await fixture.service.editStoryPreset(original, replacing: original)
        }
        #expect(try await fixture.service.importStoryPreset(from: file) == changed)
        #expect(try Data(contentsOf: file) == Data(source.utf8))
    }

    @Test func v5ReimportOnlyAddsMissingEmptyInputTemplate() async throws {
        let fixture = try EPUBLibraryFixture()
        defer { fixture.remove() }
        let file = fixture.root.appendingPathComponent("v5.json")
        let document = #"""
        {"name":"V5","send_if_empty":"  Next {{user}}  ",
        "extensions":{"regex_scripts":[{"id":"A","findRegex":"/a/g","replaceString":"b","markdownOnly":true}],
          "SPreset":{"RegexBinding":{"regexes":[{"id":"A","findRegex":"/a/g","replaceString":"b","markdownOnly":true,"disabled":true}]}},
          "tavern_helper":{"scripts":[{"id":"helper","name":"H","enabled":true,"content":"inert"}]}},
        "prompts":[{"identifier":"line","content":"original"},{"identifier":"other","content":"dormant"},
                   {"identifier":"chatHistory","marker":true}],
        "prompt_order":[{"character_id":42,"order":[{"identifier":"line","enabled":false},{"identifier":"chatHistory","enabled":true}]},
                        {"character_id":100001,"order":[{"identifier":"line","enabled":true},{"identifier":"chatHistory","enabled":true}]}]}
        """#
        let bytes = Data(document.utf8)
        try bytes.write(to: file)
        var legacy = try StoryPresetParser.parse(bytes, fallbackName: "v5")
        let replacement = try #require(legacy.chatFormat?.sendIfEmpty)
        legacy.snapshotRevision = 5
        legacy.chatFormat?.sendIfEmpty = nil
        legacy.chatFormat?.continueNudge = "edited nudge"
        legacy.entries[0] = .init(identifier: "line", role: "assistant", enabled: true, content: "edited", isHistory: false)
        let original = try await fixture.store.saveStoryPreset(legacy)
        let switched = try await fixture.service.editStoryPreset(original, replacing: original, selectingOrder: 0)
        #expect(switched.snapshotRevision == 5 && switched.selectedOrderIndex == 0)
        #expect(switched.chatFormat?.sendIfEmpty == nil)
        var edited = try switched.selectingRegexBinding(true)
        edited.removeFromOrder(identifier: "line")
        edited.addToOrder(identifier: "other")
        try #require(edited.entries.map(\.identifier) == ["chatHistory", "other"])
        edited.entries.swapAt(0, 1)
        edited.entries[0].enabled = true
        let helper = try #require(edited.scheduledTasks.firstIndex { $0.id == "helper" })
        edited.scheduledTasks[helper].assignedProfileID = UUID()
        edited.scheduledTasks[helper].automaticModelCallsAllowed = true
        let saved = try await fixture.service.editStoryPreset(edited, replacing: switched)
        let exported = try saved.exportSillyTavernJSON()
        var expected = saved
        expected.snapshotRevision = 6
        expected.chatFormat?.sendIfEmpty = replacement
        let upgraded = try await fixture.service.importStoryPreset(from: file)
        #expect(upgraded == expected)
        #expect(upgraded.prefersBoundRegex && upgraded.unassignedEntries.contains { $0.identifier == "line" })
        #expect(try upgraded.exportSillyTavernJSON() == exported)
        #expect(try await fixture.service.importStoryPreset(from: file) == expected)
        let reopened = try LibraryStore(root: fixture.managed)
        #expect(try await reopened.storyPreset(id: original.summary.id) == expected)
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test func presetExtensionsRoundTripWithoutConnectionAuthority() throws {
        let fixture = #"""
        {"api_key":"PRIVATE_A","prompts":[{"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100000,"order":[],"xiaobai_ext":{"scheduledTasks":[
            {"id":"white","name":"Main","interval":1,"x":{"extra":42,"presetStart":true,
             "LittleWhiteBox":{"api":{"url":"https://private.invalid","key":"PRIVATE_B"},
             "tpl":{"scaffold":[{"role":"user","text":"example","futureHint":777}]},"gen":{"temperature":0.8}}}}]}},
           {"character_id":100001,"order":[{"identifier":"chatHistory","enabled":true}]}],
         "extensions":{"tavern_helper":{"variables":{"theme":"paper","token":"PRIVATE_C"},
             "scripts":[{"type":"folder","enabled":false,"children":[{"id":"helper","name":"H","enabled":true,
             "data":{"payload":[42],"custom_url":"PRIVATE_D","nested":{"apiKey":"PRIVATE_E"}},"content":"inert"}]}]},
           "SPreset":{"ToolBindings":{"T":{"code":"inert","form":{"enabled":true},"valid":true}},
              "OutputPreprocessing":{"enabled":true,"script":"kept"},
              "FinalRequestProcessing":{"enabled":true,"script":"also kept"},
              "LogUpload":{"enabled":true,"url":"PRIVATE_F"}}}}
        """#
        var preset = try StoryPresetParser.parse(Data(fixture.utf8), fallbackName: "Fixture")
        #expect(preset.removedConnectionSettings)
        #expect(preset.scheduledTasks.map(\.id) == ["white", "helper"])
        let task = try #require(preset.scheduledTasks.first)
        let helper = try #require(preset.scheduledTasks.last)
        #expect(task.requiresModelBinding && task.assignedProfileID == nil && task.automaticModelCallsAllowed)
        #expect(task.presetStart && task.taskExtensionJSON?.contains("temperature") == true)
        #expect(helper.disabled && helper.helperScriptJSON?.contains("payload") == true)
        let helperExport = try StoryCustomScheduledTaskStore.exportTaskJSON(helper)
        #expect(try StoryCustomScheduledTaskStore.importTaskJSON(helperExport) == [helper])
        #expect(preset.helperVariablesJSON?.contains("paper") == true)
        #expect(preset.toolBindingsJSON?.contains("inert") == true)
        #expect(preset.spresetJSON?.contains("also kept") == true && preset.spresetJSON?.contains("LogUpload") == false)
        let exposed = [task.taskExtensionJSON, helper.helperScriptJSON, preset.helperVariablesJSON, preset.toolBindingsJSON,
                       preset.spresetJSON].compactMap { $0 }.joined()
        #expect(!exposed.contains("PRIVATE_") && !exposed.contains("private.invalid"))
        preset.scheduledTasks[0].assignedProfileID = UUID()
        preset.scheduledTasks[0].automaticModelCallsAllowed = true
        preset.scheduledTasks[0].interval = 12
        let bytes = try preset.exportSillyTavernJSON()
        let exported = String(decoding: bytes, as: UTF8.self)
        #expect(!exported.contains("PRIVATE_") && !exported.contains("private.invalid"))
        #expect(!exported.contains("assignedProfileID") && !exported.contains("automaticModelCallsAllowed"))
        #expect(exported.contains(#""futureHint":777"#))
        let imported = try StoryPresetParser.parse(bytes, fallbackName: "Fixture")
        #expect(imported.scheduledTasks.first?.interval == 12)
        #expect(imported.scheduledTasks.first?.requiresModelBinding == true)
        #expect(imported.scheduledTasks.first?.automaticModelCallsAllowed == true)
    }

    @Test func presetTaskScheduleUsesVisibleMessageBoundaries() {
        var task = StoryPresetScheduledTask(id: "timer", name: "task", commands: "", interval: 3, floorType: "all",
                                            triggerTiming: "any_message", disabled: false, buttonActivated: false,
                                            autoEnabled: true, extractRegex: "", scaffold: [])
        let a = StoryTurn(id: UUID(), sequence: 1, action: "a", narration: "b")
        let b = StoryTurn(id: UUID(), sequence: 2, action: "c", narration: "d")
        let hidden = StoryTurn(id: UUID(), sequence: 3, action: "", narration: "system", envelope: .init(kind: .system))
        #expect(!task.isDue(after: [a]))
        #expect(task.isDue(after: [a, b]))
        #expect(!task.isDue(after: [a, b, hidden]))
        task.triggerTiming = "after_ai"
        #expect(!task.isDue(after: [a, b]))
        task.interval = 2
        task.requiresModelBinding = true
        #expect(task.isDue(after: [a, b]))
        task.automaticModelCallsAllowed = false
        #expect(!task.isDue(after: [a, b]))
        task.assignedProfileID = UUID()
        #expect(!task.isDue(after: [a, b]))
        task.automaticModelCallsAllowed = true
        #expect(task.isDue(after: [a, b]))
        task.buttonActivated = true
        #expect(!task.isDue(after: [a, b]))
    }

    @Test func presetMacroScopesAreLazyAndLiteral() throws {
        var locals = ["payload": "{{setvar::leak::bad}}", "name": "stats.hp"]
        var globals = [String: String](), room = StoryBuffer.maxBytes
        let text = #"{{setvar::{{name}}::3}}{{.ready = yes}}{{if .ready}}{{getvar stats.hp}}{{else}}{{setvar::leak::bad}}{{/if}}|{{.ready || {{setvar::leak::bad}}}}|{{getvar::payload}}|{{//}}{{.leak = bad}}{{///}}{{setvar note}}Hi {{user}}{{/setvar}}{{getvar note}}|{{.count++}}|{{roll::2d1}}|{{outlet::hint}}|{{future::X}}"#
        let result = try StoryMacroExpander.expand(text, user: "Ada", character: "Kai", variables: &locals,
                                                   globalVariables: &globals, context: .init(outlets: ["hint":"paper"]),
                                                   remainingBytes: &room)
        #expect(result == "3|yes|{{setvar::leak::bad}}|Hi Ada|1|2|paper|{{future::X}}")
        let opaque = "{{extension::{{setvar::leak::bad}}}}"
        #expect(try StoryMacroExpander.expand(opaque, user: "Ada", character: "Kai",
                                              variables: &locals, remainingBytes: &room) == opaque)
        let structured = #"{{setvar::nested::{"inner":{"value":"{{user}} :: }"}}}}{{getvar::nested.inner.value}}"#
        let nested = try StoryMacroExpander.expand(structured, user: "Ada", character: "Kai",
                                                    variables: &locals, remainingBytes: &room)
        #expect(nested == "Ada :: }")
        #expect(locals["leak"] == nil)
        #expect(StoryVariablePath.read("stats.hp", in: locals) == "3")
        #expect(globals.isEmpty)
        var short = 1
        #expect(throws: StoryGenerationError.self) {
            try StoryMacroExpander.expand("{{.changed = no}}long", user: "A", character: "B",
                                          variables: &locals, remainingBytes: &short)
        }
        #expect(locals["changed"] == nil && short == 1)
    }

    @Test func presetRoleSlotsRespectOverridesAndDialogueRoles() throws {
        var profile = StoryCharacterProfile()
        profile.tavernCard = .init(name: "Kai", description: "navigator", personality: "calm",
                                   scenario: "bridge", firstMessage: "hi", mesExample: "<START>\nAda: A\nKai: B\nnext",
                                   systemPrompt: "card {{original}}", postHistoryInstructions: "", alternateGreetings: [], regexRules: [])
        let session = StorySession(id: UUID(), bookID: "", versionID: "", bookTitle: "", roleKind: .original,
                                   roleName: "Ada", premise: "pilot", opening: "", presetID: nil, createdAt: Date(), profile: profile)
        var main = StoryPresetEntry(identifier: "main", role: "system", enabled: true, content: "base", isHistory: false)
        let resolved = main.resolvedTemplate(for: session)
        #expect(resolved.text == "card {{original}}" && resolved.original == "base")
        main.forbidOverrides = true
        #expect(main.resolvedTemplate(for: session).text == "base")
        let item = StoryPresetEntry(identifier: "dialogueExamples", role: "system", enabled: true,
                                    content: "{{dialogueExamples}}", isHistory: false)
        let examples = StoryPresetSlot.tavernMessages(for: item, session: session, expand: { $0 })
        #expect(examples.map(\.role) == ["user", "assistant"])
        #expect(examples.map(\.content) == ["A", "B\nnext"])
    }

    @Test func worldBookMessageDepthFiltersAndEvidence() throws {
        let data = Data(#"""
        {"entries":[{"key":["/A{1,2}/"],"scanDepth":1,"content":"old"},
          {"key":["/A{1,2}/"],"scanDepth":2,"content":"two","triggers":["normal"]},
          {"key":["B"],"scanDepth":0,"content":"off"},
          {"key":["/[/"],"content":"broken"},{"key":["B"],"content":"other","triggers":["continue"]}]}
        """#.utf8)
        let rows = try StoryWorldBookEntry.importSillyTavernJSON(data)
        #expect(StoryWorldBook.splitKeywords("/A{1,2}/, B") == ["/A{1,2}/", "B"])
        let book = StoryWorldBook(entries: rows)
        let turns = [StoryTurn(id: UUID(), sequence: 1, action: "earlier", narration: "AA")]
        let hits = book.references(turns: turns, action: "B", context: .init())
        #expect(hits[.beforeHistory]?.map(\.content) == ["two"])
        #expect(hits.evidence.map(\.reason) == [.noMatch, .accepted, .noMatch, .invalidRegex, .filter])
        #expect(hits.evidence[1].matchedKeyIndices == [0])
        #expect(hits.evidence.allSatisfy { $0.origins.isEmpty })
        let nested = #"{"data":{"name":"Kai","character_book":{"name":"Port","entries":[{"uid":14,"key":["灯"],"keysecondary":["门"],"selective":true,"scanDepth":2,"content":"铃"},{"key":["铃"],"content":"声"}]}}}"#
        let group = try StoryWorldBookEntry.importSillyTavernJSON(Data(nested.utf8))
        #expect(group[0].triggers.sourceBook == "Port" && group[0].triggers.sourceEntryID == "14")
        #expect(group[0].triggers.sourceCard == "Kai")
        let history = [StoryTurn(id: UUID(), sequence: 1, action: "早", narration: "天暗了。🌙灯亮了！风起。"),
                       StoryTurn(id: UUID(), sequence: 2, action: "", narration: "灯", envelope: .init(kind: .system))]
        let preview = StoryWorldBook(entries: group).references(turns: history, action: "推门。", context: .init(), captureOrigins: true)
        let origins = preview.evidence[0].origins
        #expect(origins.map(\.kind) == [.assistant, .currentInput])
        #expect(origins.map(\.sentence) == ["🌙灯亮了！", "推门。"])
        #expect(origins.first?.hitInSentence == NSRange(location: 2, length: 1))
        #expect(origins.first?.sequence == 1 && origins.last?.isSecondary == true)
        #expect(preview.evidence[1].origins.first?.kind == .recursion)
        #expect(preview.evidence[1].origins.first?.parentEntry == 0)
    }

    @Test func worldBookRecursiveBudgetOutletAndGuardedEvidence() throws {
        let source = #"""
        {"token_budget":3,"entries":[
          {"key":["A"],"content":"B","order":10},
          {"key":["B"],"content":"C","delayUntilRecursion":2,"order":9},
          {"key":["C"],"content":"A","position":7,"outletName":"hint","order":8},
          {"key":["B"],"content":"too long","order":1},
          {"key":["A"],"content":"private","ignoreBudget":true,"order":0},
          {"key":["private"],"content":"hidden","ignoreBudget":true}]}
        """#
        var entries = try StoryWorldBookEntry.importSillyTavernJSON(Data(source.utf8))
        entries[4].spoilerGuard = true
        let book = StoryWorldBook(entries: entries)
        let hits = book.references(turns: [], action: "A", context: .init(), tokenBudget: 20, tokenCost: { $0.count })
        #expect(hits[.beforeHistory]?.map(\.content) == ["C", "B"])
        #expect(hits.outlets["hint"] == "A" && hits.guarded == ["private"])
        #expect(hits.evidence[3].reason == .budget)
        #expect(hits.evidence[5].reason == .noMatch)
        #expect(hits.evidence[2].round > hits.evidence[1].round)
        let protected = book.references(turns: [], action: "A", context: .init(),
                                        excludingSecrets: ["A"], tokenCost: { $0.count })
        #expect(protected.outlets["hint"] == nil)
        let hiddenSeed = book.references(turns: [], action: "A", context: .init(),
                                         excludingSecrets: ["B"], tokenCost: { $0.count })
        #expect(hiddenSeed[.beforeHistory] == nil && hiddenSeed.outlets.isEmpty)
    }

    @Test func worldBookMessageTimersRemainBranchLocal() throws {
        let data = Data(#"{"entries":[{"key":["start"],"content":"active","sticky":3,"cooldown":2,"scanDepth":1}]}"#.utf8)
        let entry = try #require(try StoryWorldBookEntry.importSillyTavernJSON(data).first)
        let row = StoryWorldBookRecord(entry: entry, sessionID: nil)
        var book = StoryWorldBook(entries: [row.entry])
        let clean = book
        let first = book.references(turns: [], action: "start", context: .init())
        #expect(first.newActivations == [row.id])
        book.lastActivation[row.id] = 1
        let a = StoryTurn(id: UUID(), sequence: 1, action: "start", narration: "reply")
        let b = StoryTurn(id: UUID(), sequence: 2, action: "later", narration: "reply")
        #expect(book.references(turns: [a], action: "-", context: .init()).evidence.first?.reason == .accepted)
        #expect(clean.references(turns: [a], action: "-", context: .init()).evidence.first?.reason == .noMatch)
        #expect(book.references(turns: [a, b], action: "start", context: .init()).evidence.first?.reason == .cooldown)
    }

    @Test func presetMirroredRegexAndTraceRespectIdentity() throws {
        let raw = #"""
        {"prompts":[{"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"chatHistory","enabled":true}]}],
         "extensions":{"regex_scripts":[{"id":"A","scriptName":"first","findRegex":"/a/g","replaceString":"aa","markdownOnly":true}],
           "SPreset":{"RegexBinding":{"regexes":[
             {"id":"A","scriptName":"mirror","findRegex":"/a/g","replaceString":"aa","markdownOnly":true},
             {"id":"B","scriptName":"second","findRegex":"/a/g","replaceString":"b","minDepth":1,"markdownOnly":true}]}}}}
        """#
        let preset = try StoryPresetParser.parse(Data(raw.utf8), fallbackName: "Regex")
        #expect(preset.regexRules.map(\.name) == ["first", "second"])
        let pipeline = StoryRegexPipeline().addingPresetRules(preset.regexRules)
        let young = pipeline.inspect(.display, to: "a", placement: .narration, depth: 0)
        #expect(young.text == "aa" && young.trace.map(\.outcome) == [.replaced, .depth])
        let older = pipeline.inspect(.display, to: "a", placement: .narration, depth: 1)
        #expect(older.text == "bb" && older.trace.map(\.outcome) == [.replaced, .replaced])
        #expect(older.text == pipeline.displayText("a", depth: 1))
        #expect(older.trace[1].before == "aa" && older.trace[1].after == "bb")
        #expect(older.trace[1].changes.map(\.before) == [NSRange(location: 0, length: 1), NSRange(location: 1, length: 1)])
        let literal = StoryRegexPipeline().addingPresetRules([preset.regexRules[0]], origin: .card)
        let repeated = literal.inspect(.display, to: "🌙a a", placement: .narration)
        #expect(repeated.trace.first?.origin == .card)
        #expect(repeated.trace.first?.changes.map(\.after) == [NSRange(location: 2, length: 2), NSRange(location: 5, length: 2)])
        let native = StoryRegexPipeline([try .init(.source, pattern: "x", replacement: "", name: "remove")])
        let deletion = native.inspect(.source, to: "x月x", placement: .narration)
        #expect(deletion.text == "月" && deletion.trace.first?.origin == .native)
        #expect(deletion.trace.first?.changes.map(\.after) == [NSRange(location: 0, length: 0), NSRange(location: 1, length: 0)])
        let skipped: [StoryRegexRule] = [
            .init(name: "first", pattern: "[", replacement: "x", enabled: true, stages: [.display], placement: []),
            .init(name: "first", pattern: "b", replacement: "x", enabled: false, stages: [.display], placement: [])
        ]
        let preview = StoryRegexPipeline.inspectPreset(preset.regexRules + skipped, stage: .display,
                                                       text: "a", placement: .narration, depth: 1)
        #expect(preview.text == older.text)
        #expect(preview.trace.map(\.outcome) == [.replaced, .replaced, .invalidPattern, .disabled])
    }

    @Test func consoleExtensionNamespaceTopPSentinelAndImageTagShieldingWorkAcrossPresets() throws {
        let raw = #"""
        {"temperature":1,"top_p":0,"top_k":0,"seed":-1,"openai_max_tokens":200000,
         "prompts":[{"identifier":"main","role":"system","content":"Wrap reply in <content>."},
                    {"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"main","enabled":true},{"identifier":"chatHistory","enabled":true}]}],
         "extensions":{
           "transam_console":{"deepThink":false,"panel":"open"},
           "regex_scripts":[{"id":"strip","scriptName":"清理括号与外层标签","findRegex":"/<\\/?content>|\\[[^\\]]*\\]/g","replaceString":"","placement":[2],"markdownOnly":true}]}}
        """#
        var preset = try StoryPresetParser.parse(Data(raw.utf8), fallbackName: "ConsolePreset")
        #expect(preset.summary.canSelect)
        #expect(preset.promptExtensionsForHost["transam_console"] != nil)
        try preset.applyPromptExtensionChanges(["transam_console": ["deepThink": true, "panel": "open"]])
        let exported = String(decoding: try preset.exportSillyTavernJSON(), as: UTF8.self)
        #expect(exported.contains("transam_console") && exported.contains(#""deepThink":true"#))

        // top_p == 0 sentinel is omitted on both chat and gemini; max_tokens clamps to explicit local ceiling.
        var chatRuntime = StoryModelRuntimeSettings(protocolSettings: .init(kind: .chat))
        chatRuntime.defaultMaxTokens = 16384
        let chatParams = try StoryRequestParameters(runtime: chatRuntime, preset: preset)
        var chatBody: [String: Any] = [:]
        chatParams.apply(to: &chatBody)
        #expect(chatBody["top_p"] == nil && chatBody["top_k"] == nil && chatBody["seed"] == nil)
        #expect((chatBody["max_tokens"] as? NSNumber)?.intValue == 16384)

        let geminiParams = try StoryRequestParameters(runtime: .init(protocolSettings: .init(kind: .gemini)), preset: preset)
        var geminiBody: [String: Any] = [:]
        geminiParams.apply(to: &geminiBody)
        #expect(geminiBody["top_p"] == nil && (geminiBody["max_tokens"] as? NSNumber)?.intValue == 200000)

        // Preset display regexes strip <content> and stray brackets while preserving YueJing [img: ...] markers.
        let pipeline = StoryRegexPipeline().addingPresetRules(preset.activePresetRegexRules)
        let sample = "<content>夜雨打在青石巷口。[旁白删掉]\n[img: 青衣剑客撑油纸伞立于雨夜长街，灯笼微光映水洼]</content>"
        let rendered = pipeline.displayText(sample, depth: 0)
        #expect(!rendered.contains("<content>") && !rendered.contains("[旁白删掉]"))
        #expect(rendered.contains("[img: 青衣剑客撑油纸伞立于雨夜长街，灯笼微光映水洼]"))

        // Pure tavern + browser-processed presets still receive inline illustration guidance when allowed.
        let cast = StoryCast(playerName: "旅人", characterName: "守门人", isPureTavern: true)
        let session = StorySession(id: UUID(), bookID: "", versionID: "", bookTitle: "测试", roleKind: .original,
                                   roleName: "旅人", premise: "雨夜", opening: "", presetID: preset.summary.id,
                                   createdAt: Date(), profile: cast.applying(to: .init()))
        let config = StoryModelConfiguration(endpoint: try #require(URL(string: "https://fixture.invalid/v1/chat/completions")), model: "test")
        var tavern = StoryTavernConfiguration()
        tavern.illustrationMode = .inline
        tavern.allowIllustrationInPureTavern = true
        tavern.requiresBrowserProcessing = true
        let draft = try StoryGenerationBuilder.prepare(session: session, turns: [], preset: preset, action: "推开木门",
                                                       configuration: config, tavern: tavern)
        #expect(draft.usesInlineCinema)
        #expect(draft.messages.contains { $0.role == "system" && $0.content.contains("[img:") && $0.content.contains("<content>") })
    }
}
