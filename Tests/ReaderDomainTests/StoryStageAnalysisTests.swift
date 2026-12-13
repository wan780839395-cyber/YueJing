import Foundation
import Testing
@testable import ReaderDomain

struct StoryStageAnalysisTests {
    private func scene(_ fixture: EPUBLibraryFixture) async throws -> StorySession {
        var cast = StoryCast(playerName: "小满", characterName: "灯匠", isPureTavern: false)
        cast.add(.init(name: "客商"))
        return try await fixture.service.startStory(book: nil, roleKind: .original, roleName: "小满", premise: "雨夜",
                                                     profile: cast.applying(to: .init()), title: "渡口")
    }

    @Test func preparedStageUsesVisibleInputsAndOriginalStandaloneWire() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await scene(f)
        let id = session.id
        let store = f.store
        let config = StoryModelConfiguration(endpoint: try #require(URL(string: "https://fixture.invalid/v1/chat/completions")),
                                             model: "stage")
        let first = try await f.service.writeStoryMessage("岸边有人掌灯。", kind: .assistant, session: session, after: nil)
        let seed = try await StoryBranchAnalysis.prepare(turn: first, interval: 1, sessionID: id, store: store)
        #expect(seed.canShare)
        let draft = try await seed.apply(#"{"summary":"渡口有灯"}"#, store: store)
        #expect(draft?.turnID == first.id)
        let next = try await f.service.writeStoryMessage("摆渡人靠岸。", kind: .assistant, session: session, after: first)
        let prepared = try await StoryBranchAnalysis.prepare(turn: next, interval: 1, sessionID: id, store: store)
        #expect(prepared.canShare)
        #expect(prepared.input.contains("渡口有灯") && prepared.input.contains("摆渡人靠岸"))
        #expect(!prepared.input.contains("岸边有人掌灯"))
        let history = try await store.storyAnalysisHistory(sessionID: id)
        #expect(prepared.revision == history.revision)
        let payload = try prepared.body(configuration: config)
        let body = try #require(JSONSerialization.jsonObject(with: payload) as? [String:Any])
        #expect(body["model"] as? String == config.model && body["tools"] == nil)
        #expect(body["stream"] as? Bool == config.runtime.streamEnabled)
        let messages = try #require(body["messages"] as? [[String:String]])
        #expect(messages == [["role":"system", "content":prepared.instructions], ["role":"user", "content":prepared.input]])
        #expect(prepared.instructions.hasPrefix("根据上次摘要"))
        let custom = "只总结天气变化，沿用原来的 JSON。"
        let standalone = try await StoryBranchAnalysis.prepare(turn: next, interval: 1, sessionID: id, store: store,
                                                               customPromptTemplate: custom)
        #expect(!standalone.canShare && standalone.instructions == custom)
        #expect(standalone.input == prepared.input)
        do {
            _ = try await prepared.apply("{}", store: store)
            Issue.record("An empty stage result counted as a successful analysis")
        } catch StoryGenerationError.incomplete {}
        let lore = try await prepared.apply(#"{"entries":[{"content":"渡船已到","keywords":["渡船"]}]}"#, store: store)
        #expect(lore == nil)
        let saved = try await store.savedStorySummaries(sessionID: id)
        #expect(saved.map(\.text) == ["渡口有灯"])
        let entries = try await store.storyWorldBookEntries(sessionID: id)
        #expect(entries.contains { $0.content == "渡船已到" })
        let task = await StoryTaskScheduler.shared.snapshot(sessionID: id, turn: next.sequence)
        #expect(!task.entries.contains { $0.kind == .memory })
    }

    @Test func stageNeverExportsHiddenContentOrConvertsPrivateResults() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await scene(f)
        let id = session.id
        let suite = "StoryStagePrivacy.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let publicRow = StoryWorldBookRecord(sessionID: id, content: "船身漆黑", constant: true)
        let guarded = StoryWorldBookRecord(sessionID: id, content: "HIDE_LORE", constant: true, spoilerGuard: true)
        let disabled = StoryWorldBookRecord(sessionID: id, content: "HIDE_DISABLED", enabled: false)
        let global = StoryWorldBookRecord(content: "HIDE_GLOBAL", constant: true)
        var owned = StoryWorldBookRecord(sessionID: id, content: "HIDE_SPEAKER", constant: true)
        var triggers = StoryWorldBook.Triggers()
        triggers.speakerID = try #require(session.speakerID)
        owned.triggers = triggers
        for row in [publicRow, guarded, disabled, global, owned] { try await f.store.saveStoryWorldBookEntry(row) }
        var person = StoryCharacterVisualSheet(name: "阿云", appearanceTokens: "蓝眼", notes: "HIDE_NOTES")
        person.dossier.privateNotes = "HIDE_PERSON"
        StoryCharacterVisualStore.upsert(person, sessionID: id, defaults: defaults)
        var unknown = StoryCharacterVisualSheet(name: "HIDE_NAME", appearanceTokens: "HIDE_APPEARANCE")
        unknown.dossier.isKnown = false
        StoryCharacterVisualStore.upsert(unknown, sessionID: id, defaults: defaults)
        let line = """
        <thinking>HIDE_THOUGHT</thinking>阿云收起船桨。
        <private>HIDE_PRIVATE</private><div>HIDE_FRONTEND</div>
        <!--HIDE_COMMENT-->[img: HIDE_IMAGE]<summary>HIDE_META</summary>
        幕后计划已公开。
        【幕后】HIDE_CODA
        """
        let turn = try await f.service.writeStoryMessage(line, kind: .assistant, session: session, after: nil)
        let prepared = try await StoryBranchAnalysis.prepare(turn: turn, interval: 1, sessionID: id, store: f.store,
                                                             defaults: defaults, owner: session)
        #expect(!prepared.canShare)
        #expect(prepared.input.contains("阿云收起船桨") && prepared.input.contains("蓝眼"))
        #expect(prepared.input.contains("船身漆黑") && prepared.input.contains("幕后计划已公开"))
        #expect(!prepared.input.contains("HIDE_") && !prepared.input.contains(guarded.id))
        for invalid in [#"[{"summary":"HIDE_ARRAY"}]"#,
                        #"<thinking>{"summary":"HIDE_THOUGHT"}"#,
                        #"{"summary":"HIDE_SCOPE","playerKnows":false}"#] {
            do {
                _ = try await prepared.apply(invalid, store: f.store)
                Issue.record("A private or non-object answer became a public summary")
            } catch {}
        }
        let none = try await f.store.savedStorySummaries(sessionID: id)
        #expect(none.isEmpty)
        let answer = """
        {"summary":"木船靠岸。<private>HIDE_RESULT</private>",
         "entries":[{"visibility":"private","content":"HIDE_FACT"}],
         "continuityFacts":[{"subject":"船主","detail":"HIDE_OWNER","playerKnows":false}],
         "visualUpdates":[{"name":"阿云","fields":{"hairColor":"<hidden>HIDE_HAIR</hidden>"}}],
         "stateAnchor":{"currentLocation":"HIDE_SCENE","hidden":true}}
        """
        let result = try await prepared.apply(answer, store: f.store)
        #expect(result?.text == "木船靠岸。")
        let rows = try await f.store.storyWorldBookEntries(sessionID: id)
        #expect(!rows.contains { $0.content == "HIDE_FACT" })
        #expect(StoryContinuityLedgerStore.load(sessionID: id, defaults: defaults).isEmpty)
        #expect(StoryContinuityLedgerStore.loadStateAnchor(sessionID: id, defaults: defaults).currentLocation.isEmpty)
        let loaded = StoryCharacterVisualStore.load(sessionID: id, defaults: defaults)
        #expect(loaded.first { $0.id == person.id } == person)
        #expect(loaded.first { $0.id == unknown.id } == unknown)
        var revoked = publicRow
        revoked.spoilerGuard = true
        try await f.store.saveStoryWorldBookEntry(revoked)
        do {
            try await prepared.validate(store: f.store)
            Issue.record("A newly protected world entry remained available to a queued request")
        } catch StoryTurnError.staleCount {}
    }

