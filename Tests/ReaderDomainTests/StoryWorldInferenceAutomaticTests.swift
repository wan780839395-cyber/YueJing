import Foundation
import Testing
@testable import ReaderDomain

struct StoryWorldInferenceAutomaticTests {
    private var settings: StoryWorldSettings {
        var value = StoryWorldSettings()
        value.strategy = .balanced
        value.automaticPeople = true
        value.automaticWorld = true
        return value
    }

    private func actor(_ name: String, away: Bool = false) -> StoryCharacterVisualSheet {
        var actor = StoryCharacterVisualSheet(name: name)
        actor.dossier.firstSeenTurn = 1
        actor.dossier.presence = away ? .away : .present
        if away { actor.dossier.goal = "去云港寻友" }
        return actor
    }

    private func scene(_ minutes: Int, after previous: StoryWorldFrame? = nil) -> StoryWorldFrame {
        var stage = StorySceneRecorder.Result()
        stage.elapsed = minutes
        stage.important = minutes > 0
        return .init(turn: (previous?.cursor.turn ?? 0) + 1, prior: previous, stage: stage, source: nil, settings: settings)
    }

    private func prepare(_ frame: StoryWorldFrame, _ cast: [StoryCharacterVisualSheet],
                         work: StoryWorldInference.Work? = nil, using rules: StoryWorldSettings? = nil,
                         automatic: Bool = true) throws -> StoryWorldRequest {
        let options = rules ?? settings
        let tasks = StoryWorldInference.jobs(settings: options, frame: frame, people: cast)
        let job = try #require(work ?? tasks.first)
        let endpoint = try #require(URL(string: "https://offline.invalid/v1/chat/completions"))
        let turn = StoryTurn(id: UUID(), sequence: frame.cursor.turn, action: "继续", narration: "正文不外带")
        return try StoryWorldInference.prepare(work: job, sessionID: UUID(),
            configuration: .init(endpoint: endpoint, model: "offline"), settings: options, automatic: automatic,
            frame: frame, turn: turn, revision: 0, sheets: cast)
    }

    @Test func castEvidenceRetainsSourceOrderAndDoesNotMergeSharedTitlesOrOldPhotos() throws {
        let prose = "顾荷（引路人）先到，段竹（引路人）随后现身。"
        var frame = scene(0, after: scene(0))
        frame.stage.paragraphs = [prose]
        frame.stage.castHints = ["顾荷（引路人）", "段竹（引路人）"]
        let request = try prepare(frame, [])
        let answer = """
        {"cast":[
            {"name":"段竹","named":true,"present":true,"aliases":["引路人"],"kind":"person","evidence":"段竹（引路人）"},
            {"name":"顾荷","named":true,"present":true,"aliases":["引路人"],"kind":"person","evidence":"顾荷（引路人）"}
        ]}
        """
        let result = try StoryWorldInference.mergeAutomatic(answer, for: request, frame: &frame, current: [])
        let sheets = result.delta.sheets
        #expect(Set(sheets.map(\.name)) == ["顾荷", "段竹"])
        #expect(StoryPeople.uniqueIndex(name:"引路人", in:sheets) == nil)
        let first = try #require(sheets.first { $0.name == "顾荷" }?.firstSeenOffset)
        let last = try #require(sheets.first { $0.name == "段竹" }?.firstSeenOffset)
        #expect(first == 0 && last > first)
        var titled = actor("引路人")
        titled.referenceImagePath = "first.png"
        var named = actor("顾荷")
        named.referenceImagePath = "second.png"
        var locked = actor("卖茶人")
        locked.firstPublicTitle = locked.name
        locked.dossier.setLocked(true, for: .identity)
        var concealed = actor("老船工")
        concealed.dossier.isKnown = false
        let gone = actor("班主", away: true)
        let old = [titled, named, locked, gone, concealed]
        var later = scene(0, after: frame)
        later.stage.castHints = ["顾荷（引路人）", "童若（卖茶人）", "老船工", "班主刚刚离开", "人群"]
        later.stage.changes = [.init(id: gone.id, name: gone.name, fields: ["presence":"away"], paragraph: 0, origin: .plugin)]
        let next = try prepare(later, Array(old.dropLast()))
        let conflict = """
        {"cast":[
            {"name":"顾荷","named":true,"present":true,"aliases":["引路人"],"kind":"person","evidence":"顾荷（引路人）"},
            {"name":"童若","named":true,"present":true,"aliases":["卖茶人"],"kind":"person","evidence":"童若（卖茶人）"},
            {"name":"老船工","present":true,"kind":"person","evidence":"老船工"},
            {"name":"班主","present":true,"kind":"person","evidence":"班主刚刚离开"},
            {"kind":"group","evidence":"人群"}
        ]}
        """
        let resolved = try StoryWorldInference.mergeAutomatic(conflict, for: next, frame: &later, current: old)
        #expect(resolved.delta.sheets.map(\.id) == old.map(\.id))
        #expect(resolved.delta.sheets.map(\.referenceImagePath) == old.map(\.referenceImagePath))
        #expect(resolved.delta.sheets.map(\.name) == old.map(\.name))
        #expect(resolved.delta.sheets.allSatisfy { $0.aliases.isEmpty })
        #expect(resolved.delta.sheets.first { $0.id == gone.id } == gone)
        #expect(later.stage.present?.contains("班主") == false)
        #expect(resolved.delta.portraitIDs.isEmpty)
    }

    @Test func deferredIntroductionsUseCurrentAttendanceAndOnlyUnfilledPublicFacts() throws {
        let frame = scene(0, after: scene(0))
        let waiting = actor("晴岚")
        var away = actor("青松", away: true)
        away.dossier.companionship = .travelling
        var missing = actor("远山")
        missing.dossier.life = .missing
        var rumored = actor("浮云")
        rumored.dossier.life = .rumoredDead
        var dead = actor("旧友")
        dead.dossier.life = .deceased
        var hidden = actor("无名")
        hidden.dossier.isKnown = false
        var archived = actor("常青")
        archived.dossier.isArchived = true
        var locked = actor("秋叶")
        var local = actor("林溪")
        for key in [StoryPersonField.likes, .habits, .personality] {
            locked.dossier.setLocked(true, for: key)
            _ = local.dossier.assign("插件已补", key: key.rawValue, origin: .plugin, turn: frame.cursor.turn)
        }
        let cast = [waiting, away, missing, rumored, dead, hidden, archived, locked, local]
        let pending = StoryWorldInference.waitingPeople(cast, ids: Set(cast.map(\.id) + [UUID()]))
        #expect(pending == Set([waiting.id, away.id, missing.id, rumored.id]))
        #expect(StoryWorldInference.jobs(settings: settings, frame: frame, people: cast).isEmpty)
        let tasks = StoryWorldInference.jobs(settings: settings, frame: frame, people: cast, deferredPeople: pending)
        #expect(tasks.count == 1 && tasks.first?.targets == [waiting.id])
        let request = try prepare(frame, cast, work: tasks.first)
        #expect(Set(request.actors.keys) == [waiting.id])
        away.dossier.presence = .present
        let next = StoryWorldInference.jobs(settings: settings, frame: scene(0, after: frame), people: [away],
                                            deferredPeople: pending)
        #expect(next.first?.targets == [away.id])
    }

