import Foundation
import Testing
@testable import ReaderDomain

struct StoryBuild81RegressionTests {
    private func model(_ name: String = "offline") throws -> StoryModelConfiguration {
        .init(endpoint: try #require(URL(string: "https://offline.invalid/v1/chat/completions")), model: name)
    }

    @Test func wholeBookStratifiedScanBreaksChapterOneMonopolyAndRanksPlotScenes() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let url = f.root.appendingPathComponent("whole_book_plot.txt")
        let openingLine = "“哇，方盈师姐登场了！”"
        let earlyIntro = "方盈乃是中州世家出身的体修第一天才，身材火辣高挑，常在演武场切磋。"
        let earlyFiller = (1...45).map { "第\($0)段：演武场众人议论着方盈今天的晨练步伐。" }.joined(separator: "\n")
        let latePlot = "深夜里，姬楚暗中潜入方盈的院子，正计划下药暗算方盈并夺取她的秘宝。"
        let fullText = [
            "第一章 初入学院",
            openingLine,
            earlyIntro,
            earlyFiller,
            "第五章 暗流涌动",
            latePlot
        ].joined(separator: "\n")
        try (Data([0xef, 0xbb, 0xbf]) + Data(fullText.utf8)).write(to: url)
        let book = try await f.install(url).book
        let session = try await f.service.startStory(book: book, roleKind: .original, roleName: "旅人", premise: "")
        defer { StoryDivergenceStore.clear(sessionID: session.id) }

        let hits = try await f.service.continuationBookSnippets(
            for: session,
            action: "我想去拜访方盈",
            latestTurn: nil,
            settings: StoryReferenceSettings(scope: .unrestricted, excerptCount: 4),
            priorityEntityGroups: [["方盈", "方盈师姐", "方师姐"]]
        )
        let texts = hits.map(\.text)
        #expect(texts.contains(latePlot))
        #expect(texts.contains(earlyIntro))
    }

    @Test func twoHopAssociativeRecallChainsFangYingToJiChuAndXiaoWithoutWorldBookPollution() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let url = f.root.appendingPathComponent("two_hop_canon.txt")
        let ch1 = "第一章 学院初见\n方盈乃是北斗学院最受欢迎的体修师姐，性格火辣豪爽。"
        let ch2 = "第二章 暗潮\n方盈并不知道，姬楚早就盯上了方盈的院子，暗中计划趁夜暗算她。"
        let ch3 = "第三章 废话\n大家都知道今天成为焦点的事情其实没什么大不了。"
        let ch6 = "第六章 密室密谈\n姬楚在密室中与枭密谈，商议如何借学院大比联手埋伏并夺取秘境机缘。"
        let fullText = [ch1, ch2, ch3, ch6].joined(separator: "\n")
        try (Data([0xef, 0xbb, 0xbf]) + Data(fullText.utf8)).write(to: url)
        let book = try await f.install(url).book
        let session = try await f.service.startStory(book: book, roleKind: .original, roleName: "顾青", premise: "")
        defer { StoryDivergenceStore.clear(sessionID: session.id) }

        // WorldBook stays completely clean (0 junk entries auto-dumped at launch).
        let storedWB = try await f.store.storyWorldBookEntries(sessionID: session.id)
        #expect(storedWB.isEmpty)

