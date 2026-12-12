import Foundation
import Testing
@testable import ReaderDomain

struct StoryHearingTests {
    private func config() throws -> StoryModelConfiguration {
        .init(endpoint: try #require(URL(string: "https://example.invalid/v1/chat/completions")), model: "offline")
    }

    private func scene(_ f: EPUBLibraryFixture, pure: Bool = true) async throws -> StorySession {
        var cast = StoryCast(playerName: "小满", characterName: "灯匠", isPureTavern: pure)
        cast.add(.init(name: "书童"))
        cast.add(.init(name: "客商"))
        return try await f.service.startStory(book: nil, roleKind: .original, roleName: "小满", premise: "雨夜",
                                               profile: cast.applying(to: .init()), title: "客栈")
    }

    private func secret(_ f: EPUBLibraryFixture, _ room: StorySession) async throws -> StoryTurn {
        let draft = try await f.service.prepareStoryGeneration(session: room, expectedCount: 0,
                                                               action: "PASS_KEY", configuration: config())
        return try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "HIDDEN_REPLY" }
    }

    @Test func hearsayReplacesBothSidesAndNeverChangesPlayerTranscript() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await scene(f)
        let tip = try await secret(f, room)
        var plan = try await f.service.storyHearingPlan(for: room)
        let absent = try #require(plan.members.first { $0.card.name == "书童" })
        let reporter = try #require(plan.members.first { $0.card.name == "客商" })
        let absentView = try #require(room.selectingGroupMember(absent.id))
        let hearsayView = try #require(room.selectingGroupMember(reporter.id))
        let user = try #require(plan.lines.first { $0.isUser })
        let reply = try #require(plan.lines.first { !$0.isUser })
        for line in plan.lines { plan.setHearing(.absent, for: absent.id, at: line) }
        plan.setHearing(.report("有人在门前"), for: reporter.id, at: user)
        plan.setHearing(.report("听说有人答话"), for: reporter.id, at: reply)
        let saved = try await f.service.saveStoryHearing(plan)
        let row = try #require(saved.first)
        #expect(row.id == tip.id && row.action == tip.action && row.narration == tip.narration)
        #expect(room.heardTurn(row) == row && room.hearingScopeKey(in: saved) == nil)
        let omitted = absentView.heardTurn(row)
        #expect(omitted.isSystem && omitted.action.isEmpty && omitted.narration.isEmpty)
        let projected = hearsayView.heardTurn(row)
        #expect(projected.isHearingProjection && projected.messageKind == .pair)
        #expect(projected.playerName == "转述" && projected.speakerName == "转述")
        #expect(projected.action == "【转述，非亲历】有人在门前")
        #expect(hearsayView.heardTurn(projected) == projected)
        #expect(hearsayView.hearingScopeKey(in: saved) != absentView.hearingScopeKey(in: saved))
        #expect(StoryVectorMemory.remoteProse(projected).isEmpty)
        let reopened = try LibraryStore(root: f.managed)
        let restored = try await reopened.storyTurns(sessionID: room.id)
        #expect(restored == saved)
        #expect(hearsayView.hearingScopeKey(in: saved) == hearsayView.hearingScopeKey(in: restored))
        let chat = try await reopened.exportStoryChat(sessionID: room.id)
        let json = String(decoding: chat, as: UTF8.self)
        #expect(json.contains(tip.action) && json.contains(tip.narration))
        #expect(!json.contains("有人在门前") && !json.contains("听说有人答话"))
        for current in [room, absentView, hearsayView] {
            let draft = try await f.service.prepareStoryGeneration(session: current, expectedCount: 1, action: "继续",
                                                                   configuration: config())
            let body = String(decoding: draft.body, as: UTF8.self)
            #expect(body.contains(tip.action) == (current.speakerID == room.speakerID))
            #expect(body.contains(tip.narration) == (current.speakerID == room.speakerID))
            #expect(body.contains("有人在门前") == (current.speakerID == reporter.id))
            #expect(body.contains("听说有人答话") == (current.speakerID == reporter.id))
        }
    }

    @Test func hearingSaveInvalidatesDraftAndDetectsConflictingEditors() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await scene(f)
        _ = try await secret(f, room)
        let actorID = try #require(room.speakerID)
        var plan = try await f.service.storyHearingPlan(for: room)
        let original = plan
        let line = try #require(plan.lines.last)
        plan.setHearing(.report("\t "), for: actorID, at: line)
        #expect(plan.hasEmptyReports)
        await #expect(throws: StoryTurnError.self) { try await f.service.saveStoryHearing(plan) }
        let old = try await f.service.prepareStoryGeneration(session: room, expectedCount: 1, action: "继续",
                                                             configuration: config())
        plan.setHearing(.absent, for: actorID, at: line)
        let saved = try await f.service.saveStoryHearing(plan)
        await #expect(throws: StoryTurnError.self) { try await f.service.saveStoryHearing(original) }
        await #expect(throws: StoryTurnError.self) {
            try await f.service.runConfirmedStoryGeneration(old) { _, _ in
                Issue.record("A stale request must not call a model")
                return "late"
            }
        }
        var options = StoryTavernConfiguration()
        options.generationType = .continue
        await #expect(throws: StoryGenerationError.self) {
            try await f.service.prepareStoryGeneration(session: room, expectedCount: 1, action: "",
                                                        configuration: config(), tavern: options)
        }
        #expect(try await f.store.storyTurns(sessionID: room.id) == saved)
    }

    @MainActor
    @Test func replayUsesHearsayBeforeHooksAndPreservesOriginalPlayerDataOnDisk() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await scene(f)
        let key = room.id
        let member = try #require(room.speakerID)
        _ = try await secret(f, room)
        var plan = try await f.service.storyHearingPlan(for: room)
        let user = try #require(plan.lines.first { $0.isUser })
        plan.setHearing(.report("楼下有灯"), for: member, at: user)
        let saved = try await f.service.saveStoryHearing(plan)
        let prior = try #require(saved.first)
        let work = try await f.store.storyTavernHookWorkspace(for: room, requestID: UUID(), turns: [],
                                                              rewindingLast: prior.id, action: prior.action)
        let pending = try #require(work.pendingUser)
        #expect(pending.action == "【转述，非亲历】楼下有灯" && !work.sendsUserEvent)
        #expect(throws: StoryTurnError.self) { try work.setPendingText("覆盖原话") }
        #expect(throws: StoryTurnError.self) {
            try work.savePendingVariables(Data(#"{"x":1}"#.utf8), replacing: pending.messageVariablesJSON(isUser: true))
        }
        var options = StoryTavernConfiguration()
        options.generationType = .swipe
        options.hookWorkspace = work
        options.webHookRequestID = work.requestID
        let draft = try await f.service.prepareStoryGeneration(session: room, expectedCount: 1, action: prior.action,
            configuration: config(), tavern: options, replacingLatestTurnID: prior.id)
        #expect(draft.currentPlayerInput == pending.action)
        #expect(!String(decoding: draft.body, as: UTF8.self).contains("PASS_KEY"))
        let next = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "他朝楼下望去" }
        #expect(next.action == prior.action)
        #expect(room.heardTurn(next).userText == pending.action)
        let restored = try await f.service.selectStoryReply(0, sessionID: key, expected: next)
        #expect(room.heardTurn(restored).userText == pending.action)
        var changed = try await f.service.storyHearingPlan(for: room)
        let edited = try #require(changed.lines.first { $0.isUser })
        changed.setHearing(.absent, for: member, at: edited)
        let rows = try await f.service.saveStoryHearing(changed)
        let masked = try #require(rows.first)
        let other = try await f.service.selectStoryReply(1, sessionID: key, expected: masked)
        #expect(room.heardTurn(other).userText == nil && other.userText == prior.userText)
        var offline = StoryTavernConfiguration()
        offline.generationType = .regenerate
        let empty = try await f.service.prepareStoryGeneration(session: room, expectedCount: 1, action: other.action,
            configuration: config(), tavern: offline, replacingLatestTurnID: other.id)
        #expect(empty.currentPlayerInput.isEmpty)
        #expect(!String(decoding: empty.body, as: UTF8.self).contains("PASS_KEY"))
        let output = try await f.service.runConfirmedStoryGeneration(empty) { _, _ in "自己走下楼" }
        #expect(output.action == prior.action && room.heardTurn(output).userText == nil)
        let rewrite = try await f.service.prepareStoryGeneration(session: room, expectedCount: 1, action: "我敲响门铃",
            configuration: config(), tavern: offline, replacingLatestTurnID: output.id)
        let distinct = try await f.service.runConfirmedStoryGeneration(rewrite) { _, _ in "推门" }
        #expect(room.heardTurn(distinct).userText == "我敲响门铃")
    }

    @Test func childInheritsRulesWithoutWritingBackToParent() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await scene(f)
        _ = try await secret(f, room)
        var plan = try await f.service.storyHearingPlan(for: room)
        let me = try #require(room.speakerID)
        let line = try #require(plan.lines.first { !$0.isUser })
        plan.setHearing(.report("一声轻响"), for: me, at: line)
        let rows = try await f.service.saveStoryHearing(plan)
        let branch = try await f.service.forkStory(sessionID: room.id, after: 1, expectedCount: 1)
        var child = try await f.service.storyHearingPlan(for: branch)
        let copied = try #require(child.lines.first { !$0.isUser })
        #expect(child.hearing(for: me, at: copied) == .report("一声轻响"))
        #expect(copied.turn.id != line.turn.id)
        child.setHearing(.direct, for: me, at: copied)
        let updated = try await f.service.saveStoryHearing(child)
        #expect(branch.hearingScopeKey(in: updated) == nil)
        #expect(try await f.store.storyTurns(sessionID: room.id) == rows)
        #expect(room.hearingScopeKey(in: rows) != nil)
    }

    @MainActor
    @Test func automaticSummariesLoreAndVectorRecallRespectEarliestMaskedMessage() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await scene(f, pure: false)
        let key = room.id
        defer {
            StoryContinuityLedgerStore.clear(sessionID: key)
            StoryCharacterVisualStore.clear(sessionID: key)
        }
        let initial = StoryWorldBookRecord(sessionID: key, content: "ORIGINAL_LIGHT", constant: true)
        try await f.store.saveStoryWorldBookEntry(initial)
        let privateTurn = try await secret(f, room)
        let after = try await f.service.writeStoryMessage("天色亮了", kind: .assistant, session: room, after: privateTurn)
        let response = """
        {"summary":"SECRET_SUMMARY","entries":[{"id":"\(initial.id)","content":"SECRET_REVISION"},{"content":"SECRET_ITEM"}],
         "continuityFacts":[{"kind":"event","subject":"密语","detail":"SECRET_FACT"}],
         "stateAnchor":{"currentLocation":"SECRET_ROOM"}}
        """
        _ = try await StoryBranchAnalysis.run(turn: after, interval: 2, sessionID: key, store: f.store,
            customPromptTemplate: nil, configuration: config()) { _, _ in response }
        let me = try #require(room.speakerID)
        var plan = try await f.service.storyHearingPlan(for: room)
        for row in plan.lines where row.turn.id == privateTurn.id { plan.setHearing(.absent, for: me, at: row) }
        let saved = try await f.service.saveStoryHearing(plan)
        let workspace = try await f.store.storyTavernHookWorkspace(for: room, requestID: UUID(), turns: saved,
                                                                   rewindingLast: nil, action: "天色")
        #expect(workspace.entries.map(\.content) == ["ORIGINAL_LIGHT"])
        let filtered = try await f.store.applicableStoryWorldBookEntries(sessionID: key, for: room)
        #expect(filtered == workspace.entries)
        let secondID = try #require(plan.members.first { $0.id != me }?.id)
        let another = try #require(room.selectingGroupMember(secondID))
        let whole = try await f.store.applicableStoryWorldBookEntries(sessionID: key, for: another)
        #expect(whole.contains { $0.content == "SECRET_REVISION" })
        var options = StoryTavernConfiguration()
        options.webHookRequestID = workspace.requestID
        options.hookWorkspace = workspace
        options.vectorMemory = .init(enabled: true, topK: 6)
        let draft = try await f.service.prepareStoryGeneration(session: room, expectedCount: 2, action: "天色",
                                                               configuration: config(), tavern: options)
        let payload = String(decoding: draft.body, as: UTF8.self)
        #expect(!payload.contains("SECRET_") && !payload.contains("PASS_KEY") && !payload.contains("HIDDEN_REPLY"))
        #expect(payload.contains("ORIGINAL_LIGHT") && payload.contains("天色亮了"))
        #expect(draft.historyReferences.allSatisfy { $0.sequence != 1 && !$0.excerpt.contains("SECRET_") })
        #expect(draft.hearingFrom == 1)
        #expect(try await f.store.storyWorldBookEntries(sessionID: key).count == 2)
        let later = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "灯熄了" }
        #expect(later.sequence == 3)
        let current = try await f.store.storyWorldBookEntries(sessionID: key)
        #expect(current.contains { $0.content == "SECRET_REVISION" } && current.contains { $0.content == "SECRET_ITEM" })
    }

    @Test func rollingBackAPlotCannotRestoreOlderBookConsentOrDelegatePlayerActions() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await scene(f, pure: false)
        let key = room.id
        defer { StoryDivergenceStore.clear(sessionID: key) }
        var old = StoryDivergenceProfile()
        old.references = .init(scope: .unrestricted, excerptCount: nil)
        old.agency = .coauthor
        StoryDivergenceStore.save(old, sessionID: key)
        let tip = try await secret(f, room)
        var options = StoryTavernConfiguration()
        options.generationType = .regenerate
        let stale = try await f.service.prepareStoryGeneration(session: room, expectedCount: 1, action: tip.action,
            configuration: config(), tavern: options, replacingLatestTurnID: tip.id)
        var player = old
        player.references = .init(scope: .openingOnly, excerptCount: 1)
        player.agency = .playerOnly
        StoryDivergenceStore.save(player, sessionID: key)
        await #expect(throws: StoryTurnError.self) {
            try await f.service.runConfirmedStoryGeneration(stale) { _, _ in
                Issue.record("Old consent must expire at confirmation")
                return "late"
            }
        }
        let fresh = try await f.service.prepareStoryGeneration(session: room, expectedCount: 1, action: tip.action,
            configuration: config(), tavern: options, replacingLatestTurnID: tip.id)
        #expect(fresh.playerChoices == StoryPlayerChoices(player))
        let replacement = try await f.service.runConfirmedStoryGeneration(fresh) { _, _ in "新选择" }
        #expect(StoryPlayerChoices(StoryDivergenceStore.load(sessionID: key)) == StoryPlayerChoices(player))
        _ = try await f.service.selectStoryReply(0, sessionID: key, expected: replacement)
        #expect(StoryPlayerChoices(StoryDivergenceStore.load(sessionID: key)) == StoryPlayerChoices(player))
        let fork = try await f.service.forkStory(sessionID: key, after: 0, expectedCount: 1)
        defer { StoryDivergenceStore.clear(sessionID: fork.id) }
        #expect(StoryPlayerChoices(StoryDivergenceStore.load(sessionID: fork.id)) == StoryPlayerChoices(player))
    }

    @MainActor
    @Test func replayedDirectActionStaysReadOnlyWhenOnlyItsPairedReplyWasHidden() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await scene(f)
        let member = try #require(room.speakerID)
        let first = try await secret(f, room)
        let saved = try await f.service.replaceStoryMessageVariables(sessionID: room.id, expected: first,
            isUser: true, variablesJSON: Data(#"{"private":"PLAYER_SECRET"}"#.utf8))
        var plan = try await f.service.storyHearingPlan(for: room)
        let reply = try #require(plan.lines.first { !$0.isUser })
        plan.setHearing(.absent, for: member, at: reply)
        let rows = try await f.service.saveStoryHearing(plan)
        let tip = try #require(rows.first)
        let work = try await f.store.storyTavernHookWorkspace(for: room, requestID: UUID(), turns: [],
            rewindingLast: tip.id, action: tip.action)
        let pending = try #require(work.pendingUser)
        #expect(pending.action == first.action && pending.isHearingProjection)
        #expect(pending.envelope?.originalUser == nil && pending.envelope?.userVariables == nil)
        let json = StoryTavernChatProjection.json(turns: [pending], name1: "旅人", name2: "客商")
        #expect(json.contains("PASS_KEY") && !json.contains("PLAYER_SECRET") && !json.contains("HIDDEN_REPLY"))
        #expect(throws: StoryTurnError.self) { try work.setPendingText("替换") }
        #expect(throws: StoryTurnError.self) { try work.savePendingVariables(Data("{}".utf8), replacing: Data("{}".utf8)) }
        var options = StoryTavernConfiguration()
        options.hookWorkspace = work
        options.webHookRequestID = work.requestID
        let draft = try await f.service.prepareStoryGeneration(session: room, expectedCount: 1, action: tip.action,
            configuration: config(), tavern: options, replacingLatestTurnID: tip.id)
        let next = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "窗外传来船歌。" }
        #expect(next.messageVariablesJSON(isUser: true) == saved.messageVariablesJSON(isUser: true))
    }
}