    @Test func onlyPublicBalancedProjectionsCanShareAnAutomaticRequest() throws {
        let frame = scene(30)
        var present = actor("阿雨")
        present.dossier.privateNotes = "不可发送的笔记"
        present.dossier.innerSelf = "未公开的内心"
        let cast = [present, actor("游商", away: true)]
        let combined = try prepare(frame, cast)
        #expect(combined.canShare && combined.includesPeople && combined.includesWorld)
        #expect(!combined.input.contains("不可发送") && !combined.input.contains("未公开") && !combined.input.contains("正文不外带"))
        let manual = try prepare(frame, cast, automatic: false)
        #expect(!manual.canShare)
        var privateScene = frame
        privateScene.state.schedule(.init(title: "私下约定", dueMinute: 15, subjects: [cast[1].name],
                                          certain: false, known: false, createdTurn: 1))
        let split = StoryWorldInference.jobs(settings: settings, frame: privateScene, people: cast)
        #expect(split.map(\.kind) == [.people, .world])
        let people = try prepare(privateScene, cast, work: split.first)
        let world = try prepare(privateScene, cast, work: split.last)
        #expect(people.canShare && !people.input.contains("私下约定"))
        #expect(!world.canShare && world.input.contains("私下约定"))
        var custom = settings
        custom.peoplePrompt = "我的个人提示"
        let separate = StoryWorldInference.jobs(settings: custom, frame: frame, people: cast)
        #expect(separate.map(\.kind) == [.people, .world])
        let privateRequest = try prepare(frame, cast, work: separate.first, using: custom)
        #expect(!privateRequest.canShare && privateRequest.instructions.contains("我的个人提示"))
        var privateSummary = frame
        privateSummary.stage.summary = "【幕后】仍须保密的情报"
        let confidential = StoryWorldInference.jobs(settings: settings, frame: privateSummary, people: cast)
        #expect(confidential.map(\.kind) == [.people, .world])
        let isolated = try prepare(privateSummary, cast, work: confidential.first)
        #expect(!isolated.canShare && !isolated.input.contains("仍须保密的情报"))
        custom.strategy = .independent
        let independent = try prepare(frame, cast, work: separate.last, using: custom)
        #expect(!independent.canShare)
    }

    @Test func markedTextNeverBecomesAnAutomaticTraitOrPublicMessage() throws {
        var frame = scene(30)
        var guest = actor("晴岚")
        guest.aliases = ["春水","<thought>私名</thought>"]
        guest.dossier.goal = "学画；幕后：私约"
        let other = actor("乔影", away:true)
        let cast = [guest, other]
        let request = try prepare(frame, cast)
        #expect(request.input.contains("春水") && !request.input.contains("私名") && !request.input.contains("私约"))
        let value = try StoryWorldInference.mergeAutomatic("""
        {"people":[{"id":"\(guest.id)","fields":{"likes":"春茶","habits":"<thought>明天出门</thought>","speech":"<reasoning>不可见</reasoning>","personality":"晴天；幕后：有密令"}}],
         "events":[{"id":"\(other.id)","cause":"赴约","outcome":"到达山门",
                    "message":{"publicExcerpt":true,"route":"bulletin","text":"已平安","location":"<reasoning>地名</reasoning>"}}]}
        """, for:request, frame:&frame, current:cast)
        let person = try #require(value.delta.sheets.first { $0.id == guest.id })
        #expect(person.dossier.likes == "春茶" && person.dossier.habits.isEmpty)
        #expect(person.dossier.speech.isEmpty && person.dossier.personality.isEmpty)
        #expect(frame.state.dispatches?.isEmpty != false && value.worldComplete)
    }

    @Test func badRowsDoNotSuppressValidSiblingsAndOnlyUnfinishedActorsReturn() throws {
        var frame = scene(30)
        let first = actor("雨青"), second = actor("千山")
        let scout = actor("寻舟", away: true), other = actor("待月", away: true)
        let cast = [first, second, scout, other]
        let request = try prepare(frame, cast)
        let result = try StoryWorldInference.mergeAutomatic("""
        {"people":[null,{"id":"\(second.id)","fields":false},{"id":"\(scout.id)","fields":{"likes":"越权"}},
          {"id":"\(first.id)","fields":{"likes":"桃花酥","habits":4,"gender":"不得推断","goal":"玩家不知的目标"}}],
         "events":[{"id":"\(other.id)","cause":"访友","outcome":12},
          {"id":"\(scout.id)","cause":"赴约","outcome":"抵达渡口","witnesses":["\(first.id)"],
           "message":{"publicExcerpt":true,"hidden":true,"route":"letter","afterMinutes":5,"text":"不能发送的密信"}}]}
        """, for: request, frame: &frame, current: cast)
        #expect(result.applied == [.people, .world] && !result.worldComplete)
        #expect(result.completedPeople == [first.id] && result.delta.ids == [first.id])
        let dossier = try #require(result.delta.sheets.first?.dossier)
        #expect(dossier.likes == "桃花酥" && dossier.habits.isEmpty && dossier.goal.isEmpty && dossier.gender.isEmpty)
        #expect(frame.assists == [.people, .world] && frame.state.lastInferredMinute == nil)
        #expect(frame.news.count == 1 && frame.news.first?.knowledge == .hidden)
        #expect(frame.state.dispatches == nil)
        #expect(Set(frame.state.background.keys) == [scout.id])
        let next = scene(0, after: frame)
        let work = StoryWorldInference.jobs(settings: settings, frame: next, people: result.delta.sheets,
                                             deferredPeople: request.targets.subtracting(result.completedPeople), deferredWorld: true)
        #expect(work.map(\.kind) == [.people, .world])
        #expect(work.first?.targets == [second.id])
        let remaining = try prepare(next, result.delta.sheets, work: work.last)
        #expect(!remaining.canShare && Set(remaining.actors.keys) == [other.id])
    }

