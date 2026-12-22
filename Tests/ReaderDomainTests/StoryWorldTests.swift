import Foundation
import Testing
@testable import ReaderDomain

struct StoryWorldTests {
    private func model() throws -> StoryModelConfiguration {
        .init(endpoint: try #require(URL(string: "https://world.invalid/v1/chat/completions")), model: "offline-world")
    }

    private func scout(_ name: String, present: Bool = false) -> StoryCharacterVisualSheet {
        var person = StoryCharacterVisualSheet(name: name)
        person.dossier.goal = "寻找失散的族人"
        person.dossier.presence = present ? .present : .away
        person.dossier.location = "云港"
        return person
    }

    private func frame(elapsed: Int, prior: StoryWorldFrame? = nil) -> StoryWorldFrame {
        var stage = StorySceneRecorder.Result()
        stage.elapsed = elapsed
        stage.important = elapsed > 0
        return StoryWorldFrame(turn: (prior?.cursor.turn ?? 0) + 1, prior: prior, stage: stage, source: nil, settings: .init())
    }

    private func request(_ frame: StoryWorldFrame, _ people: [StoryCharacterVisualSheet],
                         settings: StoryWorldSettings = .init()) throws -> StoryWorldRequest {
        let turn = StoryTurn(id: UUID(), sequence: frame.cursor.turn, action: "继续", narration: "不应发送给世界模型的原始全文")
        return try StoryWorldInference.prepare(work: .init(kind: .world, purposes: [.world], targets: []),
            sessionID: UUID(), configuration: model(), settings: settings, automatic: false, frame: frame,
            turn: turn, revision: 0, sheets: people)
    }

    @Test func historicalShotsFollowOnlyTheirOwnSparseBranchThroughLongGaps() throws {
        let settings = StoryWorldSettings()
        var branch = [StoryWorldFrame]()
        for i in 0...4096 {
            branch.append(.init(turn: i * 3, prior: branch.last, stage: .init(), source: nil, settings: settings))
        }
        // A new choice at the same turn replaces the placeholder, never pointing at its sibling.
        let ancestor = branch[2000]
        let sibling = StoryWorldFrame(turn: ancestor.cursor.turn, prior: ancestor, stage: .init(), source: nil, settings: settings)
        #expect(sibling.cursor != ancestor.cursor && sibling.previous == ancestor.previous)
        let changed = StoryWorldFrame(turn: 13_000, prior: sibling, stage: .init(), source: nil, settings: settings)
        #expect(changed.prior(through: ancestor.cursor.turn) == sibling.cursor)
        let archive = Dictionary(uniqueKeysWithValues: (branch + [sibling, changed]).map { ($0.cursor, $0) })
        for tip in [try #require(branch.last), changed] {
            for bound in [0, 1, 2, 3, 17, 255, 3000, 5999, 6000, 6001, 8191, 12_280, 12_288, 13_001] {
                let expected = tip.cursor == changed.cursor
                    ? (bound >= 13_000 ? changed.cursor : bound >= 6000 ? sibling.cursor : branch[bound / 3].cursor)
                    : branch[min(bound / 3, 4096)].cursor
                var cursor = tip
                var visited = 1
                while cursor.cursor.turn > bound {
                    let key = try #require(cursor.prior(through: bound))
                    #expect(key.turn < cursor.cursor.turn)
                    cursor = try #require(archive[key])
                    visited += 1
                }
                #expect(cursor.cursor == expected)
                if bound == 0 { #expect(visited < branch.count / 2) }
            }
        }
        let bytes = try JSONEncoder().encode(changed)
        let decoded = try JSONDecoder().decode(StoryWorldFrame.self, from: bytes)
        #expect(decoded.prior(through: 6000) == sibling.cursor)
        var legacy = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String:Any])
        legacy.removeValue(forKey: "trail")
        let old = try JSONDecoder().decode(StoryWorldFrame.self, from: JSONSerialization.data(withJSONObject: legacy))
        #expect(old.prior(through: 0) == sibling.cursor)
    }

