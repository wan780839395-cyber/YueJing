import Foundation
import Testing
@testable import ReaderDomain

struct StoryMemoryTests {
    @Test func committedMemoryRecoversWithoutRewritingAndReachesNextRequest() async throws {
        try checkStoryMemoryProtocol()
        try measureNarrativeCorpus()
        try checkStoryCandidateChecks()
        try checkPartialAuthority()
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let a = try await f.service.startStory(book:book, roleKind:.original, roleName:"我", premise:"")
        let b = try await f.service.startStory(book:book, roleKind:.original, roleName:"我", premise:"")
        let cfg = StoryModelConfiguration(endpoint: URL(string:"https://fixture.invalid/v1/chat/completions")!, model:"fixture",
                                          runtime: .init(contextTurnLimit: 8))
        let m = StoryMemoryProtocol.marker
        func encoded(_ value:String, _ evidence:String) throws -> String {
            let fact = StoryMemoryFact(kind:"possession",subject:"钥匙",value:value,evidence:evidence)
            return String(decoding:try JSONEncoder().encode([fact]),as:UTF8.self)
        }
        func round(_ s:LibraryService, _ branch:StorySession, _ count:Int, _ response:String) async throws -> StoryTurn {
            let draft = try await s.prepareStoryGeneration(session:branch, expectedCount:count, action:"我去开门", configuration:cfg)
            return try await s.runConfirmedStoryGeneration(draft) { _,_ in response }
        }
        let start = "我拿着钥匙。"
        for branch in [a,b] { _ = try await round(f.service,branch,0,start + m + encoded("我",start)) }
        let accepted = "阿宁接过钥匙。"
        let turn = try await round(f.service,a,1,"风过长廊。" + accepted + m + "{broken")
        #expect(turn.narration == "风过长廊。" + accepted)
        _ = try await round(f.service,b,1,"阿宁摇头，没有接。" + m + "[]")
        for i in 2..<12 { for branch in [a,b] { _ = try await round(f.service,branch,i,"雨打在石阶上。" + m + "[]") } }
        let service = LibraryService(store:try LibraryStore(root:f.managed))
        let pending = try await service.store.storyMemoryPending(sessionID:a.id)
        #expect(pending.map(\.id) == [turn.id])
        let stale = try await service.prepareStoryGeneration(session:a, expectedCount:12, action:"推开门", configuration:cfg)
        #expect(stale.messages.contains { $0.content.contains(turn.narration) && $0.content.contains("缺口") })
        #expect(!stale.sceneBrief.entries.contains { $0.sequence == 2 && $0.layer == .branchState })
        let repair = try await service.prepareStoryMemoryRepair(sessionID:a.id, turnID:turn.id, configuration:cfg)
        #expect(repair.messages.last?.content == turn.narration)
        try await checkRepairRouting(service, sessionID: a.id, turnID: turn.id, chat: cfg)
        await #expect(throws: (any Error).self) { try await service.runConfirmedMemoryRepair(repair) { _,_ in "not JSON" } }
        await #expect(throws: CancellationError.self) { try await service.runConfirmedMemoryRepair(repair) { _,_ in throw CancellationError() } }
        let afterFailure = try await service.store.storyMemoryPending(sessionID:a.id)
        #expect(afterFailure == pending)
        let reply = try encoded("阿宁",accepted)
        try await service.runConfirmedMemoryRepair(repair) { sentConfiguration,bytes in
            #expect(sentConfiguration == cfg)
            #expect(sentConfiguration.credentialScope == .chat)
            let decoded = try JSONSerialization.jsonObject(with: bytes)
            let data = try #require(decoded as? [String:Any]); let sent = try #require(data["messages"] as? [[String:String]])
            let preview = repair.messages.map { ["role":$0.role, "content":$0.content] }
            #expect(sent == preview); return reply
        }
        await #expect(throws: StoryTurnError.self) { try await service.runConfirmedMemoryRepair(repair) { _,_ in Issue.record("Duplicate repair reached transport"); return reply } }
        await #expect(throws: StoryTurnError.self) { try await service.runConfirmedStoryGeneration(stale) { _,_ in Issue.record("Stale memory preview sent"); return "unexpected" } }
        let after = try await service.store.storyTurns(sessionID:a.id)
        #expect(after.count == 12 && after[1] == turn)
        for (branch, expected) in [(a,"阿宁"),(b,"我")] {
            let next = try await service.prepareStoryGeneration(session:branch, expectedCount:12, action:"我推了推门", configuration:cfg)
            let expectedLine = "possession · 钥匙：" + expected
            let actual = try await service.runConfirmedStoryGeneration(next) { _,bytes in
                let decoded = try JSONSerialization.jsonObject(with: bytes)
                let data = try #require(decoded as? [String:Any]); let sent = try #require(data["messages"] as? [[String:String]])
                let preview = next.messages.map { ["role":$0.role, "content":$0.content] }; #expect(sent == preview)
                let block = sent.first { $0["content"]?.hasPrefix("本局已整理的现状") == true }; let context = try #require(block?["content"])
                #expect(context.contains(expectedLine)); #expect(!context.contains("尚有记忆缺口")); #expect(sent.last?["content"] == "我推了推门"); return "门响了一声。" + m + "[]"
            }
            #expect(actual.sequence == 13)
        }
        let returned = "阿宁把钥匙还给我。"
        _ = try await round(service,a,13,returned) // plain response: recover from this proven sentence locally
        let fresh = LibraryService(store:try LibraryStore(root:f.managed))
        let last = try await fresh.prepareStoryGeneration(session:a, expectedCount:14, action:"她还记得钥匙吗", configuration:cfg)
        let context = try #require(last.messages.first { $0.content.hasPrefix("本局已整理的现状") }?.content)
        #expect(context.contains("第14回合 · possession · 钥匙：我")); #expect(context.contains(accepted)); #expect(!context.contains("尚有记忆缺口"))
        let jobs = try await fresh.store.storyMemoryPending(sessionID:a.id); #expect(jobs.isEmpty)
        let promise = StoryMemoryFact(kind:"promise",subject:"我｜阿宁｜明日｜南门｜会面",value:"已约定",evidence:"我答应阿宁明日在南门会面。")
        let secret = StoryMemoryFact(kind:"knowledge",subject:"小青｜账本｜在｜桌上",value:"已知",evidence:"小青知道账本在桌上。")
        let ledger = [promise, secret]
        let encodedLedger = String(decoding:try JSONEncoder().encode(ledger),as:UTF8.self)
        _ = try await round(fresh,a,14,ledger.map(\.evidence).joined() + m + encodedLedger)
        let briefDraft = try await fresh.prepareStoryGeneration(session:a, expectedCount:15, action:"问掌柜昨夜的客人", configuration:cfg)
        let brief = briefDraft.sceneBrief
        #expect(brief.sessionID == a.id && brief.bookVersion == book.versionID)
        let privateRows = brief.entries.filter { $0.layer == .characterKnowledge }
        #expect(privateRows.count == 1 && privateRows.first?.holder == "小青" && privateRows.first?.sequence == 15)
        #expect(brief.entries.filter { $0.layer == .canonOpening }.map(\.text) == [a.opening])
        #expect(brief.entries.contains { $0.layer == .branchState && $0.sequence == 15 && $0.text.contains("已约定") })
        #expect(!brief.entries.contains { $0.layer == .branchState && $0.text.contains("小青知道") })
        for entry in brief.entries { #expect(!entry.reason.isEmpty && briefDraft.messages.contains { $0.content.contains(entry.text) }) }
        let otherBrief = try await fresh.prepareStoryGeneration(session:b, expectedCount:13, action:"问掌柜昨夜的客人", configuration:cfg)
        #expect(!otherBrief.sceneBrief.entries.contains { $0.layer == .characterKnowledge || $0.text.contains(promise.evidence) })

        let heard = "我听阿朔说，信件藏在北门。"
        let body = accepted + heard + "还有人转述，钟舌不见了。"
        let mixed = try await round(fresh,b,13,body + m + "[]")
        let reopened = LibraryService(store:try LibraryStore(root:f.managed))
        let projection = try await reopened.prepareStoryGeneration(session:b, expectedCount:14, action:"我查信件", configuration:cfg)
        let rows = projection.sceneBrief.entries
        let current = rows.filter { $0.layer == .branchState }
        #expect(current.count == 1 && current.first?.sequence == 14 && current.first?.text.contains(accepted) == true)
        let knowledge = rows.filter { $0.layer == .characterKnowledge }
        #expect(knowledge.count == 1 && knowledge.first?.holder == "我" && knowledge.first?.sequence == 14)
        #expect(knowledge.first?.text.contains("我｜转述｜阿朔｜信件藏在北门：听闻未证") == true && knowledge.first?.text.contains(heard) == true)
        #expect(rows.contains { $0.layer == .unresolved && $0.sequence == 14 })
        #expect(rows.contains { $0.layer == .recentNarration && $0.text == body })
        #expect(projection.messages.contains { $0.content.contains(accepted) && $0.content.contains(heard) && $0.content.contains("尚有记忆缺口") })
        #expect(try await reopened.store.storyMemoryPending(sessionID:b.id) == [mixed])
        let isolated = try await reopened.prepareStoryGeneration(session:a, expectedCount:15, action:"我查信件", configuration:cfg)
        #expect(!isolated.messages.contains { $0.content.contains(heard) })
        _ = try await round(reopened,b,14,returned + m + encoded("我", returned))
        let newer = try await reopened.prepareStoryGeneration(session:b, expectedCount:15, action:"我查钥匙", configuration:cfg)
        let newest = newer.sceneBrief.entries.filter { $0.layer == .branchState }
        #expect(newest.count == 1 && newest.first?.text == "第15回合 · possession · 钥匙：我")
        #expect(newer.sceneBrief.entries.contains { $0.layer == .unresolved && $0.sequence == 14 })
        let stillPending = try await reopened.store.storyMemoryPending(sessionID:b.id)
        #expect(stillPending == [mixed] && mixed.narration == body)
    }

    @Test func stageAnalysisRejectsThePreviousPersonaBeforeSendingAndOnLateReturn() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        var cast = StoryCast(playerName: "访客", characterName: "守门人", isPureTavern: false)
        let other = StoryPersona(name: "访客")
        cast.personas.append(other)
        let session = try await f.service.startStory(book: nil, roleKind: .original, roleName: "访客", premise: "",
                                                    profile: cast.applying(to: .init()), title: "换身份")
        let turn = try await f.service.writeStoryMessage("渡船靠岸。", kind: .assistant, session: session, after: nil)
        let store = f.store
        let service = f.service
        let config = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!,
                                             model: "summary")
        cast.personaID = other.id
        let switched = cast
        do {
            _ = try await StoryBranchAnalysis.run(turn: turn, interval: 1, sessionID: session.id, store: store,
                                                 customPromptTemplate: nil, configuration: config, owner: session) { _,_ in
                _ = try await service.updateStoryCast(switched, expected: session)
                return #"{"summary":"旧身份的整理","entries":[{"content":"仅前一视角知道"}]}"#
            }
            Issue.record("The old persona's result was published")
        } catch StoryTurnError.staleCount {}
        let actual = try await store.storyCastSnapshot(session.id)
        #expect(actual.profile?.cast?.personaID == other.id)
        let history = await StoryTaskScheduler.shared.snapshot(sessionID:session.id,turn:turn.sequence)
        let attempt = try #require(history.entries.first { $0.kind == .memory })
        #expect(attempt.phase == .failed && attempt.attempts == 1)
        #expect(try await store.savedStorySummaries(sessionID: session.id).isEmpty)
        #expect(try await store.storyWorldBookEntries(sessionID: session.id).isEmpty)
        do {
            _ = try await StoryBranchAnalysis.run(turn: turn, interval: 1, sessionID: session.id, store: store,
                                                 customPromptTemplate: nil, configuration: config, owner: session) { _,_ in
                Issue.record("The previous persona reached the transport after switching")
                return "{}"
            }
            Issue.record("A queued analysis used the previous persona")
        } catch StoryTurnError.staleCount {}
        #expect(try await store.storyTurns(sessionID: session.id) == [turn])
    }

    @Test func visibleAnalysisOutlivesHiddenTailDeletionAndFollowsForkedPrefix() async throws {
        let fixture = try EPUBLibraryFixture()
        defer { fixture.remove() }
        let cast = StoryCast(playerName: "访客", characterName: "守门人", isPureTavern: false)
        let session = try await fixture.service.startStory(book: nil, roleKind: .original, roleName: "访客",
            premise: "", profile: cast.applying(to: .init()), title: "渡口")
        let id = session.id
        defer {
            StoryContinuityLedgerStore.clear(sessionID: id)
            StoryCharacterVisualStore.clear(sessionID: id)
        }
        let prior = StoryWorldBookRecord(sessionID: id, content: "旧船期", constant: true)
        try await fixture.store.saveStoryWorldBookEntry(prior)
        let locked = StoryContinuityFact(kind: .establishedFact, subject: "船主", detail: "手工锁定")
        StoryContinuityLedgerStore.upsert(locked, sessionID: id)
        StoryContinuityLedgerStore.applyManualStateAnchorEdit(sessionID: id, effectiveTurnIndex: 0, currentTime: "清晨")
        let visible = try await fixture.service.writeStoryMessage("渡船靠岸。", kind: .assistant, session: session, after: nil)
        let hidden = try await fixture.service.writeStoryMessage("HIDDEN_LINE", kind: .system, session: session, after: visible)
        try await fixture.store.importStoryVariables(.init(sessionID: id, values: ["later": "尾缀"]))
        let later = StoryWorldBookRecord(sessionID: id, content: "之后添加", constant: true)
        try await fixture.store.saveStoryWorldBookEntry(later)
        StoryContinuityLedgerStore.upsert(.init(kind: .establishedFact, subject: "尾缀", detail: "无关",
                                                 effectiveTurnIndex: 2), sessionID: id)
        StoryCharacterVisualStore.upsert(.init(name: "尾缀角色", effectiveTurnIndex: 2), sessionID: id)
        // User-created rows can be undated. Updating one must not invent it in an earlier frame.
        StoryContinuityLedgerStore.upsert(.init(kind: .establishedFact, subject: "新条", detail: "旧值",
                                                 locked: false), sessionID: id)
        StoryCharacterVisualStore.upsert(.init(name: "后加角色"), sessionID: id)

        let reply = """
        {"summary":"船到渡口","entries":[{"id":"\(prior.id)","content":"新船期"},{"content":"渡口木牌","keywords":["木牌"]}],
         "continuityFacts":[{"subject":"船主","detail":"拒绝覆盖"},{"subject":"尾缀","detail":"无关"},
                            {"subject":"新条","detail":"新值"},{"subject":"渡船","detail":"靠岸"}],
         "stateAnchor":{"currentLocation":"渡口","currentTime":"傍晚"},
         "visualUpdates":[{"name":"尾缀角色","outfit":"拒绝回写"},{"name":"后加角色","outfit":"绿衣"},{"name":"船工","outfit":"蓝衣"}]}
        """
        let configuration = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!,
                                                    model: "summary")
        let store = fixture.store
        await #expect(throws: StoryTurnError.self) {
            try await StoryBranchAnalysis.run(turn: visible, interval: 1, sessionID: id, store: store,
                                              customPromptTemplate: nil, configuration: configuration) { _, _ in
                #"{"summary":"失败","entries":[{"content":"先插入"},{"id":"missing","content":"拒绝"}],"visualUpdates":[{"name":"撤销","outfit":"灰衣"}]}"#
            }
        }
        #expect(try await store.storyWorldBookEntries(sessionID: id) == [prior, later])
        #expect(try await store.savedStorySummaries(sessionID: id).isEmpty)
        #expect(StoryCharacterVisualStore.load(sessionID: id).map(\.name) == ["尾缀角色", "后加角色"])
        _ = try await StoryBranchAnalysis.run(turn: visible, interval: 1, sessionID: id, store: fixture.store,
                                               customPromptTemplate: nil, configuration: configuration) { _, bytes in
            #expect(!String(decoding: bytes, as: UTF8.self).contains("HIDDEN_LINE"))
            return reply
        }
        let fact = try #require(StoryContinuityLedgerStore.load(sessionID: id).first { $0.subject == "渡船" })
        let sheet = try #require(StoryCharacterVisualStore.load(sessionID: id).first { $0.name == "船工" })
        #expect(fact.automaticTurn == 1 && sheet.automaticTurn == 1)
        #expect(sheet.portrait.firstRequest == .pending && sheet.portrait.pendingSessionID == id)
        var forkedSheet = sheet
        forkedSheet.portrait.firstRequest = .restored
        forkedSheet.portrait.pendingSessionID = nil
        #expect(StoryContinuityLedgerStore.load(sessionID: id).contains { $0.subject == "新条" && $0.detail == "新值" })
        #expect(StoryCharacterVisualStore.load(sessionID: id).contains { $0.name == "后加角色" && $0.outfitTokens == "绿衣" })
        let reopened = try LibraryStore(root: fixture.managed)
        let fork = try await reopened.forkStory(sessionID: id, after: 1, expectedCount: 2)
        defer {
            StoryContinuityLedgerStore.clear(sessionID: fork.id)
            StoryCharacterVisualStore.clear(sessionID: fork.id)
        }
        #expect(try await reopened.storyWorldBookEntries(sessionID: id).contains(later))
        try await reopened.deleteLatestStoryTurn(sessionID: id, turnID: hidden.id, expectedCount: 2)
        for branch in [id, fork.id] {
            let rows = try await reopened.storyWorldBookEntries(sessionID: branch)
            #expect(rows.map(\.content) == ["新船期", "渡口木牌"])
            #expect(rows.last?.keywords == ["木牌"])
            #expect(rows.allSatisfy { $0.analysisHistory?.last?.sequence == 1 })
            #expect(try await reopened.exportStoryVariables(sessionID: branch).values["later"] == nil)
            #expect(try await reopened.savedStorySummaries(sessionID: branch).map(\.text) == ["船到渡口"])
            #expect(StoryContinuityLedgerStore.load(sessionID: branch) == [locked, fact])
            #expect(StoryCharacterVisualStore.load(sessionID: branch) == [branch == id ? sheet : forkedSheet])
            let anchor = StoryContinuityLedgerStore.loadStateAnchor(sessionID: branch)
            #expect(anchor.currentLocation == "渡口" && anchor.currentTime == "清晨")
        }
        // The original A and B shared one pre-turn snapshot. Only B acquired A's analysis.
        try await reopened.deleteLatestStoryTurn(sessionID: id, turnID: visible.id, expectedCount: 1)
        #expect(try await reopened.storyWorldBookEntries(sessionID: id) == [prior])
        #expect(StoryContinuityLedgerStore.load(sessionID: id) == [locked])
        #expect(StoryCharacterVisualStore.load(sessionID: id).isEmpty)
        #expect(try await reopened.savedStorySummaries(sessionID: id).isEmpty)
        #expect(StoryCharacterVisualStore.load(sessionID: fork.id) == [forkedSheet])
    }

    private func checkRepairRouting(_ service: LibraryService, sessionID: UUID, turnID: UUID,
                                    chat: StoryModelConfiguration) async throws {
        var shared = chat
        shared.credentialScope = .summary
        var assigned = StoryModelConfiguration(
            endpoint: URL(string: "https://fixture.invalid/v1/completions")!, model: "fixture",
            runtime: .init(streamEnabled: false, firstTokenTimeoutSeconds: 23,
                           protocolSettings: .init(kind: .text, template: .chatML)))
        let profileID = UUID()
        assigned.credentialScope = .summary
        assigned.assignedProfileID = profileID
        assigned.assignedProfileRevision = UUID()
        assigned.featureBinding = (.stageSummary, profileID)
        for expected in [shared, assigned] {
            let draft = try await service.prepareStoryMemoryRepair(sessionID: sessionID, turnID: turnID,
                                                                   configuration: expected)
            #expect(draft.endpoint == expected.endpoint)
            #expect(draft.model == expected.model)
            await #expect(throws: CancellationError.self) {
                try await service.runConfirmedMemoryRepair(draft) { sent, bytes in
                    #expect(sent == expected)
                    #expect(sent.credentialScope == .summary)
                    #expect(bytes == draft.body)
                    throw CancellationError()
                }
            }
        }
    }

    private func checkPartialAuthority() throws {
        let held = StoryMemoryFact(kind:"possession",subject:"钥匙",value:"甲",evidence:"甲拿着钥匙。")
        let f = held.evidence, doubt = "乙开始怀疑丙。", unknown = "有人转述，地图不见了。"
        for body in [doubt + f, f + doubt, f + unknown] {
            #expect(StoryMemoryProtocol.pendingFacts(body) == [held])
            #expect(StoryMemoryProtocol.localProposal(body) == nil)
            #expect(throws: (any Error).self) { try StoryMemoryFact.validate([held], narration:body) }
        }
        for body in [f + f + doubt, f + "乙接过钥匙。" + doubt, f + unknown + f, unknown + f,
                     "我听阿青说，地图在北门。" + f + doubt, "甲说：门开了。" + f + doubt,
                     "假设天黑了。" + f + doubt, "若是这样。" + f + doubt, "梦里天黑了。" + f + doubt,
                     f + doubt + "我记错了。", f + doubt + "“还没说完", "“" + f + "”" + doubt,
                     f + doubt + "尾句未完", f + unknown + "所以都是假的。", "风过长廊。" + f] {
            #expect(StoryMemoryProtocol.pendingFacts(body).isEmpty)
        }
        for body in ["甲说，门开了。" + f, f + "我记错了。", "梦里天黑了。" + f] {
            #expect(throws: (any Error).self) { try StoryMemoryFact.validate([held], narration:body) }
        }
    }
}