    @Test func malformedSectionsAreIndependentAndInvalidEventsDoNotCountAsEmpty() throws {
        let visitor = actor("故人"), courier = actor("信使", away: true)
        let cast = [visitor, courier]
        var frame = scene(30)
        let request = try prepare(frame, cast)
        var other = frame
        let progress = try StoryWorldInference.mergeAutomatic("""
        {"people":{},"events":[{"id":"\(courier.id)","cause":"收到信函","outcome":"出发"}]}
        """, for: request, frame: &frame, current: cast)
        #expect(progress.applied == [.world] && progress.worldComplete && progress.completedPeople.isEmpty)
        #expect(frame.state.lastInferredMinute == 30 && frame.assists == [.world])
        for invalid in ["{}", "null", "[null]", #"[{"id":"invalid"}]"#] {
            var copy = other
            let fill = try StoryWorldInference.mergeAutomatic("""
            {"people":[{"id":"\(visitor.id)","fields":{"habits":"摩挲玉戒"}}],"events":\(invalid)}
            """, for: request, frame: &copy, current: cast)
            #expect(fill.applied == [.people] && !fill.worldComplete && fill.completedPeople == [visitor.id])
            #expect(copy.state == other.state && copy.assists == [.people])
        }
        for invalid in [#"{"events":[null]}"#, #"[{"events":[]}]"#, #"<think>{"events":[]}"#] {
            do {
                _ = try StoryWorldInference.mergeAutomatic(invalid, for: request, frame: &other, current: cast)
                Issue.record("Invalid output was treated as an evaluated no-change result.")
            } catch StoryTaskProblem.noEvidence {}
        }
        #expect(other.assists.isEmpty && other.state.lastInferredMinute == nil)
    }

