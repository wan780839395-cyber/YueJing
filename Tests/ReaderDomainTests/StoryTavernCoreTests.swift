import Foundation
import Testing
@testable import ReaderDomain

extension Array where Element == StoryWorldBookRecord {
    var excludingAutoDistilled: [Element] {
        filter { $0.groupName != StoryBookWorldBookDistiller.groupName }
    }
}

struct StoryTavernCoreTests {
    private let config = StoryModelConfiguration(endpoint: URL(string: "https://example.invalid/v1/chat/completions")!, model: "fixture")

    private func session(presetID: String? = nil) -> StorySession {
        StorySession(id: UUID(), bookID: "book", versionID: "1", bookTitle: "渡口", roleKind: .original,
                     roleName: "渡客", premise: "", opening: "旧锁旁刻着 {{user}}。", presetID: presetID, createdAt: Date())
    }

    @Test func presetMacrosFreezeLiteralBranchValuesIntoRequest() throws {
        let source = #"{"prompts":[{"identifier":"A","role":"system","content":"{{user}}|{{char}}|{{var::印记}}|{{var::missing}}"},{"identifier":"chatHistory","marker":true}],"prompt_order":[{"character_id":100001,"order":[{"identifier":"A","enabled":true},{"identifier":"chatHistory","enabled":true}]}]}"#
        let preset = try StoryPresetParser.parse(Data(source.utf8), fallbackName: "样本")
        #expect(preset.summary.canSelect)
        let a = session(presetID: preset.summary.id), b = session(presetID: preset.summary.id)
        var tavern = StoryTavernConfiguration()
        tavern.illustrationMode = .off // Assert the preset/history payload without an optional illustration note.
        tavern.characterName = "守门人"
        tavern.branchVariables[a.id] = ["印记": #"$1\{{char}}"#]
        func draft(_ s: StorySession) throws -> StoryGenerationDraft {
            try StoryGenerationBuilder.prepare(session: s, turns: [], preset: preset, action: "读 {{user}}", configuration: config, tavern: tavern)
        }
        let preview = try draft(a)
        #expect(preview.messages.first?.content == #"渡客|守门人|$1\{{char}}|{{var::missing}}"#)
        #expect(try draft(b).messages.first?.content == "渡客|守门人|{{var::印记}}|{{var::missing}}")
        #expect(preview.messages[1].content.contains(a.opening) && preview.messages.last?.content == "读 {{user}}")
        struct Payload: Decodable { let messages: [StoryModelMessage] }
        #expect(try JSONDecoder().decode(Payload.self, from: preview.body).messages == preview.messages)
        let large = String(repeating: "x", count: 1024 * 1024 + 1)
        tavern.branchVariables[a.id] = ["印记": large]
        let expanded = try draft(a)
        #expect(expanded.messages.first?.content == "渡客|守门人|" + large + "|{{var::missing}}")
        #expect(try JSONDecoder().decode(Payload.self, from: expanded.body).messages == expanded.messages)
    }

    @Test func presetPlaceholdersDoNotChangeRequestBody() throws {
        func draft(prompts: String, order: String) throws -> StoryGenerationDraft {
            let source = #"""
            {"prompts":[\#(prompts){"identifier":"A","role":"system","content":"保持简短。"},{"identifier":"chatHistory","marker":true}],
             "prompt_order":[{"character_id":100001,"order":[\#(order){"identifier":"A","enabled":true},{"identifier":"chatHistory","enabled":true}]}]}
            """#
            let preset = try StoryPresetParser.parse(Data(source.utf8), fallbackName: "占位符")
            #expect(preset.summary.canSelect)
            var tavern = StoryTavernConfiguration(); tavern.illustrationMode = .off
            return try StoryGenerationBuilder.prepare(session: session(presetID: preset.summary.id), turns: [], preset: preset,
                                                      action: "过桥", configuration: config, tavern: tavern)
        }
        let prompts = #"""
        {"identifier":"empty","marker":true,"content":""},
        {"identifier":"no-role","role":"  ","content":""},
        {"identifier":"divider","role":"system","content":"───"},
        """#
        let order = #"{"identifier":"empty","enabled":true},{"identifier":"no-role","enabled":true},{"identifier":"divider","enabled":true},"#
        let clean = try draft(prompts: "", order: "")
        #expect(clean.messages.first?.content == "保持简短。" && clean.messages.last?.content == "过桥")
        #expect(try draft(prompts: prompts, order: order).body == clean.body)
    }

    @Test func nyPresetRetainsBuiltinMessagesAndIgnoresProviderOptions() throws {
        let source = #"""
        {"name":"Sample-Preset","top_a":1,"top_k":64,"min_p":0.05,"repetition_penalty":1.2,
         "seed":-1,"api_key":"CANARY_key","custom_include_body":"CANARY_body","new_chat_prompt":"start","continue_nudge_prompt":"continue",
         "prompts":[{"identifier":"worldInfoBefore","role":"system","marker":true,"content":"  "},
                    {"identifier":"enhanceDefinitions","role":" ","system_prompt":true,"content":"增强"},
                    {"identifier":"jailbreak","name":"后置指令","content":"保留 {{future::x}}","system_prompt":true,
                     "enabled":false,"extension":{},"injection_trigger":["normal"]},
                    {"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"jailbreak","enabled":true},
             {"identifier":"worldInfoBefore","enabled":true},{"identifier":"enhanceDefinitions","enabled":true},
             {"identifier":"chatHistory","enabled":true}]}]}
        """#
        let preset = try StoryPresetParser.parse(Data(source.utf8), fallbackName: "NY")
        #expect(preset.summary.canSelect && preset.issues.isEmpty)
        #expect(preset.parameters == ["top_a":"1", "top_k":"64", "min_p":"0.05", "repetition_penalty":"1.2", "seed":"-1"])
        #expect(preset.ignoredFields == ["api_key", "continue_nudge_prompt", "custom_include_body", "name", "new_chat_prompt"])
        #expect(preset.entries.map(\.identifier) == ["jailbreak", "worldInfoBefore", "enhanceDefinitions", "chatHistory"])
        #expect(preset.entries.first?.name == "后置指令")
        let draft = try StoryGenerationBuilder.prepare(session: session(presetID: preset.summary.id), turns: [], preset: preset,
                                                       action: "过桥", configuration: config)
        #expect(draft.messages.prefix(2).map(\.role) == ["system", "system"])
        #expect(draft.messages.prefix(2).map(\.content) == ["保留 {{future::x}}", "增强"])
        let body = try #require(try JSONSerialization.jsonObject(with: draft.body) as? [String: Any])
        #expect(body["top_a"] as? Double == 1 && body["min_p"] as? Double == 0.05 && body["repetition_penalty"] as? Double == 1.2)
        #expect(body["top_k"] as? Int == 64 && body["model"] as? String == "fixture")
        // -1 is Tavern's unseeded setting. It stays in the preset, never
        // becomes a literal fixed seed on a chat-compatible provider.
        #expect(body["seed"] == nil && draft.parameters["seed"] == nil && preset.parameters["seed"] == "-1")
        let fixed = try StoryPresetParser.parse(Data(source.replacingOccurrences(of: #""seed":-1"#, with: #""seed":0"#).utf8),
                                               fallbackName: "NY")
        let seeded = try StoryGenerationBuilder.prepare(session: session(presetID: fixed.summary.id), turns: [], preset: fixed,
                                                        action: "过桥", configuration: config)
        let request = try #require(try JSONSerialization.jsonObject(with: seeded.body) as? [String: Any])
        #expect(request["seed"] as? Int == 0 && seeded.parameters["seed"] == "0")
        #expect(body["custom_include_body"] == nil && body["api_key"] == nil && !String(decoding: draft.body, as: UTF8.self).contains("CANARY_"))
    }

    @Test func absolutePresetEntriesUseOriginalHistorySlots() throws {
        let json = #"""
        {"prompts":[{"identifier":"prefix","role":"user","content":"P"},
                    {"identifier":"chatHistory","marker":true},
                    {"identifier":"suffix","role":"user","content":"S"},
                    {"identifier":"head","role":"system","content":"H","injection_position":1,"injection_depth":99},
                    {"identifier":"late","role":"system","content":"L","injection_position":1,"injection_depth":1},
                    {"identifier":"early","role":"system","content":"E","injection_position":1,"injection_depth":1,"injection_order":20},
                    {"identifier":"tail","role":"system","content":"T","injection_position":1,"injection_depth":0}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"prefix","enabled":true},{"identifier":"late","enabled":true},
                    {"identifier":"chatHistory","enabled":true},{"identifier":"suffix","enabled":true},{"identifier":"head","enabled":true},
                    {"identifier":"early","enabled":true},{"identifier":"tail","enabled":true}]}]}
        """#
        let parsed = try StoryPresetParser.parse(Data(json.utf8), fallbackName: "深度")
        #expect(parsed.summary.canSelect)
        let preset = try JSONDecoder().decode(StoryPresetVersion.self, from: JSONEncoder().encode(parsed))
        #expect(preset.entries.first?.injectionDepth == 4 && preset.entries.first?.injectionOrder == 100)
        var tavern = StoryTavernConfiguration()
        tavern.inlineImageGuidanceEnabled = false // This fixture asserts the exact unadorned slot order.
        tavern.worldBook.entries = [.init("前", constant: true, position: .beforeHistory),
                                    .init("后", constant: true, position: .afterHistory)]
        let turn = StoryTurn(id: UUID(), sequence: 1, action: "叩门", narration: "门开了。")
        let draft = try StoryGenerationBuilder.prepare(session: session(presetID: preset.summary.id), turns: [turn],
            preset: preset, action: "进门", configuration: config, tavern: tavern)
        let history = draft.sceneBrief.history.map(\.content)
        let expected = ["P", "前", "H"] + Array(history.dropLast()) + ["E", "L", "进门", "T", "后", "S"]
        struct Payload: Decodable { let messages: [StoryModelMessage] }
        #expect(try JSONDecoder().decode(Payload.self, from: draft.body).messages.map(\.content) == expected)

        // Move both world buckets away from their usual edges. Keep the two history
        // buckets, canon, the actual dialogue and absolute-depth entries exactly once.
        tavern.worldBook.entries += [.init("WB-{{user}}", constant: true, position: .beforePreset),
                                     .init("WA", constant: true, position: .afterPreset)]
        let definitions = #"{"identifier":"worldInfoBefore","marker":true},{"identifier":"worldInfoAfter","marker":true},{"identifier":"personaDescription","marker":true,"role":"user"},"#
        let order = #"{"identifier":"worldInfoAfter","enabled":true},{"identifier":"personaDescription","enabled":true},"#
        let slotted = json.replacingOccurrences(of: #""prompts":["#, with: #""prompts":["# + definitions)
            .replacingOccurrences(of: #"{"identifier":"chatHistory","enabled":true}"#, with: order + #"{"identifier":"chatHistory","enabled":true},{"identifier":"worldInfoBefore","enabled":true}"#)
        func assemble(_ source: String, branch: StorySession? = nil) throws -> [StoryModelMessage] {
            let imported = try StoryPresetParser.parse(Data(source.utf8), fallbackName: "槽位")
            let frozen = try JSONDecoder().decode(StoryPresetVersion.self, from: JSONEncoder().encode(imported))
            let draft = try StoryGenerationBuilder.prepare(session: branch ?? session(presetID: frozen.summary.id), turns: [turn],
                preset: frozen, action: "进门", configuration: config, tavern: tavern)
            let sent = try JSONDecoder().decode(Payload.self, from: draft.body).messages
            #expect(sent == draft.messages)
            return sent
        }
        let sent = try assemble(slotted)
        let identity = try #require(draft.sceneBrief.entries.first { $0.layer == .playerIdentity }).text
        let canon = "原著依据（仅限开局节选，不代表所有人物知情）：\n" + draft.session.opening
        let positioned = ["P", "WA", identity, "前", "H", canon, "叩门", "门开了。", "E", "L", "进门", "T", "后", "WB-渡客", "S"]
        #expect(sent.map(\.content) == positioned)
        #expect(sent[2].role == "user")
        let disabled = slotted.replacingOccurrences(of: #""worldInfoBefore","enabled":true"#, with: #""worldInfoBefore","enabled":false"#)
        #expect(try assemble(disabled).map(\.content) == positioned.filter { $0 != "WB-渡客" })
        let ids = ["charDescription", "scenario", "dialogueExamples", "charPersonality"]
        let markers = ids.map { "{\"identifier\":\"\($0)\",\"marker\":true}," }.joined()
        let enabled = ids.map { "{\"identifier\":\"\($0)\",\"enabled\":true}," }.joined()
        let cardSlots = slotted.replacingOccurrences(of: definitions, with: markers + definitions)
            .replacingOccurrences(of: order, with: enabled + order)
        #expect(try assemble(cardSlots) == sent) // No card: no invented snippets.
        let card = StoryTavernCard(name: "渡客", description: "描述甲", personality: "性格乙", scenario: "场景丙",
                                  firstMessage: "", mesExample: "示例丁", worldBookEntries: [])
        let branch = StorySession(id: UUID(), bookID: "book", versionID: "1", bookTitle: "渡口", roleKind: .original,
                                  roleName: "渡客", premise: "场景丙\n描述甲\n性格乙", opening: draft.session.opening,
                                  presetID: nil, createdAt: Date(), profile: card.sessionProfile)
        let examples = "角色卡对白示例（非已发生事件）：\n示例丁"
        var withCard = positioned
        withCard.insert(contentsOf: ["描述甲", "场景丙", examples, "性格乙"], at: 1)
        #expect(try assemble(cardSlots, branch: branch).map(\.content) == withCard)
    }

    @Test func independentWorldInfoImportsConstantKeywordAndDisabledEntries() throws {
        let source = #"""
        {"entries": {
          "0": {"comment":"守则","content":" 日落闭门。 ","constant":true,"order":20},
          "1": {"name":"门闩","content":"青铜门闩","key":["北门","North Gate"],"depth":2,"order":5,"disable":false},
          "2": {"content":"旧规矩","key":["北门"],"disable":true},
          "3": {"content":" \n "}
        }}
        """#
        let branch = UUID()
        let entries = try StoryWorldBookEntry.importSillyTavernJSON(Data(source.utf8), sessionID: branch)
        #expect(entries.count == 3)
        #expect(entries.allSatisfy { $0.sessionID == branch })
        let rule = try #require(entries.first { $0.name == "守则" })
        #expect(rule.constant && rule.enabled && rule.order == 20 && rule.content == " 日落闭门。 ")
        let gate = try #require(entries.first { $0.name == "门闩" })
        #expect(!gate.constant && gate.enabled && gate.scanDepth == 2 && gate.order == 5)
        #expect(gate.keywords == ["北门", "North Gate"])
        let disabled = try #require(entries.first { $0.content == "旧规矩" })
        #expect(!disabled.enabled && disabled.keywords == ["北门"])
        let hits = StoryWorldBook(entries: entries).references(turns: [], action: "去北门")
        #expect(hits[.beforeHistory]?.map(\.content) == [gate.content, rule.content])
    }

    @Test func arrayWorldInfoPreservesAliasesAndDeclarationOrder() throws {
        let source = #"{"entries":[{"content":"乙","keys":["B","b"],"scan_depth":0,"enabled":false},{"content":"甲"}]}"#
        let entries = try StoryWorldBookEntry.importSillyTavernJSON(Data(source.utf8))
        #expect(entries.map(\.content) == ["乙", "甲"])
        let first = try #require(entries.first)
        #expect(first.sessionID == nil && first.scanDepth == 0 && !first.enabled)
        #expect(first.keywords == ["B", "b"])

        let grouped = #"{"name":"book","entries":[{"content":"weak","key":["red"],"group":"tint","useGroupScoring":true},{"content":"specific","key":["red"],"keysecondary":["blue"],"selective":true,"extensions":{"group":"tint","use_group_scoring":true,"sticky":1,"cooldown":2,"delay":1}},{"content":"independent","constant":true}]}"#
        let rows = try StoryWorldBookEntry.importSillyTavernJSON(Data(grouped.utf8)).map { StoryWorldBookRecord(entry: $0, sessionID: nil) }
        var book = StoryWorldBook(entries: rows.map(\.entry))
        let id = rows[1].id
        func turns(_ n: Int) -> [StoryTurn] {
            (0..<n).map { .init(id: UUID(), sequence: $0 + 1, action: "-", narration: "-") }
        }
        func contents(_ n: Int, _ action: String) -> [String] {
            book.references(turns: turns(n), action: action)[.beforeHistory]?.map(\.content) ?? []
        }
        #expect(contents(0, "red blue") == ["weak", "independent"]) // delay also gates recursion
        let preview = book.references(turns: turns(1), action: "red blue")
        #expect(preview[.beforeHistory]?.map(\.content) == ["specific", "independent"])
        #expect(preview.newActivations == [id])
        #expect(contents(1, "red") == ["weak", "independent"]) // discarded preview starts no timer
        book.lastActivation[id] = 2 // simulate only the snapshot read after a successful commit
        #expect(contents(2, "-") == ["specific", "independent"])
        #expect(book.references(turns: turns(2), action: "red blue").newActivations.isEmpty) // no sticky renewal
        #expect(contents(3, "red blue") == ["weak", "independent"])
        #expect(contents(4, "red blue") == ["weak", "independent"])
        #expect(contents(5, "red blue") == ["specific", "independent"])

        let positioned = #"""
        {"entries":[
          {"content":"deep","position":4,"depth":20,"role":2,"scanDepth":0,"key":["open"],"order":8},
          {"content":"edge","position":"before_char","extensions":{"position":"at_depth","depth":0,"role":"user"},"constant":true,"order":3},
          {"content":"secret","position":"4","constant":true},
          {"content":"ordinary","position":3,"constant":true}
        ]}
        """#
        var parsed = try StoryWorldBookEntry.importSillyTavernJSON(Data(positioned.utf8))
        try #require(parsed.count == 4)
        #expect(parsed[1].scanDepth == nil && parsed[2].triggers.injectionRole == "system")
        parsed[2].spoilerGuard = true
        let data = try JSONEncoder().encode(parsed.map { StoryWorldBookRecord(entry: $0, sessionID: nil) })
        let saved = try JSONDecoder().decode([StoryWorldBookRecord].self, from: data)
        let restored = StoryWorldBook(entries: saved.map(\.entry))
        let past = [StoryTurn(id: UUID(), sequence: 1, action: "open", narration: "-")]
        let miss = restored.references(turns: past, action: "-")
        #expect(miss.atDepth.map { $0.message.content } == ["edge"]) // depth 20 is not a scan window
        let hit = restored.references(turns: past, action: "open")
        #expect(hit.atDepth.map { $0.message.content } == ["edge", "deep"])
        #expect(hit.atDepth.map { $0.message.role } == ["user", "assistant"])
        #expect(hit.atDepth.map { $0.depth } == [0, 20] && hit.atDepth.map { $0.order } == [3, 8])
        #expect(hit.guarded == ["secret"] && hit[.afterHistory]?.map(\.content) == ["ordinary"])
    }

    @Test func recursiveWorldInfoStopsAtFixedPointAndNeverRepeatsEntries() {
        let book = StoryWorldBook(entries: [
            .init("第四轮", keywords: ["终点"]),
            .init("终点", keywords: ["路标"]),
            .init("路标和起点", keywords: ["地图"]),
            .init("地图", keywords: ["起点"]),
            .init("不可递归", keywords: ["地图"], preventRecursion: true),
            .init("禁用", enabled: false, keywords: ["地图"])
        ])
        let hits = book.references(turns: [], action: "起点")
        #expect(hits[.beforeHistory]?.map(\.content) == ["第四轮", "终点", "路标和起点", "地图"])
        // A cycle stops when no new row is admitted. An unrelated long chain is not cut
        // short merely because an earlier build used a fixed number of scan passes.
        let chain: [StoryWorldBookEntry] = (0..<8).map { index in
            .init("point-\((index + 1) % 8)", keywords: ["point-\(index)"])
        }
        let cycle = StoryWorldBook(entries: chain).references(turns: [], action: "point-0")
        #expect(cycle[.beforeHistory]?.map(\.content) == chain.map(\.content))
        #expect(book.references(turns: [], action: "地图")[.beforeHistory]?.contains { $0.content == "不可递归" } == true)
    }

    @Test func worldInfoProbabilityUsesOneRollPerMatchingEntry() {
        let book = StoryWorldBook(entries: [
            .init("必出", constant: true, probability: 100), .init("不出", constant: true, probability: 0),
            .init("随机", keywords: ["行动", "必出"], probability: 40)
        ])
        func hits(_ roll: Int) -> [String] {
            var draws = 0
            let result = book.references(turns: [], action: "行动") { draws += 1; return roll }
            #expect(draws == 1)
            return result[.beforeHistory]?.map(\.content) ?? []
        }
        #expect(hits(39) == ["必出", "随机"])
        #expect(hits(40) == ["必出"])
    }

    @Test func characterCardImportsOnlyGroupedWorldInfoFromEitherEnvelope() throws {
        let lore = #"{"name":"城规","entries":[{"content":"日落闭门","constant":true,"extensions":{"probability":100,"prevent_recursion":true}},{"content":"旧规","constant":true,"enabled":false}]}"#
        let card = #"{"name":"角色","description":"不导入","character_book":\#(lore)}"#
        for source in [card, #"{"data":\#(card)}"#] {
            let entries = try StoryWorldBookEntry.importSillyTavernJSON(Data(source.utf8))
            #expect(entries.map(\.content) == ["日落闭门", "旧规"])
            #expect(entries.allSatisfy { $0.groupName == "城规" })
            #expect(try #require(entries.first).preventRecursion)
            var book = StoryWorldBook(entries: entries + [.init("常驻", constant: true)])
            book.disabledGroups.insert("城规")
            #expect(book.references(turns: [], action: "")[.beforeHistory]?.map(\.content) == ["常驻"])
            book.disabledGroups.remove("城规")
            #expect(book.references(turns: [], action: "")[.beforeHistory]?.map(\.content) == ["日落闭门", "常驻"])
        }
    }

    @Test func quickRepliesImportLiteralAssignmentsAndEditableDrafts() throws {
        let source = #"""
        {"qrList":[{"label":"记路","message":"/setvar key=方向 北 | /setvar key=方向 正东\n/setvar 地点 North Gate\n出发"},
                   {"label":"确认","message":"/setvar key=确认 是"}, {"label":"草稿","message":"甲 | 乙\n/send"}]}
        """#
        let actions = try StoryQuickAction.importSillyTavernQuickRepliesJSON(Data(source.utf8))
        #expect(actions.map(\.title) == ["记路", "确认", "草稿"])
        #expect(actions.map(\.draftText) == ["出发", nil, "甲 | 乙\n/send"])
        #expect(actions.map(\.variableUpdates) == [["方向": "正东", "地点": "North Gate"], ["确认": "是"], [:]])
    }

    @Test func quickActionsRoundTripDraftsAndVariableUpdates() throws {
        let actions = [StoryQuickAction(title: "问路", draftText: "请问渡口在哪？"),
                       StoryQuickAction(title: "记下地点", variableUpdates: ["地点": "渡口"])]
        let data = try JSONEncoder().encode(actions)
        #expect(try JSONDecoder().decode([StoryQuickAction].self, from: data) == actions)
        #expect(actions[0].variableUpdates.isEmpty && actions[1].draftText == nil)
    }

    @Test func northGateReferencesRespectScanWindowPositionsAndSharedBudget() throws {
        let s = session()
        var tavern = StoryTavernConfiguration()
        tavern.worldBook = StoryWorldBook(entries: [
            .init("尾", constant: true, position: .afterPreset),
            .init("略", constant: true, position: .beforePreset, order: 1),
            .init("首", constant: true, position: .beforePreset),
            .init("门闩", keywords: ["北门"]),
            .init("禁", enabled: false, constant: true, order: -2),
            .init("超过五字的条目", constant: true, order: -1),
            .init("哨", pattern: try NSRegularExpression(pattern: "守[卫卒]"), position: .afterHistory)
        ], scanDepth: 1, characterBudget: 5)
        func draft(_ action: String, _ turns: [StoryTurn] = []) throws -> StoryGenerationDraft {
            try StoryGenerationBuilder.prepare(session: s, turns: turns, preset: nil, action: action, configuration: config, tavern: tavern)
        }
        let gate = StoryTurn(id: UUID(), sequence: 1, action: "走向北门", narration: "守卒抬手。")
        let away = StoryTurn(id: UUID(), sequence: 2, action: "回家", narration: "灯火已熄。")
        let miss = try draft("等天亮", [gate, away])
        #expect(!miss.messages.contains { $0.content == "门闩" || $0.content == "哨" })
        let hit = try draft("问路", [gate])
        let plain = try StoryGenerationBuilder.prepare(session: s, turns: [gate], preset: nil, action: "问路", configuration: config)
        let writer = try #require(plain.messages.first)
        let expected = ["首", writer.content, "门闩"] + plain.messages.dropFirst().map(\.content) + ["哨", "尾"]
        #expect(hit.messages.map(\.content) == expected)
        #expect(!hit.sceneBrief.entries.contains { $0.text == "门闩" })
        #expect(hit.sceneBrief.entries.first { $0.layer == .canonOpening }?.text == s.opening)
        #expect(try draft("去北门").messages.contains { $0.content == "门闩" })
    }

    @Test func displayRulesNeverRewriteSavedNarrationOrPromptHistory() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let s = try await f.service.startStory(book: book, roleKind: .original, roleName: "渡客", premise: "")
        var hide = try StoryRegexPipeline.Rule(.display, pattern: "(?s)<think>.*?</think>", replacement: "")
        var tavern = StoryTavernConfiguration()
        tavern.regex = try StoryRegexPipeline([hide, .init(.promptHistory, pattern: "木门", replacement: "石门", order: 2),
                                              .init(.promptHistory, pattern: "旧门", replacement: "木门", order: 1)])
        let draft = try await f.service.prepareStoryGeneration(session: s, expectedCount: 0, action: "推旧门", configuration: config, tavern: tavern)
        let raw = "<think>听\n风</think>旧门开了。"
        _ = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in raw }
        let reopened = try LibraryStore(root: f.managed)
        let rows = try await reopened.storyTurns(sessionID: s.id)
        let turn = try #require(rows.first)
        #expect(draft.regex.displayText(turn.narration) == "旧门开了。")
        hide.enabled = false
        #expect(StoryRegexPipeline([hide]).displayText(turn.narration) == raw)
        #expect(turn.narration == raw)
        let next = try await f.service.prepareStoryGeneration(session: s, expectedCount: 1, action: "看旧门", configuration: config, tavern: tavern)
        #expect(next.messages.contains { $0.role == "assistant" && $0.content == "<think>听\n风</think>石门开了。" })
        #expect(next.messages.contains { $0.content == "推石门" })
        #expect(next.messages.last?.content == "看旧门")

        var mixed = tavern
        mixed.regex = tavern.regex.addingPresetRules([
            .init(name: "仅提示词", pattern: "/看旧门/g", replacement: "看侧门", enabled: true,
                  stages: [.promptHistory], placement: [1], maxDepth: 0, runOnEdit: false)
        ])
        let formatted = try await f.service.prepareStoryGeneration(session: s, expectedCount: 1, action: "看旧门",
                                                                    configuration: config, tavern: mixed)
        #expect(formatted.messages.last?.content == "看侧门")
        #expect(formatted.action == "看旧门")
        #expect(formatted.messages.contains { $0.content == "推石门" })
    }

    @Test func copperKeyDebitRequiresCommitAndStaysInItsBranch() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let a = try await f.service.startStory(book: book, roleKind: .original, roleName: "渡客", premise: "")
        let b = try await f.service.forkStory(sessionID: a.id, after: 0, expectedCount: 0)
        var tavern = StoryTavernConfiguration()
        tavern.plugins = [CopperKeySamplePlugin()]
        func draft(_ s: StorySession, count: Int) async throws -> StoryGenerationDraft {
            try await f.service.prepareStoryGeneration(session: s, expectedCount: count, action: "用铜钥匙开北门", configuration: config, tavern: tavern)
        }
        func hasKey(_ d: StoryGenerationDraft) -> Bool { d.messages.contains { $0.role == "system" && $0.content.contains("持有一把铜钥匙") } }
        let cancelled = try await draft(a, count: 0)
        await #expect(throws: CancellationError.self) {
            try await f.service.runConfirmedStoryGeneration(cancelled) { _, _ in throw CancellationError() }
        }
        let retry = try await draft(a, count: 0)
        #expect(hasKey(cancelled) && hasKey(retry))
        // Even a complete, staged reply has no write authority by itself.
        var abandoned = retry.pluginAttempt
        abandoned.afterModelReply("北门开了。")
        #expect(abandoned.context.values["sample.copperKey"] == "0")
        let beforeCommit = try await draft(a, count: 0)
        #expect(hasKey(beforeCommit))
        _ = try await f.service.runConfirmedStoryGeneration(retry) { _, _ in "北门开了。" }
        let spent = try await draft(a, count: 1)
        #expect(!hasKey(spent) && spent.messages.contains { $0.content.contains("铜钥匙已消耗") })
        let sibling = try await draft(b, count: 0)
        #expect(hasKey(sibling))
    }

    @Test func boundPresetRegexFiltersHistoryAndDisplayWithExplicitOverrides() throws {
        let json = #"""
        {"prompts":[{"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"chatHistory","enabled":true}]}],
         "extensions":{"regex_scripts":[
           {"findRegex":"/(旧)门/g","replaceString":"$1桥","promptOnly":true,"placement":[2]},
           {"findRegex":"门","replaceString":"窗","markdownOnly":true},
           {"findRegex":"桥","replaceString":"路","disabled":true,"promptOnly":true},
           {"findRegex":"旧","replaceString":"新"}]}}
        """#
        let preset = try StoryPresetParser.parse(Data(json.utf8), fallbackName: "桥").authorizingPresetRegex(true)
        let s = session(presetID: preset.summary.id)
        let turn = StoryTurn(id: UUID(), sequence: 1, action: "推旧门", narration: "旧门旁还有旧门")
        func preview(_ tavern: StoryTavernConfiguration = .init()) throws -> StoryGenerationDraft {
            var plain = tavern; plain.illustrationMode = .off
            return try StoryGenerationBuilder.prepare(session: s, turns: [turn], preset: preset, action: "过旧门", configuration: config, tavern: plain)
        }
        struct Payload: Decodable { let messages: [StoryModelMessage] }
        let automatic = try preview()
        let messages = try JSONDecoder().decode(Payload.self, from: automatic.body).messages
        #expect(messages.contains { $0.role == "assistant" && $0.content == "旧桥旁还有旧桥" })
        #expect(messages.contains { $0.content == "推旧门" } && messages.last?.content == "过旧门")
        #expect(automatic.regex.displayText(turn.narration) == "旧窗旁还有旧窗")
        var tavern = StoryTavernConfiguration()
        // Same-pattern overrides must not cascade through the preset replacement.
        tavern.regex = try StoryRegexPipeline([.init(.display, pattern: "门", replacement: "木门")])
        #expect(try preview(tavern).regex.displayText(turn.narration) == "旧木门旁还有旧木门")
    }

    @Test func taggedVariablesRequireCommitAndRoundTripOnlyTheirBranch() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let url = f.root.appendingPathComponent("vars.json")
        let json = #"{"prompts":[{"identifier":"A","role":"system","content":"门={{var::门}}"},{"identifier":"chatHistory","marker":true}],"prompt_order":[{"character_id":100001,"order":[{"identifier":"A","enabled":true},{"identifier":"chatHistory","enabled":true}]}]}"#
        try Data(json.utf8).write(to: url)
        let preset = try await f.service.importStoryPreset(from: url)
        let a = try await f.service.startStory(book: book, roleKind: .original, roleName: "渡客", premise: "", presetID: preset.summary.id)
        let b = try await f.service.forkStory(sessionID: a.id, after: 0, expectedCount: 0)
        var tavern = StoryTavernConfiguration()
        tavern.plugins = [StoryVariablePlugin(includeSummary: true)]
        func preview(_ s: StorySession, count: Int) async throws -> StoryGenerationDraft {
            try await f.service.prepareStoryGeneration(session: s, expectedCount: count, action: "敲门", configuration: config, tavern: tavern)
        }
        let first = try await preview(a, count: 0)
        let empty = try await f.service.exportStoryVariables(sessionID: a.id)
        let reply = #"风起。<YJ_VARS>{"门":"已开"}</YJ_VARS><YJ_VARS>bad</YJ_VARS>"#
        var abandoned = first.pluginAttempt
        abandoned.afterModelReply(reply)
        let retry = try await preview(a, count: 0)
        #expect(retry.messages.first?.content == "门={{var::门}}")
        #expect(try await f.service.exportStoryVariables(sessionID: a.id) == empty)
        _ = try await f.service.runConfirmedStoryGeneration(retry) { _, _ in reply }
        let next = try await preview(a, count: 1)
        #expect(next.messages.first?.content == "门=已开")
        #expect(next.messages.contains { $0.content == "本分支变量：\n门=已开" })
        let snapshot = try await f.service.exportStoryVariables(sessionID: a.id)
        #expect(snapshot.values == ["门": "已开"])
        let bytes = try JSONEncoder().encode(snapshot)
        try await f.service.importStoryVariables(empty)
        #expect(try await preview(a, count: 1).messages.first?.content == "门={{var::门}}")
        let decoded = try JSONDecoder().decode(StoryVariableSnapshot.self, from: bytes)
        try await f.service.importStoryVariables(decoded)
        #expect(try await preview(a, count: 1).messages.first?.content == "门=已开")
        #expect(try await preview(b, count: 0).messages.first?.content == "门={{var::门}}")
    }

    @Test func recurringSummaryRunsOnlyOnEnabledCommitIntervals() async throws {
        struct Summary: StoryRecurringTask {
            func summary(for turn: StoryTurn, sessionID: UUID) async -> String? { "第\(turn.sequence)幕" }
        }
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let a = try await f.service.startStory(book: book, roleKind: .original, roleName: "渡客", premise: "")
        let b = try await f.service.forkStory(sessionID: a.id, after: 0, expectedCount: 0)
        let disabled = StoryRecurringTaskPlugin(every: 2, task: Summary())
        let enabled = StoryRecurringTaskPlugin(every: 2, enabled: true, task: Summary())
        func commit(_ s: StorySession, _ count: Int, _ hook: StoryRecurringTaskPlugin) async throws -> StoryTurn {
            var tavern = StoryTavernConfiguration()
            tavern.plugins = [hook]
            let draft = try await f.service.prepareStoryGeneration(session: s, expectedCount: count, action: "问路", configuration: config, tavern: tavern)
            return try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "往北。" }
        }
        _ = try await commit(a, 0, enabled)
        #expect(await f.service.storySummaryDrafts(sessionID: a.id).isEmpty)
        let second = try await commit(a, 1, enabled)
        let drafts = await f.service.storySummaryDrafts(sessionID: a.id)
        #expect(drafts.map(\.text) == ["第2幕"])
        #expect(drafts.first?.sessionID == a.id && drafts.first?.turnID == second.id)
        _ = try await commit(b, 0, disabled)
        _ = try await commit(b, 1, disabled)
        #expect(await f.service.storySummaryDrafts(sessionID: b.id).isEmpty)
    }

    @Test func sqliteTavernReopenRestoresScopedRulesAndCommittedVariables() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let a = try await f.service.startStory(book: book, roleKind: .original, roleName: "甲", premise: "")
        let b = try await f.service.forkStory(sessionID: a.id, after: 0, expectedCount: 0)
        let global = StoryWorldBookRecord(content: "通行守则", constant: true, priority: -1, position: .beforePreset)
        var local = StoryWorldBookRecord(sessionID: a.id, keywords: ["问路", "渡口"], content: "旧称", scanDepth: 0, position: .afterPreset)
        try await f.service.saveStoryWorldBookEntry(global)
        try await f.service.saveStoryWorldBookEntry(local)
        local.content = "甲局渡口"
        try await f.service.saveStoryWorldBookEntry(local)
        let shared = StoryRegexRecord(name: "地名", pattern: "渡口", replacement: "码头", stage: .display, priority: -1)
        let privateRule = StoryRegexRecord(sessionID: a.id, name: "甲局别名", pattern: "码头", replacement: "北岸", stage: .display)
        try await f.service.saveStoryRegexRule(shared)
        try await f.service.saveStoryRegexRule(privateRule)
        let draft = try await f.service.prepareStoryGeneration(session: a, expectedCount: 0, action: "问路", configuration: config)
        let sibling = StoryVariableSnapshot(sessionID: b.id, values: ["门": "未开"])
        try await f.service.importStoryVariables(sibling)
        // A write since preview must not be erased by committing the staged delta.
        try await f.service.importStoryVariables(.init(sessionID: a.id, values: ["方向": "北"]))
        let raw = #"渡口。<YJ_VARS>{"门":"已开"}</YJ_VARS>"#
        _ = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in raw }

        let service = LibraryService(store: try LibraryStore(root: f.managed))
        #expect(try await service.storyWorldBookEntries(sessionID: a.id).excludingAutoDistilled == [global, local])
        #expect(try await service.storyWorldBookEntries(sessionID: b.id).excludingAutoDistilled == [global])
        #expect(try await service.storyRegexRules(sessionID: a.id) == [shared, privateRule])
        #expect(try await service.storyRegexRules(sessionID: b.id) == [shared])
        let variables = try await service.exportStoryVariables(sessionID: a.id)
        #expect(variables.values == ["门": "已开", "方向": "北"])
        #expect(try await service.exportStoryVariables(sessionID: b.id) == sibling)
        var request = StoryTavernConfiguration()
        request.plugins = [StoryVariablePlugin(includeSummary: true)]
        let next = try await service.prepareStoryGeneration(session: a, expectedCount: 1, action: "问路", configuration: config, tavern: request)
        #expect(next.messages.first?.content == global.content && next.messages.last?.content == local.content)
        #expect(next.messages.contains { $0.content.contains("门=已开") })
        #expect(next.regex.displayText("渡口") == "北岸")
        let miss = try await service.prepareStoryGeneration(session: a, expectedCount: 1, action: "歇息", configuration: config)
        #expect(!miss.messages.contains { $0.content == local.content }) // depth zero ignores the saved 问路 action
        try await service.deleteStoryWorldBookEntry(id: local.id)
        try await service.deleteStoryRegexRule(id: privateRule.id)
        try await service.deleteStoryVariables(sessionID: a.id)
        #expect(try await service.storyWorldBookEntries(sessionID: a.id).excludingAutoDistilled == [global])
        #expect(try await service.storyRegexRules(sessionID: a.id) == [shared])
        #expect(try await service.exportStoryVariables(sessionID: a.id).values.isEmpty)
        #expect(try await service.exportStoryVariables(sessionID: b.id) == sibling)
    }
}
