import Foundation
import Testing
@testable import ReaderDomain

struct StoryPresetTemplateTests {
    private let template = #"""
    {"new_chat_prompt":"SOLO {{char}}","new_group_chat_prompt":"GROUP {{group}}",
     "new_example_chat_prompt":"EXAMPLE","group_nudge_prompt":"SPEAK {{char}}",
     "continue_prefill":true,"continue_nudge_prompt":"RESUME {{lastChatMessage}}",
     "assistant_prefill":"ASSISTANT","assistant_impersonation":"AS {{user}}",
     "impersonation_prompt":"PLAY {{user}}","squash_system_messages":false,
     "scenario_format":"SCENE {{scenario}}","personality_format":"NATURE {{personality}}","wi_format":"LORE({0})",
     "prompts":[{"identifier":"store","enabled":false,"content":"{{setvar::object::bell}}"},
                {"identifier":"charPersonality","marker":true},{"identifier":"scenario","marker":true},
                {"identifier":"dialogueExamples","marker":true},{"identifier":"worldInfoBefore","marker":true},
                {"identifier":"chatHistory","marker":true},{"identifier":"tail","content":"AFTER {{getvar::object}}"}],
     "prompt_order":[{"character_id":100001,"order":[
        {"identifier":"store","enabled":true},{"identifier":"charPersonality","enabled":true},
        {"identifier":"scenario","enabled":true},{"identifier":"worldInfoBefore","enabled":true},
        {"identifier":"dialogueExamples","enabled":true},{"identifier":"chatHistory","enabled":true},
        {"identifier":"tail","enabled":true}]}]}
    """#

    private func session(group: Bool = false, card: StoryCardFields? = nil) -> StorySession {
        var cast = StoryCast(playerName: "Ada")
        if let card { cast.add(.init(card: card)) } else { cast.add(.init(name: "Kai")) }
        if group { cast.add(.init(name: "Lin")) }
        return StorySession(id: UUID(), bookID: "", versionID: "", bookTitle: "", roleKind: .original,
                            roleName: "Ada", premise: "", opening: "", presetID: nil, createdAt: Date(),
                            profile: cast.applying(to: .init()))
    }

    private func prepare(_ version: StoryPresetVersion, type: StoryGenerationType, session: StorySession,
                         turns: [StoryTurn], lore: StoryWorldBook = .init()) throws -> [StoryModelMessage] {
        var tavern = StoryTavernConfiguration()
        tavern.illustrationMode = .off
        tavern.worldBook = lore
        tavern.generationType = type
        let config = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!, model: "fixture")
        let draft = try StoryGenerationBuilder.prepare(session: session, turns: turns, preset: version,
            action: type == .normal ? "NEXT" : "", configuration: config, tavern: tavern)
        struct Request: Decodable { let messages: [StoryModelMessage] }
        let wire = try JSONDecoder().decode(Request.self, from: draft.body)
        #expect(wire.messages == draft.messages)
        return wire.messages
    }

    @Test func continueMovesLastReplyOnceOrUsesTheExpandedNudge() throws {
        var preset = try StoryPresetParser.parse(Data(template.utf8), fallbackName: "History")
        let history = [StoryTurn(id: UUID(), sequence: 1, action: "OPEN", narration: "FIRST"),
                       StoryTurn(id: UUID(), sequence: 2, action: "CLOSE", narration: "SECOND")]
        let chat = session()
        let prefill = try prepare(preset, type: .continue, session: chat, turns: history)
        #expect(prefill.last == StoryModelMessage(role: "assistant", content: "SECOND"))
        #expect(prefill.filter { $0.content == "SECOND" }.count == 1)
        #expect(!prefill.contains { $0.content.hasPrefix("RESUME") || $0.content == "ASSISTANT" })
        #expect(prefill.contains { $0.content == "FIRST" })
        preset.chatFormat?.continuePrefill = false
        let nudge = try prepare(preset, type: .continue, session: chat, turns: history)
        #expect(nudge.suffix(2).map(\.content) == ["RESUME SECOND", "ASSISTANT"])
        #expect(nudge.filter { $0.content == "SECOND" }.count == 1)
        #expect(history.last?.narration == "SECOND")
    }

    // Reserve the continued reply before counting depth. Keep same-role prompt
    // order, separate priorities and generation-specific entries on the wire.
    @Test func prefillReservesReplyBeforeDepthAndGroupsOnlyMatchingPresetEntries() throws {
        let raw = #"""
        {"continue_prefill":true,"squash_system_messages":false,"prompts":[
          {"identifier":"chatHistory","marker":true},
          {"identifier":"depth","role":"system","content":"D","injection_position":1,"injection_depth":1},
          {"identifier":"s1","role":"system","content":"S1","injection_position":1,"injection_depth":0},
          {"identifier":"u","role":"user","content":"U","injection_position":1,"injection_depth":0},
          {"identifier":"a","role":"assistant","content":"A","injection_position":1,"injection_depth":0},
          {"identifier":"s2","role":"system","content":"S2","injection_position":1,"injection_depth":0,"injection_trigger":["continue"]},
          {"identifier":"low","role":"system","content":"LOW","injection_position":1,"injection_depth":0,"injection_order":1},
          {"identifier":"after","role":"system","content":"END {{lastGenerationType}}"}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"chatHistory","enabled":true},
          {"identifier":"depth","enabled":true},{"identifier":"s1","enabled":true},{"identifier":"u","enabled":true},
          {"identifier":"a","enabled":true},{"identifier":"s2","enabled":true},{"identifier":"low","enabled":true},
          {"identifier":"after","enabled":true}]}]}
        """#
        let parsed = try StoryPresetParser.parse(Data(raw.utf8), fallbackName: "Depth")
        let preset = try JSONDecoder().decode(StoryPresetVersion.self, from: JSONEncoder().encode(parsed))
        let history = [StoryTurn(id: UUID(), sequence: 1, action: "U1", narration: "A1"),
                       StoryTurn(id: UUID(), sequence: 2, action: "U2", narration: "A2")]
        let room = session()
        let resumed = try prepare(preset, type: .continue, session: room, turns: history)
        #expect(resumed.map(\.content) == ["U1", "A1", "D", "U2", "LOW", "A", "U", "S1\nS2", "END continue", "A2"])
        #expect(resumed.suffix(6).map(\.role) == ["system", "assistant", "user", "system", "system", "assistant"])
        let sent = try prepare(preset, type: .normal, session: room, turns: history)
        #expect(sent.map(\.content) == ["U1", "A1", "U2", "A2", "D", "NEXT", "LOW", "A", "U", "S1", "END normal"])
        var nudged = preset
        nudged.chatFormat?.continuePrefill = false
        nudged.chatFormat?.continueNudge = "MORE {{lastChatMessage}}"
        let request = try prepare(nudged, type: .continue, session: room, turns: history)
        #expect(request.map(\.content) == ["U1", "A1", "U2", "D", "LOW", "A", "U", "S1\nS2", "END continue", "A2", "MORE A2"])
    }

    @Test func sendIfEmptyUsesOnlyChatHistoryAndNeverCommitsAPlayerAction() throws {
        let text = "  Next {{user}}  "
        let json = template.replacingOccurrences(of: #""continue_prefill":true"#,
                                                with: #""continue_prefill":true,"send_if_empty":"  Next {{user}}  ""#)
        let parsed = try StoryPresetParser.parse(Data(json.utf8), fallbackName: "Prompt replacement")
        var preset = try JSONDecoder().decode(StoryPresetVersion.self, from: JSONEncoder().encode(parsed))
        #expect(preset.chatFormat?.sendIfEmpty == text)
        #expect(!preset.effectiveIgnoredFields.contains("send_if_empty"))
        let room = session(group: true)
        let turn = StoryTurn(id: UUID(), sequence: 1, action: "ASK", narration: "ANSWER")
        let hidden = StoryTurn(id: UUID(), sequence: 2, action: "HIDDEN", narration: "",
                               envelope: .init(kind: .user, hidden: true))
        func draft(_ branch: StorySession, _ turns: [StoryTurn], action: String = "",
                   kind: StoryModelProtocol = .chat) throws -> StoryGenerationDraft {
            var options = StoryTavernConfiguration()
            options.requestSpeakerOnly = action.isEmpty
            options.illustrationMode = .off
            let config = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!,
                model: "fixture", runtime: .init(protocolSettings: .init(kind: kind)))
            return try StoryGenerationBuilder.prepare(session: branch, turns: turns, preset: preset, action: action,
                                                        configuration: config, tavern: options)
        }
        let proposed = try draft(room, [turn, hidden])
        let index = try #require(proposed.messages.firstIndex { $0.content == text })
        let replacement = proposed.messages[index]
        #expect(replacement.role == "user")
        #expect(replacement.sources == [.preset("send_if_empty", "空输入替代")])
        #expect(proposed.messages.filter { $0.content == text }.count == 1)
        #expect(proposed.messages.prefix(index).last?.turnSequence == turn.sequence)
        #expect(proposed.messages.dropFirst(index + 1).first?.content == "SPEAK Kai")
        #expect(proposed.messages.last?.content == "ASSISTANT")
        #expect(proposed.action.isEmpty && proposed.expectedCount == 2)
        #expect(!proposed.sceneBrief.entries.contains { $0.layer == .playerAction || $0.text == text })
        #expect(!proposed.sceneBrief.history.contains { $0.content == text || $0.content.contains("HIDDEN") })
        struct Request: Decodable { let messages: [StoryModelMessage] }
        let wire = try JSONDecoder().decode(Request.self, from: proposed.body)
        #expect(wire.messages == proposed.messages)
        #expect(!String(decoding: proposed.body, as: UTF8.self).contains("send_if_empty"))

        let typed = try draft(room, [turn], action: "I  wait")
        #expect(typed.action == "I  wait")
        #expect(!typed.messages.contains { $0.content == text })
        let other = session()
        let player = StoryTurn(id: UUID(), sequence: 1, action: "ASK", narration: "", envelope: .init(kind: .user))
        for history in [[StoryTurn](), [player]] {
            let fresh = try draft(other, history)
            #expect(fresh.messages.last?.content == "ASSISTANT")
            #expect(!fresh.messages.contains { $0.content == text || $0.content.contains("ANSWER") })
        }
        let plain = try draft(other, [turn], kind: .text)
        #expect(!plain.messages.contains { $0.content == text })
        preset.chatFormat?.sendIfEmpty = ""
        let empty = try draft(other, [turn])
        #expect(!empty.messages.contains { $0.sources.contains(.preset("send_if_empty", "空输入替代")) })
        preset.chatFormat?.sendIfEmpty = nil
        #expect(preset.effectiveIgnoredFields.contains("send_if_empty"))
        let legacy = try draft(other, [turn])
        #expect(legacy.body == empty.body)
    }

    @Test func sendIfEmptyRespectsReservedBudgetAndContinuation() throws {
        var preset = try StoryPresetParser.parse(Data(template.utf8), fallbackName: "Prompt budget")
        let text = "A short prompt-only line"
        preset.chatFormat?.sendIfEmpty = text
        let room = session()
        let pair = StoryTurn(id: UUID(), sequence: 1, action: "ASK", narration: "FIRST")
        let answer = StoryTurn(id: UUID(), sequence: 2, action: "", narration: "SECOND",
                               envelope: .init(kind: .assistant))
        for prefill in [false, true] {
            preset.chatFormat?.continuePrefill = prefill
            let one = try prepare(preset, type: .continue, session: room, turns: [pair])
            #expect(!one.contains { $0.content == text })
            let two = try prepare(preset, type: .continue, session: room, turns: [pair, answer])
            let sequence = two.map(\.content).filter { ["FIRST", text, "SECOND"].contains($0) }
            #expect(sequence == ["FIRST", text, "SECOND"])
        }

        let reserve = 17
        func draft(window: Int?) throws -> StoryGenerationDraft {
            var options = StoryTavernConfiguration()
            options.requestSpeakerOnly = true
            options.illustrationMode = .off
            let config = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!,
                model: "fixture", runtime: .init(contextWindow: window, defaultMaxTokens: reserve))
            return try StoryGenerationBuilder.prepare(session: room, turns: [pair], preset: preset, action: "",
                                                        configuration: config, tavern: options)
        }
        let unbounded = try draft(window: nil)
        let exactWindow = unbounded.contextReport.estimatedInput + reserve
        let exact = try draft(window: exactWindow)
        #expect(exact.contextReport.responseReserved == reserve && !exact.contextReport.exceedsEstimate)
        #expect(exact.messages.contains { $0.content == text && $0.role == "user" })
        let tight = try draft(window: exactWindow - 1)
        #expect(!tight.messages.contains { $0.content == text })
        #expect(!tight.contextReport.exceedsEstimate && tight.contextReport.trimmedToFit.isEmpty)
        #expect(tight.action.isEmpty && tight.messages.contains { $0.content == "FIRST" })
        let cost = StoryContextBudget.cost(StoryModelMessage(role: "user", content: text))
        #expect(exact.contextReport.estimatedInput - tight.contextReport.estimatedInput == cost)
        preset.chatFormat?.sendIfEmpty = nil
        let original = try draft(window: exactWindow - 1)
        #expect(original.body == tight.body)
        #expect(original.contextReport == tight.contextReport)
    }

    @Test func sendIfEmptyPrecedesCardPostHistoryInstructions() throws {
        var preset = try StoryPresetParser.parse(Data(template.utf8), fallbackName: "Post-history")
        let replacement = "EMPTY {{user}}"
        preset.chatFormat?.sendIfEmpty = replacement
        var card = StoryCardFields(name: "Kai", description: "", personality: "", scenario: "",
            firstMessage: "", mesExample: "", systemPrompt: "", postHistoryInstructions: "POST {{char}}",
            alternateGreetings: [], regexRules: [])
        let pair = StoryTurn(id: UUID(), sequence: 1, action: "ASK", narration: "FIRST")
        let answer = StoryTurn(id: UUID(), sequence: 2, action: "", narration: "SECOND",
                               envelope: .init(kind: .assistant))
        func emptyDraft() throws -> StoryGenerationDraft {
            var options = StoryTavernConfiguration()
            options.requestSpeakerOnly = true
            options.illustrationMode = .off
            let config = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!,
                                                 model: "fixture")
            return try StoryGenerationBuilder.prepare(session: session(card: card), turns: [pair], preset: preset,
                                                       action: "", configuration: config, tavern: options)
        }
        let draft = try emptyDraft()
        #expect(draft.messages.suffix(5).map(\.content) == ["FIRST", replacement, "POST Kai", "AFTER bell", "ASSISTANT"])
        #expect(draft.action.isEmpty && draft.sceneBrief.history.last?.content == "POST Kai")
        #expect(!draft.sceneBrief.history.contains { $0.content == replacement })
        let room = session(card: card)
        let typed = try prepare(preset, type: .normal, session: room, turns: [pair])
        #expect(!typed.contains { $0.content == replacement })
        for prefill in [true, false] {
            preset.chatFormat?.continuePrefill = prefill
            let single = try prepare(preset, type: .continue, session: room, turns: [pair])
            #expect(!single.contains { $0.content == replacement })
            let continued = try prepare(preset, type: .continue, session: room, turns: [pair, answer])
            let lines = continued.map(\.content).filter { ["FIRST", "SECOND", replacement, "POST Kai"].contains($0) }
            let expected = prefill ? ["FIRST", replacement, "POST Kai", "SECOND"] : ["FIRST", replacement, "SECOND", "POST Kai"]
            #expect(lines == expected)
        }

        // Keep the original depth coordinates. A real in-chat injection
        // can still be the latest message before or after the directive.
        card.depthPrompt = .init(prompt: "IN CHAT", depth: 1, role: "assistant")
        let before = try emptyDraft()
        #expect(before.messages.suffix(5).map(\.content) == ["IN CHAT", replacement, "POST Kai", "AFTER bell", "ASSISTANT"])
        card.depthPrompt = .init(prompt: "LAST", depth: 0, role: "system")
        let after = try emptyDraft()
        #expect(!after.messages.contains { $0.content == replacement })
        #expect(after.messages.suffix(4).map(\.content) == ["POST Kai", "LAST", "AFTER bell", "ASSISTANT"])
        card.depthPrompt = nil
        preset.entries.append(.init(identifier: "inject", role: "assistant", enabled: true, content: "INJECTED",
                                    isHistory: false, injectionPosition: 1, injectionDepth: 0))
        let injected = try emptyDraft()
        #expect(injected.messages.suffix(5).map(\.content) == ["POST Kai", "INJECTED", replacement, "AFTER bell", "ASSISTANT"])
    }

    @Test func groupOpeningAndNudgeRespectSpeakerAndImpersonation() throws {
        let preset = try StoryPresetParser.parse(Data(template.utf8), fallbackName: "History")
        let history = [StoryTurn(id: UUID(), sequence: 1, action: "OPEN", narration: "CLOSE")]
        let solo = try prepare(preset, type: .normal, session: session(), turns: history).map(\.content)
        #expect(solo.contains("SOLO Kai") && !solo.contains("SPEAK Kai") && !solo.contains("GROUP Kai"))
        let group = session(group: true)
        let normal = try prepare(preset, type: .normal, session: group, turns: history).map(\.content)
        #expect(normal.contains("GROUP Kai, Lin") && !normal.contains("SOLO Kai"))
        #expect(normal.contains("SPEAK Kai") && !normal.contains("PLAY Ada"))
        let impersonation = try prepare(preset, type: .impersonate, session: group, turns: history).map(\.content)
        #expect(Array(impersonation.suffix(2)) == ["PLAY Ada", "AS Ada"])
        #expect(!impersonation.contains("SPEAK Kai") && !impersonation.contains("ASSISTANT"))
    }

    // Both spellings must resolve the same speaker's fields. A read-only task
    // format still cannot execute writes or re-interpret card content.
    @Test func speakerAliasesResolveInPresetAndReadOnlyTaskWithoutExecutingData() throws {
        let aliases = "{{charDescription}}|{{charPersonality}}|{{charScenario}}"
        let content = "{{if charPersonality}}" + aliases + "{{else}}{{setvar::unused::1}}{{/if}}"
        let source = template.replacingOccurrences(of: "AFTER {{getvar::object}}", with: content)
        let preset = try StoryPresetParser.parse(Data(source.utf8), fallbackName: "Speaker")
        let card = StoryCardFields(name: "Kai", description: "Pilot", personality: "quiet", scenario: "{{char}} arrives",
            firstMessage: "", mesExample: "", systemPrompt: "", postHistoryInstructions: "", alternateGreetings: [], regexRules: [])
        let room = session(card: card)
        let rows = try prepare(preset, type: .normal, session: room, turns: [])
        #expect(rows.filter { $0.content == "Pilot|quiet|Kai arrives" }.count == 1)
        var cast = StoryCast(playerName: "Ada")
        cast.add(.init(card: card))
        let task = StoryPresetScheduledTask(id: "sample", name: "test", commands: "", interval: 1,
            floorType: "all", triggerTiming: "any_message", disabled: false, buttonActivated: false,
            autoEnabled: false, extractRegex: "", scaffold: [.init(role: "system", text: aliases + "|{{setvar::x::1}}")])
        let taskRows = StoryPresetTaskRunner.buildMessages(for: task, session: room, profile: cast.applying(to: .init()),
            turns: [], worldBookEntries: [], variables: [:])
        #expect(taskRows.map(\.content) == ["Pilot|quiet|{{char}} arrives|{{setvar::x::1}}"])
    }

    @Test func slotFormatsAndExamplesSurvivePersistenceAndKeepEmptySlotsSilent() throws {
        let parsed = try StoryPresetParser.parse(Data(template.utf8), fallbackName: "Formats")
        let version = try JSONDecoder().decode(StoryPresetVersion.self, from: JSONEncoder().encode(parsed))
        let card = StoryCardFields(name: "Kai", description: "", personality: "quiet", scenario: "{{char}} arrives",
            firstMessage: "", mesExample: "<START>\nAda: red\nKai: blue\n<START>\nAda: green",
            systemPrompt: "", postHistoryInstructions: "", alternateGreetings: [], regexRules: [])
        let lore = StoryWorldBook(entries: [.init("one", constant: true, position: .beforePreset, order: 1),
                                            .init("two", constant: true, position: .beforePreset, order: 2)])
        let rows = try prepare(version, type: .normal, session: session(card: card), turns: [], lore: lore)
        let text = rows.map(\.content)
        #expect(text.contains("NATURE quiet") && text.contains("SCENE Kai arrives"))
        let wrapped = text.filter { $0.hasPrefix("LORE(") }
        #expect(wrapped.count == 1 && wrapped.first?.contains("one") == true && wrapped.first?.contains("two") == true)
        #expect(text.filter { $0 == "EXAMPLE" }.count == 2)
        #expect(text.contains("AFTER bell") && !text.contains(""))
        let empty = try prepare(version, type: .normal, session: session(), turns: []).map(\.content)
        #expect(!empty.contains { $0.hasPrefix("NATURE") || $0.hasPrefix("SCENE") || $0.hasPrefix("LORE") || $0 == "EXAMPLE" })
    }

    @Test func disabledWorldSlotsDoNotConsumeBudgetOrStartTimersAndRecursion() throws {
        var preset = try StoryPresetParser.parse(Data(template.utf8), fallbackName: "Slots")
        let before = try #require(preset.entries.firstIndex { $0.slot == .worldInfoBefore })
        preset.entries[before].enabled = false
        preset.entries.append(.init(identifier: "worldInfoAfter", role: "system", enabled: false,
                                    content: "", isHistory: false, isBuiltinSlot: true, injectionTriggers: ["normal"]))
        let chat = session()
        var seed = StoryWorldBookEntry("BLOCKED_SEED", constant: true, position: .beforePreset)
        seed.recordID = "blocked"
        seed.triggers.cooldown = 2
        seed.triggers.scoringGroup = "choice"
        seed.triggers.groupOverride = true
        var visible = StoryWorldBookEntry("VISIBLE", constant: true, position: .beforeHistory)
        visible.recordID = "visible"
        visible.triggers.sticky = 2
        visible.triggers.scoringGroup = "choice"
        var deep = StoryWorldBookEntry("DEEP", constant: true, position: .afterPreset)
        deep.triggers.injectionDepth = 1
        var outlet = StoryWorldBookEntry("OUTLET", constant: true, position: .beforePreset)
        outlet.triggers.outletName = "note"
        let book = StoryWorldBook(entries: [
            seed, .init("OFF", constant: true, position: .afterPreset), visible,
            .init("CHILD", keywords: ["BLOCKED_SEED"]), deep, outlet,
            .init("SECRET", constant: true, position: .beforePreset, spoilerGuard: true),
            .init("SECRET", constant: true, position: .afterHistory)
        ])
        let hits = book.references(turns: [], action: "NEXT", context: .init(session: chat, presetEntries: preset.entries),
                                   tokenBudget: 4, tokenCost: { _ in 1 })
        #expect(hits.evidence.map(\.reason) == [.disabled, .disabled, .accepted, .noMatch, .accepted, .accepted, .guarded, .guarded])
        #expect(hits.evidence.filter(\.disabledByPreset).map(\.entryIndex) == [0, 1])
        #expect(hits.newActivations == ["visible"])
        #expect(hits.outlets["note"] == "OUTLET" && hits.guarded == ["SECRET"])
        #expect(hits.atDepth.first?.message.content == "DEEP")
        let messages = try prepare(preset, type: .normal, session: chat, turns: [], lore: book).map(\.content)
        #expect(messages.contains("VISIBLE") && messages.contains("DEEP"))
        #expect(!messages.contains("CHILD") && !messages.contains("OFF"))
        var enabled = preset.entries[before]
        enabled.enabled = true
        let fallback = book.references(turns: [], action: "NEXT",
            context: .init(session: chat, generationType: .continue, presetEntries: preset.entries + [enabled]))
        #expect(fallback[.beforePreset]?.first?.content == "BLOCKED_SEED")
        #expect(fallback[.afterPreset]?.first?.content == "OFF")
        #expect(fallback.newActivations == ["blocked"] && fallback[.beforeHistory]?.first?.content == "CHILD")
    }

    @Test func regexMirrorsChooseOneVersionAndPreserveBothExports() async throws {
        let raw = #"""
        {"prompts":[{"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"chatHistory","enabled":true}]}],
         "extensions":{"regex_scripts":[
            {"id":"A","findRegex":"/a/g","replaceString":"b","markdownOnly":true,"disabled":false},
            {"id":"B","findRegex":"/x/g","replaceString":"y","markdownOnly":true}],
         "SPreset":{"RegexBinding":{"regexes":[
            {"id":"A","findRegex":"/a/g","replaceString":"b","markdownOnly":true,"disabled":true},
            {"id":"C","findRegex":"/z/g","replaceString":"v","markdownOnly":true}]}}}}
        """#
        let fixture = try EPUBLibraryFixture()
        defer { fixture.remove() }
        let url = fixture.root.appendingPathComponent("conflict.json")
        try Data(raw.utf8).write(to: url)
        let initial = try await fixture.service.importStoryPreset(from: url)
        #expect(initial.regexConflictCount == 1 && !initial.prefersBoundRegex)
        #expect(StoryRegexPipeline().addingPresetRules(initial.regexRules).displayText("axz") == "byv")
        let selected = try await fixture.service.chooseStoryPresetRegexBinding(true, for: initial)
        #expect(selected.prefersBoundRegex && selected.regexRules.count == 3)
        #expect(StoryRegexPipeline().addingPresetRules(selected.regexRules).displayText("axz") == "ayv")
        #expect(try selected.exportSillyTavernJSON() == Data(raw.utf8))
        #expect(try selected.selectingOrder(0).prefersBoundRegex)
        let reopened = try LibraryStore(root: fixture.managed)
        #expect(try await reopened.storyPreset(id: initial.summary.id) == selected)
        #expect(try selected.selectingRegexBinding(false).regexRules == initial.regexRules)
    }

    // Clearing all targets leaves an enabled rule inspectable. A missing field
    // in an older import keeps its display defaults and never acquires writes.
    @Test func explicitlyEmptyRegexPlacementSurvivesPermissionReloadAndCardExport() throws {
        let raw = #"""
        {"prompts":[{"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"chatHistory","enabled":true}]}],
         "extensions":{"regex_scripts":[
           {"id":"empty","findRegex":"/NEXT/g","replaceString":"wrong","placement":[],"promptOnly":true,"markdownOnly":true},
           {"id":"legacy","findRegex":"/old/g","replaceString":"shown","markdownOnly":true},
           {"id":"write","findRegex":"/NEXT/g","replaceString":"bad","runOnEdit":true,"placement":[]},
           {"id":"active","findRegex":"/NEXT/g","replaceString":"asked","placement":[1],"promptOnly":true}]}}
        """#
        let parsed = try StoryPresetParser.parse(Data(raw.utf8), fallbackName: "Scopes")
        let allowed = parsed.authorizingPresetRegex(true)
        let restored = try JSONDecoder().decode(StoryPresetVersion.self, from: JSONEncoder().encode(allowed))
        #expect(restored.activePresetRegexRules.count == 4 && restored.regexRules.allSatisfy(\.enabled))
        let pipeline = StoryRegexPipeline().addingPresetRules(restored.activePresetRegexRules)
        #expect(pipeline.displayText("old NEXT") == "shown NEXT")
        #expect(pipeline.editedSource("NEXT", placement: .action) == "NEXT")
        #expect(pipeline.apply(.promptHistory, to: "NEXT", placement: .narration) == "NEXT")
        let sent = try prepare(restored, type: .normal, session: session(), turns: [])
        #expect(sent.last?.content == "asked")
        let revoked = try prepare(restored.authorizingPresetRegex(false), type: .normal, session: session(), turns: [])
        #expect(revoked.last?.content == "NEXT")
        let projected = StoryTavernRegexBridge.imported(restored.activePresetRegexRules, scope: "preset")
        #expect(projected.first?["empty_placement"] as? Bool == true)
        #expect(projected.dropFirst().first?["empty_placement"] == nil)

        let source: [String: Any] = ["id": "empty", "findRegex": "/NEXT/g", "replaceString": "bad",
                                     "placement": [Int](), "markdownOnly": true]
        let rule = try #require(StoryTavernCardParser.regexRule(source))
        var card = StoryCardFields(name: "Kai", description: "", personality: "", scenario: "", firstMessage: "",
            mesExample: "", systemPrompt: "", postHistoryInstructions: "", alternateGreetings: [], regexRules: [rule])
        card.setRegexEnabled(false, at: 0)
        card.setRegexEnabled(true, at: 0)
        let portable = StoryCardJSONWriter.portableRule(try #require(card.regexRules.first))
        #expect(portable["placement"] as? [Int] == [])
        let again = try #require(StoryTavernCardParser.regexRule(portable))
        #expect(StoryRegexPipeline().addingPresetRules([again], origin: .card).displayText("NEXT") == "NEXT")
        let legacy = try #require(restored.regexRules.first { $0.scriptID == "legacy" })
        #expect(StoryCardJSONWriter.portableRule(legacy)["placement"] == nil)
    }

    // A controller can export 2 as 2.0 and leave holes in its target list.
    // Only the reply may change, even after the preset is saved and reopened.
    @Test func mixedPresetRegexTargetsStayScopedInDisplayAndTheSentChat() throws {
        let raw = #"""
        {"prompts":[{"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"chatHistory","enabled":true}]}],
         "extensions":{"regex_scripts":[
           {"id":"unset","findRegex":"/NEXT/g","replaceString":"wrong","placement":[null,true,"2",1.5],
            "promptOnly":true,"markdownOnly":true}],
          "SPreset":{"RegexBinding":{"regexes":[
           {"id":"reply","findRegex":"/NEXT/g","replaceString":"reply","placement":[false,2.0,null],
            "promptOnly":true,"markdownOnly":true}]}}}}
        """#
        let parsed = try StoryPresetParser.parse(Data(raw.utf8), fallbackName: "Mixed targets")
        let allowed = parsed.authorizingPresetRegex(true)
        let restored = try JSONDecoder().decode(StoryPresetVersion.self, from: JSONEncoder().encode(allowed))
        let rules = restored.activePresetRegexRules
        #expect(rules.map(\.placement) == [[], [2]])
        let projected = StoryTavernRegexBridge.imported(rules, scope: "preset")
        #expect(projected.first?["empty_placement"] as? Bool == true)
        #expect(projected.last?["placement"] as? [Int] == [2])
        let pipeline = StoryRegexPipeline().addingPresetRules(rules)
        #expect(pipeline.inspect(.display, to: "NEXT", placement: .action).text == "NEXT")
        #expect(pipeline.displayText("NEXT") == "reply")

        let history = [StoryTurn(id: UUID(), sequence: 1, action: "NEXT", narration: "NEXT")]
        let sent = try prepare(restored, type: .normal, session: session(), turns: history)
        #expect(sent.filter { $0.role == "user" }.map(\.content) == ["NEXT", "NEXT"])
        #expect(sent.filter { $0.role == "assistant" }.map(\.content) == ["reply"])
        #expect(try restored.exportSillyTavernJSON() == Data(raw.utf8))
    }

    @Test func completeRegexScriptsUseBareJSFirstMatchAndExplicitEditScope() throws {
        let raw = #"""
        {"prompts":[{"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"chatHistory","enabled":true}]}],
         "extensions":{"regex_scripts":[
            {"id":"A","findRegex":"(a)","replaceString":"<$0|$1>","placement":[2],"runOnEdit":true},
            {"id":"B","findRegex":"/b/g","replaceString":"c","placement":[2],"runOnEdit":false},
            {"id":"C","findRegex":"/a/g","replaceString":"d","placement":[2],"markdownOnly":true,"runOnEdit":true}]}}
        """#
        let parsed = try StoryPresetParser.parse(Data(raw.utf8), fallbackName: "Regex")
        let pipeline = StoryRegexPipeline().addingPresetRules(parsed.regexRules)
        #expect(pipeline.editedSource("aabb") == "<a|a>abb")
        #expect(pipeline.editedSource("aabb", placement: .action) == "aabb")
        #expect(pipeline.sourceText("aabb") == "<a|a>acc")
        #expect(pipeline.displayText("aabb") == "ddbb")
        let trace = pipeline.inspect(.source, to: "aabb", placement: .narration)
        #expect(trace.trace.first?.changes.count == 1 && trace.text == "<a|a>acc")

        let unscoped = StoryRegexRule(name: "unscoped", pattern: "a", replacement: "b", enabled: true,
                                      stages: [.source], placement: [])
        let fragment = StoryRegexRule(name: "old card", pattern: "a", replacement: "b", enabled: true,
                                      stages: [.source], placement: [2])
        let old = StoryRegexPipeline().addingPresetRules([unscoped]).addingPresetRules([fragment], origin: .card)
        let skipped = old.inspect(.source, to: "aa", placement: .narration)
        #expect(skipped.text == "aa" && skipped.trace.count == 2)
        #expect(skipped.trace.allSatisfy { $0.outcome == .placement })
        #expect(old.sourceText("aa", placement: .action) == "aa")
        let identified = StoryRegexRule(name: "ST", pattern: "a", replacement: "b", enabled: true,
                                        stages: [.source], placement: [2], scriptID: "keep-id")
        let card = StoryRegexPipeline().addingPresetRules([identified], origin: .card)
        #expect(card.sourceText("aa") == "ba" && card.editedSource("aa") == "aa")
        #expect(StoryRegexPipeline().addingPresetRules([fragment]).sourceText("aa") == "bb")
        let native = StoryRegexPipeline([try .init(.source, pattern: "a", replacement: "b")])
        #expect(native.sourceText("aa") == "bb")
    }

    @Test func regexDepthCountsEachVisibleSideOnlyAndKeepsLegacyOffsets() throws {
        let turns = [
            StoryTurn(id: UUID(), sequence: 1, action: "X", narration: "X"),
            StoryTurn(id: UUID(), sequence: 2, action: "X", narration: "", envelope: .init(kind: .user)),
            StoryTurn(id: UUID(), sequence: 3, action: "", narration: "HIDDEN", envelope: .init(kind: .system)),
            StoryTurn(id: UUID(), sequence: 4, action: "", narration: "X", envelope: .init(kind: .assistant)),
            StoryTurn(id: UUID(), sequence: 5, action: "HIDDEN", narration: "", envelope: .init(kind: .user, hidden: true))
        ]
        let depths = StoryRegexPipeline.visibleMessageDepths(in: turns)
        #expect(depths.opening == 4 && depths[1].action == 3 && depths[1].narration == 2)
        #expect(depths[2].action == 1 && depths[2].narration == nil)
        #expect(depths[3].narration == nil && depths[5].action == nil)
        #expect(depths[4].action == nil && depths[4].narration == 0)
        let request = StoryRegexPipeline.visibleMessageDepths(in: turns[...], includingInput: true)
        #expect(request.opening == 5 && request[1].narration == 3 && request[4].narration == 1)
        let rule = StoryRegexRule(name: "depth", pattern: "/X/g", replacement: "Y", enabled: true,
            stages: [.promptHistory, .display], placement: [1,2], minDepth: 3, maxDepth: 3, runOnEdit: false)
        let legacy = StoryRegexRule(name: "legacy", pattern: "/X/g", replacement: "Z", enabled: true,
            stages: [.display], placement: [2], minDepth: 1, maxDepth: 1)
        let pipeline = StoryRegexPipeline().addingPresetRules([rule, legacy])
        #expect(pipeline.displayText("X", depth: 1, visibleMessageDepth: 2) == "Z")
        #expect(pipeline.displayText("X", depth: 1, visibleMessageDepth: 3) == "Y")
        let brief = StorySceneBrief(session: session(), turns: turns[...], memory: .empty, action: "NEXT", regex: pipeline)
        let history = brief.history.filter { $0.turnSequence != nil }
        #expect(history.map(\.content) == ["X", "Y", "X", "X"])
        #expect(!brief.history.contains { $0.content.contains("HIDDEN") })
    }
}
