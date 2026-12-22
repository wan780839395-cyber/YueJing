import Foundation
import Testing
@testable import ReaderDomain

struct StoryImmersiveTests {
    private let config = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!, model: "fixture")
    private let presetJSON = #"{"temperature":0.4,"prompts":[{"identifier":"main","role":"system","content":"保持节奏。"},{"identifier":"chatHistory","marker":true}],"prompt_order":[{"character_id":100001,"order":[{"identifier":"main","enabled":true},{"identifier":"chatHistory","enabled":true}]}]}"#

    @Test func runtimeRecordFreezesSamplingAndExplicitHistoryWindow() throws {
        var record = StoryModelVault.Record(endpoint: config.endpoint.absoluteString, model: config.model, apiKey: "", approvedLANEndpoint: nil)
        func restored() throws -> StoryModelConfiguration {
            try JSONDecoder().decode(StoryModelVault.Record.self, from: JSONEncoder().encode(record)).validated()
        }
        #expect(try restored().runtime == .default)
        var settings = StoryModelRuntimeSettings()
        settings.streamEnabled = false; settings.firstTokenTimeoutSeconds = 17; settings.totalTimeoutSeconds = 430
        settings.defaultTemperature = 0.8; settings.defaultTopP = 0.9; settings.contextTurnLimit = 2
        settings.defaultMaxTokens = 2400; settings.defaultFrequencyPenalty = 0.1; settings.defaultPresencePenalty = -0.2
        record.runtime = settings
        var saved = try restored()
        #expect(saved.runtime == settings)
        let p = try StoryPresetParser.parse(Data(presetJSON.utf8), fallbackName: "节奏")
        let s = StorySession(id: UUID(), bookID: "b", versionID: "v", bookTitle: "原书", roleKind: .original,
                             roleName: "来客", premise: "", opening: "山路", presetID: p.summary.id, createdAt: Date())
        let turns = (1...11).map { StoryTurn(id: UUID(), sequence: $0, action: "走", narration: "第\($0)步") }
        func prepare() throws -> StoryGenerationDraft {
            var plain = StoryTavernConfiguration(); plain.illustrationMode = .off
            return try StoryGenerationBuilder.prepare(session: s, turns: turns, preset: p, action: "停", configuration: saved, tavern: plain)
        }
        let d = try prepare()
        var extended = settings
        extended.firstTokenTimeoutSeconds = 300; extended.totalTimeoutSeconds = 600
        let refreshed = d.withUpdatedRuntime(extended)
        #expect(refreshed.id == d.id && refreshed.body == d.body && refreshed.messages == d.messages)
        #expect(d.configuration.runtime == settings && refreshed.configuration.runtime == extended)
        let longRequest = try StoryModelTransport.request(configuration: refreshed.configuration, body: refreshed.body, record: record)
        #expect(longRequest.timeoutInterval == 300)
        #expect(StoryModelSessionPolicy.settings(for: refreshed.endpoint, timeout: longRequest.timeoutInterval).timeoutIntervalForRequest == 300)
        let request = try StoryModelTransport.request(configuration: saved, body: d.body, record: record)
        #expect(request.timeoutInterval == settings.firstTokenTimeoutSeconds)
        let bytes = try #require(request.httpBody)
        let json = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(json["stream"] as? Bool == false && json["temperature"] as? Double == 0.4 && json["top_p"] as? Double == 0.9)
        #expect(json["max_tokens"] as? Int == 2400 && json["presence_penalty"] as? Double == -0.2 && json["frequency_penalty"] as? Double == 0.1)
        #expect(d.omittedTurns == 9 && d.messages.suffix(5).map(\.content) == ["走", "第10步", "走", "第11步", "停"])
        for limit: Int? in [nil, 0, -1] {
            saved.runtime.contextTurnLimit = limit
            #expect(try prepare().omittedTurns == 0)
        }
    }

    @Test func deletingPresetKeepsBranchAndTurnAcrossReopen() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let p = try await f.service.store.saveStoryPreset(StoryPresetParser.parse(Data(presetJSON.utf8), fallbackName: "节奏"))
        let book = try await f.install(f.archive()).book
        let s = try await f.service.startStory(book: book, roleKind: .canon, roleName: "甲", premise: "", presetID: p.summary.id)
        let turn = try await f.service.store.playStoryTurn(sessionID: s.id, expectedCount: 0, action: "出门")
        try await f.service.deleteStoryPreset(id: p.summary.id)
        let fresh = try LibraryStore(root: f.managed)
        let session = try #require(try await fresh.storySessions().first { $0.id == s.id })
        #expect(session.presetID == nil && session.opening == s.opening)
        #expect(try await fresh.storyTurns(sessionID: s.id) == [turn])
        #expect(try await fresh.storyPresets().isEmpty)
        do { try await f.service.deleteStoryPreset(id: p.summary.id); Issue.record("Missing preset was reported as deleted") }
        catch StoryPresetStorageError.unavailable { }
    }

    @Test func editedStoryTurnPreservesOriginAcrossReopen() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let s = try await f.service.startStory(book: book, roleKind: .canon, roleName: "甲", premise: "")
        let draft = try await f.service.prepareStoryGeneration(session: s, expectedCount: 0, action: "问路", configuration: config)
        let turn = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "桥下无人。" }
        let next = try await f.service.store.playStoryTurn(sessionID: s.id, expectedCount: 1, action: "过桥")
        let action = String(repeating: "等潮水退去。", count: 500)
        let edited = try await f.service.editStoryTurn(sessionID: s.id, turnID: turn.id, action: action, narration: nil)
        #expect(edited.action == action && edited.narration == turn.narration)
        let revised = try await f.service.editStoryTurn(sessionID: s.id, turnID: turn.id, action: nil, narration: "桥上有人。")
        #expect(revised == StoryTurn(id: turn.id, sequence: turn.sequence, action: action, narration: "桥上有人。", modelName: config.model))
        let fresh = try LibraryStore(root: f.managed)
        #expect(try await fresh.storyTurns(sessionID: s.id) == [revised, next])
    }

    @Test func popLastStoryTurnChecksCountAndRemovesOnlyItsJob() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let s = try await f.service.startStory(book: book, roleKind: .canon, roleName: "甲", premise: "")
        func pendingTurn(_ count: Int) async throws -> StoryTurn {
            let draft = try await f.service.prepareStoryGeneration(session: s, expectedCount: count, action: "寻路", configuration: config)
            return try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "桥边起雾。" + StoryMemoryProtocol.marker + "{broken" }
        }
        let first = try await pendingTurn(0)
        let last = try await pendingTurn(1)
        do {
            _ = try await f.service.popLastStoryTurn(sessionID: s.id, expectedCount: 1)
            Issue.record("Stale pop removed a turn")
        } catch StoryTurnError.staleCount { }
        #expect(try await f.service.store.storyTurns(sessionID: s.id) == [first, last])
        #expect(try await f.service.store.storyMemoryPending(sessionID: s.id) == [first, last])
        let removed = try await f.service.popLastStoryTurn(sessionID: s.id, expectedCount: 2)
        #expect(removed == last)
        let fresh = try LibraryStore(root: f.managed)
        #expect(try await fresh.storyTurns(sessionID: s.id) == [first])
        #expect(try await fresh.storyMemoryPending(sessionID: s.id) == [first])
        let replacement = try await fresh.playStoryTurn(sessionID: s.id, expectedCount: 1, action: removed.action)
        #expect(replacement.sequence == last.sequence && replacement.id != last.id)
    }

    @Test func localFactSnippetsFindDistantMatchesAndRespectRequestedCount() {
        let lines = ["阿宁在桥下等候。", "阿宁将铜钥匙交给船夫。"] + (1...5).map { "铜钥匙第\($0)次出现。" }
        let text = String(repeating: "无关的开篇。", count: 16000) + "\n" + lines.joined(separator: "\n")
        let keys = [" 阿宁 ", "", "铜钥匙", "阿宁"]
        #expect(StoryBookFactExtractor.extractSnippets(for: keys, from: text) == Array(lines.prefix(5)))
        #expect(StoryBookFactExtractor.extractSnippets(for: keys, from: text, maxSnippets: lines.count) == lines)
        #expect(StoryBookFactExtractor.extractSnippets(for: keys, from: text, maxSnippets: 0).isEmpty)
        #expect(StoryBookFactExtractor.extractSnippets(for: ["无人提及的线索", "  "], from: text).isEmpty)
    }

    @Test func localFactKeywordsSegmentChineseAndDeduplicateEnglish() {
        let keys = StoryBookFactExtractor.extractKeywords(from: ["我们在北京寻找 Orion。", "The ORION and 北京"], roleName: " 阿宁 ")
        #expect(keys.contains("北京") && keys.contains("阿宁"))
        #expect(keys.filter { $0.lowercased() == "orion" }.count == 1)
        #expect(Set(keys.map { $0.lowercased() }).count == keys.count)
        #expect(Set(keys.map { $0.lowercased() }).isDisjoint(with: ["在", "我们", "the", "and"]))
    }

    @Test func continuationInjectsGuardedLocalFactsFromActionSceneAndRole() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let url = f.root.appendingPathComponent("码头.txt")
        let facts = ["Orion 守着东门。", "Sirius 留下铃铛。", "阿宁撑着竹筏。"]
        let fourthHit = "阿宁后来去了山中。"
        let seventhOverflow = ["阿宁收起斗笠。", "阿宁点亮灯笼。", "阿宁渡过寒江。", "阿宁踏雪归来。"]
        let bookText = (["第一章 初至", "雨停了。", "第二章 码头"] + facts + [fourthHit] + seventhOverflow).joined(separator: "\n")
        try (Data([0xef, 0xbb, 0xbf]) + Data(bookText.utf8)).write(to: url)
        let book = try await f.install(url).book
        let s = try await f.service.startStory(book: book, roleKind: .canon, roleName: "阿宁", premise: "")
        #expect(!s.opening.contains(facts[0]))
        let first = try await f.service.prepareStoryGeneration(session: s, expectedCount: 0, action: "等候", configuration: config)
        _ = try await f.service.runConfirmedStoryGeneration(first) { _, _ in "Sirius。" }
        let preset = try StoryPresetParser.parse(Data(presetJSON.utf8), fallbackName: "节奏")
        for selection: StoryPresetVersion? in [nil, preset] {
            let draft = try await f.service.prepareStoryGeneration(session: s, expectedCount: 1, action: "orion", configuration: config, preset: selection)
            let payload = try #require(JSONSerialization.jsonObject(with: draft.body) as? [String: Any])
            let wire = try #require(payload["messages"] as? [[String: String]])
            if selection != nil {
                let refs = wire.filter { $0["role"] == "system" && $0["content"]?.hasPrefix("【防穿帮保密红线") == true }
                #expect(refs.count == 1)
                let reference = try #require(refs.first?["content"])
                #expect(facts.allSatisfy { reference.contains($0) } && reference.contains(fourthHit))
                #expect(reference.contains("以本分支为准") && reference.contains("严禁把已改写剧情回退成原著"))
                #expect(!wire.contains { $0["content"]?.contains("未知事实留白协议") == true })
                continue
            }
            let refs = wire.filter { $0["role"] == "system" && $0["content"]?.hasPrefix("【防穿帮保密红线") == true }
            #expect(refs.count == 1)
            let reference = try #require(refs.first?["content"])
            #expect(facts.allSatisfy { reference.contains($0) } && reference.contains(fourthHit))
            #expect(reference.contains("以本分支为准") && reference.contains("活世界自由上演") && reference.contains("角色不得未卜先知"))
        }
    }

    @Test func defaultContinuationSendsGuardedExcerptsWithoutTheRestOfTheBook() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let url = f.root.appendingPathComponent("来信.txt")
        let actionFact = "Orion 收下了一封信。", sceneFact = "Lyra 认得信上的笔迹。"
        let privateMarker = "UNRELATED_BOOK_TEXT_ONLY", unchosenFact = "Vega 拆开了第二封信。"
        let text = ["第一章 雨夜", "雨落了下来。", "第二章 邮局", actionFact, sceneFact, unchosenFact, privateMarker].joined(separator: "\n")
        try (Data([0xef, 0xbb, 0xbf]) + Data(text.utf8)).write(to: url)
        let book = try await f.install(url).book
        let session = try await f.service.startStory(book: book, roleKind: .original, roleName: "旅人", premise: "",
                                                     customOpening: "Lyra。<small>1️⃣ Vega</small>")
        let draft = try await f.service.prepareStoryGeneration(session: session, expectedCount: 0, action: "Orion", configuration: config)
        let payload = try #require(JSONSerialization.jsonObject(with: draft.body) as? [String: Any])
        let messages = try #require(payload["messages"] as? [[String: String]])
        let reference = try #require(messages.first { $0["role"] == "system" && $0["content"]?.contains(actionFact) == true }?["content"])
        #expect(reference.contains(sceneFact) && reference.hasPrefix("【防穿帮保密红线"))
        #expect(reference.contains("留白") && messages.contains { $0["content"]?.contains("未知事实留白协议") == true })
        #expect(!messages.contains { $0["content"]?.contains(unchosenFact) == true })
        #expect(!String(decoding: draft.body, as: UTF8.self).contains(privateMarker))
    }

    @Test func epubFactMissLeavesRequestMessagesUnchanged() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let s = try await f.service.startStory(book: book, roleKind: .original, roleName: "甲", premise: "")
        let miss = try await f.service.prepareStoryGeneration(session: s, expectedCount: 0, action: "Orion", configuration: config)
        let baseline = try StoryGenerationBuilder.prepare(session: s, turns: [], preset: nil, action: "Orion", configuration: config)
        #expect(miss.messages == baseline.messages)
        let hit = try await f.service.prepareStoryGeneration(session: s, expectedCount: 0, action: "second", configuration: config)
        #expect(hit.messages.count == miss.messages.count + 1)
        #expect(hit.messages.contains { $0.role == "system" && $0.content.hasPrefix("【防穿帮保密红线") && $0.content.contains("Second chapter") })
        let reader = try await f.service.openEPUB(id: book.id)
        // The asserted title has been read. Merely landing at offset 0 must not disclose it.
        let position = EPUBReadingPosition(bookID: book.id, versionID: book.versionID, path: "OPS/two.xhtml",
                                           node: 0, utf16Offset: "Second chapter".utf16.count)
        let token = try await reader.beginNavigation(path: position.path)
        #expect(try await reader.markReady(token))
        try await reader.close(position: position, sequence: 1, token: token, preferences: reader.preferences)
        let advanced = try await f.service.prepareStoryGeneration(session: s, expectedCount: 0, action: "second", configuration: config)
        #expect(advanced.messages.contains { $0.role == "system" && $0.content.hasPrefix("【原著已读参考】") && $0.content.contains("Second chapter") })
    }

    @Test func spoilerGuardPersistsAndRoutesOnlyMatchedLoreAcrossReopen() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let s = try await f.service.startStory(book: book, roleKind: .original, roleName: "来客", premise: "")
        let lore = StoryWorldBookRecord(sessionID: s.id, keywords: ["信封"], content: "真正的寄信人是守钟人。", position: .afterPreset, spoilerGuard: true)
        let ordinary = StoryWorldBookRecord(sessionID: s.id, content: "邮局每天开门。", constant: true)
        for row in [lore, ordinary] { try await f.service.saveStoryWorldBookEntry(row) }
        let fresh = LibraryService(store: try LibraryStore(root: f.managed))
        let rows = try await fresh.storyWorldBookEntries(sessionID: s.id)
        #expect(rows.contains(lore) && rows.contains(ordinary) && !ordinary.spoilerGuard)
        let miss = try await fresh.prepareStoryGeneration(session: s, expectedCount: 0, action: "听雨", configuration: config)
        #expect(!miss.messages.contains { $0.content.contains(lore.content) })
        // Both the stored secret and the unread EPUB hit share one red-line message.
        let hit = try await fresh.prepareStoryGeneration(session: s, expectedCount: 0, action: "信封 second", configuration: config)
        let wire = try JSONDecoder().decode(StoryRequestMessages.self, from: hit.body).messages
        let guarded = wire.filter { $0.content.hasPrefix("【防穿帮保密红线") }
        #expect(guarded.count == 1 && guarded.first?.role == "system")
        #expect(guarded.first?.content.contains(lore.content) == true && guarded.first?.content.contains("Second chapter") == true)
        #expect(wire.filter { $0.content.contains(lore.content) }.count == 1)
        #expect(wire.contains { $0.role == "system" && $0.content == ordinary.content })
    }

    private struct StoryRequestMessages: Decodable { let messages: [StoryModelMessage] }

    @Test func txtProgressRoutesOnlyMatchedExcerptsThroughCurrentChapter() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let url = f.root.appendingPathComponent("钟楼.txt")
        let first = "Orion 收到一枚铜钥匙。", current = "Orion 认得锁上的花纹。", future = "Orion 的母亲留下了锁。"
        let marker = "UNMATCHED_PRIVATE_PARAGRAPH"
        let prefix = "第一章 河岸\r\n🌙\r\n\(first)\r\n"
        let text = prefix + ["第二章 钟楼", current, "第三章 真相", future, marker].joined(separator: "\r\n")
        try (Data([0xef, 0xbb, 0xbf]) + Data(text.utf8)).write(to: url)
        let book = try await f.install(url).book
        let s = try await f.service.startStory(book: book, roleKind: .original, roleName: "旅人", premise: "")
        func verify(read: [String], secret: [String]) async throws {
            let draft = try await f.service.prepareStoryGeneration(session: s, expectedCount: 0, action: "Orion", configuration: config)
            let wire = try JSONDecoder().decode(StoryRequestMessages.self, from: draft.body).messages
            let ordinary = try #require(wire.first { $0.role == "system" && $0.content.hasPrefix("【原著已读参考】") })
            let guarded = try #require(wire.first { $0.role == "system" && $0.content.hasPrefix("【防穿帮保密红线") })
            for fact in read { #expect(ordinary.content.contains(fact) && !guarded.content.contains(fact)) }
            for fact in secret {
                #expect(guarded.content.contains(fact))
                #expect(wire.filter { $0.content.contains(fact) }.count == 1)
            }
            #expect(!String(decoding: draft.body, as: UTF8.self).contains(marker))
        }
        try await verify(read: [first], secret: [current, future])
        let reading = try await f.store.beginReading(bookID: book.id, versionID: book.versionID)
        // Place the cursor after the fact asserted below, including the BOM and both CRLF bytes.
        let anchor = ReadingAnchor(bookID: book.id, versionID: book.versionID,
                                   rawByteOffset: 3 + (prefix + "第二章 钟楼\r\n" + current).utf8.count)
        try await f.store.finishReading(session: reading.session, anchor: anchor, sequence: 1)
        try await verify(read: [first, current], secret: [future])
        #expect(try await f.store.storyReadingAnchor(for: book) == anchor)
    }

    @Test func littleWhiteBoxCommandsAndReplyDeltasShareCommittedBranchState() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let s = try await f.service.startStory(book: book, roleKind: .original, roleName: "甲", premise: "")
        let result = try await StoryTavernRemoteInstaller.install(from: "https://github.com/example/LittleWhiteBox") { url in
            Data((url.pathExtension == "json" ? #"{"js":"dist.js"}"# : "window.alert('host');").utf8)
        }
        #expect(Set(result.spec.tools.map(\.name)) == ["xb_get_var", "xb_set_var", "xb_list_worldbook", "xb_upsert_worldbook", "xb_generate_image"])
        #expect(result.spec.rules.count == 3 && result.spec.enabled)
        let d = try await f.service.prepareStoryGeneration(session: s, expectedCount: 0, action: "进门", configuration: config,
            tavern: .init(declarativePlugins: [result.spec]))
        _ = try await f.service.runConfirmedStoryGeneration(d, analysisCompletion: { _, _ in "" }) { _, _, tools in
            func call(_ name: String, _ json: String) async throws -> String {
                let tool = try #require(tools.first { $0.name == name })
                return try await tool.handle(Data(json.utf8))
            }
            _ = try await call("xb_set_var", #"{"key":"hero.hp","value":5}"#)
            let value = try await call("xb_get_var", #"{"key":"hero.hp"}"#)
            #expect(try JSONDecoder().decode([String: String].self, from: Data(value.utf8))["value"] == "5")
            _ = try await call("xb_upsert_worldbook", #"{"content":"南门","keywords":["门"]}"#)
            let list = try await call("xb_list_worldbook", "{}")
            #expect(list.contains("南门"))
            return #"进城。<plot-log>[{"op":"bump","path":"hero.hp","value":2},{"op":"push","key":"bag","value":"信"},{"op":"set","key":"old","value":1},{"op":"del","key":"old"}]</plot-log><state>{"town":{"name":"河口"}}</state>"#
        }
        let vars = try await f.service.exportStoryVariables(sessionID: s.id).values
        #expect(vars["old"] == nil)
        var bytes = StoryBuffer.maxBytes
        let text = try StoryMacroExpander.expand("{{xbgetvar::hero.hp}}|{{getvar::town.name}}|{{getglobalvar::bag.0}}|{{xbgetvar::missing}}|{{var::missing}}|{{roll:3d1}}|{{random::x::x}}",
            user: "甲", character: "乙", variables: vars, remainingBytes: &bytes)
        #expect(text == "7|河口|信||{{var::missing}}|3|x")
    }

    @Test func frontendBlocksTemplatesAndBridgeStayDataOnly() {
        typealias Fold = StoryTurnFoldPolicy
        #expect(Fold.options == [1, 2, 3, 5, 10, 0] && Fold.defaultLimit == 5 && Fold.normalizedLimit(-1) == 5)
        #expect(Fold.normalizedLimit(4) == 4 && Fold.normalizedLimit(12) == 12 && Fold.normalizedLimit(0) == 0)
        for limit in [1, 2, 3, 4, 5, 10] {
            #expect(Fold.shouldFold(turnPosition: 0, totalCount: limit + 1, keepRecentCount: limit, isManuallyExpanded: false))
            #expect(!Fold.shouldFold(turnPosition: 1, totalCount: limit + 1, keepRecentCount: limit, isManuallyExpanded: false))
            #expect(!Fold.shouldFold(turnPosition: 0, totalCount: limit + 1, keepRecentCount: limit, isManuallyExpanded: true))
            #expect(Fold.shouldFoldPrologue(totalTurnsCount: limit + 1, keepRecentCount: limit, isManuallyExpanded: false))
            #expect(!Fold.shouldFoldPrologue(totalTurnsCount: limit, keepRecentCount: limit, isManuallyExpanded: false))
            #expect(!Fold.shouldFoldPrologue(totalTurnsCount: limit + 1, keepRecentCount: limit, isManuallyExpanded: true))
        }
        #expect(!Fold.shouldFold(turnPosition: 0, totalCount: 100, keepRecentCount: 0, isManuallyExpanded: false))
        #expect(!Fold.shouldFoldPrologue(totalTurnsCount: 100, keepRecentCount: 0, isManuallyExpanded: false))
        #expect(StorySTscriptCommandParser.parse("/setglobalvar key=phase dawn") == .setGlobalVariable(key: "phase", value: "dawn"))
        #expect(StorySTscriptCommandParser.parse("/getglobalvar phase") == .getGlobalVariable("phase"))
        #expect(StorySTscriptCommandParser.parse("/addvar coins 2") == .addVariable(key: "coins", delta: "2"))
        #expect(StorySTscriptCommandParser.parse("/incvar coins") == .incVariable("coins"))
        #expect(StorySTscriptCommandParser.parse("/flushvar key=coins") == .deleteVariable("coins"))
        #expect(StorySTscriptCommandParser.parse("/flushglobalvar") == nil)
        let commands = StorySTscriptCommandParser.segments(#"/flushglobalvar "门 | /send" | /echo ok"#)
        #expect(commands.count == 2)
        let parsed = commands.compactMap { StorySTscriptCommandParser.parseSegment($0, pipe: nil) }
        #expect(parsed == [.deleteGlobalVariable("门 | /send"), .echo("ok")])
        #expect(StorySTscriptCommandParser.parse("/decvar coins") == .decVariable("coins"))
        #expect(StorySTscriptCommandParser.parse("/getchatmessages 0-2") == .getChatMessages("0-2"))
        #expect(StorySTscriptCommandParser.parse("/getlorebook") == .getLorebook(nil))
        #expect(StorySTscriptCommandParser.parse("/getpreset") == .getPreset(nil))
        let card = "<div><div>嵌套</div></div>"
        #expect(StoryFrontendBlockParser.split("前\n```html\n<script>x()</script>\n```\n\(card)\n后") ==
                [.prose("前\n"), .html("<script>x()</script>\n"), .prose("\n"), .html(card), .prose("\n后")])
        #expect(StoryFrontendBlockParser.split("```\n<table></table>\n```") == [.html("<table></table>\n")])
        #expect(!StoryFrontendBlockParser.shouldRender(floor: 2, latestFloor: 4, recentFloors: 2))
        #expect(StoryFrontendBlockParser.shouldRender(floor: 3, latestFloor: 4, recentFloors: 2))
        let data = StoryImmersiveTemplateRenderer.extract("[名]甲[/名]\n```json\n{\"季\":\"春\"}\n```\n<card>{\"风\":2}</card>\n门: 开\n地点=城南", patterns: ["地": "地点=(.*)"])
        #expect(StoryImmersiveTemplateRenderer.render("[[名]] [[季]] [[风]] [[门]] [[地]]", variables: data) == "甲 春 2 开 城南")
        let examples: [(String, StorySTscriptCommand)] = [("/send 进门", .send("进门")), ("/sendas name=\"阿 甲\" 风起", .sendAs(name: "阿 甲", text: "风起")),
            ("/setvar key=门 开", .setVariable(key: "门", value: "开")), ("/xbsetvar a.b c", .setVariable(key: "a.b", value: "c")),
            ("/getvar a", .getVariable("a")), ("/xbgetvar a.b", .getVariable("a.b")), ("/echo x", .echo("x")), ("/trigger", .trigger(""))]
        for (text, cmd) in examples { #expect(StorySTscriptCommandParser.parse(text) == cmd) }
        #expect(StorySTscriptCommandParser.parse("/unknown") == nil)
    }

    @Test func immersiveOpeningRoundTripsAndRemainsDistinctFromCanon() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let profile = StoryCharacterProfile(identity: "邮差", personality: "果断", background: "山城", entryHook: "递来一封信")
        let p = try await f.service.store.saveStoryPreset(StoryPresetParser.parse(Data(presetJSON.utf8), fallbackName: "节奏"))
        let s = try await f.service.startStory(book: book, roleKind: .original, roleName: "甲", premise: "", presetID: p.summary.id, profile: profile, customOpening: "旧序幕")
        typealias G = StoryImmersiveOpeningGenerator
        let tagged = "<character_dossier>一位风尘仆仆的信使。</character_dossier><opening_prose>敲门。</opening_prose>"
        let parts = G.openingParts(tagged, final: true)
        let biography = String(repeating: "穿过长街与薄雾。", count: 80) + "约好明日再见。"
        let longResult = G.openingParts("<character_dossier>\(biography)</character_dossier><opening_prose>赴约。</opening_prose>", final: true)
        #expect(longResult.polishedDossier == biography && longResult.opening == "赴约。")

        let suite = "StorySessionPreferences-\(UUID().uuidString)"
        let preferences = try #require(UserDefaults(suiteName: suite))
        defer { preferences.removePersistentDomain(forName: suite) }
        let newer = StorySession(id: UUID(), bookID: s.bookID, versionID: s.versionID, bookTitle: s.bookTitle,
                                 roleKind: .original, roleName: "乙", premise: "", opening: s.opening,
                                 presetID: nil, createdAt: s.createdAt.addingTimeInterval(1))
        StorySessionPreferences.markPlayed(s.id, defaults: preferences)
        StorySessionPreferences.skipOpening(s.id, defaults: preferences)
        let reopenedPreferences = try #require(UserDefaults(suiteName: suite))
        #expect(StorySessionPreferences.didSkipOpening(s.id, defaults: reopenedPreferences))
        #expect(!StorySessionPreferences.didSkipOpening(newer.id, defaults: reopenedPreferences))
        #expect(StorySessionPreferences.resumeFirst([newer, s], defaults: reopenedPreferences) == [s, newer])
        #expect(StorySessionPreferences.resumeFirst([newer], defaults: reopenedPreferences) == [newer])
        StorySessionPreferences.forget(s.id, defaults: reopenedPreferences)
        #expect(!StorySessionPreferences.didSkipOpening(s.id, defaults: reopenedPreferences))
        #expect(StorySessionPreferences.resumeFirst([newer, s], defaults: reopenedPreferences) == [newer, s])
        #expect(parts.opening == "敲门。" && parts.polishedDossier == "一位风尘仆仆的信使。")
        for chunk in ["<character_d", "<character_dossier>私有草稿", "<character_dossier>小传</character_dossier><opening_p"] {
            #expect(G.openingParts(chunk, final: false).opening.isEmpty)
        }
        #expect(G.openingParts("敲门。", final: true).opening == "敲门。" && G.openingParts("敲门。", final: true).polishedDossier == nil)
        let offline = G.composeOfflineOpening(session: s)
        #expect(offline.contains(s.opening) && offline.contains(profile.entryHook))
        var cfg = config
        for stream in [false, true] {
            cfg.runtime.streamEnabled = stream
            let draft = try G.prepareOpeningDraft(session: s, configuration: cfg, preset: p)
            let online = try await G.generateOpening(draft, completion: { _, bytes in
                let payload = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
                #expect(payload["stream"] as? Bool == stream)
                #expect(draft.messages.contains { $0.content == "保持节奏。" })
                let prompt = draft.messages.map(\.content).joined()
                #expect(prompt.contains(s.opening) && prompt.contains(profile.background) && !prompt.contains("旧序幕"))
                return "一封信滑进门缝。"
            })
            let updated = try await f.service.updateStoryOpening(sessionID: s.id, customOpening: online)
            #expect(updated.customOpening == online && updated.opening == s.opening)
        }
        let reopened = try LibraryStore(root: f.managed)
        let saved = try #require(try await reopened.storySessions().first { $0.id == s.id })
        #expect(saved.profile == profile && saved.customOpening == "一封信滑进门缝。")
        let brief = StorySceneBrief(session: saved, turns: [], memory: .empty, action: "捡信")
        #expect(brief.entries.contains { $0.layer == .canonOpening && $0.text == s.opening })
        #expect(brief.history.contains { $0.content.contains("非原著引文") && $0.content.contains("一封信滑进门缝。") })
        let child = try await f.service.forkStory(sessionID: s.id, after: 0, expectedCount: 0)
        #expect(child.profile == profile && child.customOpening == saved.customOpening)
    }

    @Test func openingPartsIgnoreThinkingPlaceholdersAndPreservePresetSectionsAcrossPresets() async throws {
        typealias G = StoryImmersiveOpeningGenerator
        let samplePresetReply = """
        <think_nya>
        结构要求：
        1. `<character_dossier>...</character_dossier>`（人物小传）
        2. `<opening_prose>...</opening_prose>`，并在末尾附上 `<options>`、`<summary>`、`<comment>`。
        </think_nya><character_dossier>真实人物小传内容。</character_dossier>

        <game>
        <opening_prose>
        光华帝国七四年，午后的风掠过演武场。
        </opening_prose>
        </game>

        <options>
        <option>走上台前</option>
        <option>继续观望</option>
        </options>

        <summary>演武场初遇。</summary>

        <comment>喵呜~ 序幕写好啦！</comment>
        """
        for prefix in ["<think_nya>1. `<character_dossier>...</character_dossier>`",
                       "<think_nya><opening_prose>...</opening_prose></think_nya><character_dossier>小传"] {
            #expect(G.openingParts(prefix, final: false).opening.isEmpty)
        }
        let streamingProse = "<think_nya><opening_prose>...</opening_prose></think_nya><character_dossier>真实小传</character_dossier><game><opening_prose>\n夜雨初落"
        #expect(G.openingParts(streamingProse, final: false).opening == "夜雨初落")

        let meowParts = G.openingParts(samplePresetReply, final: true)
        #expect(meowParts.polishedDossier == "真实人物小传内容。")
        #expect(meowParts.opening.contains("光华帝国七四年，午后的风掠过演武场。"))
        #expect(meowParts.opening.contains("<think_nya>") && meowParts.opening.contains("<options>") && meowParts.opening.contains("<comment>"))
        let meowExtracted = StoryThinkingExtractor.extract(from: meowParts.opening)
        #expect(meowExtracted.thinking?.contains("结构要求") == true)
        #expect(!meowExtracted.prose.contains("<character_dossier>") && !meowExtracted.prose.contains("<opening_prose>"))
        #expect(StoryActionSuggestions.extractSmallBlock(from: meowExtracted.prose).choices == ["走上台前", "继续观望"])

        let nyGeminiReply = """
        <thinking>先规划：<character_dossier>...</character_dossier><opening_prose>...</opening_prose></thinking>
        <character_dossier>沉静敏捷的信使。</character_dossier>
        雨水顺着檐角滴落。
        <small>1️⃣ 推开木门\n2️⃣ 绕到后窗\ntips: 留心门缝</small>
        """
        let nyParts = G.openingParts(nyGeminiReply, final: true)
        #expect(nyParts.polishedDossier == "沉静敏捷的信使。")
        #expect(nyParts.opening.contains("雨水顺着檐角滴落。") && nyParts.opening.contains("<small>"))
        #expect(StoryActionSuggestions.extractSmallBlock(from: StoryThinkingExtractor.extract(from: nyParts.opening).prose).choices == ["推开木门", "绕到后窗"])

        let cotThoughtReply = "<thought>草稿：<opening_prose>...</opening_prose></thought><character_dossier>守夜人。</character_dossier><opening_prose>火把熄灭了。<thought>不对劲。</thought></opening_prose>"
        let thoughtParts = G.openingParts(cotThoughtReply, final: true)
        #expect(thoughtParts.polishedDossier == "守夜人。" && thoughtParts.opening.contains("火把熄灭了。<thought>不对劲。</thought>"))

        #expect(G.openingParts("<think_nya>只有思考</think_nya><character_dossier>只有小传</character_dossier>", final: true).opening.isEmpty)
        #expect(G.openingParts("<think_nya>思考</think_nya><opening_prose>   </opening_prose>", final: true).opening.isEmpty)

        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let session = try await f.service.startStory(book: book, roleKind: .original, roleName: "月", premise: "", customOpening: meowParts.opening)
        let brief = StorySceneBrief(session: session, turns: [], memory: .empty, action: "上前")
        let openingMsg = try #require(brief.history.first { $0.content.contains("非原著引文") }?.content)
        #expect(openingMsg.contains("光华帝国七四年") && !openingMsg.contains("结构要求"))
    }

    @Test func smallBlocksSeparateProseChoicesAndTips() {
        let text = "🌙门开了。<SMALL>1️⃣ 推门<br>2\u{20E3} 等待\nTips: 也可自由行动</sMall>风起。<small>9️⃣ 回头</small>"
        let result = StoryActionSuggestions.extractSmallBlock(from: text)
        #expect(result.prose == "🌙门开了。风起。")
        #expect(result.choices == ["推门", "等待", "回头"] && result.tips == "也可自由行动")
        #expect(StoryActionSuggestions.choices(for: text + "\n1. 旧选项") == result.choices)
        let unfinished = "正文<small>1️⃣ 未结束"
        #expect(StoryActionSuggestions.extractSmallBlock(from: unfinished).prose == unfinished)
    }

    @Test func requestPresetOverridesSessionWithoutRebinding() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let first = try await f.store.saveStoryPreset(StoryPresetParser.parse(Data(presetJSON.utf8), fallbackName: "旧"))
        let session = try await f.service.startStory(book: book, roleKind: .canon, roleName: "甲", premise: "", presetID: first.summary.id)
        let json = presetJSON.replacingOccurrences(of: "保持节奏。", with: "换用白描。")
        let next = try await f.store.saveStoryPreset(StoryPresetParser.parse(Data(json.utf8), fallbackName: "新"))
        let draft = try await f.service.prepareStoryGeneration(session: session, expectedCount: 0, action: "出门", configuration: config, preset: next)
        _ = try await f.service.runConfirmedStoryGeneration(draft) { _, bytes in
            let payload = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            let contents = try #require(payload["messages"] as? [[String: String]]).compactMap { $0["content"] }
            #expect(contents.contains("换用白描。") && !contents.contains("保持节奏。"))
            return "旅人看向远处的山影。"
        }
        #expect(try await f.store.storyMemoryPending(sessionID: session.id).isEmpty)
        let original = try await f.service.prepareStoryGeneration(session: session, expectedCount: 1, action: "返回", configuration: config)
        #expect(original.messages.contains { $0.content == "保持节奏。" })
    }

    @Test func savedTavernSummaryReachesOnlyItsBranchRequest() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let s = try await f.service.startStory(book: book, roleKind: .original, roleName: "甲", premise: "")
        let other = try await f.service.startStory(book: book, roleKind: .original, roleName: "乙", premise: "")
        var config = self.config
        config.directStorySend = true
        var tavern = StoryTavernConfiguration()
        tavern.automaticEnvironment = .stageFixture()
        tavern.plugins = [StoryRecurringTaskPlugin(every: 1, enabled: true)]
        let d = try await f.service.prepareStoryGeneration(session: s, expectedCount: 0, action: "入城", configuration: config, tavern: tavern)
        _ = try await f.service.runConfirmedStoryGeneration(d, analysisCompletion: { _, _ in #"{"summary":"桥头留信"}"# }) { _, _ in "街上灯亮了。" }
        // Only summaries already saved when the next prompt is prepared may be included.
        let saved = await f.service.storySummaryDrafts(sessionID: s.id)
        try #require(saved.map(\.text) == ["桥头留信"])
        #expect(try await f.service.savedStorySummaries(sessionID:s.id).map(\.text) == ["桥头留信"])
        let next = try await f.service.prepareStoryGeneration(session: s, expectedCount: 1, action: "寻人", configuration: config)
        #expect(next.messages.contains { $0.content.contains("桥头留信") })
        let reopened = LibraryService(store: try LibraryStore(root: f.managed))
        for (branch, count) in [(s, 1), (other, 0)] {
            let draft = try await reopened.prepareStoryGeneration(session: branch, expectedCount: count, action: "寻人", configuration: config)
            let payload = try #require(JSONSerialization.jsonObject(with: draft.body) as? [String: Any])
            let messages = try #require(payload["messages"] as? [[String: String]])
            #expect(messages.filter { $0["content"]?.contains("桥头留信") == true }.count == count)
        }
    }

    @Test func immersiveQuestionsParseJSONAndFallBackOffline() async throws {
        typealias G = StoryImmersiveOpeningGenerator
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let url = f.root.appendingPathComponent("渡口.txt")
        try (Data([0xef,0xbb,0xbf]) + Data("第一章 初至\n天亮了。\n第二章 来客\n后文不应发送。".utf8)).write(to: url)
        let book = try await f.install(url).book
        let digest = try await f.service.storyBookContextDigest(for: book)
        #expect(digest.chapterTitles == ["第一章 初至", "第二章 来客"])
        let d = try G.prepareQuestionsDraft(book: book, excerpt: digest.excerpt, chapterTitles: digest.chapterTitles,
                                            roleKind: .original, roleName: "旅人", configuration: config)
        let json = #"[{"question":"看哪里？","placeholder":"景色","suggestions":["岸边"]},{"question":"听见什么？","placeholder":"声音","suggestions":["风声"]},{"question":"先做什么？","placeholder":"动作","suggestions":["停步"]}]"#
        let questions = try await G.generateQuestions(d) { _, body in
            let payload = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let messages = try #require(payload["messages"] as? [[String: String]])
            let context = try #require(messages.last?["content"])
            #expect(context.contains("天亮了。") && context.contains("第二章 来客") && context.contains("原创角色 旅人"))
            #expect(!context.contains("后文不应发送") && !context.contains(book.id))
            return json
        }
        #expect(questions.map(\.question) == ["看哪里？", "听见什么？", "先做什么？"])
        #expect(questions.first?.placeholder == "景色" && questions.first?.suggestions == ["岸边"])
        let responses = [
            """
            <thought>
            ```json
            []
            ```
            </THOUGHT>
            以下是[角色]问题：
            ```json
            \(json)
            ```
            以上是[全部]问题。
            """,
            "以下是[角色]问题：\n```\n\(json)\n```\n[结束]",
            "<THINKING>\n[草稿]\n</thinking>\n以下是问题：\n\(json)\n结束。"
        ]
        for response in responses {
            let parsed = try await G.generateQuestions(d) { _, _ in response }
            #expect(parsed == questions)
        }
        let fallback = try await G.generateQuestions(d) { _, _ in "不是 JSON" }
        #expect(fallback == G.offlineQuestions && (3...4).contains(fallback.count))
        await #expect(throws: CancellationError.self) { try await G.generateQuestions(d) { _, _ in throw CancellationError() } }
    }

    @Test func imageEndpointsNormalizeWithoutTransferringHTTPApproval() throws {
        let endpoint = "https://fixture.invalid/v1/images/generations"
        for input in ["fixture.invalid", "https://fixture.invalid/", "https://fixture.invalid/v1/",
                      "https://fixture.invalid/images/generations", endpoint] {
            #expect(StoryImageModelVault.normalizedEndpoint(input) == endpoint)
        }
        for chat in ["https://fixture.invalid/chat/completions", "https://fixture.invalid/v1/chat/completions"] {
            #expect(StoryImageModelVault.normalizedEndpoint(chat) == chat)
            #expect(StoryImageModelVault.normalizedEndpoint(chat + "/") == chat)
        }
        #expect(StoryImageModelVault.normalizedEndpoint("https://fixture.invalid/gateway/v1") == "https://fixture.invalid/gateway/v1/images/generations")
        #expect(StoryImageModelVault.normalizedEndpoint("https://name@fixture.invalid") == nil)
        let local = "http://localhost:8080/v1/images/generations"
        #expect(StoryImageModelVault.normalizedEndpoint("localhost:8080") == local)
        let cfg = StoryImageModelConfiguration(endpoint: URL(string: local)!, model: "fixture")
        func approved(_ approval: String?) throws -> StoryImageModelConfiguration {
            try StoryImageModelVault.Record(configuration: cfg, apiKey: "fixture", approvedLANEndpoint: approval).validated()
        }
        #expect(throws: StoryModelVaultError.self) { try approved(nil) }
        #expect(throws: StoryModelVaultError.self) { try approved("http://localhost:8080/v1/chat/completions") }
        #expect(try approved(local) == cfg)
    }

    @Test func imageTagsSeparatePromptsWithoutChangingProse() {
        #expect(StoryImageTagParser.split("门开了。\n[img: 1girl, black hair, [rain] ][img: 夜色] 风起。") ==
                [.text("门开了。\n"), .imagePrompt("1girl, black hair, [rain]"), .imagePrompt("夜色"), .text(" 风起。")])
        let malformed = "前[img: ]后[img: 未完"
        #expect(StoryImageTagParser.split(malformed) == [.text(malformed)])
        let literal = #"a]b\c["#
        #expect(StoryImageTagParser.split(StoryImageTagParser.tag(for: literal)) == [.imagePrompt(literal)])
    }

    @Test func imageGenerationDecodesBase64FromCompatibleProvider() async throws {
        let cfg = StoryImageModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/images/generations")!, model: "fixture", quality: "high", style: "vivid")
        let result = try await StoryImageGenerator.generate(prompt: "细雨", configuration: cfg) { request in
            #expect(request.url == cfg.endpoint && request.httpMethod == "POST")
            let body = try JSONDecoder().decode([String: String].self, from: #require(request.httpBody))
            #expect(body == ["model": "fixture", "prompt": "细雨", "size": "1024x1024", "quality": "high", "style": "vivid"])
            return Data(#"{"created":1,"data":[{"b64_json":"AP8B","provider_extension":true}]}"#.utf8)
        }
        #expect(result == Data([0, 255, 1]))
    }

    @Test func imageURLDownloadIsCredentialFreeAndRejectsHTTPDowngrade() async throws {
        let cfg = StoryImageModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/images/generations")!, model: "fixture")
        let cdn = "https://cdn.invalid/scene.png?signature=fixture"
        let result = try await StoryImageGenerator.generate(prompt: "夜色", configuration: cfg) { request in
            if request.httpMethod == "POST" { return Data("{\"data\":[{\"url\":\"\(cdn)\"}]}".utf8) }
            #expect(request.httpMethod == "GET" && request.url?.absoluteString == cdn && request.httpBody == nil)
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil && !request.httpShouldHandleCookies)
            return Data([42])
        }
        #expect(result == Data([42]))
        await #expect(throws: StoryModelTransportError.malformed) {
            try await StoryImageGenerator.generate(prompt: "夜色", configuration: cfg) { request in
                #expect(request.httpMethod == "POST")
                return Data(#"{"data":[{"url":"http://cdn.invalid/image"}]}"#.utf8)
            }
        }
    }

    @Test func chatImageGenerationReadsImagesBlocksAndMarkdown() async throws {
        let cfg = StoryImageModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!, model: "fixture")
        let referenceBytes = [Data([1]), Data([2]), Data([3])]
        for count in [2, 3] {
            let supplied = Array(referenceBytes.prefix(count))
            _ = try await StoryImageGenerator.generate(prompt: "Travelers", referenceImagePaths: [], referenceImageData: supplied, configuration: cfg) { request in
                let bytes = try #require(request.httpBody)
                let payload = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
                let messages = try #require(payload["messages"] as? [[String: Any]])
                let parts = try #require(messages.first?["content"] as? [[String: Any]])
                try #require(parts.count == 1 + count * 2)
                #expect(parts.compactMap { $0["type"] as? String } == ["text"] + supplied.flatMap { _ in ["text", "image_url"] })
                for (index, data) in supplied.enumerated() {
                    #expect((parts[index * 2 + 1]["text"] as? String)?.contains("Reference #\(index + 1)") == true)
                    let attachment = try #require(parts[index * 2 + 2]["image_url"] as? [String: String])
                    #expect(attachment["url"] == "data:image/png;base64," + data.base64EncodedString())
                }
                return Data(#"{"choices":[{"message":{"images":[{"b64_json":"AP8B"}]}}]}"#.utf8)
            }
        }
        for message in [
            #"{"images":[{"image_url":{"url":"data:image/png;base64,AP8B"}}]}"#,
            #"{"images":["data:image/png;base64,AP8B"]}"#,
            #"{"images":[{"b64_json":"AP8B"}]}"#,
            #"{"content":[{"type":"text","text":"done"},{"b64_json":"AP8B"}]}"#,
            #"{"content":"完成：![场景](data:image/png;base64,AP8B)"}"#
        ] {
            let result = try await StoryImageGenerator.generate(prompt: "细雨", configuration: cfg) { request in
                #expect(request.url == cfg.endpoint && request.httpMethod == "POST")
                let rawBody = try #require(request.httpBody)
                let body = try #require(JSONSerialization.jsonObject(with: rawBody) as? [String: Any])
                #expect(Set(body.keys) == ["model", "messages", "stream"])
                #expect(body["model"] as? String == "fixture" && body["stream"] as? Bool == false)
                #expect(body["messages"] as? [[String: String]] == [["role": "user", "content": "细雨"]])
                return Data("{\"choices\":[{\"message\":\(message)}]}".utf8)
            }
            #expect(result == Data([0, 255, 1]))
        }
    }

    @Test func chatImageLinksDownloadOnlyOverCredentialFreeHTTPS() async throws {
        let cfg = StoryImageModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!, model: "fixture")
        for message in [#"{"images":[{"url":"https://cdn.invalid/scene"}]}"#,
                        #"{"images":["https://cdn.invalid/scene"]}"#,
                        #"{"content":[{"image_url":{"url":"https://cdn.invalid/scene"}}]}"#,
                        #"{"content":"![图](https://cdn.invalid/scene)"}"#] {
            let result = try await StoryImageGenerator.generate(prompt: "图", configuration: cfg) { request in
                if request.httpMethod == "POST" { return Data("{\"choices\":[{\"message\":\(message)}]}".utf8) }
                #expect(request.url?.absoluteString == "https://cdn.invalid/scene" && request.httpMethod == "GET")
                #expect(request.httpBody == nil && request.value(forHTTPHeaderField: "Authorization") == nil && !request.httpShouldHandleCookies)
                return Data([42])
            }
            #expect(result == Data([42]))
        }
        await #expect(throws: StoryModelTransportError.malformed) {
            try await StoryImageGenerator.generate(prompt: "图", configuration: cfg) { request in
                #expect(request.httpMethod == "POST")
                return Data(#"{"choices":[{"message":{"images":["http://cdn.invalid/scene"]}}]}"#.utf8)
            }
        }
    }

    @Test func v2CardReadsCharacterAndEmbeddedBook() async throws {
        let fixtureCard = try StoryTavernCardParser.parse(data: Data(#"{"name":"R","extensions":{"depth_prompt":{"prompt":"At end","depth":0,"role":"assistant"},"SPreset":{"RegexBinding":{"regexes":[{"findRegex":"/a/g","replaceString":"b","markdownOnly":true}]}},"tavern_helper":{"scripts":[{"id":"script","content":"void 0;","enabled":false}]}}}"#.utf8))
        #expect(fixtureCard.regexRules.count == 1 && fixtureCard.helperScripts.first?.enabled == false)
        let seeded = StorySession(id: UUID(), bookID: "b", versionID: "v", bookTitle: "B", roleKind: .original, roleName: "R", premise: "", opening: "Start", presetID: nil, createdAt: Date(), profile: fixtureCard.sessionProfile)
        #expect(StorySceneBrief(session: seeded, turns: [], memory: .empty, action: "Go").history.last == .init(role: "assistant", content: "At end"))
        let data = Data(#"{"spec":"chara_card_v2","data":{"name":"阿禾","description":"引路人","personality":"寡言","scenario":"渡口","first_mes":"上船吧。","mes_example":"船往北走。","extensions":{"unknown":true},"character_book":{"entries":[{"keys":["北岸"],"content":"北岸有灯。"}]}}}"#.utf8)
        let card = try StoryTavernCardParser.parse(data: data)
        #expect([card.name, card.description, card.personality, card.scenario, card.firstMessage, card.mesExample] ==
                ["阿禾", "引路人", "寡言", "渡口", "上船吧。", "船往北走。"])
        #expect(card.worldBookEntries.map(\.content) == ["北岸有灯。"])
        #expect(card.worldBookEntries.first?.keywords == ["北岸"])
        #expect(card.sessionOpening == "上船吧。")
        let old = try JSONDecoder().decode(StoryCharacterProfile.self, from: Data(#"{"identity":"旧档"}"#.utf8))
        #expect(old.identity == "旧档" && old.tavernCard == nil)

        let extended = try StoryTavernCardParser.parse(data: Data(#"""
        {"data":{"name":"甲","description":"引路","personality":"寡言","scenario":"渡口","mes_example":"示范对白",
        "first_mes":" ","alternate_greetings":["","  渡口见。\n","另一个开场"],"system_prompt":"卡内系统词",
        "post_history_instructions":"卡内后置词","extensions":{"regex_scripts":[
          {"findRegex":"/(旧)/gy","replaceString":"$$<$1>{{match}}","promptOnly":true,"placement":[2]},
          {"findRegex":"/旧/g","replaceString":"不可存","placement":[2]},
          {"findRegex":"/旧/gg","replaceString":"无效","promptOnly":true,"placement":[2]}]}}}
        """#.utf8))
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let created = try await f.service.startStory(book: book, roleKind: .original, roleName: extended.name, premise: "渡口",
                                                     profile: extended.sessionProfile, customOpening: extended.sessionOpening)
        let draft = try await f.service.prepareStoryGeneration(session: created, expectedCount: 0, action: "旧", configuration: config)
        let turn = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "旧旧门旧" }
        let reopened = try LibraryStore(root: f.managed)
        let saved = try #require(try await reopened.storySessions().first { $0.id == created.id })
        let fields = try #require(saved.profile?.tavernCard)
        #expect(fields == extended.sessionProfile.tavernCard && fields.regexRules.count == 3)
        #expect([fields.name, fields.description, fields.personality, fields.scenario] == ["甲", "引路", "寡言", "渡口"])
        #expect(fields.firstMessage == " " && saved.customOpening == "  渡口见。\n" && saved.opening == created.opening)
        #expect(fields.alternateGreetings == ["", "  渡口见。\n", "另一个开场"])
        let rows = try await reopened.storyTurns(sessionID: saved.id)
        let brief = StorySceneBrief(session: saved, turns: rows[...], memory: .empty, action: "旧")
        #expect(brief.history.contains { $0.role == "assistant" && $0.content == "$<旧>旧$<旧>旧门旧" })
        #expect(brief.history.contains { $0.role == "system" && $0.content == "卡内系统词" })
        #expect(brief.history.contains { $0.content.contains("示范对白") } && brief.history.last?.content == "卡内后置词")
        #expect(!brief.history.contains { $0.content.contains("另一个开场") })
        #expect(brief.entries.contains { $0.layer == .recentNarration && $0.text == "旧旧门旧" })
        #expect(rows == [turn] && turn.action == "旧" && turn.narration == "旧旧门旧")
        #expect(turn.speakerName == fields.name)
        let legacy = StoryTurn(id: UUID(), sequence: 1, action: "旧", narration: turn.narration, modelName: config.model)
        let unknown = StoryTurn(id: UUID(), sequence: 1, action: "旧", narration: turn.narration,
                                modelName: config.model, envelope: .init(kind: .pair))
        let legacyRule = brief.regex.forHistory(legacy)
        #expect(legacyRule.apply(.promptHistory, to: legacy.narration, placement: .narration) == "$<旧>旧$<旧>旧门旧")
        #expect(brief.regex.forHistory(unknown).apply(.promptHistory, to: unknown.narration, placement: .narration) == turn.narration)
        let child = try await f.service.forkStory(sessionID: saved.id, after: 1, expectedCount: 1)
        #expect(child.profile == saved.profile)

        let sets = StoryRegexRule(name: "Unicode sets", pattern: "/[[a-z]--[aeiou]]/gv", replacement: "_",
                                  enabled: true, stages: [.display], placement: [2], minDepth: 1, maxDepth: 2)
        let pipeline = StoryRegexPipeline().addingPresetRules([sets])
        #expect(pipeline.displayText("bat", depth: 0) == "bat" && pipeline.displayText("bat", depth: 3) == "bat")
        if #available(iOS 17.0, macOS 14.0, *) {
            #expect(pipeline.displayText("bat", depth: 1) == "_a_")
        } else if pipeline.rules.isEmpty {
            #expect(pipeline.displayText("bat", depth: 1) == "bat")
        } else {
            #expect(pipeline.displayText("bat", depth: 1) == "_a_")
        }
    }

    @Test func pngReadsCharaAndPrefersCompressedInternationalV3() throws {
        // Two 1x1 PNGs: tEXt(chara), then the same metadata plus zlib-compressed iTXt(ccv3).
        let chara = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAAGnRFWHRjaGFyYQBleUp1WVcxbElqb2labXhoZENKOR0OCGQAAAAKSURBVHicY2AAAAACAAFIr6RxAAAAAElFTkSuQmCC"
        let both = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAAAAAA6fptVAAAAGnRFWHRjaGFyYQBleUp1WVcxbElqb2labXhoZENKOR0OCGQAAABXaVRYdGNjdjMAAQBlbgBOYW1lAHicS630qkp2D8vyzMrPjDTKyEjOdUuLNHKrjHKzNPKt9Cz2zA3KSHF3zfTPK85MynUriQr2NPPMNc1JqfSyTAu0tQUA5G4WRZxonwMAAAAKSURBVHicY2AAAAACAAFIr6RxAAAAAElFTkSuQmCC"
        for (fixture, expected) in [(chara, "flat"), (both, "new")] {
            let png = try #require(Data(base64Encoded: fixture))
            #expect(try StoryTavernCardParser.parse(data: png).name == expected)
            #expect(throws: DecodingError.self) { try StoryTavernCardParser.parse(data: png.prefix(33 + 10)) }
        }
    }

    @Test func standaloneWorldBooksAppendWithoutReplacingLibrary() async throws {
        let array = Data(#"{"entries":[{"content":"旧地名","constant":true}]}"#.utf8)
        let dictionary = Data(#"{"name":"atlas","entries":{"7":{"key":["桥"],"secondary_keys":["白","石"],"content":"石桥","disable":true,"order":27,"depth":9,"extensions":{"selective_logic":3,"probability":35,"prevent_recursion":true,"sticky":2,"cooldown":1,"delay":3,"group":"bridge","use_group_scoring":true}}}}"#.utf8)
        #expect(try StoryTavernCardParser.parseStandaloneWorldBook(data: array).first?.constant == true)
        let rows = try StoryTavernCardParser.parseStandaloneWorldBook(data: dictionary)
        #expect(rows.map(\.content) == ["石桥"] && rows.first?.keywords == ["桥"])
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let session = try await f.service.startStory(book: book, roleKind: .original, roleName: "旅人", premise: "")
        let initial = try await f.service.storyWorldBookEntries(sessionID: session.id)
        #expect(try await f.service.importTavernWorldBook(data: array) == 1)
        #expect(try await f.service.importTavernWorldBook(data: dictionary, sessionID: session.id) == 1)
        let fresh = try LibraryStore(root: f.managed)
        let global = try await fresh.storyWorldBookEntries()
        #expect(global.map(\.content) == ["旧地名"])
        let saved = try await fresh.storyWorldBookEntries(sessionID: session.id)
        #expect(saved.map(\.content) == initial.map(\.content) + ["旧地名", "石桥"])
        let local = try #require(saved.last)
        #expect(local.sessionID == session.id.uuidString && !local.enabled && local.priority == 27 && local.scanDepth == 9)
        let restored = local.entry
        #expect(restored.groupName == "atlas" && restored.triggers.scoringGroup == "bridge")
        #expect(restored.selective && restored.selectiveLogic == 3 && restored.secondaryKeywords == ["白", "石"])
        #expect(restored.probability == 35 && restored.preventRecursion)
        #expect(restored.triggers.sticky == 2 && restored.triggers.cooldown == 1 && restored.triggers.delay == 3)
        var edited = local
        edited.triggers = nil // the basic editor doesn't supply advanced controls
        edited.content = "石桥（修订）"
        try await fresh.saveStoryWorldBookEntry(edited)
        let updated = try await fresh.storyWorldBookEntries(sessionID: session.id)
        #expect(updated.last?.triggers == local.triggers)
    }

    @Test func canonTimelineSeparatesPossibleEventsFromBindingChanges() throws {
        let profile = StoryDivergenceProfile(level: 37, alteredCauses: ["信已送达"], pendingCanonEvents: [
            .init(chapterTitle: "冬至", summary: "渡口封冻"),
            .init(chapterTitle: "除夕", summary: "旧桥落成", status: .altered, note: "木料已改作渡船"),
            .init(chapterTitle: "立秋", summary: "启程", status: .triggered)])
        let block = StoryCanonTimeline.buildPromptBlock(from: profile)
        let parts = block.components(separatedBy: "已被玩家改写的因果（必须严格遵守，不可回退原著）：")
        try #require(parts.count == 2)
        #expect(parts[0].contains("若未被前期因果破坏仍可能发生") && parts[0].contains("冬至：渡口封冻"))
        #expect(!parts[0].contains("旧桥") && !parts[0].contains("信已送达"))
        #expect(parts[1].contains("信已送达") && parts[1].contains("木料已改作渡船") && !parts[1].contains("封冻"))
        #expect(block.contains("37") && !block.contains("启程"))
        let session = StorySession(id: UUID(), bookID: "b", versionID: "v", bookTitle: "原书", roleKind: .canon,
                                   roleName: "甲", premise: "", opening: "秋雨", presetID: nil, createdAt: Date())
        func messages(_ profile: StoryDivergenceProfile?) throws -> [[String: String]] {
            var tavern = StoryTavernConfiguration(); tavern.divergenceProfile = profile
            let draft = try StoryGenerationBuilder.prepare(session: session, turns: [], preset: nil, action: "出门",
                                                            configuration: config, tavern: tavern)
            let json = try #require(JSONSerialization.jsonObject(with: draft.body) as? [String: Any])
            return try #require(json["messages"] as? [[String: String]])
        }
        #expect(try messages(profile).contains(["role": "system", "content": block]))
        let baseline = try messages(nil)
        #expect(try messages(.init(level: 37)) == baseline)
    }

    @Test func startStorySeedsLocalOutlineAndDistinctRoleAndPremiseFacts() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let url = f.root.appendingPathComponent("渡口.txt")
        let roleFact = "阿宁掌管渡船。", premiseFact = "Orion 是东门的信使。"
        let text = ["第一章 雨夜", "雨落在桥上。", "第二章 渡口", roleFact, premiseFact, roleFact, "无关正文。"].joined(separator: "\n")
        try (Data([0xef, 0xbb, 0xbf]) + Data(text.utf8)).write(to: url)
        let book = try await f.install(url).book
        let session = try await f.service.startStory(book: book, roleKind: .canon, roleName: "阿宁", premise: "Orion")
        let fresh = try LibraryStore(root: f.managed)
        let rows = try await fresh.storyWorldBookEntries(sessionID: session.id)
        // Opening launch keeps the worldbook clean instead of dumping unbounded raw snippets;
        // real-time canon retrieval and on-demand manual distillation serve book facts cleanly.
        #expect(rows.filter { $0.groupName == "原著自动提炼" }.isEmpty)
        #expect(try await fresh.storyWorldBookEntries().isEmpty)
        let epub = try await f.install(f.archive()).book
        let hits = try await StoryBookWorldBookDistiller.extractLocalSnippets(for: ["second"], book: epub, store: fresh)
        #expect(hits.contains { $0.contains("Second chapter") })
    }

    @Test func explicitDistillationParsesModelRowsAndFallsBackToDistinctSnippets() async throws {
        let snippet = "阿宁掌管渡船。"
        func run(_ fetch: @escaping StoryModelTransport.Fetch) async throws -> [StoryWorldBookEntry] {
            try await StoryBookWorldBookDistiller.distill(bookTitle: "渡口", keywords: ["阿宁"], snippets: [snippet, snippet], configuration: config, fetch: fetch)
        }
        let parsed = try await run { model, body in
            let payload = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(payload["model"] as? String == model.model)
            let messages = try #require(payload["messages"] as? [[String: String]])
            let input = try #require(messages.last?["content"])
            #expect(input.contains(snippet) && input.contains("渡口"))
            return #"[{"name":"船主","content":"渡船归阿宁掌管","keywords":["渡船"],"extra":true}]"#
        }
        #expect(parsed.map(\.content) == ["渡船归阿宁掌管"] && parsed.first?.name == "船主" && parsed.first?.keywords == ["渡船"])
        let fallback = try await run { _, _ in "不是 JSON" }
        #expect(fallback.map(\.content) == [snippet] && fallback.first?.keywords == ["阿宁"])
    }
}
