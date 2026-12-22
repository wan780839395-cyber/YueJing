import Foundation
import Testing
@testable import ReaderDomain

/// All requests stop at the injected transport. The real generation, world journal,
/// stage publication, GRDB queue, scheduler and next-turn selection remain in use.
struct StoryAutomaticAssistanceTests {
    private static let arrival = """
    林月推门走了进来，雨还没停。
    <scene>{"present":["林月"],"elapsedMinutes":60,"people":[{"name":"林月","age":26},{"name":"秋石","isKnown":true,"presence":"away","goal":"访友"}]}</scene>
    """
    private static let later = """
    林月指着远方，屋檐仍有水声。
    <scene>{"present":["林月"]}</scene>
    """

    private actor Probe {
        struct Request: Sendable {
            let model: String
            let input: String
            let instruction: String
            let purposes: Set<StoryTaskKind>
            let fillIDs: [String]
        }

        enum Reply: Sendable { case valid, firstCast, revealCast, fakeCast, badStage, badPeople, firstPersonOnly, badWorld, refusal, interrupted }
        private(set) var requests: [Request] = []
        private(set) var main: [String] = []
        func story(_ body: Data) { main.append(String(decoding:body, as:UTF8.self)) }
        func respond(_ choice: Reply, config: StoryModelConfiguration, body: Data) throws -> String {
            let payload = try #require(JSONSerialization.jsonObject(with:body) as? [String:Any])
            #expect(payload["tools"] == nil && payload["tool_choice"] == nil)
            let messages = try #require(payload["messages"] as? [[String:String]])
            #expect(messages.map { $0["role"] ?? "" } == ["system","user"])
            let instruction = try #require(messages.first?["content"])
            let input = try #require(messages.last?["content"])
            let object = try #require(JSONSerialization.jsonObject(with:Data(input.utf8)) as? [String:Any])
            let scene = object["scene"] as? [String:Any] ?? object
            let actors = scene["actors"] as? [[String:Any]] ?? []
            let hasStage = object["turns"] != nil
            let people = actors.filter { $0["mayFill"] as? Bool == true }.compactMap { $0["id"] as? String }
            let hasWorld = scene["activity"] != nil
            var purposes = Set<StoryTaskKind>()
            if hasStage { purposes.insert(.memory) }
            if !people.isEmpty || scene["knownCast"] != nil { purposes.insert(.people) }
            if hasWorld { purposes.insert(.world) }
            requests.append(.init(model:config.model, input:input, instruction:instruction, purposes:purposes, fillIDs:people))
            if choice == .refusal { throw StoryModelTransportError.http(429) }
            if choice == .interrupted { throw StoryModelTransportError.http(503) }
            var reply: [String:Any] = [:]
            if hasStage {
                let stage = choice == .badStage ? [:] : ["summary":"渡口雨声"]
                if object["scene"] == nil { reply = stage }
                else { reply["stage"] = stage }
            }
            if !people.isEmpty {
                if choice == .badPeople { reply["people"] = "malformed" }
                else {
                    let answered = choice == .firstPersonOnly ? Array(people.prefix(1)) : people
                    reply["people"] = answered.map { ["id":$0, "fields":["likes":"桃花酥"]] as [String:Any] }
                }
            }
            if scene["knownCast"] != nil {
                let visitors: [String:Any] = ["kind":"group", "present":true, "name":"旅客", "evidence":"桥下等船的旅客"]
                switch choice {
                case .firstCast:
                    let person: [String:Any] = ["kind":"person", "name":"撑篙客", "present":true, "named":false,
                        "evidence":"撑篙客是二十六岁的女子，左颊有梨涡",
                        "fields":["face":"梨涡", "likes":"赏花", "age":"二十六岁", "gender":"女", "species":"虚构种族"]]
                    reply["cast"] = [person, visitors]
                case .revealCast:
                    let roster = try #require(scene["knownCast"] as? [[String:Any]])
                    let owner = try #require(roster.first { ($0["mentions"] as? [String])?.contains("撑篙客") == true })
                    let id = try #require(owner["id"] as? String)
                    let person: [String:Any] = ["id": id, "kind":"person", "name":"程雪", "aliases":["撑篙客"], "named":true,
                        "present":true, "evidence":"程雪（撑篙客）", "fields":["likes":"改写旧喜好"]]
                    reply["cast"] = [person]
                case .fakeCast:
                    let bogus: [String:Any] = ["id": UUID().uuidString, "kind":"person", "name":"撑篙客",
                        "present":true, "evidence":"撑篙客是二十六岁的女子"]
                    let absent: [String:Any] = ["kind":"person", "name":"江甫", "present":true, "evidence":"江甫归来"]
                    reply["cast"] = [bogus, absent]
                default: reply["cast"] = [String]()
                }
            }
            if hasWorld {
                if choice == .badWorld { reply["events"] = [NSNull()] }
                else { reply["events"] = [String]() }
            }
            return String(decoding:try JSONSerialization.data(withJSONObject:reply), as:UTF8.self)
        }
    }

    private static func configuration(_ name: String) throws -> StoryModelConfiguration {
        let endpoint = try #require(URL(string:"https://fixture.invalid/v1/chat/completions"))
        return .init(endpoint:endpoint, model:name, directStorySend:true)
    }

    private func clearFixtures(_ id: UUID) {
        StoryWorldJournal.clear(id)
        StoryCharacterVisualStore.clear(sessionID:id)
        StoryContinuityLedgerStore.clear(sessionID:id)
    }

    private func emptyFerry(_ fixture: EPUBLibraryFixture) async throws -> StorySession {
        let cast = StoryCast(playerName:"访客", isPureTavern:false)
        let session = try await fixture.service.startStory(book:nil, roleKind:.original, roleName:"访客", premise:"",
                                                           profile:cast.applying(to:.init()), title:"渡口")
        #expect(!session.isPureTavern && session.profile?.cast?.members.isEmpty == true)
        return session
    }

    private func room(_ fixture: EPUBLibraryFixture, pure: Bool = false) async throws -> StorySession {
        let cast = StoryCast(playerName:"访客", characterName:"守门人", isPureTavern:pure)
        return try await fixture.service.startStory(book:nil, roleKind:.original, roleName:"访客", premise:"",
            profile:cast.applying(to:.init()), title:"夜雨")
    }

    private func policy(_ budget: Int, enabled: Bool = true, retries: Int = 0) -> StoryTaskPolicy {
        var value = StoryTaskPolicy()
        value.textBudget = budget
        value.automaticText = enabled
        value.retries = retries
        return value
    }

    private func environment(_ policy: StoryTaskPolicy, separate: Bool = false, strategy: StoryWorldStrategy = .balanced,
                             template: String = "") -> StoryAutomaticEnvironment {
        var rules = StoryWorldSettings()
        rules.strategy = strategy
        rules.activity = .dynamic
        rules.automaticPeople = true
        rules.automaticWorld = true
        rules.peoplePrompt = template
        let fixed = rules
        return .init(scheduler:StoryTaskScheduler(policy:policy), settings:{ fixed }) { kind, _, _ in
            var model = try Self.configuration(separate && kind == .memory ? "other" : "helper")
            model.credentialScope = kind == .memory ? .directorSummary : .summary
            return model
        }
    }

    @discardableResult
    private func play(_ service: LibraryService, _ session: StorySession, count: Int,
                      text: String, probe: Probe, environment: StoryAutomaticEnvironment,
                      every interval: Int? = 1, reply: Probe.Reply = .valid, replacing: UUID? = nil,
                      wait: Bool = true, beforeAutomaticReply: (@Sendable () async throws -> Void)? = nil) async throws -> StoryTurn {
        var tavern = StoryTavernConfiguration()
        tavern.illustrationMode = .off
        if let interval { tavern.plugins = [StoryRecurringTaskPlugin(every:interval, enabled:true)] }
        tavern.automaticEnvironment = environment
        let draft = try await service.prepareStoryGeneration(session:session, expectedCount:count, action:"看向门外。",
            configuration:Self.configuration("author"), preset:nil, tavern:tavern, replacingLatestTurnID:replacing)
        if session.isPureTavern || environment.settings().strategy == .lean {
            #expect(draft.automaticWorldSettings == nil)
        } else {
            #expect(draft.automaticWorldSettings == environment.settings())
        }
        let turn = try await service.runConfirmedStoryGeneration(draft, analysisCompletion:{ _, _ in
            Issue.record("The automatic packet was sent through a preset worker.")
            throw CancellationError()
        }, automaticCompletion:{ config, body in
            let response = try await probe.respond(reply, config:config, body:body)
            try await beforeAutomaticReply?()
            return response
        }) { config, body, _ in
            #expect(config.model == "author")
            await probe.story(body)
            return text
        }
        if wait { _ = await service.storySummaryDrafts(sessionID:session.id) }
        return turn
    }

    private static let ferry = """
    撑篙客是二十六岁的女子，左颊有梨涡。桥下等船的旅客望了过来。
    <summary>时空与在场：晨间，旧埠，在场人物为访客（玩家）、撑篙客、桥下等船的旅客。</summary>
    """
    private static let reveal = """
    程雪（撑篙客）报了名字。岸上的众人挥手。
    <summary>在场角色：访客（玩家）、程雪（撑篙客）、岸上的众人。</summary>
    """

    private static func portrait(_ actor: StoryCharacterVisualSheet, sessionID: UUID, directory: URL,
                                 automatic: Bool,
                                 beforeImage: (@Sendable () async throws -> Void)? = nil) async throws -> StoryCharacterVisualSheet {
        if automatic {
            _ = try StoryCharacterVisualStore.prepareFirstPortraits(sessionID: sessionID, changedIDs: [actor.id], turn: 1)
        }
        let current = try #require(StoryCharacterVisualStore.load(sessionID: sessionID).first { $0.id == actor.id })
        let pixels = try EPUBTestSupport.pngData(width: 12, height: 14)
        let response = try JSONSerialization.data(withJSONObject: ["data": [["b64_json": pixels.base64EncodedString()]]])
        let endpoint = try #require(URL(string:"https://fixture.invalid/v1/images/generations"))
        let delivery = try await StoryImageGenerator.generateCharacterPortrait(
            for: current, stylePrompt: "春日", configuration: .init(endpoint: endpoint, model: "offline"),
            sessionID: sessionID, effectiveTurnIndex: 1, directory: directory, automatic: automatic, fetch: { request in
                #expect(request.httpMethod == "POST")
                try await beforeImage?()
                return response
            })
        #expect(try Data(contentsOf: URL(fileURLWithPath: delivery.savedPath)) == pixels)
        return delivery.updatedSheet
    }

