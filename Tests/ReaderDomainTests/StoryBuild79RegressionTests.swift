import Foundation
import Testing
import os
@testable import ReaderDomain

struct StoryBuild79RegressionTests {
    private static let tinyPNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNw7V0FAAKXAX0eZH16AAAAAElFTkSuQmCC"

    @Test func queuedCinemaShotAdoptsSameBodyPortraitInsteadOfFailingStaleAndStillRejectsBodySwap() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let session = try await f.service.startStory(
            book: nil, roleKind: .original, roleName: "月", premise: "修仙演武场", title: "青云"
        )
        let sid = session.id
        defer {
            StoryCharacterVisualStore.clear(sessionID: sid)
            StoryWorldVisualStore.clear(sessionID: sid)
        }
        let turn = try await f.service.writeStoryMessage(
            "演武场上，方盈凌空一踢，衣袂翻飞。\n[img: 方盈立于青石演武场中央]",
            kind: .assistant, session: session, after: nil
        )
        var mutableActor = StoryCharacterVisualSheet(
            name: "方盈", isProtagonist: false,
            appearanceTokens: "古铜色肌肤，高束黑马尾", outfitTokens: "暗红短褶短裙"
        )
        mutableActor.effectiveTurnIndex = 1
        let actor = mutableActor
        StoryCharacterVisualStore.upsert(actor, sessionID: sid)

        let portraitDir = f.managed.appendingPathComponent("portraits", isDirectory: true)
        try FileManager.default.createDirectory(at: portraitDir, withIntermediateDirectories: true)
        let portraitURL = portraitDir.appendingPathComponent("fangying.png")
        let pngBytes = try #require(Data(base64Encoded: Self.tinyPNG))
        try pngBytes.write(to: portraitURL)

        let source = StoryIllustrationSource(turn: turn)
        let scene = StoryIllustrationScene(source: source, slot: "slot-1", originalPrompt: "方盈立于青石演武场中央", imageIndex: 0)
        let endpoint = try #require(URL(string: "https://fixture.invalid/v1/images/generations"))
        let config = StoryImageModelConfiguration(endpoint: endpoint, model: "gpt-image-test")

        let limiter = StoryImageGenerationLimiter(maxConcurrent: 1)
        let scheduler = StoryTaskScheduler(policy: .init())
        let capturedRequests = OSAllocatedUnfairLock(initialState: [URLRequest]())

