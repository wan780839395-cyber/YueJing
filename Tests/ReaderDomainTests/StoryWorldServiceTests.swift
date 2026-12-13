import Foundation
import Testing
@testable import ReaderDomain

struct StoryWorldServiceTests {
    private actor Recorder {
        private(set) var requests: [Data] = []
        func receive(_ data: Data) { requests.append(data) }
    }

    private func model() throws -> StoryModelConfiguration {
        .init(endpoint: try #require(URL(string: "https://fixture.invalid/v1/chat/completions")), model: "offline-world")
    }

    private func session(_ f: EPUBLibraryFixture, pure: Bool = false) async throws -> StorySession {
        let cast = StoryCast(playerName: "访客", characterName: "守门人", isPureTavern: pure)
        return try await f.service.startStory(book: nil, roleKind: .original, roleName: "访客", premise: "",
                                              profile: cast.applying(to: .init()), title: "云港")
    }

    private func play(_ f: EPUBLibraryFixture, _ session: StorySession, prior: Int, prose: String,
                      requests: Recorder = Recorder(), replacing: UUID? = nil) async throws -> StoryTurn {
        var config = StoryTavernConfiguration()
        config.illustrationMode = .off
        let draft = try await f.service.prepareStoryGeneration(session: session, expectedCount: prior, action: "走进去。",
            configuration: model(), preset: nil, tavern: config, replacingLatestTurnID: replacing)
        return try await f.service.runConfirmedStoryGeneration(draft, analysisCompletion: { _, bytes in
            await requests.receive(bytes)
            Issue.record("Ordinary play should not be sending a second text request.")
            throw StoryModelTransportError.network
        }) { _, bytes in
            await requests.receive(bytes)
            return prose
        }
    }

    private func prepare(_ f: EPUBLibraryFixture, _ id: UUID, kind: StoryTaskKind,
                         person: UUID? = nil) async throws -> StoryWorldRequest {
        let work = StoryWorldInference.Work(kind: kind, purposes: [kind], targets: Set([person].compactMap { $0 }))
        return try await f.store.prepareWorldRequest(work, sessionID: id, settings: .load(),
                                                      configuration: model(), automatic: false)
    }

    private func independentSettings() -> StoryWorldSettings {
        var settings = StoryWorldSettings()
        settings.strategy = .independent
        settings.activity = .dynamic
        settings.automaticPeople = true
        settings.automaticWorld = true
        return settings
    }

    @Test(.timeLimit(.minutes(1))) func sameFrameAssistsChargeOnceAndRefreshBeforeIndependentWork() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await session(f)
        let turn = try await play(f, room, prior:0, prose:"""
        林月推门走了进来。
        <scene>{"present":["林月"],"elapsedMinutes":60,"people":[{"name":"林月","age":26},{"name":"秋石","isKnown":true,"presence":"away","goal":"访友"}]}</scene>
        """)
        let settings = independentSettings()
        var config = try model()
        config.directStorySend = true
        let work = try await f.store.worldJobs(sessionID:room.id, after:turn, settings:settings, owner:room)
        #expect(work.map(\.kind) == [.people,.world])
        let first = try #require(work.first)
        let second = try #require(work.last)
        let person = try #require(first.targets.first)
        let request = try await f.store.prepareWorldRequest(first, sessionID:room.id, settings:settings,
            configuration:config, automatic:true, expected:turn.id)
        let stale = try await prepare(f, room.id, kind:.world)
        let actor = try #require(stale.actors.values.first(where: { $0.name == "秋石" }))
        let scheduler = StoryTaskScheduler(policy:.init())
        let calls = Recorder()
        _ = try await f.service.runWorldRequest(request, scheduler:scheduler, readSettings:{ settings }) { _, data in
            await calls.receive(data)
            // The first request is already in flight. The other purpose must
            // fail before it can send, even though the scheduler has capacity.
            do {
                _ = try await f.service.runWorldRequest(stale, scheduler:scheduler) { _, duplicate in
                    await calls.receive(duplicate)
                    return "{}"
                }
                Issue.record("Concurrent work based on the same frame was admitted.")
            } catch StoryGenerationError.busy { }
            return """
            {"people":[{"id":"\(person)","fields":{"likes":"桃花酥"}}]}
            """
        }
        #expect(await calls.requests.count == 1)
        await #expect(throws: StoryTaskProblem.changed) {
            try await f.service.runWorldRequest(stale, scheduler:scheduler) { _, data in
                await calls.receive(data)
                return "{}"
            }
        }
        let next = try await f.store.prepareWorldRequest(second, sessionID:room.id, settings:settings,
            configuration:config, automatic:true, expected:turn.id)
        #expect(next.cursor != request.cursor)
        _ = try await f.service.runWorldRequest(next, scheduler:scheduler, readSettings:{ settings }) { _, data in
            await calls.receive(data)
            return """
            {"events":[{"id":"\(actor.id)","cause":"路过故居","outcome":"留下一封信"}]}
            """
        }
        #expect(await calls.requests.count == 2)
        let tasks = await scheduler.snapshot(sessionID:room.id, turn:turn.sequence)
        #expect(tasks.textAttempts == 2 && tasks.entries.count == 2)
        #expect(try await f.service.worldSnapshot(sessionID:room.id).assists == [.people,.world])
        #expect(try await f.store.storyTurns(sessionID:room.id) == [turn])
        try await f.store.deleteStorySession(id:room.id)
    }

    @Test(.timeLimit(.minutes(1))) func pausedWorldWorkRevalidatesPeopleBeforeCharging() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await session(f)
        let turn = try await play(f,room,prior:0,prose:#"林月进店。<scene>{"present":["林月"]}</scene>"#)
        let settings = independentSettings()
        let work = try await f.store.worldJobs(sessionID:room.id, after:turn, settings:settings, owner:room)
        let first = try #require(work.first)
        let personID = try #require(first.targets.first)
        let person = try #require(StoryCharacterVisualStore.load(sessionID:room.id).first { $0.id == personID })
        var config = try model()
        config.directStorySend = true
        let request = try await f.store.prepareWorldRequest(first, sessionID:room.id, settings:settings,
            configuration:config, automatic:true, expected:turn.id)
        let scheduler = StoryTaskScheduler(policy:.init())
        let calls = Recorder()
        await scheduler.pause(true, sessionID:room.id)
        let task = Task {
            try await f.service.runWorldRequest(request, scheduler:scheduler, readSettings:{ settings }) { _, data in
                await calls.receive(data)
                return "{}"
            }
        }
        defer { task.cancel() }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by:.seconds(5))
        while clock.now < deadline {
            if await scheduler.snapshot(sessionID:room.id, turn:1).waiting > 0 { break }
            try await Task.sleep(for:.milliseconds(5))
        }
        let pending = await scheduler.snapshot(sessionID:room.id, turn:1)
        try #require(pending.waiting == 1 && pending.textAttempts == 0)
        // The paused automatic editor must not lock the player's manual action.
        let lore = try await prepare(f,room.id,kind:.worldBook)
        _ = try await f.service.runWorldRequest(lore, scheduler:scheduler) { _, data in
            await calls.receive(data)
            return #"{"keywords":["店"],"content":"临街的店","evidence":"林月进店"}"#
        }
        var updated = person
        updated.dossier.likes = "清茶"
        try StoryCharacterVisualStore.editPerson(sessionID:room.id, expected:person, replacement:updated, turn:1)
        await scheduler.pause(false, sessionID:room.id)
        await #expect(throws: StoryTaskProblem.changed) { try await task.value }
        let final = await scheduler.snapshot(sessionID:room.id, turn:1)
        #expect(final.textAttempts == 0 && final.waiting == 0)
        #expect(final.entries.first(where: { $0.kind == .people })?.attempts == 0)
        #expect(await calls.requests.count == 1)
        try await f.store.deleteStorySession(id:room.id)
    }

    @Test func sameNamePersonaSwitchRejectsPendingWorldActions() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await session(f)
        let turn = try await play(f,room,prior:0,prose:#"林月进店。<scene>{"present":["林月"]}</scene>"#)
        let person = try #require(StoryCharacterVisualStore.load(sessionID:room.id).first { $0.name == "林月" })
        let plan = try await f.store.worldPlanTarget(sessionID:room.id, turn:turn.sequence)
        let request = try await prepare(f,room.id,kind:.people,person:person.id)
        let lore = try await prepare(f,room.id,kind:.worldBook)
        let scheduler = StoryTaskScheduler(policy:.init())
        let calls = Recorder()
        let proposed = try await f.service.runWorldRequest(lore, scheduler:scheduler) { _, data in
            await calls.receive(data)
            return #"{"keywords":["店"],"content":"临街的店","evidence":"林月进店"}"#
        }
        let suggestion = try #require(proposed)
        var cast = try #require(room.profile?.cast)
        let alternate = StoryPersona(name:room.playerName)
        cast.personas.append(alternate)
        cast.personaID = alternate.id
        let replacement = cast
        await #expect(throws: StoryTaskProblem.changed) {
            try await f.service.runWorldRequest(request, scheduler:scheduler) { _, data in
                await calls.receive(data)
                _ = try await f.store.updateStoryCast(replacement, expected:room)
                return """
                {"people":[{"id":"\(person.id)","fields":{"likes":"旧身份的喜好"}}]}
                """
            }
        }
        await #expect(throws: StoryTaskProblem.changed) {
            try await f.service.runWorldRequest(request, scheduler:scheduler) { _, data in
                await calls.receive(data)
                return "{}"
            }
        }
        await #expect(throws: StoryTaskProblem.changed) {
            try await f.store.planWorldEvent(sessionID:room.id, title:"旧身份的约定", subjects:[], afterMinutes:5,
                certain:false, channel:"约定", expectedTurn:turn.sequence, expected:plan)
        }
        await #expect(throws: StoryTaskProblem.changed) { try await f.store.adoptWorldSuggestion(suggestion) }
        #expect(await calls.requests.count == 2)
        #expect(StoryCharacterVisualStore.load(sessionID:room.id).first(where: { $0.id == person.id }) == person)
        #expect(try await f.service.worldSnapshot(sessionID:room.id).plans.isEmpty)
        #expect(try await f.store.storyTurns(sessionID:room.id) == [turn])
        try await f.store.deleteStorySession(id:room.id)
    }

    @Test func normalTurnSendsOnceAndManualProfileCompletionChangesTheNextRequestOnly() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await session(f)
        let recorder = Recorder()
        let prompt = """
        林月递上一篮点心。
        <scene>{"location":"云港","present":["林月"],"people":[{"name":"林月","gender":"女性","age":"二十六岁"}]}</scene>
        """
        let turn = try await play(f, room, prior: 0, prose: prompt, requests: recorder)
        #expect(await recorder.requests.count == 1)
        #expect(turn.narration == prompt)
        let snapshot = try await f.service.worldSnapshot(sessionID: room.id)
        #expect(snapshot.recorded && snapshot.turn == 1 && snapshot.location == "云港")
        let person = try #require(StoryCharacterVisualStore.load(sessionID: room.id).first(where: { $0.name == "林月" }))
        let request = try await prepare(f, room.id, kind: .people, person: person.id)
        let body = try request.body()
        let scheduler = StoryTaskScheduler(policy: .init())
        _ = try await f.service.runWorldRequest(request, scheduler: scheduler) { _, bytes in
            #expect(bytes == body)
            #expect(request.input.contains(person.id.uuidString) && !request.input.contains("递上一篮点心"))
            #expect(!request.input.contains("守门人"))
            await recorder.receive(bytes)
            return """
            {"people":[{"id":"\(person.id)","fields":{"gender":"男性","age":"九十九岁","likes":"桃花酥","life":"deceased","privateNotes":"未知秘密"}}]}
            """
        }
        #expect(await recorder.requests.count == 2)
        let saved = try #require(StoryCharacterVisualStore.load(sessionID: room.id).first { $0.id == person.id })
        #expect(saved.dossier.gender == "女性" && saved.dossier.age == "二十六岁")
        #expect(saved.dossier.likes == "桃花酥" && saved.dossier.life != .deceased)
        let next = try await f.service.prepareStoryGeneration(session: room, expectedCount: 1, action: "问问林月的喜好。",
                                                              configuration: model(), preset: nil)
        let wire = String(decoding: next.body, as: UTF8.self)
        #expect(wire.contains("桃花酥") && !wire.contains("未知秘密"))
        #expect(try await f.store.storyTurns(sessionID: room.id) == [turn])
        #expect(await recorder.requests.count == 2)
        try await f.store.deleteStorySession(id: room.id)
        #expect(StoryWorldJournal.head(room.id) == nil)
    }

    @Test func deniedAuxiliaryRequestsKeepSavedProseAndLateRepliesCannotUndoManualChanges() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await session(f)
        let turn = try await play(f, room, prior: 0, prose: #"林月在店内。<scene>{"present":["林月"]}</scene>"#)
        let person = try #require(StoryCharacterVisualStore.load(sessionID: room.id).first { $0.name == "林月" })
        let request = try await prepare(f, room.id, kind: .people, person: person.id)
        let scheduler = StoryTaskScheduler(policy: .init())
        let originalCursor = StoryWorldJournal.head(room.id)
        await #expect(throws: StoryModelTransportError.refusal) {
            try await f.service.runWorldRequest(request, scheduler: scheduler) { _, _ in throw StoryModelTransportError.refusal }
        }
        #expect(StoryWorldJournal.head(room.id) == originalCursor)
        #expect(try await f.store.storyTurns(sessionID: room.id) == [turn])
        await #expect(throws: StoryTaskProblem.changed) {
            try await f.service.runWorldRequest(request, scheduler: scheduler) { _, _ in
                var edited = person
                edited.dossier.likes = "清茶"
                try StoryCharacterVisualStore.editPerson(sessionID: room.id, expected: person, replacement: edited, turn: 1)
                return """
                {"people":[{"id":"\(person.id)","fields":{"likes":"陈酒"}}]}
                """
            }
        }
        let current = try #require(StoryCharacterVisualStore.load(sessionID: room.id).first { $0.id == person.id })
        #expect(current.dossier.likes == "清茶")
        await #expect(throws: StoryTaskProblem.changed) {
            try await f.service.runWorldRequest(request, scheduler: scheduler) { _, _ in
                Issue.record("An outdated request must be rejected before network submission.")
                return "{}"
            }
        }
        let jobs = await scheduler.snapshot(sessionID: room.id, turn: 1)
        #expect(jobs.entries.count == 2 && jobs.entries.allSatisfy { $0.phase == .failed })
        #expect(try await f.store.storyTurns(sessionID: room.id) == [turn])
        try await f.store.deleteStorySession(id: room.id)
    }

    @Test func editedAndForkedStoryUsesOnlyItsOwnClockPhotosAndVisibleNews() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let main = try await session(f)
        let first = try await play(f, main, prior: 0, prose: #"林月归来。<scene>{"location":"临川","present":["林月"],"people":[{"name":"林月","hairColor":"黑发"}]}</scene>"#)
        try await f.store.planWorldEvent(sessionID: main.id, title: "城门开放", subjects: [], afterMinutes: 60,
                                         certain: true, channel: "公告", expectedTurn: 1)
        #expect(try await f.store.currentStorySequence(sessionID: main.id) == 1)
        let second = try await play(f, main, prior: 1, prose: #"一天后，林月一夜白头。<scene>{"location":"远山"}</scene>"#)
        let child = try await f.service.forkStory(sessionID: main.id, after: first.sequence, expectedCount: 2)
        let alternate = try await f.service.worldSnapshot(sessionID: child.id)
        #expect(alternate.minute == 0 && alternate.location == "临川" && alternate.plans.map(\.title) == ["城门开放"])
        let mainView = try await f.service.worldSnapshot(sessionID: main.id)
        #expect(mainView.minute == 1440 && mainView.location == "远山" && mainView.plans.isEmpty)
        #expect(mainView.reports.contains { $0.text == "城门开放" })
        let edited = try await f.store.editStoryTurn(sessionID: main.id, turnID: second.id, action: nil,
            narration: #"半小时后，林月仍在街头。<scene>{"location":"巷口"}</scene>"#, expected: second)
        let reopened = try LibraryStore(root: f.managed)
        #expect(try await reopened.currentStorySequence(sessionID: main.id) == 2)
        #expect(try await reopened.storyTurns(sessionID: main.id).last == edited)
        let updated = try await f.service.worldSnapshot(sessionID: main.id)
        #expect(updated.minute == 30 && updated.location == "巷口" && updated.plans.count == 1)
        #expect(!updated.reports.contains(where: { $0.text == "城门开放" }))
        #expect(StoryCharacterVisualStore.load(sessionID: main.id).first { $0.name == "林月" }?.dossier.hairColor == "黑发")
        _ = try await f.service.popLastStoryTurn(sessionID: main.id, expectedCount: 2)
        #expect(try await f.store.currentStorySequence(sessionID: main.id) == 1)
        let restored = try await f.service.worldSnapshot(sessionID: main.id)
        #expect(restored.location == "临川" && restored.minute == 0)
        try await f.store.deleteStorySession(id: main.id)
        let afterDelete = try await f.service.worldSnapshot(sessionID: child.id)
        #expect(afterDelete.location == "临川" && afterDelete.plans.map(\.title) == ["城门开放"])
        try await f.store.deleteStorySession(id: child.id)
    }

    @Test func localPlansDoNotInventScenesAndLoreRequiresVisibleEvidenceAndAdoption() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await session(f)
        try await f.store.planWorldEvent(sessionID: room.id, title: "开市", subjects: [], afterMinutes: 0,
                                         certain: false, channel: "公告", expectedTurn: 0)
        let pending = try await f.service.worldSnapshot(sessionID: room.id)
        let event = try #require(pending.plans.first)
        #expect(!pending.recorded && pending.reports.isEmpty)
        try await f.store.finishWorldEvent(sessionID: room.id, plan: event, confirmed: true)
        #expect(try await f.service.worldReports(sessionID: room.id).map(\.text) == ["开市"])
        #expect(try await f.service.worldReports(sessionID: room.id).first?.knowledge == .observed)
        _ = try await play(f, room, prior: 0, prose: "云港每日子时闭市。")
        let stationary: StoryWorldSettings = {
            var settings = StoryWorldSettings()
            settings.world = false
            return settings
        }()
        let lore = try await f.store.prepareWorldRequest(.init(kind:.worldBook, purposes:[.worldBook], targets:[]),
            sessionID:room.id, settings:stationary, configuration:model(), automatic:false)
        #expect(lore.input.contains("云港每日子时闭市") && !lore.includesWorld)
        await #expect(throws: StoryTaskProblem.disabled) {
            try await f.store.prepareWorldRequest(.init(kind:.world, purposes:[.world], targets:[]),
                sessionID:room.id, settings:stationary, configuration:model(), automatic:false)
        }
        let preview = try await prepare(f, room.id, kind: .worldBook)
        let runner = StoryTaskScheduler(policy: .init())
        await #expect(throws: StoryTaskProblem.noEvidence) {
            try await f.service.runWorldRequest(preview, scheduler: runner) { _, _ in
                #"{"content":"不能写入","keywords":["云港"],"evidence":"从未出现的证据"}"#
            }
        }
        let result = try await f.service.runWorldRequest(preview, scheduler: runner) { _, bytes in
            #expect(String(decoding: bytes, as: UTF8.self).contains("云港每日子时闭市"))
            return #"{"content":"云港集市在子时关闭","keywords":["云港"],"evidence":"云港每日子时闭市"}"#
        }
        let candidate = try #require(result)
        let before = try await f.store.storyWorldBookEntries(sessionID: room.id)
        #expect(!before.contains { $0.content == candidate.content })
        try await f.store.adoptWorldSuggestion(candidate)
        let after = try await f.store.storyWorldBookEntries(sessionID: room.id)
        #expect(after.contains { $0.sessionID == room.id.uuidString && $0.content == candidate.content })
        try await f.store.deleteStorySession(id: room.id)
    }

    @Test func rumorArrivalKeepsUnverifiedKnowledgeInTheStoryRequest() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await session(f)
        let recorder = Recorder()
        let immediate = "山主已经离世", later = "南城即将封港"
        _ = try await play(f, room, prior: 0, prose: #"守门人走来。<scene>{"present":["守门人"]}</scene>"#)
        for (title, delay) in [(immediate, 0), (later, 30)] {
            try await f.store.planWorldEvent(sessionID:room.id, title:title, subjects:["守门人"],
                afterMinutes:delay, certain:true, channel:StoryWorldPlan.rumorChannel, expectedTurn:1)
        }
        let initial = try await f.service.worldReports(sessionID:room.id)
        #expect(initial.filter { $0.text == immediate }.map(\.knowledge) == [.rumor])
        #expect(!initial.contains { $0.text == later })
        _ = try await play(f, room, prior:1, prose:"半小时后，钟声传来。", requests:recorder)
        let reports = try await f.service.worldReports(sessionID:room.id)
        #expect(reports.filter { $0.text == later }.map(\.knowledge) == [.rumor])
        _ = try await play(f, room, prior:2, prose:"灯笼照亮街道。", requests:recorder)
        let sent = await recorder.requests
        try #require(sent.count == 2)
        for (index, text) in [immediate, later].enumerated() {
            let request = try #require(try JSONSerialization.jsonObject(with:sent[index]) as? [String:Any])
            let messages = try #require(request["messages"] as? [[String:Any]])
            let content = messages.compactMap { $0["content"] as? String }.joined(separator:"\n")
            #expect(content.contains("传闻，未经证实") && content.contains(text))
            #expect(!content.contains("已知见闻"))
            if index == 0 { #expect(!content.contains(later)) }
        }
        try await f.store.planWorldEvent(sessionID:room.id, title:"守门人入城", subjects:["守门人"], afterMinutes:0,
            certain:false, channel:StoryWorldPlan.rumorChannel, expectedTurn:3)
        let pending = try await f.service.worldSnapshot(sessionID:room.id)
        let rumor = try #require(pending.plans.first { $0.isRumor })
        let before = try await f.service.prepareStoryGeneration(session:room, expectedCount:3,
            action:"看看守门人。", configuration:model(), preset:nil)
        #expect(!String(decoding:before.body, as:UTF8.self).contains(rumor.title))
        try await f.store.finishWorldEvent(sessionID:room.id, plan:rumor, confirmed:true)
        let heard = try await f.service.worldReports(sessionID:room.id)
        #expect(heard.filter { $0.text == rumor.title }.map(\.knowledge) == [.rumor])
        let after = try await f.service.prepareStoryGeneration(session:room, expectedCount:3,
            action:"看看守门人。", configuration:model(), preset:nil)
        let preview = String(decoding:after.body, as:UTF8.self)
        #expect(preview.contains("传闻，未经证实") && preview.contains(rumor.title))
        #expect(!preview.contains("已知见闻"))
        try await f.store.deleteStorySession(id:room.id)
    }

    @Test func recoveryOnlyOffersTheCurrentUnrestrictedStoryReply() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let room = try await session(f)
        #expect(try await f.store.worldRecoveryTarget(sessionID:room.id, turn:0) == nil)
        var last: StoryTurn?
        for kind in [StoryMessageKind.system, .ooc, .user] {
            let row = try await f.service.writeStoryMessage("测试消息", kind:kind, session:room, after:last)
            #expect(try await f.store.worldRecoveryTarget(sessionID:room.id, turn:row.sequence) == nil)
            await #expect(throws: StoryTaskProblem.notReady) { try await f.store.recoverWorldScene(sessionID:room.id) }
            last = row
        }
        let original = try await f.service.writeStoryMessage("北风起。", kind:.assistant, session:room, after:last)
        let old = try #require(try await f.store.worldRecoveryTarget(sessionID:room.id, turn:original.sequence))
        _ = try await f.service.popLastStoryTurn(sessionID:room.id, expectedCount:original.sequence)
        #expect(try await f.store.worldRecoveryTarget(sessionID:room.id, turn:original.sequence) == nil)
        let current = try await f.service.writeStoryMessage(#"钟响。<scene>{"location":"南岸"}</scene>"#,
                                                            kind:.narrator, session:room, after:last)
        #expect(current.sequence == original.sequence && current.id != original.id)
        #expect(try await f.store.worldRecoveryTarget(sessionID:room.id, turn:current.sequence - 1) == nil)
        await #expect(throws: StoryTaskProblem.changed) {
            try await f.store.recoverWorldScene(sessionID:room.id, expected:old)
        }
        #expect(StoryWorldJournal.head(room.id) == nil)
        let target = try #require(try await f.store.worldRecoveryTarget(sessionID:room.id, turn:current.sequence))
        try await f.store.recoverWorldScene(sessionID:room.id, expected:target)
        let saved = try await f.service.worldSnapshot(sessionID:room.id)
        #expect(saved.recorded && saved.turn == current.sequence && saved.location == "南岸")
        #expect(try await f.store.worldRecoveryTarget(sessionID:room.id, turn:current.sequence) == nil)
        let hidden = try await f.service.writeStoryMessage("未公开的事情。", kind:.assistant, session:room, after:current)
        var hearing = try await f.service.storyHearingPlan(for:room)
        let reply = try #require(hearing.lines.first { $0.turn.id == hidden.id })
        let speaker = try #require(room.speakerID)
        hearing.setHearing(.absent, for:speaker, at:reply)
        _ = try await f.service.saveStoryHearing(hearing)
        #expect(try await f.store.worldRecoveryTarget(sessionID:room.id, turn:hidden.sequence) == nil)
        try await f.store.deleteStorySession(id:room.id)
    }

    @Test func regenAndSwipeRestoreWorldWhilePureTavernEmitsNoProjection() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let main = try await session(f)
        let first = try await play(f, main, prior: 0, prose: #"原路。<scene>{"location":"山顶"}</scene>"#)
        let oldPlan = try await f.store.worldPlanTarget(sessionID:main.id, turn:first.sequence)
        let other = try await play(f, main, prior: 1, prose: #"另一条路。<scene>{"location":"山脚"}</scene>"#, replacing: first.id)
        await #expect(throws: StoryTaskProblem.changed) {
            try await f.store.planWorldEvent(sessionID:main.id, title:"山顶会面", subjects:[], afterMinutes:30,
                                            certain:false, channel:"约定", expectedTurn:first.sequence, expected:oldPlan)
        }
        #expect(try await f.service.worldSnapshot(sessionID:main.id).plans.isEmpty)
        #expect(try await f.service.worldSnapshot(sessionID: main.id).location == "山脚")
        let choices = try await f.store.storyReplyCandidates(sessionID: main.id, expected: other)
        #expect(choices.count == 2)
        let back = try await f.service.selectStoryReply(0, sessionID: main.id, expected: other)
        #expect(back.narration == first.narration)
        #expect(try await f.service.worldSnapshot(sessionID: main.id).location == "山顶")
        _ = try await f.service.selectStoryReply(1, sessionID: main.id, expected: back)
        #expect(try await f.service.worldSnapshot(sessionID: main.id).location == "山脚")
        let pure = try await session(f, pure: true)
        let text = #"不作改写。<scene>{"location":"纯酒馆地点"}</scene>"#
        let unmodified = try await play(f, pure, prior: 0, prose: text)
        #expect(unmodified.narration == text && StoryWorldJournal.head(pure.id) == nil)
        await #expect(throws: StoryTaskProblem.disabled) { try await f.store.recoverWorldScene(sessionID: pure.id) }
        try await f.store.deleteStorySession(id: pure.id)
        try await f.store.deleteStorySession(id: main.id)
    }
}
