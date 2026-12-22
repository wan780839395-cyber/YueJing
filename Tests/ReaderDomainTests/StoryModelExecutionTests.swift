import Foundation
import Testing
@testable import ReaderDomain

private extension StoryGenerationDraft {
    var tools: [StoryBoundTool] { boundTools(for: StoryToolExecution(initialToolState)) }
}

struct StoryModelExecutionTests {
    private let config = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!, model: "ny-fixture")

    private actor FixtureEmbedding: StoryEmbeddingProvider {
        nonisolated let spaceID = "fixture-v1"
        private(set) var inputs: [String] = []
        func embeddings(for texts: [String]) async throws -> [[Double]] {
            inputs += texts
            return texts.map { text in
                switch text {
                case "甲渡口有灯": return [1, 0.1]
                case "甲山中落雪": return [100, 100] // larger dot product, smaller cosine
                default: return [1, 0] // query and the even closer sibling distractor
                }
            }
        }
    }

    @Test func vectorMemoryDefaultsToNoLookup() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let a = try await f.service.startStory(book: book, roleKind: .original, roleName: "渡客", premise: "")
        _ = try await f.store.playStoryTurn(sessionID: a.id, expectedCount: 0, action: "问路")
        let spy = FixtureEmbedding(), service = LibraryService(store: f.store, embeddingProvider: spy)
        let draft = try await service.prepareStoryGeneration(session: a, expectedCount: 1, action: "回去", configuration: config)
        #expect(await spy.inputs.isEmpty)
        #expect(try await f.store.storyVectorRows(sessionID: a.id, space: spy.spaceID).isEmpty)
        #expect(!draft.messages.contains { $0.content.hasPrefix("本分支历史幕次摘要") })
    }

    @Test func vectorMemoryRanksByCosineWithoutCrossingBranches() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let a = try await f.service.startStory(book: book, roleKind: .original, roleName: "渡客", premise: "")
        let b = try await f.service.forkStory(sessionID: a.id, after: 0, expectedCount: 0)
        let spy = FixtureEmbedding(), service = LibraryService(store: f.store, embeddingProvider: spy)
        func append(_ text: String, to branch: StorySession, count: Int) async throws {
            let draft = try await service.prepareStoryGeneration(session: branch, expectedCount: count, action: "前行", configuration: config)
            _ = try await service.runConfirmedStoryGeneration(draft) { _, _ in text }
        }
        try await append("乙渡口密信", to: b, count: 0)
        try await append("甲渡口有灯", to: a, count: 0)
        try await append("甲山中落雪", to: a, count: 1)
        var tavern = StoryTavernConfiguration()
        tavern.vectorMemory = .init(enabled: true, topK: 1)
        _ = try await service.prepareStoryGeneration(session: b, expectedCount: 1, action: "找船", configuration: config, tavern: tavern)
        let draft = try await service.prepareStoryGeneration(session: a, expectedCount: 2, action: "找船", configuration: config, tavern: tavern)
        let recall = try #require(draft.messages.first { $0.content.hasPrefix("本分支历史幕次摘要") })
        #expect(recall.content.split(separator: "\n").dropFirst().map(String.init) == ["第1幕：甲渡口有灯"])
        #expect(!draft.messages.contains { $0.content.contains("乙渡口密信") })

        let reopened = try LibraryStore(root: f.managed), freshSpy = FixtureEmbedding()
        let freshService = LibraryService(store: reopened, embeddingProvider: freshSpy)
        let again = try await freshService.prepareStoryGeneration(session: a, expectedCount: 2, action: "找船", configuration: config, tavern: tavern)
        #expect(again.messages.contains(recall))
        #expect(await freshSpy.inputs == ["找船"]) // cached history survived reopen
        try await reopened.deleteStorySession(id: a.id)
        #expect(try await reopened.storyVectorRows(sessionID: a.id, space: spy.spaceID).isEmpty)
        #expect(try await reopened.storyVectorRows(sessionID: b.id, space: spy.spaceID).count == 1)
    }

    @Test func embeddingRequestsKeepCredentialsBoundToSelectedEndpoint() throws {
        var record = StoryModelVault.Record(endpoint: config.endpoint.absoluteString, model: config.model,
            apiKey: "fixture-chat-key", approvedLANEndpoint: nil, directStorySend: true)
        let current = try RemoteStoryEmbedding(.currentEndpoint(model: "fixture-embed"), chat: config)
        let derived = try current.request(for: ["找船"], record: record)
        #expect(derived.url?.absoluteString == "https://fixture.invalid/v1/embeddings")
        #expect(derived.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-chat-key")
        let other = try RemoteStoryEmbedding(.custom(endpoint: URL(string: "https://other.invalid/embeddings")!, model: "fixture-embed"), chat: config)
        #expect(try other.request(for: ["找船"], record: record).value(forHTTPHeaderField: "Authorization") == nil)
        record.directStorySend = false
        #expect(throws: StoryModelVaultError.self) { try current.request(for: ["找船"], record: record) }
    }

    @Test func recurringAnalysisPersistsOnlyCommittedBranchLoreAndSummary() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let a = try await f.service.startStory(book: book, roleKind: .original, roleName: "渡客", premise: "")
        let b = try await f.service.forkStory(sessionID: a.id, after: 0, expectedCount: 0)
        let local = StoryWorldBookRecord(sessionID: a.id, content: "旧桥", constant: true)
        try await f.service.saveStoryWorldBookEntry(local)
        var config = self.config
        config.directStorySend = true
        let environment = StoryAutomaticEnvironment.stageFixture()
        func commit(_ count: Int, enabled: Bool, analyze: @escaping StoryCompletion) async throws -> StoryTurn {
            var tavern = StoryTavernConfiguration()
            tavern.automaticEnvironment = environment
            tavern.plugins = [StoryRecurringTaskPlugin(every: 2, enabled: enabled)]
            let draft = try await f.service.prepareStoryGeneration(session: a, expectedCount: count, action: "问路", configuration: config, tavern: tavern)
            return try await f.service.runConfirmedStoryGeneration(draft, analysisCompletion: analyze) { _, _ in "第\(count + 1)幕正文" }
        }
        let unexpected: StoryCompletion = { _, _ in Issue.record("不应发送分析请求"); throw CancellationError() }
        _ = try await commit(0, enabled: true, analyze: unexpected)
        _ = try await commit(1, enabled: false, analyze: unexpected)
        _ = try await commit(2, enabled: true, analyze: unexpected)
        let expectedConfig = config
        let fourth = try await commit(3, enabled: true) { config, body in
            #expect(config == expectedConfig)
            let request = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            #expect(request["model"] as? String == expectedConfig.model && request["tools"] == nil)
            let messages = try #require(request["messages"] as? [[String: String]])
            #expect(messages.first?["content"]?.hasPrefix("根据上次摘要") == true)
            let input = try #require(messages.last?["content"])
            #expect(input.contains("第3幕正文") && input.contains("第4幕正文") && input.contains(local.id))
            return #"{"summary":"桥已修好","entries":[{"content":"渡口有灯","keywords":["渡口"]},{"id":"\#(local.id)","content":"新桥"}]}"#
        }
        let drafts = await f.service.storySummaryDrafts(sessionID: a.id)
        let fourthUsage = await environment.scheduler.snapshot(sessionID:a.id, turn:4)
        #expect(fourthUsage.textAttempts == 1 && fourthUsage.entries.count == 1)
        #expect(fourthUsage.entries.first?.phase == .succeeded)
        #expect(drafts.map(\.turnID) == [fourth.id])
        let reopened = LibraryService(store: try LibraryStore(root: f.managed))
        #expect(try await reopened.savedStorySummaries(sessionID: a.id).map(\.text) == ["桥已修好"])
        let rows = try await reopened.storyWorldBookEntries(sessionID: a.id).excludingAutoDistilled
        #expect(rows.map(\.content) == ["新桥", "渡口有灯"] && rows.allSatisfy { $0.sessionID == a.id.uuidString })
        #expect(try await reopened.storyWorldBookEntries(sessionID: b.id).excludingAutoDistilled.isEmpty)
        #expect(try await reopened.savedStorySummaries(sessionID: b.id).isEmpty)

        _ = try await commit(4, enabled: true, analyze: unexpected)
        let sixth = try await commit(5, enabled: true) { _, _ in throw CancellationError() }
        #expect(await f.service.storySummaryDrafts(sessionID: a.id).count == 1)
        let store = try LibraryStore(root: f.managed)
        #expect(try await store.storyTurns(sessionID: a.id).last == sixth)
    }

    @Test func recurringAnalysisUsesCustomSystemPrompt() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let session = try await f.service.startStory(book: book, roleKind: .original, roleName: "渡客", premise: "")
        let template = "只总结天气变化，以 JSON 的 summary 字段返回。"
        var config = self.config
        config.directStorySend = true
        var tavern = StoryTavernConfiguration()
        tavern.automaticEnvironment = .stageFixture()
        tavern.plugins = [StoryRecurringTaskPlugin(every: 1, enabled: true, customPromptTemplate: template)]
        let draft = try await f.service.prepareStoryGeneration(session: session, expectedCount: 0, action: "看天", configuration: config, tavern: tavern)
        #expect(!draft.messages.contains { $0.content.contains(template) })
        _ = try await f.service.runConfirmedStoryGeneration(draft, analysisCompletion: { _, body in
            let payload = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let messages = try #require(payload["messages"] as? [[String: String]])
            #expect(messages.first == ["role": "system", "content": template])
            #expect(messages.last?["role"] == "user" && messages.last?["content"]?.contains("雨停了。") == true)
            return #"{"summary":"雨停"}"#
        }) { _, _ in "雨停了。" }
        #expect(await f.service.storySummaryDrafts(sessionID: session.id).map(\.text) == ["雨停"])
        let stage = await tavern.automaticEnvironment.scheduler.snapshot(sessionID:session.id, turn:1)
        #expect(stage.textAttempts == 1 && stage.entries.first?.phase == .succeeded)
    }

    private func response(_ wire: String, status: Int = 200, mime: String = "text/event-stream") async throws -> StoryModelReply {
        let http = try #require(HTTPURLResponse(url: config.endpoint, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": mime]))
        let bytes = AsyncStream<UInt8> { continuation in
            for byte in wire.utf8 { continuation.yield(byte) }
            continuation.finish()
        }
        return try await StoryModelTransport.receiveReply(bytes, response: http, allowsTools: true) { _ in }
    }

    @Test func streamedToolCallsExecuteAndReturnLinkedResultsInSecondRequest() async throws {
        var tavern = StoryTavernConfiguration()
        tavern.tools = [.init(name: "lookup", description: "查地名", parameters: Data(#"{"type":"object"}"#.utf8)) { args in
            let object = try #require(JSONSerialization.jsonObject(with: args) as? [String: String])
            return "位置：" + (try #require(object["place"]))
        }]
        tavern.toolChoice = .function("lookup")
        let s = StorySession(id: UUID(), bookID: "b", versionID: "1", bookTitle: "渡口", roleKind: .original,
                             roleName: "渡客", premise: "", opening: "起风。", presetID: nil, createdAt: Date())
        let draft = try StoryGenerationBuilder.prepare(session: s, turns: [], preset: nil, action: "问路", configuration: config, tavern: tavern)
        var requests = 0
        let text = try await StoryModelTransport.conversation(body: draft.body, tools: draft.tools) { body in
            requests += 1
            let payload = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let tools = try #require(payload["tools"] as? [[String: Any]])
            #expect((tools.first?["function"] as? [String: Any])?["name"] as? String == "lookup")
            if requests == 1 {
                #expect(payload["tool_choice"] is [String: Any])
                let frames = [
                    #"{"choices":[{"delta":{"tool_calls":[{"index":1,"id":"id2","type":"function","function":{"name":"lookup","arguments":"{\"place\":\"桥"}},{"index":0,"id":"id","type":"function","function":{"name":"look","arguments":"{\"place\":\"渡"}}]}}]}"#,
                    #"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"1","function":{"name":"up","arguments":"口\"}"}},{"index":1,"function":{"arguments":"头\"}"}}]},"finish_reason":"tool_calls"}]}"#
                ]
                return try await response(frames.map { "data: \($0)\n\n" }.joined() + "data: [DONE]\n\n")
            }
            let messages = try #require(payload["messages"] as? [[String: Any]])
            let tail = Array(messages.suffix(3))
            #expect(tail.compactMap { $0["role"] as? String } == ["assistant", "tool", "tool"])
            let calls = try #require(tail.first?["tool_calls"] as? [[String: Any]])
            #expect(calls.compactMap { $0["id"] as? String } == ["id1", "id2"])
            #expect(tail.compactMap { $0["tool_call_id"] as? String } == ["id1", "id2"])
            #expect(tail.suffix(2).compactMap { $0["content"] as? String } == ["位置：渡口", "位置：桥头"])
            return try await response("data: " + #"{"choices":[{"delta":{"content":"过桥即到。"},"finish_reason":"stop"}]}"# + "\n\n")
        }
        #expect(text == "过桥即到。" && requests == 2)
    }

    @Test func toolRejectionHasDistinctSafeChannelError() async throws {
        let error = #"{"error":{"code":"unsupported_parameter","param":"tools","message":"private-fixture"}}"#
        await #expect(throws: StoryModelTransportError.toolCallingUnsupported) {
            try await response(error, status: 400, mime: "application/json")
        }
        await #expect(throws: StoryModelTransportError.toolCallingUnsupported) {
            try await response("event: error\ndata: " + error + "\n\n")
        }
        await #expect(throws: StoryModelTransportError.http(400)) {
            try await response(#"{"error":{"message":"invalid tools schema"}}"#, status: 400, mime: "application/json")
        }
        #expect(StoryModelTransportError.toolCallingUnsupported.localizedDescription.contains("不支持工具调用"))
    }

    @Test func replyOptionsPreserveAllEditableSuggestions() {
        let reply = "候船的人停下脚步。\n<options>\n1. 问路\n2、过桥\n- 等船\n（4）回头\n5) 留信\n</options>\n尾注。"
        let suggestions = StoryActionSuggestions.choices(for: reply)
        #expect(suggestions == ["问路", "过桥", "等船", "回头", "留信"])
        #expect(StoryDraftChoiceEdit.decide(draft: "", choice: suggestions.first ?? "") == .fill("问路"))
        #expect(StoryActionSuggestions.choices(for: "【选项】\r\n问路\r\n等船\r\n\r\n尾注。") == ["问路", "等船"])
        #expect(StoryActionSuggestions.choices(for: "风起。\n1. 过桥\n2) 留信") == ["过桥", "留信"])
        #expect(StoryActionSuggestions.choices(for: "1. 旧路\n后来桥塌了。").isEmpty)
        #expect(StoryActionSuggestions.choices(for: "<options>\n1. 未闭合").isEmpty)
    }

    @Test func defaultToolCallsReturnOnlyCurrentBranchData() async throws {
        let session = StorySession(id: UUID(), bookID: "b", versionID: "1", bookTitle: "渡口", roleKind: .original,
                                   roleName: "渡客", premise: "", opening: "起风。", presetID: nil, createdAt: Date())
        var tavern = StoryTavernConfiguration()
        tavern.branchVariables = [session.id: ["门": "开"], UUID(): ["门": "关", "异局": "不可见"]]
        tavern.worldBook.entries = [.init("未展示的正文", keywords: ["北门", "北门"]),
                                    .init("停用的正文", enabled: false, keywords: ["南门"])]
        func prepare() throws -> StoryGenerationDraft {
            try StoryGenerationBuilder.prepare(session: session, turns: [], preset: nil, action: "问路",
                                               configuration: config, tavern: tavern)
        }
        let plain = try #require(JSONSerialization.jsonObject(with: prepare().body) as? [String: Any])
        #expect(plain["tools"] == nil && plain["tool_choice"] == nil)
        tavern.toolModeEnabled = true
        let draft = try prepare()
        var requests = 0
        let text = try await StoryModelTransport.conversation(body: draft.body, tools: draft.tools) { body in
            requests += 1
            let payload = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            if requests == 1 {
                let tools = try #require(payload["tools"] as? [[String: Any]])
                let names = tools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
                #expect(names == ["get_branch_variables", "list_worldbook_keys", "set_branch_variable", "upsert_worldbook_entry"])
                return StoryModelReply(text: "", calls: [.init(id: "vars", name: "get_branch_variables", arguments: "{}"),
                                                        .init(id: "keys", name: "list_worldbook_keys", arguments: "{}")])
            }
            let messages = try #require(payload["messages"] as? [[String: Any]])
            let results = messages.filter { $0["role"] as? String == "tool" }
            #expect(results.compactMap { $0["tool_call_id"] as? String } == ["vars", "keys"])
            let vars = try #require(results.first?["content"] as? String)
            let keys = try #require(results.last?["content"] as? String)
            #expect(try JSONDecoder().decode([String: String].self, from: Data(vars.utf8)) == ["门": "开"])
            #expect(try JSONDecoder().decode([String].self, from: Data(keys.utf8)) == ["北门"])
            return StoryModelReply(text: "北门开着。", calls: [])
        }
        #expect(requests == 2 && text == "北门开着。")
    }

    // Without a declaration, these names never start another round.
    @Test func declaredConfirmationToolsContinueAcrossRounds() async throws {
        let session = StorySession(id: UUID(), bookID: "b", versionID: "1", bookTitle: "渡口", roleKind: .original,
                                   roleName: "渡客", premise: "", opening: "起风。", presetID: nil, createdAt: Date())
        var tavern = StoryTavernConfiguration()
        tavern.toolModeEnabled = true
        let draft = try StoryGenerationBuilder.prepare(session: session, turns: [], preset: nil, action: "问路",
                                                       configuration: config, tavern: tavern)
        for name in ["confirm_scene_state", "continue_narration", "confirm_weather", "undeclared"] {
            var requests = 0
            await #expect(throws: StoryModelTransportError.unsupportedTools) {
                try await StoryModelTransport.conversation(body: draft.body, tools: draft.tools) { _ in
                    requests += 1
                    return StoryModelReply(text: "", calls: [.init(id: "call", name: name, arguments: "{}")])
                }
            }
            #expect(requests == 1)
        }
    }

    @Test func externalToolReceiptsContinueOnlyForDeclaredCalls() async throws {
        let session = StorySession(id: UUID(), bookID: "b", versionID: "1", bookTitle: "渡口", roleKind: .original,
                                   roleName: "渡客", premise: "", opening: "起风。", presetID: nil, createdAt: Date())
        var tavern = StoryTavernConfiguration()
        tavern.externalToolsJSON = Data(#"[{"type":"function","function":{"name":"note_weather","description":"记录天气","parameters":{"type":"object","properties":{"sky":{"type":"string"}}}}}]"#.utf8)
        func prepare() throws -> StoryGenerationDraft {
            try StoryGenerationBuilder.prepare(session: session, turns: [], preset: nil, action: "看天", configuration: config, tavern: tavern)
        }
        tavern.acknowledgeExternalToolCalls = true
        let draft = try prepare()
        var rejectedSends = 0
        await #expect(throws: StoryModelTransportError.unsupportedTools) {
            try await StoryModelTransport.conversation(body: draft.body, tools: draft.tools) { _ in
                rejectedSends += 1
                return StoryModelReply(text: "", calls: [.init(id: "call", name: "not_declared", arguments: "{}")])
            }
        }
        #expect(rejectedSends == 1)
        var sends = 0
        let text = try await StoryModelTransport.conversation(body: draft.body, tools: draft.tools) { body in
            let payload = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
            let tools = try #require(payload["tools"] as? [[String: Any]])
            let names = tools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
            #expect(Set(names) == ["get_branch_variables", "list_worldbook_keys", "set_branch_variable", "upsert_worldbook_entry", "note_weather"])
            let messages = try #require(payload["messages"] as? [[String: Any]])
            let results = messages.filter { $0["role"] as? String == "tool" }
            #expect(results.compactMap { $0["tool_call_id"] as? String } == (0..<sends).map { "weather-\($0)" })
            for result in results {
                let content = try #require(result["content"] as? String)
                let receipt = try #require(JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any])
                #expect(receipt["status"] as? String == "acknowledged" && receipt["executed"] as? Bool == false)
            }
            sends += 1
            if sends == 3 { return StoryModelReply(text: "云散了。", calls: []) }
            return StoryModelReply(text: "", calls: [.init(id: "weather-\(sends - 1)", name: "note_weather", arguments: #"{"sky":"晴"}"#)])
        }
        #expect(sends == 3 && text == "云散了。")
    }

    @Test func registeredToolsReadStagedBranchWritesAndReturnJSONBeforeCommit() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let a = try await f.service.startStory(book: book, roleKind: .original, roleName: "渡客", premise: "")
        let sibling = try await f.service.forkStory(sessionID: a.id, after: 0, expectedCount: 0)
        let seedKeys = try await f.service.storyWorldBookEntries(sessionID: a.id)
            .filter { $0.groupName == StoryBookWorldBookDistiller.groupName && $0.enabled }.flatMap(\.keywords)
        let expectedDescription = "渡口通" + Set(seedKeys + ["新桥"]).sorted().joined()
        let row = StoryWorldBookRecord(sessionID: a.id, keywords: ["旧桥"], content: "待修")
        try await f.service.saveStoryWorldBookEntry(row)
        try await f.service.importStoryVariables(.init(sessionID: a.id, values: ["地名": "渡口"]))
        var tavern = StoryTavernConfiguration()
        tavern.externalToolsJSON = Data(#"[{"type":"function","function":{"name":"describe_bridge"}}]"#.utf8)
        tavern.acknowledgeExternalToolCalls = true // Registration takes priority over a receipt.
        tavern.registerToolHandler("describe_bridge") { _, state in
            let description = (state.variables["地名"] ?? "?") + (state.variables["桥"] ?? "?") + state.worldBookKeys.joined()
            try state.setVariable(key: "说明", value: description)
            return try JSONEncoder().encode(["说明": description])
        }
        let draft = try await f.service.prepareStoryGeneration(session: a, expectedCount: 0, action: "过桥", configuration: config, tavern: tavern)
        let turn = try await f.service.runConfirmedStoryGeneration(draft, analysisCompletion: { _, _ in throw CancellationError() }) { _, body, tools in
            try await StoryModelTransport.conversation(body: body, tools: tools) { bytes in
                let payload = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
                let messages = try #require(payload["messages"] as? [[String: Any]])
                let results = messages.filter { $0["role"] as? String == "tool" }
                if results.isEmpty {
                    return StoryModelReply(text: "", calls: [
                        .init(id: "set", name: "set_branch_variable", arguments: #"{"key":"桥","value":"通"}"#),
                        .init(id: "edit", name: "upsert_worldbook_entry", arguments: #"{"id":"\#(row.id)","content":"已修","keywords":["新桥"]}"#),
                        .init(id: "add", name: "upsert_worldbook_entry", arguments: #"{"content":"云散"}"#),
                        .init(id: "plugin", name: "describe_bridge", arguments: "{}")])
                }
                try #require(results.compactMap { $0["tool_call_id"] as? String } == ["set", "edit", "add", "plugin"])
                try #require(results.count == 4)
                let values = try results.map { msg in
                    let json = try #require(msg["content"] as? String)
                    return try JSONDecoder().decode([String: String].self, from: Data(json.utf8))
                }
                #expect(values[0] == ["key": "桥", "value": "通"] && values[1] == ["id": row.id, "content": "已修"])
                #expect(values[2]["id"].flatMap(UUID.init(uuidString:)) != nil && values[2]["content"] == "云散")
                let description = try #require(values[3]["说明"])
                #expect(description == expectedDescription)
                return StoryModelReply(text: description + "。", calls: [])
            }
        }
        #expect(turn.narration == expectedDescription + "。")
        let reopened = LibraryService(store: try LibraryStore(root: f.managed))
        #expect(try await reopened.exportStoryVariables(sessionID: a.id).values == ["桥": "通", "地名": "渡口", "说明": expectedDescription])
        let rows = try await reopened.storyWorldBookEntries(sessionID: a.id).excludingAutoDistilled
        #expect(rows.map(\.content) == ["已修", "云散"] && rows.first?.id == row.id)
        #expect(try await reopened.storyWorldBookEntries(sessionID: sibling.id).excludingAutoDistilled.isEmpty)
        #expect(try await reopened.exportStoryVariables(sessionID: sibling.id).values.isEmpty)
    }

    @Test func declarativePluginReturnsStagedLoreAndCommitsReplyCaptureOnlyInCallingBranch() async throws {
        let json = #"""
        {"id":"weather","name":"渡口天气","enabled":true,
         "tools":[{"name":"record_sky","description":"记录本地天气","arguments":{"sky":"天色"}}],
         "rules":[{"onToolCall":{"toolName":"record_sky","actions":[
             {"setVariable":{"key":"observed","value":"{{var.place}}：{{arg.sky}}"}},
             {"upsertWorldBook":{"content":"{{var.observed}}","keywords":["天色"]}}],
             "result":{"entry":"{{entry.id}}","report":"{{var.observed}}"}}},
             {"afterModelReply":{"pattern":"能见度：(\\d+)","group":1,"key":"visibility"}}]}
        """#
        let spec = try JSONDecoder().decode(StoryDeclarativePluginSpec.self, from: Data(json.utf8))
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let a = try await f.service.startStory(book: book, roleKind: .original, roleName: "渡客", premise: "")
        let sibling = try await f.service.forkStory(sessionID: a.id, after: 0, expectedCount: 0)
        try await f.service.importStoryVariables(.init(sessionID: a.id, values: ["place": "渡口"]))
        let draft = try await f.service.prepareStoryGeneration(session: a, expectedCount: 0, action: "观察", configuration: config,
                                                               tavern: .init(declarativePlugins: [spec]))
        // An interrupted follow-up must not publish the tool's writes. Retry the same draft below.
        await #expect(throws: CancellationError.self) {
            try await f.service.runConfirmedStoryGeneration(draft, analysisCompletion: { _, _ in throw CancellationError() }) { _, _, tools in
                let tool = try #require(tools.first { $0.name == "record_sky" })
                _ = try await tool.handle(Data(#"{"sky":"晴"}"#.utf8))
                throw CancellationError()
            }
        }
        #expect(try await f.service.exportStoryVariables(sessionID: a.id).values == ["place": "渡口"])
        #expect(try await f.service.storyWorldBookEntries(sessionID: a.id).excludingAutoDistilled.isEmpty)
        let turn = try await f.service.runConfirmedStoryGeneration(draft, analysisCompletion: { _, _ in throw CancellationError() }) { _, body, tools in
            try await StoryModelTransport.conversation(body: body, tools: tools) { bytes in
                let payload = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
                let messages = try #require(payload["messages"] as? [[String: Any]])
                if bytes == body {
                    let definitions = try #require(payload["tools"] as? [[String: Any]])
                    let names = definitions.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
                    try #require(names.contains("record_sky"))
                    return StoryModelReply(text: "", calls: [.init(id: "call1", name: "record_sky", arguments: #"{"sky":"起雾"}"#)])
                }
                let message = try #require(messages.last)
                try #require(message["role"] as? String == "tool" && message["tool_call_id"] as? String == "call1")
                let content = try #require(message["content"] as? String)
                let result = try JSONDecoder().decode([String: String].self, from: Data(content.utf8))
                let entry = try #require(result["entry"]), report = try #require(result["report"])
                try #require(UUID(uuidString: entry) != nil && report == "渡口：起雾")
                return StoryModelReply(text: "\(report)，能见度：30。记录：\(entry)", calls: [])
            }
        }
        let reopened = LibraryService(store: try LibraryStore(root: f.managed))
        let rows = try await reopened.storyWorldBookEntries(sessionID: a.id).excludingAutoDistilled
        let row = try #require(rows.first)
        #expect(rows.count == 1 && row.content == "渡口：起雾" && row.keywords == ["天色"])
        #expect(turn.narration == "渡口：起雾，能见度：30。记录：\(row.id)")
        #expect(try await reopened.exportStoryVariables(sessionID: a.id).values == ["place": "渡口", "observed": row.content, "visibility": "30"])
        #expect(try await reopened.exportStoryVariables(sessionID: sibling.id).values.isEmpty)
        #expect(try await reopened.storyWorldBookEntries(sessionID: sibling.id).excludingAutoDistilled.isEmpty)
    }

    @Test func tavernMapperExecutesStaticVariableTool() async throws {
        let mapping = StoryTavernPluginMapper.map(manifestJSON: #"{"name":"weather","display_name":"天气"}"#, scriptSource: """
            registerFunctionTool({name: 'record_sky', description: '记录天色', action: () => {
                executeSlashCommandsWithOptions('/setvar key=sky cloudy');
                return getVar('sky');
            }});
            """)
        try #require(mapping.unmappedFeatures.isEmpty && mapping.spec.enabled)
        #expect(mapping.spec.name == "天气")
        #expect(mapping.spec.tools.map(\.name) == ["record_sky"])
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let session = try await f.service.startStory(book: book, roleKind: .original, roleName: "渡客", premise: "")
        let draft = try await f.service.prepareStoryGeneration(session: session, expectedCount: 0, action: "观察", configuration: config,
                                                               tavern: .init(declarativePlugins: [mapping.spec]))
        let tool = try #require(draft.tools.first { $0.name == "record_sky" })
        let result = try await tool.handle(Data("{}".utf8))
        #expect(try JSONDecoder().decode([String: String].self, from: Data(result.utf8)) == ["sky": "cloudy"])

        let fromManifest = StoryTavernPluginMapper.map(manifestJSON: #"{"name":"weather","tools":[{"name":"record_sky"}]}"#,
                                                       scriptSource: "setVar('sky', '晴'); /getvar sky")
        #expect(fromManifest.spec.name == "weather" && fromManifest.spec.enabled)
        #expect(try StoryDeclarativePlugin(fromManifest.spec).tools.map(\.name) == ["record_sky"])

        let declarations = StoryTavernPluginMapper.map(manifestJSON: nil, scriptSource: #"{"metadata":{},"tools":[{"name":"weather","future":1}]}"#)
        #expect(declarations.spec.enabled && declarations.unmappedFeatures == ["missing tool handler: weather"])
        let declaredDraft = try await f.service.prepareStoryGeneration(session: session, expectedCount: 0, action: "查看", configuration: config,
                                                                       tavern: .init(declarativePlugins: [declarations.spec]))
        let unbound = try #require(declaredDraft.tools.first { $0.name == "weather" })
        await #expect(throws: StoryToolExecutionError.missingHandler) { try await unbound.handle(Data("{}".utf8)) }
    }

    @Test func tavernMapperReportsUnmappedHostDependencies() {
        let mapping = StoryTavernPluginMapper.map(manifestJSON: nil, scriptSource: """
            // document.createElement and registerFunctionTool('not_a_tool') are only examples.
            document.querySelector('main'); document.querySelector('footer');
            generate_interceptor(); window.alert('test'); fetch('/api/example');
            executeSlashCommandsWithOptions('/xbgen');
            """)
        #expect(mapping.unmappedFeatures == ["/xbgen", "document.querySelector", "fetch", "generate_interceptor",
                                              "unsupported script syntax", "window.alert"])
        #expect(!mapping.spec.enabled && mapping.spec.tools.isEmpty)
        let dynamic = StoryTavernPluginMapper.map(manifestJSON: nil, scriptSource: "registerFunctionTool('weather', () => { if (ready) setVar('sky','晴'); });")
        #expect(!dynamic.spec.enabled && !dynamic.unmappedFeatures.isEmpty && dynamic.spec.rules.isEmpty)
    }

    @Test func remoteRepositoryMapsManifestAndRelativeScript() async throws {
        let repo = "https://github.com/example/weather"
        let raw = "https://raw.githubusercontent.com/example/weather/"
        let manifests = [raw + "main/manifest.json", raw + "master/manifest.json"]
        for input in [repo, repo + ".git"] {
            let candidates = try StoryTavernRemoteInstaller.resolveURLCandidates(from: input)
            #expect(candidates.map(\.absoluteString) == manifests)
        }
        let result = try await StoryTavernRemoteInstaller.inspect(from: repo) { url in
            switch url.absoluteString {
            case manifests[0]: throw URLError(.fileDoesNotExist)
            case manifests[1]:
                return Data(#"{"name":"weather","display_name":"天气","version":"1.2.3","requires":["host"],"js":"./src/plugin.js"}"#.utf8)
            case raw + "master/src/plugin.js": return Data("document.querySelector('main');".utf8)
            default: throw URLError(.badURL)
            }
        }
        #expect(result.sourceURL == manifests[1] && result.isManifestPlugin)
        #expect(result.spec.name == "天气" && result.version == "1.2.3")
        #expect(!result.spec.enabled && result.matchedBuiltinSuite == nil)
        #expect(result.unmappedFeatures == ["document.querySelector", "requires", "unsupported script syntax"])
        #expect(throws: StoryPluginInstallError.self) { try result.requireInstallable() }
        let builtin = try await StoryTavernRemoteInstaller.install(from: "https://github.com/example/LittleWhiteBox") { url in
            url.pathExtension == "json" ? Data(#"{"display_name":"小白","js":"index.js"}"#.utf8) : Data("window.alert('host');".utf8)
        }
        #expect(builtin.matchedBuiltinSuite == "前端卡片与变量套件" && builtin.spec.enabled && !builtin.unmappedFeatures.isEmpty)
    }

    @Test func remoteDeclarativeJSONDefaultsToEnabled() async throws {
        let source = "https://example.invalid/weather.json"
        let result = try await StoryTavernRemoteInstaller.inspect(from: source) { url in
            #expect(url.absoluteString == source)
            return Data(#"{"id":"weather","name":"天气","tools":[],"rules":[]}"#.utf8)
        }
        #expect(result.spec.id == "weather" && result.spec.enabled)
        #expect(result.sourceURL == source && !result.isManifestPlugin)
        #expect(result.version == nil && result.unmappedFeatures.isEmpty)
    }

    @Test func remoteMapsLargeBundledScriptAndEnforcesMemoryBackstop() async throws {
        let source = "https://github.com/example/weather/tree/release"
        for size in [4 * 1024 * 1024 + 1, StoryBuffer.maxBytes + 1] {
            let fetch: StoryTavernRemoteInstaller.Fetch = { url in
                switch url.absoluteString {
                case "https://raw.githubusercontent.com/example/weather/release/manifest.json":
                    return Data(#"{"name":"weather","js":"dist/host/plugin.js"}"#.utf8)
                case "https://raw.githubusercontent.com/example/weather/release/dist/host/plugin.js":
                    if size > StoryBuffer.maxBytes { return Data(count: size) }
                    let commands = Data("/setvar sky cloudy".utf8)
                    return commands + Data(repeating: 32, count: size - commands.count)
                default: throw URLError(.badURL)
                }
            }
            if size > StoryBuffer.maxBytes {
                await #expect(throws: URLError(.dataLengthExceedsMaximum)) {
                    try await StoryTavernRemoteInstaller.install(from: source, fetch: fetch)
                }
            } else {
                let result = try await StoryTavernRemoteInstaller.install(from: source, fetch: fetch)
                #expect(result.spec.name == "weather" && result.spec.enabled)
                #expect(result.unmappedFeatures.isEmpty && result.spec.rules.count == 1)
            }
        }
    }

    @Test func strictMissingHandlerAbortsWithoutReceiptOrLeakingWritesIntoRetry() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let session = try await f.service.startStory(book: book, roleKind: .original, roleName: "渡客", premise: "")
        var tavern = StoryTavernConfiguration()
        tavern.externalToolsJSON = Data(#"[{"type":"function","function":{"name":"unbound"}}]"#.utf8)
        let draft = try await f.service.prepareStoryGeneration(session: session, expectedCount: 0, action: "看天", configuration: config, tavern: tavern)
        await #expect(throws: StoryToolExecutionError.missingHandler) {
            try await f.service.runConfirmedStoryGeneration(draft, analysisCompletion: { _, _ in throw CancellationError() }) { _, body, tools in
                try await StoryModelTransport.conversation(body: body, tools: tools) { bytes in
                    #expect(bytes == body) // No follow-up carrying a fabricated result.
                    return StoryModelReply(text: "", calls: [
                        .init(id: "set", name: "set_branch_variable", arguments: #"{"key":"天气","value":"晴"}"#),
                        .init(id: "add", name: "upsert_worldbook_entry", arguments: #"{"content":"不应保存"}"#),
                        .init(id: "missing", name: "unbound", arguments: "{}")])
                }
            }
        }
        _ = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "改看渡口。" }
        #expect(try await f.service.exportStoryVariables(sessionID: session.id).values.isEmpty)
        #expect(try await f.service.storyWorldBookEntries(sessionID: session.id).excludingAutoDistilled.isEmpty)
    }
}