    @Test func delayedAppointmentsRecheckTheCurrentCastAndEmptyEventsSettleOnce() throws {
        var owner = actor("云舟", away: true)
        owner.dossier.goal = ""
        var prior = scene(0)
        let publicPlan = StoryWorldPlan(title: "拜访", dueMinute: 15, subjects: [owner.name], certain: false, createdTurn: 1)
        let hiddenPlan = StoryWorldPlan(title: "留信", dueMinute: 20, subjects: [owner.name], certain: false, known: false, createdTurn: 1)
        prior.state.schedule(publicPlan)
        prior.state.schedule(hiddenPlan)
        var frame = scene(0, after: scene(30, after: prior))
        #expect(StoryWorldInference.jobs(settings: settings, frame: frame, people: [owner]).isEmpty)
        var here = owner
        here.dossier.presence = .present
        var managed = owner
        _ = managed.dossier.assign("已经按约赴会", key: "action", origin: .plugin, turn: frame.cursor.turn)
        for unavailable in [here, managed] {
            let tasks = StoryWorldInference.jobs(settings: settings, frame: frame, people: [unavailable], deferredWorld: true)
            #expect(tasks.isEmpty)
        }
        var repeated = frame
        repeated.stage.changes = [.init(id: owner.id, name: owner.name, fields: ["action": "按约赴会"],
                                        paragraph: 0, origin: .plugin)]
        var previousAction = owner
        _ = previousAction.dossier.assign("按约赴会", key: "action", origin: .plugin, turn: frame.cursor.turn - 1)
        let local = StoryWorldInference.jobs(settings: settings, frame: repeated, people: [previousAction], deferredWorld: true)
        #expect(local.isEmpty)
        let tasks = StoryWorldInference.jobs(settings: settings, frame: frame, people: [owner], deferredWorld: true)
        let request = try prepare(frame, [owner], work: tasks.first)
        #expect(request.planIDs == [publicPlan.id, hiddenPlan.id])
        let result = try StoryWorldInference.mergeAutomatic(#"{"events":[]}"#, for: request, frame: &frame, current: [owner])
        #expect(result.worldComplete && result.applied == [.world])
        #expect(frame.state.plans.map(\.id) == [publicPlan.id])
        #expect(frame.state.plans.first?.lastConsideredTurn == frame.cursor.turn)
        #expect(frame.state.lastInferredMinute == 30 && frame.news.isEmpty && frame.state.background.isEmpty)
        let retry = StoryWorldInference.jobs(settings: settings, frame: scene(0, after: frame), people: [owner], deferredWorld: true)
        #expect(retry.isEmpty)
    }

    @Test func aRetryCannotReplayACompletedPlanOrDuplicateAnOffstageEvent() throws {
        let actor = self.actor("秋石", away: true)
        var prior = scene(0)
        let first = StoryWorldPlan(title: "到达", dueMinute: 5, subjects: [actor.name], certain: false, createdTurn: 1)
        let second = StoryWorldPlan(title: "会友", dueMinute: 10, subjects: [actor.name], certain: false, createdTurn: 1)
        prior.state.schedule(first)
        prior.state.schedule(second)
        var frame = scene(10, after: prior)
        let request = try prepare(frame, [actor])
        let partial = try StoryWorldInference.mergeAutomatic("""
        {"events":[{"id":"\(actor.id)","planID":"\(first.id)","cause":"赴约","outcome":"抵达渡口"}]}
        """, for: request, frame: &frame, current: [actor])
        #expect(!partial.worldComplete && frame.news.count == 1)
        var later = scene(0, after: frame)
        let jobs = StoryWorldInference.jobs(settings: settings, frame: later, people: [actor], deferredWorld: true)
        let retry = try prepare(later, [actor], work: jobs.first)
        #expect(retry.planIDs == [second.id])
        let attempted = try StoryWorldInference.mergeAutomatic("""
        {"events":[{"id":"\(actor.id)","planID":"\(first.id)","cause":"重放","outcome":"伪造的不同结果"},
                   {"id":"\(actor.id)","planID":"\(second.id)","cause":"套用","outcome":"抵达渡口"},
                   {"id":"\(actor.id)","planID":"\(second.id)","cause":"见到故友","outcome":"交换了信件"}]}
        """, for: retry, frame: &later, current: [actor])
        #expect(attempted.applied == [.world] && later.news.count == 1)
        #expect(later.news.first?.text.contains("交换了信件") == true)
        #expect(later.state.plans.compactMap(\.lastConsideredTurn) == [frame.cursor.turn, later.cursor.turn])
        let done = StoryWorldInference.jobs(settings: settings, frame: scene(0, after: later), people: [actor], deferredWorld: true)
        #expect(done.isEmpty)
    }

    @Test func requestedKindsCurrentVisibilityAndBranchScopeAreRevalidatedBeforeMerging() throws {
        let visitor = actor("小雨"), second = actor("望舒")
        let cast = [visitor, second]
        var frame = scene(0)
        let request = try prepare(frame, cast)
        let answer = """
        {"people":[{"id":"\(visitor.id)","fields":{"likes":"松子"}},
                   {"id":"\(second.id)","private":true,"fields":{"likes":"未获许可"}}],"events":[]}
        """
        var another = scene(0)
        do {
            _ = try StoryWorldInference.mergeAutomatic(answer, for: request, frame: &another, current: cast)
            Issue.record("A reply was applied to a different branch at the same turn.")
        } catch StoryTaskProblem.changed {}
        var hidden = visitor
        hidden.dossier.isKnown = false
        do {
            _ = try StoryWorldInference.mergeAutomatic(answer, for: request, frame: &frame, current: [hidden, second])
            Issue.record("A private row or a now-hidden actor was accepted.")
        } catch StoryTaskProblem.noEvidence {}
        #expect(frame.assists.isEmpty && another.assists.isEmpty)
        let result = try StoryWorldInference.mergeAutomatic(answer, for: request, frame: &frame, current: cast)
        #expect(result.applied == [.people] && result.completedPeople == [visitor.id])
        #expect(!result.worldComplete && frame.state.lastInferredMinute == nil)
    }

    @Test func castReviewExcludesBackgroundAsidesAndAcceptsNormalizedMultiClauseEvidence() throws {
        let narration = """
        <game>
        擂台正中，沈盈抬起右手指向树荫，古铜色脸颊带笑。
        东侧石柱旁，金发紫瞳的占星师轻轻颔首，不远处那名白衣如雪的年轻女祭司静静旁观。
        </game>
        <background>
        西侧观礼台二楼，一名东洲导师低声对身旁的助教交代了一句。
        </background>
        <summary>
        - 【时空与在场】：初秋午后；演武场；在场人物：沈盈（擂台上）、金发紫瞳占星师、白衣女祭司、围观学子。
        - 【本轮事件链】：沈盈邀战，占星师与白衣女祭司旁观。
        </summary>
        <comment>场记小注，写完啦！</comment>
        """
        let parsed = try StorySceneRecorder.parse(text: narration, sheets: [], settings: settings)
        #expect(!parsed.paragraphs.joined(separator: "\n").contains("东洲导师"))
        #expect(!parsed.paragraphs.joined(separator: "\n").contains("助教"))
        #expect(!parsed.paragraphs.joined(separator: "\n").contains("场记小注"))
        #expect(parsed.castHints?.contains { $0.contains("围观学子") } != true)
        #expect(parsed.castHints?.contains { $0.contains("沈盈") } == true)

        var frame = StoryWorldFrame(turn: 1, prior: nil, stage: parsed, source: nil, settings: settings)
        let request = try prepare(frame, [])
        #expect(!request.input.contains("东洲导师") && !request.input.contains("助教"))

        let answer = """
        {"cast":[
            {"name":"沈盈","named":true,"present":true,"kind":"person","evidence":"擂台正中，沈盈抬起右手...古铜色脸颊带笑。"},
            {"name":"金发紫瞳占星师","named":false,"present":true,"kind":"person","evidence":"东侧石柱旁，金发紫瞳的占星师轻轻颔首"},
            {"name":"白衣女祭司","named":false,"present":true,"kind":"person","evidence":"不远处那名白衣如雪的年轻女祭司静静旁观。"},
            {"name":"伪造路人","named":true,"present":true,"kind":"person","evidence":"这段原文根本不存在"}
        ]}
        """
        let merged = try StoryWorldInference.mergeAutomatic(answer, for: request, frame: &frame, current: [])
        let names = Set(merged.delta.sheets.map(\.name))
        #expect(names == ["沈盈", "金发紫瞳占星师", "白衣女祭司"])
        #expect(!names.contains("伪造路人"))
    }

    @Test func modelJSONSanitizerRecoversUnescapedNewlinesAndTrailingProseAcrossDirectorDiceAndSummary() throws {
        // Real 3.8-flash director failure: raw unescaped newlines inside a JSON string literal.
        let prose = "石阶旁梧桐树影斑驳，沈盈拽着袖子向前走去。"
        let plan = try #require(try StoryIllustrationDirector.plan(prose, limit: 2))
        let directorReply = "[{\"anchor\":\"石阶旁梧桐树影斑驳\",\"prompt\":\"\n\nAt the base of the granite stairs, dappled sunlight falls across flagstones.\"}]"
        let applied = try plan.applying(directorReply)
        #expect(applied.prompts == ["At the base of the granite stairs, dappled sunlight falls across flagstones."])

        // Real 3.8-flash dice reply: valid fenced JSON with raw newline + hallucinated trailing prose.
        let diceReply = """
        ```json
        {
          "needsCheck": false,
          "reason": "切磋胜负已分，
        属于日常交际。"
        }
        ```扣在腕脉上的指尖微微一松，沈盈收了拳架。
        """
        let decision = try StoryFateDiceJudge.decision(from: diceReply)
        #expect(!decision.needsCheck && decision.reason?.contains("切磋胜负已分") == true)

        // Summary / automatic sections: accept fenced JSON with raw newline & trailing prose,
        // while still rejecting malformed envelopes like arrays or concatenated objects.
        let summaryReply = "```json\n{\"stage\":{\"summary\":\"雨后天晴，\n众人散去\"},\"events\":[]}\n```附注说明"
        let sections = try StoryAutomaticSections(summaryReply, stage: true, scene: true, publicInput: "雨")
        #expect(sections.stage != nil)
        #expect(throws: StoryTaskProblem.noEvidence) {
            _ = try StoryAutomaticSections(#"[{"events":[]}]"#, stage: true, scene: true)
        }
        #expect(throws: StoryTaskProblem.noEvidence) {
            _ = try StoryAutomaticSections(#"{"events":[]}{"stage":{}}"#, stage: true, scene: true)
        }

        // World reply decoder tolerates raw newline inside string values.
        let moveID = UUID().uuidString
        let worldRaw = "{\"people\":[],\"events\":[{\"id\":\"\(moveID)\",\"cause\":\"雨\",\"outcome\":\"停步\n避雨\"}]}"
        let worldReply = try StoryWorldReply.decode(worldRaw)
        #expect(worldReply.events?.first?.outcome == "停步\n避雨")
    }

    @Test func castReviewTwoTierAdmissionAutoPromotesCrossTurnMinorAndSupportsManualMerge() throws {
        var settings = StoryWorldSettings()
        settings.strategy = .balanced
        settings.automaticPeople = true
        settings.perTurnCastReview = true

        // Turn 1: one major named character + one minor background extra + one unnamed title.
        let turn1Text = """
        校场石阶上，沈盈抬手抱拳。角落里一名灰衣助教匆匆记账后退下。远处站着白衣女祭司。
        """
        let stage1 = try StorySceneRecorder.parse(text: turn1Text, sheets: [], settings: settings)
        var frame1 = StoryWorldFrame(turn: 1, prior: nil, stage: stage1, source: nil, settings: settings)
        let req1 = try prepare(frame1, [], using: settings)
        let ans1 = """
        {"cast":[
            {"name":"沈盈","named":true,"importance":"major","present":true,"kind":"person","evidence":"校场石阶上，沈盈抬手抱拳。"},
            {"name":"灰衣助教","named":false,"importance":"minor","present":true,"kind":"person","evidence":"角落里一名灰衣助教匆匆记账后退下。"},
            {"name":"白衣女祭司","named":false,"importance":"major","present":true,"kind":"person","evidence":"远处站着白衣女祭司。"}
        ]}
        """
        let res1 = try StoryWorldInference.mergeAutomatic(ans1, for: req1, frame: &frame1, current: [])
        let dir1 = StoryPersonDirectory(sheets: res1.delta.sheets)
        var everyoneQuery = StoryPersonQuery()
        everyoneQuery.shelf = .everyone
        var archivedQuery = StoryPersonQuery()
        archivedQuery.shelf = .archived
        let everyone1 = Set(dir1.results(everyoneQuery).map(\.name))
        let archived1 = Set(dir1.results(archivedQuery).map(\.name))
        #expect(everyone1 == ["沈盈", "白衣女祭司"])
        #expect(archived1.contains("灰衣助教"))

        // Turn 2: minor extra reappears (auto-promotes) + unnamed priestess reveals real name (in-place upgrade).
        let priestessID = try #require(res1.delta.sheets.first(where: { $0.name == "白衣女祭司" })?.id)
        let assistantID = try #require(res1.delta.sheets.first(where: { $0.name == "灰衣助教" })?.id)
        let turn2Text = """
        次日清晨，灰衣助教竟拦住了去路；白衣女祭司摘下面纱，轻声自报家门：“我叫沈清辞。”
        """
        let stage2 = try StorySceneRecorder.parse(text: turn2Text, sheets: res1.delta.sheets, settings: settings)
        var frame2 = StoryWorldFrame(turn: 2, prior: frame1, stage: stage2, source: nil, settings: settings)
        let req2 = try prepare(frame2, res1.delta.sheets, using: settings)
        let ans2 = """
        {"cast":[
            {"id":"\(assistantID.uuidString)","name":"灰衣助教","named":false,"importance":"minor","present":true,"kind":"person","evidence":"次日清晨，灰衣助教竟拦住了去路"},
            {"id":"\(priestessID.uuidString)","name":"沈清辞","aliases":["白衣女祭司"],"named":true,"importance":"major","present":true,"kind":"person","evidence":"白衣女祭司摘下面纱，轻声自报家门：“我叫沈清辞。”"}
        ]}
        """
        let res2 = try StoryWorldInference.mergeAutomatic(ans2, for: req2, frame: &frame2, current: res1.delta.sheets)
        let promoted = try #require(res2.delta.sheets.first(where: { $0.id == assistantID }))
        #expect(!promoted.dossier.isArchived && promoted.dossier.significance == .major)
        let upgraded = try #require(res2.delta.sheets.first(where: { $0.id == priestessID }))
        #expect(upgraded.name == "沈清辞" && upgraded.aliases.contains("白衣女祭司"))
        #expect(res2.delta.sheets.filter { $0.name == "白衣女祭司" || $0.name == "沈清辞" }.count == 1)

        // Manual merge combines duplicate sheets while keeping aliases and non-empty fields.
        var duplicate = StoryCharacterVisualSheet(name: "神秘女祭司", appearanceTokens: "雪白长袍")
        duplicate.dossier[.faction] = "星辰神殿"
        var mutableSheets = res2.delta.sheets + [duplicate]
        let merged = try #require(StoryPeople.merge(sourceID: duplicate.id, into: priestessID, turn: 3, in: &mutableSheets))
        #expect(merged.name == "沈清辞" && merged.aliases.contains("神秘女祭司"))
        #expect(merged.dossier[.faction] == "星辰神殿")
        #expect(!mutableSheets.contains(where: { $0.id == duplicate.id }))
    }

    @Test func worldEvolutionIntervalGatesOffstageWorkAndSeparatesFromCastReview() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        // Fresh user settings default to per-turn AI cast review, 5-turn cadence and separated offstage world pipeline.
        let fresh = StoryWorldSettings.load(defaults: defaults)
        #expect(fresh.perTurnCastReview && fresh.worldEvolutionInterval == 5 && fresh.separateWorldInference)

        var settings = StoryWorldSettings()
        settings.strategy = .balanced
        settings.automaticPeople = true
        settings.automaticWorld = true
        settings.activity = .dynamic
        settings.worldEvolutionInterval = 5
        settings.separateWorldInference = true

        // Turn 8 pure prose (no <scene> tag, no castHints): perTurnCastReview still triggers AI cast review
        // and backfills missing scene location/weather/summary from AI output.
        var perTurnSettings = settings
        perTurnSettings.perTurnCastReview = true
        let pureStage = try StorySceneRecorder.parse(text: "暮色四合，细雨淋湿青石街，谢明渊撑伞停在酒肆檐下。", sheets: [], settings: perTurnSettings)
        var frame8 = StoryWorldFrame(turn: 8, prior: nil, stage: pureStage, source: nil, settings: perTurnSettings)
        #expect(StoryWorldInference.needsCastReview(frame8, settings: perTurnSettings, people: []))
        let req8 = try prepare(frame8, [], using: perTurnSettings)
        let reply8 = """
        {"cast":[{"name":"谢明渊","named":true,"importance":"major","present":true,"kind":"person","evidence":"谢明渊撑伞停在酒肆檐下。"}],
         "scene":{"time":"暮色","location":"青石街酒肆","weather":"细雨","summary":"细雨傍晚，谢明渊撑伞停在酒肆檐下。"}}
        """
        let merged8 = try StoryWorldInference.mergeAutomatic(reply8, for: req8, frame: &frame8, current: [])
        #expect(merged8.delta.sheets.map(\.name) == ["谢明渊"])
        #expect(frame8.stage.location == "青石街酒肆" && frame8.stage.weather == "细雨" && !frame8.stage.summary.isEmpty)

        var offstage = StoryCharacterVisualSheet(name: "秋石")
        offstage.dossier.presence = .away
        offstage.dossier[.goal] = "暗访北境商会"
        let newcomer = StoryCharacterVisualSheet(name: "林月")
        var activeNewcomer = newcomer
        activeNewcomer.dossier.firstSeenTurn = 1
        activeNewcomer.dossier.presence = .present
        let people = [activeNewcomer, offstage]

        var stage = StorySceneRecorder.Result()
        stage.summary = "渡口雨停。"
        stage.elapsed = 30
        stage.paragraphs = ["渡口雨停。"]
        stage.important = true
        let frame1 = StoryWorldFrame(turn: 1, prior: nil, stage: stage, source: nil, settings: settings)
        let jobsTurn1 = StoryWorldInference.jobs(settings: settings, frame: frame1, people: people)
        // Turn 1 is not a multiple of 5: people job runs, offstage world waits.
        #expect(jobsTurn1.contains(where: { $0.kind == .people }))
        #expect(!jobsTurn1.contains(where: { $0.purposes.contains(.world) }))

        var turn5Newcomer = activeNewcomer
        turn5Newcomer.dossier.firstSeenTurn = 5
        let frame5 = StoryWorldFrame(turn: 5, prior: frame1, stage: stage, source: nil, settings: settings)
        let jobsTurn5 = StoryWorldInference.jobs(settings: settings, frame: frame5, people: [turn5Newcomer, offstage])
        // Turn 5 runs BOTH people and world as two separate independent requests because separateWorldInference == true.
        #expect(jobsTurn5.count == 2)
        #expect(jobsTurn5.contains(where: { $0.kind == .people && $0.purposes == [.people] }))
        #expect(jobsTurn5.contains(where: { $0.kind == .world && $0.purposes == [.world] }))

        settings.worldEvolutionInterval = 0
        let jobsManualOnly = StoryWorldInference.jobs(settings: settings, frame: frame5, people: [turn5Newcomer, offstage])
        #expect(!jobsManualOnly.contains(where: { $0.purposes.contains(.world) }))
    }

