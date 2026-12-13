import Foundation
import GRDB
import Testing
@testable import ReaderDomain

struct StoryMemoryRepairTests {
    private typealias Fact = StoryMemoryFact

    private static func array(_ facts: [Fact]) throws -> String {
        String(decoding:try JSONEncoder().encode(facts),as:UTF8.self)
    }

    private static func parse(_ packet: String, format: StoryModelSSEParser.Format = .json,
                              kind: StoryModelProtocol = .chat, displayThoughts: Bool = false) throws -> String {
        var parser = StoryModelSSEParser(format:format,protocolKind:kind,includeReasoning:displayThoughts)
        for byte in packet.utf8 { _ = try parser.feed(byte) }
        return try parser.finish()
    }

    private static func answer(_ content: String) throws -> String {
        let message = ["reasoning_content":"</thinking> [\"伪造答案\"] <thinking>","content":content]
        let packet = try JSONSerialization.data(withJSONObject:["choices":[["message":message,"finish_reason":"stop"]]])
        return try parse(String(decoding:packet,as:UTF8.self))
    }

    @Test func structuredMemoryUsesAnswerChannelOnly() throws {
        let json = #"{"choices":[{"message":{"reasoning_content":"分析","content":"[]"},"finish_reason":"stop"}]}"#
        #expect(try Self.parse(json) == "[]")
        #expect(try Self.parse(json,displayThoughts:true) == "<thinking>\n分析\n</thinking>\n\n[]")
        #expect(try Self.answer("[1,2]") == "[1,2]")
        #expect(throws:StoryModelTransportError.empty) { try Self.answer("") }
        let sse = [
            #"data: {"choices":[{"delta":{"reasoning":"隐藏"}}]}"#,
            #"data: {"choices":[{"delta":{"content":"["}}]}"#,
            #"data: {"choices":[{"delta":{"reasoning_content":"另一段"}}]}"#,
            #"data: {"choices":[{"delta":{"content":"]"},"finish_reason":"stop"}]}"#,
            "data: [DONE]"
        ].joined(separator:"\n\n") + "\n\n"
        #expect(try Self.parse(sse,format:.stream) == "[]")
        let gemini = #"{"candidates":[{"content":{"parts":[{"thought":true,"text":"分析"},{"text":"[]"}]},"finishReason":"STOP"}]}"#
        #expect(try Self.parse(gemini,kind:.gemini) == "[]")
        #expect(throws:StoryModelTransportError.length) { try Self.parse(json.replacingOccurrences(of:"stop",with:"length")) }
    }

