import Foundation
import Testing
@testable import ReaderDomain

struct StoryAutomaticVariablesTests {
    private struct Fixture {
        let suite: String
        let defaults: UserDefaults
        let root: URL
        let session: StorySession
        let turn: StoryTurn
        var id: UUID { session.id }
        var cards: [StoryCharacterVisualSheet] { StoryCharacterVisualStore.load(sessionID: id, defaults: defaults) }
        var anchor: StoryStateAnchor { StoryContinuityLedgerStore.loadStateAnchor(sessionID: id, defaults: defaults) }

        init(_ text: String = "继续。", seeded: [StoryCharacterVisualSheet] = [], clearAnchor: Bool = false) throws {
            let label = UUID().uuidString
            suite = label
            defaults = try #require(UserDefaults(suiteName: label))
            root = FileManager.default.temporaryDirectory.appendingPathComponent(label, isDirectory: true)
            session = StorySession(id: UUID(), bookID: "test", versionID: "v", bookTitle: "远行", roleKind: .original,
                                   roleName: "陆欢", premise: "", opening: "", presetID: nil, createdAt: Date())
            turn = StoryTurn(id: UUID(), sequence: 1, action: "继续", narration: text)
            var settings = StoryWorldSettings()
            settings.strategy = .balanced
            settings.activity = .dynamic
            settings.automaticPeople = true
            settings.automaticWorld = true
            settings.extraction.variables = """
            小白X.场景=scene
            小白X.人物=people
            行囊.可见.天气=weather
            """
            settings.save(defaults: defaults)
            if !seeded.isEmpty { StoryCharacterVisualStore.save(seeded, sessionID: id, defaults: defaults) }
            if clearAnchor {
                StoryContinuityLedgerStore.applyManualStateAnchorEdit(sessionID: id, effectiveTurnIndex: 0,
                    currentLocation: "", keyItems: [], defaults: defaults)
            }
            try StoryWorldProcessor.record(session: session, turn: turn, raw: nil, variables: [:], excludedTags: [],
                settings: settings, armPortraits: false, defaults: defaults, root: root)
        }

        func frame() throws -> StoryWorldFrame {
            try #require(StoryWorldJournal.latest(id, defaults: defaults, root: root))
        }

        func jobs() throws -> Set<StoryTaskKind> {
            let work = StoryWorldInference.jobs(settings: .load(defaults: defaults), frame: try frame(), people: cards)
            return Set(work.flatMap(\.purposes))
        }

        func apply(_ changes: [String: String], for other: StoryTurn? = nil) throws {
            try StoryAutomaticVariables.apply(changes, session: session, turn: other ?? turn, defaults: defaults, root: root)
        }

        func next(_ number: Int, variables: [String:String], on branch: StorySession? = nil) throws -> StoryWorldFrame {
            let row = StoryTurn(id: UUID(), sequence: number, action: "继续", narration: "山道依然安静。")
            let recorded = try StoryWorldProcessor.record(session: branch ?? session, turn: row, raw: nil,
                variables: variables, excludedTags: [], settings: .load(defaults: defaults),
                armPortraits: false, defaults: defaults, root: root)
            return try #require(recorded)
        }

        func cleanUp() {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
    }