    // A first meeting without any person ID can share one paid slot with stage analysis.
    // Revealing a name after reopening must preserve the same portrait and public history.
    @Test func castReviewSharesTheFirstRequestAndKeepsOnePortraitThroughANameReveal() async throws {
        for inFlight in [false, true] { try await revealAfterFirstAppearance(inFlight: inFlight) }
    }

    private func revealAfterFirstAppearance(inFlight: Bool) async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await emptyFerry(f), id = session.id
        defer { clearFixtures(id) }
        let probe = Probe(), env = environment(policy(1))
        try await play(f.service, session, count: 0, text: Self.ferry, probe: probe, environment: env, reply: .firstCast)
        let first = try #require(await probe.requests.first)
        #expect(first.purposes == [.people, .memory] && first.fillIDs.isEmpty)
        #expect(first.instruction.contains("顶层 cast") && first.input.contains("桥下等船的旅客"))
        #expect(first.input.components(separatedBy: "左颊有梨涡").count == 2)
        #expect(try await f.service.pendingStoryAssistance(sessionID: id).isEmpty)
        let introduced = StoryCharacterVisualStore.load(sessionID: id).filter { !$0.isProtagonist }
        #expect(introduced.map(\.name) == ["撑篙客"])
        let actor = try #require(introduced.first)
        #expect(actor.firstPublicTitle == actor.name && actor.dossier.firstSeenTurn == 1)
        #expect(actor.hasPortraitBasics() && actor.dossier.age == "二十六岁" && actor.dossier.gender == "女")
        #expect(actor.dossier.species.isEmpty && actor.dossier.likes == "赏花")
        let reader = LibraryService(store: try LibraryStore(root: f.managed))
        let reveal: @Sendable () async throws -> Void = {
            try await self.play(reader, session, count: 1, text: Self.reveal, probe: probe, environment: env,
                                every: nil, reply: .revealCast)
        }
        let saved = try await Self.portrait(actor, sessionID: id, directory: f.managed, automatic: true,
                                            beforeImage: inFlight ? reveal : nil)
        let photo = try #require(saved.portraitDisplayPath)
        if !inFlight { try await reveal() }
        let calls = await probe.requests
        #expect(calls.count == 2 && calls.last?.purposes == [.people])
        #expect(calls.last?.input.contains(actor.id.uuidString) == true)
        let people = StoryCharacterVisualStore.load(sessionID: id).filter { !$0.isProtagonist }
        #expect(people.map(\.id) == [actor.id])
        let person = try #require(people.first)
        #expect(person.name == "程雪" && person.aliases.contains("撑篙客") && person.firstPublicTitle == "撑篙客")
        #expect(person.dossier.likes == "改写旧喜好" && person.dossier.firstSeenTurn == 1)
        #expect(person.portraitDisplayPath == photo && !person.canStartFirstPortrait)
        let present = try #require(StoryWorldJournal.latest(id)?.state.present)
        #expect(present.contains("程雪") && !present.contains("岸上的众人"))
        #expect(try await reader.pendingStoryAssistance(sessionID: id).isEmpty)
        #expect(await probe.main.count == 2)
    }

    // A fabricated link is never evidence. Neither a new turn nor a cold load
    // authorizes buying another census for that old scene.
    @Test func castReviewRejectsInventedLinksAndKeepsThePureAndDisabledPathsSilent() async throws {
        enum Mode { case invalid, suspendedAfterFailure, pure, disabled, lean }
        for mode in [Mode.invalid, .suspendedAfterFailure, .pure, .disabled, .lean] {
            let f = try EPUBLibraryFixture()
            defer { f.remove() }
            let session = mode == .pure ? try await room(f, pure: true) : try await emptyFerry(f)
            let id = session.id
            defer { clearFixtures(id) }
            let probe = Probe()
            let env = environment(policy(1, enabled: mode != .disabled), strategy: mode == .lean ? .lean : .balanced)
            try await play(f.service, session, count: 0, text: Self.ferry, probe: probe,
                           environment: env, every: nil, reply: .fakeCast)
            let calls = await probe.requests
            let didReview = mode == .invalid || mode == .suspendedAfterFailure
            #expect(calls.count == (didReview ? 1 : 0))
            if didReview {
                #expect(StoryCharacterVisualStore.load(sessionID: id).allSatisfy { $0.isProtagonist })
                let pending = try await f.service.pendingStoryAssistance(sessionID: id)
                #expect(pending.map(\.kind) == [.people])
                let stale = try #require(pending.first)
                if mode == .suspendedAfterFailure { await env.scheduler.configure(policy(1, enabled: false)) }
                let next = mode == .suspendedAfterFailure ? Self.reveal : "潮水渐退，天光大亮。"
                try await play(f.service, session, count: 1, text: next, probe: probe, environment: env, every: nil)
                do {
                    _ = try await f.service.previewStoryAssistanceRetry(stale, sessionID: id, environment: env)
                    Issue.record("An earlier receipt offered later prose for review")
                } catch StoryTaskProblem.changed {}
                #expect(await probe.requests.count == 1)
                #expect(try await f.service.pendingStoryAssistance(sessionID: id).isEmpty)
            }
        }
    }

    // A missing first roster is independently retryable from the saved task.
    // The preview carries no stage work, and a second tap cannot spend twice.
    @Test func firstCastRetryFromASavedTaskOnlySendsTheReviewedSceneOnce() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await emptyFerry(f), id = session.id
        defer { clearFixtures(id) }
        let probe = Probe(), env = environment(policy(1))
        let turn = try await play(f.service, session, count: 0, text: Self.ferry, probe: probe,
                                  environment: env, reply: .fakeCast)
        let reader = LibraryService(store: try LibraryStore(root: f.managed))
        let item = try #require(try await reader.failedStoryAssistance(sessionID: id).first)
        #expect(item.canRetry && item.kind == .people)
        let preview = try await reader.previewStoryAssistanceRetry(item, sessionID: id, environment: env)
        #expect(preview.reviewCast && preview.targets.isEmpty && preview.input.contains("撑篙客"))
        #expect(await probe.requests.count == 1)
        let answer: StoryCompletion = { model, body in
            try await probe.respond(.firstCast, config: model, body: body)
        }
        let done = try await reader.retryStoryAssistance(preview, environment: env, completion: answer)
        #expect(done)
        do {
            _ = try await reader.retryStoryAssistance(preview, environment: env, completion: answer)
            Issue.record("A stale preview was authorized twice")
        } catch StoryTaskProblem.changed {}
        let calls = await probe.requests
        #expect(calls.count == 2 && calls.last?.purposes == [.people])
        #expect(calls.last?.input == preview.input && calls.last?.instruction == preview.instructions)
        #expect(await probe.main.count == 1)
        #expect(try await reader.savedStorySummaries(sessionID: id).map(\.turnID) == [turn.id])
        #expect(try await reader.pendingStoryAssistance(sessionID: id).isEmpty)
        #expect(StoryCharacterVisualStore.load(sessionID: id).filter { !$0.isProtagonist }.map(\.name) == ["撑篙客"])
    }

    // A generated photo may arrive before the companion's hobbies. Manual
    // replacements still invalidate the outstanding review on that character.
    @Test func portraitAndAutomaticIntroductionCheckTheSourceOfAnInterveningPhoto() async throws {
        for automatic in [true, false] {
            let f = try EPUBLibraryFixture()
            defer { f.remove() }
            let session = try await room(f), id = session.id, directory = f.managed
            defer { clearFixtures(id) }
            let probe = Probe(), env = environment(policy(1))
            let arrival = """
            林月踏入渡口。
            <scene>{"present":["林月"],"people":[{"name":"林月","age":26,"gender":"女","face":"圆脸"}]}</scene>
            """
            try await play(f.service, session, count: 0, text: arrival, probe: probe, environment: env, every: nil) {
                let actor = try #require(StoryCharacterVisualStore.load(sessionID:id).first { $0.name == "林月" })
                _ = try await Self.portrait(actor, sessionID: id, directory: directory, automatic: automatic)
            }
            let actor = try #require(StoryCharacterVisualStore.load(sessionID:id).first { $0.name == "林月" })
            #expect(actor.portraitDisplayPath != nil)
            #expect(actor.dossier.likes == (automatic ? "桃花酥" : ""))
            #expect(try await f.service.pendingStoryAssistance(sessionID: id).isEmpty == automatic)
            #expect(await probe.requests.count == 1)
        }
    }

    private static func annotate(_ store: LibraryStore, sessionID: UUID) async throws -> StoryTurn {
        let rows = try await store.storyTurns(sessionID: sessionID)
        let turn = try #require(rows.last)
        let plan = try #require(try StoryIllustrationDirector.plan(turn.narration, limit: 1))
        let result = try plan.applying(#"[{"paragraph":1,"prompt":"a rainy ferry"}]"#)
        return try await store.attachStoryIllustration(result, sessionID: sessionID, expected: turn)
    }

    // A finished director must not turn a successful character response into a paid retry.
    @Test(.timeLimit(.minutes(1))) func illustrationAndAssistanceKeepBothResultsInEitherOrderAndAcrossAWait() async throws {
        enum Timing: Sendable { case queued, inFlight, finished }
        for timing in [Timing.queued, .inFlight, .finished] {
            let f = try EPUBLibraryFixture()
            defer { f.remove() }
            let session = try await room(f)
            let id = session.id, store = f.store
            defer { clearFixtures(id) }
            let probe = Probe(), env = environment(policy(1))
            if timing == .queued { await env.scheduler.pause(true, sessionID: id) }
            let row = try await play(f.service, session, count: 0, text: Self.arrival, probe: probe,
                                     environment: env, every: nil, wait: timing != .queued) {
                if timing == .inFlight { _ = try await Self.annotate(store, sessionID: id) }
            }
            if timing == .queued {
                _ = try await awaitPausedStoryJob(f.service, scheduler: env.scheduler, sessionID: id, timeout: .seconds(5))
                #expect(await probe.requests.isEmpty)
                _ = try await Self.annotate(store, sessionID: id)
                await env.scheduler.pause(false, sessionID: id)
                _ = await f.service.storySummaryDrafts(sessionID: id)
            } else if timing == .finished {
                _ = try await Self.annotate(store, sessionID: id)
            }
            let reopened = try LibraryStore(root: f.managed)
            let rows = try await reopened.storyTurns(sessionID: id)
            #expect(rows.map(\.id) == [row.id])
            #expect(rows.first?.narration.contains(StoryImageTagParser.tag(for: "a rainy ferry")) == true)
            #expect(await probe.main.count == 1)
            let calls = await probe.requests
            #expect(calls.count == 1 && calls.first?.purposes == [.people, .world])
            let log = await env.scheduler.snapshot(sessionID: id, turn: 1)
            #expect(log.textAttempts == 1 && log.entries.first?.phase == .succeeded)
            let reader = LibraryService(store: reopened)
            #expect(try await reader.pendingStoryAssistance(sessionID: id).isEmpty)
            let cast = StoryCharacterVisualStore.load(sessionID: id)
            #expect(cast.first { $0.name == "林月" }?.dossier.likes == "桃花酥")
            let frame = try #require(StoryWorldJournal.latest(id))
            #expect(frame.state.lastInferredTurn == 1 && Set(frame.assists) == [.world, .people])
        }
    }

    // A second edit, even one that retains the image tag, invalidates the original packet.
    @Test func editingAnIllustratedTurnStillRejectsTheEarlierResponse() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await room(f)
        let id = session.id, store = f.store
        defer { clearFixtures(id) }
        let probe = Probe(), env = environment(policy(1))
        try await play(f.service, session, count: 0, text: Self.arrival, probe: probe, environment: env, every: nil) {
            let saved = try await Self.annotate(store, sessionID: id)
            _ = try await store.editStoryTurn(sessionID: id, turnID: saved.id, action: nil,
                                               narration: saved.narration + "\n潮水退去。", expected: saved)
        }
        let rows = try await store.storyTurns(sessionID: id)
        #expect(rows.count == 1 && rows.first?.narration.hasSuffix("潮水退去。") == true)
        #expect(await probe.requests.count == 1)
        #expect(await probe.main.count == 1)
        let cast = StoryCharacterVisualStore.load(sessionID: id)
        #expect(!cast.contains { $0.dossier.likes == "桃花酥" })
        #expect(StoryWorldJournal.latest(id)?.state.lastInferredTurn != 1)
    }

    @Test func oneSavedTurnOneCombinedRequestAndThreeSeparateReceipts() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await room(f)
        defer { clearFixtures(session.id) }
        let probe = Probe(), env = environment(policy(1))
        let turn = try await play(f.service, session, count:0, text:Self.arrival, probe:probe, environment:env)
        let prose = await probe.main
        #expect(prose.count == 1 && !prose[0].contains("总输出协议"))
        let calls = await probe.requests
        #expect(calls.count == 1)
        let call = try #require(calls.first)
        #expect(call.model == "helper" && call.purposes == [.memory,.people,.world])
        #expect(call.input.contains("林月") && call.input.contains("秋石"))
        #expect(call.input.components(separatedBy:"雨还没停").count == 2)
        #expect(call.instruction.contains("stage") && call.instruction.contains("events"))
        let state = await env.scheduler.snapshot(sessionID:session.id, turn:1)
        #expect(state.textAttempts == 1 && state.imageAttempts == 0 && state.entries.count == 1)
        let job = try #require(state.entries.first)
        #expect(job.attempts == 1 && job.phase == .succeeded && Set(job.purposes) == call.purposes)
        #expect(job.title.contains("阶段整理") && job.title.contains("人物补全") && job.title.contains("世界推演"))
        #expect(try await f.service.pendingStoryAssistance(sessionID:session.id).isEmpty)
        #expect(try await f.service.savedStorySummaries(sessionID:session.id).map(\.turnID) == [turn.id])
        let cast = StoryCharacterVisualStore.load(sessionID:session.id)
        #expect(cast.first { $0.name == "林月" }?.dossier.likes == "桃花酥")
        let frame = try #require(StoryWorldJournal.latest(session.id))
        #expect(frame.state.lastInferredTurn == 1 && Set(frame.assists) == [.world,.people])
    }

    @Test func failedIntroductionSurvivesReopenAndOnlyTheMissingPurposeRunsAgain() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await room(f)
        defer { clearFixtures(session.id) }
        let probe = Probe(), env = environment(policy(1))
        try await play(f.service, session, count:0, text:Self.arrival, probe:probe, environment:env, reply:.badPeople)
        let first = await env.scheduler.snapshot(sessionID:session.id, turn:1)
        #expect(first.entries.first?.phase == .partial && first.textAttempts == 1)
        let reopened = LibraryService(store:try LibraryStore(root:f.managed))
        let pending = try await reopened.pendingStoryAssistance(sessionID:session.id)
        #expect(pending.map(\.kind) == [.people] && pending.first?.sinceTurn == 1)
        #expect(try await reopened.failedStoryAssistance(sessionID:session.id) == pending)
        #expect(try await reopened.savedStorySummaries(sessionID:session.id).map(\.text) == ["渡口雨声"])
        #expect(StoryWorldJournal.latest(session.id)?.state.lastInferredTurn == 1)
        #expect(await probe.requests.count == 1)
        try await play(reopened, session, count:1, text:Self.later, probe:probe, environment:env, every:nil)
        try await play(reopened, session, count:2, text:Self.later, probe:probe, environment:env, every:nil)
        let calls = await probe.requests
        #expect(calls.count == 2 && calls.last?.purposes == [.people])
        #expect(try await reopened.pendingStoryAssistance(sessionID:session.id).isEmpty)
        #expect(StoryCharacterVisualStore.load(sessionID:session.id).first { $0.name == "林月" }?.dossier.likes == "桃花酥")
    }

    @Test func failedStageCoversTheOriginalWindowOnALaterTurn() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await room(f)
        defer { clearFixtures(session.id) }
        let probe = Probe(), env = environment(policy(1))
        try await play(f.service, session, count:0, text:"最初的灯火。", probe:probe, environment:env, every:2)
        try await play(f.service, session, count:1, text:Self.arrival, probe:probe, environment:env, every:2, reply:.badStage)
        #expect(try await f.service.pendingStoryAssistance(sessionID:session.id).map(\.kind) == [.memory])
        #expect(try await f.service.failedStoryAssistance(sessionID:session.id).isEmpty)
        #expect(try await f.service.savedStorySummaries(sessionID:session.id).isEmpty)
        let third = try await play(f.service, session, count:2, text:Self.later, probe:probe, environment:env, every:2)
        let calls = await probe.requests
        #expect(calls.count == 2 && calls.last?.purposes == [.memory])
        #expect(calls.last?.input.contains("最初的灯火") == true && calls.last?.input.contains("屋檐") == true)
        #expect(try await f.service.savedStorySummaries(sessionID:session.id).map(\.turnID) == [third.id])
        #expect(try await f.service.pendingStoryAssistance(sessionID:session.id).isEmpty)
    }

    @Test func brokenEventsKeepIntroductionsAndStageWithoutInventingAnOutcome() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await room(f)
        defer { clearFixtures(session.id) }
        let probe = Probe(), env = environment(policy(1))
        try await play(f.service, session, count:0, text:Self.arrival, probe:probe, environment:env, reply:.badWorld)
        #expect(try await f.service.pendingStoryAssistance(sessionID:session.id).map(\.kind) == [.world])
        let first = try #require(StoryWorldJournal.latest(session.id))
        #expect(first.state.lastInferredMinute == nil && first.assists == [.people])
        #expect(try await f.service.savedStorySummaries(sessionID:session.id).map(\.text) == ["渡口雨声"])
        let actors = StoryCharacterVisualStore.load(sessionID:session.id)
        #expect(actors.first { $0.name == "林月" }?.dossier.likes == "桃花酥")
        try await play(f.service, session, count:1, text:Self.later, probe:probe, environment:env, every:nil)
        let calls = await probe.requests
        #expect(calls.count == 2 && calls.last?.purposes == [.world])
        #expect(StoryWorldJournal.latest(session.id)?.state.lastInferredTurn == 2)
        #expect(try await f.service.pendingStoryAssistance(sessionID:session.id).isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func eachManualWorldRetrySendsOnceEvenWhenAutomationIsPausedAndSpent() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await room(f)
        let id = session.id
        defer { clearFixtures(id) }
        let probe = Probe(), env = environment(policy(1, retries:2))
        let turn = try await play(f.service, session, count:0, text:Self.arrival, probe:probe,
                                  environment:env, reply:.badWorld)
        let failed = try await f.service.failedStoryAssistance(sessionID:id)
        let item = try #require(failed.first)
        #expect(failed.count == 1 && item.kind == .world && item.canRetry)
        await env.scheduler.configure(policy(0, retries:2))
        await env.scheduler.pause(true, sessionID:id)
        let request = try await f.service.previewStoryAssistanceRetry(item, sessionID:id, environment:env)
        #expect(request.isAssistanceRetry && request.input.contains("秋石"))
        #expect(await probe.requests.count == 1)
        // More confirmations than the configured automatic retry allowance.
        for attempt in 1...4 {
            do {
                _ = try await f.service.retryStoryAssistance(request, environment:env) { model, body in
                    try await probe.respond(.interrupted, config:model, body:body)
                }
                Issue.record("Interrupted world retry was accepted")
            } catch StoryModelTransportError.http(503) {}
            #expect(await probe.requests.count == 1 + attempt)
            #expect(try await f.service.failedStoryAssistance(sessionID:id).map(\.kind) == [.world])
            #expect(StoryWorldJournal.latest(id)?.state.lastInferredMinute == nil)
        }
        let done = try await f.service.retryStoryAssistance(request, environment:env) { model, body in
            try await probe.respond(.valid, config:model, body:body)
        }
        let calls = await probe.requests
        #expect(done && calls.count == 6)
        #expect(calls.first?.purposes == [.memory,.people,.world])
        #expect(calls.dropFirst().allSatisfy {
            $0.purposes == [.world] && $0.model == request.model &&
            $0.input == request.input && $0.instruction == request.instructions
        })
        let ledger = await env.scheduler.snapshot(sessionID:id, turn:1)
        let manual = ledger.entries.filter { $0.automatic == false }
        #expect(ledger.textAttempts == 1 && manual.count == 5)
        #expect(manual.allSatisfy { $0.attempts == 1 && $0.kind == .world })
        #expect(try await f.service.pendingStoryAssistance(sessionID:id).isEmpty)
        #expect(try await f.service.failedStoryAssistance(sessionID:id).isEmpty)
        #expect(StoryWorldJournal.latest(id)?.state.lastInferredTurn == 1)
        #expect(StoryCharacterVisualStore.load(sessionID:id).first { $0.name == "林月" }?.dossier.likes == "桃花酥")
        #expect(try await f.service.savedStorySummaries(sessionID:id).map(\.text) == ["渡口雨声"])
        #expect(try await f.store.storyTurns(sessionID:id) == [turn])
        #expect(await probe.main.count == 1)
    }

    @Test func partialPeopleRetriesNarrowTheNextPreviewToUnansweredCharacters() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await room(f)
        let id = session.id
        defer { clearFixtures(id) }
        let probe = Probe(), env = environment(policy(1))
        let text = """
        林月、初雪和阿青一同进门，雨还没停。
        <scene>{"present":["林月","初雪","阿青"],"elapsedMinutes":60,"people":[{"name":"林月","age":26},{"name":"初雪","age":23},{"name":"阿青","age":29},{"name":"秋石","isKnown":true,"presence":"away","goal":"访友"}]}</scene>
        """
        try await play(f.service, session, count:0, text:text, probe:probe, environment:env, reply:.firstPersonOnly)
        let initial = await probe.requests
        let packet = try #require(initial.first)
        #expect(initial.count == 1 && packet.purposes == [.memory,.people,.world])
        let names: Set<String> = ["林月","初雪","阿青"]
        let cast = StoryCharacterVisualStore.load(sessionID:id).filter { names.contains($0.name) }
        var unfinished = Set(cast.map { $0.id.uuidString })
        try #require(unfinished.count == 3 && Set(packet.fillIDs) == unfinished)
        let firstAccepted = try #require(packet.fillIDs.first)
        unfinished.remove(firstAccepted)
        #expect(cast.first { $0.id.uuidString == firstAccepted }?.dossier.likes == "桃花酥")
        let answer: StoryCompletion = { model, body in
            try await probe.respond(.firstPersonOnly, config:model, body:body)
        }
        for remaining in [2,1] {
            let failures = try await f.service.failedStoryAssistance(sessionID:id)
            let item = try #require(failures.first)
            #expect(failures.count == 1 && item.kind == .people && item.retryID != nil)
            let preview = try await f.service.previewStoryAssistanceRetry(item, sessionID:id, environment:env)
            #expect(preview.isAssistanceRetry && preview.purposes == [.people])
            let done = try await f.service.retryStoryAssistance(preview, environment:env, completion:answer)
            #expect(done == (remaining == 1))
            let calls = await probe.requests
            let sent = try #require(calls.last)
            #expect(calls.count == 4 - remaining && sent.purposes == [.people])
            #expect(sent.input == preview.input && sent.fillIDs.count == remaining && Set(sent.fillIDs) == unfinished)
            let accepted = try #require(sent.fillIDs.first)
            unfinished.remove(accepted)
            let saved = StoryCharacterVisualStore.load(sessionID:id).filter { names.contains($0.name) && $0.dossier.likes == "桃花酥" }
            #expect(Set(saved.map { $0.id.uuidString }) == Set(packet.fillIDs).subtracting(unfinished))
            do {
                _ = try await f.service.retryStoryAssistance(preview, environment:env, completion:answer)
                Issue.record("Already applied people were submitted again")
            } catch StoryTaskProblem.changed {}
            #expect(await probe.requests.count == calls.count)
        }
        #expect(try await f.service.failedStoryAssistance(sessionID:id).isEmpty)
        #expect(try await f.service.pendingStoryAssistance(sessionID:id).isEmpty)
        #expect(try await f.service.savedStorySummaries(sessionID:id).map(\.text) == ["渡口雨声"])
        #expect(StoryWorldJournal.latest(id)?.state.lastInferredTurn == 1)
        #expect(await probe.main.count == 1)
    }

    @Test func failedAssistanceCannotFollowAForkOrReplayAgainstChangedProse() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        for regenerate in [true,false] {
            let session = try await room(f)
            let id = session.id
            defer { clearFixtures(id) }
            let probe = Probe(), env = environment(policy(1))
            let turn = try await play(f.service, session, count:0, text:Self.arrival, probe:probe,
                                      environment:env, reply:.badPeople)
            let failures = try await f.service.failedStoryAssistance(sessionID:id)
            let item = try #require(failures.first)
            let preview = try await f.service.previewStoryAssistanceRetry(item, sessionID:id, environment:env)
            let fork = try await f.service.forkStory(sessionID:id, after:1, expectedCount:1)
            defer { clearFixtures(fork.id) }
            #expect(try await f.service.failedStoryAssistance(sessionID:fork.id).isEmpty)
            do {
                _ = try await f.service.previewStoryAssistanceRetry(item, sessionID:fork.id, environment:env)
                Issue.record("Sibling branch accepted the original failure")
            } catch StoryTaskProblem.changed {}
            if regenerate {
                try await play(f.service, session, count:1, text:"只剩潮声。", probe:probe, environment:env,
                               every:nil, replacing:turn.id)
            } else {
                _ = try await f.service.editStoryTurn(sessionID:id, turnID:turn.id, action:nil, narration:"只剩潮声。")
            }
            do {
                _ = try await f.service.retryStoryAssistance(preview, environment:env) { model, body in
                    try await probe.respond(.valid, config:model, body:body)
                }
                Issue.record("A superseded reply authorized a paid retry")
            } catch StoryTaskProblem.changed {}
            #expect(await probe.requests.count == 1)
            #expect(await probe.main.count == (regenerate ? 2 : 1))
            #expect(try await f.service.failedStoryAssistance(sessionID:id).isEmpty)
            #expect(try await f.store.storyTurns(sessionID:fork.id).first?.narration == turn.narration)
        }
    }

    @Test func incompatibleProfilesDoNotBorrowCredentialsOrStarveAnOlderStage() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await room(f)
        defer { clearFixtures(session.id) }
        let probe = Probe(), env = environment(policy(1), separate:true)
        try await play(f.service, session, count:0, text:Self.arrival, probe:probe, environment:env)
        let pending = try await f.service.pendingStoryAssistance(sessionID:session.id)
        #expect(pending.map(\.kind) == [.memory] && pending.first?.detail.contains("额度") == true)
        try await play(f.service, session, count:1, text:Self.later, probe:probe, environment:env)
        let calls = await probe.requests
        #expect(calls.map(\.model) == ["helper","other"])
        #expect(calls.map(\.purposes) == [[.people,.world],[.memory]])
        #expect(try await f.service.pendingStoryAssistance(sessionID:session.id).isEmpty)
    }

    @Test func zeroBudgetRegistersOnceAndDisabledAutomationNeverCharges() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await room(f)
        defer { clearFixtures(session.id) }
        let probe = Probe(), env = environment(policy(0))
        try await play(f.service, session, count:0, text:Self.arrival, probe:probe, environment:env)
        let pending = try await f.service.pendingStoryAssistance(sessionID:session.id)
        #expect(Set(pending.map(\.kind)) == [.memory,.world,.people] && pending.count == 3)
        #expect(pending.allSatisfy { $0.canRetry == false && $0.retryID == nil })
        #expect(try await f.service.failedStoryAssistance(sessionID:session.id).isEmpty)
        let state = await env.scheduler.snapshot(sessionID:session.id, turn:1)
        #expect(state.entries.count == 3 && Set(state.entries.map(\.kind)) == [.memory,.people,.world])
        #expect(state.textAttempts == 0 && state.entries.allSatisfy { $0.phase == .deferred && $0.attempts == 0 })
        await env.scheduler.configure(policy(1, enabled:false))
        try await play(f.service, session, count:1, text:Self.later, probe:probe, environment:env)
        #expect(await probe.requests.isEmpty)
        let disabled = await env.scheduler.snapshot(sessionID:session.id, turn:2)
        let remaining = try await f.service.pendingStoryAssistance(sessionID:session.id)
        #expect(remaining == pending && disabled.textAttempts == 0)
        await env.scheduler.configure(policy(1))
        try await play(f.service, session, count:2, text:Self.later, probe:probe, environment:env)
        let calls = await probe.requests
        #expect(calls.count == 1 && calls.first?.purposes == [.memory,.people,.world])
        #expect(try await f.service.pendingStoryAssistance(sessionID:session.id).isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func cancellingAPausedPacketWithdrawsItAcrossTheNextReview() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await room(f)
        defer { clearFixtures(session.id) }
        let probe = Probe(), env = environment(policy(1))
        await env.scheduler.pause(true, sessionID:session.id)
        try await play(f.service, session, count:0, text:Self.arrival, probe:probe, environment:env, wait:false)
        let waiting = try await awaitPausedStoryJob(f.service, scheduler:env.scheduler, sessionID:session.id, timeout:.seconds(5))
        let queued = try await f.service.pendingStoryAssistance(sessionID:session.id)
        #expect(Set(queued.map(\.kind)) == [.memory, .world, .people] && queued.count == 3)
        #expect(await probe.requests.isEmpty)
        #expect(try await f.service.failedStoryAssistance(sessionID:session.id).isEmpty)
        try await play(f.service, session, count:1, text:Self.later, probe:probe, environment:env, wait:false)
        await env.scheduler.cancelWaiting(id:waiting)
        await env.scheduler.pause(false, sessionID:session.id)
        _ = await f.service.storySummaryDrafts(sessionID:session.id)
        #expect(await probe.requests.isEmpty)
        #expect(try await f.service.pendingStoryAssistance(sessionID:session.id).isEmpty)
        #expect(try await f.store.storyTurns(sessionID:session.id).count == 2)
        let first = await env.scheduler.snapshot(sessionID:session.id, turn:1)
        let second = await env.scheduler.snapshot(sessionID:session.id, turn:2)
        #expect(first.entries.first { $0.id == waiting }?.phase == .cancelled)
        #expect(first.textAttempts == 0 && second.textAttempts == 0)
    }

    @Test(.timeLimit(.minutes(1))) func queuedRegenerationRechecksTheReplyAndProtectsTheOriginalBranch() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await room(f)
        defer { clearFixtures(session.id) }
        let env = environment(policy(1)), probe = Probe()
        await env.scheduler.pause(true, sessionID:session.id)
        let first = try await play(f.service, session, count:0, text:Self.arrival, probe:probe, environment:env, wait:false)
        _ = try await awaitPausedStoryJob(f.service, scheduler:env.scheduler, sessionID:session.id, timeout:.seconds(5))
        let fork = try await f.service.forkStory(sessionID:session.id, after:1, expectedCount:1)
        defer { clearFixtures(fork.id) }
        #expect(try await f.service.pendingStoryAssistance(sessionID:fork.id).isEmpty)
        let replacement = try await play(f.service, session, count:1, text:"只剩潮声。", probe:probe,
                                         environment:env, replacing:first.id, wait:false)
        await env.scheduler.pause(false, sessionID:session.id)
        _ = await f.service.storySummaryDrafts(sessionID:session.id)
        let calls = await probe.requests
        #expect(calls.count == 1 && calls.first?.purposes == [.memory])
        let sent = try #require(calls.first?.input)
        #expect(sent.contains("只剩潮声") && !sent.contains("访友"))
        #expect(!sent.contains("雨还没停") && !sent.contains("林月"))
        let oldTurns = try await f.store.storyTurns(sessionID:fork.id)
        #expect(oldTurns.count == 1 && oldTurns.first?.narration == first.narration)
        #expect(try await f.store.storyTurns(sessionID:session.id).map(\.id) == [replacement.id])
        #expect(try await f.service.savedStorySummaries(sessionID:session.id).map(\.turnID) == [replacement.id])
        #expect(try await f.service.savedStorySummaries(sessionID:fork.id).isEmpty)
        let ledger = await env.scheduler.snapshot(sessionID:session.id, turn:1)
        #expect(ledger.textAttempts == 1)
    }

    @Test func auxiliaryFailureNeverResendsTheStoryOrExceedsOneAttempt() async throws {
        for reply in [Probe.Reply.interrupted,.refusal] {
            let f = try EPUBLibraryFixture()
            defer { f.remove() }
            let session = try await room(f)
            defer { clearFixtures(session.id) }
            let probe = Probe(), env = environment(policy(1, retries:2))
            let turn = try await play(f.service, session, count:0, text:Self.arrival, probe:probe,
                                      environment:env, reply:reply)
            #expect(await probe.main.count == 1)
            #expect(await probe.requests.count == 1)
            #expect(try await f.store.storyTurns(sessionID:session.id) == [turn])
            #expect(try await f.service.pendingStoryAssistance(sessionID:session.id).count == 3)
            let failures = try await f.service.failedStoryAssistance(sessionID:session.id)
            #expect(Set(failures.map(\.kind)) == [.people,.world] && failures.count == 2)
            #expect(failures.allSatisfy { $0.canRetry && $0.retryID != nil })
            let ledger = await env.scheduler.snapshot(sessionID:session.id, turn:1)
            #expect(ledger.textAttempts == 1 && ledger.entries.first?.phase == .failed)
            await StoryAuxiliaryModelNoticeCenter.shared.clear(sessionID:session.id, kind:.stageSummary)
        }
    }

    @Test func independentRequestsAndExplicitTemplatesKeepTheirOwnProtocol() async throws {
        for style in [StoryWorldStrategy.independent,.balanced] {
            let f = try EPUBLibraryFixture()
            defer { f.remove() }
            let session = try await room(f)
            defer { clearFixtures(session.id) }
            let template = style == .balanced ? "只记录公开爱好。" : ""
            let env = environment(policy(3), strategy:style, template:template), probe = Probe()
            try await play(f.service, session, count:0, text:Self.arrival, probe:probe, environment:env)
            let calls = await probe.requests
            let people = try #require(calls.first(where: { $0.purposes.contains(.people) }))
            #expect(people.purposes == [.people])
            #expect(!people.input.contains("秋石") && !people.input.contains("priorSummary"))
            if style == .independent {
                #expect(calls.count == 3 && calls.allSatisfy { $0.purposes.count == 1 })
            } else {
                #expect(people.instruction.contains(template))
                #expect(calls.count == 2 && calls.contains { $0.purposes == [.world,.memory] })
            }
            #expect(try await f.service.pendingStoryAssistance(sessionID:session.id).isEmpty)
        }
    }

    @Test func aCompatiblePairSharesTheOnlyAttemptAndAnOlderIntroductionGetsTheNextTurn() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await room(f)
        defer { clearFixtures(session.id) }
        let probe = Probe(), env = environment(policy(1), template:"只补公开爱好。")
        try await play(f.service, session, count:0, text:Self.arrival, probe:probe, environment:env)
        let first = await probe.requests
        #expect(first.count == 1 && first.first?.purposes == [.memory,.world])
        #expect(try await f.service.pendingStoryAssistance(sessionID:session.id).map(\.kind) == [.people])
        try await play(f.service, session, count:1, text:Self.later, probe:probe, environment:env)
        let calls = await probe.requests
        #expect(calls.count == 2 && calls.last?.purposes == [.people])
        let remaining = try await f.service.pendingStoryAssistance(sessionID:session.id)
        #expect(remaining.map(\.kind) == [.memory] && remaining.first?.sinceTurn == 2)
        #expect(StoryCharacterVisualStore.load(sessionID:session.id).first { $0.name == "林月" }?.dossier.likes == "桃花酥")
    }

    @Test func presetSceneSummaryIsReusedOnceWithoutReplayingThePreset() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        for combine in [false, true] {
            let session = try await room(f)
            defer { clearFixtures(session.id) }
            let probe = Probe(), env = environment(policy(1))
            let prose = combine ? Self.arrival : "屋外下起小雨。"
            let note = "<summary>\n- 【本轮事件链】：渡船更名为云鹤。\n</summary>"
            try await play(f.service, session, count:0, text:prose + "\n" + note, probe:probe, environment:env)
            let calls = await probe.requests
            #expect(calls.count == 1)
            let call = try #require(calls.first)
            #expect(call.purposes.contains(.memory))
            #expect(call.input.components(separatedBy:"渡船更名为云鹤").count == 2)
            #expect(!call.input.contains("<summary>"))
            #expect(await probe.main.count == 1)
        }
    }

    @Test func anIdenticalSceneNoteInTheLatestReplyIsNotSentTwice() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await room(f)
        defer { clearFixtures(session.id) }
        let probe = Probe(), env = environment(policy(1))
        let note = "渡船更名为云鹤。"
        let text = note + "\n" + Self.arrival + "\n<summary>\n- 【本轮事件链】：\(note)\n</summary>"
        try await play(f.service, session, count:0, text:text, probe:probe, environment:env)
        let calls = await probe.requests
        let packet = try #require(calls.first)
        #expect(calls.count == 1 && packet.purposes == [.memory,.people,.world])
        #expect(packet.input.components(separatedBy:"渡船更名为云鹤").count == 2)
        #expect(!packet.input.contains("<summary>"))
    }

    @Test func aLongStageUsesOnlyVerifiedOlderNotesAndKeepsTheCurrentChoiceAndProse() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        for hasNote in [true,false] {
            let session = try await room(f)
            defer { clearFixtures(session.id) }
            let probe = Probe(), base = environment(policy(1))
            let small = StoryAutomaticEnvironment(scheduler:base.scheduler, settings:base.settings) { kind, settings, fallback in
                var value = try base.resolve(kind, settings, fallback)
                value.runtime.contextWindow = 4096
                return value
            }
            let note = hasNote ? "\n<summary>\n- 【本轮事件链】：渡船改名为云鹤。\n</summary>" : ""
            let first = "船笛响起。" + String(repeating:"水声", count:4096) + note
            try await play(f.service, session, count:0, text:first, probe:probe, environment:small, every:2)
            let final = "船家已经解开了缆绳。"
            try await play(f.service, session, count:1, text:final, probe:probe, environment:small, every:2)
            let requests = await probe.requests
            let waiting = try await f.service.pendingStoryAssistance(sessionID:session.id)
            if hasNote {
                let packet = try #require(requests.first)
                #expect(requests.count == 1 && waiting.isEmpty)
                #expect(packet.input.contains("本幕公开场记") && packet.input.contains("渡船改名为云鹤"))
                #expect(!packet.input.contains("船笛响起") && packet.input.contains(final))
                #expect(packet.input.components(separatedBy:"看向门外。").count == 3)
            } else {
                #expect(requests.isEmpty && waiting.map(\.kind) == [.memory])
                #expect(waiting.first?.detail.contains("容量") == true)
                let usage = await small.scheduler.snapshot(sessionID:session.id, turn:2)
                #expect(usage.textAttempts == 0)
                try await play(f.service, session, count:2, text:"第三幕的船灯。", probe:probe, environment:base, every:2)
                let resumed = await probe.requests
                #expect(resumed.count == 1 && resumed.first?.input.contains("船笛响起") == true)
                #expect(try await f.service.pendingStoryAssistance(sessionID:session.id).isEmpty)
            }
        }
    }

    @Test func skippingAnOversizedStageNeverWithdrawsANewerReviewOrTheNextPeriod() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await room(f)
        defer { clearFixtures(session.id) }
        let id = session.id
        let probe = Probe(), base = environment(policy(1))
        let tiny = StoryAutomaticEnvironment(scheduler:base.scheduler, settings:base.settings) { kind, settings, fallback in
            var model = try base.resolve(kind, settings, fallback)
            model.runtime.contextWindow = 128
            return model
        }
        for count in 0..<2 {
            try await play(f.service, session, count:count, text:"旧窗口第\(count + 1)幕。", probe:probe, environment:tiny, every:2)
        }
        let before = try await f.service.pendingStoryAssistance(sessionID:id)
        let old = try #require(before.first)
        #expect(old.canSkipStage)
        try await play(f.service, session, count:2, text:"新的船笛响了。", probe:probe, environment:tiny, every:2)
        for target in [UUID(), id] {
            do {
                try await f.service.skipDeferredStage(old, sessionID:target)
                Issue.record("A different branch or newer review accepted an obsolete skip")
            } catch StoryTaskProblem.changed {}
        }
        let updated = try await f.service.pendingStoryAssistance(sessionID:id)
        let current = try #require(updated.first)
        #expect(current.canSkipStage && current.sinceTurn == 2)
        try await f.service.skipDeferredStage(current, sessionID:id)
        #expect(try await f.service.pendingStoryAssistance(sessionID:id).isEmpty)
        #expect(try await f.store.storyTurns(sessionID:id).count == 3)
        #expect(await probe.requests.isEmpty)
        try await play(f.service, session, count:3, text:"岸边有人。", probe:probe, environment:base, every:2)
        let next = await probe.requests
        #expect(next.count == 1 && next.first?.input.contains("新的船笛") == true)
        #expect(next.first?.input.contains("旧窗口") == false)
    }

    @Test func pureTavernAndLeanPlayDoNotArmAdditionalSceneRequests() async throws {
        for pure in [true, false] {
            let f = try EPUBLibraryFixture()
            defer { f.remove() }
            let session = try await room(f, pure:pure)
            defer { clearFixtures(session.id) }
            let env = environment(policy(2), strategy:pure ? .balanced : .lean), probe = Probe()
            try await play(f.service, session, count:0, text:Self.arrival, probe:probe, environment:env, every:nil)
            #expect(await probe.requests.isEmpty)
            #expect(try await f.service.pendingStoryAssistance(sessionID:session.id).isEmpty)
        }
    }

    @Test func aQueuedRuleUsesTheCurrentWorkshopPreferencesAndExactTemplate() throws {
        let suite = "StoryAutoRule." + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName:suite))
        defer { prefs.removePersistentDomain(forName:suite) }
        typealias Options = StoryRecurringAnalysisSettings
        let rule = StoryStageRule(interval:5, followsPreferences:true)
        #expect(!rule.isCurrent(defaults:prefs))
        prefs.set(true, forKey:Options.enabledKey)
        #expect(rule.isCurrent(defaults:prefs))
        prefs.set(3, forKey:Options.intervalKey)
        #expect(!rule.isCurrent(defaults:prefs))
        let custom = StoryStageRule(interval:3, template:"只记录归期", followsPreferences:true)
        prefs.set(" 只记录归期\n", forKey:Options.customPromptKey)
        #expect(custom.isCurrent(defaults:prefs))
        prefs.set("只记录天色", forKey:Options.customPromptKey)
        #expect(!custom.isCurrent(defaults:prefs))
        prefs.set(false, forKey:Options.enabledKey)
        #expect(!Options.makePlugin(defaults:prefs).enabled)
    }

    @Test func anUnreadableSummarySelectionCannotSilentlyRouteToTheStoryModel() throws {
        let suite = "StoryAutoRoute." + UUID().uuidString
        let prefs = try #require(UserDefaults(suiteName:suite))
        defer { prefs.removePersistentDomain(forName:suite) }
        let story = try Self.configuration("story")
        let fallback = try StoryModelVault.selectFeatureConfiguration(for:.stageSummary, fallback:story, defaults:prefs) { nil }
        #expect(fallback?.matchesSelection(story) == true)
        #expect(throws:StoryModelVaultError.self) {
            _ = try StoryModelVault.selectFeatureConfiguration(for:.stageSummary, fallback:story, defaults:prefs) {
                throw StoryModelVaultError.unavailable
            }
        }
    }

    @Test func wireIdentityRequiresTheSameApprovedRecordAndRuntime() throws {
        var first = try Self.configuration("same"), other = first
        first.credentialScope = .summary
        #expect(!StoryAutomaticEnvironment.canCombine(first, other))
        other.credentialScope = .directorSummary
        #expect(StoryAutomaticEnvironment.canCombine(first, other))
        other.directStorySend = false
        #expect(!StoryAutomaticEnvironment.canCombine(first, other))
        other = first
        other.featureBinding = (.stageSummary, UUID())
        #expect(!StoryAutomaticEnvironment.canCombine(first, other))
        other = first
        other.assignedProfileRevision = UUID()
        #expect(!StoryAutomaticEnvironment.canCombine(first, other))
        other = first
        other.runtime.contextWindow = 12
        #expect(!StoryAutomaticEnvironment.canCombine(first, other))
        #expect(!StoryAutomaticRequest.fits(Data(String(repeating:"雨", count:13).utf8), model:other))
        #expect(StoryAutomaticRequest.fits(Data("小雨".utf8), model:other))
    }

    @Test func changingAnActiveSummaryCredentialAtTheSameEndpointInvalidatesOnlyTheOldPacket() throws {
        typealias Vault = StoryModelVault
        let endpoint = "https://fixture.invalid/v1/chat/completions"
        var blob: Data?
        let storage = Vault.ProfileStorage(read:{ blob }, write:{ blob = $0 })
        func save(_ key: String) throws -> StoryModelConfiguration {
            try Vault.saveSummaryConfiguration(endpoint:endpoint, model:"same", apiKey:key, directStorySend:true,
                                               storage:storage, readChat:{ nil })
        }
        func valid(_ expected: StoryModelConfiguration) throws -> Bool {
            try Vault.readRecord(matching:expected, storage:storage, readChat:{ nil }) != nil
        }

        let original = try save("offline-A")
        var stage = original
        stage.credentialScope = .directorSummary
        let unchanged = try save("offline-A")
        #expect(StoryAutomaticEnvironment.canCombine(stage, unchanged))
        #expect(try valid(original))
        #expect(try valid(stage))

        let replaced = try save("offline-B")
        #expect(!StoryAutomaticEnvironment.canCombine(stage, replaced))
        #expect(try !valid(original))
        #expect(try !valid(stage))
        #expect(try valid(replaced))
        #expect(throws: StoryModelVaultError.self) {
            try Vault.updateSummaryDirectSend(false, expected:original, storage:storage)
        }

        var chat = Vault.Record(endpoint:endpoint, model:"same", apiKey:"offline", approvedLANEndpoint:nil,
                                directStorySend:true, embeddingBindingID:UUID())
        let snapshot = try chat.validated()
        chat.embeddingBindingID = UUID()
        let fresh = try chat.validated()
        #expect(!StoryAutomaticEnvironment.canCombine(snapshot, fresh))
        #expect(try Vault.readRecord(matching:snapshot, storage:storage, readChat:{ chat }) == nil)
    }

    @Test func privateClausesAndUndeliveredLocationsCannotCrossIntoPublicSections() throws {
        let answer = """
        {"stage":{"summary":"渡口停雨，井底封有旧诏。","entries":[{"content":"渡船开航"},{"content":"信交给东街更夫"}]},
         "people":[{"fields":{"likes":"石洞北室"}},{"fields":{"likes":"春茶"}},{"fields":{"likes":"井底封有旧诏"}}],
         "events":[{"outcome":"信已送达。井底封有旧诏。","message":{"text":"信交给东街更夫","location":"石洞北室"}}]}
        """
        let sections = try StoryAutomaticSections(answer, stage:true, scene:true, publicInput:"渡口停雨")
        let stage = try #require(sections.stage)
        #expect(stage.contains("渡船开航") && !stage.contains("旧诏") && !stage.contains("更夫"))
        let scene = try #require(sections.scene)
        let projection = try StoryAutomaticSections.object(scene)
        let people = try #require(projection["people"] as? [[String:[String:String]]])
        #expect(people.map { $0["fields"]?["likes"] ?? "" } == ["春茶"])
        #expect((projection["events"] as? [[String:Any]])?.count == 1)
        let disclosed = try StoryAutomaticSections(answer, stage:true, scene:true,
            publicInput:#"{"turns":[{"narration":"井底封有旧诏。"}]}"#)
        #expect(disclosed.stage?.contains("井底封有旧诏") == true)
        // A substring spanning JSON values and words in field names do not count as disclosed.
        let boundaries = #"{"stage":{"summary":"井底封有旧诏"},"events":[{"outcome":"井底封有旧诏"}]}"#
        let guarded = try StoryAutomaticSections(boundaries, stage:true, scene:true,
            publicInput:#"{"井底封有旧诏":"无","present":["井底","封有旧诏"]}"#)
        #expect(guarded.stage == nil)
    }

    @Test func hiddenCharacterRowsCannotPopulateAnUnrelatedSummaryOrPerson() throws {
        let answer = """
        {"stage":{"summary":"初雪的身世已查明。","visualUpdates":[{"name":"岚","fields":{"hidden":true,"appearance":"虹色鳞片"}}]},
         "people":[{"private":true,"fields":{"goal":"初雪的身世"}},{"fields":{"likes":"虹色鳞片"}},{"fields":{"likes":"听雨"}}]}
        """
        let sections = try StoryAutomaticSections(answer, stage:true, scene:true)
        #expect(sections.stage?.contains("初雪") != true)
        let scene = try #require(sections.scene)
        #expect(scene.contains("听雨") && !scene.contains("身世") && !scene.contains("鳞片"))
        #expect(!StoryStagePrivacy.visible(["visibility":"public","可见性":"隐藏"]))
        #expect(StoryStagePrivacy.prose("晴天；幕后：井底有密令") == "晴天；")
        #expect(StoryStagePrivacy.prose("幕后计划已公开。") == "幕后计划已公开。")
    }

    @Test func hiddenEventsNeverBecomePublicFieldsAndMalformedEnvelopesNeverSettleWork() throws {
        let hidden = #"{"stage":{"summary":"失散之女在封印地窖。"},"people":[{"fields":{"likes":"失散之女"}}],"events":[{"cause":"雨","outcome":"出城","location":"封印地窖","relation":{"label":"失散之女"}}]}"#
        let parts = try StoryAutomaticSections(hidden, stage:true, scene:true, publicInput:"已见雨")
        #expect(parts.stage == nil)
        let text = try #require(parts.scene)
        let object = try StoryAutomaticSections.object(text)
        #expect((object["people"] as? [String])?.isEmpty == true && object["events"] != nil)
        let badShape = #"{"stage":{"summary":"已知密约。"},"events":{"nextAction":"密约"}}"#
        #expect(try StoryAutomaticSections(badShape, stage:true, scene:true).stage == nil)
        let visible = #"{"stage":{"summary":"雨后天晴"},"events":[{"cause":"雨","outcome":"出城"}]}"#
        #expect(try StoryAutomaticSections(visible, stage:true, scene:true, publicInput:"已见雨").stage != nil)
        let privateRecord = #"{"private":true,"stage":{"summary":"secret"},"events":[]}"#
        #expect(try StoryAutomaticSections(privateRecord, stage:true, scene:true).stage == nil)
        for invalid in [#"[{"events":[]}]"#, #"<think>{"events":[]}"#, #"{"events":[]}{"stage":{}}"#] {
            #expect(throws:StoryTaskProblem.noEvidence) {
                _ = try StoryAutomaticSections(invalid, stage:true, scene:true)
            }
        }
        let valid = "<thinking>推理</thinking>\n```json\n" + visible + "\n```"
        #expect(try StoryAutomaticSections(valid, stage:true, scene:true, publicInput:"雨").stage != nil)
        for name in ["private","secret","hidden","thought","variables","mvu","tool_call","tool_result"] {
            let source = StoryMemorySource("船靠岸。<\(name)>不应出现在摘要</\(name)>灯亮了。")
            #expect(!source.text.contains("不应出现在摘要") && source.text.contains("灯亮了"))
        }
    }

    @Test func prologueCastIndexingRunsOncePerDigestAndRespectsPureTavern() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await emptyFerry(f), id = session.id
        defer { clearFixtures(id) }
        let endpoint = try #require(URL(string: "https://offline.invalid/v1/chat/completions"))
        var config = StoryModelConfiguration(endpoint: endpoint, model: "offline")
        config.directStorySend = true
        var settings = StoryWorldSettings()
        settings.strategy = .balanced
        settings.automaticPeople = true
        settings.perTurnCastReview = true
        let scheduler = StoryTaskScheduler(policy: policy(1))
        let opening = "细雨落入青石巷，青衣姑娘沈晚星停步回眸，她手中提着一盏竹骨纸灯。"
        actor Counter {
            var count = 0
            func bump() { count += 1 }
        }
        let counter = Counter()
        let fakeCompletion: StoryCompletion = { _, _ in
            await counter.bump()
            return """
            {"cast":[{"name":"沈晚星","named":true,"importance":"major","present":true,"kind":"person",
              "evidence":"青衣姑娘沈晚星停步回眸，她手中提着一盏竹骨纸灯。",
              "fields":{"gender":"女","appearance":"青衣执灯的清秀姑娘","weapon":"竹骨纸灯"}}],
             "scene":{"location":"青石巷","weather":"细雨"}}
            """
        }
        try await f.service.indexPrologueCastIfNeeded(sessionID: id, openingText: opening, fallback: config,
                                                      explicitConfiguration: config,
                                                      settings: settings, scheduler: scheduler, completion: fakeCompletion)
        #expect(await counter.count == 1)
        let savedAfterFirst = StoryCharacterVisualStore.load(sessionID: id)
        let shen = try #require(savedAfterFirst.first(where: { $0.name == "沈晚星" }))
        #expect(shen.dossier.gender == "女" && shen.hasPortraitBasics())
        #expect(shen.appearanceTokens.contains("青衣执灯"))

        // Calling again with the exact same opening digest must be a no-op (zero extra requests).
        try await f.service.indexPrologueCastIfNeeded(sessionID: id, openingText: opening, fallback: config,
                                                      explicitConfiguration: config,
                                                      settings: settings, scheduler: scheduler, completion: fakeCompletion)
        #expect(await counter.count == 1)
    }

    @Test func prologueCastIndexingSurvivesConcurrentOpeningIllustrationAndPopulatesCast() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let cast = StoryCast(playerName: "林舟", characterName: "沈晚星", isPureTavern: false)
        let template = "细雨落入青石巷，{{user}}停步回望。\n{{char}}在檐下回眸，身旁的掌柜老周正收起门板。"
        let session = try await f.service.startStory(book: nil, roleKind: .original, roleName: "林舟", premise: "",
            profile: cast.applying(to: .init()), customOpening: template, title: "青石巷")
        let id = session.id
        defer { clearFixtures(id) }
        let opening = try #require(session.displayOpening)
        let plan = try #require(try StoryIllustrationDirector.plan(opening, limit: 1))
        let local = try plan.directImage(pace: .sequence)
        let endpoint = try #require(URL(string: "https://offline.invalid/v1/chat/completions"))
        var config = StoryModelConfiguration(endpoint: endpoint, model: "offline")
        config.directStorySend = true
        var settings = StoryWorldSettings()
        settings.strategy = .balanced
        settings.automaticPeople = true
        settings.perTurnCastReview = true
        let scheduler = StoryTaskScheduler(policy: policy(1))
        actor Counter {
            var count = 0
            func bump() { count += 1 }
        }
        let counter = Counter()
        let planTarget = try await f.store.worldPlanTarget(sessionID: id, turn: 0)
        try await f.service.indexPrologueCastIfNeeded(sessionID: id, openingText: opening, fallback: config,
                                                      explicitConfiguration: config,
                                                      settings: settings, scheduler: scheduler) { _, _ in
            await counter.bump()
            // Simulate opening auto-illustration landing while prologue cast review is in flight,
            // bumping `historyRevision` via the SQLite trigger.
            _ = try await f.store.attachOpeningIllustrations(local, expected: session)
            return """
            {"cast":[
              {"name":"沈晚星","named":true,"importance":"major","present":true,"kind":"person",
               "evidence":"沈晚星在檐下回眸",
               "fields":{"gender":"女","appearance":"青衣执伞的姑娘"}},
              {"name":"老周","named":true,"importance":"minor","present":true,"kind":"person",
               "evidence":"身旁的掌柜老周正收起门板",
               "fields":{"gender":"男","occupation":"掌柜","appearance":"微胖和善的中年掌柜"}}
            ],
             "scene":{"location":"青石巷","weather":"细雨"}}
            """
        }
        #expect(await counter.count == 1)
        let saved = StoryCharacterVisualStore.load(sessionID: id)
        let shen = try #require(saved.first(where: { $0.name == "沈晚星" }))
        let zhou = try #require(saved.first(where: { $0.name == "老周" }))
        #expect(shen.dossier.gender == "女")
        #expect(zhou.dossier.occupation == "掌柜")
        let snapshot = try await f.service.worldSnapshot(sessionID: id)
        #expect(snapshot.assists.contains(.people))

        // Planning an event with a pre-illustration target must also survive the director annotation.
        try await f.store.planWorldEvent(sessionID: id, title: "明日卯时赴约", subjects: ["沈晚星"],
                                         afterMinutes: 60, certain: false, channel: "约定",
                                         expectedTurn: 0, expected: planTarget)
        #expect(try await f.service.worldSnapshot(sessionID: id).plans.contains(where: { $0.title == "明日卯时赴约" }))

        // Re-running with the annotated opening text must be idempotent (zero extra requests).
        let annotatedOpening = try #require((try await f.store.storySessions().first(where: { $0.id == id }))?.displayOpening)
        try await f.service.indexPrologueCastIfNeeded(sessionID: id, openingText: annotatedOpening, fallback: config,
                                                      explicitConfiguration: config,
                                                      settings: settings, scheduler: scheduler) { _, _ in
            await counter.bump()
            return "{}"
        }
        #expect(await counter.count == 1)
    }

    @Test func prologueCastIndexingRejectsGenuineOpeningProseEditDuringFlight() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let cast = StoryCast(playerName: "林舟", characterName: "苏清影", isPureTavern: false)
        let session = try await f.service.startStory(book: nil, roleKind: .original, roleName: "林舟", premise: "",
            profile: cast.applying(to: .init()), customOpening: "雨夜码头上，白衣女子苏清影独自守在灯火旁。", title: "雨夜码头")
        let id = session.id
        defer { clearFixtures(id) }
        let opening = try #require(session.displayOpening)
        let endpoint = try #require(URL(string: "https://offline.invalid/v1/chat/completions"))
        var config = StoryModelConfiguration(endpoint: endpoint, model: "offline")
        config.directStorySend = true
        var settings = StoryWorldSettings()
        settings.strategy = .balanced
        settings.automaticPeople = true
        settings.perTurnCastReview = true
        let scheduler = StoryTaskScheduler(policy: policy(1))
        await #expect(throws: StoryTaskProblem.changed) {
            try await f.service.indexPrologueCastIfNeeded(sessionID: id, openingText: opening, fallback: config,
                                                          explicitConfiguration: config,
                                                          settings: settings, scheduler: scheduler) { _, _ in
                _ = try await f.store.updateStoryProfileAndOpening(sessionID: id, profile: nil,
                    customOpening: "晴朗的集市里，铁匠正在打铁。")
                return """
                {"cast":[{"name":"苏清影","named":true,"importance":"major","present":true,"kind":"person",
                  "evidence":"白衣女子苏清影独自守在灯火旁","fields":{"gender":"女"}}]}
                """
            }
        }
        #expect(StoryCharacterVisualStore.load(sessionID: id).first(where: { $0.name == "苏清影" }) == nil)
    }

    @Test func manualPrologueCastSyncWorksEvenInLeanStrategyAndIsIdempotent() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let cast = StoryCast(playerName: "林舟", characterName: "慧明", isPureTavern: false)
        let session = try await f.service.startStory(book: nil, roleKind: .original, roleName: "林舟", premise: "",
            profile: cast.applying(to: .init()), customOpening: "古寺山门前，老僧慧明合十迎客，眉间一点朱砂。", title: "古寺")
        let id = session.id
        defer { clearFixtures(id) }
        let endpoint = try #require(URL(string: "https://offline.invalid/v1/chat/completions"))
        var config = StoryModelConfiguration(endpoint: endpoint, model: "offline")
        config.directStorySend = true
        var settings = StoryWorldSettings()
        settings.strategy = .lean
        settings.automaticPeople = false
        let scheduler = StoryTaskScheduler(policy: policy(1))
        let ranFirst = try await f.service.syncPrologueCastNow(sessionID: id, fallback: config,
                                                               explicitConfiguration: config,
                                                               settings: settings, scheduler: scheduler) { _, _ in
            """
            {"cast":[{"name":"慧明","named":true,"importance":"major","present":true,"kind":"person",
              "evidence":"老僧慧明合十迎客，眉间一点朱砂",
              "fields":{"gender":"男","occupation":"僧人","appearance":"眉间一点朱砂的老僧"}}]}
            """
        }
        #expect(ranFirst)
        #expect(StoryCharacterVisualStore.load(sessionID: id).contains(where: { $0.name == "慧明" }))
        let ranSecond = try await f.service.syncPrologueCastNow(sessionID: id, fallback: config,
                                                                explicitConfiguration: config,
                                                                settings: settings, scheduler: scheduler) { _, _ in
            Issue.record("Manual prologue sync must not fire again after prologue cast is already indexed")
            return "{}"
        }
        #expect(!ranSecond)
    }

    @Test func sceneCommitPreservesConcurrentPortraitLifecycleUpdatesWhileRejectingFactEdits() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = UUID()
        let protagonist = StoryCharacterVisualSheet(name: "林舟", isProtagonist: true, appearanceTokens: "黑发书生", outfitTokens: "青衫")
        StoryCharacterVisualStore.save([protagonist], sessionID: id, defaults: defaults)
        let baseline = StoryCharacterVisualStore.load(sessionID: id, defaults: defaults)

        // Simulate concurrent automatic portrait completion landing before cast review commits.
        let wasStored = try StoryCharacterVisualStore.beginPortrait(
            protagonist, sessionID: id, profile: nil, stylePreset: nil, automatic: false, defaults: defaults
        )
        defer { StoryCharacterVisualStore.endPortrait(protagonist, sessionID: id) }
        let withPortrait = try StoryCharacterVisualStore.finishPortrait(
            protagonist, sessionID: id, profile: nil, stylePreset: nil, wasStored: wasStored,
            path: "/tmp/protagonist-auto.png", turn: 0, automatic: true, defaults: defaults
        )
        #expect(withPortrait.portraitDisplayPath == "/tmp/protagonist-auto.png")

        var updatedProtagonist = protagonist
        updatedProtagonist.appearanceTokens = "黑发清瘦的年轻书生"
        let companion = StoryCharacterVisualSheet(name: "沈晚星", isProtagonist: false, appearanceTokens: "青衣女子", outfitTokens: "素色长裙")
        let delta = StorySceneCast.Delta(sheets: [updatedProtagonist, companion],
                                         ids: [updatedProtagonist.id, companion.id])
        try StoryCharacterVisualStore.commitScene(delta, replacing: baseline, sessionID: id, defaults: defaults)
        let committed = StoryCharacterVisualStore.load(sessionID: id, defaults: defaults)
        let savedProtagonist = try #require(committed.first(where: { $0.id == protagonist.id }))
        #expect(savedProtagonist.appearanceTokens == "黑发清瘦的年轻书生")
        #expect(savedProtagonist.portraitDisplayPath == "/tmp/protagonist-auto.png")
        #expect(committed.contains(where: { $0.name == "沈晚星" }))

        // Genuine concurrent fact edits (e.g. user changed outfit) must still be rejected.
        var userEdited = savedProtagonist
        userEdited.outfitTokens = "玄色大氅"
        StoryCharacterVisualStore.save([userEdited, companion], sessionID: id, defaults: defaults)
        var staleUpdate = savedProtagonist
        staleUpdate.appearanceTokens = "旧版本外貌"
        let staleDelta = StorySceneCast.Delta(sheets: [staleUpdate], ids: [staleUpdate.id])
        #expect(throws: StoryCharacterVisualStore.EditFailure.changed) {
            try StoryCharacterVisualStore.commitScene(staleDelta, replacing: committed, sessionID: id, defaults: defaults)
        }
    }

    @Test func manualSceneCastRescanWorksOnPrologueAndLaterTurnsWithoutOverwritingLockedOrPortraits() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let cast = StoryCast(playerName: "林舟", characterName: "沈晚星", isPureTavern: false)
        let template = "细雨落入青石巷，{{user}}停步回望。\n{{char}}在檐下回眸，巷口立着一名金发紫瞳的占星师。"
        let session = try await f.service.startStory(book: nil, roleKind: .original, roleName: "林舟", premise: "",
            profile: cast.applying(to: .init()), customOpening: template, title: "青石巷")
        let id = session.id
        defer { clearFixtures(id) }
        let endpoint = try #require(URL(string: "https://offline.invalid/v1/chat/completions"))
        var config = StoryModelConfiguration(endpoint: endpoint, model: "offline")
        config.directStorySend = true
        var settings = StoryWorldSettings()
        settings.strategy = .lean // Rescan must work even when automatic background strategy is .lean!
        settings.automaticPeople = false
        let scheduler = StoryTaskScheduler(policy: policy(1))

        // First pass at prologue (turn 0) captures only 沈晚星 and locks her gender + binds a portrait.
        let ranFirst = try await f.service.syncPrologueCastNow(
            sessionID: id, fallback: config, explicitConfiguration: config,
            settings: settings, scheduler: scheduler
        ) { _, _ in
            return """
            {"cast":[
              {"name":"沈晚星","named":true,"importance":"major","present":true,"kind":"person",
               "evidence":"沈晚星在檐下回眸",
               "fields":{"gender":"女","appearance":"青衣姑娘"}}
            ]}
            """
        }
        #expect(ranFirst)
        var saved = StoryCharacterVisualStore.load(sessionID: id)
        var shen = try #require(saved.first(where: { $0.name == "沈晚星" }))
        shen.dossier.setLocked(true, for: .gender)
        shen.referenceImagePath = "/tmp/shen-portrait.png"
        let shenID = shen.id
        StoryCharacterVisualStore.save(saved.map { $0.id == shenID ? shen : $0 }, sessionID: id)

        // Manual rescan at turn 0 runs even though .people assist is already recorded; it adds the missed 金发占星师
        // without clobbering 沈晚星's locked gender or existing portrait!
        let updatedTurn0 = try await f.service.rescanCurrentSceneCast(
            sessionID: id, fallback: config, explicitConfiguration: config,
            settings: settings, scheduler: scheduler
        ) { _, _ in
            return """
            {"cast":[
              {"id":"\(shenID.uuidString)","name":"沈晚星","named":true,"importance":"major","present":true,"kind":"person",
               "evidence":"沈晚星在檐下回眸",
               "fields":{"gender":"男","mood":"沉静"}},
              {"name":"金发占星师","named":false,"importance":"major","present":true,"kind":"person",
               "aliases":["占星师"],
               "evidence":"巷口立着一名金发紫瞳的占星师。",
               "fields":{"gender":"女","appearance":"金发紫瞳的占星师"}}
            ]}
            """
        }
        #expect(updatedTurn0 >= 1)
        let afterTurn0 = StoryCharacterVisualStore.load(sessionID: id)
        let shenAfter = try #require(afterTurn0.first(where: { $0.id == shenID }))
        #expect(shenAfter.dossier.gender == "女") // Locked gender preserved
        #expect(shenAfter.referenceImagePath == "/tmp/shen-portrait.png") // Portrait preserved
        #expect(afterTurn0.contains(where: { $0.name == "金发占星师" }))

        // Turn 1 manual rescan also works on a newly written reply!
        _ = try await f.service.writeStoryMessage("雨势渐小，红衣剑客顾清霜推门走入茶肆。", kind: .assistant, session: session, after: nil)
        let updatedTurn1 = try await f.service.rescanCurrentSceneCast(
            sessionID: id, fallback: config, explicitConfiguration: config,
            settings: settings, scheduler: scheduler
        ) { _, _ in
            return """
            {"cast":[
              {"name":"顾清霜","named":true,"importance":"major","present":true,"kind":"person",
               "evidence":"红衣剑客顾清霜推门走入茶肆。",
               "fields":{"gender":"女","appearance":"身着红衣的清冷剑客"}}
            ]}
            """
        }
        #expect(updatedTurn1 >= 1)
        #expect(StoryCharacterVisualStore.load(sessionID: id).contains(where: { $0.name == "顾清霜" }))
    }
}