    @Test func evidenceKeepsSeparateSlotsAndRejectsReports() throws {
        let line = String(repeating:"河面水光粼粼，",count:44) + "林月来到石桥，林月浑身湿透。"
        let source = """
        <think_nya>听说林月到了北门。私下安排。</think_nya>
        <details><summary>卡片</summary>林月来到钟楼。</details>
        <game>守卫说：“那人已经死了。”
        \(line)
        旁白：秋石推开了门。
        我听阿朔说，信件藏在北门。</game>
        """
        let body = StoryMemorySource(source).text
        #expect(!body.contains("私下安排") && !body.contains("钟楼"))
        #expect(body.contains(line))
        let location = Fact(kind:"position",subject:"林月",value:"石桥",evidence:line)
        let state = Fact(kind:"status",subject:"林月",value:"浑身湿透",evidence:line)
        let event = Fact(kind:"event",subject:"秋石",value:"推开了门",evidence:"旁白：秋石推开了门。")
        let report = Fact(kind:"knowledge",subject:"我｜转述｜阿朔｜信件藏在北门",value:"听闻未证",evidence:"我听阿朔说，信件藏在北门。")
        let good = try Self.array([location,state,event,report])
        let all = try StoryMemoryEvidence.verify("<thinking>猜测 []</thinking>\n" + good,narration:source,previous:[])
        #expect(Set(all.additions.map(\.kind)) == ["location","state","event","knowledge"])
        #expect(all.unverified == 0)
        let invalid = [
            Fact(kind:"location",subject:"林月",value:"钟楼",evidence:"林月来到钟楼。"),
            Fact(kind:"location",subject:"信件",value:"北门",evidence:report.evidence),
            Fact(kind:"state",subject:"那人",value:"已经死了",evidence:"那人已经死了。"),
            Fact(kind:"location",subject:"秋石",value:"石桥",evidence:line)
        ]
        let mixed = try StoryMemoryEvidence.verify(Self.array(invalid+[location,state]),narration:source,previous:[])
        #expect(mixed.additions.count == 2 && mixed.unverified == invalid.count)
        let evidence = "林月来到石桥。"
        let claim = Fact(kind:"location",subject:"林月",value:"石桥",evidence:evidence)
        for text in ["传闻如下：\n", "如果", "甲说道：“", "我梦见", "守卫说", "甲说：门开了。"] {
            #expect(throws:(any Error).self) {
                try StoryMemoryEvidence.verify(Self.array([claim]),narration:text + evidence,previous:[])
            }
        }
        let duplicate = #"[{"kind":"event","\u006bind":"location","subject":"林月","value":"石桥","evidence":"林月来到石桥。"}]"#
        #expect(throws:(any Error).self) { try StoryMemoryEvidence.verify(duplicate,narration:evidence,previous:[]) }
        #expect(throws:(any Error).self) { try StoryMemoryEvidence.verify("[]",narration:evidence,previous:[]) }
        #expect(throws:(any Error).self) {
            try StoryMemoryEvidence.verify(Self.array([claim]),narration:"林月来<think>到</think>到石桥。",previous:[])
        }
        #expect(throws:(any Error).self) {
            try StoryMemoryEvidence.verify(Self.array([claim]),narration:evidence + "我记错了。",previous:[])
        }
        let key = Fact(kind:"possession",subject:"钥匙",value:"甲",evidence:"甲拿着钥匙。")
        let unresolved = try StoryMemoryEvidence.verify(Self.array([key]),narration:key.evidence+"乙怀疑丙。",previous:[])
        #expect(unresolved.additions == [key] && unresolved.unverified > 0)
        let conflict = Fact(kind:"possession",subject:"钥匙",value:"乙",evidence:"乙接过钥匙。")
        #expect(throws:StoryMemoryRepairProblem.self) {
            try StoryMemoryEvidence.verify(Self.array([key,conflict]),narration:key.evidence+conflict.evidence,previous:[])
        }
    }

    @Test func repairChecksClauseOrderAndEvidenceBeforeClosing() throws {
        let key = Fact(kind:"possession", subject:"钥匙", value:"甲", evidence:"甲拿着钥匙。")
        let place = Fact(kind:"location", subject:"林月", value:"南门", evidence:"林月来到南门。")
        let story = key.evidence + place.evidence
        #expect(StoryMemoryEvidence.local(story) == nil)
        #expect(StoryMemoryEvidence.local(key.evidence)?.additions == [key])
        let first = try StoryMemoryEvidence.verify(Self.array([key]),narration:story,previous:[])
        #expect(first.additions == [key] && first.unverified == 1)
        for reply in ["[]", try Self.array([key])] {
            #expect(throws:StoryMemoryRepairProblem.self) {
                try StoryMemoryEvidence.verify(reply,narration:story,previous:[key])
            }
        }
        let next = try StoryMemoryEvidence.verify(Self.array([place]),narration:story,previous:[key])
        #expect(next.additions == [place] && next.unverified == 0)
        let omitted = "甲进入南门。"
        #expect(StoryMemoryEvidence.local(omitted) == nil)
        #expect(throws:StoryMemoryRepairProblem.self) {
            try StoryMemoryEvidence.verify("[]",narration:omitted,previous:[])
        }
        let compound = "甲拿着钥匙，甲把钥匙交给乙。"
        let stale = Fact(kind:"possession",subject:"钥匙",value:"甲",evidence:compound)
        let final = Fact(kind:"possession",subject:"钥匙",value:"乙",evidence:compound)
        #expect(throws:StoryMemoryRepairProblem.self) {
            try StoryMemoryEvidence.verify(Self.array([stale]),narration:compound,previous:[])
        }
        let valid = try StoryMemoryEvidence.verify(Self.array([final]),narration:compound,previous:[])
        #expect(valid.additions == [final] && valid.unverified == 0)
        let change = "林月变得紧张，林月随后变得平静。"
        let outdated = Fact(kind:"state",subject:"林月",value:"紧张",evidence:change)
        let settled = Fact(kind:"state",subject:"林月",value:"平静",evidence:change)
        #expect(throws:StoryMemoryRepairProblem.self) {
            try StoryMemoryEvidence.verify(Self.array([outdated]),narration:change,previous:[])
        }
        #expect(try StoryMemoryEvidence.verify(Self.array([settled]),narration:change,previous:[]).unverified == 0)
        let partial = try StoryMemoryEvidence.verify(Self.array([place,stale]),narration:compound+place.evidence,previous:[])
        #expect(partial.additions == [place] && partial.unverified > 0)
        let both = "甲拿着钥匙，林月进入南门。"
        let one = Fact(kind:"possession",subject:"钥匙",value:"甲",evidence:both)
        #expect(try StoryMemoryEvidence.verify(Self.array([one]),narration:both,previous:[]).unverified == 1)
        let duplicate = Fact(kind:"location",subject:"林月",value:"错处",evidence:"林月来到错处。")
        let kept = try StoryMemoryEvidence.verify(Self.array([place,duplicate]),narration:place.evidence,previous:[])
        #expect(kept.additions == [place] && kept.unverified == 1)
        for reply in ["[]",try Self.array([place])] {
            let closed = try StoryMemoryEvidence.verify(reply,narration:place.evidence,previous:kept.additions)
            #expect(closed.additions.isEmpty && closed.unverified == 0)
            for extra in ["乙怀疑丙。","林月进入北门。","林月浑身湿透。","传闻如下：甲拿着钥匙。"] {
                #expect(throws:StoryMemoryRepairProblem.self) {
                    try StoryMemoryEvidence.verify(reply,narration:place.evidence+extra,previous:kept.additions)
                }
            }
        }
        let intro = "来人姓沈，名宜。"
        let known = Fact(kind:"knowledge",subject:"沈宜｜《航程札记》藏在桌上",value:"已知",evidence:"沈宜获悉《航程札记》藏在桌上。")
        let named = try StoryMemoryEvidence.verify(Self.array([place,known]),narration:intro+known.evidence+place.evidence,previous:[])
        #expect(named.additions.count == 2 && named.unverified == 0)
        #expect(throws:StoryMemoryRepairProblem.self) {
            try StoryMemoryEvidence.verify(Self.array([known]),narration:known.evidence+intro,previous:[])
        }
    }

    @Test func repairKeepsHiddenCommentsAndReportsOutOfFacts() throws {
        let place = Fact(kind:"location",subject:"林月",value:"石桥",evidence:"林月来到石桥。")
        let hidden = "<div>面板</div>私密备注"
        for markup in ["<!--\(hidden)-->", "[img:\(hidden)]", "<think>\(hidden)</think>"] {
            let raw = "序章。\(markup)\(place.evidence)"
            let visible = StoryMemorySource(raw).text
            #expect(!visible.contains("私密备注") && !visible.contains("面板"))
            #expect(visible.contains("序章。") && visible.contains(place.evidence))
            #expect(try StoryMemoryEvidence.verify(Self.array([place]),narration:raw,previous:[]).unverified == 0)
        }
        #expect(!StoryMemorySource("序章。<!--\(hidden)").text.contains("私密备注"))
        let key = Fact(kind:"possession",subject:"钥匙",value:"甲",evidence:"甲拿着钥匙。")
        let relay = Fact(kind:"knowledge",subject:"我｜转述｜阿朔｜信件藏在北门",value:"听闻未证",evidence:"我听阿朔说，信件藏在北门。")
        let reported = relay.evidence + key.evidence
        let partial = try StoryMemoryEvidence.verify(Self.array([relay,key]),narration:reported,previous:[])
        #expect(partial.additions == [relay] && partial.unverified > 0)
        #expect(throws:StoryMemoryRepairProblem.self) {
            try StoryMemoryEvidence.verify("[]",narration:reported,previous:[relay])
        }
        let seen = Fact(kind:"knowledge",subject:"我｜亲见｜信件藏在北门",value:"亲见",evidence:"我亲眼看见信件藏在北门。")
        let independent = try StoryMemoryEvidence.verify(Self.array([seen,key]),narration:seen.evidence+key.evidence,previous:[])
        #expect(independent.additions.count == 2 && independent.unverified == 0)
        for ending in ["原来这一切都是梦。","原来只是场梦。","这不是真的。"] {
            #expect(throws:StoryMemoryRepairProblem.self) {
                try StoryMemoryEvidence.verify(Self.array([place]),narration:place.evidence+ending,previous:[])
            }
        }
        let real = Fact(kind:"location",subject:"梦璃",value:"南门",evidence:"梦璃来到南门。")
        let kept = try StoryMemoryEvidence.verify(Self.array([key,real]),narration:key.evidence+real.evidence,previous:[])
        #expect(kept.additions.count == 2 && kept.unverified == 0)
        for wrapped in ["《虚构片段。林月来到石桥。》", "〔虚构片段。林月来到石桥。〕", "'虚构片段。林月来到石桥。'"] {
            #expect(throws:StoryMemoryRepairProblem.self) {
                try StoryMemoryEvidence.verify(Self.array([place]),narration:wrapped,previous:[])
            }
        }
        for invalid in [Fact(kind:"possession",subject:"钥匙",value:"甲拒绝",evidence:"甲拒绝接过钥匙。"),
                        Fact(kind:"location",subject:"甲拒绝",value:"南门",evidence:"甲拒绝进入南门。")] {
            #expect(throws:StoryMemoryRepairProblem.self) {
                try StoryMemoryEvidence.verify(Self.array([invalid]),narration:invalid.evidence,previous:[])
            }
        }
    }

    private actor Calls {
        var count = 0
        func record() -> Int {
            defer { count += 1 }
            return count
        }
    }

    @Test func pendingBranchComparisonTracksVerifiedRepairs() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let cast = StoryCast(playerName: "我", mode: .roleplay, isPureTavern: false)
        let room = try await f.service.startStory(book:nil,roleKind:.original,roleName:"我",premise:"",
                                                 profile:cast.applying(to:.init()),title:"渡口")
        let config = StoryModelConfiguration(endpoint:URL(string:"https://fixture.invalid/v1/chat/completions")!,model:"offline")
        let earlier = Fact(kind:"possession",subject:"钥匙",value:"甲",evidence:"甲拿着钥匙。")
        let recent = Fact(kind:"possession",subject:"钥匙",value:"乙",evidence:"甲拿着钥匙，甲把钥匙交给乙。")
        let place = Fact(kind:"location",subject:"林月",value:"南门",evidence:"林月来到南门。")
        let initial = try await f.service.prepareStoryGeneration(session:room,expectedCount:0,action:"查看",configuration:config,preset:nil)
        _ = try await f.service.runConfirmedStoryGeneration(initial) { _,_ in
            try earlier.evidence + StoryMemoryProtocol.marker + Self.array([earlier])
        }
        let second = try await f.service.prepareStoryGeneration(session:room,expectedCount:1,action:"等候",configuration:config,preset:nil)
        let turn = try await f.service.runConfirmedStoryGeneration(second) { _,_ in
            recent.evidence + "<!--<div>面板</div>私密备注-->" + place.evidence + StoryMemoryProtocol.marker + "{bad"
        }
        let child = try await f.service.forkStory(sessionID:room.id,after:1,expectedCount:2)
        let pending = try await f.store.storyMemoryPending(sessionID:room.id)
        try #require(pending.map(\.id) == [turn.id])
        let draft = try await f.service.prepareStoryMemoryRepair(sessionID:room.id,turnID:turn.id,configuration:config)
        #expect(!draft.messages.contains { $0.content.contains("私密备注") })
        let partial = try await f.service.runConfirmedMemoryRepair(draft) { _,body in
            #expect(!String(decoding:body,as:UTF8.self).contains("私密备注"))
            StoryTaskUsage.received(.init(inputTokens:7,outputTokens:5,totalTokens:12,isPartial:false))
            return try Self.array([recent])
        }
        #expect(!partial.complete && partial.verifiedCount == 1)
        let usage = await StoryTaskScheduler.shared.snapshot(sessionID:room.id,turn:2)
        let job = try #require(usage.entries.first { $0.kind == .memoryRepair })
        #expect(job.phase == .partial && job.attempts == 1 && job.usage?.totalTokens == 12)
        #expect(job.reason == partial.message && !job.automatic)
        let memory = try await f.store.storyMemoryContext(sessionID:room.id,action:"观察",recentStart:2)
        #expect(memory.entries.contains { $0.layer == .branchState && $0.sequence == 2 && $0.text.contains("钥匙：乙") })
        let comparison = try await f.store.storyBranchComparison(sessionID:child.id)
        let details = try #require(comparison.parent?.uniqueDetails)
        #expect(details.contains { $0.text == "乙" && $0.sequence == 2 && $0.evidence == recent.evidence && $0.label.contains("待补齐") })
        #expect(!details.contains { $0.evidence == earlier.evidence })
        #expect(comparison.branch.uniqueDetails.contains { $0.text == "甲" && $0.evidence == earlier.evidence })
        let remaining = try await f.service.prepareStoryMemoryRepair(sessionID:room.id,turnID:turn.id,configuration:config)
        let done = try await f.service.runConfirmedMemoryRepair(remaining) { _,_ in try Self.array([place]) }
        #expect(done.complete && done.verifiedCount == 2)
        let settled = try await f.store.storyBranchComparison(sessionID:child.id)
        #expect(settled.parent?.uniqueDetails.contains { $0.evidence == recent.evidence && !$0.label.contains("待补齐") } == true)
        let snapshot = await StoryTaskScheduler.shared.snapshot(sessionID:room.id,turn:2)
        #expect(snapshot.entries.filter { $0.kind == .memoryRepair && $0.phase == .succeeded }.count == 1)
        let third = try await f.service.prepareStoryGeneration(session:room,expectedCount:2,action:"看向门口",configuration:config,preset:nil)
        _ = try await f.service.runConfirmedStoryGeneration(third) { _,_ in
            "丙接过钥匙。甲怀疑乙。" + StoryMemoryProtocol.marker + "{bad"
        }
        let projected = try await f.store.storyBranchComparison(sessionID:child.id)
        let live = try #require(projected.parent?.uniqueDetails)
        #expect(live.contains { $0.text == "丙" && $0.sequence == 3 && $0.evidence == "丙接过钥匙。" })
        #expect(!live.contains { $0.evidence == recent.evidence })
        #expect(try await f.store.storyMemoryPending(sessionID:room.id).count == 1)
        try await f.store.deleteStorySession(id:child.id)
        try await f.store.deleteStorySession(id:room.id)
    }

    @Test func partialBatchSurvivesRestartAndDoesNotChargeTwice() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let cast = StoryCast(playerName: "我", mode: .roleplay, isPureTavern: false)
        let room = try await f.service.startStory(book:nil,roleKind:.original,roleName:"我",premise:"",
                                                 profile:cast.applying(to:.init()),title:"云港")
        let config = StoryModelConfiguration(endpoint:URL(string:"https://fixture.invalid/v1/chat/completions")!,model:"offline")
        var replies = [String](), turns = [StoryTurn]()
        // Four synthetic turns. Every entry is newly authored, one of the
        // fifty-six proposed quotes does not occur in the saved prose.
        for (index,count) in [15,13,13,15].enumerated() {
            let facts = (1...count).map { n in
                Fact(kind:"location",subject:"来客\(n)",value:"渡口\(index)",evidence:"来客\(n)来到渡口\(index)。")
            }
            let story = "<think_nya>私密思考和传闻</think_nya><game>" + facts.map(\.evidence).joined() + "</game>"
            let draft = try await f.service.prepareStoryGeneration(session:room,expectedCount:index,action:"观察",configuration:config,preset:nil)
            let turn = try await f.service.runConfirmedStoryGeneration(draft) { _,_ in
                story + StoryMemoryProtocol.marker + "{broken"
            }
            turns.append(turn)
            var proposed = facts
            if index == 3 { proposed[14] = Fact(kind:"location",subject:"来客15",value:"错处",evidence:"来客15来到错处。") }
            replies.append(try Self.array(proposed))
        }
        let last = try #require(turns.last)
        let initial = try await f.store.storyMemoryReview(sessionID:room.id)
        try #require(initial.turns.map(\.id) == turns.map(\.id))
        let stale = try await f.service.prepareStoryMemoryRepair(sessionID:room.id,turnID:last.id,configuration:config)
        let staleStory = try await f.service.prepareStoryGeneration(session:room,expectedCount:4,action:"等候",configuration:config,preset:nil)
        let packets = replies
        let calls = Calls()
        let result = try await f.service.runMemoryBatch(sessionID:room.id,configuration:config,expected:initial) { sent,body in
            let index = await calls.record()
            #expect(sent == config)
            let input = String(decoding:body,as:UTF8.self)
            #expect(!input.contains("私密思考") && !input.contains("YJ_MEMORY_V1"))
            #expect(!input.contains("先写完整正文"))
            let answer = try #require(packets.indices.contains(index) ? packets[index] : nil)
            return try Self.answer(answer)
        }
        #expect(!result.complete && !result.shouldNotifySuccess && result.failedSequences == [4])
        #expect(result.remoteRepairedCount == 3 && result.remainingPendingCount == 1)
        #expect(result.message.contains("14 条"))
        #expect(await calls.count == 4)
        let history = await StoryTaskScheduler.shared.snapshot(sessionID:room.id,turn:4)
        let repairs = history.entries.filter { $0.kind == .memoryRepair }
        #expect(repairs.count == 4 && repairs.filter { $0.phase == .succeeded }.count == 3)
        #expect(repairs.contains { $0.turn == 4 && $0.phase == .partial })
        let service = LibraryService(store:try LibraryStore(root:f.managed))
        let review = try await service.store.storyMemoryReview(sessionID:room.id)
        #expect(review.turns.map(\.id) == [last.id] && review.verified[last.id] == 14)
        #expect(review.turns.first?.narration.contains("私密思考") == false)
        let context = try await service.store.storyMemoryContext(sessionID:room.id,action:"观察",recentStart:4)
        #expect(context.entries.contains { $0.sequence == 4 && $0.text.contains("渡口3") && $0.text.contains("仍待整理") })
        #expect(context.entries.contains { $0.layer == .unresolved && $0.sequence == 4 })
        #expect(!context.entries.contains { $0.text.contains("错处") })
        await #expect(throws:StoryTurnError.self) {
            try await service.runConfirmedStoryGeneration(staleStory) { _,_ in Issue.record("Stale preview sent"); return "" }
        }
        await #expect(throws:StoryTurnError.self) {
            try await service.runConfirmedMemoryRepair(stale) { _,_ in Issue.record("Stale repair sent"); return "[]" }
        }
        await #expect(throws:StoryTurnError.self) {
            try await service.runMemoryBatch(sessionID:room.id,configuration:config,expected:initial) { _,_ in
                Issue.record("A stale batch was submitted")
                return "[]"
            }
        }
        let skipped = try await service.runMemoryBatch(sessionID:room.id,configuration:config) { _,_ in
            Issue.record("A partial extraction was submitted twice")
            return "[]"
        }
        #expect(!skipped.complete && skipped.failedSequences == [4])
        let child = try await service.forkStory(sessionID:room.id,after:4,expectedCount:4)
        let inherited = try await service.store.storyMemoryReview(sessionID:child.id)
        let childID = try #require(inherited.turns.first?.id)
        #expect(childID != last.id && inherited.verified[childID] == 14)
        var options = StoryTavernConfiguration()
        options.generationType = .continue
        let draft = try await service.prepareStoryGeneration(session:child,expectedCount:4,action:"",
            configuration:config,preset:nil,tavern:options)
        let continued = try await service.runConfirmedStoryGeneration(draft) { _,_ in
            "雨停了。" + StoryMemoryProtocol.marker + "[]"
        }
        let appended = try await service.store.storyMemoryReview(sessionID:child.id)
        #expect(continued.id != childID && appended.verified[continued.id] == 14)
        let correction = try await service.prepareStoryMemoryRepair(sessionID:room.id,turnID:last.id,configuration:config)
        #expect(correction.verifiedCount == 14)
        let saved = try await service.runConfirmedMemoryRepair(correction) { _,_ in
            try Self.array([Fact(kind:"location",subject:"来客15",value:"渡口3",evidence:"来客15来到渡口3。")])
        }
        #expect(saved.complete && saved.verifiedCount == 15)
        #expect(try await service.store.storyMemoryPending(sessionID:room.id).isEmpty)
        #expect(try await service.store.storyMemoryPending(sessionID:child.id).count == 1)
        #expect(try await service.store.storyTurns(sessionID:room.id) == turns)
        let next = try await service.prepareStoryGeneration(session:room,expectedCount:4,action:"听雨",
            configuration:config,preset:nil)
        let fifth = try await service.runConfirmedStoryGeneration(next) { _,_ in
            "清风吹过檐角。" + StoryMemoryProtocol.marker + "{broken"
        }
        let lost = try await service.runMemoryBatch(sessionID:room.id,configuration:config) { _,_ in
            throw StoryModelTransportError.http(503)
        }
        #expect(!lost.complete && !lost.shouldNotifySuccess && lost.remoteRepairedCount == 0 && lost.localRecoveredCount == 0)
        #expect(lost.failedSequences == [fifth.sequence] && lost.message.contains("503"))
        let retry = try await service.runMemoryBatch(sessionID:room.id,configuration:config) { _,_ in "[]" }
        #expect(retry.shouldNotifySuccess && retry.remoteRepairedCount == 1 && retry.remainingPendingCount == 0)
        let empty = try await service.runMemoryBatch(sessionID:room.id,configuration:config) { _,_ in
            Issue.record("Nothing was pending")
            return "[]"
        }
        #expect(empty.complete && !empty.shouldNotifySuccess)
        try await service.store.deleteStorySession(id:child.id)
        try await service.store.deleteStorySession(id:room.id)
    }

    @Test func v26PreservesMemoryOwnershipAcrossMigration() throws {
        let queue = try DatabaseQueue(path:":memory:")
        let migrator = LibrarySchema.migrator()
        try migrator.migrate(queue,upTo:"v25-story-source-regex")
        try queue.write { db in
            try db.execute(sql:"""
                INSERT INTO storySessions(id,bookTitle,roleKind,roleName,premise,opening,createdAt)
                    VALUES('s','合成','original','甲','','序章',0);
                INSERT INTO storyTurns(id,sessionID,sequence,action,narration,consequence)
                    VALUES('t1','s',1,'走','甲拿着钥匙。','无'),('t2','s',2,'走','林月来到石桥，林月浑身湿透。','无');
                INSERT INTO storyModelOrigins(turnID,modelName) VALUES('t1','fixture'),('t2','fixture');
                INSERT INTO storyMemoryEvents VALUES('t1','possession','钥匙','甲','甲拿着钥匙。');
                UPDATE storyMemoryJobs SET state='done' WHERE turnID='t1';
                """)
        }
        try migrator.migrate(queue)
        try queue.write { db in
            // Upgrading a populated v25 library must not queue any historical
            // turn for a paid automatic request or offer a phantom manual retry.
            let pending = try Int.fetchOne(db, sql:"SELECT COUNT(*) FROM storyAutomaticWork")
            #expect(pending == 0)
            let legacy = try String.fetchOne(db,sql:"SELECT evidence FROM storyMemoryEvents WHERE turnID='t1'")
            #expect(legacy == "甲拿着钥匙。")
            try db.execute(sql:"""
                INSERT INTO storyMemoryEvents VALUES('t2','location','林月','石桥','林月来到石桥，林月浑身湿透。');
                INSERT INTO storyMemoryEvents VALUES('t2','state','林月','浑身湿透','林月来到石桥，林月浑身湿透。');
                """)
        }
        let invalid = [
            "UPDATE storyMemoryEvents SET value='修改'",
            "DELETE FROM storyMemoryEvents",
            "INSERT INTO storyMemoryEvents VALUES('t1','event','甲','拿着钥匙','甲拿着钥匙。')",
            "INSERT INTO storyMemoryEvents VALUES('t2','event','甲','拿着钥匙','甲拿着钥匙。')",
            "INSERT INTO storyMemoryEvents VALUES('t2','location','林月','他处','林月来到石桥，林月浑身湿透。')",
            "INSERT INTO storyMemoryEvents VALUES('t2','other','林月','石桥','林月来到石桥，林月浑身湿透。')"
        ]
        for sql in invalid {
            #expect(throws:DatabaseError.self) {
                try queue.write { db in try db.execute(sql:sql) }
            }
        }
        try queue.write { db in
            let legacy = try String.fetchOne(db,sql:"SELECT state FROM storyMemoryJobs WHERE turnID='t1'")
            let pending = try String.fetchOne(db,sql:"SELECT state FROM storyMemoryJobs WHERE turnID='t2'")
            #expect(legacy == "done" && pending == "pending")
            try db.execute(sql:"""
                INSERT INTO storyMemoryEvents VALUES('t2','event','林月','来到石桥','林月来到石桥，林月浑身湿透。');
                UPDATE storyMemoryJobs SET state='done' WHERE turnID='t2';
                """)
            let count = try Int.fetchOne(db,sql:"SELECT count(*) FROM storyMemoryEvents")
            #expect(count == 4)
            try db.execute(sql:"DELETE FROM storySessions WHERE id='s'")
            let remaining = try Int.fetchOne(db,sql:"SELECT count(*) FROM storyMemoryEvents")
            let problems = try Row.fetchAll(db,sql:"PRAGMA foreign_key_check")
            #expect(remaining == 0 && problems.isEmpty)
        }
    }
}