    @Test func delayedPublicTraitsAndActionsSatisfyBothJobsWithoutPlayingTheTurnTwice() throws {
        let f = try Fixture("""
        林月推门走了进来。
        <scene>{"present":["林月"],"elapsedMinutes":60,"people":[{"name":"林月","age":26},{"name":"秋石","isKnown":true,"presence":"away","goal":"访友"}]}</scene>
        """)
        defer { f.cleanUp() }
        let before = try f.frame()
        let initial = try #require(f.cards.first { $0.name == "林月" })
        #expect(try f.jobs() == [.people, .world])
        let changes = ["小白X.场景": #"""
        {"people":[{"name":"林月","personality":"沉静","likes":"桃花酥","habits":"拈花","gender":"男性","hairColor":"白发","outfit":"青衫"},
                   {"name":"秋石","action":"已经赴约"}],
         "elapsedMinutes":999,"time":"三百年后","weather":"风雪","location":"云港","items":["玉牌"],
         "present":["秋石"],"reports":[{"text":"未确认的消息"}],"appointments":[{"title":"新任务","afterMinutes":0}]}
        """#]
        try f.apply(changes)
        let after = try f.frame()
        let person = try #require(f.cards.first { $0.id == initial.id })
        #expect(person.dossier.likes == "桃花酥")
        #expect(person.dossier.fact(.habits)?.origin == .plugin)
        #expect(person.dossier.personality == "沉静")
        #expect(person.dossier.gender == initial.dossier.gender)
        #expect(person.dossier.hairColor == initial.dossier.hairColor)
        #expect(person.outfitTokens == initial.outfitTokens)
        #expect(person.portrait == initial.portrait)
        #expect(try f.jobs().isEmpty)
        #expect(after.state.minute == 60)
        #expect(after.state.time == before.state.time)
        #expect(after.state.weather == "风雪")
        #expect(f.anchor.currentLocation == "云港" && f.anchor.keyItems == ["玉牌"])
        #expect(after.stage.present == before.stage.present)
        #expect(after.state.plans == before.state.plans)
        #expect(after.looks == before.looks && after.news == before.news)
        #expect(after.source == before.source && after.previous == before.previous)
        #expect(after.assists.isEmpty)
        #expect(Set(after.stage.managed) == ["people", "weather", "location", "items"])
        let saved = f.cards
        try f.apply(changes)
        #expect(try f.frame() == after)
        #expect(f.cards == saved)
    }

    @Test func delayedRowsPreserveLockedClearedAndEstablishedFactsAndSkipAmbiguousNames() throws {
        var person = StoryCharacterVisualSheet(name: "林月")
        person.dossier.likes = "清茶"
        person.dossier.setLocked(true, for: .habits)
        person.dossier.speech = "昔日口头禅"
        let old = person.dossier
        person.dossier.speech = ""
        person.dossier.recordEdit(from: old, turn: 0, reason: "主动清空")
        person.dossier.assign("登山", key: "goal", origin: .story, turn: 0)
        var hidden = StoryCharacterVisualSheet(name: "缄默")
        hidden.dossier.isKnown = false
        var archived = StoryCharacterVisualSheet(name: "陆远")
        archived.dossier.isArchived = true
        var deceased = StoryCharacterVisualSheet(name: "洛雨")
        deceased.dossier.life = .deceased
        let f = try Fixture(seeded: [person, hidden, archived, deceased, .init(name: "荷叶"), .init(name: "荷叶")])
        defer { f.cleanUp() }
        let before = f.cards
        try f.apply(["小白X.人物": #"""
        [{"name":"林月","likes":"花酒","habits":"读书","speech":"填回","goal":"出海","personality":"随和"},
         {"name":"林月","newBody":true,"action":"换身"},{"name":"林月","newIdentity":true,"action":"新人"},
         {"name":"荷叶","goal":"混淆重名"},
         {"name":"缄默","isKnown":true,"goal":"未知人物"},{"name":"陆远","goal":"已收纳"},
         {"name":"洛雨","goal":"故人"},{"name":"从未见过","isKnown":true,"goal":"新人"}]
        """#])
        let accepted = try f.frame()
        // An incompatible identity competing for the very same name makes
        // even an otherwise plausible unqualified row ambiguous.
        try f.apply(["小白X.人物": #"[{"name":"林月","identityKey":"other","action":"陌生人"},{"name":"林月","goal":"冲突","mood":"误配"}]"#])
        #expect(try f.frame() == accepted)
        let updated = try #require(f.cards.first { $0.id == person.id })
        #expect(updated.dossier.personality == "随和")
        #expect(updated.dossier.likes == "清茶")
        #expect(updated.dossier.habits.isEmpty && updated.dossier.isLocked(.habits))
        #expect(updated.dossier.speech.isEmpty && updated.dossier.hasStatus("speech"))
        #expect(updated.dossier.goal == "登山" && updated.dossier.fact(.goal)?.origin == .story)
        #expect(updated.dossier.action.isEmpty && updated.bodyIdentity == nil)
        let unchanged = before.filter { $0.id != person.id }
        let others = f.cards.filter { $0.id != person.id }
        #expect(others == unchanged)
    }

    @Test func hiddenMalformedUnmappedDisabledAndStaleChangesHaveNoSideEffects() throws {
        let f = try Fixture(seeded: [.init(name: "林月")])
        defer { f.cleanUp() }
        let before = try f.frame()
        let saved = f.cards
        let anchor = f.anchor
        try f.apply(["别的任务.总结": #"{"location":"无关地点"}"#])
        try f.apply(["小白X.场景": #"{"hidden":true,"location":"暗船""#])
        try f.apply(["小白X.场景": "<private>未披露；地点：密室；</private>"])
        try f.apply(["小白X.场景": #"{"snapshot":"幕后：真相；林月：喜好=薄茶"}"#])
        try f.apply(["小白X.场景": "保密：禁地；地点：墓穴"])
        try f.apply(["小白X.场景": #"{"spoilerGuard":true,"location":"暗船"}"#,
                     "行囊": #"{"可见":{"visibility":"private","天气":"阴天"}}"#])
        try f.apply(["小白X.人物": #"""
        [{"name":"林月","private":true,"likes":"私有"},{"name":"林月","isKnown":"0","likes":"私有"},
         {"name":"林月","publicExcerpt":false,"action":"隐藏行动"},{"name":"林月","habits":"<private>未公开</private>"},
         {"name":"林月","likes":"秘密：桃花酥"}]
        """#])
        let weather = ["行囊": #"{"可见":{"天气":"大雨"}}"#]
        let alternate = StoryTurn(id: UUID(), sequence: 1, action: "继续", narration: f.turn.narration)
        try f.apply(weather, for: alternate)
        var settings = StoryWorldSettings.load(defaults: f.defaults)
        settings.extraction.pluginVariables = false
        settings.save(defaults: f.defaults)
        try f.apply(weather)
        #expect(try f.frame() == before)
        #expect(f.cards == saved && f.anchor == anchor)
        settings.extraction.pluginVariables = true
        settings.save(defaults: f.defaults)
        try f.apply(weather)
        #expect(try f.frame().state.weather == "大雨")
    }

    @Test func repeatedOffstageActionSatisfiesThisTurnWithoutRewritingHistoryOrClearedAnchors() throws {
        var away = StoryCharacterVisualSheet(name: "秋石")
        away.dossier.presence = .away
        away.dossier.goal = "访友"
        away.dossier.assign("正在赶路", key: "action", origin: .plugin, turn: 0)
        let f = try Fixture(#"山中晴朗。<scene>{"elapsedMinutes":30,"weather":"晴"}</scene>"#,
                            seeded: [away], clearAnchor: true)
        defer { f.cleanUp() }
        let before = f.cards
        let anchor = f.anchor
        #expect(try f.jobs() == [.world])
        try f.apply(["小白X.场景": #"""
        {"weather":"雨","location":"云港","items":["玉牌"],"people":[{"name":"秋石","action":"正在赶路"}]}
        """#])
        let frame = try f.frame()
        #expect(f.cards == before)
        #expect(f.anchor == anchor)
        #expect(frame.state.minute == 30 && frame.state.weather == "晴")
        #expect(frame.state.location.isEmpty && frame.state.props.isEmpty)
        #expect(try f.jobs().isEmpty)
    }

    @Test func scheduledReceiptsSurviveFurtherTurnsAndForksWithoutReplayingBodiesOrClocks() throws {
        let f = try Fixture(#"林月进门。<scene>{"elapsedMinutes":12,"present":["林月"]}</scene>"#)
        defer { f.cleanUp() }
        let key = "小白X.场景"
        let delayed = #"{"elapsedMinutes":77,"people":[{"name":"林月","newBody":true,"hairColor":"白发","likes":"花茶"}]}"#
        let stored = StoryStoredVariables(sessionID: f.id,
            values: [key: delayed, "stat_data": #"{"世界":{"天气":"骤雨","地点":"云港"}}"#], scheduledKeys: [key])
        try f.apply([key: delayed])
        let first = try f.frame()
        let person = try #require(f.cards.first { $0.name == "林月" })
        #expect(person.dossier.likes.isEmpty && person.bodyIdentity == nil)
        #expect(first.state.minute == 12)
        #expect(stored.sceneValues(native: [key: delayed])[key] == nil)

        let child = StorySession(id: UUID(), bookID: "test", versionID: "v", bookTitle: "远行", roleKind: .original,
                                 roleName: "陆欢", premise: "", opening: "", presetID: nil, createdAt: Date())
        try StoryWorldJournal.clone(from: f.id, to: child.id, through: 1, root: f.root)
        StoryWorldJournal.publish(first.cursor, sessionID: child.id, defaults: f.defaults)
        StoryCharacterVisualStore.save(f.cards, sessionID: child.id, defaults: f.defaults)
        let second = try f.next(2, variables: stored.sceneValues())
        #expect(second.state.minute == 12 && second.stage.elapsed == 0)
        #expect(second.state.weather == "骤雨" && second.state.location == "云港")
        #expect(f.cards.first { $0.id == person.id } == person)

        // An explicit re-write of the old value is a new observation once.
        let third = try f.next(3, variables: stored.sceneValues(written: [key]))
        let body = try #require(f.cards.first { $0.id == person.id }?.bodyIdentity)
        #expect(third.state.minute == 89)
        let fourth = try f.next(4, variables: stored.sceneValues())
        #expect(fourth.state.minute == 89 && fourth.stage.elapsed == 0)
        #expect(f.cards.first { $0.id == person.id }?.bodyIdentity == body)
        let fork = try f.next(2, variables: stored.sceneValues(), on: child)
        let forkCards = StoryCharacterVisualStore.load(sessionID: child.id, defaults: f.defaults)
        #expect(fork.state.minute == 12)
        let childPerson = try #require(forkCards.first { $0.id == person.id })
        #expect(childPerson.bodyIdentity == nil)
    }

    @Test func privateAndDisabledTaskResultsStayConsumedUntilExplicitRewriteOrRemoval() throws {
        let f = try Fixture(seeded: [.init(name: "林月")])
        defer { f.cleanUp() }
        let before = try f.frame()
        let cards = f.cards
        let key = "小白X.场景"
        let hidden = #"{"publicExcerpt":false,"location":"密室","people":[{"name":"林月","likes":"密令"}]}"#
        try f.apply([key: hidden])
        let marked = try f.frame()
        #expect(marked == before)
        #expect(f.cards == cards)
        let bytes = try JSONEncoder().encode(marked)
        let text = String(decoding: bytes, as: UTF8.self)
        #expect(!text.contains("密室") && !text.contains("密令") && !text.contains(key))

        var settings = StoryWorldSettings.load(defaults: f.defaults)
        settings.extraction.pluginVariables = false
        settings.save(defaults: f.defaults)
        let values = [key: #"{"elapsedMinutes":90,"location":"旧渡口"}"#, "小白X.人物": #"{"name":"林月","goal":"下山"}"#]
        let stored = StoryStoredVariables(sessionID: f.id, values: [key: hidden], scheduledKeys: [key])
            .replacing(values, scheduled: Set(values.keys))
        try f.apply(values)
        #expect(try f.frame() == before)
        let recovery = try f.next(2, variables: stored.sceneValues())
        #expect(recovery.state.minute == 0 && recovery.state.location.isEmpty)
        let data = try JSONEncoder().encode(stored)
        let reopened = try JSONDecoder().decode(StoryStoredVariables.self, from: data)
        #expect(reopened.scheduledKeys == values.keys.sorted())
        let legacy = try JSONEncoder().encode(reopened.exported)
        let publicKeys = try #require(JSONSerialization.jsonObject(with: legacy) as? [String: Any])
        #expect(Set(publicKeys.keys) == ["sessionID","values"])
        let old = try JSONDecoder().decode(StoryStoredVariables.self, from: legacy)
        #expect(old.sceneValues() == values && old.scheduledKeys == nil)
        settings.extraction.pluginVariables = true
        settings.save(defaults: f.defaults)
        let next = try f.next(3, variables: reopened.sceneValues())
        #expect(next.state.minute == 0 && next.state.location.isEmpty && f.cards == cards)
        let renewed = reopened.replacing([key: #"{"location":"新码头"}"#])
        let replacement = try f.next(4, variables: renewed.sceneValues())
        #expect(renewed.scheduledKeys == nil)
        #expect(replacement.state.location == "新码头" && replacement.state.minute == 0)
        // The other key had been deleted. A fresh assignment to that name
        // remains a normal static mapping, even if an old value is restored.
        let fresh = renewed.replacing(["小白X.人物": try #require(values["小白X.人物"])])
        let readded = try f.next(5, variables: fresh.sceneValues())
        #expect(readded.stage.managed.contains("people"))
        #expect(f.cards.first { $0.name == "林月" }?.dossier.goal == "下山")
    }

    private actor Calls {
        private(set) var count = 0
        func hit() { count += 1 }
    }

    private func installTask(in sessionID: UUID, defaults: UserDefaults) throws {
        let input = Data(#"""
        {"scheduledTasks":[{"id":"one","name":"one","interval":1,"autoEnabled":true,"triggerTiming":"after_ai",
         "x":{"LittleWhiteBox":{"tpl":{"scaffold":[{"role":"system","text":"summary"}]}}}}]}
        """#.utf8)
        var task = try #require(StoryCustomScheduledTaskStore.importTaskJSON(input).first)
        task.automaticModelCallsAllowed = true
        StoryCustomScheduledTaskStore.save([task], scope: .character(sessionID), defaults: defaults)
    }

    @Test func scheduledTaskPublishesOnlyChangedBindingsBeforePlanningAssistance() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let cast = StoryCast(playerName: "访客", characterName: "守门人", isPureTavern: false)
        let room = try await f.service.startStory(book: nil, roleKind: .original, roleName: "访客", premise: "",
                                                   profile: cast.applying(to: .init()), title: "云港")
        let turn = try await f.service.writeStoryMessage("林月进店。", kind: .assistant, session: room, after: nil)
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            StoryWorldJournal.clear(room.id, defaults: defaults)
            defaults.removePersistentDomain(forName: suite)
        }
        var settings = StoryWorldSettings()
        settings.extraction.variables = "one.summary=people\none.kept=weather"
        settings.strategy = .balanced
        settings.automaticPeople = true
        settings.save(defaults: defaults)
        var person = StoryCharacterVisualSheet(name: "林月")
        person.dossier.firstSeenTurn = turn.sequence
        person.dossier.presence = .present
        StoryCharacterVisualStore.save([person], sessionID: room.id, defaults: defaults)
        let recorded = try StoryWorldProcessor.record(session: room, turn: turn, raw: nil, variables: [:],
            excludedTags: [], settings: settings, armPortraits: false, defaults: defaults)
        let before = try #require(recorded)
        let jobs = StoryWorldInference.jobs(settings: settings, frame: before, people: [person])
        #expect(jobs.first?.targets == [person.id])
        _ = try await f.store.updateStoryVariables(sessionID: room.id) { $0["one.kept"] = "旧天气" }
        try installTask(in: room.id, defaults: defaults)
        let config = StoryModelConfiguration(endpoint: try #require(URL(string: "https://offline.invalid/v1/chat/completions")),
                                              model: "offline")
        let calls = Calls()
        let traits = #"{"name":"林月","personality":"安静","likes":"花茶","habits":"读书"}"#
        await f.store.runDuePresetTasks(session: room, presetID: nil, turn: turn, defaultsSuiteName: suite) { selected in
            #expect(selected.id == "one")
            return StoryModelTransport(configuration: config, fetch: { _, _ in
                await calls.hit()
                return "[summary]\(traits)[/summary][kept]旧天气[/kept]"
            })
        }
        let count = await calls.count
        let variables = try await f.store.exportStoryVariables(sessionID: room.id).values
        let stored = StoryCharacterVisualStore.load(sessionID: room.id, defaults: defaults)
        let after = try #require(StoryWorldJournal.latest(room.id, defaults: defaults))
        #expect(count == 1)
        #expect(variables["one.summary"] == traits && variables["one.kept"] == "旧天气")
        #expect(after.state.weather.isEmpty)
        #expect(after.stage.managed == ["people"])
        let source = try await f.store.storedStoryVariables(sessionID: room.id)
        #expect(source.scheduledKeys == ["one.summary"])
        #expect(stored.first?.dossier.likes == "花茶")
        #expect(StoryWorldInference.jobs(settings: settings, frame: after, people: stored).isEmpty)
        #expect(try await f.store.storyTurns(sessionID: room.id) == [turn])
        let second = try await f.service.writeStoryMessage("船靠岸。", kind: .assistant, session: room, after: turn)
        let recordedAgain = try StoryWorldProcessor.record(session: room, turn: second, raw: nil, variables: source.sceneValues(),
            excludedTags: [], settings: settings, armPortraits: false, defaults: defaults)
        let next = try #require(recordedAgain)
        #expect(next.state.weather == "旧天气" && next.stage.managed == ["weather"])
        #expect(try await f.store.storyTurns(sessionID: room.id) == [turn, second])
        #expect(try await f.store.exportStoryVariables(sessionID: room.id).values == variables)
        // The parent can diverge before forking. The child takes the exact
        // earlier assignment, not the current parent's metadata.
        _ = try await f.store.updateStoryVariables(sessionID: room.id) { $0["one.summary"] = "手动改写" }
        #expect(try await f.store.storedStoryVariables(sessionID: room.id).scheduledKeys == nil)
        let child = try await f.store.forkStory(sessionID: room.id, after: 1, expectedCount: 2)
        let reopened = try LibraryStore(root: f.managed)
        let branch = try await reopened.storedStoryVariables(sessionID: child.id)
        #expect(branch.values == variables && branch.scheduledKeys == ["one.summary"])
        #expect(branch.sceneValues() == ["one.kept": "旧天气"])
        _ = try await f.store.popLastStoryTurn(sessionID: room.id, expectedCount: 2)
        #expect(try await reopened.storedStoryVariables(sessionID: room.id) == source)
        try await f.store.importStoryVariables(source.exported)
        #expect(try await reopened.storedStoryVariables(sessionID: room.id) == source)
        // WebKit and script buttons write back the entire local dictionary.
        // Only an actual replacement can promote the scheduled slot.
        var web = variables
        web["one.kept"] = "微风"
        try await f.store.importStoryVariables(.init(sessionID: room.id, values: web))
        let changed = try await reopened.storedStoryVariables(sessionID: room.id)
        #expect(changed.sceneValues() == ["one.kept": "微风"] && changed.scheduledKeys == ["one.summary"])
        web["one.summary"] = "手动新值"
        try await f.store.importStoryVariables(.init(sessionID: room.id, values: web))
        #expect(try await reopened.storedStoryVariables(sessionID: room.id).sceneValues() == web)
        #expect(try await reopened.storedStoryVariables(sessionID: child.id) == branch)
        #expect(await calls.count == 1)
        try await f.store.deleteStorySession(id: child.id)
        try await f.store.deleteStorySession(id: room.id)
    }

    @Test func scheduledOwnershipSurvivesEditingRegenerationAndReturningToAnOlderReply() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let cast = StoryCast(playerName: "访客", characterName: "守门人", isPureTavern: false)
        let room = try await f.service.startStory(book: nil, roleKind: .original, roleName: "访客", premise: "",
                                                   profile: cast.applying(to: .init()), title: "云港")
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            StoryWorldJournal.clear(room.id)
            defaults.removePersistentDomain(forName: suite)
        }
        let config = StoryModelConfiguration(endpoint: try #require(URL(string: "https://offline.invalid/v1/chat/completions")),
                                              model: "offline")
        var settings = StoryWorldSettings()
        settings.extraction.variables = "one.summary=scene"
        settings.save(defaults: defaults)
        let fixed = settings
        var options = StoryTavernConfiguration()
        options.illustrationMode = .off
        options.automaticEnvironment = .init(scheduler: .init(policy: .init()), settings: { fixed }) { _, _, _ in config }
        let first = try await f.service.prepareStoryGeneration(session: room, expectedCount: 0, action: "敲门",
            configuration: config, preset: nil, tavern: options)
        let saved = try await f.store.commitStoryGeneration(first, text: "林月进店。", variableUpdates: [:],
                                                             toolState: first.initialToolState)
        // No matching frame in the isolated task suite. Even when the late
        // projection cannot run, the DB must not promote this into a fresh tick.
        try installTask(in: room.id, defaults: defaults)
        let late = #"{"elapsedMinutes":600,"location":"旧渡口"}"#
        let calls = Calls()
        await f.store.runDuePresetTasks(session: room, presetID: nil, turn: saved, defaultsSuiteName: suite) { _ in
            StoryModelTransport(configuration: config, fetch: { _, _ in
                await calls.hit()
                return "[summary]\(late)[/summary]"
            })
        }
        let original = try await f.store.storedStoryVariables(sessionID: room.id)
        #expect(original.values["one.summary"] == late && original.scheduledKeys == ["one.summary"])
        #expect(original.sceneValues().isEmpty)
        let edited = try await f.store.editStoryTurn(sessionID: room.id, turnID: saved.id, action: nil,
                                                    narration: "林月走进店里。", expected: saved)
        #expect(try await f.store.storedStoryVariables(sessionID: room.id) == original)
        let reroll = try await f.service.prepareStoryGeneration(session: room, expectedCount: 1, action: edited.action,
            configuration: config, preset: nil, tavern: options, replacingLatestTurnID: edited.id)
        let other = try await f.store.commitStoryGeneration(reroll, text: "无人回应。", variableUpdates: [:],
                                                             toolState: reroll.initialToolState)
        let alternative = try await f.store.storedStoryVariables(sessionID: room.id)
        #expect(alternative.values["one.summary"] == nil && alternative.scheduledKeys == nil)
        let restored = try await f.store.selectStoryReply(0, sessionID: room.id, expected: other)
        #expect(restored.narration == edited.narration && restored.id != edited.id)
        #expect(try await f.store.storedStoryVariables(sessionID: room.id) == original)
        let second = try await f.service.prepareStoryGeneration(session: room, expectedCount: 1, action: "继续",
            configuration: config, preset: nil, tavern: options)
        let next = try await f.store.commitStoryGeneration(second, text: "船靠岸。", variableUpdates: ["elsewhere": "保留"],
                                                            toolState: second.initialToolState)
        let latest = try #require(StoryWorldJournal.latest(room.id))
        #expect(latest.source?.turnID == next.id && latest.state.minute == 0 && latest.state.location.isEmpty)
        let result = try await f.store.storedStoryVariables(sessionID: room.id)
        #expect(result.scheduledKeys == ["one.summary"] && result.sceneValues() == ["elsewhere": "保留"])
        #expect(await calls.count == 1)
        try await f.store.deleteStorySession(id: room.id)
    }
}