        // Player only mentions 方盈; Hop 1 pulls 方盈 + 姬楚暗算, Hop 2 chains to 姬楚与枭密谈!
        let hits = try await f.service.continuationBookSnippets(
            for: session,
            action: "我去学院找方盈聊聊近况",
            latestTurn: nil,
            settings: StoryReferenceSettings(scope: .guarded), // default excerptCount = 6
            priorityEntityGroups: [["方盈", "方盈师姐"]],
            knownCanonRoles: ["方盈", "姬楚", "枭"]
        )
        let texts = hits.map(\.text)
        #expect(texts.contains { $0.contains("姬楚早就盯上了方盈的院子") })
        #expect(texts.contains { $0.contains("姬楚在密室中与枭密谈") })
        #expect(!texts.contains { $0.contains("大家都知道今天成为焦点") })
    }

    @Test func aliasGroupingPreventsMonopolizationAndUnnamedRolesDiscoverCanonicalTrueNames() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let url = f.root.appendingPathComponent("unnamed_lookup.txt")
        let fangYing1 = "方盈乃是中州世家体修第一天才，常在演武场练拳。"
        let fangYing2 = "方盈师姐火辣豪爽，对同门一向坦率。"
        let fangYing3 = "方师姐今天刚从仙峰浴回来。"
        let huntressTrueName = "来自南疆的高挑女猎魔人真名为叶红绫，出身猎魔人古族，擅长以银刃追踪妖物。"
        let astrologerTrueName = "观星台上的金发紫瞳占星师名叫苏清婉，乃是雪国秘派的巡星使。"
        let fullText = [
            "第一章 演武场", fangYing1, fangYing2, fangYing3,
            "第二章 异域来客", huntressTrueName, astrologerTrueName
        ].joined(separator: "\n")
        try (Data([0xef, 0xbb, 0xbf]) + Data(fullText.utf8)).write(to: url)
        let book = try await f.install(url).book
        let session = try await f.service.startStory(book: book, roleKind: .original, roleName: "顾青", premise: "")
        defer { StoryDivergenceStore.clear(sessionID: session.id) }

        let unnamedTerms = StoryBookFactExtractor.searchableTermsForCharacter(
            name: "高挑女猎魔人",
            aliases: [],
            firstPublicTitle: "高挑女猎魔人",
            roleTag: "猎魔人"
        )
        #expect(unnamedTerms.first == "猎魔人" || unnamedTerms.first == "女猎魔人")

        let priestessTerms = StoryBookFactExtractor.searchableTermsForCharacter(
            name: "白衣女祭司",
            aliases: [],
            firstPublicTitle: "白衣女祭司",
            roleTag: ""
        )
        #expect(priestessTerms.first == "女祭司" || priestessTerms.first == "祭司")
        #expect(priestessTerms.first != "白衣")

        let groups = [
            unnamedTerms,
            StoryBookFactExtractor.searchableTermsForCharacter(name: "方盈", aliases: ["方盈师姐", "方师姐"])
        ]
        let keys = StoryBookFactExtractor.extractKeywords(
            from: ["我和方盈师姐在演武场遇到那位高挑女猎魔人"],
            roleName: "顾青",
            priorityEntityGroups: groups
        )
        // Fang Ying's 3 aliases collapse to 1 slot instead of hogging 3 slots.
        #expect(keys.contains("方盈"))
        #expect(!keys.contains("方盈师姐") && !keys.contains("方师姐"))
        #expect(keys.contains("猎魔人") || keys.contains("女猎魔人"))

        let hits = try await f.service.continuationBookSnippets(
            for: session,
            action: "我和方盈师姐在演武场遇到那位高挑女猎魔人",
            latestTurn: nil,
            settings: StoryReferenceSettings(scope: .unrestricted, excerptCount: 4),
            priorityEntityGroups: groups
        )
        #expect(hits.contains { $0.text.contains("叶红绫") })
        #expect(hits.contains { $0.text.contains("方盈") })
    }

    @Test func livingWorldPromptLiftsSpoilerGagOrderPreventsFakeNamesAndUnlocksCompanionChatDeadlock() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let url = f.root.appendingPathComponent("living_world.txt")
        let fullText = [
            "第一章 学院",
            "清晨薄雾散去，钟声回荡。",
            "第二章 暗算",
            "姬楚在方盈的院子外徘徊，准备暗算方盈并嫁祸外门弟子。"
        ].joined(separator: "\n")
        try (Data([0xef, 0xbb, 0xbf]) + Data(fullText.utf8)).write(to: url)
        let book = try await f.install(url).book
        let session = try await f.service.startStory(book: book, roleKind: .original, roleName: "顾青", premise: "")
        defer { StoryDivergenceStore.clear(sessionID: session.id) }

        let draft = try await f.service.prepareStoryGeneration(
            session: session, expectedCount: 0, action: "去方盈的院子看看", configuration: try model()
        )
        let guardedMsg = try #require(draft.messages.first { $0.content.hasPrefix("【防穿帮保密红线") }?.content)
        #expect(guardedMsg.contains("活世界自由上演"))
        #expect(guardedMsg.contains("切勿凭空另造姓名"))
        #expect(guardedMsg.contains("严禁把已改写剧情回退成原著"))
        #expect(!guardedMsg.contains("不得直接泄露或暗示"))

        // Chatting repeatedly with already-present companion 方盈 must NOT reset canon touch counter.
        let touchedOnlyPresent = StoryCanonSandbox.detectCanonTouch(
            action: "继续和方盈聊修炼心得",
            narration: "方盈笑着拍了拍你的肩膀。",
            window: nil,
            canonRoles: ["方盈", "姬楚"],
            excludingPresentNames: ["方盈"]
        )
        #expect(!touchedOnlyPresent)

        let touchedNewRole = StoryCanonSandbox.detectCanonTouch(
            action: "四处打听消息",
            narration: "远处传来关于姬楚密谋的传闻。",
            window: nil,
            canonRoles: ["方盈", "姬楚"],
            excludingPresentNames: ["方盈"]
        )
        #expect(touchedNewRole)

        // Stage analysis JSON schema explicitly shows alteredCanon & canonHorizonSignal for lightweight models.
        #expect(StoryBranchAnalysis.defaultInstruction.contains("\"alteredCanon\""))
        #expect(StoryBranchAnalysis.defaultInstruction.contains("\"canonHorizonSignal\""))
    }

    @Test func fallbackRoutingHandlesConnectionErrorsCoolsDownFailingPrimaryAndAutoClears() async throws {
        StoryModelFallbackRouting.resetAllCooldowns()
        defer { StoryModelFallbackRouting.resetAllCooldowns() }

        // StoryModelConnectionError classification (timeout / connectionLost / unreachable -> fallback + cooldown).
        #expect(StoryModelFallbackRouting.shouldFallbackText(StoryModelConnectionError.timeout))
        #expect(StoryModelFallbackRouting.shouldFallbackText(StoryModelConnectionError.connectionLost))
        #expect(StoryModelFallbackRouting.shouldFallbackText(StoryModelConnectionError.unreachable))
        #expect(!StoryModelFallbackRouting.shouldFallbackText(StoryModelConnectionError.ats))
        #expect(StoryModelFallbackRouting.isCooldownTrigger(StoryModelTransportError.http(503)))
        #expect(StoryModelFallbackRouting.isCooldownTrigger(StoryModelTransportError.http(429)))
        #expect(StoryModelFallbackRouting.isCooldownTrigger(StoryModelConnectionError.timeout))
        #expect(!StoryModelFallbackRouting.isCooldownTrigger(StoryModelTransportError.http(400)))

        let epPrimary = try #require(URL(string: "https://b81-primary.invalid/v1/chat/completions"))
        let epBackup = try #require(URL(string: "https://b81-backup.invalid/v1/chat/completions"))
        let primary = StoryModelConfiguration(endpoint: epPrimary, model: "gemini-4-hydrogen")
        let backup = StoryModelVault.FallbackTextRoute(
            id: UUID(),
            name: "备用Flash",
            configuration: StoryModelConfiguration(endpoint: epBackup, model: "gemini-3.8-flash")
        )
        let body = try JSONSerialization.data(withJSONObject: [
            "model": "gemini-4-hydrogen",
            "messages": [["role": "user", "content": "ping"]]
        ])

        actor CallLog {
            var models: [String] = []
            func append(_ m: String) { models.append(m) }
            func snapshot() -> [String] { models }
            func clear() { models.removeAll() }
        }
        let log = CallLog()

        // Request 1: primary hits 503 -> falls back to backup and places primary into cooldown.
        let r1 = try await StoryModelTransport.runWithFallbacks(
            primary: primary, role: .summary, fallbacks: [backup], body: body, onPartial: { _ in }
        ) { cfg, _, _ in
            await log.append(cfg.model)
            if cfg.model == "gemini-4-hydrogen" { throw StoryModelTransportError.http(503) }
            return "flash-ok-1"
        }
        #expect(r1 == "flash-ok-1")
        #expect(await log.snapshot() == ["gemini-4-hydrogen", "gemini-3.8-flash"])
        #expect(StoryModelFallbackRouting.isRouteCoolingDown(role: .summary, endpoint: epPrimary, model: "gemini-4-hydrogen"))

        // Request 2: primary is cooling down -> immediately routes to healthy backup FIRST without stalling on 4h!
        await log.clear()
        let r2 = try await StoryModelTransport.runWithFallbacks(
            primary: primary, role: .summary, fallbacks: [backup], body: body, onPartial: { _ in }
        ) { cfg, _, _ in
            await log.append(cfg.model)
            return "flash-ok-2"
        }
        #expect(r2 == "flash-ok-2")
        #expect(await log.snapshot() == ["gemini-3.8-flash"])

        // Request 3: if backup also fails while primary is cooling down, still falls back to primary as last resort!
        await log.clear()
        let r3 = try await StoryModelTransport.runWithFallbacks(
            primary: primary, role: .summary, fallbacks: [backup], body: body, onPartial: { _ in }
        ) { cfg, _, _ in
            await log.append(cfg.model)
            if cfg.model == "gemini-3.8-flash" { throw StoryModelTransportError.http(429) }
            return "primary-recovered"
        }
        #expect(r3 == "primary-recovered")
        #expect(await log.snapshot() == ["gemini-3.8-flash", "gemini-4-hydrogen"])
        // Recovery clears primary cooldown automatically.
        #expect(!StoryModelFallbackRouting.isRouteCoolingDown(role: .summary, endpoint: epPrimary, model: "gemini-4-hydrogen"))
    }

    @Test func deceasedCanonExcludedFromHopTwoAndOffstageWhileDiscoverySlotAndChapterSamplingWork() async throws {
        // 1. Multi-volume chapter title sampling keeps first 12 intact and covers up to the final volume.
        let allTitles = (1...60).map { "第\($0)章 卷目_\($0)" }
        let sampled = StoryWorldDeconstructor.sampleChapterTitles(allTitles, maxCount: 28, frontKeep: 12)
        #expect(sampled.count == 28)
        #expect(sampled.prefix(12).elementsEqual(allTitles.prefix(12)))
        #expect(sampled.last == "第60章 卷目_60")

        // 2. Deceased antagonist excluded from Hop-2 bridge & active offstage prompt, while unmet role enters Discovery Slot.
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let url = f.root.appendingPathComponent("deceased_discovery.txt")
        let fullText = [
            "第一章 演武场",
            "方盈乃是北斗学院火辣豪爽的体修师姐，常在演武场与同门切磋。",
            "第二章 旧怨",
            "方盈曾察觉姬楚暗中潜入她的院子，企图趁夜暗算。",
            "第三章 密谋",
            "姬楚在密室中与枭密谈，计划在秘境开启时抢夺星纹灵宝。",
            "第四章 远方星光",
            "极北观星台的占星师苏清婉传闻即将南下中州，携星纹罗盘查探灵气异动。"
        ].joined(separator: "\n")
        try (Data([0xef, 0xbb, 0xbf]) + Data(fullText.utf8)).write(to: url)
        let book = try await f.install(url).book
        let session = try await f.service.startStory(book: book, roleKind: .original, roleName: "顾青", premise: "")
        defer { StoryDivergenceStore.clear(sessionID: session.id) }

        let hits = try await f.service.continuationBookSnippets(
            for: session,
            action: "在学院陪方盈练拳",
            latestTurn: nil,
            settings: StoryReferenceSettings(scope: .guarded), // default 6
            priorityEntityGroups: [["方盈"]],
            knownCanonRoles: ["方盈", "姬楚", "枭", "苏清婉"],
            deceasedNames: ["姬楚"],
            discoveryRoles: ["苏清婉"],
            discoveryTurnSeed: 1,
            allowDiscovery: true,
            horizonSegmentIndex: 0
        )
        #expect(hits.count <= 6)
        // Deceased 姬楚 must NOT trigger Hop-2 "姬楚在密室中与枭密谈".
        #expect(!hits.contains { $0.text.contains("姬楚在密室中与枭密谈") })
        // Unmet role 苏清婉 surfaces via progressive Discovery Slot!
        let discovery = try #require(hits.first(where: { $0.isDiscovery }))
        #expect(discovery.text.contains("苏清婉"))

        // Offstage threads owned by deceased NPCs are filtered from StoryCanonTimeline prompt immediately.
        let divProfile = StoryDivergenceProfile(offstageThreads: [
            .init(actorName: "姬楚", goal: "夜袭方盈院子", progress: "三日后动手"),
            .init(actorName: "苏清婉", goal: "南下查探星象", progress: "刚出雪国边境")
        ])
        let timelinePrompt = StoryCanonTimeline.buildPromptBlock(from: divProfile, excludingDeceasedActors: ["姬楚"])
        #expect(!timelinePrompt.contains("夜袭方盈院子"))
        #expect(timelinePrompt.contains("苏清婉的目标是南下查探星象"))
    }

    @Test func safeChapterJumpPreviewAndStageOffstageMaintenancePreserveLinearHorizonAndPrivacy() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let ch1 = "第一章 学院\n" + String(repeating: "北斗学院晨钟悠扬，方盈师姐在石阶上练拳。", count: 95)
        let ch2 = "第二章 夜晚\n" + String(repeating: "夜幕降临，演武场归于寂静，偶有巡夜弟子走过。", count: 95)
        let ch3 = "第三章 观星高塔\n" + String(repeating: "观星高塔星河垂落，占星师苏清婉手持星盘推演天机。", count: 95)
        let url = f.root.appendingPathComponent("safe_jump.txt")
        try (Data([0xef, 0xbb, 0xbf]) + Data([ch1, ch2, ch3].joined(separator: "\n").utf8)).write(to: url)
        let book = try await f.install(url).book
        let session = try await f.service.startStory(book: book, roleKind: .original, roleName: "顾青", premise: "")
        defer { StoryDivergenceStore.clear(sessionID: session.id) }

        // Generic chapter cues ("学院", "夜晚") must NOT trigger cross-chapter preview jump.
        #expect(!StoryCanonSandbox.isDistinctiveChapterCue("第一章 学院"))
        #expect(!StoryCanonSandbox.isDistinctiveChapterCue("第二章 夜晚"))
        #expect(StoryCanonSandbox.isDistinctiveChapterCue("第三章 观星高塔"))

        let casual = try #require(try await f.service.canonHorizonWindow(
            for: session,
            state: StoryCanonHorizonState(pace: .dynamic, segmentIndex: 0),
            settings: .init(scope: .guarded),
            explorationAction: "今晚在学院休息"
        ))
        #expect(casual.targetedExcerpt.isEmpty && casual.segmentIndex == 0)

        // Explicit exploration mentioning distinctive "观星高塔" attaches targeted preview without moving segmentIndex!
        let targeted = try #require(try await f.service.canonHorizonWindow(
            for: session,
            state: StoryCanonHorizonState(pace: .dynamic, segmentIndex: 0),
            settings: .init(scope: .guarded),
            explorationAction: "动身前往观星高塔打听星象传闻"
        ))
        #expect(targeted.segmentIndex == 0)
        #expect(targeted.targetedChapterTitle.contains("观星高塔"))
        #expect(targeted.targetedExcerpt.contains("苏清婉"))
        let block = StoryCanonSandbox.buildHorizonPromptBlock(
            window: targeted, profile: .init(), tone: .activeCue, deceasedCanonNames: []
        )
        #expect(block.contains("定向地点/卷目原著风向") && block.contains("苏清婉"))
        #expect(!block.contains("前方临近动向预告"))

        // Stage summary automatically creates, updates, and resolves offstageThreads while enforcing privacy & pure-tavern isolation.
        let suiteName = "StoryBuild81.Offstage.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let turn1 = try await f.service.writeStoryMessage("传闻姬楚正联合外援，准备三日后夜袭方盈院子。", kind: .assistant, session: session, after: nil)
        let prep1 = try await StoryBranchAnalysis.prepare(turn: turn1, interval: 4, sessionID: session.id, store: f.store, defaults: defaults)
        let reply1 = """
        {
          "summary": "外门传闻姬楚三日后将夜袭方盈院子。",
          "entries": [],
          "continuityFacts": [],
          "visualUpdates": [],
          "offstageUpdates": [
            {"actorName":"姬楚","goal":"夜袭方盈院子","progress":"约定三日后动手","revealThrough":"外门弟子议论","resolved":false},
            {"actorName":"隐藏黑手","goal":"秘密：不应泄露的幕后条款","progress":"待定","resolved":false}
          ]
        }
        """
        _ = try await prep1.apply(reply1, store: f.store)
        let after1 = StoryDivergenceStore.load(sessionID: session.id, defaults: defaults)
        #expect(after1.offstageThreads.count == 1)
        #expect(after1.offstageThreads[0].actorName == "姬楚" && !after1.offstageThreads[0].resolved)

        let turn2 = try await f.service.writeStoryMessage("顾青提前在方盈院子识破并制服了姬楚，彻底粉碎了夜袭计划。", kind: .assistant, session: session, after: turn1)
        let prep2 = try await StoryBranchAnalysis.prepare(turn: turn2, interval: 4, sessionID: session.id, store: f.store, defaults: defaults)
        #expect(prep2.input.contains("knownOffstageThreads") && prep2.input.contains("夜袭方盈院子"))
        let reply2 = """
        {
          "summary": "顾青提前制服姬楚，粉碎夜袭。",
          "entries": [],
          "continuityFacts": [],
          "visualUpdates": [],
          "alteredCanon": ["顾青在院子提前识破并制服了姬楚"],
          "offstageUpdates": [
            {"actorName":"姬楚","goal":"夜袭方盈院子","progress":"已被顾青当场制服","resolved":true}
          ]
        }
        """
        _ = try await prep2.apply(reply2, store: f.store)
        let after2 = StoryDivergenceStore.load(sessionID: session.id, defaults: defaults)
        #expect(after2.offstageThreads.count == 1 && after2.offstageThreads[0].resolved)
        #expect(after2.alteredCauses.contains("顾青在院子提前识破并制服了姬楚"))
    }
}