    @Test func castReviewInfersContextualGenderUpdatesFullDossierPostPortraitAndIndexesPrologueIdempotently() throws {
        var settings = StoryWorldSettings()
        settings.strategy = .balanced
        settings.automaticPeople = true
        settings.perTurnCastReview = true

        // 1. Prologue (turn 0): indexes opening characters, allows contextual gender from "她/少女",
        //    and polishes sparse protagonist appearance without overwriting player-locked identity.
        var hero = StoryCharacterVisualSheet(name: "陆尘", isProtagonist: true)
        hero.dossier.firstSeenTurn = 0
        hero.dossier.gender = "男"
        hero.dossier.setLocked(true, for: .gender)
        let prologueText = "暮春细雨里，陆尘独立石阶。青衣姑娘苏青瓷撑伞而来，她眉目清冷，腰悬一柄青竹折扇。"
        let stage0 = try StorySceneRecorder.parse(text: prologueText, sheets: [hero], settings: settings)
        let source0 = StoryIllustrationSource(opening: prologueText)
        var frame0 = StoryWorldFrame(turn: 0, prior: nil, stage: stage0, source: source0, settings: settings)
        #expect(StoryWorldInference.needsCastReview(frame0, settings: settings, people: [hero]))
        let jobs0 = StoryWorldInference.jobs(settings: settings, frame: frame0, people: [hero])
        let job0 = try #require(jobs0.first(where: { $0.kind == .people }))
        #expect(job0.reviewCast && job0.targets.contains(hero.id))
        let endpoint = try #require(URL(string: "https://offline.invalid/v1/chat/completions"))
        let req0 = try StoryWorldInference.prepare(
            work: job0, sessionID: UUID(), configuration: .init(endpoint: endpoint, model: "offline"),
            settings: settings, automatic: true, frame: frame0, turn: nil, revision: 0, sheets: [hero]
        )
        let reply0 = """
        {"cast":[
            {"id":"\(hero.id.uuidString)","name":"陆尘","named":true,"importance":"major","present":true,"kind":"person",
             "evidence":"暮春细雨里，陆尘独立石阶。",
             "fields":{"gender":"女","appearance":"身姿挺拔的年轻剑客，雨丝轻落黑发肩头","location":"石阶"}},
            {"name":"苏青瓷","named":true,"importance":"major","present":true,"kind":"person",
             "evidence":"青衣姑娘苏青瓷撑伞而来，她眉目清冷，腰悬一柄青竹折扇。",
             "fields":{"gender":"女","apparentAge":"豆蔻少女","appearance":"眉目清冷的青衣撑伞姑娘，气度从容","weapon":"青竹折扇","mood":"沉静"}}
        ]}
        """
        let res0 = try StoryWorldInference.mergeAutomatic(reply0, for: req0, frame: &frame0, current: [hero])
        let heroAfter0 = try #require(res0.delta.sheets.first(where: { $0.id == hero.id }))
        #expect(heroAfter0.dossier.gender == "男") // Player-locked gender is strictly preserved.
        #expect(heroAfter0.appearanceTokens.contains("年轻剑客"))
        #expect(heroAfter0.dossier.location == "石阶")

        var su = try #require(res0.delta.sheets.first(where: { $0.name == "苏青瓷" }))
        // Neither "姑娘" nor "她" contains literal "女", yet contextual judgment succeeds as `.inferred`.
        #expect(su.dossier.gender == "女" && su.dossier.fact(.gender)?.origin == .inferred)
        #expect(su.dossier.apparentAge == "豆蔻少女" && su.dossier.fact(.apparentAge)?.origin == .inferred)
        #expect(su.hasPortraitBasics()) // Scheme A: ready for automatic first portrait without explicit age.
        #expect(res0.delta.portraitIDs.contains(su.id))

        // 2. Simulate portrait already drawn for 苏青瓷, then turn 2 reveals exact age, faction, realm, and injury.
        su.referenceImagePath = "portrait-su.jpg"
        su.portrait.acceptedBodyID = nil
        let sheetsBeforeTurn2 = [heroAfter0, su]
        let turn2Text = "苏青瓷轻叹道：“我今年十九岁，出身青云宗，已是筑基初期。”她左臂仍带着剑伤。"
        let stage2 = try StorySceneRecorder.parse(text: turn2Text, sheets: sheetsBeforeTurn2, settings: settings)
        var frame2 = StoryWorldFrame(turn: 2, prior: frame0, stage: stage2, source: nil, settings: settings)
        let req2 = try prepare(frame2, sheetsBeforeTurn2, using: settings)
        let reply2 = """
        {"cast":[
            {"id":"\(su.id.uuidString)","name":"苏青瓷","named":true,"importance":"major","present":true,"kind":"person",
             "evidence":"苏青瓷轻叹道：“我今年十九岁，出身青云宗，已是筑基初期。”她左臂仍带着剑伤。",
             "fields":{"age":"十九岁","faction":"青云宗","realm":"筑基初期","injuries":"左臂剑伤","mood":"略显疲惫"}}
        ]}
        """
        let res2 = try StoryWorldInference.mergeAutomatic(reply2, for: req2, frame: &frame2, current: sheetsBeforeTurn2)
        let suAfter2 = try #require(res2.delta.sheets.first(where: { $0.id == su.id }))
        // Backfills missing age AND updates full dossier (faction/realm/injuries/mood) even after portrait is drawn.
        #expect(suAfter2.dossier.age == "十九岁" && suAfter2.dossier.fact(.age)?.origin == .story)
        #expect(suAfter2.dossier.faction == "青云宗" && suAfter2.dossier.realm == "筑基初期")
        #expect(suAfter2.dossier.injuries == "左臂剑伤" && suAfter2.dossier.mood == "略显疲惫")
        // Existing portrait is preserved and never re-queued for automatic redraw.
        #expect(suAfter2.referenceImagePath == "portrait-su.jpg")
        #expect(!res2.delta.portraitIDs.contains(su.id))
    }