    @Test func manualStageRetiresOnlyAfterANonemptyResultIsCommitted() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await scene(f)
        let store = f.store
        let turn = try await f.service.writeStoryMessage("船已靠岸。", kind: .assistant, session: room, after: nil)
        let rule = StoryStageRule(interval: 1)
        let work = try await store.registerAutomaticWork(owner: room, turn: turn, rules: [rule], settings: nil)
        let batch = try #require(work)
        let before = try await store.currentAutomaticWork(batch)
        #expect(before == [rule.slot])
        let config = StoryModelConfiguration(endpoint: try #require(URL(string: "https://fixture.invalid/v1/chat/completions")),
                                             model: "summary")
        do {
            _ = try await StoryBranchAnalysis.run(turn: turn, interval: 1, sessionID: room.id, store: store,
                                                 customPromptTemplate: nil, configuration: config) { _, _ in "{}" }
            Issue.record("A rejected answer removed the reminder")
        } catch StoryGenerationError.incomplete {}
        let afterFailure = try await store.currentAutomaticWork(batch)
        #expect(afterFailure == before)
        do {
            _ = try await StoryBranchAnalysis.run(turn: turn, interval: 1, sessionID: room.id, store: store,
                                                 customPromptTemplate: nil, configuration: config) { _, _ in
                #"{"entries":[{"content":"先插入"},{"id":"missing","content":"再回滚"}]}"#
            }
            Issue.record("An invalid world entry did not roll back")
        } catch StoryTurnError.staleCount {}
        let stillDue = try await store.pendingStoryAssistance(sessionID: room.id)
        #expect(stillDue.contains { $0.kind == .memory && $0.sinceTurn == turn.sequence })
        let draft = try await StoryBranchAnalysis.run(turn: turn, interval: 1, sessionID: room.id, store: store,
                                                     customPromptTemplate: nil, configuration: config) { _, _ in
            #"{"entries":[{"content":"渡船靠岸"}]}"#
        }
        #expect(draft == nil)
        let remaining = try await store.currentAutomaticWork(batch)
        #expect(remaining.isEmpty)
        let reopened = try LibraryStore(root: f.managed)
        let pending = try await reopened.pendingStoryAssistance(sessionID: room.id)
        let rows = try await reopened.storyWorldBookEntries(sessionID: room.id)
        #expect(!pending.contains { $0.kind == .memory })
        #expect(rows.map(\.content) == ["渡船靠岸"])

