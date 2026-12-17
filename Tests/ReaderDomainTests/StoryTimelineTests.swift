import Foundation
import Testing
@testable import ReaderDomain

struct StoryTimelineTests {
    private func configuration() throws -> StoryModelConfiguration {
        .init(endpoint: try #require(URL(string: "https://example.invalid/v1/chat/completions")), model: "offline-fixture")
    }

    private func create(_ f: EPUBLibraryFixture, pure: Bool = true) async throws -> StorySession {
        let cast = StoryCast(playerName: "访客", characterName: "守门人", isPureTavern: pure)
        return try await f.service.startStory(book: nil, roleKind: .original, roleName: "访客", premise: "",
                                              profile: cast.applying(to: .init()), title: "门外")
    }

    private var sample: Data {
        let lines = #"""
        {"user_name":"unused","character_name":"unused","futureFlag":[false,8],"chat_metadata":{"foreign":{"k":1},"variables":{"amount":3,"bag":{"key":true},"saved":null}}}
        {"name":"守门人","is_user":false,"mes":"迟到了。","extra":{"image":"https://example.invalid/never-loaded"}}
        {"name":"访客","is_user":true,"mes":"风很大。"}
        {"name":"访客","is_user":true,"mes":"我还有一封信。","extra":{"type":"ooc"}}
        {"name":"旁白","is_user":false,"mes":"风停。","extra":{"type":"narrator"}}
        {"name":"系统","is_system":true,"is_user":false,"mes":"PRIVATE_MARKER"}
        {"name":"访客","is_user":true,"mes":"请开门。","force_avatar":"visitor.png"}
        {"name":"送信人","is_user":false,"mes":"递来木牌。","swipe_id":1,"swipes":["举灯。","递来木牌。"],"extra":{"model":"saved","unknown":"keep"},"swipe_info":[{"extra":{"model":"before"},"opaque":11},{"extra":{"model":"saved","unknown":"keep"},"opaque":22}]}
        """#
        return Data([0xef, 0xbb, 0xbf]) + Data(lines.replacingOccurrences(of: "\n", with: "\r\n").utf8)
    }

    @Test func jsonlRoundTripPreservesSwipesAuthorshipAndOpaqueMetadata() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let source = try StoryChatJSONL.inspect(sample)
        #expect(source.speakers == ["守门人", "送信人"])
        #expect(source.messageCount == 7 && source.alternateCount == 1 && source.linkedMediaCount == 1)
        #expect(source.playerName == "访客" && source.characterName == "守门人")
        let first = try await f.store.importStoryChat(source, title: "来信")
        let reopened = try LibraryStore(root: f.managed)
        let rows = try await reopened.storyTurns(sessionID: first.id)
        #expect(rows.map(\.messageKind) == [.assistant, .user, .ooc, .narrator, .system, .pair])
        let tip = try #require(rows.last)
        #expect(tip.playerName == "访客" && tip.speakerName == "送信人" && tip.speakerID != nil)
        let choices = try await reopened.storyReplyCandidates(sessionID: first.id, expected: tip)
        #expect(choices.map(\.selected) == [false, true])
        let other = try await f.service.selectStoryReply(0, sessionID: first.id, expected: tip)
        #expect(other.id != tip.id && other.narration == "举灯。")
        let exported = try await reopened.exportStoryChat(sessionID: first.id)
        let decoded = try StoryChatJSONL.inspect(exported)
        #expect(decoded.messageCount == source.messageCount && decoded.alternateCount == 1)
        let header = try StoryChatJSONL.object(decoded.header)
        let metadata = try #require(header["chat_metadata"] as? [String: Any])
        let variables = try #require(metadata["variables"] as? [String: Any])
        #expect(header["futureFlag"] != nil && metadata["foreign"] != nil)
        #expect(variables["amount"] as? Int == 3 && variables["saved"] is NSNull)
        #expect((variables["bag"] as? [String: Bool])?["key"] == true)
        let last = try #require(decoded.messages.last)
        #expect(last.swipes == ["举灯。","递来木牌。"] && last.selected == 0)
        let info = try last.info.map { try StoryChatJSONL.object($0)["opaque"] as? Int }
        #expect(info == [11, 22])
        let second = try await reopened.importStoryChat(decoded, title: "重开")
        let copy = try await reopened.storyTurns(sessionID: second.id)
        let copyTip = try #require(copy.last)
        #expect(copy.map(\.action) == rows.map(\.action))
        #expect(copyTip.narration == "举灯。" && copyTip.speakerName == tip.speakerName)
        let returned = try await f.service.selectStoryReply(1, sessionID: second.id, expected: copyTip)
        #expect(returned.narration == tip.narration && returned.id != tip.id)
        #expect(try await reopened.storyTurns(sessionID: first.id).last == other)
    }

    @Test func invalidLineReportsPhysicalLineAndNeverPublishesPartialChat() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let bytes = Data("{\"chat_metadata\":{}}\n\n{\"mes\":\"合法\"}\n{bad".utf8)
        do {
            _ = try await f.store.importStoryChat(StoryChatJSONL.inspect(bytes), title: "残缺")
            Issue.record("Invalid line should fail before publication")
        } catch StoryChatFileError.invalidLine(let index) { #expect(index == 4) }
        #expect(try await f.store.storySessions().isEmpty)
        #expect(throws: StoryChatFileError.self) { try StoryChatJSONL.inspect(Data()) }
    }

    @Test func independentMessagesAreOrderedLocalAndNeverInventAnOppositeRole() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await create(f)
        var last: StoryTurn?
        for (kind, text) in [(StoryMessageKind.user,"第一句"),(.user,"第二句"),(.narrator,"天色转暗"),
                             (.ooc,"明天见"),(.system,"PRIVATE_MARKER"),(.assistant,"等你。")] {
            last = try await f.service.writeStoryMessage(text, kind: kind, session: session, after: last)
        }
        let rows = try await f.store.storyTurns(sessionID: session.id)
        #expect(rows.count == 6 && rows[0].assistantText == nil && rows[2].userText == nil)
        let draft = try await f.service.prepareStoryGeneration(session: session, expectedCount: 6, action: "回来",
                                                                configuration: configuration())
        #expect(!String(decoding: draft.body, as: UTF8.self).contains("PRIVATE_MARKER"))
        #expect(draft.messages.contains { $0.role == "system" && $0.content.contains("天色转暗") })
        #expect(draft.messages.contains { $0.content.contains("[OOC: 明天见]") })
        #expect(!draft.messages.contains { $0.content.isEmpty })
        await #expect(throws: StoryTurnError.self) {
            try await f.service.writeStoryMessage("旧输入", kind: .user, session: session, after: rows[2])
        }
        let textOnly = try await f.service.editStoryTurn(sessionID: session.id, turnID: rows[0].id, action: "改写", narration: nil, expected: rows[0])
        #expect(textOnly.assistantText == nil && textOnly.action == "改写")
        await #expect(throws: StoryTurnError.self) {
            try await f.service.editStoryTurn(sessionID: session.id, turnID: rows[0].id, action: nil, narration: "不属于这条")
        }
        await #expect(throws: StoryTurnError.self) {
            try await f.service.runConfirmedStoryGeneration(draft) { _, _ in
                Issue.record("A stale draft reached transport")
                return "unexpected"
            }
        }
    }

    @Test func continueAppendsOnceAndProposalOnlyModesDoNotAdvanceTheBranch() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await create(f)
        let initial = try await f.service.writeStoryMessage("开门，", kind: .assistant, session: session, after: nil)
        var options = StoryTavernConfiguration()
        options.generationType = .continue
        let draft = try await f.service.prepareStoryGeneration(session: session, expectedCount: 1, action: "",
                                                                configuration: configuration(), tavern: options)
        #expect(draft.replacingTurnID == initial.id && draft.messages.contains { $0.content.contains("开门，") })
        let continued = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "风灌进来。" }
        #expect(continued.sequence == 1 && continued.narration == "开门，风灌进来。")
        #expect(continued.messageKind == .assistant && continued.userText == nil)
        let alternatives = try await f.store.storyReplyCandidates(sessionID: session.id, expected: continued)
        #expect(alternatives.map(\.narration) == [initial.narration, continued.narration])
        for type in [StoryGenerationType.impersonate, .quiet] {
            options.generationType = type
            options.toolModeEnabled = true
            let suggestion = try await f.service.prepareStoryGeneration(session: session, expectedCount: 1,
                action: type == .quiet ? "谁来了？" : "", configuration: configuration(), tavern: options)
            #expect(!suggestion.writesTurn && suggestion.advertisedTools.isEmpty)
            let text = try await f.service.runConfirmedStoryGeneration(suggestion) { _, _ in "只供预览" }
            #expect(text.narration == "只供预览")
            #expect(try await f.store.storyTurns(sessionID: session.id) == [continued])
        }
        let restored = try await f.service.selectStoryReply(0, sessionID: session.id, expected: continued)
        #expect(restored.narration == initial.narration && restored.id != initial.id)
    }

    // Preview, an interrupted send and a retry must leave one charge per completed block.
    @Test func continuedReplyCommitsOnlyNewOperationsAndRestoresBothCandidates() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await create(f)
        let old = #"靠岸🚢<plot-log>[{"bump":{"fare":2}},{"push":{"bag":"票"}}]</plot-log><state>{"port":"#
        let first = try await f.service.prepareStoryGeneration(session: room, expectedCount: 0,
            action: "登船", configuration: configuration())
        let saved = try await f.service.runConfirmedStoryGeneration(first) { _, _ in old }
        let before = ["fare": "2", "bag": #"["票"]"#]
        #expect(try await f.store.exportStoryVariables(sessionID: room.id).values == before)

        var options = StoryTavernConfiguration()
        options.generationType = .continue
        func preview() async throws -> StoryGenerationDraft {
            try await f.service.prepareStoryGeneration(session: room, expectedCount: 1,
                action: "", configuration: configuration(), tavern: options)
        }
        let cancelled = try await preview()
        await #expect(throws: CancellationError.self) {
            try await f.service.runConfirmedStoryGeneration(cancelled) { _, _ in throw CancellationError() }
        }
        let failed = try await preview()
        await #expect(throws: URLError.self) {
            try await f.service.runConfirmedStoryGeneration(failed) { _, _ in throw URLError(.timedOut) }
        }
        let retry = try await preview()
        #expect(retry.messages == failed.messages && retry.messages == cancelled.messages)
        #expect(try await f.store.storyTurns(sessionID: room.id) == [saved])
        #expect(try await f.store.exportStoryVariables(sessionID: room.id).values == before)
        let tail = #""西"} </state>下船<plot-log>{"bump":{"fare":1}}</plot-log>"#
        let joined = try await f.service.runConfirmedStoryGeneration(retry) { _, body in
            #expect(body == retry.body)
            return tail
        }
        #expect(joined.narration == old + tail)
        let reopened = try LibraryStore(root: f.managed)
        let after = ["fare": "3", "bag": #"["票"]"#, "port": "西"]
        #expect(try await reopened.exportStoryVariables(sessionID: room.id).values == after)
        let choices = try await reopened.storyReplyCandidates(sessionID: room.id, expected: joined)
        #expect(choices.map(\.narration) == [old, old + tail])
        let restored = try await f.service.selectStoryReply(0, sessionID: room.id, expected: joined)
        #expect(restored.narration == old)
        #expect(try await f.store.exportStoryVariables(sessionID: room.id).values == before)
        _ = try await f.service.selectStoryReply(1, sessionID: room.id, expected: restored)
        #expect(try await f.store.exportStoryVariables(sessionID: room.id).values == after)
    }

    // A tool can recreate a deleted variable. The reply must then see the tool value.
    @Test func replyReadsToolWriteAfterMacroRemoval() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let json = #"""
        {"prompts":[{"identifier":"main","content":"起点{{deletevar::n}}"},{"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"main","enabled":true},{"identifier":"chatHistory","enabled":true}]}]}
        """#
        let preset = try await f.store.saveStoryPreset(StoryPresetParser.parse(Data(json.utf8), fallbackName: "计数"))
        let room = try await f.service.startStory(book: nil, roleKind: .original, roleName: "旅人", premise: "",
            presetID: preset.summary.id, profile: StoryCast(isPureTavern: true).applying(to: .init()))
        try await f.store.importStoryVariables(.init(sessionID: room.id, values: ["n": "4"]))
        var options = StoryTavernConfiguration()
        options.toolModeEnabled = true
        let draft = try await f.service.prepareStoryGeneration(session: room, expectedCount: 0, action: "出发",
            configuration: configuration(), preset: preset, tavern: options)
        #expect(draft.pluginAttempt.context.removedVariables.contains("n"))
        #expect(try await f.store.exportStoryVariables(sessionID: room.id).values["n"] == "4")
        _ = try await f.service.runConfirmedStoryGeneration(draft, analysisCompletion: { _, _ in "" }) { _, _, tools in
            let setter = try #require(tools.first(where: { $0.name == "set_branch_variable" }))
            _ = try await setter.handle(Data(#"{"key":"n","value":"8"}"#.utf8))
            return #"<plot-log>{"bump":{"n":1}}</plot-log>"#
        }
        let reopened = try LibraryStore(root: f.managed)
        #expect(try await reopened.exportStoryVariables(sessionID: room.id).values["n"] == "9")
    }

    @Test func branchToolPreviewUsesAnIsolatedCopyAndCanceledActionsDoNotPublish() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await create(f)
        var options = StoryTavernConfiguration()
        options.toolModeEnabled = true
        let draft = try await f.service.prepareStoryGeneration(session: session, expectedCount: 0, action: "开门",
                                                               configuration: configuration(), tavern: options)
        let args = #"{"key":"灯","value":"亮"}"#
        let trial = try await draft.simulateTool("set_branch_variable", arguments: args)
        #expect(trial.changes == ["灯  未设置 → 亮"])
        let other = try await draft.simulateTool("get_branch_variables", arguments: "{}")
        #expect(!other.result.contains("亮") && other.changes.isEmpty)
        let book = try await draft.simulateTool("upsert_worldbook_entry", arguments: #"{"content":"旧门"}"#)
        #expect(book.changes == ["新增世界书 → 旧门"])
        await #expect(throws: StoryToolExecutionError.self) { try await draft.simulateTool("remote", arguments: "{}") }
        await #expect(throws: CancellationError.self) {
            try await f.service.runConfirmedStoryGeneration(draft, analysisCompletion: { _, _ in "" }) { _, _, tools in
                let setter = try #require(tools.first(where: { $0.name == "set_branch_variable" }))
                _ = try await setter.handle(Data(args.utf8))
                throw CancellationError()
            }
        }
        #expect(try await f.store.storyTurns(sessionID: session.id).isEmpty)
        #expect(try await f.store.exportStoryVariables(sessionID: session.id).values.isEmpty)
        #expect(try await f.store.storyWorldBookEntries(sessionID: session.id).isEmpty)
    }

    // Reopening and selecting an older reply changes its position, not the
    // total. An abandoned swipe cannot allocate a candidate or charge a visit.
    @Test func swipeAndContinuationUseTheSavedSelectionWithoutReadingAlternateText() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let json = #"""
        {"continue_prefill":true,"prompts":[
          {"identifier":"main","content":"{{lastGenerationType}} [{{lastSwipeId}}/{{currentSwipeId}}] {{incvar::visits}}"},
          {"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"main","enabled":true},{"identifier":"chatHistory","enabled":true}]}]}
        """#
        let preset = try await f.store.saveStoryPreset(StoryPresetParser.parse(Data(json.utf8), fallbackName: "候选"))
        let room = try await f.service.startStory(book: nil, roleKind: .original, roleName: "旅人", premise: "",
            presetID: preset.summary.id, profile: StoryCast(playerName: "旅人", characterName: "向导").applying(to: .init()))
        func preview(_ type: StoryGenerationType, _ turn: StoryTurn? = nil) async throws -> StoryGenerationDraft {
            var options = StoryTavernConfiguration()
            options.generationType = type
            options.illustrationMode = .off
            return try await f.service.prepareStoryGeneration(session: room, expectedCount: turn == nil ? 0 : 1,
                action: type == .continue ? "" : "问路", configuration: configuration(), preset: preset,
                tavern: options, replacingLatestTurnID: type == .swipe ? turn?.id : nil)
        }
        let first = try await preview(.normal)
        #expect(first.messages.first?.content == "normal [/] 1")
        let original = try await f.service.runConfirmedStoryGeneration(first) { _, _ in "东路" }
        let swipe = try await preview(.swipe, original)
        #expect(swipe.messages.first?.content == "swipe [1/2] 1")
        let alternate = try await f.service.runConfirmedStoryGeneration(swipe) { _, _ in "西路" }
        let selected = try await preview(.continue, alternate)
        #expect(selected.messages.first?.content == "continue [2/2] 2")
        let earlier = try await f.service.selectStoryReply(0, sessionID: room.id, expected: alternate)
        let abandoned = try await preview(.swipe, earlier)
        #expect(abandoned.messages.first?.content == "swipe [2/3] 1")
        await #expect(throws: CancellationError.self) {
            try await f.service.runConfirmedStoryGeneration(abandoned) { _, _ in throw CancellationError() }
        }
        let resumed = try await preview(.continue, earlier)
        #expect(resumed.messages.first?.content == "continue [2/1] 2")
        #expect(resumed.messages.last?.content == "东路" && !resumed.messages.contains { $0.content.contains("西路") })
        let reopened = try LibraryStore(root: f.managed)
        let choices = try await reopened.storyReplyCandidates(sessionID: room.id, expected: earlier)
        #expect(choices.map(\.narration) == ["东路", "西路"])
        #expect(try await reopened.exportStoryVariables(sessionID: room.id).values["visits"] == "1")
    }

    @Test func swipeRestoresExactValuesAndOldPreviewsNeverRegainValidity() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await create(f)
        try await f.store.importStoryVariables(.init(sessionID: session.id, values: ["gate": "closed"]))
        let lore = StoryWorldBookRecord(sessionID: session.id, content: "石门关闭。", constant: true)
        try await f.store.saveStoryWorldBookEntry(lore)
        var options = StoryTavernConfiguration()
        options.toolModeEnabled = true
        let first = try await f.service.prepareStoryGeneration(session: session, expectedCount: 0, action: "敲门",
                                                               configuration: configuration(), tavern: options)
        let before = try await f.service.runConfirmedStoryGeneration(first, analysisCompletion: { _, _ in "" }) { _, _, tools in
            let setter = try #require(tools.first(where: { $0.name == "set_branch_variable" }))
            _ = try await setter.handle(Data(#"{"key":"gate","value":"open"}"#.utf8))
            let writer = try #require(tools.first(where: { $0.name == "upsert_worldbook_entry" }))
            _ = try await writer.handle(Data(#"{"content":"新线索","keywords":["门"]}"#.utf8))
            return "门开了。"
        }
        let stale = try await f.service.prepareStoryGeneration(session: session, expectedCount: 1, action: "向前",
                                                                configuration: configuration())
        options.generationType = .regenerate
        let reroll = try await f.service.prepareStoryGeneration(session: session, expectedCount: 1, action: before.action,
            configuration: configuration(), tavern: options, replacingLatestTurnID: before.id)
        #expect(reroll.initialToolState.variables["gate"] == "closed")
        #expect(!reroll.messages.contains { $0.content.contains("新线索") || $0.content.contains("门开了。") })
        let after = try await f.service.runConfirmedStoryGeneration(reroll) { _, _ in "无人回应。" }
        #expect(try await f.store.exportStoryVariables(sessionID: session.id).values["gate"] == "closed")
        #expect(try await f.store.storyWorldBookEntries(sessionID: session.id).map(\.content) == ["石门关闭。"])
        let fresh = try LibraryStore(root: f.managed)
        let restored = try await fresh.selectStoryReply(0, sessionID: session.id, expected: after)
        #expect(restored.id != before.id && restored.narration == before.narration)
        #expect(try await fresh.exportStoryVariables(sessionID: session.id).values["gate"] == "open")
        #expect(try await fresh.storyWorldBookEntries(sessionID: session.id).contains { $0.content == "新线索" })
        await #expect(throws: StoryTurnError.self) {
            try await f.service.runConfirmedStoryGeneration(stale) { _, _ in
                Issue.record("Stale request after A-B-A should never leave the device")
                return "unexpected"
            }
        }
        _ = try await f.service.popLastStoryTurn(sessionID: session.id, expectedCount: 1)
        #expect(try await fresh.exportStoryVariables(sessionID: session.id).values == ["gate": "closed"])
        #expect(try await fresh.storyWorldBookEntries(sessionID: session.id).count == 1)
    }

    @Test func forkCopiesOnlyItsPrefixAndDoesNotDependOnParentIDs() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await create(f, pure: false)
        let key = session.id
        let first = try await f.service.writeStoryMessage("落雨。", kind: .narrator, session: session, after: nil)
        try await f.store.importStoryVariables(.init(sessionID: key, values: ["place": "渡口"]))
        StoryDivergenceStore.save(.init(alteredCauses: ["渡船未到"]), sessionID: key)
        let second = try await f.service.writeStoryMessage("过桥。", kind: .assistant, session: session, after: first)
        try await f.store.importStoryVariables(.init(sessionID: key, values: ["place": "桥头"]))
        StoryDivergenceStore.save(.init(alteredCauses: ["桥已断"]), sessionID: key)
        let branch = try await f.service.forkStory(sessionID: key, after: 1, expectedCount: 2)
        defer { StoryDivergenceStore.clear(sessionID: key); StoryDivergenceStore.clear(sessionID: branch.id) }
        let prefix = try await f.store.storyTurns(sessionID: branch.id)
        let inherited = try #require(prefix.first)
        #expect(inherited.id != first.id && inherited.messageKind == .narrator)
        #expect(try await f.store.exportStoryVariables(sessionID: branch.id).values["place"] == "渡口")
        #expect(StoryDivergenceStore.load(sessionID: branch.id).alteredCauses == ["渡船未到"])
        let chosen = try await f.service.writeStoryMessage("等船。", kind: .assistant, session: branch, after: inherited)
        let comparison = try await f.store.storyBranchComparison(sessionID: branch.id)
        #expect(comparison.forkSequence == 1 && comparison.matchingThrough == 1 && comparison.firstDifference == 2)
        #expect(comparison.parent?.turns.last == second && comparison.branch.turns.last == chosen)
        #expect(comparison.branch.uniqueDetails.contains { $0.text == "渡船未到" })
        _ = try await f.service.editStoryTurn(sessionID: branch.id, turnID: inherited.id, action: nil, narration: "起雾。")
        #expect(try await f.store.storyBranchComparison(sessionID: branch.id).firstDifference == 1)
        try await f.store.deleteStorySession(id: key)
        let detached = try await f.store.storyBranchComparison(sessionID: branch.id)
        #expect(detached.parent == nil && detached.branch.turns.last == chosen)
        #expect(try await f.store.storyTurns(sessionID: branch.id).count == 2)
    }

    @Test func copiedAlternativesBelongToTheForkAndOldTurnsCannotBeSwipedInPlace() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await f.store.importStoryChat(StoryChatJSONL.inspect(sample), title: "母线")
        let inherited = try await f.store.storyTurns(sessionID: session.id)
        let tip = try #require(inherited.last)
        let end = try await f.service.writeStoryMessage("未采用的后文", kind: .narrator, session: session, after: tip)
        await #expect(throws: StoryTurnError.self) {
            try await f.service.selectStoryReply(0, sessionID: session.id, expected: tip)
        }
        let branch = try await f.service.forkStory(sessionID: session.id, after: tip.sequence, expectedCount: end.sequence)
        try await f.store.deleteStorySession(id: session.id)
        let copied = try await f.store.storyTurns(sessionID: branch.id)
        let expected = try #require(copied.last)
        let chosen = try await f.service.selectStoryReply(0, sessionID: branch.id, expected: expected)
        #expect(chosen.narration == "举灯。" && chosen.speakerName == tip.speakerName)
        let data = try await f.store.exportStoryChat(sessionID: branch.id)
        let material = try StoryChatJSONL.inspect(data)
        #expect(material.alternateCount == 1 && material.messageCount == 7)
        #expect(!String(decoding: data, as: UTF8.self).contains("未采用的后文"))
    }

    @Test func contextTrimsCompleteOldTurnsAndKeepsTraceOutOfTransport() throws {
        let historical = [
            StoryModelMessage(role: "user", content: "先去渡口").attributed(.turn(1)),
            StoryModelMessage(role: "assistant", content: "有船").attributed(.turn(1)),
            StoryModelMessage(role: "assistant", content: "不可删除").attributed(.turn(2)),
            StoryModelMessage(role: "user", content: "继续").attributed(.currentInput)
        ]
        var messages = historical
        let cost = messages.map(StoryContextBudget.cost).reduce(0, +)
        let removed = StoryContextBudget.trim(&messages, limit: cost, reserved: 1, tools: 1, protected: [2])
        #expect(removed == [1] && messages.count == 2)
        var preserved = messages
        #expect(StoryContextBudget.trim(&preserved, limit: 1, reserved: 0, tools: 0, protected: [2]).isEmpty)
        let report = StoryContextBudget.report(preserved, limit: 1, reserved: 2, tools: 1, omissions: removed)
        #expect(report.exceedsEstimate && report.estimatedInput == report.messageTokens.reduce(1, +))
        let original = StoryModelMessage(role: "system", content: "X").attributed(.preset("entry", "本地标签"))
        let merged = StoryModelMessage.mergeAdjacentSystemMessages([original, original.attributed(.character)])
        #expect(merged.first?.sources.last == .character)
        let data = try JSONEncoder().encode(merged)
        #expect(!String(decoding: data, as: UTF8.self).contains("本地标签"))
    }

    @Test func pureAndEnhancedDoNotShareNarratorOrSpoilOffstagePlans() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let pure = try await create(f)
        let enhanced = try await create(f, pure: false)
        let plan = StoryOffstageThread(actorName: "伞匠", goal: "取回铜铃", progress: "走到桥边", revealThrough: "茶客闲聊")
        let retired = StoryOffstageThread(actorName: "旧友", goal: "遗忘的目标", resolved: true)
        let profile = StoryDivergenceProfile(level: 12, alteredCauses: ["枝上旧铃已失"], offstageThreads: [plan, retired])
        let body = try JSONEncoder().encode(profile)
        #expect(try JSONDecoder().decode(StoryDivergenceProfile.self, from: body) == profile)
        let legacy = Data(#"{"level":3,"alteredCauses":[],"pendingCanonEvents":[]}"#.utf8)
        #expect(try JSONDecoder().decode(StoryDivergenceProfile.self, from: legacy).offstageThreads.isEmpty)
        var options = StoryTavernConfiguration()
        options.divergenceProfile = profile
        let a = try await f.service.prepareStoryGeneration(session: pure, expectedCount: 0, action: "去桥边",
                                                           configuration: configuration(), tavern: options)
        let b = try await f.service.prepareStoryGeneration(session: enhanced, expectedCount: 0, action: "去桥边",
                                                           configuration: configuration(), tavern: options)
        #expect(!a.messages.contains { $0.content.contains("取回铜铃") || $0.content.contains(StorySceneBrief.writerInstruction) })
        #expect(b.messages.contains { $0.content.contains("取回铜铃") && $0.content.contains("茶客闲聊") })
        #expect(!b.messages.contains { $0.content.contains("遗忘的目标") })
    }

    @Test func requestSpeakerOnlyIsExplicitAndDoesNotFabricateAUserLine() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await create(f)
        let user = try await f.service.writeStoryMessage("谁在门外？", kind: .user, session: session, after: nil)
        await #expect(throws: StoryTurnError.self) {
            try await f.service.prepareStoryGeneration(session: session, expectedCount: 1, action: "", configuration: configuration())
        }
        var options = StoryTavernConfiguration()
        options.requestSpeakerOnly = true
        let draft = try await f.service.prepareStoryGeneration(session: session, expectedCount: 1, action: "",
                                                                configuration: configuration(), tavern: options)
        let next = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "我。" }
        #expect(next.userText == nil && next.speakerName == "守门人" && next.narration == "我。")
        #expect(try await f.store.storyTurns(sessionID: session.id) == [user, next])
    }

    @Test func originalQuickReplyIsReviewedAtomicallyAndNeverRunsJustByImport() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await create(f)
        let bytes = Data(#"""
        {"name":"门外","qrList":[{"id":3,"isHidden":true,"label":"出示凭证","executeOnUser":true,"offersEventPreviews":true,
        "message":"/getvar score | /if left={{pipe}} rule=gt right=1 else={: /setinput 再等等 :} {: /incvar score | /send 我有信 | /sendas name=信使 信在这里 | /trigger :}"}]}
        """#.utf8)
        var action = try #require(StoryQuickAction.importSillyTavernQuickRepliesJSON(bytes).first)
        #expect(!action.isVisible && action.offersEventPreviews == nil)
        #expect(action.quickReply?.events == [.user])
        let persisted = try JSONDecoder().decode(StoryQuickAction.self, from: JSONEncoder().encode(action))
        #expect(persisted == action)
        await #expect(throws: StoryGenerationError.self) {
            try await f.service.previewQuickReply(persisted, session: session, turns: [], input: "", event: .user)
        }
        try await f.store.importStoryVariables(.init(sessionID: session.id, values: ["score": "2"]))
        action.offersEventPreviews = true
        action.autoApplyLocalVariables = true
        let review = try await f.service.previewQuickReply(action, session: session, turns: [], input: "未发送", event: .user)
        #expect(review.plan.requestReply && review.plan.messages.count == 2)
        #expect(!review.permitsAutomaticLocalWrite && review.plan.updates["score"] == "3")
        #expect(try await f.store.storyTurns(sessionID: session.id).isEmpty)
        #expect(try await f.store.exportStoryVariables(sessionID: session.id).values["score"] == "2")
        let saved = try await f.service.applyQuickReply(review)
        #expect(saved.map(\.messageKind) == [.user, .assistant] && saved.last?.speakerName == "信使")
        #expect(try await f.store.exportStoryVariables(sessionID: session.id).values["score"] == "3")
        await #expect(throws: StoryTurnError.self) { try await f.service.applyQuickReply(review) }
        #expect(try await f.store.storyTurns(sessionID: session.id) == saved)
    }

    @Test func quickReplyUnknownTailAndStaleVariableNeverPublishAPartialPlan() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await create(f)
        let bytes = Data(#"""
        {"qrList":[{"label":"坏命令","message":"/setvar key=k 1 | /unknown"},
                   {"label":"计数","message":"/incvar k","executeOnAi":true}]}
        """#.utf8)
        let actions = try StoryQuickAction.importSillyTavernQuickRepliesJSON(bytes)
        let bad = try await f.service.previewQuickReply(actions[0], session: session, turns: [], input: "保留")
        #expect(bad.plan.updates.isEmpty && bad.plan.unsupported == "/unknown")
        await #expect(throws: StoryGenerationError.self) { try await f.service.applyQuickReply(bad) }
        var local = actions[1]
        local.offersEventPreviews = true
        local.autoApplyLocalVariables = true
        let accepted = try await f.service.previewQuickReply(local, session: session, turns: [], input: "", event: .assistant)
        #expect(accepted.permitsAutomaticLocalWrite)
        _ = try await f.store.updateStoryVariables(sessionID: session.id) { $0["k"] = "8" }
        await #expect(throws: StoryTurnError.self) { try await f.service.applyQuickReply(accepted) }
        enum RejectedPath: Error { case invalidIndex }
        await #expect(throws: RejectedPath.self) {
            _ = try await f.store.updateStoryVariables(sessionID: session.id) { values in
                values.removeValue(forKey: "k")
                throw RejectedPath.invalidIndex
            }
        }
        #expect(try await f.store.exportStoryVariables(sessionID: session.id).values == ["k": "8"])
    }

    @Test func scriptWorldBookPatchIsAtomicAgainstCollisionsAndConcurrentEdits() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let first = try await create(f)
        let second = try await create(f)
        let global = StoryWorldBookRecord(content: "全局")
        let local = StoryWorldBookRecord(sessionID: first.id, content: "旧信")
        let sibling = StoryWorldBookRecord(sessionID: second.id, content: "别局")
        for item in [global, local, sibling] { try await f.store.saveStoryWorldBookEntry(item) }
        let newRow = StoryWorldBookRecord(sessionID: first.id, content: "新信")
        for id in [global.id, sibling.id, local.id] {
            let collision = StoryWorldBookRecord(id: id, sessionID: first.id, content: "覆盖")
            await #expect(throws: StoryTurnError.self) {
                try await f.store.saveTavernWorldBookChanges([newRow, collision], originals: [], sessionID: first.id)
            }
        }
        #expect(try await f.store.storyWorldBookEntries(sessionID: first.id) == [global, local])
        var edited = local
        edited.content = "用户改过"
        try await f.store.saveStoryWorldBookEntry(edited)
        await #expect(throws: StoryTurnError.self) {
            try await f.store.saveTavernWorldBookChanges([newRow], originals: [local], sessionID: first.id)
        }
        #expect(try await f.store.storyWorldBookEntries(sessionID: first.id) == [global, edited])
        try await f.store.saveTavernWorldBookChanges([local, newRow], originals: [edited], sessionID: first.id)
        #expect(try await f.store.storyWorldBookEntries(sessionID: first.id) == [global, local, newRow])
        #expect(try await f.store.storyWorldBookEntries(sessionID: second.id) == [global, sibling])
    }

    @Test func unindexedOrEditedSwipePreservesEverySiblingAndOpaqueInfo() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let chat = """
        {"name":"甲","mes":"乙","swipes":["甲","乙"],"swipe_info":[null,{"opaque":7},"tail"]}
        {"name":"乙","mes":"丙","swipe_id":7,"swipes":["甲","乙"],"swipe_info":["opaque",null]}
        {"name":"甲","mes":"丁","swipe_id":1,"swipes":["甲","乙"]}
        """
        let source = try StoryChatJSONL.inspect(Data(chat.utf8))
        #expect(source.messages.map(\.selected) == [1, 2, 2])
        #expect(source.messages.map(\.swipes) == [["甲","乙"], ["甲","乙","丙"], ["甲","乙","丁"]])
        let record = try await f.store.importStoryChat(source, title: "标记错位")
        let exported = try await f.store.exportStoryChat(sessionID: record.id)
        let copy = try StoryChatJSONL.inspect(exported)
        #expect(copy.messages.map(\.selected) == [1, 2, 2])
        #expect(copy.messages.map(\.swipes) == source.messages.map(\.swipes))
        let raw = try copy.messages[0].info.map { try JSONSerialization.jsonObject(with: $0, options: [.fragmentsAllowed]) }
        #expect(raw.count == 3 && raw.first is NSNull && raw.last as? String == "tail")
        #expect((raw[1] as? [String: Any])?["opaque"] as? Int == 7)
    }

    @Test func rerollingImportedChatDoesNotDonateGeneratedValuesToUnvisitedSiblings() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await f.store.importStoryChat(StoryChatJSONL.inspect(sample), title: "恢复")
        let active = try #require(try await f.store.storyTurns(sessionID: room.id).last)
        let initial = try await f.store.exportStoryVariables(sessionID: room.id).values
        var options = StoryTavernConfiguration()
        options.generationType = .regenerate
        options.toolModeEnabled = true
        let draft = try await f.service.prepareStoryGeneration(session: room, expectedCount: active.sequence, action: active.action,
            configuration: configuration(), tavern: options, replacingLatestTurnID: active.id)
        #expect(draft.initialToolState.variables["amount"] == "3")
        let generated = try await f.service.runConfirmedStoryGeneration(draft, analysisCompletion: { _, _ in "" }) { _, _, tools in
            let setter = try #require(tools.first { $0.name == "set_branch_variable" })
            _ = try await setter.handle(Data(#"{"key":"amount","value":"7"}"#.utf8))
            return "第三个回答。"
        }
        let other = try await f.service.selectStoryReply(0, sessionID: room.id, expected: generated)
        #expect(try await f.store.exportStoryVariables(sessionID: room.id).values == initial)
        let reopened = try LibraryStore(root: f.managed)
        let again = try await reopened.selectStoryReply(2, sessionID: room.id, expected: other)
        #expect(again.narration == generated.narration)
        #expect(try await reopened.exportStoryVariables(sessionID: room.id).values["amount"] == "7")
        _ = try await reopened.popLastStoryTurn(sessionID: room.id, expectedCount: again.sequence)
        #expect(try await reopened.exportStoryVariables(sessionID: room.id).values == initial)
    }

    @Test func offlineContinuationKeepsHiddenNotesOutOfLaterPreviews() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await create(f)
        let user = try await f.service.writeStoryMessage("旧暗号", kind: .user, session: room, after: nil)
        let revised = try await f.service.editStoryTurn(sessionID: room.id, turnID: user.id, action: "新暗号", narration: nil)
        _ = try await f.service.writeStoryMessage("隐藏暗号", kind: .system, session: room, after: revised)
        let next = try await f.store.playStoryTurn(sessionID: room.id, expectedCount: 2, action: "推门")
        #expect(!next.narration.contains("隐藏暗号") && !next.narration.contains("旧暗号"))
        #expect(next.narration.contains("新暗号"))
        let draft = try await f.service.prepareStoryGeneration(session: room, expectedCount: 3, action: "跟上", configuration: configuration())
        #expect(!String(decoding: draft.body, as: UTF8.self).contains("隐藏暗号"))
    }

    @Test func stageSummaryCannotPublishIfAnEarlierLineChangedDuringCompletion() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await create(f, pure: false)
        let store = f.store
        let first = try await f.service.writeStoryMessage("旧线索", kind: .user, session: room, after: nil)
        let last = try await f.service.writeStoryMessage("答复", kind: .assistant, session: room, after: first)
        await #expect(throws: StoryTurnError.self) {
            try await StoryBranchAnalysis.run(turn: last, interval: 2, sessionID: room.id, store: store,
                customPromptTemplate: nil, configuration: configuration()) { _, _ in
                _ = try await store.editStoryTurn(sessionID: room.id, turnID: first.id, action: "新线索", narration: nil)
                return #"{"summary":"过时","entries":[{"content":"过时"}],"continuityFacts":[{"subject":"甲","detail":"过时"}]}"#
            }
        }
        #expect(try await store.savedStorySummaries(sessionID: room.id).isEmpty)
        #expect(try await store.storyWorldBookEntries(sessionID: room.id).isEmpty)
        #expect(StoryContinuityLedgerStore.load(sessionID: room.id).isEmpty)
    }

    @Test func reorderSeparatesSidesKeepsChoicesAndExcludesOnlyTheSelectedMessage() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let source = try StoryChatJSONL.inspect(sample)
        let room = try await f.store.importStoryChat(source, title: "收信")
        let before = try await f.store.storyTurns(sessionID: room.id)
        var plan = try await f.service.storyTranscriptPlan(for: room)
        #expect(plan.lines.count == 7 && !plan.hasChanges)
        let user = plan.lines.remove(at: 5)
        plan.lines.insert(user, at: 1)
        plan.lines[1].excluded = true
        #expect(plan.prefix == 1 && plan.excludedCount == 2)
        let branch = try await f.service.forkStory(reordering: plan)
        let rows = try await f.store.storyTurns(sessionID: branch.id)
        let tip = try #require(rows.last)
        #expect(branch.forkSequence == 1 && rows.count == 7)
        #expect(rows[1].isSystem && rows[1].userText == "请开门。")
        #expect(tip.messageKind == .assistant && tip.userText == nil && tip.speakerName == "送信人")
        #expect(try await f.store.storyReplyCandidates(sessionID: branch.id, expected: tip).count == 2)
        let switched = try await f.service.selectStoryReply(0, sessionID: branch.id, expected: tip)
        #expect(switched.narration == "举灯。" && switched.userText == nil)
        let draft = try await f.service.prepareStoryGeneration(session: branch, expectedCount: 7, action: "接过",
                                                                configuration: configuration())
        #expect(!draft.messages.contains { $0.content.contains("请开门。") || $0.content.contains("PRIVATE_MARKER") })
        let exported = try await f.store.exportStoryChat(sessionID: branch.id)
        let copy = try StoryChatJSONL.inspect(exported)
        #expect(copy.messages[1].kind == .user && copy.messages[1].hidden)
        #expect(copy.messages.last?.selected == 0)
        #expect(try await f.store.storyTurns(sessionID: room.id) == before)
    }

    @Test func staleOrDuplicatedTranscriptCannotLeaveAPartialBranch() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await create(f)
        let turn = try await f.service.writeStoryMessage("开门", kind: .user, session: room, after: nil)
        var duplicate = try await f.service.storyTranscriptPlan(for: room)
        let extra = try #require(duplicate.lines.first)
        duplicate.lines.append(extra)
        await #expect(throws: StoryTurnError.self) { try await f.service.forkStory(reordering: duplicate) }
        var removed = try await f.service.storyTranscriptPlan(for: room)
        removed.lines.removeAll()
        _ = try await f.service.editStoryTurn(sessionID: room.id, turnID: turn.id, action: "关门", narration: nil)
        await #expect(throws: StoryTurnError.self) { try await f.service.forkStory(reordering: removed) }
        #expect(try await f.store.storySessions().count == 1)
        #expect(try await f.store.storyTurns(sessionID: room.id).first?.action == "关门")
    }

    @Test func editingEarlierTextInvalidatesLaterSummariesInLiveAndArchivedChoicesOnly() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await create(f, pure: false)
        let id = session.id
        defer {
            StoryContinuityLedgerStore.clear(sessionID: id)
            StoryCharacterVisualStore.clear(sessionID: id)
        }
        let first = try await f.service.writeStoryMessage("旧地点", kind: .user, session: session, after: nil)
        let prior = StoryWorldBookRecord(sessionID: id, content: "原来文字", constant: true)
        try await f.store.saveStoryWorldBookEntry(prior)
        let second = try await f.service.writeStoryMessage("查看门牌", kind: .assistant, session: session, after: first)
        let response = """
        {"summary":"旧地点摘要","entries":[{"id":"\(prior.id)","content":"旧地点自动更新"},{"content":"自动新增"}],
         "continuityFacts":[{"kind":"event","subject":"甲","detail":"自动事实"}],
         "stateAnchor":{"currentLocation":"旧地点"},
         "visualUpdates":[{"name":"旧同伴","appearance":"blue coat"}]}
        """
        _ = try await StoryBranchAnalysis.run(turn: second, interval: 2, sessionID: id, store: f.store,
            customPromptTemplate: nil, configuration: configuration()) { _, _ in response }
        #expect(try await f.store.storyWorldBookEntries(sessionID: id).count == 2)
        _ = StoryContinuityLedgerStore.upsert(.init(kind: .characterBelief, subject: "乙", detail: "用户锁定",
                                                   turnSequence: 2, effectiveTurnIndex: 2), sessionID: id)
        _ = StoryContinuityLedgerStore.applyManualStateAnchorEdit(sessionID: id, effectiveTurnIndex: 2, currentTime: "子时")
        var options = StoryTavernConfiguration()
        options.generationType = .regenerate
        let draft = try await f.service.prepareStoryGeneration(session: session, expectedCount: 2, action: "",
            configuration: configuration(), tavern: options, replacingLatestTurnID: second.id)
        let alternate = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "第二个回答" }
        _ = try await f.service.editStoryTurn(sessionID: id, turnID: first.id, action: "新地点", narration: nil)
        let original = try await f.service.selectStoryReply(0, sessionID: id, expected: alternate)
        let fresh = try LibraryStore(root: f.managed)
        #expect(original.narration == second.narration)
        #expect(try await fresh.savedStorySummaries(sessionID: id).isEmpty)
        #expect(try await fresh.storyWorldBookEntries(sessionID: id) == [prior])
        #expect(StoryContinuityLedgerStore.load(sessionID: id).map(\.detail) == ["用户锁定"])
        let anchor = StoryContinuityLedgerStore.loadStateAnchor(sessionID: id)
        #expect(anchor.currentLocation.isEmpty && anchor.currentTime == "子时")
        #expect(StoryCharacterVisualStore.load(sessionID: id).isEmpty)
    }

    @Test func continuationCarriesForwardOnlyStillUniqueClipsAndLocalTimers() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await create(f, pure: false)
        var entry = StoryWorldBookRecord(sessionID: room.id, content: "青鸟", constant: true)
        var triggers = StoryWorldBook.Triggers()
        triggers.sticky = 5
        entry.triggers = triggers
        try await f.store.saveStoryWorldBookEntry(entry)
        let draft = try await f.service.prepareStoryGeneration(session: room, expectedCount: 0, action: "北行",
                                                               configuration: configuration())
        let sentence = "阿瓷把蓝绳系在窗上。"
        let response = sentence + StoryMemoryProtocol.marker + "[]" + StoryRecallClips.marker +
            #"[{"entity":"阿瓷","quote":"阿瓷把蓝绳系在窗上。"}]"#
        let first = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in response }
        #expect(first.narration == sentence && first.sequence == 1)
        #expect(try await f.store.canIllustrate(sessionID: room.id, expected: first) == false)
        var options = StoryTavernConfiguration()
        options.generationType = .continue
        let next = try await f.service.prepareStoryGeneration(session: room, expectedCount: 1, action: "",
            configuration: configuration(), tavern: options)
        let continued = try await f.service.runConfirmedStoryGeneration(next) { _, _ in "雨停了。" }
        #expect(try await f.store.canIllustrate(sessionID: room.id, expected: continued) == false)
        let current = try await f.store.storyTavernConfiguration(for: room.id, request: .init())
        #expect(current.worldBook.lastActivation[entry.id] == 1)
        let third = try await f.service.prepareStoryGeneration(session: room, expectedCount: 1, action: "",
            configuration: configuration(), tavern: options)
        let duplicated = try await f.service.runConfirmedStoryGeneration(third) { _, _ in sentence }
        #expect(try await f.store.canIllustrate(sessionID: room.id, expected: duplicated))
        let restored = try await f.service.selectStoryReply(0, sessionID: room.id, expected: duplicated)
        #expect(try await f.store.canIllustrate(sessionID: room.id, expected: restored) == false)
    }

    @Test func localRegexReplacementIsReviewedAndTiesRemainOrderedAcrossForks() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await create(f)
        let local = StoryRegexRecord(sessionID: room.id, name: "第一步", pattern: "A", replacement: "B", stage: .display)
        let global = StoryRegexRecord(name: "第二步", pattern: "B", replacement: "C", stage: .display)
        try await f.store.saveStoryRegexRule(local)
        try await f.store.saveStoryRegexRule(global)
        let turn = try await f.service.writeStoryMessage("A", kind: .assistant, session: room, after: nil)
        let fresh = StoryRegexRecord(sessionID: room.id, name: "新规则", pattern: "A", replacement: "D", stage: .display)
        let conflict = StoryRegexRecord(id: global.id, sessionID: room.id, name: "错误", pattern: "A", replacement: "E", stage: .display)
        for invalid in [[local, local], [conflict], [global]] {
            await #expect(throws: StoryTurnError.self) {
                try await f.store.replaceTavernRegexes(invalid, originals: [local], sessionID: room.id)
            }
        }
        try await f.store.replaceTavernRegexes([fresh], originals: [local], sessionID: room.id)
        await #expect(throws: StoryTurnError.self) {
            try await f.store.replaceTavernRegexes([], originals: [local], sessionID: room.id)
        }
        #expect(try await f.store.storyRegexRules(sessionID: room.id) == [fresh, global])
        #expect(try await f.store.storyRegexRules() == [global])
        let child = try await f.service.forkStory(sessionID: room.id, after: 0, expectedCount: turn.sequence)
        _ = try await f.service.popLastStoryTurn(sessionID: room.id, expectedCount: 1)
        let reopened = try LibraryStore(root: f.managed)
        for key in [room.id, child.id] {
            let rules = try await reopened.storyRegexRules(sessionID: key)
            #expect(rules.map(\.name) == [local.name, global.name])
            let pipeline = try await reopened.storyTavernConfiguration(for: key, request: .init()).regex
            #expect(pipeline.displayText("A") == "C")
        }
    }

    @Test func taskArchiveAndTimerRestorationUseTheChildsLocalNamespace() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await create(f)
        let suffix = "global:4:task:灯"
        var row = StoryWorldBookRecord(id: "xb:\(room.id.uuidString):" + suffix, sessionID: room.id,
                                       content: "已点灯", constant: true)
        var options = StoryWorldBook.Triggers()
        options.sticky = 3
        row.triggers = options
        try await f.store.saveStoryWorldBookEntry(row)
        let draft = try await f.service.prepareStoryGeneration(session: room, expectedCount: 0, action: "入夜",
                                                               configuration: configuration())
        let first = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "光落在水面。" }
        _ = try await f.service.writeStoryMessage("夜半。", kind: .narrator, session: room, after: first)
        try await f.store.deleteStoryWorldBookEntry(id: row.id)
        let child = try await f.service.forkStory(sessionID: room.id, after: 1, expectedCount: 2)
        let archiveID = "xb:\(child.id.uuidString):" + suffix
        let restored = try await f.store.storyWorldBookEntries(sessionID: child.id)
        #expect(restored.map(\.id) == [archiveID])
        let childConfig = try await f.store.storyTavernConfiguration(for: child.id, request: .init())
        #expect(childConfig.worldBook.lastActivation == [archiveID: 1])
        #expect(try await f.store.storyWorldBookEntries(sessionID: room.id).isEmpty)
    }

    @Test func embeddingAddressIsDerivedOnlyFromTheChosenCompatibleProtocol() throws {
        var config = try configuration()
        let chat = try RemoteStoryEmbedding(.currentEndpoint(model: "fixture"), chat: config)
        #expect(chat.target.absoluteString == "https://example.invalid/v1/embeddings")
        let address = try #require(URL(string: "https://example.invalid/v1/completions"))
        config = .init(endpoint: address, model: "text")
        config.runtime.protocolSettings = .init(kind: .text)
        let text = try RemoteStoryEmbedding(.currentEndpoint(model: "fixture"), chat: config)
        #expect(text.target == chat.target)
        config.runtime.protocolSettings = .init(kind: .gemini)
        #expect(throws: StoryModelVaultError.self) { try RemoteStoryEmbedding(.currentEndpoint(model: "fixture"), chat: config) }
    }

    @Test func nonIdempotentSourceRuleRunsOnlyOnNewTextNotHistoryOrReplayedUserLine() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await create(f)
        let source = StoryRegexRule(name: "一次", pattern: "/A/g", replacement: "AA", enabled: true, stages: [.source], placement: [1, 2])
        var options = StoryTavernConfiguration()
        options.regex = StoryRegexPipeline().addingPresetRules([source])
        let first = try await f.service.prepareStoryGeneration(session: session, expectedCount: 0, action: "A",
                                                               configuration: configuration(), tavern: options)
        #expect(first.messages.last?.content == "AA")
        let saved = try await f.service.runConfirmedStoryGeneration(first) { _, _ in "A" }
        #expect(saved.action == "AA" && saved.narration == "AA")
        let next = try await f.service.prepareStoryGeneration(session: session, expectedCount: 1, action: "B",
                                                              configuration: configuration(), tavern: options)
        #expect(next.messages.filter { $0.turnSequence == 1 }.map(\.content) == ["AA", "AA"])
        options.generationType = .swipe
        let replay = try await f.service.prepareStoryGeneration(session: session, expectedCount: 1, action: saved.action,
            configuration: configuration(), tavern: options, replacingLatestTurnID: saved.id)
        #expect(replay.messages.last?.content == "AA")
        let updated = try await f.service.runConfirmedStoryGeneration(replay) { _, _ in "A" }
        #expect(updated.action == "AA" && updated.narration == "AA")
    }

    @Test func hiddenLinesDoNotConsumeTheRecentWindowOrWorldBookDepth() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await create(f)
        let first = try await f.service.writeStoryMessage("旧留言", kind: .user, session: session, after: nil)
        let second = try await f.service.writeStoryMessage("铜铃", kind: .assistant, session: session, after: first)
        let hidden = try await f.service.writeStoryMessage("PRIVATE", kind: .system, session: session, after: second)
        let turns = [first, second, hidden]
        var config = try configuration()
        config.runtime.contextTurnLimit = 1
        #expect(config.runtime.recentStart(in: turns) == 2)
        var options = StoryTavernConfiguration()
        options.worldBook = .init(entries: [.init("桥上挂着风铃", keywords: ["铜铃"]),
                                            .init("不应触发", keywords: ["PRIVATE"])], scanDepth: 1)
        let draft = try await f.service.prepareStoryGeneration(session: session, expectedCount: 3, action: "听",
                                                                configuration: config, tavern: options)
        #expect(draft.contextReport.omittedSequences == [1])
        #expect(draft.contextReport.firstIncludedMessageID == 1)
        #expect(draft.messages.contains { $0.content.contains("桥上挂着风铃") })
        #expect(draft.messages.contains { $0.turnSequence == 2 && $0.content.contains("铜铃") })
        #expect(!draft.messages.contains { $0.content.contains("PRIVATE") || $0.content.contains("不应触发") })
        let turn = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "风停了" }
        #expect(turn.envelope?.lastInContextMessageID == 1)
        let data = try await f.store.exportStoryChat(sessionID: session.id)
        let header = try StoryChatJSONL.object(StoryChatJSONL.inspect(data).header)
        let meta = try #require(header["chat_metadata"] as? [String: Any])
        #expect(meta["lastInContextMessageId"] as? Int == 1)
    }

    @Test func greetingIsBrowserMessageZeroButNeverAnExtraDatabaseTurn() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        var room = try await create(f)
        room.customOpening = "欢迎。"
        let note = StoryTurn(id: UUID(), sequence: 1, action: "", narration: "hidden", envelope: .init(kind: .system))
        let turn = StoryTurn(id: UUID(), sequence: 2, action: "你好", narration: "请进")
        let chat = StoryTavernChatProjection.includingOpening([note,turn], session: room)
        #expect(StoryTavernChatProjection.includingOpening(chat, session: room) == chat)
        #expect(chat.first?.sequence == 0 && chat.first?.speakerName == room.openingSpeakerName)
        #expect(StoryTavernChatProjection.messageID(for: turn.id, in: chat, isUser: true) == 1)
        #expect(StoryTavernChatProjection.lastMessageID(in: chat) == 2)
        let body = Data(#"{"qrList":[{"label":"层号","message":"/setinput {{lastMessageId}}"}]}"#.utf8)
        let quick = try #require(StoryQuickAction.importSillyTavernQuickRepliesJSON(body).first)
        let plan = try StoryQuickReplyProgram.preview(quick, session: room, turns: [note,turn], draft: "", variables: [:], globals: [:])
        #expect(plan.draft == "2")
        #expect(try await f.store.storyTurns(sessionID: room.id).isEmpty)
    }

    // An attachment and an empty player line still take up their own floors.
    // A private note must affect neither the visible IDs nor the previous context boundary.
    @Test func attachmentFloorsAgreeAcrossReopenQuickReplyInlinePageAndNextRequest() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let file = try StoryChatJSONL.inspect(Data(#"""
        {"user_name":"旅人","character_name":"舟","chat_metadata":{"lastInContextMessageId":2}}
        {"name":"舟","mes":"","extra":{"image":"light.png","token":"private-key"}}
        {"name":"舟","mes":"hidden-middle","is_system":true}
        {"name":"旅人","is_user":true,"mes":"   ","variables":[{"step":8}]}
        {"name":"舟","mes":"靠岸"}
        {"name":"舟","mes":"hidden-tail","is_system":true}
        """#.utf8))
        let room = try await f.store.importStoryChat(file, title: "灯")
        let reopened = try LibraryStore(root: f.managed)
        let turns = try await reopened.storyTurns(sessionID: room.id)
        try #require(turns.count == 4)
        let chat = StoryTavernChatProjection.heardIncludingOpening(turns, session: room)
        let projection = StoryTavernChatProjection(turns: chat, name1: room.playerName, name2: room.characterName)
        let context = projection.preparedContext()
        let json = context.contextJSON(sequence: turns[2].sequence)
        let page = try StoryChatJSONL.object(Data(json.utf8))
        let rows = try #require(page["chat"] as? [[String: Any]])
        #expect(page["current"] as? Int == 2)
        #expect(rows.compactMap { $0["message_id"] as? Int } == [0, 1, 2])
        #expect(rows.compactMap { $0["mes"] as? String } == ["", "   ", "靠岸"])
        #expect(!json.contains("hidden-") && !json.contains("private-key"))
        try #require(rows.count == 3)
        #expect((rows[0]["extra"] as? [String: Any])?["image"] as? String == "light.png")
        #expect((rows[1]["data"] as? [String: Any])?["step"] as? Int == 8)
        #expect(StoryTavernChatProjection.messageID(for: turns[0].id, in: chat, isUser: true) == nil)
        #expect(StoryTavernChatProjection.messageID(for: turns[1].id, in: chat, isUser: false) == nil)
        #expect(StoryTavernChatProjection.messageID(for: turns[2].id, in: chat, isUser: true) == 1)
        #expect(StoryTavernChatProjection.messageID(for: turns[2].id, in: chat, isUser: false) == 2)
        let command = Data(#"{"qrList":[{"label":"定位","message":"/setinput {{lastMessageId}}"}]}"#.utf8)
        let quick = try #require(StoryQuickAction.importSillyTavernQuickRepliesJSON(command).first)
        let plan = try StoryQuickReplyProgram.preview(quick, session: room, turns: turns, draft: "", variables: [:], globals: [:])
        #expect(plan.draft == "2")
        let preset = try StoryPresetParser.parse(Data(#"""
        {"prompts":[{"identifier":"ids","content":"floor={{lastMessageId}};first={{firstIncludedMessageId}}"},
          {"identifier":"chatHistory","marker":true}],"prompt_order":[{"character_id":100001,
          "order":[{"identifier":"ids","enabled":true},{"identifier":"chatHistory","enabled":true}]}]}
        """#.utf8), fallbackName: "层号")
        let draft = try StoryGenerationBuilder.prepare(session: room, turns: turns, preset: preset, action: "上岸",
                                                       configuration: configuration(), tavern: .init())
        let body = try StoryChatJSONL.object(draft.body)
        let sent = try #require(body["messages"] as? [[String: Any]]).compactMap { $0["content"] as? String }
        #expect(sent.contains("floor=3;first=1") && sent.contains("靠岸") && sent.last == "上岸")
        #expect(!sent.joined().contains("hidden-"))
        let saved = try await reopened.exportStoryChat(sessionID: room.id)
        let original = try StoryChatJSONL.inspect(saved)
        #expect(original.messages.map(\.text) == file.messages.map(\.text))
        #expect(original.messages.map(\.hidden) == file.messages.map(\.hidden))
    }

    // The editor must allow correcting either side of an imported pair without
    // requiring the player to invent a caption for the opposite attachment.
    @Test func editingOneSidePreservesTheOtherBlankSideAndItsAttachmentOnReopen() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let source = try StoryChatJSONL.inspect(Data(#"""
        {"user_name":"旅人","character_name":"舟"}
        {"name":"旅人","is_user":true,"mes":"   ","extra":{"image":"map.png"},"variables":[{"step":8}]}
        {"name":"舟","mes":"靠岸"}
        {"name":"旅人","is_user":true,"mes":"上岸"}
        {"name":"舟","mes":"","extra":{"image":"boat.png"},"variables":[{"wait":1}]}
        """#.utf8))
        let room = try await f.store.importStoryChat(source, title: "渡口")
        let before = try await f.store.storyTurns(sessionID: room.id)
        try #require(before.count == 2)
        #expect(StoryTurn.acceptsMessageText("   ", replacing: before[0].userText))
        #expect(StoryTurn.acceptsMessageText("", replacing: before[1].assistantText))
        #expect(!StoryTurn.acceptsMessageText(" ", replacing: before[0].userText))
        #expect(!StoryTurn.acceptsMessageText("", replacing: before[0].assistantText))
        #expect(!StoryTurn.acceptsMessageText("\n", replacing: nil))
        let first = try await f.service.editStoryTurn(sessionID: room.id, turnID: before[0].id,
                                                       action: nil, narration: "靠岸了", expected: before[0])
        let second = try await f.service.editStoryTurn(sessionID: room.id, turnID: before[1].id,
                                                        action: "上岸看看", narration: nil, expected: before[1])
        await #expect(throws: StoryTurnError.staleCount) {
            try await f.service.editStoryTurn(sessionID: room.id, turnID: before[0].id,
                                              action: nil, narration: "迟到的修改", expected: before[0])
        }
        await #expect(throws: StoryTurnError.invalidAction) {
            try await f.service.editStoryTurn(sessionID: room.id, turnID: second.id,
                                              action: " ", narration: nil, expected: second)
        }
        let reopened = try LibraryStore(root: f.managed)
        let turns = try await reopened.storyTurns(sessionID: room.id)
        #expect(turns == [first, second])
        #expect(first.messageVariables(isUser: true)["step"] as? Int == 8)
        #expect(second.messageVariables(isUser: false)["wait"] as? Int == 1)
        let rows = try StoryChatJSONL.inspect(try await reopened.exportStoryChat(sessionID: room.id)).messages
        #expect(rows.map(\.text) == ["   ", "靠岸了", "上岸看看", ""])
        let player = try StoryChatJSONL.object(rows.first?.bytes)
        let reply = try StoryChatJSONL.object(rows.last?.bytes)
        #expect((player["extra"] as? [String: Any])?["image"] as? String == "map.png")
        #expect((reply["extra"] as? [String: Any])?["image"] as? String == "boat.png")
    }

    @Test func pluginOwnedMacroShadowsWithoutOverwritingTheUserVariableOnReopen() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await create(f)
        let key = "sample.copperKey"
        _ = try await f.store.updateStoryVariables(sessionID: room.id) { $0[key] = "manual" }
        var options = StoryTavernConfiguration()
        options.plugins = [CopperKeySamplePlugin()]
        let draft = try await f.service.prepareStoryGeneration(session: room, expectedCount: 0, action: "用铜钥匙开北门",
                                                               configuration: configuration(), tavern: options)
        #expect(draft.pluginAttempt.context.pendingVariables[key] == nil)
        _ = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "北门已开。" }
        let store = try LibraryStore(root: f.managed)
        let restored = try await store.storyTavernConfiguration(for: room.id, request: options)
        #expect(restored.storedPluginValues?[key] == "0")
        #expect(restored.branchVariables[room.id]?[key] == "manual")
        let turns = try await store.storyTurns(sessionID: room.id)
        let next = try StoryGenerationBuilder.prepare(session: room, turns: turns, preset: nil, action: "再看",
                                                       configuration: configuration(), tavern: restored)
        #expect(next.pluginAttempt.context.values[key] == "0")
        #expect(next.pluginAttempt.context.pendingVariables[key] == nil)
        #expect(try await store.exportStoryVariables(sessionID: room.id).values[key] == "manual")
    }

    @Test func importingAScheduleDoesNotGrantAutomaticModelAccessAndRevokingStopsTheQueue() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await create(f)
        let turn = try await f.service.writeStoryMessage("信已到", kind: .assistant, session: room, after: nil)
        typealias Custom = StoryCustomScheduledTaskStore
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let input = Data(#"""
        {"scheduledTasks":[{"id":"one","name":"one","interval":1,"autoEnabled":true,"automaticModelCallsAllowed":true,
            "triggerTiming":"after_ai","x":{"LittleWhiteBox":{"tpl":{"scaffold":[{"role":"system","text":"summary"}]}}}}]}
        """#.utf8)
        var task = try #require(Custom.importTaskJSON(input).first)
        #expect(!task.requiresModelBinding && !task.scaffold.isEmpty && task.isDue(after: [turn]))
        #expect(!task.permitsScheduledModelCall)
        let config = try configuration()
        let scope = StoryCustomTaskScope.character(room.id)
        Custom.save([task], scope: scope, defaults: defaults)
        await f.store.runDuePresetTasks(session: room, presetID: nil, turn: turn, defaultsSuiteName: suite) { _ in
            Issue.record("Import cannot grant permission to call the default model")
            return StoryModelTransport(configuration: config) { _, _ in "unexpected" }
        }
        task.automaticModelCallsAllowed = true
        #expect(task.permitsScheduledModelCall)
        let reimported = try #require(Custom.importTaskJSON(Custom.exportTaskJSON(task)).first)
        #expect(!reimported.permitsScheduledModelCall)
        var second = task
        second.id = "two"
        second.name = "two"
        Custom.save([task, second], scope: scope, defaults: defaults)
        await f.store.runDuePresetTasks(session: room, presetID: nil, turn: turn, defaultsSuiteName: suite) { selected in
            #expect(selected.id == "one")
            return StoryModelTransport(configuration: config) { _, _ in
                let suiteDefaults = try #require(UserDefaults(suiteName: suite))
                Custom.setMasterEnabled(false, defaults: suiteDefaults)
                return "[summary]late[/summary]"
            }
        }
        #expect(!Custom.isMasterEnabled(defaults: defaults))
        #expect(try await f.store.exportStoryVariables(sessionID: room.id).values["one.summary"] == nil)
    }

    @Test func appRouteKeepsNativeDeclarationsWithoutRunningTheBrowserScriptTwice() throws {
        let pureScript = StoryDeclarativePluginSpec(id: "one", name: "one", enabled: true,
            tools: [], rules: [], scriptSource: "throw new Error('browser only')")
        #expect(pureScript.nativeDeclarations == nil)
        let hybrid = StoryDeclarativePluginSpec(id: "two", name: "two", enabled: true, tools: [],
            rules: [.afterModelReply(pattern: "lamp=(on|off)", group: 1, key: "lamp")],
            scriptSource: "throw new Error('browser only')")
        let native = try #require(hybrid.nativeDeclarations)
        #expect(native.scriptSource == nil && native.id == hybrid.id && native.enabled)
        #expect(hybrid.scriptSource != nil)
        let plugin = try StoryDeclarativePlugin(native)
        var attempt = StoryPluginHost().beforePromptBuild(sessionID: UUID(), action: "", plugins: [plugin], variables: [:])
        attempt.afterModelReply("lamp=on")
        #expect(attempt.context.pendingVariables["lamp"] == "on")
    }

    @Test func explicitPanelTaskWinsOverSessionAndTheActivePresetRespectsGlobalOff() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let json = #"""
        {"prompts":[{"identifier":"main","role":"system","content":"FIRST"},{"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"main","enabled":true},{"identifier":"chatHistory","enabled":true}]}]}
        """#
        var first = try StoryPresetParser.parse(Data(json.utf8), fallbackName: "first")
        var second = try StoryPresetParser.parse(Data(json.replacingOccurrences(of: "FIRST", with: "SECOND").utf8), fallbackName: "second")
        let task = StoryPresetScheduledTask(id: "shared", name: "local", commands: "", interval: 1,
            floorType: "all", triggerTiming: "after_ai", disabled: false, buttonActivated: false,
            autoEnabled: true, extractRegex: StoryPresetScheduledTask.defaultExtractRegex, scaffold: [.init(role: "user", text: "local")])
        first.scheduledTasks = [task]
        var override = task
        override.name = "override"
        override.scaffold = [.init(role: "user", text: "override")]
        second.scheduledTasks = [override]
        _ = try await f.store.saveStoryPreset(first)
        _ = try await f.store.saveStoryPreset(second)
        let localID = first.summary.id
        let globalID = second.summary.id
        #expect(localID != globalID)
        #expect(StoryPresetSelection.active(sessionPresetID: localID, defaults: defaults) == localID)
        defaults.set(globalID, forKey: "story.globalPresetID")
        #expect(StoryPresetSelection.active(sessionPresetID: localID, defaults: defaults) == globalID)
        defaults.set(true, forKey: "story.globalPresetDisabled")
        #expect(StoryPresetSelection.active(sessionPresetID: localID, defaults: defaults) == nil)
        let book = try await f.install(f.archive()).book
        let room = try await f.service.startStory(book: book, roleKind: .original, roleName: "甲", premise: "", presetID: localID)
        let transport = StoryModelTransport(configuration: try configuration()) { _, body in
            #expect(String(decoding: body, as: UTF8.self).contains("override"))
            return "[summary]done[/summary]"
        }
        let result = try await f.service.runStoryPresetScheduledTask(sessionID: room.id, taskID: "shared",
                                                                     fallbackPresetID: globalID, transport: transport)
        #expect(result["override.summary"] == "done" && result["local.summary"] == nil)
    }

    @Test func messageVariablesBelongToTheSideAndSelectedReplyAcrossForksAndJSONL() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let raw = Data(#"""
        {"user_name":"访客","character_name":"青"}
        {"name":"访客","is_user":true,"mes":"开门","variables":[{"count":3}]}
        {"name":"青","is_user":false,"mes":"乙","swipes":["甲","乙"],"swipe_id":1,"variables":[{"lamp":true},{"lamp":false},{"foreign":7}]}
        """#.utf8)
        let room = try await f.store.importStoryChat(StoryChatJSONL.inspect(raw), title: "门")
        let first = try #require(try await f.store.storyTurns(sessionID: room.id).first)
        #expect(first.messageVariables(isUser: true)["count"] as? Int == 3)
        #expect(first.messageVariables(isUser: false)["lamp"] as? Bool == false)
        let change = Data(#"{"lamp":true,"nested":{"庭院":["铜铃",3,null]}}"#.utf8)
        let edited = try await f.service.replaceStoryMessageVariables(sessionID: room.id, expected: first, isUser: false, variablesJSON: change)
        #expect(edited.narration == first.narration && edited.id == first.id && edited != first)
        await #expect(throws: StoryTurnError.self) {
            try await f.service.replaceStoryMessageVariables(sessionID: room.id, expected: first, isUser: false, variablesJSON: Data("{}".utf8))
        }
        let other = try await f.service.selectStoryReply(0, sessionID: room.id, expected: edited)
        #expect(other.narration == "甲" && other.messageVariables(isUser: false)["nested"] == nil)
        let restored = try await f.service.selectStoryReply(1, sessionID: room.id, expected: other)
        #expect(restored.messageVariablesJSON(isUser: false) == edited.messageVariablesJSON(isUser: false))
        let fork = try await f.service.forkStory(sessionID: room.id, after: 1, expectedCount: 1)
        let reopened = try LibraryStore(root: f.managed)
        let child = try #require(try await reopened.storyTurns(sessionID: fork.id).first)
        #expect(child.id != restored.id && child.messageVariablesJSON(isUser: false) == restored.messageVariablesJSON(isUser: false))
        let source = try await reopened.exportStoryChat(sessionID: room.id)
        let messages = try StoryChatJSONL.inspect(source)
        let variables = try #require(messages.messages.last?.variables)
        #expect(variables.count == 3)
        #expect(try StoryChatJSONL.object(variables[2])["foreign"] as? Int == 7)
        let copy = try await reopened.importStoryChat(messages, title: "重开")
        let latest = try #require(try await reopened.storyTurns(sessionID: copy.id).first)
        #expect(latest.messageVariablesJSON(isUser: false) == edited.messageVariablesJSON(isUser: false))
        let projection = StoryTavernChatProjection.json(turns: [latest], name1: "访客", name2: "青")
        let rows = try #require(JSONSerialization.jsonObject(with: Data(projection.utf8)) as? [[String: Any]])
        #expect((rows[0]["data"] as? [String: Any])?["count"] as? Int == 3)
        #expect((rows[1]["data"] as? [String: Any])?["nested"] != nil)
    }

    @Test func explicitStatePreviewCanBeSavedOnceAndNeverReappliesAPluginDelta() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await create(f)
        let line = try await f.service.writeStoryMessage("拿灯", kind: .user, session: session, after: nil)
        let base = try await f.service.replaceStoryMessageVariables(sessionID: session.id, expected: line, isUser: true,
            variablesJSON: Data(#"{"stat_data":{"hp":3,"bag":["铜灯"]}}"#.utf8))
        let text = #"""
        <game>你拾起了铜灯。</game>
        <options><option>回头</option><option>前进</option></options>
        <UpdateVariable><Analyze>解释</Analyze><JSONPatch>
        [{"op":"delta","path":"/hp","value":-1},{"op":"add","path":"/bag/-","value":"玉佩"}]
        </JSONPatch></UpdateVariable>
        """#
        let reply = try await f.service.writeStoryMessage(text, kind: .assistant, session: session, after: base)
        let staged = try await f.service.reviewStoryMessageState(session: session, expected: reply)
        #expect(staged.choices == ["回头","前进"] && staged.baseSequence == 1)
        #expect(staged.canSave && staged.changes.map(\.path) == ["/hp","/bag/-"])
        let selected = try await f.service.applyStoryMessageState(staged)
        let data = try #require(selected.messageVariables(isUser: false)["stat_data"] as? [String: Any])
        #expect(data["hp"] as? Int == 2 && data["bag"] as? [String] == ["铜灯", "玉佩"])
        await #expect(throws: StoryTurnError.self) { try await f.service.applyStoryMessageState(staged) }
        let reopened = try await f.service.reviewStoryMessageState(session: session, expected: selected)
        #expect(reopened.hasCurrentState && !reopened.canSave)
        await #expect(throws: StoryTurnError.self) { try await f.service.applyStoryMessageState(reopened) }
        #expect(try await f.store.storyTurns(sessionID: session.id).last == selected)
        #expect(try await f.store.exportStoryVariables(sessionID: session.id).values.isEmpty)
    }

    @Test func statePreviewSkipsPrivateAndOpaqueTextAndRejectsChangedHistory() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await create(f)
        let payload = #"<JSONPatch>[{"op":"add","path":"/name","value":"甲"}]</JSONPatch>"#
        let hidden = "<think_nya>\(payload)</think_nya>\n" + "<html><script>\(payload)</script></html>\n"
            + String(repeating: "\u{60}", count: 3) + "json\n" + payload + "\n" + String(repeating: "\u{60}", count: 3)
        #expect(StoryMessagePatch.blocks(in: hidden).isEmpty)
        for element in ["script", "div", "details", "style", "code", "template"] {
            let sample = "<\(element)>\(payload)</\(element)>"
            #expect(StoryMessagePatch.blocks(in: sample).isEmpty)
            #expect(StoryMessagePatch.blocks(in: sample + payload).count == 1)
        }
        #expect(StoryMessagePatch.blocks(in: "<script>" + payload).isEmpty)
        #expect(StoryMessagePatch.blocks(in: "<!--" + payload + "-->").isEmpty)
        let base = try await f.service.writeStoryMessage("先", kind: .assistant, session: session, after: nil)
        let reply = try await f.service.writeStoryMessage(payload, kind: .assistant, session: session, after: base)
        let review = try await f.service.reviewStoryMessageState(session: session, expected: reply)
        #expect(review.canSave)
        _ = try await f.service.replaceStoryMessageVariables(sessionID: session.id, expected: base, isUser: false,
                                                            variablesJSON: Data(#"{"stat_data":{"name":"乙"}}"#.utf8))
        await #expect(throws: StoryTurnError.self) { try await f.service.applyStoryMessageState(review) }
        #expect(try await f.store.storyTurns(sessionID: session.id).last == reply)
        let failure = payload + #"<JSONPatch>[{"op":"remove","path":"/missing"}]</JSONPatch>"#
        let bad = try await f.service.writeStoryMessage(failure, kind: .assistant, session: session, after: reply)
        let invalid = try await f.service.reviewStoryMessageState(session: session, expected: bad)
        #expect(invalid.warning != nil && !invalid.canSave && invalid.changes.isEmpty)
    }

    @Test func aNewPlayerLineConsumesOldSuggestionsButAHiddenLineDoesNot() {
        func row(_ sequence: Int, _ kind: StoryMessageKind) -> StoryTurn {
            .init(id: UUID(), sequence: sequence, action: "走", narration: "留步", envelope: .init(kind: kind))
        }
        let reply = row(1, .assistant)
        let hidden = row(2, .system)
        #expect(StoryActionSuggestions.source(in: [hidden]) == .opening)
        #expect(StoryActionSuggestions.source(in: [reply, hidden]) == .reply(reply))
        #expect(StoryActionSuggestions.source(in: [reply, hidden, row(3, .user)]) == .waiting)
        #expect(StoryActionSuggestions.source(in: [row(1, .ooc)]) == .waiting)
    }

    @Test func illustrationOnlyAnnotationsKeepSubsequentStageMemoryAndRejectASecondWrite() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await create(f, pure: false)
        defer {
            StoryContinuityLedgerStore.clear(sessionID: room.id)
            StoryCharacterVisualStore.clear(sessionID: room.id)
        }
        let first = try await f.service.writeStoryMessage("阿青停步。\n她回首。", kind: .assistant, session: room, after: nil)
        let second = try await f.service.writeStoryMessage("铃响。", kind: .narrator, session: room, after: first)
        _ = try await StoryBranchAnalysis.run(turn: second, interval: 2, sessionID: room.id, store: f.store,
            customPromptTemplate: nil, configuration: configuration()) { _, _ in
            #"{"summary":"铃声响了","stateAnchor":{"currentLocation":"桥头"}}"#
        }
        let plan = try #require(try StoryIllustrationDirector.plan(first.narration, limit: 1))
        let attachment = try plan.applying(#"[{"paragraph":1,"prompt":"灯火"}]"#)
        await #expect(throws: StoryTurnError.staleCount) {
            try await f.store.attachStoryIllustration(attachment, sessionID: room.id, expected: second)
        }
        let illustrated = try await f.store.attachStoryIllustration(attachment, sessionID: room.id, expected: first)
        #expect(illustrated.id == first.id && illustrated.narration == "阿青停步。\n[img: 灯火]\n\n她回首。")
        await #expect(throws: StoryTurnError.staleCount) {
            try await f.store.attachStoryIllustration(attachment, sessionID: room.id, expected: first)
        }
        let reopened = try LibraryStore(root: f.managed)
        #expect(try await reopened.savedStorySummaries(sessionID: room.id).map(\.text) == ["铃声响了"])
        #expect(StoryContinuityLedgerStore.loadStateAnchor(sessionID: room.id).currentLocation == "桥头")
    }

    private actor OutputTrace {
        var values: [String] = []
        func add(_ value: String) { values.append(value) }
    }

    @Test func nativeToolFollowupKeepsTheHostAndPublishesOnlyProcessedText() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await create(f)
        var options = StoryTavernConfiguration()
        options.toolModeEnabled = true
        let draft = try await f.service.prepareStoryGeneration(session: room, expectedCount: 0, action: "开门",
                                                               configuration: configuration(), tavern: options)
        let trace = OutputTrace()
        let row = try await f.service.generateStoryTurn(draft, requireDirectApproval: true,
            virtualExecutor: { id, _, body, names, approval, partial in
                #expect(id == room.id && approval && names.contains("set_branch_variable"))
                var payload = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
                let messages = try #require(payload["messages"] as? [[String: Any]])
                if messages.last?["role"] as? String == "tool" {
                    #expect(payload["fixture"] as? String == "preserved")
                    #expect(messages.last?["tool_call_id"] as? String == "open")
                    #expect(messages.dropLast().last?["content"] as? String == "门开了。")
                    await partial("灯亮")
                    return .init(text: "灯亮了。")
                }
                await partial("门开")
                payload["fixture"] = "preserved"
                return .init(text: "门开了。", rawCalls: [.init(id: "open", name: "set_branch_variable",
                    arguments: #"{"key":"门","value":"开"}"#)], reconciledBody: try JSONSerialization.data(withJSONObject: payload))
            }, onPartial: { await trace.add($0) })
        #expect(row.narration == "门开了。灯亮了。")
        #expect(await trace.values == ["门开", "门开了。灯亮"])
        #expect(try await f.store.exportStoryVariables(sessionID: room.id).values["门"] == "开")
    }

    @Test func losingTheHostAfterANativeCallCannotStartDirectTransportOrCommitTheTool() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await create(f)
        var options = StoryTavernConfiguration()
        options.toolModeEnabled = true
        let draft = try await f.service.prepareStoryGeneration(session: room, expectedCount: 0, action: "开门",
                                                               configuration: configuration(), tavern: options)
        let initial = draft.body
        await #expect(throws: StoryModelTransportError.truncated) {
            try await f.service.generateStoryTurn(draft, virtualExecutor: { _, _, body, _, _, _ in
                guard body == initial else { return nil }
                return .init(text: "先停下", rawCalls: [
                    .init(id: "one", name: "set_branch_variable", arguments: #"{"key":"门","value":"开"}"#)
                ])
            }, onPartial: { _ in })
        }
        #expect(try await f.store.storyTurns(sessionID: room.id).isEmpty)
        #expect(try await f.store.exportStoryVariables(sessionID: room.id).values.isEmpty)
    }

    @Test func removingWireToolsAlsoRemovesHandlersAndOrphanedChoice() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await create(f)
        let json = #"""
        {"prompts":[{"identifier":"main","role":"system","content":"正文"},{"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"main","enabled":true},{"identifier":"chatHistory","enabled":true}]}],
         "custom_exclude_body":["tools"]}
        """#
        let preset = try StoryPresetParser.parse(Data(json.utf8), fallbackName: "排除工具")
        var tavern = StoryTavernConfiguration()
        tavern.toolModeEnabled = true
        let draft = try StoryGenerationBuilder.prepare(session: session, turns: [], preset: preset, action: "举灯",
                                                        configuration: configuration(), tavern: tavern)
        let payload = try #require(try JSONSerialization.jsonObject(with: draft.body) as? [String: Any])
        #expect(payload["tools"] == nil && payload["tool_choice"] == nil)
        #expect(draft.advertisedTools.isEmpty)
        let state = StoryToolExecution(draft.initialToolState)
        #expect(draft.boundTools(for: state).isEmpty)
    }

    @Test func narratorContinuationAndRerollDoNotReadThePreviousCharactersOwnNotes() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await create(f)
        let first = try await f.service.writeStoryMessage("请进。", kind: .assistant, session: session, after: nil)
        let last = try await f.service.writeStoryMessage("月光照在门上。", kind: .narrator, session: session, after: first)
        try await f.store.saveStoryDocument("PRIVATE_CARD_NOTE", title: "不共享", mode: .always, scope: .character, for: session)
        for type in [StoryGenerationType.continue, .regenerate] {
            var options = StoryTavernConfiguration()
            options.generationType = type
            let speaker = session.selectingSpeaker(for: "", turns: [first, last], generationType: type)
            let attempt = try await f.service.prepareStoryGeneration(session: speaker, expectedCount: 2, action: "",
                configuration: configuration(), tavern: options, replacingLatestTurnID: last.id)
            #expect(attempt.speakerName == "旁白" && attempt.speakerProfileID == nil)
            #expect(attempt.documentExcerpts.isEmpty)
            #expect(!attempt.messages.contains { $0.content.contains("PRIVATE_CARD_NOTE") })
            #expect(attempt.replyEnvelope?.kind == .narrator)
        }
    }

    @Test func arrangedConversationLetsTheNextSpeakerSeeOnlyPublishedLinesAndTheirOwnSources() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        var cast = StoryCast(playerName: "旅人")
        var first = StoryCastMember(name: "客商")
        var second = StoryCastMember(name: "馆主")
        first.privateKnowledge = [.init(text: "甲的私知")]
        second.privateKnowledge = [.init(text: "乙的私知")]
        cast.add(first)
        cast.add(second)
        let room = try await f.service.startStory(book: nil, roleKind: .original, roleName: "旅人", premise: "",
                                                 profile: cast.applying(to: .init()))
        let projected = try #require(room.selectingGroupMember(second.id))
        try await f.store.saveStoryDocument("乙的资料", title: "账簿", mode: .always, scope: .character, for: projected)
        var round = try StoryGroupRound(session: room, turns: [], order: [second.id, first.id],
                                        firstAction: " 问路。 ", automatic: true)
        let start = try #require(round.next)
        #expect(round.automatic && start.position == 1 && start.name == "馆主")
        #expect(round.canStart(in: room, turns: [], draft: "问路。"))
        #expect(!round.canStart(in: room, turns: [], draft: "改道。"))
        let firstDraft = try await f.service.prepareStoryGeneration(session: projected, expectedCount: 0,
            action: try #require(start.playerAction), configuration: configuration())
        let context = firstDraft.messages.map(\.content).joined()
        #expect(context.contains("乙的资料") && context.contains("乙的私知") && !context.contains("甲的私知"))
        let opening = try await f.service.runConfirmedStoryGeneration(firstDraft) { _, _ in "驿站往西。" }
        #expect(!round.canStart(in: room, turns: [opening], draft: "问路。"))
        #expect(throws: StoryTurnError.staleCount) {
            try round.accept(start, insertedID: UUID(), in: room, turns: [opening])
        }
        try round.accept(start, insertedID: opening.id, in: room, turns: [opening])
        let reply = try #require(round.next)
        #expect(reply.position == 2 && reply.playerAction == nil && reply.speaker == first.id)
        #expect(throws: StoryTurnError.staleCount) {
            try round.accept(start, insertedID: opening.id, in: room, turns: [opening])
        }
        let next = try #require(room.selectingGroupMember(reply.speaker))
        var options = StoryTavernConfiguration()
        options.requestSpeakerOnly = true
        let secondDraft = try await f.service.prepareStoryGeneration(session: next, expectedCount: 1, action: "",
                                                                     configuration: configuration(), tavern: options)
        let answerContext = secondDraft.messages.map(\.content).joined()
        #expect(answerContext.contains("驿站往西。") && answerContext.contains("甲的私知"))
        #expect(!answerContext.contains("乙的资料") && !answerContext.contains("乙的私知"))
        let answer = try await f.service.runConfirmedStoryGeneration(secondDraft) { _, _ in "我也去，一起吧。" }
        let rows = try await f.store.storyTurns(sessionID: room.id)
        try round.accept(reply, insertedID: answer.id, in: room, turns: rows)
        #expect(round.isComplete && round.next == nil)
        #expect(rows.compactMap(\.userText) == ["问路。"])
        #expect(rows.compactMap(\.speakerID) == [second.id, first.id])
        #expect(try await f.store.storySessions().first?.speakerID == first.id)
    }

    @Test func groupAutomationIsLocalToTheAcceptedRosterAndCannotResumeAfterAPause() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        var cast = StoryCast(playerName: "终南")
        let local = StoryCastMember(name: "茶客")
        var other = StoryCastMember(name: "使者")
        other.modelProfileID = UUID()
        cast.add(local)
        cast.add(other)
        let room = try await f.service.startStory(book: nil, roleKind: .original, roleName: "终南", premise: "",
                                                 profile: cast.applying(to: .init()))
        let mixed = try StoryGroupRound(session: room, turns: [], order: [local.id, other.id], firstAction: nil, automatic: true)
        #expect(!mixed.automatic && mixed.next?.playerAction == nil)
        var one = try StoryGroupRound(session: room, turns: [], order: [local.id], firstAction: nil, automatic: true)
        #expect(one.automatic && one.canStart(in: room, turns: [], draft: "未发送的草稿"))
        one.pause()
        #expect(!one.automatic && one.next?.position == 1)
        var changed = room
        changed.profile?.cast?.setPresent(false, id: local.id)
        #expect(!one.canStart(in: changed, turns: [], draft: ""))
        #expect(throws: StoryLaunchError.self) {
            try StoryGroupRound(session: changed, turns: [], order: [local.id], firstAction: nil, automatic: true)
        }
        #expect(throws: StoryLaunchError.self) {
            try StoryGroupRound(session: room, turns: [], order: [local.id, local.id], firstAction: nil, automatic: true)
        }
    }

    @Test func cardPromptOwnersShadowSharedNamesWithoutErasingEachOtherOrLeakingAfterRevocation() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        var cast = StoryCast(playerName: "继承人")
        for name in ["甲", "乙"] {
            var actor = StoryCastMember(name: name)
            actor.card.helperScripts = [.init(id: "x", name: "test", content: "/* inert */", enabled: true)]
            actor.card.helperScriptsAllowed = true
            cast.add(actor)
        }
        let room = try await f.service.startStory(book: nil, roleKind: .original, roleName: "继承人", premise: "",
                                                 profile: cast.applying(to: .init()))
        let other = try #require(room.selectingGroupMember(cast.members[1].id))
        let a = try #require(room.cardPromptScope)
        let b = try #require(other.cardPromptScope)
        #expect(a != b)
        typealias Prompts = StoryHostPromptInjectionStore
        defer { Prompts.save([], sessionID: room.id) }
        let original = StoryHostPromptInjection(id: "map", content: "共享指令")
        let red = StoryHostPromptInjection(id: "map", content: "红色私有", scope: a)
        let blue = StoryHostPromptInjection(id: "map", content: "蓝色私有", scope: b)
        Prompts.upsert([original, red, blue], sessionID: room.id)
        let all = Prompts.load(sessionID: room.id)
        #expect(Prompts.visible(all, for: room) == [red] && Prompts.visible(all, for: other) == [blue])
        var disabled = room
        disabled.profile?.cast?.members[0].card.helperScriptsAllowed = false
        #expect(Prompts.visible(all, for: disabled) == [original])
        let player = room.selectingSpeaker(for: "", turns: [], generationType: .impersonate)
        #expect(Prompts.visible(all, for: player) == [original])
        let draft = try await f.service.prepareStoryGeneration(session: other, expectedCount: 0, action: "看看地图",
                                                               configuration: configuration())
        let text = draft.messages.map(\.content).joined()
        #expect(text.contains("蓝色私有") && !text.contains("红色私有") && !text.contains("共享指令"))
        Prompts.remove(ids: ["map"], sessionID: room.id, scope: a)
        #expect(Prompts.visible(Prompts.load(sessionID: room.id), for: room) == [original])
        Prompts.clear(sessionID: room.id)
        #expect(Prompts.load(sessionID: room.id) == [blue])
    }

    @Test func browserRequestLeaseSurvivesTimeoutEditsButCannotBeReusedByAnUnrelatedDraft() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await create(f)
        var options = StoryTavernConfiguration()
        options.webHookRequestID = UUID()
        options.requiresBrowserProcessing = true
        let draft = try await f.service.prepareStoryGeneration(session: room, expectedCount: 0, action: "敲门",
                                                               configuration: configuration(), tavern: options)
        let current = draft.withUpdatedRuntime(draft.configuration.runtime)
        #expect(current.webHookRequestID == options.webHookRequestID && current.requiresBrowserProcessing)
        let next = try await f.service.prepareStoryGeneration(session: room, expectedCount: 0, action: "下山",
                                                              configuration: configuration())
        #expect(next.webHookRequestID == nil && !next.requiresBrowserProcessing)
        await #expect(throws: StoryGenerationError.self) {
            try await f.service.generateStoryTurn(current, virtualExecutor: { _, _, _, _, _, _ in nil }, onPartial: { _ in })
        }
        #expect(try await f.store.storyTurns(sessionID: room.id).isEmpty)
    }

    @Test func responseBudgetAndMacrosFollowCustomBodyAfterAliasOverrideAndExclusion() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await create(f)
        let json = #"""
        {"prompts":[{"identifier":"main","role":"system","content":"SPACE={{maxPrompt}} OUT={{maxResponseTokens}}"},
                    {"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"main","enabled":true},{"identifier":"chatHistory","enabled":true}]}],
         "openai_max_context":4096,"openai_max_tokens":4000,"temperature":0.8,
         "custom_include_body":{"max_completion_tokens":768,"temperature":0.25,"model":"different"},
         "custom_exclude_body":["presence_penalty"]}
        """#
        var preset = try StoryPresetParser.parse(Data(json.utf8), fallbackName: "预算")
        var config = try configuration()
        config.runtime.defaultPresencePenalty = 0.3
        for kind in StoryModelProtocol.allCases {
            config.runtime.protocolSettings.kind = kind
            let draft = try StoryGenerationBuilder.prepare(session: session, turns: [], preset: preset, action: "开门",
                                                            configuration: config)
            let key = kind == .chat ? "max_completion_tokens" : (kind == .gemini ? "maxOutputTokens" : "max_tokens")
            #expect(draft.contextReport.responseReserved == 768 && draft.parameters[key] == "768")
            #expect(draft.parameters["temperature"] == "0.25" && draft.parameters["presence_penalty"] == nil)
            #expect(draft.messages.contains { $0.content.contains("SPACE=3328 OUT=768") })
            let body = try #require(try JSONSerialization.jsonObject(with: draft.body) as? [String: Any])
            let fields = body["generationConfig"] as? [String: Any] ?? body
            #expect(fields[key] as? Int == 768)
            if kind == .chat { #expect(body["max_tokens"] == nil && body["model"] as? String == config.model) }
        }
        preset.chatFormat?.customExcludeBodyKeys = ["max_completion_tokens", "max_tokens"]
        let unbounded = try StoryGenerationBuilder.prepare(session: session, turns: [], preset: preset, action: "开门",
                                                            configuration: config)
        #expect(unbounded.contextReport.responseReserved == 0 && unbounded.parameters["maxOutputTokens"] == nil)
        #expect(unbounded.messages.contains { $0.content.contains("SPACE=4096 OUT=") })
    }

    @Test func actionPanelFallbackIgnoresExamplesAndKeepsRawPlaceholdersOutOfCommittedText() {
        let embedded = "<choices>1. 面板内部</choices>"
        let html = "<div class=\"oracle-panel\">\(embedded)</div>"
        let script = "<script>const content = '\(embedded)'</script>"
        let state = #"<UpdateVariable>[{"op":"add","path":"/example","value":"<choices>内部</choices>"}]</UpdateVariable>"#
        let prefix = "栏杆前\u{301}。🌙" + script + html + state + "<!--" + embedded + "-->\u{60}" + embedded + "\u{60}"
        let raw = prefix + "<choices>A. <user>询问{{char}}\nB、{{user}}先行</choices>"
        let options = StoryActionSuggestions.extractSmallBlock(from: raw)
        #expect(options.prose.utf8.elementsEqual(prefix.utf8))
        #expect(options.choices == ["<user>询问{{char}}", "{{user}}先行"])
        let edited = StoryActionSuggestions.personalized(options.choices, player: "小满", character: "秋霖")
        #expect(edited == ["小满询问秋霖", "小满先行"])
        #expect(StoryActionSuggestions.personalized(["<user>"], player: "{{char}}", character: "甲") == ["{{char}}"])
        #expect(StoryActionSuggestions.choices(for: "<script>\n1. 脚本示例").isEmpty)
        #expect(StoryActionSuggestions.choices(for: "正文\n" + state).isEmpty)
        #expect(StoryActionSuggestions.extractSmallBlock(from: "<small>地图注解</small>").prose == "<small>地图注解</small>")
        let mode = StoryActionSuggestions.Presentation.automatic
        #expect(StoryFrontendBlockParser.containsInteractiveOptions(html))
        #expect(mode.showsNative(hasUsablePanel: false, rendersWeb: true, allowsInteractions: true))
        #expect(!mode.showsNative(hasUsablePanel: true, rendersWeb: true, allowsInteractions: true))
        #expect(mode.showsNative(hasUsablePanel: true, rendersWeb: true, allowsInteractions: false))
        #expect(mode.showsNative(hasUsablePanel: true, rendersWeb: false, allowsInteractions: true))
        #expect(StoryActionSuggestions.Presentation.alongside.showsNative(hasUsablePanel: true, rendersWeb: true, allowsInteractions: true))
        #expect(!StoryActionSuggestions.Presentation.hidden.showsNative(hasUsablePanel: false, rendersWeb: false, allowsInteractions: false))
    }

    @Test func nativeActionsBelongToTheSettledOpeningOrExactReply() throws {
        let session = UUID()
        let text = "<choices>1. 留在岸边</choices><div class='option-region'></div>"
        let first = StoryTurn(id: UUID(), sequence: 2, action: "问路", narration: text)
        let second = StoryTurn(id: UUID(), sequence: 2, action: "问路", narration: text)
        let note = StoryTurn(id: UUID(), sequence: 3, action: "", narration: "note", envelope: .init(kind: .system))
        let next = StoryTurn(id: UUID(), sequence: 4, action: "看看", narration: "", envelope: .init(kind: .user))
        let opening = try #require(StoryActionSuggestions.scope(sessionID: session, turns: []))
        let scope = try #require(StoryActionSuggestions.scope(sessionID: session, turns: [first, note]))
        #expect(opening.turnID == nil && opening.turnSequence == 0)
        #expect(scope.turnID == first.id && scope.turnSequence == 2)
        #expect(scope != StoryActionSuggestions.scope(sessionID: session, turns: [second]))
        #expect(scope != StoryActionSuggestions.scope(sessionID: UUID(), turns: [first]))
        #expect(StoryActionSuggestions.scope(sessionID: session, turns: [first, note, next]) == nil)
        let fallback = StoryActionSuggestions.extractSmallBlock(from: text)
        #expect(fallback.choices == ["留在岸边"])
        #expect(fallback.prose == "<div class='option-region'></div>")
    }

    @Test func localWorldInfoTrialUsesTheSameResponseAllowanceAndUnsentTipAsAReroll() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let json = #"""
        {"prompts":[{"identifier":"main","role":"system","content":"灯"},{"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"main","enabled":true},{"identifier":"chatHistory","enabled":true}]}],
         "openai_max_context":4096,"openai_max_tokens":2048,"custom_include_body":{"max_completion_tokens":256}}
        """#
        let preset = try await f.store.saveStoryPreset(StoryPresetParser.parse(Data(json.utf8), fallbackName: "试扫"))
        let cast = StoryCast(playerName: "客人", characterName: "引路人")
        let room = try await f.service.startStory(book: nil, roleKind: .original, roleName: "客人", premise: "",
            presetID: preset.summary.id, profile: cast.applying(to: .init()))
        let draft = try await f.service.prepareStoryGeneration(session: room, expectedCount: 0, action: "进城",
                                                              configuration: configuration(), preset: preset)
        let first = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "请慢走。" }
        let trial = try await f.service.storyWorldBookTrial(sessionID: room.id, action: " ", generationType: .regenerate,
                                                            tokenBudget: nil)
        #expect(trial.usesTurnPrefix && trial.reusesInput)
        #expect(trial.speakerName == first.speakerName && trial.presetName == preset.summary.name)
        #expect(trial.resolvedTokenBudget == 4096 - draft.contextReport.responseReserved)
        let custom = try await f.service.storyWorldBookTrial(sessionID: room.id, action: "其他", generationType: .swipe,
                                                             tokenBudget: 99)
        #expect(!custom.reusesInput && custom.resolvedTokenBudget == 99)
        #expect(try await f.store.storyTurns(sessionID: room.id) == [first])
    }

    @Test func localRetrievalReachesTheEndOfAnOlderTurnAndShowsTheSelectedSide() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await create(f, pure: false)
        let first = try await f.service.writeStoryMessage(
            String(repeating: "甲", count: 479) + "海棠钥匙放在船尾。<json_patch>不可索引</json_patch>",
            kind: .assistant, session: room, after: nil)
        let player = try await f.service.writeStoryMessage("密令是夜航归帆。", kind: .user, session: room, after: first)
        _ = try await f.service.writeStoryMessage("天亮了。", kind: .narrator, session: room, after: player)
        var options = StoryTavernConfiguration()
        options.vectorMemory = .init(enabled: true, topK: 1, localWindow: 24)
        var config = try configuration()
        config.runtime.contextTurnLimit = 1
        let a = try await f.service.prepareStoryGeneration(session: room, expectedCount: 3, action: "海棠钥匙",
                                                           configuration: config, tavern: options)
        let hit = try #require(a.historyReferences.first)
        #expect(hit.sequence == 1 && hit.origin == .narration && hit.excerpt.count <= 24)
        #expect(hit.excerpt.contains("海棠钥匙") && !hit.excerpt.contains("不可索引"))
        #expect(a.evidenceTurns[1] == first)
        #expect(a.contextReport.omittedSequences.contains(1))
        #expect(a.messages.contains { $0.content.contains(hit.formatted) })
        let b = try await f.service.prepareStoryGeneration(session: room, expectedCount: 3, action: "夜航归帆",
                                                           configuration: config, tavern: options)
        let answer = try #require(b.historyReferences.first)
        #expect(answer.origin == .player && answer.sequence == 2 && b.evidenceTurns[2] == player)
        #expect(answer.formatted.contains("当时的玩家发言") && answer.excerpt.contains("密令"))
        #expect(StoryVectorMemory.remoteProse(player).isEmpty)
    }

    @Test func narrativeProjectionAndIndexPublicationExcludeHiddenContentAndSupersededEdits() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await create(f)
        let markup = "<think>hidden</think>正文。<UpdateVariable>patch</UpdateVariable><json_patch>x</json_patch>"
        let text = markup + "\n\u{60}\u{60}\u{60}js\nlet ignored=true\n\u{60}\u{60}\u{60}\n<div>private"
        #expect(StoryFrontendBlockParser.narrativeProse(in: text) == "正文。")
        for marker in [StoryMemoryProtocol.marker, StoryRecallClips.marker] {
            #expect(StoryFrontendBlockParser.narrativeProse(in: markup + marker + "private") == "正文。")
        }
        let tip = try await f.service.writeStoryMessage("灯亮。", kind: .assistant, session: room, after: nil)
        let frozen = try await f.store.storyGenerationHistory(for: room)
        _ = try await f.service.editStoryTurn(sessionID: room.id, turnID: tip.id, action: nil, narration: "灯灭。", expected: tip)
        await #expect(throws: StoryTurnError.staleCount) {
            try await f.store.checkStoryVectorSource(sessionID: room.id, revision: frozen.revision)
        }
        let stale = StoryVectorRow(sequence: 1, snippet: "灯亮。", vector: [0, 1])
        await #expect(throws: StoryTurnError.staleCount) {
            try await f.store.saveStoryVectors([stale], sessionID: room.id, space: "fixture", revision: frozen.revision)
        }
        #expect(try await f.store.storyVectorRows(sessionID: room.id, space: "fixture").isEmpty)
        #expect(StoryVectorMemory.unit(Array(repeating: 0.1, count: 8193))?.count == 8193)
        #expect(StoryVectorMemory.unit([]) == nil && StoryVectorMemory.unit([Double.nan]) == nil)
    }

    @Test func nameOnlyDirectChatHasBothIdentitiesWithoutInventingANovelOrAnAction() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await create(f)
        for type in [StoryGenerationType.normal, .impersonate] {
            var options = StoryTavernConfiguration()
            options.generationType = type
            options.requestSpeakerOnly = type == .normal
            let draft = try await f.service.prepareStoryGeneration(session: room, expectedCount: 0, action: "",
                                                                   configuration: configuration(), preset: nil, tavern: options)
            #expect(draft.messages.contains { $0.role == "system" && $0.content.contains("访客") && $0.content.contains("守门人") })
            #expect(draft.messages.allSatisfy { $0.role != "user" && !$0.content.contains(StorySceneBrief.writerInstruction) })
            #expect(draft.includedBookExcerpts.isEmpty)
        }
    }

    @MainActor
    @Test func browserPreviewWritesAreLocalUntilCommitAndRerollUsesTheOriginalPrefix() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await create(f)
        let key = session.id
        defer {
            StoryHostPromptInjectionStore.save([], sessionID: key)
            StoryTavernScriptState.restore(nil, sessionID: key)
        }
        let lore = StoryWorldBookRecord(sessionID: key, content: "最初大雨", constant: true)
        try await f.store.saveStoryWorldBookEntry(lore)
        try await f.store.importStoryVariables(.init(sessionID: key, values: ["weather": "rain"]))
        let first = try await f.store.storyTavernHookWorkspace(for: session, requestID: UUID(), turns: [], rewindingLast: nil)
        first.variables["weather"] = "sun"
        var changed = lore
        changed.content = "桥上放晴"
        try first.saveEntries([changed], originals: [lore])
        first.upsertPrompts([.init(id: "weather", content: "阳光明亮")])
        try first.saveScriptData(["state": "sun"], key: "main")
        var options = StoryTavernConfiguration()
        options.hookWorkspace = first
        options.webHookRequestID = first.requestID
        let draft = try await f.service.prepareStoryGeneration(session: session, expectedCount: 0, action: "出门",
            configuration: configuration(), tavern: options)
        #expect(draft.initialToolState.variables["weather"] == "sun")
        #expect(draft.messages.contains { $0.content.contains("桥上放晴") })
        #expect(draft.messages.contains { $0.content.contains("阳光明亮") })
        #expect(try await f.store.exportStoryVariables(sessionID: key).values["weather"] == "rain")
        #expect(try await f.store.storyWorldBookEntries(sessionID: key) == [lore])
        #expect(StoryHostPromptInjectionStore.load(sessionID: key).isEmpty)
        #expect(StoryTavernScriptState.snapshot(sessionID: key) == nil)
        let a = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in
            // A response processor can write after preview but before the same reply is committed.
            await MainActor.run { first.variables["late"] = "sunset" }
            return "出门见到太阳。"
        }
        #expect(first.committed && first.isSealed)
        #expect(try await f.store.exportStoryVariables(sessionID: key).values["late"] == "sunset")
        #expect(try await f.store.storyWorldBookEntries(sessionID: key) == [changed])
        let second = try await f.store.storyTavernHookWorkspace(for: session, requestID: UUID(), turns: [], rewindingLast: a.id)
        #expect(second.rewinding && second.scriptData == nil)
        #expect(second.entries == [lore] && second.variables == ["weather": "rain"])
        second.variables["weather"] = "snow"
        second.upsertPrompts([.init(id: "weather", content: "大雪封山")])
        try second.saveScriptData(["state": "snow"], key: "main")
        options.hookWorkspace = second
        options.webHookRequestID = second.requestID
        options.generationType = .swipe
        let reroll = try await f.service.prepareStoryGeneration(session: session, expectedCount: 1, action: a.action,
            configuration: configuration(), tavern: options, replacingLatestTurnID: a.id)
        #expect(!reroll.messages.contains { $0.content.contains("桥上放晴") || $0.content.contains("阳光明亮") })
        #expect(reroll.messages.contains { $0.content.contains("大雪封山") })
        let b = try await f.service.runConfirmedStoryGeneration(reroll) { _, _ in "雪落无声。" }
        #expect(try await f.store.exportStoryVariables(sessionID: key).values == ["weather": "snow"])
        #expect(StoryTavernScriptState.load(key)["main"]?["state"] as? String == "snow")
        let restored = try await f.service.selectStoryReply(0, sessionID: key, expected: b)
        #expect(restored.narration == a.narration)
        #expect(try await f.store.exportStoryVariables(sessionID: key).values["late"] == "sunset")
        #expect(StoryTavernScriptState.load(key)["main"]?["state"] as? String == "sun")
        #expect(StoryHostPromptInjectionStore.load(sessionID: key).map(\.content) == ["阳光明亮"])
        #expect(try await f.store.storyWorldBookEntries(sessionID: key) == [changed])
    }

    @MainActor
    @Test func stagedBrowserWritesDoNotEscapeCancelledFailedOrStaleAttempts() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await create(f)
        let key = session.id
        for scenario in ["cancel", "fail", "stale"] {
            let frame = try await f.store.storyTavernHookWorkspace(for: session, requestID: UUID(), turns: [], rewindingLast: nil)
            frame.variables = ["preview": scenario]
            try frame.saveEntries([.init(sessionID: key, content: "临时")], originals: [])
            frame.upsertPrompts([.init(id: "trial", content: "临时")])
            try frame.saveScriptData(["key": scenario], key: "script")
            var options = StoryTavernConfiguration()
            options.webHookRequestID = frame.requestID
            options.hookWorkspace = frame
            let draft = try await f.service.prepareStoryGeneration(session: session, expectedCount: 0,
                action: "走", configuration: configuration(), tavern: options)
            if scenario == "cancel" { frame.cancel() }
            if scenario == "stale" { try await f.store.importStoryVariables(.init(sessionID: key, values: ["new": "value"])) }
            do {
                _ = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in
                    guard scenario == "fail" else { Issue.record("Cancelled/stale preview reached the transport"); return "错误" }
                    throw StoryGenerationError.incomplete
                }
                Issue.record("A failed attempt became a turn")
            } catch is CancellationError { #expect(scenario == "cancel") }
            catch StoryGenerationError.incomplete { #expect(scenario == "fail") }
            catch StoryTurnError.staleCount { #expect(scenario == "stale") }
            #expect(!frame.committed)
            #expect(try await f.store.storyWorldBookEntries(sessionID: key).isEmpty)
            #expect(try await f.store.exportStoryVariables(sessionID: key).values["preview"] == nil)
            #expect(StoryTavernScriptState.snapshot(sessionID: key) == nil)
            #expect(StoryHostPromptInjectionStore.load(sessionID: key).isEmpty)
            #expect(try await f.store.storyTurns(sessionID: key).isEmpty)
        }
    }

    @MainActor
    @Test func browserScopeRejectsGlobalWritesAndStaleEditsAsOneBatch() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await create(f)
        let global = StoryWorldBookRecord(content: "全局")
        let local = StoryWorldBookRecord(sessionID: session.id, content: "本局")
        for row in [global, local] { try await f.store.saveStoryWorldBookEntry(row) }
        let frame = try await f.store.storyTavernHookWorkspace(for: session, requestID: UUID(), turns: [], rewindingLast: nil)
        var valid = local
        valid.content = "已编辑"
        #expect(throws: StoryTurnError.self) { try frame.saveEntries([valid, global], originals: [local]) }
        #expect(frame.entries == [global, local])
        try frame.saveEntries([valid], originals: [local])
        #expect(throws: StoryTurnError.self) { try frame.saveEntries([local], originals: [local]) }
        frame.upsertPrompts([.init(id: "test", content: "保留"), .init(id: "test", content: "删除", scope: "one")])
        frame.removePrompts(ids: [], scope: "one")
        let sealed = try frame.snapshot(sealing: true)
        #expect(sealed.value.prompts.map(\.content) == ["保留"])
        frame.variables["late"] = "ignored"
        #expect(frame.variables["late"] == nil)
        #expect(throws: StoryTurnError.self) { try frame.saveScriptData(["v": 1], key: "late") }
    }

    @Test func userStateFollowsTheOriginalUtteranceButNeverARewrittenAction() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let raw = Data(#"""
        {"user_name":"旅人","character_name":"渡夫"}
        {"name":"旧旅人","is_user":true,"mes":"  坐船\n","variables":[{"coins":7}]}
        {"name":"渡夫","is_user":false,"mes":"走。","swipes":["走。","等。"],"swipe_id":0,"variables":[{"go":true},{"go":false}]}
        """#.utf8)
        let room = try await f.store.importStoryChat(StoryChatJSONL.inspect(raw), title: "过河")
        let first = try #require(try await f.store.storyTurns(sessionID: room.id).last)
        let updated = try await f.service.replaceStoryMessageVariables(sessionID: room.id, expected: first, isUser: true,
                                                                        variablesJSON: Data(#"{"coins":5}"#.utf8))
        let other = try await f.service.selectStoryReply(1, sessionID: room.id, expected: updated)
        #expect(other.messageVariables(isUser: true)["coins"] as? Int == 5)
        #expect(other.messageVariables(isUser: false)["go"] as? Bool == false)
        let reroll = try await f.service.prepareStoryGeneration(session: room, expectedCount: 1, action: other.action,
            configuration: configuration(), replacingLatestTurnID: other.id)
        #expect(reroll.messages.contains { $0.role == "user" && $0.content.contains("旧旅人") && $0.content.hasSuffix("  坐船\n") })
        let again = try await f.service.runConfirmedStoryGeneration(reroll) { _, _ in "船刚离岸。" }
        #expect(again.action.utf8.elementsEqual("  坐船\n".utf8))
        let rewritten = try await f.service.prepareStoryGeneration(session: room, expectedCount: 1, action: "绕路",
            configuration: configuration(), replacingLatestTurnID: again.id)
        let next = try await f.service.runConfirmedStoryGeneration(rewritten) { _, _ in "岸边有桥。" }
        let current = try await f.service.replaceStoryMessageVariables(sessionID: room.id, expected: next, isUser: true,
                                                                        variablesJSON: Data(#"{"coins":9}"#.utf8))
        #expect(current.action == "绕路")
        let output = try await f.store.exportStoryChat(sessionID: room.id)
        let copy = try await f.store.importStoryChat(StoryChatJSONL.inspect(output), title: "再过河")
        let reloaded = try #require(try await f.store.storyTurns(sessionID: copy.id).last)
        #expect(reloaded.action == "绕路" && reloaded.messageVariables(isUser: true)["coins"] as? Int == 9)
        let previous = try await f.service.selectStoryReply(2, sessionID: copy.id, expected: reloaded)
        #expect(previous.action.utf8.elementsEqual(other.action.utf8) && previous.playerName == "旧旅人")
        #expect(previous.messageVariables(isUser: true)["coins"] as? Int == 5)
        let original = try await f.service.selectStoryReply(0, sessionID: copy.id, expected: previous)
        #expect(original.action == other.action && original.messageVariables(isUser: false)["go"] as? Bool == true)
    }

    @Test func dialogueExportDropsInvisiblePayloadAndOtherSwipesDoNotInheritActiveMedia() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let raw = Data(#"""
        {"user_name":"访客","character_name":"青","chat_metadata":{"variables":{"secret":"SECRET"}}}
        {"name":"旁观者","is_system":true,"mes":"SECRET"}
        {"name":"访客","is_user":true,"mes":"敲门","variables":[{"v":"SECRET"}]}
        {"name":"青","mes":"<think>SECRET</think>欢迎。<JSONPatch>SECRET</JSONPatch><script>SECRET</script>","swipe_id":0,"swipes":["<think>SECRET</think>欢迎。<JSONPatch>SECRET</JSONPatch><script>SECRET</script>","候选"],"swipe_info":[{},{"opaque":7}],"extra":{"image":"SECRET","reasoning":"SECRET"},"gen_started":"SECRET"}
        """#.utf8)
        let room = try await f.store.importStoryChat(StoryChatJSONL.inspect(raw), title: "门")
        let visible = try await f.store.exportStoryChat(sessionID: room.id, mode: .visibleDialogue)
        let text = String(decoding: visible, as: UTF8.self)
        #expect(!text.contains("SECRET") && !text.contains("候选") && !text.contains("swipe"))
        #expect(try StoryChatJSONL.inspect(visible).messages.map(\.text) == ["敲门", "欢迎。"])
        let active = try #require(try await f.store.storyTurns(sessionID: room.id).last)
        _ = try await f.service.selectStoryReply(1, sessionID: room.id, expected: active)
        let export = try await f.store.exportStoryChat(sessionID: room.id)
        let reply = try #require(try StoryChatJSONL.inspect(export).messages.last)
        let row = try StoryChatJSONL.object(reply.bytes)
        #expect(row["gen_started"] == nil && (row["extra"] as? [String: Any])?["image"] == nil)
        #expect(try StoryChatJSONL.object(reply.info[1])["opaque"] as? Int == 7)
    }

    @Test func analysisMarkupInsidePatchValuesRemainsLiteral() throws {
        let payload = #"[{"op":"add","path":"/quote","value":"<Analyze>原样保留</Analyze>"}]"#
        let bare = "<JSONPatch>" + payload + "</JSONPatch>"
        let wrapped = "<UpdateVariable><Analysis>说明</Analysis>" + bare + "</UpdateVariable>"
        #expect(StoryMessagePatch.blocks(in: bare) == [payload])
        #expect(StoryMessagePatch.blocks(in: wrapped) == [payload])
        let literal = #"[{"op":"add","path":"/quote","value":"<span hidden>原样保留</span>"}]"#
        let patch = "<JSONPatch>" + literal + "</JSONPatch>"
        let update = "<UpdateVariable><Analysis>说明</Analysis>" + patch + "</UpdateVariable>"
        #expect(StoryMessagePatch.blocks(in: patch) == [literal])
        #expect(StoryMessagePatch.blocks(in: update) == [literal])
        let example = "<span hidden>" + patch + "</span><div>" + update + "</div>"
        #expect(StoryMessagePatch.blocks(in: example).isEmpty)
        #expect(StoryMessagePatch.blocks(in: example + update) == [literal])
        #expect(StoryFrontendBlockParser.narrativeProse(in: "正文" + update) == "正文")
    }

    @Test func messagePatchValuesAndAuthorScriptsKeepSeparateMarkupBoundaries() {
        let data = #"[{"op":"add","path":"/quote","value":"<think>原文</think><html>标签</html><code>样例</code>"}]"#
        let patch = "<JSONPatch>\(data)</JSONPatch>"
        let example = "<script>let a='<think>'; let b='\(patch)'</script>"
        let script = "<div class='example'></div>" + example
        let hidden = "<strong hidden>\(patch)</strong>"
        let text = "<think>真实思考</think>" + script + hidden + patch + "清晨"
        let parts = StoryThinkingExtractor.extract(from: text, allowUnclosed: true)
        #expect(parts.thinking == "真实思考" && parts.prose == script + hidden + patch + "清晨")
        #expect(StoryMessagePatch.blocks(in: text) == [data])
        #expect(StoryMessagePatch.blocks(in: "<code>\(patch)</code>").isEmpty)
        #expect(StoryFrontendBlockParser.narrativeProse(in: text) == "清晨")
        #expect(StoryFrontendBlockParser.split(patch) == [.prose(patch)])
        #expect(StoryFrontendBlockParser.split(script) == [.html(script)])
    }

    // A page may build HTML from a string. Only the scene after that
    // page can provide a draft or an actual message-variable update.
    @Test func authorExamplesCannotCloseTheirHostOrActivateNativeDirectives() {
        let demo = #"<JSONPatch>[{"op":"add","path":"/sample","value":1}]</JSONPatch><choices>1. 示例动作</choices>"#
        let data = #"[{"op":"add","path":"/actual","value":"<script>字面值"}]"#
        let next = "<JSONPatch>\(data)</JSONPatch>潮声渐近。\n1. 等待\n2. 倾听"
        let documents = [
            "<div><script>const closing='</div>\(demo)';</script>面板</div>",
            "<div><script>const opening='<div>';</script>面板</div>",
            "<div><p data-label='</div>\(demo)'>说明</p></div>",
            "<html><body><script>const closing='</html>\(demo)'</script></body></html>"
        ]
        for html in documents {
            #expect(StoryFrontendBlockParser.split(html + next) == [.html(html), .prose(next)])
        }
        for example in documents + [
            "<pre><code><span hidden>注释</span>\(demo)</code></pre>",
            "<p title='\(demo)'>提示</p>",
            "<choices hidden>1. 示例动作</choices>"
        ] {
            let text = example + next
            #expect(StoryActionSuggestions.extractSmallBlock(from: text).prose == text)
            #expect(StoryActionSuggestions.choices(for: text) == ["等待", "倾听"])
            #expect(StoryMessagePatch.blocks(in: text) == [data])
            let spoken = StoryFrontendBlockParser.narrativeProse(in: text)
            #expect(spoken.contains("潮声渐近") && !spoken.contains("示例动作"))
        }
        #expect(StoryActionSuggestions.choices(for: "序幕<choices>尚未收全\n1. 等待").isEmpty)
    }

    @Test func concurrentGlobalMergesRetainUnrelatedKeysAndNeverResurrectDeletes() throws {
        let suite = UUID().uuidString
        let storage = try #require(UserDefaults(suiteName: suite))
        defer { storage.removePersistentDomain(forName: suite) }
        let old = ["shared": "one", "drop": "gone", "edited": "same"]
        StoryGlobalVariablesStore.save(["other": "two", "shared": "newer", "drop": "gone"], defaults: storage)
        let ok = StoryGlobalVariablesStore.mergeIfUnchanged(["shared": "mine", "added": "three", "edited": "mine"],
                                                            original: old, defaults: storage)
        #expect(!ok)
        #expect(StoryGlobalVariablesStore.load(defaults: storage) == ["shared": "newer", "other": "two", "added": "three"])
        #expect(StoryGlobalVariablesStore.mergeIfUnchanged(["new": "four"], original: [:], defaults: storage))
        #expect(StoryGlobalVariablesStore.load(defaults: storage)["new"] == "four")
    }

    @MainActor
    @Test func browserAndPromptMacrosShareGlobalValuesWithoutClobberingAConcurrentChat() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await create(f)
        let global = "story_test_" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let hiddenKey = "local-" + room.id.uuidString
        defer {
            StoryGlobalVariablesStore.set(nil, forKey: global)
            StoryGlobalVariablesStore.set(nil, forKey: hiddenKey)
        }
        StoryGlobalVariablesStore.set("original", forKey: global)
        try await f.store.importStoryVariables(.init(sessionID: room.id, values: ["deleted": "start"]))
        let work = try await f.store.storyTavernHookWorkspace(for: room, requestID: UUID(), turns: [], rewindingLast: nil)
        work.globalVariables[global] = "frombrowser"
        work.variables["weather"] = "rain"
        let json = """
        {"prompts":[{"identifier":"main","role":"system","content":"SHARED={{getglobalvar::\(global)}} {{setglobalvar::\(global)::prompt}} {{setvar::deleted::prompt}} {{setvar::weather::cold}}"},
                    {"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"main","enabled":true},{"identifier":"chatHistory","enabled":true}]}]}
        """
        let preset = try StoryPresetParser.parse(Data(json.utf8), fallbackName: "全局")
        var options = StoryTavernConfiguration()
        options.webHookRequestID = work.requestID
        options.hookWorkspace = work
        let draft = try await f.service.prepareStoryGeneration(session: room, expectedCount: 0, action: "启程",
                                                               configuration: configuration(), preset: preset, tavern: options)
        #expect(draft.messages.contains { $0.content.contains("SHARED=frombrowser") })
        #expect(draft.globalVariableUpdates[global] == "prompt" && StoryGlobalVariablesStore.get(global) == "original")
        let first = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in
            StoryGlobalVariablesStore.set("other_chat", forKey: global)
            await MainActor.run {
                work.globalVariables[global] = "late"
                work.variables["weather"] = "after"
                work.variables.removeValue(forKey: "deleted")
            }
            return "马车来了。"
        }
        #expect(StoryGlobalVariablesStore.get(global) == "other_chat")
        #expect(work.committed && work.needsGlobalRefresh)
        let values = try await f.store.exportStoryVariables(sessionID: room.id)
        #expect(values.values["weather"] == "after" && values.values["deleted"] == nil)
        StoryGlobalVariablesStore.set("future", forKey: hiddenKey)
        let rewind = try await f.store.storyTavernHookWorkspace(for: room, requestID: UUID(), turns: [], rewindingLast: first.id)
        #expect(rewind.globalVariables[global] == "other_chat" && rewind.globalVariables[hiddenKey] == nil)
        #expect(rewind.variables["deleted"] == "start" && rewind.variables["weather"] == nil)
        rewind.cancel()
    }

    @Test func extensionMetadataPreservesOpaqueHeaderAndDoesNotOwnManagedValues() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let chat = Data(#"""
        {"chat_metadata":{"variables":{"coins":5},"world_info":"地图","note_prompt":"北门","x":{"count":1,"token":"HIDDEN"},"untouched":[true,null,"甲"]}}
        {"name":"青","mes":"旧","swipe_id":1,"swipes":["另一个","旧"],"extra":{"hint":"ok","authorization":"HIDDEN"},"send_date":"昨日","variables":[{"v":"A"},{"v":"B"}]}
        """#.utf8)
        let session = try await f.store.importStoryChat(StoryChatJSONL.inspect(chat), title: "夜")
        let first = try await f.store.storyTavernMetadata(sessionID: session.id)
        let original = try StoryChatJSONL.object(first.json)
        #expect(original["variables"] == nil && original["world_info"] == nil)
        #expect(original["note_prompt"] as? String == "北门")
        #expect(!String(decoding: first.json, as: UTF8.self).contains("HIDDEN"))
        var changed = original
        changed["x"] = ["count": 2, "token": "UNTRUSTED"] as [String: Any]
        changed["variables"] = ["coins": 0]
        changed["world_info"] = "不应替换"
        changed.removeValue(forKey: "note_prompt")
        changed["catgod_oracle"] = ["picked": ["first", "next"]]
        let input = try StoryChatJSONL.bytes(changed)
        let saved = try await f.store.saveStoryTavernMetadata(input, replacing: first)
        #expect(saved != first && saved.tipID == first.tipID)
        await #expect(throws: StoryTurnError.self) {
            try await f.store.saveStoryTavernMetadata(Data("{}".utf8), replacing: first)
        }
        await #expect(throws: StoryTurnError.self) {
            try await f.store.saveStoryTavernMetadata(Data("[]".utf8), replacing: saved)
        }
        let fresh = try LibraryStore(root: f.managed)
        #expect(try await fresh.storyTavernMetadata(sessionID: session.id) == saved)
        let data = try await fresh.exportStoryChat(sessionID: session.id)
        let header = try StoryChatJSONL.object(StoryChatJSONL.inspect(data).header)
        let metadata = try #require(header["chat_metadata"] as? [String: Any])
        #expect(metadata["world_info"] as? String == "地图" && metadata["note_prompt"] == nil)
        #expect((metadata["variables"] as? [String: Int])?["coins"] == 5)
        #expect((metadata["x"] as? [String: Any])?["token"] as? String == "HIDDEN")
        #expect((metadata["x"] as? [String: Any])?["count"] as? Int == 2)
        #expect(metadata["catgod_oracle"] != nil && (metadata["untouched"] as? [Any])?.count == 3)
        #expect(!String(decoding: data, as: UTF8.self).contains("UNTRUSTED"))
        let turns = try await fresh.storyTurns(sessionID: session.id)
        let rows = StoryTavernChatProjection.json(turns: turns, name1: "甲", name2: "乙")
        let objects = try #require(JSONSerialization.jsonObject(with: Data(rows.utf8)) as? [[String: Any]])
        #expect(objects.first?["swipe_id"] as? Int == 1 && objects.first?["send_date"] as? String == "昨日")
        #expect((objects.first?["data"] as? [String: String])?["v"] == "B")
        #expect((objects.first?["extra"] as? [String: String])?["hint"] == "ok")
        #expect(!rows.contains("HIDDEN") && !rows.contains("另一个"))
    }

    @MainActor
    @Test func hookMetadataIsVersionedAcrossRerollForkAndStalePageWrites() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await create(f)
        let key = room.id
        let empty = try await f.store.storyTavernMetadata(sessionID: key)
        let seed = try await f.store.saveStoryTavernMetadata(Data(#"{"story":"before"}"#.utf8), replacing: empty)
        let a = try await f.store.storyTavernHookWorkspace(for: room, requestID: UUID(), turns: [], rewindingLast: nil)
        let one = Data(#"{"story":"one"}"#.utf8)
        let two = Data(#"{"story":"two"}"#.utf8)
        _ = try a.saveMetadata(one, replacing: seed)
        #expect(throws: StoryTurnError.self) { try a.saveMetadata(two, replacing: seed) }
        #expect(try await f.store.storyTavernMetadata(sessionID: key) == seed)
        var settings = StoryTavernConfiguration()
        settings.hookWorkspace = a
        settings.webHookRequestID = a.requestID
        let first = try await f.service.prepareStoryGeneration(session: room, expectedCount: 0, action: "选一",
                                                               configuration: configuration(), tavern: settings)
        let reply = try await f.service.runConfirmedStoryGeneration(first) { _, _ in "一" }
        let live = try await f.store.storyTavernMetadata(sessionID: key)
        #expect(live.json == one && live.tipID == reply.id && a.committedMetadata == live)
        let b = try await f.store.storyTavernHookWorkspace(for: room, requestID: UUID(), turns: [], rewindingLast: reply.id)
        #expect(b.metadata == seed)
        _ = try b.saveMetadata(two, replacing: b.metadata)
        settings.hookWorkspace = b
        settings.webHookRequestID = b.requestID
        let redraw = try await f.service.prepareStoryGeneration(session: room, expectedCount: 1, action: "选二",
            configuration: configuration(), tavern: settings, replacingLatestTurnID: reply.id)
        let other = try await f.service.runConfirmedStoryGeneration(redraw) { _, _ in "二" }
        #expect(try await f.store.storyTavernMetadata(sessionID: key).json == two)
        let child = try await f.service.forkStory(sessionID: key, after: 0, expectedCount: 1)
        #expect(try await f.store.storyTavernMetadata(sessionID: child.id).json == seed.json)
        let restored = try await f.service.selectStoryReply(0, sessionID: key, expected: other)
        let after = try await f.store.storyTavernMetadata(sessionID: key)
        #expect(after.json == one && after.tipID == restored.id && after.tipID != live.tipID)
        do {
            _ = try await f.store.saveStoryTavernMetadata(two, replacing: live)
            Issue.record("A retired page wrote to a new instance of the same choice")
        } catch StoryTurnError.staleCount {}
        #expect(try await f.store.storyTavernMetadata(sessionID: key) == after)
    }

    // A pre-send processor annotates the current player message. Only the
    // accepted generation may publish it and the matching branch ledger.
    @MainActor
    @Test func pendingPlayerExtraAndMetadataCommitTogetherAfterAnExplicitRetry() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await create(f)
        let key = room.id
        let clean = try await f.store.storyTavernMetadata(sessionID: key)
        let empty = Data("{}".utf8)
        let first = Data(#"{"memo":{"page":1}}"#.utf8)
        let updated = Data(#"{"memo":{"page":2}}"#.utf8)
        let ledger = Data(#"{"ledger":"accepted"}"#.utf8)
        for interrupted in [true, false] {
            let id = UUID()
            let work = try await f.store.storyTavernHookWorkspace(for: room, requestID: id, turns: [],
                rewindingLast: nil, action: "等候")
            var options = StoryTavernConfiguration()
            options.hookWorkspace = work
            options.webHookRequestID = id
            let draft = try await f.service.prepareStoryGeneration(session: room, expectedCount: 0,
                action: "等候", configuration: configuration(), tavern: options)
            #expect(try await f.store.storyTurns(sessionID: key).isEmpty)
            do {
                _ = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in
                    try await work.savePendingExtra(first, replacing: empty, turnID: id)
                    try await work.savePendingExtra(updated, replacing: first, turnID: id)
                    _ = try await work.saveMetadata(ledger, replacing: clean)
                    if interrupted { throw CancellationError() }
                    return "雨停了。"
                }
                #expect(!interrupted)
            } catch is CancellationError {
                #expect(interrupted)
                work.cancel()
                #expect(try await f.store.storyTurns(sessionID: key).isEmpty)
                #expect(try await f.store.storyTavernMetadata(sessionID: key) == clean)
            }
            #expect(throws: StoryTurnError.self) { try work.savePendingExtra(empty, replacing: updated, turnID: id) }
        }
        let reopened = try LibraryStore(root: f.managed)
        let saved = try await reopened.storyTurns(sessionID: key)
        try #require(saved.count == 1)
        #expect(saved[0].userText == "等候" && saved[0].narration == "雨停了。")
        #expect(try await reopened.storyTavernMetadata(sessionID: key).json == ledger)
        let projection = StoryTavernChatProjection.json(turns: saved, name1: "访客", name2: "守门人")
        let rows = try #require(try JSONSerialization.jsonObject(with: Data(projection.utf8)) as? [[String: Any]])
        let extra = try #require(rows.first?["extra"] as? [String: Any])
        #expect(try StoryChatJSONL.bytes(extra) == updated)
        #expect((rows.last?["extra"] as? [String: Any])?["memo"] == nil)
        let roll = try await reopened.storyTavernHookWorkspace(for: room, requestID: UUID(), turns: [],
            rewindingLast: saved[0].id, action: "等候")
        #expect(throws: StoryTurnError.self) { try roll.savePendingExtra(empty, replacing: updated, turnID: roll.requestID) }
        #expect(try await reopened.storyTurns(sessionID: key) == saved)
    }

    @MainActor
    @Test func pendingExtraCannotCrossRequestsOrReplaceHiddenFields() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await create(f)
        let id = UUID()
        let work = try await f.store.storyTavernHookWorkspace(for: room, requestID: id, turns: [],
            rewindingLast: nil, action: "等候")
        let empty = Data("{}".utf8)
        let next = Data(#"{"flag":true}"#.utf8)
        let original = work.writeCheckpoint
        #expect(throws: StoryTurnError.self) { try work.savePendingExtra(next, replacing: empty, turnID: UUID()) }
        for rejected in [#"{"memo":{"apiKey":"private"}}"#, #"{"model":"other"}"#, #"{"type":"ooc"}"#] {
            #expect(throws: StoryTurnError.self) { try work.savePendingExtra(Data(rejected.utf8), replacing: empty, turnID: id) }
        }
        #expect(original == work.writeCheckpoint)
        try work.savePendingExtra(next, replacing: empty, turnID: id)
        #expect(original != work.writeCheckpoint)
        #expect(throws: StoryTurnError.self) { try work.savePendingExtra(empty, replacing: empty, turnID: id) }
        work.cancel()
        #expect(try await f.store.storyTurns(sessionID: room.id).isEmpty)
    }

    @MainActor
    @Test func pendingPlayerAndAcceptedLoreReachOneRequestBeforeAnyTranscriptWrite() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await create(f)
        let key = room.id
        defer { StoryHostPromptInjectionStore.save([], sessionID: key) }
        try await f.store.saveStoryRegexRule(.init(sessionID: key, name: "一次", pattern: "A", replacement: "AA", stage: .source))
        let accepted = StoryWorldBookRecord(sessionID: key, keywords: ["石桥"], content: "桥上有灯", groupName: "地形")
        try await f.store.saveStoryWorldBookEntry(accepted)
        try await f.store.saveStoryWorldBookEntry(.init(sessionID: key, keywords: ["柳树"], content: "无人"))
        try await f.store.saveStoryWorldBookEntry(.init(sessionID: key, content: "勿读", constant: true, enabled: false))
        try await f.store.saveStoryWorldBookEntry(.init(sessionID: key, content: "保密", constant: true, spoilerGuard: true))
        let work = try await f.store.storyTavernHookWorkspace(for: room, requestID: UUID(), turns: [], rewindingLast: nil, action: "A")
        #expect(work.sendsUserEvent && !work.hasChanges)
        #expect(work.pendingUser?.userText == "AA")
        try work.setPendingText("AA 石桥")
        #expect(work.hasChanges)
        let bytes = Data(#"{"bag":[8]}"#.utf8)
        try work.savePendingVariables(bytes, replacing: Data("{}".utf8))
        #expect(throws: StoryTurnError.self) { try work.savePendingVariables(bytes, replacing: Data("{}".utf8)) }
        work.setWorldInfoHandler { [weak work] json in
            let active = try #require(work)
            let rows = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
            #expect(rows.count == 1)
            #expect(rows.first?["id"] as? String == accepted.id)
            #expect(rows.first?["world"] as? String == "地形")
            #expect(rows.first?["content"] as? String == "桥上有灯")
            #expect(throws: StoryTurnError.self) { try active.setPendingText("来迟了") }
            active.variables["activation"] = "stone"
            active.upsertPrompts([.init(id: "lamp", content: "灯已点亮")])
        }
        var options = StoryTavernConfiguration()
        options.hookWorkspace = work
        options.webHookRequestID = work.requestID
        let draft = try await f.service.prepareStoryGeneration(session: room, expectedCount: 0, action: "A",
            configuration: configuration(), preset: nil, tavern: options)
        #expect(draft.projectedPlayerMessage && draft.currentPlayerInput == "AA 石桥")
        #expect(draft.messages.filter { $0.role == "user" && $0.content == "AA 石桥" }.count == 1)
        #expect(draft.messages.contains { $0.content.contains("桥上有灯") })
        #expect(draft.messages.contains { $0.content.contains("灯已点亮") })
        let payload = try #require(try JSONSerialization.jsonObject(with: draft.body) as? [String: Any])
        let sent = try #require(payload["messages"] as? [[String: Any]])
        #expect(sent.filter { ($0["content"] as? String)?.contains("灯已点亮") == true }.count == 1)
        #expect(StoryHostPromptInjectionStore.load(sessionID: key).isEmpty)
        #expect(draft.initialToolState.variables["activation"] == "stone")
        #expect(try await f.store.storyTurns(sessionID: key).isEmpty)
        #expect(try await f.store.exportStoryVariables(sessionID: key).values.isEmpty)
        let reply = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "桥边有人。" }
        #expect(reply.id == work.requestID && reply.userText == "AA 石桥")
        #expect(reply.messageVariablesJSON(isUser: true) == bytes)
        #expect(try await f.store.exportStoryVariables(sessionID: key).values["activation"] == "stone")
        #expect(StoryHostPromptInjectionStore.load(sessionID: key).map(\.content) == ["灯已点亮"])
        let reroll = try await f.store.storyTavernHookWorkspace(for: room, requestID: UUID(), turns: [],
            rewindingLast: reply.id, action: reply.action)
        #expect(!reroll.sendsUserEvent && reroll.pendingUser?.playerName == reply.playerName)
        #expect(reroll.pendingUser?.messageVariablesJSON(isUser: true) == bytes)
        #expect(reroll.pendingUser?.userText == reply.userText)
        options.hookWorkspace = reroll
        options.webHookRequestID = reroll.requestID
        options.generationType = .swipe
        let next = try await f.service.prepareStoryGeneration(session: room, expectedCount: 1, action: reply.action,
            configuration: configuration(), preset: nil, tavern: options, replacingLatestTurnID: reply.id)
        #expect(next.currentPlayerInput == "AA 石桥")
        reroll.cancel()
        #expect(try await f.store.storyTurns(sessionID: key) == [reply])
    }

    @MainActor
    @Test func filteredInputAndEmptyLoreDoNotBroadcastPhantomMessages() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await create(f)
        let key = room.id
        try await f.store.saveStoryRegexRule(.init(sessionID: key, name: "删除标记", pattern: "空行", replacement: "", stage: .source))
        try await f.store.saveStoryWorldBookEntry(.init(sessionID: key, keywords: ["空行"], content: "不应激活"))
        let work = try await f.store.storyTavernHookWorkspace(for: room, requestID: UUID(), turns: [], rewindingLast: nil, action: "空行")
        #expect(work.pendingUser == nil && !work.sendsUserEvent)
        work.setWorldInfoHandler { _ in Issue.record("No public entry was activated") }
        var options = StoryTavernConfiguration()
        options.hookWorkspace = work
        options.webHookRequestID = work.requestID
        let draft = try await f.service.prepareStoryGeneration(session: room, expectedCount: 0, action: "空行",
            configuration: configuration(), preset: nil, tavern: options)
        #expect(!draft.projectedPlayerMessage && draft.currentPlayerInput.isEmpty)
        #expect(!draft.messages.contains { $0.content.contains("不应激活") })
        work.cancel()
        #expect(try await f.store.storyTurns(sessionID: key).isEmpty)
    }

    @Test func nativeSourcePipelineFeedsTheSameWorldInfoAndRunsOnlyOnce() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await create(f)
        try await f.store.saveStoryRegexRule(.init(sessionID: room.id, name: "一次", pattern: "桥", replacement: "石桥", stage: .source))
        let entry = StoryWorldBookRecord(sessionID: room.id, keywords: ["石桥"], content: "立着石碑")
        try await f.store.saveStoryWorldBookEntry(entry)
        let draft = try await f.service.prepareStoryGeneration(session: room, expectedCount: 0, action: "桥",
            configuration: configuration(), preset: nil)
        #expect(draft.currentPlayerInput == "石桥")
        #expect(draft.worldBookEvidence.first { $0.recordID == entry.id }?.reason == .accepted)
        #expect(draft.messages.contains { $0.content.contains("立着石碑") })
        let reply = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "有旧字。" }
        let next = try await f.service.prepareStoryGeneration(session: room, expectedCount: 1, action: reply.action,
            configuration: configuration(), preset: nil, replacingLatestTurnID: reply.id)
        #expect(next.currentPlayerInput == "石桥")
    }

    // Changing candidates in a child branch must neither move the active
    // image to its sibling nor discard it when the original slot is opaque.
    @Test func incompleteSwipeInfoKeepsMediaOnItsCandidateAcrossForkAndArchive() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        for suffix in ["", ",null", #","future""#] {
            let source = Data(#"""
            {"user_name":"舟","character_name":"青"}
            {"name":"舟","is_user":true,"mes":"开灯","variables":[{"shared":9}]}
            {"name":"青","mes":"亮","swipe_id":1,"swipes":["暗","亮"],"swipe_info":[{"extra":{"image":"dark.png"}}\#(suffix)],"extra":{"image":"bright.png","vendor":8},"send_date":"today","gen_started":"start","gen_finished":"end","variables":[{"v":0},{"v":1},{"tail":5}]}
            """#.utf8)
            let file = try StoryChatJSONL.inspect(source)
            let room = try await f.store.importStoryChat(file, title: "灯")
            let parent = try #require(try await f.store.storyTurns(sessionID: room.id).last)
            let fork = try await f.service.forkStory(sessionID: room.id, after: 1, expectedCount: 1)
            let reopened = try LibraryStore(root: f.managed)
            let child = try #require(try await reopened.storyTurns(sessionID: fork.id).last)
            let dark = try await f.service.selectStoryReply(0, sessionID: fork.id, expected: child)
            #expect(dark.narration == "暗" && dark.messageVariables(isUser: false)["v"] as? Int == 0)
            let saved = try await reopened.exportStoryChat(sessionID: fork.id)
            let archive = try StoryChatJSONL.inspect(saved)
            let reply = try #require(archive.messages.last)
            let row = try StoryChatJSONL.object(reply.bytes)
            #expect((row["extra"] as? [String: Any])?["image"] as? String == "dark.png")
            #expect(row["gen_started"] == nil && row["gen_finished"] == nil)
            #expect(reply.selected == 0 && reply.swipes == ["暗", "亮"])
            if !suffix.isEmpty {
                #expect(reply.info.last == file.messages.last?.info.last)
                #expect(reply.contexts[1] != nil)
                // An external editor may replace the sibling text but leave
                // our optional context in place. Never reattach the old image.
                let line = try #require(saved.split(separator: UInt8(10)).last)
                var updated = try StoryChatJSONL.object(Data(line))
                let contexts = updated[StoryChatSwipeContext.key] as? [String: [String: Any]]
                let fields = contexts?["1"]?["swipe_fields"] as? [String: Any]
                #expect((fields?["extra"] as? [String: Any])?["image"] as? String == "bright.png")
                updated["swipes"] = ["暗", "别的回复"]
                let changed = try StoryChatJSONL.inspect(StoryChatJSONL.bytes(updated))
                let changedReply = try #require(changed.messages.last)
                #expect(changedReply.selected == 0 && changedReply.swipes == ["暗", "别的回复"])
                #expect(changedReply.contexts[1] == nil && changedReply.info.last == reply.info.last)
            }
            let tail = try StoryChatJSONL.object(reply.variables?.last)
            #expect(tail["tail"] as? Int == 5)
            for mode in [StoryChatExportMode.visibleDialogue, .withHearing] {
                let text = String(decoding: try await reopened.exportStoryChat(sessionID: fork.id, mode: mode), as: UTF8.self)
                #expect(!text.contains("bright.png") && !text.contains("swipe_fields") && !text.contains("vendor"))
            }
            let copy = try await reopened.importStoryChat(archive, title: "回读")
            let current = try #require(try await reopened.storyTurns(sessionID: copy.id).last)
            let restored = try await f.service.selectStoryReply(1, sessionID: copy.id, expected: current)
            let bright = try StoryChatJSONL.object(restored.envelope?.originalReply)
            let fields = try #require(bright["extra"] as? [String: Any])
            #expect(fields["image"] as? String == "bright.png" && fields["vendor"] as? Int == 8)
            #expect(bright["send_date"] as? String == "today")
            #expect(bright["gen_started"] as? String == "start" && bright["gen_finished"] as? String == "end")
            #expect(restored.messageVariables(isUser: false)["v"] as? Int == 1)
            #expect(restored.messageVariables(isUser: true)["shared"] as? Int == 9)
            #expect(try await reopened.storyTurns(sessionID: room.id).last == parent)
            #expect(try await reopened.storyTurns(sessionID: fork.id).last == dark)
        }
    }

    @Test func loneSwipeIDDoesNotReplaceAuthorMetadataWithASyntheticList() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let source = try StoryChatJSONL.inspect(Data(#"""
        {"name":"舟","mes":"灯","swipe_id":0,"swipe_info":[{"opaque":9,"extra":{"image":"lamp.png"}}]}
        """#.utf8))
        let room = try await f.store.importStoryChat(source, title: "灯")
        let data = try await f.store.exportStoryChat(sessionID: room.id)
        let saved = try StoryChatJSONL.inspect(data)
        let row = try StoryChatJSONL.object(saved.messages.last?.bytes)
        #expect(row["swipe_id"] as? Int == 0 && row["swipes"] == nil)
        let metadata = try #require(row["swipe_info"] as? [[String: Any]])
        #expect(metadata.count == 1 && metadata.first?["opaque"] as? Int == 9)
        #expect((metadata.first?["extra"] as? [String: Any])?["image"] as? String == "lamp.png")
    }

    @Test func newerRowMetadataSurvivesSelectingAnotherSwipeAndReimporting() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let source = Data(#"""
        {"user_name":"舟","character_name":"青"}
        {"name":"青","mes":"新版","swipe_id":1,"swipes":["第一稿","新版"],"extra":{"image":"new","latest":true},"gen_finished":"today","swipe_info":[{"extra":{"image":"first"}},{"opaque":7,"extra":{"image":"stale","preserved":4},"gen_started":"yesterday","gen_finished":"stale"}]}
        """#.utf8)
        let session = try await f.store.importStoryChat(StoryChatJSONL.inspect(source), title: "校正")
        let active = try #require(try await f.store.storyTurns(sessionID: session.id).last)
        let earlier = try await f.service.selectStoryReply(0, sessionID: session.id, expected: active)
        #expect(earlier.narration == "第一稿")
        let saved = try await f.store.exportStoryChat(sessionID: session.id)
        let file = try StoryChatJSONL.inspect(saved)
        let row = try #require(file.messages.last)
        #expect(row.selected == 0)
        let old = try StoryChatJSONL.object(row.info.first)
        #expect((old["extra"] as? [String: String])?["image"] == "first")
        let current = try StoryChatJSONL.object(row.info.last)
        #expect(current["opaque"] as? Int == 7)
        #expect(current["gen_finished"] as? String == "today" && current["gen_started"] as? String == "yesterday")
        let extra = try #require(current["extra"] as? [String: Any])
        #expect(extra["image"] as? String == "new" && extra["preserved"] as? Int == 4 && extra["latest"] as? Bool == true)
        let again = try await f.store.importStoryChat(file, title: "回读")
        let first = try #require(try await f.store.storyTurns(sessionID: again.id).last)
        let second = try await f.service.selectStoryReply(1, sessionID: again.id, expected: first)
        let restored = try StoryChatJSONL.object(second.envelope?.originalReply)
        #expect((restored["extra"] as? [String: Any])?["image"] as? String == "new")
    }

    @Test func modelWindowDrivesPromptLimitsWithAndWithoutAPreset() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await create(f)
        var config = try configuration()
        config.runtime.contextWindow = 1024
        config.runtime.defaultMaxTokens = 128
        config.runtime.contextTurnLimit = 2
        let rows = (1...3).map { sequence in
            StoryTurn(id: UUID(), sequence: sequence, action: "敲门",
                      narration: sequence == 2 ? String(repeating: "旧", count: 1500) : "雨停")
        }
        let noPreset = try StoryGenerationBuilder.prepare(session: session, turns: rows, preset: nil, action: "雨声",
                                                           configuration: config)
        let report = noPreset.contextReport
        #expect(report.limit == 1024 && report.modelContextOverride && report.availableInput == 896)
        #expect(report.earlierThanWindow == [1] && report.trimmedToFit == [2])
        #expect(report.omittedSequences == [1, 2] && !report.exceedsEstimate)
        #expect(report.totals.map(\.tokens).reduce(0, +) == report.estimatedInput)
        #expect(noPreset.messages.contains { $0.turnSequence == 3 })
        let fixture = #"""
        {"prompts":[{"identifier":"main","role":"system","content":"B={{maxContext}} R={{maxResponseTokens}} P={{maxPrompt}}"},
                    {"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"main","enabled":true},{"identifier":"chatHistory","enabled":true}]}],
         "openai_max_context":4096,"openai_max_tokens":256}
        """#
        let preset = try StoryPresetParser.parse(Data(fixture.utf8), fallbackName: "窗口")
        let override = try StoryGenerationBuilder.prepare(session: session, turns: rows, preset: preset, action: "雨声", configuration: config)
        #expect(override.messages.contains { $0.content.contains("B=1024 R=256 P=768") })
        #expect(override.contextReport.limit == 1024 && override.contextReport.responseReserved == 256)
        let numbers = try StoryTavernTokenLimits(runtime: config.runtime, preset: preset)
        #expect(numbers.context == 1024 && numbers.response == 256)
        let payload = try #require(try JSONSerialization.jsonObject(with: override.body) as? [String: Any])
        #expect(payload["openai_max_context"] == nil && payload["contextWindow"] == nil)
        config.runtime.contextWindow = nil
        let inherited = try StoryGenerationBuilder.prepare(session: session, turns: rows, preset: preset, action: "雨声", configuration: config)
        #expect(inherited.messages.contains { $0.content.contains("B=4096 R=256 P=3840") })
        #expect(inherited.contextReport.limit == 4096 && !inherited.contextReport.modelContextOverride)
        #expect(inherited.contextReport.earlierThanWindow == [1] && inherited.contextReport.trimmedToFit.isEmpty)
        config.runtime.contextWindow = Int.max
        config.runtime.defaultMaxTokens = Int.max
        let full = try StoryRequestParameters(runtime: config.runtime, preset: nil)
        #expect(full.promptBudget == 0)
    }

    @Test func mergedSystemContentIsCountedOnceInThePreview() {
        let parts = [
            StoryModelMessage(role: "system", content: "角色").attributed(.character),
            StoryModelMessage(role: "system", content: "地点").attributed(.worldBook),
            StoryModelMessage(role: "user", content: "开门").attributed(.currentInput)
        ]
        let merged = StoryModelMessage.mergeAdjacentSystemMessages(parts)
        let report = StoryContextBudget.report(merged, limit: 6, reserved: 7, tools: 8, omissions: [])
        #expect(report.totals.map(\.tokens).reduce(0, +) == report.estimatedInput)
        #expect(report.totals.contains { $0.label == "合并的系统消息" && $0.tokens == report.messageTokens[0] })
        #expect(report.totals.contains { $0.label == "工具定义" && $0.tokens == 8 })
        #expect(report.exceedsEstimate && report.availableInput == 0)
    }

    @MainActor
    @Test func rerollWorkspacePublishesSharedPlayerVariablesOnlyForTheReplayedLine() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let raw = Data(#"""
        {"user_name":"旅人","character_name":"渡夫"}
        {"name":"旅人","is_user":true,"mes":"坐船","variables":[{"coins":7}]}
        {"name":"渡夫","is_user":false,"mes":"走。","swipes":["走。","等。"],"swipe_id":0,"variables":[{"go":true},{"go":false}]}
        """#.utf8)
        let room = try await f.store.importStoryChat(StoryChatJSONL.inspect(raw), title: "船票")
        let initial = try #require(try await f.store.storyTurns(sessionID: room.id).last)
        let rewrite = try await f.service.prepareStoryGeneration(session: room, expectedCount: 1, action: "绕路",
            configuration: configuration(), preset: nil, replacingLatestTurnID: initial.id)
        let newLine = try await f.service.runConfirmedStoryGeneration(rewrite) { _, _ in "那边有桥。" }
        let independent = Data(#"{"coins":11}"#.utf8)
        let edited = try await f.service.replaceStoryMessageVariables(sessionID: room.id, expected: newLine,
            isUser: true, variablesJSON: independent)
        let active = try await f.service.selectStoryReply(0, sessionID: room.id, expected: edited)
        let work = try await f.store.storyTavernHookWorkspace(for: room, requestID: UUID(), turns: [],
            rewindingLast: active.id, action: active.action)
        let changed = Data(#"{"coins":3}"#.utf8)
        try work.savePendingVariables(changed, replacing: Data(#"{"coins":7}"#.utf8))
        var options = StoryTavernConfiguration()
        options.hookWorkspace = work
        options.webHookRequestID = work.requestID
        options.generationType = .swipe
        let draft = try await f.service.prepareStoryGeneration(session: room, expectedCount: 1, action: active.action,
            configuration: configuration(), preset: nil, tavern: options, replacingLatestTurnID: active.id)
        #expect(try await f.store.storyTurns(sessionID: room.id) == [active])
        let rerolled = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "请上船。" }
        #expect(rerolled.messageVariablesJSON(isUser: true) == changed)
        let first = try await f.service.selectStoryReply(0, sessionID: room.id, expected: rerolled)
        #expect(first.messageVariablesJSON(isUser: true) == changed)
        #expect(first.messageVariables(isUser: false)["go"] as? Bool == true)
        let second = try await f.service.selectStoryReply(1, sessionID: room.id, expected: first)
        #expect(second.messageVariablesJSON(isUser: true) == changed)
        #expect(second.messageVariables(isUser: false)["go"] as? Bool == false)
        let separate = try await f.service.selectStoryReply(2, sessionID: room.id, expected: second)
        #expect(separate.action == "绕路" && separate.messageVariablesJSON(isUser: true) == independent)

        let file = try await f.store.exportStoryChat(sessionID: room.id)
        let copy = try await f.store.importStoryChat(StoryChatJSONL.inspect(file), title: "复查船票")
        var selected = try #require(try await f.store.storyTurns(sessionID: copy.id).last)
        #expect(selected.action == "绕路" && selected.messageVariablesJSON(isUser: true) == independent)
        for slot in [0, 1, 3] {
            selected = try await f.service.selectStoryReply(slot, sessionID: copy.id, expected: selected)
            #expect(selected.action == "坐船" && selected.messageVariablesJSON(isUser: true) == changed)
        }
    }

    @Test func earlierImportedForkDoesNotResurrectDeletedMetadataFromTheOriginalHeader() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let raw = Data(#"""
        {"user_name":"旅人","character_name":"渡夫","fileFlag":"kept","chat_metadata":{"note_prompt":"末幕","custom":{"ending":"靠岸"}}}
        {"name":"渡夫","is_user":false,"mes":"出发。"}
        {"name":"渡夫","is_user":false,"mes":"已到。"}
        """#.utf8)
        let room = try await f.store.importStoryChat(StoryChatJSONL.inspect(raw), title: "航线")
        let original = try await f.store.storyTavernMetadata(sessionID: room.id)
        let full = try await f.service.forkStory(sessionID: room.id, after: 2, expectedCount: 2)
        #expect(try await f.store.storyTavernMetadata(sessionID: full.id).json == original.json)
        let exported = try await f.store.exportStoryChat(sessionID: full.id)
        let header = try StoryChatJSONL.object(StoryChatJSONL.inspect(exported).header)
        let metadata = try #require(header["chat_metadata"] as? [String: Any])
        #expect(header["fileFlag"] as? String == "kept" && metadata["note_prompt"] as? String == "末幕")
        #expect((metadata["custom"] as? [String: String])?["ending"] == "靠岸")

        let empty = Data("{}".utf8)
        _ = try await f.store.saveStoryTavernMetadata(empty, replacing: original)
        for cut in [0, 1] {
            let child = try await f.service.forkStory(sessionID: room.id, after: cut, expectedCount: 2)
            #expect(try await f.store.storyTavernMetadata(sessionID: child.id).json == empty)
            let data = try await f.store.exportStoryChat(sessionID: child.id)
            // The opening-only fork has a header and no importable message.
            let childHeader = try StoryChatJSONL.object(Data(data.prefix { $0 != 10 }))
            let fields = try #require(childHeader["chat_metadata"] as? [String: Any])
            #expect(childHeader["fileFlag"] as? String == "kept")
            #expect(fields["note_prompt"] == nil && fields["custom"] == nil)
        }
        #expect(try await f.store.storyTavernMetadata(sessionID: room.id).json == empty)
        #expect(try await f.store.storyTavernMetadata(sessionID: full.id).json == original.json)
        // A real before-frame may deliberately inherit the import's header.
        let tip = try #require(try await f.store.storyTurns(sessionID: full.id).last)
        _ = try await f.service.writeStoryMessage("留下。", kind: .user, session: full, after: tip)
        let recorded = try await f.service.forkStory(sessionID: full.id, after: 2, expectedCount: 3)
        #expect(try await f.store.storyTavernMetadata(sessionID: recorded.id).json == original.json)
    }

    @Test func missingFrameRewindsDatedWorldBookAnalysisAndKeepsManualEdits() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let raw = Data(#"""
        {"user_name":"旅人","character_name":"渡夫"}
        {"name":"渡夫","is_user":false,"mes":"出发。"}
        {"name":"渡夫","is_user":false,"mes":"靠岸。","swipes":["靠岸。","返航。"],"swipe_id":0}
        """#.utf8)
        let room = try await f.store.importStoryChat(StoryChatJSONL.inspect(raw), title: "舟行")
        let turns = try await f.store.storyTurns(sessionID: room.id)
        let last = try #require(turns.last)
        let original = StoryWorldBookRecord(sessionID: room.id, keywords: ["河"], content: "渡口未定")
        let manual = StoryWorldBookRecord(sessionID: room.id, content: "待核对", constant: true)
        try await f.store.saveStoryWorldBookEntry(original)
        try await f.store.saveStoryWorldBookEntry(manual)
        let response = """
        {"entries":[{"id":"\(original.id)","keywords":["东岸"],"content":"东岸下船"},
                    {"id":"\(manual.id)","content":"自动整理"},{"content":"新添航线"}]}
        """
        _ = try await StoryBranchAnalysis.run(turn: last, interval: 2, sessionID: room.id, store: f.store,
            customPromptTemplate: nil, configuration: configuration()) { _, _ in response }
        let analyzed = try await f.store.storyWorldBookEntries(sessionID: room.id)
        var corrected = try #require(analyzed.first { $0.id == manual.id })
        corrected.content = "手写船规"
        try await f.store.saveStoryWorldBookEntry(corrected)
        let tip = try await f.store.storyWorldBookEntries(sessionID: room.id)
        #expect(Set(tip.map(\.content)) == ["东岸下船", "手写船规", "新添航线"])
        let child = try await f.service.forkStory(sessionID: room.id, after: 1, expectedCount: 2)
        let prefix = try await f.store.storyWorldBookEntries(sessionID: child.id)
        #expect(Set(prefix.map(\.content)) == ["渡口未定", "手写船规"])
        #expect(prefix.first { $0.content == original.content }?.keywords == original.keywords)
        #expect(try await f.store.storyWorldBookEntries(sessionID: room.id) == tip)

        let other = try await f.service.selectStoryReply(1, sessionID: room.id, expected: last)
        let alternative = try await f.store.storyWorldBookEntries(sessionID: room.id)
        #expect(Set(alternative.map(\.content)) == ["渡口未定", "手写船规"])
        let restored = try await f.service.selectStoryReply(0, sessionID: room.id, expected: other)
        #expect(try await f.store.storyWorldBookEntries(sessionID: room.id) == tip)
        try await f.service.deleteLatestStoryTurn(sessionID: room.id, turnID: restored.id, expectedCount: 2)
        #expect(try await f.store.storyWorldBookEntries(sessionID: room.id) == alternative)
    }
}