    @Test func unnamedCrossParagraphCastAttestationAcceptsBlondeAstrologerAndRejectsHallucinatedNamed() throws {
        var settings = StoryWorldSettings()
        settings.strategy = .balanced
        settings.automaticPeople = true
        settings.perTurnCastReview = true
        var hero = StoryCharacterVisualSheet(name: "张玄", isProtagonist: true)
        hero.dossier.firstSeenTurn = 0
        let prose = """
        月光洒进广场，一名有着金色长发的年轻女子站在石阶高处，肩章印着帝国观星台的徽记，掌中捧着一只铜质星盘。
        人群稍稍退开，那位金发紫瞳的占星师轻声开口，似乎看穿了张玄身上的气运。
        """
        let stage = try StorySceneRecorder.parse(text: prose, sheets: [hero], settings: settings)
        var frame = StoryWorldFrame(turn: 1, prior: nil, stage: stage, source: nil, settings: settings)
        let request = try prepare(frame, [hero], using: settings)
        let reply = """
        {"cast":[
            {"name":"金发占星师","named":false,"importance":"major","present":true,"kind":"person",
             "aliases":["占星师","紫眸占星师"],
             "evidence":"一名有着金色长发的年轻女子站在石阶高处，肩章印着帝国观星台的徽记，掌中捧着一只铜质星盘。",
             "fields":{"gender":"女","faction":"帝国观星台","appearance":"金色长发与紫瞳的优雅年轻占星师","weapon":"铜质星盘"}},
            {"name":"完全捏造的林无名","named":true,"importance":"major","present":true,"kind":"person",
             "evidence":"人群稍稍退开，那位金发紫瞳的占星师轻声开口",
             "fields":{"gender":"男","appearance":"凭空编造的陌生人"}}
        ]}
        """
        let result = try StoryWorldInference.mergeAutomatic(reply, for: request, frame: &frame, current: [hero])
        let astrologer = try #require(result.delta.sheets.first(where: { $0.name == "金发占星师" }))
        #expect(astrologer.dossier.gender == "女")
        #expect(astrologer.dossier.faction == "帝国观星台")
        #expect(astrologer.dossier.presence == .present)
        #expect(astrologer.aliases.contains("占星师"))
        #expect(!result.delta.sheets.contains(where: { $0.name == "完全捏造的林无名" }))
    }