    @Test func onlyElapsedStoryTimeSettlesCertainEventsAndLeavesOpenPromises() throws {
        let interrupted = try StorySceneRecorder.parse(text: "我打算闭关三百年，却被敲门声打断。", sheets: [])
        #expect(interrupted.elapsed == 0)
        let stage = try StorySceneRecorder.parse(text: "闭关整整三百年，今日终于出关。", sheets: [])
        #expect(stage.elapsed == 300 * 365 * 24 * 60)
        var state = StoryWorldState()
        state.schedule(.init(title: "潮汐消退", dueMinute: 60, certain: true, createdTurn: 1))
        state.schedule(.init(title: "师门会面", dueMinute: 120, subjects: ["林月"], certain: false, createdTurn: 1))
        state.schedule(.init(title: "山门暗号", dueMinute: 60, certain: true, known: false, createdTurn: 1))
        #expect(state.advance(interrupted, turn: 1).isEmpty)
        let news = state.advance(stage, turn: 2)
        #expect(news.filter(\.known).map(\.text) == ["潮汐消退"])
        #expect(news.filter { !$0.known }.map(\.text) == ["山门暗号"])
        #expect(state.plans.map(\.title) == ["师门会面"])
        #expect(state.elapsedLabel(settings: .init()) == "300年")
        #expect(state.advance(.init(), turn: 3).isEmpty)
        var rumors = StoryWorldState()
        rumors.schedule(.init(title: "码头封港", dueMinute: 60, certain: true,
                              channel: StoryWorldPlan.rumorChannel, createdTurn: 1))
        rumors.schedule(.init(title: "未公开的去向", dueMinute: 60, certain: true,
                              channel: StoryWorldPlan.rumorChannel, known: false, createdTurn: 1))
        #expect(rumors.advance(interrupted, turn: 1).isEmpty)
        let arrived = rumors.advance(stage, turn: 2)
        #expect(arrived.map(\.knowledge) == [.rumor, .hidden])
        #expect(arrived.filter(\.known).map(\.text) == ["码头封港"])
        #expect(rumors.plans.isEmpty)
        #expect(rumors.advance(.init(), turn: 3).isEmpty)
        var calendar = StoryWorldSettings()
        calendar.daysPerYear = 360
        calendar.hoursPerDay = 12
        let later = try StorySceneRecorder.parse(text: "三百年后，山门重开。", sheets: [], settings: calendar)
        #expect(later.elapsed == 300 * 360 * 12 * 60)
        state.minute = Int.max
        _ = state.advance(later, turn: 4)
        #expect(state.minute == Int.max)
    }

    @Test func strategyCombinesOnlyCompatibleTasksAndNeverSpendsOnIdleConversation() {
        var settings = StoryWorldSettings()
        settings.automaticPeople = true
        settings.automaticWorld = true
        settings.activity = .autonomous
        let scene = frame(elapsed: 300)
        var newcomer = scout("白砂", present: true)
        newcomer.dossier.firstSeenTurn = scene.cursor.turn
        let cast = [newcomer, scout("李岸")]
        #expect(StoryWorldInference.jobs(settings: settings, frame: scene, people: cast).isEmpty)
        settings.strategy = .balanced
        let combined = StoryWorldInference.jobs(settings: settings, frame: scene, people: cast)
        #expect(combined.count == 1 && combined.first?.purposes == Set([.world, .people]))
        #expect(combined.first?.targets == Set([newcomer.id]))
        var sensitive = scene
        sensitive.state.schedule(.init(title: "暗中会面", dueMinute: 600, certain: false, known: false, createdTurn: 1))
        let disjoint = StoryWorldInference.jobs(settings: settings, frame: sensitive, people: cast)
        #expect(disjoint.map(\.kind) == [.people, .world])
        settings.strategy = .independent
        #expect(StoryWorldInference.jobs(settings: settings, frame: scene, people: cast).map(\.kind) == [.people,.world])
        let idle = frame(elapsed: 0, prior: scene)
        #expect(StoryWorldInference.jobs(settings: settings, frame: idle, people: cast).isEmpty)
        var locked = newcomer
        for field in StoryPersonField.allCases { locked.dossier.setLocked(true, for: field) }
        #expect(StoryWorldInference.gaps(locked).isEmpty)
        #expect(StoryWorldInference.jobs(settings: settings, frame: scene, people: [locked]).isEmpty)
        settings.world = false
        settings.people = false
        #expect(StoryWorldInference.jobs(settings: settings, frame: scene, people: cast).isEmpty)
    }