        let fetch: StoryImageGenerator.Fetch = { request in
            capturedRequests.withLock { $0.append(request) }
            return Data(#"{"data":[{"b64_json":"\#(Self.tinyPNG)"}]}"#.utf8)
        }

        // Hold the sole image slot; while queued, save a same-body portrait for 方盈.
        // Upon dequeue, StoryCinemaShot.render must adopt the newly saved portrait instead of throwing .stale.
        let render = try await StoryImageGenerator.$transportQueues.withValue((scheduler, limiter)) {
            try await limiter.run {
                try await StoryCinemaShot.render(
                    sessionID: sid, scene: scene, base: "方盈立于青石演武场中央",
                    style: StoryImageStylePreset.builtInPresets[0], genre: .xianxia,
                    retake: .init(), configuration: config, automatic: false,
                    store: f.store,
                    onQueueStateChange: { queued in
                        guard queued else { return }
                        var updated = actor
                        updated.activatePortrait(StoryPortraitVersion(path: portraitURL.path, bodyID: nil, turn: 1, method: .redesign))
                        StoryCharacterVisualStore.upsert(updated, sessionID: sid)
                        await limiter.setLimit(2)
                    },
                    fetch: fetch
                )
            }
        }
        #expect(render.take.receipt.requested == 1 && render.take.receipt.accepted)
        let requests = capturedRequests.withLock { $0 }
        #expect(requests.count == 1)
        #expect(requests[0].url?.path.hasSuffix("/images/edits") == true)

        // Now verify a true bodyIdentity swap during queue wait IS still rejected as .stale with 0 new requests.
        let limiter2 = StoryImageGenerationLimiter(maxConcurrent: 1)
        await #expect(throws: StoryCinemaIssue.stale) {
            try await StoryImageGenerator.$transportQueues.withValue((scheduler, limiter2)) {
                try await limiter2.run {
                    try await StoryCinemaShot.render(
                        sessionID: sid, scene: scene, base: "方盈立于青石演武场中央",
                        style: StoryImageStylePreset.builtInPresets[0], genre: .xianxia,
                        retake: .init(), configuration: config, automatic: false,
                        store: f.store,
                        onQueueStateChange: { queued in
                            guard queued else { return }
                            var swapped = StoryCharacterVisualStore.load(sessionID: sid).first { $0.id == actor.id }!
                            swapped.bodyIdentity = UUID()
                            StoryCharacterVisualStore.upsert(swapped, sessionID: sid)
                            await limiter2.setLimit(2)
                        },
                        fetch: fetch
                    )
                }
            }
        }
        #expect(capturedRequests.withLock { $0.count } == 1)
    }

    @Test func castIndexingBarrierCoordinatesDownstreamWaitersWithoutDeadlock() async {
        let barrier = StoryCastIndexingBarrier()
        let sid = UUID()

        // Returns immediately when nothing is running.
        #expect(!barrier.isRunning(sessionID: sid, turn: 0))
        await barrier.waitIfRunning(sessionID: sid, turn: 0, maxWaitSeconds: 0.2)

        let token = barrier.begin(sessionID: sid, turn: 0)
        #expect(barrier.isRunning(sessionID: sid, turn: 0))
        let order = OSAllocatedUnfairLock(initialState: [String]())

        let waiter = Task {
            await barrier.waitIfRunning(sessionID: sid, turn: 0, maxWaitSeconds: 2.0)
            order.withLock { $0.append("director") }
        }
        try? await Task.sleep(nanoseconds: 40_000_000)
        order.withLock { $0.append("castDone") }
        barrier.end(sessionID: sid, turn: 0, token: token)
        await waiter.value

        #expect(order.withLock { $0 } == ["castDone", "director"])
        #expect(!barrier.isRunning(sessionID: sid, turn: 0))
    }

    @Test func chineseCinemaPromptsAnchorWorldviewInjectUnportraitedDossiersAndEmitZeroEnglishBoilerplate() throws {
        let suite = "StoryBuild79Prompt.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        StoryInlineImageGuidance.setPromptLanguage(.chinese, defaults: defaults)
        defaults.set(StoryInlineImageGuidance.Mode.directorAPI.rawValue, forKey: StoryInlineImageGuidance.modeKey)

        var unportraited = StoryCharacterVisualSheet(
            name: "占星师", isProtagonist: false,
            appearanceTokens: "耀眼金发垂至腰际，紫水晶眼眸，脸蒙暗紫色轻纱",
            outfitTokens: "深蓝色星纹高开叉长裙"
        )
        unportraited.dossier.gender = "女"
        unportraited.dossier.face = "紫水晶眼眸，脸蒙暗紫色轻纱"
        let frame = StoryCinemaFrame(
            sheets: [unportraited],
            context: "秋日午后演武场",
            world: StoryWorldVisualProfile(enabled: true, genreOverride: nil, customWorldTokens: ""),
            locations: []
        )
        let retake = StoryCinemaRetake(action: .viewpoint, detail: "拉出远景飞檐轮廓")
        let plan = try StoryCinemaShot.plan(
            base: "占星师倚靠汉白玉栏杆俯瞰下方青石演武场。",
            retake: retake,
            style: StoryImageStylePreset.builtInPresets.first { $0.id == "guofeng-paint" }!,
            genre: .xianxia,
            frame: frame,
            cinema: .init(),
            size: "1024x1024",
            defaults: defaults
        )

        // World anchor applied even when customWorldTokens is empty.
        #expect(plan.prompt.contains("中式修仙玄幻") && plan.prompt.contains("飞檐斗拱古建"))
        // Unportraited character dossier injected so the model draws them accurately before portraits exist.
        #expect(plan.prompt.contains("入画人物档案参考") && plan.prompt.contains("占星师"))
        // Chinese retake instruction used with zero English boilerplate.
        #expect(plan.prompt.contains("改换明显不同的摄影机位"))
        for forbidden in ["Identity only", "Reshoot this same instant", "Reference #", "keep recognizable face", "Choose a decisive beat", "Compose for"] {
            #expect(!plan.prompt.contains(forbidden))
        }

        // Verify reference purpose labels and cinema module directions emit pure Chinese when requested.
        let zhLabel = StoryCinemaReferencePurpose.identity.label(for: "方盈", language: .chinese)
        #expect(zhLabel.contains("方盈") && !zhLabel.contains("Identity only"))
        let zhDirection = StoryCinemaSettings().direction(forStory: false, excluding: [], singleFrame: false, language: .chinese)
        #expect(zhDirection.contains("抓取最具叙事张力") && !zhDirection.contains("Choose a decisive beat"))

        // Verify director briefing includes worldAnchor even without customWorldTokens.
        let sid = UUID()
        let session = StorySession(
            id: sid, bookID: "b1", versionID: "v1", bookTitle: "擒仙记",
            roleKind: .original, roleName: "月", premise: "修仙学院演武场",
            opening: "演武场上灵气涌动。", presetID: nil, createdAt: Date()
        )
        let directorPlan = try #require(try StoryIllustrationDirector.plan("占星师立于看台。", limit: 1))
        let display = StoryCinemaDisplay(sessionID: sid, pipeline: .init(), turns: [], defaults: defaults)
        let body = try StoryIllustrationDirector.requestBody(
            model: "director-m", plan: directorPlan, session: session, turn: 1,
            priorTurns: [], display: display, sheets: [unportraited], cinema: .init(), defaults: defaults
        )
        let bodyText = String(decoding: body, as: UTF8.self)
        #expect(bodyText.contains("worldAnchor") && bodyText.contains("中式修仙玄幻"))
    }

    @Test func referenceUploadPreparationPreservesSmallAndSyntheticData() throws {
        let stub = Data([1, 2, 3, 4])
        #expect(StoryImageGenerator.prepareReferenceImageForUpload(stub) == stub)
        let tiny = try #require(Data(base64Encoded: Self.tinyPNG))
        #expect(StoryImageGenerator.prepareReferenceImageForUpload(tiny) == tiny)
    }

    @Test func supportingCharacterCorePersonaPersistsEveryTurnAgainstOOC() throws {
        var npc = StoryCharacterVisualSheet(name: "方盈")
        npc.dossier.personality = "骄纵爽朗、好胜张扬"
        npc.dossier.speech = "言辞直白带挑衅"
        npc.dossier.values = "崇尚光明正大较量"
        npc.dossier.likes = "桂花糕"
        npc.dossier.habits = "叉腰扬眉"
        npc.dossier.goal = "夺得学院大比魁首"
        npc.dossier.flaws = "容易上头"
        npc.dossier.past = "自幼随名师体修"

        for turn in 1...10 {
            let prompt = try #require(StoryPeople.guidance(sheets: [npc], present: ["方盈"], context: "演武场切磋", turn: turn))
            #expect(prompt.contains("防 OOC 锚点"))
            #expect(prompt.contains("骄纵爽朗、好胜张扬"))
            #expect(prompt.contains("言辞直白带挑衅"))
            #expect(prompt.contains("崇尚光明正大较量"))
        }
    }

    @Test func rationalFateEngineLinksFortunePreventsFixedCyclesAndStripsPresetTrailers() throws {
        // 1) Trailer stripping for independent arbiter.
        let rawTurn = """
        <think_nya>内部思考内容不应发给裁判</think_nya>
        <game>演武场风起，方盈一拳挥出，你侧身避开劲风，袖袍猎猎作响。</game>
        <summary>- 【当前状态快照】：状态卡尾注不应挤占剧情</summary>
        <comment>评论区吐槽</comment>
        [img: 演武场对峙]
        """
        let cleaned = StoryFateDiceJudge.cleanStoryEnding(from: rawTurn, maxChars: 200)
        #expect(cleaned.contains("演武场风起") && cleaned.contains("袖袍猎猎作响"))
        #expect(!cleaned.contains("内部思考") && !cleaned.contains("当前状态快照") && !cleaned.contains("评论区") && !cleaned.contains("[img:"))

        // 2) Fortune drives second axis (silver lining vs hidden cost).
        let neutral = StoryFateBranchState()
        let highFortune = StoryFateMomentumEngine.weights(state: neutral, fortune: 9, difficulty: .normal, intensity: .balanced)
        let lowFortune = StoryFateMomentumEngine.weights(state: neutral, fortune: 2, difficulty: .normal, intensity: .balanced)
        #expect(highFortune.lossWithGain > lowFortune.lossWithGain)
        #expect(lowFortune.gainWithCost > highFortune.gainWithCost)

        // 3) Elastic rubber band: smooth streak eases smooth odds; 2 consecutive setbacks protect against 3rd pure setback.
        let streak3 = StoryFateBranchState(smoothStreak: 3, setbackStreak: 0)
        let drifted = StoryFateMomentumEngine.weights(state: streak3, fortune: 5, difficulty: .normal, intensity: .balanced)
        let base = StoryFateMomentumEngine.weights(state: neutral, fortune: 5, difficulty: .normal, intensity: .balanced)
        #expect(drifted.smooth < base.smooth && drifted.gainWithCost > base.gainWithCost)

        let setback2 = StoryFateBranchState(smoothStreak: 0, setbackStreak: 2)
        let protected = StoryFateMomentumEngine.weights(state: setback2, fortune: 5, difficulty: .normal, intensity: .balanced)
        #expect(protected.setback < 0.08 && protected.lossWithGain > base.lossWithGain)

        // 4) Trivial/calm turns never inflate smoothStreak; wonder cooldown requires 8..16 turns.
        let suite = "StoryBuild79Fate.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sid = UUID()
        StoryFateMomentumStore.save(StoryFateBranchState(smoothStreak: 0, setbackStreak: 0, turnsSinceWonder: 0, nextWonderThreshold: 10), sessionID: sid, defaults: defaults)
        for _ in 0..<5 {
            let s = StoryFateMomentumStore.recordTurn(sessionID: sid, quadrant: .calm, defaults: defaults)
            #expect(s.smoothStreak == 0)
        }
        let midState = StoryFateMomentumStore.load(sessionID: sid, defaults: defaults)
        #expect(!StoryFateMomentumEngine.shouldOfferWonderWindow(state: midState, fortune: 10, intensity: .turbulent, unit: 0.0))

        // 5) Arbiter JSON parsing supports new tier + flexible 6-attribute names + wonderFit.
        let newJSON = #"{"tier":"contested","needsCheck":true,"attribute":"风骨","relativePower":"even","situationScore":64,"wonderFit":true,"reason":"当众交锋试探"}"#
        let parsed = try StoryFateDiceJudge.decision(from: newJSON)
        #expect(parsed.needsCheck && parsed.tier == "contested" && parsed.attribute == .grace && parsed.wonderFit == true)

        // 6) Inline ruling puts rationality gate first and never hard-names specific traits/items.
        var attrs = StoryCharacterAttributes()
        attrs[.fortune] = 8
        let profile = StoryCharacterProfile(attributes: attrs, worldGenre: "都市现代")
        let inline = StoryFateDiceJudge.inlineRuling(profile: profile, mode: .hybrid, luck: -6, sessionID: sid, defaults: defaults)
        #expect(inline.ruling.contains("合理性总审（最高优先级）"))
        #expect(inline.ruling.contains("绝不无端生事"))
        #expect(inline.ruling.contains("若与当下情境无关则不必提及"))
    }

    @Test func blockCBookLaunchKeepsWorldBookCleanWithoutUnboundedScraping() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let url = f.root.appendingPathComponent("修仙学院.txt")
        let repeated = (1...60).map { "第\($0)段：大家都知道他想成为北斗学院强者，出身平凡。" }.joined(separator: "\n")
        let bookText = "第一章 入学\n皇家北斗学院清晨钟声响起。\n" + repeated
        try (Data([0xef, 0xbb, 0xbf]) + Data(bookText.utf8)).write(to: url)
        let book = try await f.install(url).book
        let session = try await f.service.startStory(
            book: book, roleKind: .original, roleName: "林月",
            premise: "想知道怎么成为出身名门的强者，进入北斗学院历练。"
        )
        let entries = try await f.service.storyWorldBookEntries(sessionID: session.id)
        #expect(entries.isEmpty)
    }

    @Test func blockCRealTimeRetrievalRanksFullParagraphsAcrossMultipleEntitiesAndAvoidsOpeningRepeat() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let url = f.root.appendingPathComponent("北斗卷.txt")
        let openingLine = "“哇！方盈师姐太酷了！”"
        let fangYingIntro = "方盈乃是洛京书院号称最强的体修，年纪轻轻便突破凝神境，性格火辣豪爽，常在演武场与人切磋体术。"
        let shuXueRouIntro = "东洲归墟境女宗主舒雪柔气质清冷高贵，与极北女祭司并称为学院双白，传言其修为深不可测。"
        let bathIntro = "仙峰浴乃是皇家北斗学院模仿东洲海外仙岛水仙峰修建的浴场，占地广袤如小型宫殿，常有学子在此议论四域传闻。"
        let filler = (1...20).map { "第\($0)幕：大家都知道今天成为焦点的不是普通人。" }.joined(separator: "\n")
        let bookText = [
            "第一章 演武场",
            openingLine,
            "第二章 学院秘闻",
            filler,
            fangYingIntro,
            shuXueRouIntro,
            bathIntro
        ].joined(separator: "\n")
        try (Data([0xef, 0xbb, 0xbf]) + Data(bookText.utf8)).write(to: url)
        let book = try await f.install(url).book
        let session = try await f.service.startStory(book: book, roleKind: .original, roleName: "旅人", premise: "")

        let keys = StoryBookFactExtractor.extractKeywords(
            from: ["我想知道方盈和舒雪柔在仙峰浴的传闻，成为关注焦点"],
            roleName: "旅人",
            priorityEntities: ["方盈", "舒雪柔"]
        )
        #expect(!keys.contains("知道") && !keys.contains("成为"))
        #expect(keys.first == "方盈" || keys.prefix(2).contains("方盈"))
        #expect(keys.prefix(2).contains("舒雪柔"))

        let hits = try await f.service.continuationBookSnippets(
            for: session,
            action: "我想知道方盈和舒雪柔在仙峰浴的传闻",
            latestTurn: nil,
            settings: StoryReferenceSettings(scope: .unrestricted, excerptCount: 3),
            priorityEntities: ["方盈", "舒雪柔"]
        )
        let texts = hits.map(\.text)
        #expect(texts.count == 3)
        #expect(texts.contains(fangYingIntro))
        #expect(texts.contains(shuXueRouIntro))
        #expect(texts.contains(bathIntro))
        #expect(!texts.contains(openingLine))
    }

    @Test func blockCGuardedCanonWorksWithTavernPresetAndRespectsRewriteArbitration() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let url = f.root.appendingPathComponent("暗线.txt")
        let secretFact = "观星台上的金发紫瞳占星师其实是雪国暗中派来的巡星使，随身携带一枚星纹罗盘。"
        let bookText = ["第一章 启程", "清晨微风拂过石阶。", "第二章 观星台", secretFact].joined(separator: "\n")
        try (Data([0xef, 0xbb, 0xbf]) + Data(bookText.utf8)).write(to: url)
        let book = try await f.install(url).book
        let config = StoryModelConfiguration(
            endpoint: try #require(URL(string: "https://example.com/v1/chat/completions")),
            model: "test-main"
        )
        let presetJSON = #"{"temperature":0.4,"prompts":[{"identifier":"main","role":"system","content":"主预设。"},{"identifier":"chatHistory","marker":true}],"prompt_order":[{"character_id":100001,"order":[{"identifier":"main","enabled":true},{"identifier":"chatHistory","enabled":true}]}]}"#
        let preset = try StoryPresetParser.parse(Data(presetJSON.utf8), fallbackName: "测试预设")

        let enhanced = try await f.service.startStory(book: book, roleKind: .original, roleName: "旅人", premise: "")
        let draft = try await f.service.prepareStoryGeneration(
            session: enhanced, expectedCount: 0, action: "去观星台见占星师", configuration: config, preset: preset
        )
        let payload = try #require(JSONSerialization.jsonObject(with: draft.body) as? [String: Any])
        let wire = try #require(payload["messages"] as? [[String: String]])
        let guarded = try #require(wire.first { $0["content"]?.hasPrefix("【防穿帮保密红线") == true }?["content"])
        #expect(guarded.contains(secretFact))
        #expect(guarded.contains("以本分支为准") && guarded.contains("严禁把已改写剧情回退成原著"))

        var pureProfile = StoryCharacterProfile()
        pureProfile.cast = StoryCast(playerName: "旅人", characterName: "占星师", isPureTavern: true)
        let pureSession = try await f.service.startStory(
            book: book, roleKind: .original, roleName: "旅人", premise: "", profile: pureProfile
        )
        let pureDraft = try await f.service.prepareStoryGeneration(
            session: pureSession, expectedCount: 0, action: "去观星台见占星师", configuration: config, preset: preset
        )
        let purePayload = try #require(JSONSerialization.jsonObject(with: pureDraft.body) as? [String: Any])
        let pureWire = try #require(purePayload["messages"] as? [[String: String]])
        #expect(!pureWire.contains { $0["content"]?.contains("【防穿帮保密红线") == true })
    }

    @Test func blockCDistillStrictStripsThinkingBlocksFiltersGenericTriggersAndSurfacesInvalidOutput() async throws {
        let config = StoryModelConfiguration(
            endpoint: try #require(URL(string: "https://example.com/v1/chat/completions")),
            model: "test-summary"
        )
        let snippet = "舒雪柔乃是东洲归墟境宗主，与极北女祭司并称学院双白。"
        let entries = try await StoryBookWorldBookDistiller.distillStrict(
            bookTitle: "北斗卷", keywords: ["舒雪柔", "知道"], snippets: [snippet], configuration: config
        ) { _, _ in
            """
            <think>先整理客观资料再输出 JSON。</think>
            ```json
            [{"name":"舒雪柔","keywords":["舒雪柔","知道","成为","白","学院双白"],"content":"东洲归墟境宗主，与极北女祭司并称学院双白。"}]
            ```
            """
        }
        #expect(entries.count == 1)
        #expect(entries[0].name == "舒雪柔")
        #expect(entries[0].keywords == ["舒雪柔", "学院双白"])

        await #expect(throws: StoryBookWorldBookDistillError.invalidModelOutput) {
            _ = try await StoryBookWorldBookDistiller.distillStrict(
                bookTitle: "北斗卷", keywords: ["舒雪柔"], snippets: [snippet], configuration: config
            ) { _, _ in "抱歉，无法完成该请求。" }
        }
    }

    @Test func blockCCanonCharacterAlignmentAttachesBookReferenceAndPreservesBranchPrecedence() async throws {
        let sid = UUID()
        let config = StoryModelConfiguration(
            endpoint: try #require(URL(string: "https://example.com/v1/chat/completions")),
            model: "test-summary"
        )
        var npc = StoryCharacterVisualSheet(name: "方盈")
        npc.dossier.firstSeenTurn = 1
        // Establish a branch fact (`.story`) that differs from original book canon — must NOT be overwritten by `.canon`.
        _ = npc.dossier.assign("已与主角结为同盟", key: StoryPersonField.faction.rawValue, origin: .story, turn: 1)

        var stage = StorySceneRecorder.Result()
        stage.time = "清晨"
        stage.location = "演武场"
        stage.weather = "晴"
        stage.summary = "方盈抱臂站在石阶上。"
        stage.present = ["方盈"]
        stage.paragraphs = ["方盈抱臂站在石阶上。"]
        var settings = StoryWorldSettings()
        settings.enabled = true
        settings.people = true
        var frame = StoryWorldFrame(turn: 1, prior: nil, stage: stage, source: nil, settings: settings)
        let work = StoryWorldInference.Work(kind: .people, purposes: [.people], targets: [npc.id], reviewCast: false)
        let baseRequest = try StoryWorldInference.prepare(
            work: work, sessionID: sid, configuration: config, settings: settings,
            automatic: false, frame: frame, turn: nil, revision: 1, sheets: [npc]
        )
        let canonText = "方盈，女性，体修，洛京书院凝神境强者，身材火辣、性格豪爽直率。"
        let enriched = baseRequest.attachingCanonReferences([
            StoryBookSnippet(text: canonText, spoilerGuard: true)
        ])
        #expect(enriched.input.contains("canonReference") && enriched.input.contains(canonText))
        #expect(enriched.instructions.contains("guarded=true") && enriched.instructions.contains("一律以本分支为准"))

        let replyJSON = """
        {"people":[{"id":"\(npc.id.uuidString)","fields":{"gender":"女","realm":"凝神境","faction":"洛京书院敌对派"},"evidence":"方盈，女性，体修，洛京书院凝神境强者"}]}
        """
        let reply = try StoryWorldReply.decode(replyJSON)
        let delta = try StoryWorldInference.merge(reply, for: enriched, frame: &frame, current: [npc])
        let updated = try #require(delta.sheets.first(where: { $0.id == npc.id }))
        // Blank canon-backed identity & realm fields adopt `.canon` origin cleanly.
        #expect(updated.dossier.fact(.gender)?.value == "女")
        #expect(updated.dossier.fact(.gender)?.origin == .canon)
        #expect(updated.dossier.fact(.realm)?.value == "凝神境")
        #expect(updated.dossier.fact(.realm)?.origin == .canon)
        // Branch-established `.story` faction stays intact and is NEVER rolled back to original canon!
        #expect(updated.dossier.fact(.faction)?.value == "已与主角结为同盟")
        #expect(updated.dossier.fact(.faction)?.origin == .story)
    }
}
