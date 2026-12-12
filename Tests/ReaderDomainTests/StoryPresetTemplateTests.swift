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