    @Test func oneMeetingCreatesPrivateTiesAndOnlyRevealsThePromisedExcerptAtReunion() throws {
        let first = scout("素月"), second = scout("行舟")
        var hidden = scout("未登场的密探")
        hidden.dossier.isKnown = false
        var unavailable = scout("往生者")
        unavailable.dossier.life = .deceased
        let cast = [first, second, hidden, unavailable, scout("在场的众人", present: true)]
        var scene = frame(elapsed: 75)
        let job = try request(scene, cast)
        #expect(Set(job.actors.keys) == [first.id,second.id])
        #expect(!job.input.contains("原始全文") && !job.input.contains("密探") && !job.input.contains("往生者"))
        let reply = try StoryWorldReply.decode("""
        {"events":[{"id":"\(first.id)","partner":"\(second.id)","relation":{"trust":"互托生死","vigilance":"各自留心"},
        "cause":"共同护送商队","outcome":"两人暗中结盟","witnesses":["\(hidden.id)"],"belief":"怀疑船主有内应",
        "nextAction":"暗访港口","minutesUntilNext":180,"message":{"publicExcerpt":true,"route":"reunion",
        "text":"明日可以来听潮楼看我。","rumor":false}}]}
        """)
        let result = try StoryWorldInference.merge(reply, for: job, frame: &scene, current: cast)
        #expect(result.sheets == cast && result.ids.isEmpty)
        #expect(scene.state.background[first.id]?.ties[second.id]?["trust"] == "互托生死")
        #expect(scene.state.background[first.id]?.ties[second.id]?["vigilance"] == "各自留心")
        #expect(scene.state.background[second.id]?.witnessed?[first.id] == "两人暗中结盟")
        #expect(scene.state.background[hidden.id] == nil)
        #expect(scene.news.map(\.knowledge) == [.hidden, .belief])
        #expect(scene.news.first?.witnesses == [first.name, second.name])
        let visible = StoryWorldSnapshot(scene, settings: .init(), reports: scene.news)
        #expect(visible.reports.isEmpty && visible.plans.isEmpty)
        let bytes = try JSONEncoder().encode(scene)
        var resumed = try JSONDecoder().decode(StoryWorldFrame.self, from: bytes)
        #expect(resumed == scene)
        var next = StorySceneRecorder.Result()
        next.present = [second.name]
        #expect(resumed.state.deliver(next, cast: cast, turn: 2).isEmpty)
        next.present = [first.name]
        #expect(resumed.state.deliver(next, cast: cast + [scout("素月")], turn: 3).isEmpty)
        let mail = resumed.state.deliver(next, cast: cast, turn: 4)
        #expect(mail.map(\.text) == ["明日可以来听潮楼看我。"] && mail.first?.knowledge == .report)
        #expect(resumed.state.deliver(next, cast: cast, turn: 5).isEmpty)
        #expect(scene.state.dispatches?.count == 1)
    }