    @Test func threeLayerAutoDepartureTransitionsAwayAndProtectsProtagonistAndTravellingPartner() throws {
        var settings = StoryWorldSettings()
        settings.strategy = .balanced
        settings.automaticPeople = true
        settings.perTurnCastReview = true

        var hero = StoryCharacterVisualSheet(name: "陆尘", isProtagonist: true)
        hero.dossier.firstSeenTurn = 0
        hero.dossier.presence = .present

        var travelling = StoryCharacterVisualSheet(name: "苏青瓷", isProtagonist: false)
        travelling.dossier.firstSeenTurn = 1
        travelling.dossier.recordAppearance(1)
        travelling.dossier.presence = .present
        travelling.dossier.companionship = .travelling

        var chasedOff = StoryCharacterVisualSheet(name: "赵阔", isProtagonist: false)
        chasedOff.dossier.firstSeenTurn = 1
        chasedOff.dossier.recordAppearance(1)
        chasedOff.dossier.presence = .present

        var leftBehind = StoryCharacterVisualSheet(name: "店掌柜", isProtagonist: false)
        leftBehind.dossier.firstSeenTurn = 1
        leftBehind.dossier.recordAppearance(1)
        leftBehind.dossier.presence = .present

        var silentMinor = StoryCharacterVisualSheet(name: "巡夜差役", isProtagonist: false)
        silentMinor.dossier.firstSeenTurn = 1
        silentMinor.dossier.recordAppearance(1)
        silentMinor.dossier.presence = .present
        silentMinor.dossier.significance = .minor
        silentMinor.dossier.isArchived = true

        var silentSupporting = StoryCharacterVisualSheet(name: "白衣剑客", isProtagonist: false)
        silentSupporting.dossier.firstSeenTurn = 1
        silentSupporting.dossier.recordAppearance(1)
        silentSupporting.dossier.presence = .present
        silentSupporting.dossier.significance = .supporting

        let initial = [hero, travelling, chasedOff, leftBehind, silentMinor, silentSupporting]
        var prior = StoryWorldFrame(turn: 1, prior: nil, stage: .init(location: "青石客栈", summary: "众人聚在青石客栈", present: initial.map(\.name)), source: nil, settings: settings)
        prior.state.location = "青石客栈"

        // Layer 1 (explicit AI present: false) + Layer 2 (clear location change to 云海藏经阁):
        let turn2Prose = "赵阔见势不妙转身离去。陆尘带着人离开客栈，来到云海藏经阁翻阅古籍。"
        var stage2 = try StorySceneRecorder.parse(text: turn2Prose, sheets: initial, settings: settings)
        stage2.location = "云海藏经阁"
        var frame2 = StoryWorldFrame(turn: 2, prior: prior, stage: stage2, source: nil, settings: settings)
        frame2.state.location = "云海藏经阁"
        let req2 = try prepare(frame2, initial, using: settings)
        #expect(req2.input.contains("currentlyPresent"))
        #expect(req2.knownCast[chasedOff.id] != nil)
        let reply2 = """
        {"cast":[
            {"id":"\(chasedOff.id.uuidString)","name":"赵阔","kind":"person","present":false,
             "evidence":"赵阔见势不妙转身离去。"},
            {"id":"\(hero.id.uuidString)","name":"陆尘","named":true,"importance":"major","present":true,"kind":"person",
             "evidence":"陆尘带着人离开客栈，来到云海藏经阁翻阅古籍。","fields":{"location":"云海藏经阁"}}
        ]}
        """
        let res2 = try StoryWorldInference.mergeAutomatic(reply2, for: req2, frame: &frame2, current: initial)
        let byName2: [String: StoryCharacterVisualSheet] = Dictionary(uniqueKeysWithValues: res2.delta.sheets.map { ($0.name, $0) })
        #expect(byName2["陆尘"]?.dossier.presence == .present)
        #expect(byName2["苏青瓷"]?.dossier.presence == .present) // Travelling partner is NEVER auto-departed by location switch.
        #expect(byName2["赵阔"]?.dossier.presence == .away) // Layer 1 explicit departure.
        #expect(byName2["店掌柜"]?.dossier.presence == .away) // Layer 2 location-change departure.
        #expect(frame2.state.present?.contains("赵阔") != true)
        #expect(frame2.state.present?.contains("店掌柜") != true)

        // Layer 3 (same location, consecutive silent turns: minor >= 2, supporting >= 5):
        var minorAt3 = silentMinor
        var supportAt3 = silentSupporting
        let sheetsSameLoc = [hero, travelling, minorAt3, supportAt3]
        var priorSameLoc = StoryWorldFrame(turn: 2, prior: nil, stage: .init(location: "云海藏经阁", summary: "云海藏经阁内", present: sheetsSameLoc.map(\.name)), source: nil, settings: settings)
        priorSameLoc.state.location = "云海藏经阁"
        let turn3Prose = "陆尘静静翻过下一卷竹简，阁内鸦雀无声。"
        var stage3 = try StorySceneRecorder.parse(text: turn3Prose, sheets: sheetsSameLoc, settings: settings)
        stage3.location = "云海藏经阁"
        var frame3 = StoryWorldFrame(turn: 3, prior: priorSameLoc, stage: stage3, source: nil, settings: settings)
        frame3.state.location = "云海藏经阁"
        let req3 = try prepare(frame3, sheetsSameLoc, using: settings)
        let reply3 = """
        {"cast":[
            {"id":"\(hero.id.uuidString)","name":"陆尘","named":true,"importance":"major","present":true,"kind":"person",
             "evidence":"陆尘静静翻过下一卷竹简，阁内鸦雀无声。","fields":{}}
        ]}
        """
        let res3 = try StoryWorldInference.mergeAutomatic(reply3, for: req3, frame: &frame3, current: sheetsSameLoc)
        let byName3: [String: StoryCharacterVisualSheet] = Dictionary(uniqueKeysWithValues: res3.delta.sheets.map { ($0.name, $0) })
        #expect(byName3["巡夜差役"]?.dossier.presence == .away) // Minor departs after 2 silent turns (3 - 1 == 2).
        #expect(byName3["白衣剑客"]?.dossier.presence == .present) // Supporting stays until 5 silent turns.

        minorAt3 = try #require(byName3["巡夜差役"])
        supportAt3 = try #require(byName3["白衣剑客"])
        let sheetsTurn6 = [hero, travelling, minorAt3, supportAt3]
        var frame6 = StoryWorldFrame(turn: 6, prior: frame3, stage: stage3, source: nil, settings: settings)
        frame6.state.location = "云海藏经阁"
        let req6 = try prepare(frame6, sheetsTurn6, using: settings)
        let res6 = try StoryWorldInference.mergeAutomatic(reply3, for: req6, frame: &frame6, current: sheetsTurn6)
        let byName6: [String: StoryCharacterVisualSheet] = Dictionary(uniqueKeysWithValues: res6.delta.sheets.map { ($0.name, $0) })
        #expect(byName6["白衣剑客"]?.dossier.presence == .away) // Supporting departs after 5 silent turns (6 - 1 == 5).
        #expect(byName6["苏青瓷"]?.dossier.presence == .present) // Travelling partner still protected.
        #expect(byName6["陆尘"]?.dossier.presence == .present) // Protagonist still protected.
    }