        let second = try await f.service.writeStoryMessage("渡船离岸。", kind: .assistant, session: room, after: turn)
        let custom = StoryStageRule(interval: 1, template: "只整理货物清单。")
        let longer = StoryStageRule(interval: 2)
        let next = try await store.registerAutomaticWork(owner: room, turn: second,
                                                          rules: [rule, custom, longer], settings: nil)
        let batch2 = try #require(next)
        let queued = try await store.currentAutomaticWork(batch2)
        #expect(queued == [rule.slot, custom.slot, longer.slot])
        _ = try await StoryBranchAnalysis.run(turn: second, interval: 1, sessionID: room.id, store: store,
                                             customPromptTemplate: nil, configuration: config) { _, _ in
            #"{"summary":"船已离岸。"}"#
        }
        let untouched = try await store.currentAutomaticWork(batch2)
        #expect(untouched == [custom.slot, longer.slot])
        let stale = try await StoryBranchAnalysis.prepare(turn: second, interval: 1, sessionID: room.id, store: store)
        do {
            _ = try await stale.apply(#"{"summary":"重复结果","entries":[{"content":"不得插入"}]}"#, store: store,
                                      settlement: .automatic(slot: rule.slot, review: batch2.review))
            Issue.record("An already satisfied slot accepted an additional result")
        } catch StoryTurnError.staleCount {}
        let summaries = try await store.savedStorySummaries(sessionID: room.id)
        let finalRows = try await store.storyWorldBookEntries(sessionID: room.id)
        #expect(summaries.map(\.text) == ["船已离岸。"])
        #expect(finalRows.map(\.content) == ["渡船靠岸"])
    }

    @Test func stageKeepsSameTurnPeopleAndWorldChanges() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await scene(f)
        let id = session.id
        let defaultsID = "StoryStageConflicts.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: defaultsID))
        defer { defaults.removePersistentDomain(forName: defaultsID) }
        let turn = try await f.service.writeStoryMessage("阿云披上蓝衣，在石桥边等船。", kind: .assistant,
                                                          session: session, after: nil)
        let person = StoryCharacterVisualSheet(name: "阿云", appearanceTokens: "长发")
        StoryCharacterVisualStore.upsert(person, sessionID: id, defaults: defaults)
        let original = StoryContinuityFact(kind: .establishedFact, subject: "石桥", detail: "暂停通行", locked: false)
        StoryContinuityLedgerStore.upsert(original, sessionID: id, defaults: defaults)
        let stage = try await StoryBranchAnalysis.prepare(turn: turn, interval: 1, sessionID: id, store: f.store,
                                                         defaults: defaults, owner: session)
        #expect(stage.input.contains("暂停通行") && stage.input.contains("长发"))
        var newer = person
        newer.dossier.privateNotes = "这一段未在任何请求里出现"
        StoryCharacterVisualStore.upsert(newer, sessionID: id, defaults: defaults)
        try await stage.validate(store: f.store)
        newer.dossier.assign("银发", key: "hairColor", origin: .inferred, turn: turn.sequence)
        newer.effectiveTurnIndex = turn.sequence
        StoryCharacterVisualStore.upsert(newer, sessionID: id, defaults: defaults)
        do {
            try await stage.validate(store: f.store)
            Issue.record("A changed public portrait was sent after the wait")
        } catch StoryTurnError.staleCount {}
        let next = try await StoryBranchAnalysis.prepare(turn: turn, interval: 1, sessionID: id, store: f.store,
                                                        defaults: defaults, owner: session)
        #expect(!next.input.contains(newer.dossier.privateNotes))
        StoryContinuityLedgerStore.delete(id: original.id, sessionID: id, defaults: defaults)
        do {
            try await next.validate(store: f.store)
            Issue.record("A deleted ledger item was sent after the wait")
        } catch StoryTurnError.staleCount {}
        let fact = StoryContinuityFact(kind: .establishedFact, subject: "石桥", detail: "已通行",
                                       turnSequence: turn.sequence, locked: false)
        StoryContinuityLedgerStore.merge(sessionID: id, delta: .init(facts: [fact], currentLocation: "石桥"),
                                          effectiveTurnIndex: turn.sequence, defaults: defaults)
        let answer = """
        {"summary":"天亮前到桥边等船。",
         "visualUpdates":[{"name":"阿云","hairColor":"黑发","appearance":"一头黑发","outfit":"蓝衣"}],
         "continuityFacts":[{"subject":"石桥","detail":"封闭"},{"subject":"渡船","detail":"尚未到达"}],
         "stateAnchor":{"currentLocation":"旧港","currentTime":"黎明"}}
        """
        let summary = try await stage.apply(answer, store: f.store)
        #expect(summary?.text == "天亮前到桥边等船。")
        let loaded = StoryCharacterVisualStore.load(sessionID: id, defaults: defaults)
        let current = try #require(loaded.first { $0.id == person.id })
        #expect(current.dossier.hairColor == "银发" && !current.appearanceTokens.contains("黑发"))
        #expect(current.dossier.privateNotes == newer.dossier.privateNotes)
        #expect(current.outfitTokens == "蓝衣")
        let ledger = StoryContinuityLedgerStore.load(sessionID: id, defaults: defaults)
        #expect(ledger.first { $0.subject == "石桥" }?.detail == "已通行")
        #expect(ledger.contains { $0.subject == "渡船" && $0.detail == "尚未到达" })
        let anchor = StoryContinuityLedgerStore.loadStateAnchor(sessionID: id, defaults: defaults)
        #expect(anchor.currentTime == "黎明" && anchor.currentLocation == "石桥")
    }

    @Test func stageRetainsVirtualPersonaAndCardIDsWithoutInventingPeers() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await scene(f)
        let id = session.id
        let suite = "StoryStageCast.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let player = try #require(session.profile?.cast?.activePersona?.id)
        let speaker = try #require(session.speakerID)
        let local = StoryCharacterVisualSheet(name: "客商", outfitTokens: "灰衣")
        StoryCharacterVisualStore.upsert(local, sessionID: id, defaults: defaults)
        let turn = try await f.service.writeStoryMessage("小满和灯匠换了蓑衣，两个客商从桥上走过。", kind: .assistant,
                                                          session: session, after: nil)
        let prepared = try await StoryBranchAnalysis.prepare(turn: turn, interval: 1, sessionID: id, store: f.store,
                                                             defaults: defaults, owner: session)
        let answer = """
        {"visualUpdates":[{"name":"小满","outfit":"绿蓑衣"},
                          {"name":"灯匠","outfit":"旧蓑衣"},
                          {"name":"客商","outfit":"误认的蓝衣"},
                          {"name":"假冒玩家","isProtagonist":true,"outfit":"红衣"}]}
        """
        let summary = try await prepared.apply(answer, store: f.store)
        #expect(summary == nil)
        let saved = StoryCharacterVisualStore.load(sessionID: id, defaults: defaults)
        #expect(Set(saved.map(\.id)) == [local.id, player, speaker])
        #expect(saved.first { $0.id == local.id }?.outfitTokens == "灰衣")
        #expect(saved.first { $0.id == player }?.isProtagonist == true)
        #expect(saved.first { $0.id == player }?.personaOwnerID == player)
        #expect(saved.first { $0.id == player }?.outfitTokens == "绿蓑衣")
        #expect(saved.first { $0.id == speaker }?.outfitTokens == "旧蓑衣")
        let reopened = StoryPeople.project(session: session, sheets: saved)
        #expect(reopened.filter { $0.name == "灯匠" }.map(\.id) == [speaker])
        #expect(reopened.filter(\.isProtagonist).map(\.id) == [player])
        #expect(reopened.filter { $0.name == "客商" }.count == 2)
        // Removing a same-named persona must not turn it into the old profile's player.
        let restored = StoryPeople.primaryOwnerID(sessionID: id, name: "小满", profile: nil, sheets: saved)
        #expect(restored == id && restored != player)
    }

    @Test func stageHonorsTemporarySpeakerHearingAndRechecksRevision() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await scene(f)
        let id = session.id
        let opening = try await f.service.writeStoryMessage("街上传来钟声。", kind: .assistant, session: session, after: nil)
        let turn = try await f.service.writeStoryMessage("SECRET_REPLY", kind: .assistant, session: session, after: opening)
        let original = try await StoryBranchAnalysis.prepare(turn: turn, interval: 1, sessionID: id, store: f.store)
        _ = try await original.apply(#"{"summary":"SECRET_PRIOR","entries":[{"content":"SECRET_LORE"}]}"#, store: f.store)
        var plan = try await f.service.storyHearingPlan(for: session)
        let merchant = try #require(plan.members.first { $0.card.name == "客商" })
        let owner = try #require(session.selectingGroupMember(merchant.id))
        let line = try #require(plan.lines.first { !$0.isUser && $0.turn.id == turn.id })
        plan.setHearing(.report("天亮再出发"), for: merchant.id, at: line)
        let revised = try await f.service.saveStoryHearing(plan)
        let latest = try #require(revised.last)
        let heard = try await StoryBranchAnalysis.prepare(turn: latest, interval: 1, sessionID: id, store: f.store,
                                                         owner: owner)
        #expect(!heard.canShare && !heard.input.contains("SECRET_"))
        #expect(heard.input.contains("天亮再出发") && heard.input.contains("转述"))
        let direct = try await StoryBranchAnalysis.prepare(turn: latest, interval: 1, sessionID: id, store: f.store,
                                                          owner: session)
        #expect(!direct.canShare && direct.input.contains("SECRET_REPLY"))
        var revoked = try await f.service.storyHearingPlan(for: session)
        let reply = try #require(revoked.lines.first { !$0.isUser && $0.turn.id == turn.id })
        revoked.setHearing(.absent, for: merchant.id, at: reply)
        let hidden = try await f.service.saveStoryHearing(revoked)
        let blocked = try #require(hidden.last)
        do {
            _ = try await StoryBranchAnalysis.prepare(turn: blocked, interval: 1, sessionID: id, store: f.store,
                                                      owner: owner)
            Issue.record("A private turn with no audible source became an analysis request")
        } catch StoryGenerationError.incomplete {}
        do {
            try await heard.validate(store: f.store)
            Issue.record("A changed hearing rule was not caught before dispatch")
        } catch StoryTurnError.staleCount {}
        do {
            _ = try await heard.apply(#"{"summary":"STALE"}"#, store: f.store)
            Issue.record("A changed hearing rule accepted a late result")
        } catch StoryTurnError.staleCount {}
        let saved = try await f.store.savedStorySummaries(sessionID: id)
        #expect(!saved.contains { $0.text == "STALE" })
    }
}