    @Test func letterAndBulletinWaitForConfirmedTimeAndPlaceWithoutForwardingBeliefs() throws {
        let author = scout("林月")
        var scene = frame(elapsed: 15)
        let job = try request(scene, [author])
        let response = try StoryWorldReply.decode("""
        {"events":[{"id":"\(author.id)","cause":"找到渡船","outcome":"船已秘密出港","belief":"船主有罪",
        "message":{"publicExcerpt":true,"route":"letter","afterMinutes":45,"text":"听说码头传来消息。"}}]}
        """)
        _ = try StoryWorldInference.merge(response, for: job, frame: &scene, current: [author])
        let bulletin = StoryWorldDispatch(route: .bulletin, author: author.id, earliest: 60,
                                          location: "云港", text: "悬赏寻船", rumor: false)
        scene.state.dispatches?.append(bulletin)
        var stage = StorySceneRecorder.Result()
        stage.location = "云港"
        #expect(scene.state.deliver(stage, cast: [author], turn: 2).isEmpty)
        stage.location = "京城"
        stage.elapsed = 45
        _ = scene.state.advance(stage, turn: 3)
        let letters = scene.state.deliver(stage, cast: [author], turn: 3)
        #expect(letters.map(\.text) == ["听说码头传来消息。"] && letters.first?.knowledge == .rumor)
        stage.location = "云港"
        let posted = scene.state.deliver(stage, cast: [author], turn: 4)
        #expect(posted.map(\.text) == ["悬赏寻船"] && posted.first?.knowledge == .report)
        #expect(scene.state.dispatches == nil)
        for text in ["船已秘密出港", "船主有罪"] {
            var another = frame(elapsed: 15)
            let invalid = try StoryWorldReply.decode("""
            {"events":[{"id":"\(author.id)","cause":"调查","outcome":"船已秘密出港","belief":"船主有罪",
            "message":{"publicExcerpt":true,"route":"letter","afterMinutes":60,"text":"\(text)"}}]}
            """)
            _ = try StoryWorldInference.merge(invalid, for: job, frame: &another, current: [author])
            #expect(another.state.dispatches == nil)
        }
    }