    @Test func castReviewAcceptsTrailingEllipsisQuoteVariantsStitchedQuotesAndUnnamedCueCoreference() throws {
        var settings = StoryWorldSettings()
        settings.strategy = .balanced
        settings.automaticPeople = true
        settings.perTurnCastReview = true

        var hero = StoryCharacterVisualSheet(name: "月", isProtagonist: true)
        hero.dossier.firstSeenTurn = 0
        let prose1 = """
        那是清河书院号称体修第一天才的沈盈。她居高临下地朝你抬起下巴，笑道：“要不要上来陪师姐过两招？”
        左侧树荫下站着一名白衣如雪的年轻女祭司，她一头柔顺的浅亚麻色长发披在肩头。
        再往右一点，是一位皮肤略带小麦色的姑娘，身着西南雨林特有的短打皮甲，身后探出一条色泽暗红的尻尾。
        """
        let stage1 = try StorySceneRecorder.parse(text: prose1, sheets: [hero], settings: settings)
        var frame1 = StoryWorldFrame(turn: 1, prior: nil, stage: stage1, source: nil, settings: settings)
        let req1 = try prepare(frame1, [hero], using: settings)
        let reply1 = """
        {"cast":[
            {"name":"沈盈","named":true,"importance":"major","present":true,"kind":"person",
             "evidence":"那是清河书院号称体修第一天才的沈盈。……‘要不要上来陪师姐过两招？’",
             "fields":{"gender":"女","appearance":"古铜色肌肤的高马尾体修女子","outfit":"火红束腰短褶与高开叉红裙"}},
            {"name":"白衣女祭司","named":false,"importance":"major","present":true,"kind":"person",
             "evidence":"左侧树荫下站着一名白衣如雪的年轻女祭司，她一头柔顺的浅亚麻色长发披在肩头……",
             "fields":{"gender":"女","appearance":"浅亚麻色长发的清冷女祭司","outfit":"雪白长袍"}},
            {"name":"西南雨林少女","named":false,"importance":"major","present":true,"kind":"person",
             "aliases":["皮甲少女"],
             "evidence":"是一位皮肤略带小麦色的姑娘，身着西南雨林特有的短打皮甲，身后探出一条色泽暗红的尻尾。",
             "fields":{"gender":"女","species":"半兽族","appearance":"小麦色皮肤、身后探出暗红尻尾的姑娘","outfit":"西南雨林短打皮甲"}},
            {"name":"江甫","named":true,"importance":"major","present":true,"kind":"person",
             "evidence":"江甫归来","fields":{"gender":"男"}}
        ]}
        """
        let res1 = try StoryWorldInference.mergeAutomatic(reply1, for: req1, frame: &frame1, current: [hero])
        let fang = try #require(res1.delta.sheets.first(where: { $0.name == "沈盈" }))
        let priestess = try #require(res1.delta.sheets.first(where: { $0.name == "白衣女祭司" }))
        let hunter = try #require(res1.delta.sheets.first(where: { $0.name == "西南雨林少女" }))
        #expect(fang.dossier.gender == "女")
        #expect(priestess.dossier.gender == "女")
        #expect(hunter.dossier.species == "半兽族")
        #expect(!res1.delta.sheets.contains(where: { $0.name == "江甫" })) // Off-scene hallucination still blocked.

        // Turn 2: prose refers to the unnamed hunter by a new nickname ("皮甲长尾姑娘") without repeating "西南雨林少女".
        // `knownCast` must still include her visual `cue`, and AI returning her `id` must update in-place without duplicating!
        let prose2 = "石墩旁那位皮甲长尾姑娘轻笑一声，甩了甩暗红长尾。"
        let stage2 = try StorySceneRecorder.parse(text: prose2, sheets: res1.delta.sheets, settings: settings)
        var frame2 = StoryWorldFrame(turn: 2, prior: frame1, stage: stage2, source: nil, settings: settings)
        let req2 = try prepare(frame2, res1.delta.sheets, using: settings)
        #expect(req2.knownCast[hunter.id] != nil)
        #expect(req2.input.contains("西南雨林短打皮甲") || req2.input.contains("暗红尻尾"))
        let reply2 = """
        {"cast":[
            {"id":"\(hunter.id.uuidString)","name":"皮甲长尾姑娘","named":false,"importance":"major","present":true,"kind":"person",
             "evidence":"石墩旁那位皮甲长尾姑娘轻笑一声，甩了甩暗红长尾。",
             "fields":{"mood":"兴致勃勃"}}
        ]}
        """
        let res2 = try StoryWorldInference.mergeAutomatic(reply2, for: req2, frame: &frame2, current: res1.delta.sheets)
        let hunterCards = res2.delta.sheets.filter { $0.id == hunter.id || $0.name == "皮甲长尾姑娘" }
        #expect(hunterCards.count == 1)
        let updatedHunter = try #require(hunterCards.first)
        #expect(updatedHunter.name == "西南雨林少女") // Stable unnamed card name, no flickering.
        #expect(updatedHunter.aliases.contains("皮甲长尾姑娘")) // New handle absorbed as alias.
        #expect(updatedHunter.dossier.mood == "兴致勃勃")
    }
}