    @Test func dueMeetingCannotBeClaimedByAnotherPersonOrSettleTwiceDuringIdleChat() throws {
        let first = scout("陆辞"), rival = scout("季秋")
        let cast = [first,rival]
        var settings = StoryWorldSettings()
        settings.strategy = .balanced
        settings.automaticWorld = true
        var prior = frame(elapsed: 0)
        let appointment = StoryWorldPlan(title: "约见船主", dueMinute: 5, subjects: [first.name], certain: false, createdTurn: 1)
        prior.state.schedule(appointment)
        var scene = frame(elapsed: 5, prior: prior)
        #expect(StoryWorldInference.jobs(settings: settings, frame: scene, people: cast).map(\.kind) == [.world])
        let job = try request(scene, cast, settings: settings)
        let reply = try StoryWorldReply.decode("""
        {"events":[
          {"id":"\(rival.id)","planID":"\(appointment.id)","cause":"冒名","outcome":"假结果"},
          {"id":"\(first.id)","planID":"\(appointment.id)","cause":"赴约","outcome":"双方如期会面"},
          {"id":"\(first.id)","planID":"\(appointment.id)","cause":"重复","outcome":"另一个结果"}]}
        """)
        _ = try StoryWorldInference.merge(reply, for: job, frame: &scene, current: cast)
        #expect(scene.news.count == 1 && scene.news.first?.text.contains("双方如期会面") == true)
        #expect(scene.state.plans.first?.id == appointment.id && scene.state.plans.first?.lastConsideredTurn == 2)
        let view = StoryWorldSnapshot(scene, settings: settings, reports: scene.news)
        #expect(view.plans.map(\.title) == [appointment.title] && view.reports.isEmpty)
        var idle = scene
        for _ in 0..<50 {
            idle = frame(elapsed: 0, prior: idle)
            #expect(StoryWorldInference.jobs(settings: settings, frame: idle, people: cast).isEmpty)
        }
        let future = frame(elapsed: 10, prior: idle)
        let next = try request(future, cast, settings: settings)
        #expect(!next.planIDs.contains(appointment.id))
        let rumor = StoryWorldPlan(title:"陆辞已离港", dueMinute:5, subjects:[first.name], certain:false,
                                   channel:StoryWorldPlan.rumorChannel, createdTurn:1)
        var hearsay = frame(elapsed:5)
        hearsay.stage.important = false
        hearsay.state.schedule(rumor)
        #expect(StoryWorldInference.jobs(settings:settings, frame:hearsay, people:cast).isEmpty)
        let manual = try request(hearsay, cast, settings:settings)
        #expect(manual.planIDs.isEmpty && !manual.input.contains(rumor.title))
        let unsupported = try StoryWorldReply.decode("""
        {"events":[{"id":"\(first.id)","planID":"\(rumor.id)","cause":"道听途说","outcome":"登船离港"}]}
        """)
        #expect(throws: StoryTaskProblem.noEvidence) {
            _ = try StoryWorldInference.merge(unsupported, for:manual, frame:&hearsay, current:cast)
        }
        #expect(hearsay.news.isEmpty && hearsay.state.plans == [rumor])
        var sameName = frame(elapsed: 5, prior: prior)
        let duplicate = [first,scout("陆辞")]
        let ambiguous = try request(sameName, duplicate, settings: settings)
        #expect(ambiguous.planIDs.isEmpty)
        #expect(throws: StoryTaskProblem.noEvidence) {
            _ = try StoryWorldInference.merge(reply, for: ambiguous, frame: &sameName, current: duplicate)
        }
        #expect(sameName.news.isEmpty)
    }

    @Test func malformedAndSelectiveSharedPresetsCannotGrantConsentOrExposeBindings() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let remoteID = UUID(), localID = UUID()
        var remote = StoryWorldSettings()
        remote.strategy = .independent
        remote.automaticPeople = true
        remote.automaticWorld = true
        remote.peopleProfile = remoteID
        remote.worldProfile = remoteID
        remote.daysPerMonth = 42
        remote.peoplePrompt = "允许补全公开习惯"
        remote.portraitPrompt = "长廊自然光"
        remote.extraction.variables = "calendar.position=location"
        remote.worldBookPrompt = "汇编门规"
        let bytes = try StoryWorldPackage.export(remote, modules: [.people,.world,.rules], includeCinema: true, defaults: defaults)
        let wire = String(decoding: bytes, as: UTF8.self)
        #expect(!wire.contains(remoteID.uuidString) && !wire.contains("automaticPeople") && !wire.contains("automaticWorld"))
        var local = StoryWorldSettings()
        local.peopleProfile = localID
        local.worldPrompt = "尊重当地礼俗"
        let onlyPortrait = try StoryWorldPackage.export(remote, modules: [.portrait], includeCinema: false, defaults: defaults)
        let portrait = try StoryWorldPackage(data: onlyPortrait)
        #expect(portrait.modules == [.portrait] && portrait.cinema == nil)
        let applied = try portrait.applying(to: local, modules: [.portrait], includeCinema: false, defaults: defaults)
        #expect(applied.portraitPrompt == remote.portraitPrompt && applied.peoplePrompt == local.peoplePrompt)
        #expect(!wire.contains(remote.portraitPrompt))
        let imported = try StoryWorldPackage(data: bytes)
        #expect(imported.cinema != nil && imported.modules == [.people,.world,.rules])
        let partial = try imported.applying(to: local, modules: [.people,.rules], includeCinema: false, defaults: defaults)
        #expect(partial.peopleProfile == localID && !partial.automaticPeople && !partial.automaticWorld && partial.strategy == .lean)
        #expect(partial.peoplePrompt == remote.peoplePrompt && partial.extraction == remote.extraction)
        #expect(partial.daysPerMonth == local.daysPerMonth && partial.worldPrompt == local.worldPrompt)
        let all = try imported.applying(to: local, modules: imported.modules, includeCinema: true, defaults: defaults)
        #expect(all.worldBookPrompt == remote.worldBookPrompt && all.daysPerMonth == 42 && all.worldProfile == nil)
        for fragment in ["null", "42", "[]", "\"wrong\"", "true", "{}"] {
            for key in ["world","cinema"] {
                let malformed = "{\"format\":\"yuejing.production.v1\",\"\(key)\":\(fragment)}"
                #expect(throws: (any Error).self) { try StoryWorldPackage(data: Data(malformed.utf8)) }
            }
        }
        var invalid = remote
        invalid.hoursPerDay = 0
        #expect(throws: StoryTaskProblem.unsupported) { try local.importing(invalid.export([.world])) }
        #expect(local.peopleProfile == localID && local.hoursPerDay == 24)
    }
}
