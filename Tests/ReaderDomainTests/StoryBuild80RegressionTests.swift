import Foundation
import Testing
@testable import ReaderDomain

struct StoryBuild80RegressionTests {
    private let presetJSON = """
    {
      "prompts": [
        { "identifier": "main", "name": "Main", "role": "system", "content": "遵守本预设的全部文风与格式。", "enabled": true },
        { "identifier": "chatHistory", "name": "Chat History", "marker": true, "enabled": true }
      ],
      "prompt_order": [{
        "character_id": 100001,
        "order": [
          { "identifier": "main", "enabled": true },
          { "identifier": "chatHistory", "enabled": true }
        ]
      }]
    }
    """

    private func model() throws -> StoryModelConfiguration {
        .init(endpoint: try #require(URL(string: "https://offline.invalid/v1/chat/completions")), model: "offline")
    }

    @Test func dynamicHorizonToneAndAdvanceRespectEngagementLocationIdlePauseAndSilent() {
        var state = StoryCanonHorizonState(pace: .dynamic, segmentIndex: 0, paused: false, lastAdvancedTurn: 0, turnsWithoutCanonTouch: 0)

        // Tone ramps gently when idle without canon touch, and switches to activeCue on exploration or location change.
        #expect(StoryCanonSandbox.effectiveTone(state: state, locationChanged: false, activeExploration: false) == .background)
        state.turnsWithoutCanonTouch = 1
        #expect(StoryCanonSandbox.effectiveTone(state: state, locationChanged: false, activeExploration: false) == .gentleBreeze)
        state.turnsWithoutCanonTouch = 3
        #expect(StoryCanonSandbox.effectiveTone(state: state, locationChanged: false, activeExploration: false) == .activeCue)
        state.turnsWithoutCanonTouch = 0
        #expect(StoryCanonSandbox.effectiveTone(state: state, locationChanged: true, activeExploration: false) == .activeCue)
        #expect(StoryCanonSandbox.effectiveTone(state: state, locationChanged: false, activeExploration: true) == .activeCue)

        // Active canon engagement holds the window and resets idle counter.
        let engaged = StoryCanonSandbox.advanceDecision(
            state: StoryCanonHorizonState(pace: .dynamic, segmentIndex: 1, lastAdvancedTurn: 1, turnsWithoutCanonTouch: 2),
            currentTurn: 5, currentLocation: "演武场", canonTouched: true, locationChanged: false
        )
        #expect(!engaged.shouldAdvance && engaged.nextState.segmentIndex == 1 && engaged.nextState.turnsWithoutCanonTouch == 0)

        // Location shift advances after cooldown (>= 2 turns).
        let moved = StoryCanonSandbox.advanceDecision(
            state: StoryCanonHorizonState(pace: .dynamic, segmentIndex: 1, lastAdvancedTurn: 1, turnsWithoutCanonTouch: 1, lastObservedLocation: "演武场"),
            currentTurn: 4, currentLocation: "藏经阁", canonTouched: false, locationChanged: true
        )
        #expect(moved.shouldAdvance && moved.nextState.segmentIndex == 2 && moved.nextState.lastAdvancedTurn == 4 && moved.nextState.lastObservedLocation == "藏经阁")

        // Idle fallback advances on the 4th consecutive turn without canon touch in dynamic pace (3rd in active pace).
        let idle = StoryCanonSandbox.advanceDecision(
            state: StoryCanonHorizonState(pace: .dynamic, segmentIndex: 2, lastAdvancedTurn: 4, turnsWithoutCanonTouch: 3),
            currentTurn: 8, currentLocation: "藏经阁", canonTouched: false, locationChanged: false
        )
        #expect(idle.shouldAdvance && idle.nextState.segmentIndex == 3 && idle.nextState.turnsWithoutCanonTouch == 0)

        // Explicit stage signal "advance" advances; "hold" holds even when idle.
        let stageAdvance = StoryCanonSandbox.advanceDecision(
            state: StoryCanonHorizonState(pace: .dynamic, segmentIndex: 3, lastAdvancedTurn: 10, turnsWithoutCanonTouch: 0),
            currentTurn: 11, canonTouched: true, locationChanged: false, stageSignal: "advance"
        )
        #expect(stageAdvance.shouldAdvance && stageAdvance.nextState.segmentIndex == 4)

        let stageHold = StoryCanonSandbox.advanceDecision(
            state: StoryCanonHorizonState(pace: .dynamic, segmentIndex: 4, lastAdvancedTurn: 10, turnsWithoutCanonTouch: 7),
            currentTurn: 18, canonTouched: false, locationChanged: true, stageSignal: "hold"
        )
        #expect(!stageHold.shouldAdvance && stageHold.nextState.segmentIndex == 4)

        // Paused and silent modes never auto-advance.
        let paused = StoryCanonSandbox.advanceDecision(
            state: StoryCanonHorizonState(pace: .dynamic, segmentIndex: 2, paused: true, lastAdvancedTurn: 0, turnsWithoutCanonTouch: 10),
            currentTurn: 12, canonTouched: false, locationChanged: true, stageSignal: "advance"
        )
        #expect(!paused.shouldAdvance && paused.nextState.segmentIndex == 2)

        let silent = StoryCanonSandbox.advanceDecision(
            state: StoryCanonHorizonState(pace: .silent, segmentIndex: 2, paused: false, lastAdvancedTurn: 0, turnsWithoutCanonTouch: 10),
            currentTurn: 12, canonTouched: false, locationChanged: true, stageSignal: "advance"
        )
        #expect(!silent.shouldAdvance && silent.nextState.segmentIndex == 2)
    }

    @Test func canonHorizonWindowSlicesLocalTXTAndEPUBAndEnforcesScopeBoundaries() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }

        let ch1Body = String(repeating: "第一章青石古道风起云涌，少年林凡步入北辰书院。", count: 95)
        let ch2Body = String(repeating: "第二章演武擂台剑气纵横，沈盈师姐立于高台之上。", count: 95)
        let ch3Body = String(repeating: "第三章观星高塔星河垂落，占星师苏清婉推演天机。", count: 95)
        let fullTXT = "第一章 初入学院\n\(ch1Body)\n第二章 演武擂台\n\(ch2Body)\n第三章 观星高塔\n\(ch3Body)\n"
        let txtURL = f.root.appendingPathComponent("canon_sandbox.txt")
        try (Data([0xef, 0xbb, 0xbf]) + Data(fullTXT.utf8)).write(to: txtURL)
        let txtBook = try await f.install(txtURL).book
        let session = try await f.service.startStory(book: txtBook, roleKind: .original, roleName: "旅人", premise: "初入学院")
        defer { StoryDivergenceStore.clear(sessionID: session.id) }

        // Segment 0 returns verbatim excerpt + upcoming teaser + nearby titles.
        let w0 = try #require(try await f.service.canonHorizonWindow(
            for: session, state: StoryCanonHorizonState(pace: .dynamic, segmentIndex: 0), settings: .init(scope: .guarded)
        ))
        #expect(w0.segmentIndex == 0 && w0.totalSegments >= 3)
        #expect(w0.currentExcerpt.contains("北辰书院"))
        #expect(!w0.upcomingExcerpt.isEmpty)
        #expect(w0.chapterTitle.contains("初入学院"))
        #expect(w0.spoilerGuarded)

        // Segment 1 advances cleanly and unrestricted clears spoiler guard.
        let w1 = try #require(try await f.service.canonHorizonWindow(
            for: session, state: StoryCanonHorizonState(pace: .dynamic, segmentIndex: 1), settings: .init(scope: .unrestricted)
        ))
        #expect(w1.segmentIndex == 1 && !w1.spoilerGuarded)
        #expect(w1.currentExcerpt != w0.currentExcerpt)

        // Silent pace, openingOnly scope, and pure-tavern sessions produce nil.
        #expect(try await f.service.canonHorizonWindow(for: session, state: .init(pace: .silent), settings: .init(scope: .unrestricted)) == nil)
        #expect(try await f.service.canonHorizonWindow(for: session, state: .init(pace: .dynamic), settings: .init(scope: .openingOnly)) == nil)
        let pureSession = try await f.service.startStory(
            book: txtBook, roleKind: .original, roleName: "旅人", premise: "",
            profile: StoryCast(playerName: "旅人", characterName: "执笔者", isPureTavern: true).applying(to: .init())
        )
        #expect(try await f.service.canonHorizonWindow(for: pureSession, state: .init(pace: .dynamic), settings: .init(scope: .unrestricted)) == nil)

        // throughReading returns nil before progress, and never leaks past saved reading anchor.
        #expect(try await f.service.canonHorizonWindow(for: session, state: .init(pace: .dynamic), settings: .init(scope: .throughReading)) == nil)
        let ch1Prefix = "第一章 初入学院\n\(ch1Body)\n"
        let reading = try await f.store.beginReading(bookID: txtBook.id, versionID: txtBook.versionID)
        let anchor = ReadingAnchor(bookID: txtBook.id, versionID: txtBook.versionID, rawByteOffset: 3 + ch1Prefix.utf8.count)
        try await f.store.finishReading(session: reading.session, anchor: anchor, sequence: 1)
        let readOnlyWindow = try #require(try await f.service.canonHorizonWindow(
            for: session, state: .init(pace: .dynamic, segmentIndex: 99), settings: .init(scope: .throughReading)
        ))
        #expect(!readOnlyWindow.spoilerGuarded)
        #expect(!readOnlyWindow.currentExcerpt.contains("观星高塔") && !readOnlyWindow.upcomingExcerpt.contains("观星高塔"))

        // EPUB local slicing works and respects throughReading boundary.
        let epubBook = try await f.install(f.archive()).book
        let epubSession = try await f.service.startStory(book: epubBook, roleKind: .original, roleName: "旅人", premise: "")
        defer { StoryDivergenceStore.clear(sessionID: epubSession.id) }
        let epubWindow = try #require(try await f.service.canonHorizonWindow(
            for: epubSession, state: .init(pace: .dynamic), settings: .init(scope: .guarded)
        ))
        #expect(!epubWindow.currentExcerpt.isEmpty && epubWindow.spoilerGuarded)
        #expect(try await f.service.canonHorizonWindow(for: epubSession, state: .init(pace: .dynamic), settings: .init(scope: .throughReading)) == nil)
    }

    @Test func canonSandboxPromptInjectsMapCardHorizonShellStrippingDeceasedAndForbiddenWithPresetAndPureIsolation() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let url = f.root.appendingPathComponent("sandbox_prompt.txt")
        let body = "第一章 学院初见\n" + String(repeating: "中州北辰书院高手云集，沈盈师姐与周衡在演武场对峙。", count: 45)
            + "\n第二章 仙峰秘境\n" + String(repeating: "观星台上的苏清婉轻抚星盘，察觉远方灵气异动。", count: 45)
        try (Data([0xef, 0xbb, 0xbf]) + Data(body.utf8)).write(to: url)
        let book = try await f.install(url).book

        let deconstruction = StoryWorldDeconstructionResult(
            worldGenre: .xianxia,
            worldSummary: "中州修仙学院群雄逐鹿，各大世家暗流涌动。",
            powerSystem: "凝神、落照、归墟三境修行体系。",
            ageSuggestions: ["十八岁"], races: ["人族"], origins: ["外门弟子"],
            canonRoles: ["沈盈", "苏清婉", "周衡", "叶清霜"],
            keepsakes: []
        )
        StoryWorldDeconstructionCache.save(deconstruction, bookID: book.id)
        defer { StoryWorldDeconstructionCache.clear(bookID: book.id) }

        let session = try await f.service.startStory(book: book, roleKind: .original, roleName: "顾青", premise: "旁观演武场")
        defer {
            StoryDivergenceStore.clear(sessionID: session.id)
            StoryCharacterVisualStore.clear(sessionID: session.id)
        }
        // Mark canonical antagonist deceased and existing acquaintance known.
        var deceased = StoryCharacterVisualSheet(name: "周衡", isProtagonist: false)
        deceased.dossier.life = .deceased
        let known = StoryCharacterVisualSheet(name: "沈盈", isProtagonist: false)
        StoryCharacterVisualStore.save([deceased, known], sessionID: session.id)

        var profile = StoryDivergenceProfile(
            level: 20,
            alteredCauses: ["顾青提前截胡了周衡的秘境玉简"],
            pendingCanonEvents: [
                .init(chapterTitle: "第二章", summary: "周衡演武场设局逼迫沈盈", status: .invalidated, note: "周衡已败走，前提彻底失效")
            ],
            horizon: StoryCanonHorizonState(pace: .dynamic, segmentIndex: 0),
            forbiddenEvents: ["禁止周衡在书院设局迫害同门"]
        )
        profile.references = .init(scope: .guarded)
        StoryDivergenceStore.save(profile, sessionID: session.id)

        let config = try model()
        let preset = try StoryPresetParser.parse(Data(presetJSON.utf8), fallbackName: "预设测试")

        // Commit turn 1 so we are in ongoing sandbox play (turn 2+).
        let first = try await f.service.prepareStoryGeneration(session: session, expectedCount: 0, action: "先观察演武场", configuration: config, preset: preset)
        _ = try await f.service.runConfirmedStoryGeneration(first) { _, _ in "演武场钟声初响，众人纷纷抬头。" }

        let second = try await f.service.prepareStoryGeneration(session: session, expectedCount: 1, action: "前往观星台打听消息", configuration: config, preset: preset)
        let wirePayload = try #require(JSONSerialization.jsonObject(with: second.body) as? [String: Any])
        let wireMessages = try #require(wirePayload["messages"] as? [[String: String]])
        let mapCard = try #require(wireMessages.first { $0["content"]?.hasPrefix("【原著沙盒坐标卡") == true }?["content"])
        let horizonMsg = try #require(wireMessages.first { $0["content"]?.hasPrefix("【原著沙盒世界风向") == true }?["content"])

        // Map card excludes already-known cast (沈盈) and surfaces unmet canon roles (苏清婉, 叶清霜).
        #expect(mapCard.contains("苏清婉") && mapCard.contains("叶清霜") && !mapCard.contains("原著尚未登场或可偶遇人物：沈盈"))
        #expect(mapCard.contains("第一章 学院初见"))

        // Horizon block puts deceased canon NPC, altered cause, forbidden event, shell-stripping & preset compliance cleanly.
        #expect(horizonMsg.contains("周衡") && horizonMsg.contains("严禁复活"))
        #expect(horizonMsg.contains("顾青提前截胡了周衡的秘境玉简"))
        #expect(horizonMsg.contains("禁止周衡在书院设局迫害同门"))
        #expect(horizonMsg.contains("剥壳") && horizonMsg.contains("留核"))
        #expect(horizonMsg.contains("严格遵守当前对话预设"))
        #expect(horizonMsg.contains("顺水推舟"))
        #expect(horizonMsg.contains("北辰书院"))

        // Pure tavern must remain 100% isolated from both map card and horizon window.
        let pureSession = try await f.service.startStory(
            book: book, roleKind: .original, roleName: "顾青", premise: "",
            profile: StoryCast(playerName: "顾青", characterName: "执笔者", isPureTavern: true).applying(to: .init())
        )
        defer { StoryDivergenceStore.clear(sessionID: pureSession.id) }
        StoryDivergenceStore.save(profile, sessionID: pureSession.id)
        let pureDraft = try await f.service.prepareStoryGeneration(session: pureSession, expectedCount: 0, action: "前往观星台", configuration: config, preset: preset)
        let purePayload = try #require(JSONSerialization.jsonObject(with: pureDraft.body) as? [String: Any])
        let pureMessages = try #require(purePayload["messages"] as? [[String: String]])
        #expect(!pureMessages.contains { $0["content"]?.contains("【原著沙盒坐标卡") == true })
        #expect(!pureMessages.contains { $0["content"]?.contains("【原著沙盒世界风向") == true })
    }

    @Test func stageAnalysisPiggybacksAlteredCanonAndHorizonSignalWithZeroExtraRequests() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let url = f.root.appendingPathComponent("stage_canon.txt")
        try (Data([0xef, 0xbb, 0xbf]) + Data("第一章 渡口\n林凡原本会在石桥拾得碧玉葫芦。".utf8)).write(to: url)
        let book = try await f.install(url).book
        let session = try await f.service.startStory(book: book, roleKind: .original, roleName: "顾青", premise: "先到石桥")
        let suiteName = "StoryBuild80.StagePiggyback.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let turn = try await f.service.writeStoryMessage("顾青抢先一步在石桥下取走了碧玉葫芦，转身离开渡口。", kind: .assistant, session: session, after: nil)
        let prepared = try await StoryBranchAnalysis.prepare(turn: turn, interval: 4, sessionID: session.id, store: f.store, defaults: defaults)
        let rawReply = """
        {
          "summary": "顾青在石桥下先一步取走碧玉葫芦并离开渡口。",
          "entries": [],
          "continuityFacts": [],
          "visualUpdates": [],
          "alteredCanon": ["顾青提前夺走了石桥下的碧玉葫芦", "秘密：不应泄露的隐藏条款"],
          "canonHorizonSignal": "advance"
        }
        """
        _ = try await prepared.apply(rawReply, store: f.store)

        let saved = StoryDivergenceStore.load(sessionID: session.id, defaults: defaults)
        #expect(saved.alteredCauses == ["顾青提前夺走了石桥下的碧玉葫芦"])
        #expect(saved.level == 5)
        #expect(saved.effectiveHorizon.segmentIndex == 1)

        // Pure tavern sessions must ignore alteredCanon / canonHorizonSignal.
        let pureSession = try await f.service.startStory(
            book: book, roleKind: .original, roleName: "顾青", premise: "",
            profile: StoryCast(playerName: "顾青", characterName: "执笔者", isPureTavern: true).applying(to: .init())
        )
        let pureTurn = try await f.service.writeStoryMessage("顾青在桥下拾起玉葫芦。", kind: .assistant, session: pureSession, after: nil)
        let purePrepared = try await StoryBranchAnalysis.prepare(turn: pureTurn, interval: 4, sessionID: pureSession.id, store: f.store, defaults: defaults)
        _ = try await purePrepared.apply(rawReply, store: f.store)
        let pureSaved = StoryDivergenceStore.load(sessionID: pureSession.id, defaults: defaults)
        #expect(pureSaved.alteredCauses.isEmpty && pureSaved.horizon == nil)
    }

    @Test func visualUpdateAliasMatchUpgradesUnnamedCardInPlaceWithoutDuplicating() {
        var unnamed = StoryCharacterVisualSheet(name: "金发紫瞳占星师", isProtagonist: false, appearanceTokens: "金发紫瞳")
        unnamed.firstPublicTitle = "金发紫瞳占星师"
        unnamed.effectiveTurnIndex = 1
        unnamed.referenceImagePath = "/tmp/astrologer.png"
        let originalID = unnamed.id
        let originalBodyID = unnamed.bodyIdentity
        var sheets = [unnamed]
        var shifts: [StoryFavorabilityShiftSignal] = []

        let update = StoryCharacterVisualUpdate(
            name: "苏清婉",
            aliases: ["金发紫瞳占星师", "观星台占星师"],
            isProtagonist: false,
            appearance: "长卷金发，澄澈紫瞳",
            outfit: "深蓝星纹长袍",
            changeReason: "观星台互通姓名"
        )
        let prepared = StoryCharacterVisualStore.PreparedUpdate(update)
        let updatedID = StoryCharacterVisualStore.apply(prepared, to: &sheets, shifts: &shifts, effectiveTurnIndex: 2)

        #expect(updatedID == originalID)
        #expect(sheets.count == 1)
        #expect(sheets[0].name == "苏清婉")
        #expect(sheets[0].firstPublicTitle == nil)
        #expect(sheets[0].aliases.contains("金发紫瞳占星师"))
        #expect(sheets[0].aliases.contains("观星台占星师"))
        #expect(sheets[0].bodyIdentity == originalBodyID)
        #expect(sheets[0].referenceImagePath == "/tmp/astrologer.png")
    }

    @Test func castReviewUpgradesUnnamedRealNameEvenWhenDepartingSameTurn() throws {
        var settings = StoryWorldSettings()
        settings.strategy = .balanced
        settings.automaticPeople = true
        settings.automaticWorld = true

        var unnamed = StoryCharacterVisualSheet(name: "金发紫瞳占星师", isProtagonist: false)
        unnamed.firstPublicTitle = "金发紫瞳占星师"
        unnamed.effectiveTurnIndex = 1
        unnamed.dossier.firstSeenTurn = 1
        unnamed.dossier.presence = .present
        let originalID = unnamed.id

        let prose = "金发紫瞳的占星师轻声留下真名「苏清婉」，随后转身步入星门离去。"
        var stage = StorySceneRecorder.Result()
        stage.paragraphs = [prose]
        stage.castHints = ["苏清婉"]
        let prior = StoryWorldFrame(turn: 1, prior: nil, stage: .init(), source: nil, settings: settings)
        var frame = StoryWorldFrame(turn: 2, prior: prior, stage: stage, source: nil, settings: settings)
        let tasks = StoryWorldInference.jobs(settings: settings, frame: frame, people: [unnamed])
        let job = try #require(tasks.first)
        let turn = StoryTurn(id: UUID(), sequence: 2, action: "目送她离开", narration: prose)
        let request = try StoryWorldInference.prepare(
            work: job, sessionID: UUID(), configuration: try model(), settings: settings,
            automatic: true, frame: frame, turn: turn, revision: 0, sheets: [unnamed]
        )

        let answer = """
        {"cast":[
          {
            "id":"\(originalID.uuidString)",
            "kind":"person",
            "name":"苏清婉",
            "named":true,
            "present":false,
            "aliases":["金发紫瞳占星师"],
            "evidence":"金发紫瞳的占星师轻声留下真名「苏清婉」，随后转身步入星门离去。"
          }
        ]}
        """
        let merged = try StoryWorldInference.mergeAutomatic(answer, for: request, frame: &frame, current: [unnamed])
        #expect(merged.delta.sheets.count == 1)
        let updated = try #require(merged.delta.sheets.first)
        #expect(updated.id == originalID)
        #expect(updated.name == "苏清婉")
        #expect(updated.firstPublicTitle == nil)
        #expect(updated.aliases.contains("金发紫瞳占星师"))
        #expect(updated.dossier.presence == .away)
    }

    @Test func characterMergeAutoPromotesRealNamePreservesRicherVisualsAndSyncsStateAnchor() throws {
        let sid = UUID()
        let suiteName = "StoryBuild80.Merge.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var unnamed = StoryCharacterVisualSheet(name: "金发紫瞳占星师", isProtagonist: false, appearanceTokens: "金发紫瞳")
        unnamed.firstPublicTitle = "金发紫瞳占星师"
        unnamed.referenceImagePath = "/tmp/portrait.png"
        unnamed.effectiveTurnIndex = 1

        var named = StoryCharacterVisualSheet(
            name: "苏清婉",
            isProtagonist: false,
            appearanceTokens: "长卷金色长发垂至腰际，眼眸如深邃星海紫瞳，眉心有淡银星印",
            outfitTokens: "深蓝绣银星纹占星长袍"
        )
        named.effectiveTurnIndex = 2

        StoryCharacterVisualStore.save([unnamed, named], sessionID: sid, defaults: defaults)
        var anchor = StoryStateAnchor()
        anchor.effectiveTurnIndex = 2
        anchor.presentCharacters = ["金发紫瞳占星师", "主角"]
        anchor.metCharacters = ["金发紫瞳占星师", "主角"]
        StoryContinuityLedgerStore.saveStateAnchor(anchor, sessionID: sid, defaults: defaults)

        // Merging named card into unnamed card automatically promotes the real name "苏清婉".
        let merged = try StoryCharacterVisualStore.mergePerson(
            sessionID: sid, sourceID: named.id, into: unnamed.id, turn: 3, defaults: defaults
        )
        #expect(merged.id == unnamed.id)
        #expect(merged.name == "苏清婉")
        #expect(merged.firstPublicTitle == nil)
        #expect(merged.aliases.contains("金发紫瞳占星师"))
        #expect(merged.referenceImagePath == "/tmp/portrait.png")
        #expect(merged.appearanceTokens.contains("眉心有淡银星印"))
        #expect(merged.outfitTokens == "深蓝绣银星纹占星长袍")

        let remaining = StoryCharacterVisualStore.load(sessionID: sid, defaults: defaults)
        #expect(remaining.count == 1 && remaining[0].name == "苏清婉")

        let syncedAnchor = StoryContinuityLedgerStore.loadStateAnchor(sessionID: sid, defaults: defaults)
        #expect(syncedAnchor.presentCharacters == ["苏清婉", "主角"])
        #expect(syncedAnchor.metCharacters == ["苏清婉", "主角"])

        // Explicit preferredName overrides default, while dossier-locked target appearance is protected.
        var lockedTarget = StoryCharacterVisualSheet(name: "旧称", isProtagonist: false, appearanceTokens: "锁定短描")
        lockedTarget.dossier.setLocked(true, for: .face)
        let other = StoryCharacterVisualSheet(name: "新名", isProtagonist: false, appearanceTokens: "非常非常非常长的一段新外观描写不应覆盖锁定值")
        var list = [lockedTarget, other]
        let overrideResult = try #require(StoryPeople.merge(sourceID: other.id, into: lockedTarget.id, preferredName: "新名", turn: 4, in: &list))
        #expect(overrideResult.name == "新名" && overrideResult.aliases.contains("旧称"))
        #expect(overrideResult.appearanceTokens == "锁定短描")
    }

    @Test func canonSandboxDeduplicatesTimelineSnippetsAlignsOpeningChapterAndSynergizesPresetBackgroundTag() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let ch1 = "第一章 北境雪原\n" + String(repeating: "北境风雪漫天，旧城灯火微弱。", count: 90)
        let ch2 = "第二章 断崖古道\n" + String(repeating: "断崖之上古钟长鸣，剑客独自前行。", count: 90)
        let ch3 = "第三章 观星高塔\n" + String(repeating: "观星高塔星河垂落，占星师苏清婉推演天机。", count: 90)
        let url = f.root.appendingPathComponent("chapter_align.txt")
        try (Data([0xef, 0xbb, 0xbf]) + Data([ch1, ch2, ch3].joined(separator: "\n").utf8)).write(to: url)
        let book = try await f.install(url).book

        // Opening at Chapter 3 must anchor the horizon window at Chapter 3, never Chapter 1.
        let chapters = try await f.service.storyOpeningChapters(for: book)
        let ch3Choice = try #require(chapters.first { $0.title.contains("观星高塔") })
        let cast = StoryCast(playerName: "顾青", characterName: "执笔者", isPureTavern: false)
        let session = try await f.service.startStory(
            book: book, roleKind: .original, roleName: "顾青", premise: "夜访高塔",
            profile: cast.applying(to: .init()), chapter: ch3Choice
        )
        defer { StoryDivergenceStore.clear(sessionID: session.id) }
        let alignedWindow = try #require(try await f.service.canonHorizonWindow(
            for: session, state: .init(pace: .dynamic, segmentIndex: 0), settings: .init(scope: .guarded)
        ))
        #expect(alignedWindow.chapterTitle.contains("观星高塔"))
        #expect(alignedWindow.currentExcerpt.contains("苏清婉") && !alignedWindow.currentExcerpt.contains("北境雪原"))

        // Deduplication + archived-deceased exclusion + preset <background> synergy.
        let bgPresetJSON = """
        {
          "prompts": [
            { "identifier": "main", "name": "Main", "role": "system", "content": "可在<background></background>中记录场外角色发展。", "enabled": true },
            { "identifier": "chatHistory", "name": "Chat History", "marker": true, "enabled": true }
          ],
          "prompt_order": [{
            "character_id": 100001,
            "order": [
              { "identifier": "main", "enabled": true },
              { "identifier": "chatHistory", "enabled": true }
            ]
          }]
        }
        """
        let bgPreset = try StoryPresetParser.parse(Data(bgPresetJSON.utf8), fallbackName: "BG预设")
        let deconstruction = StoryWorldDeconstructionResult(
            worldGenre: .xianxia, worldSummary: "群峰林立。", powerSystem: "三境体系。",
            ageSuggestions: [], races: [], origins: [],
            canonRoles: ["周衡", "苏清婉", "沈盈"], keepsakes: []
        )
        var archivedDead = StoryCharacterVisualSheet(name: "周衡", isProtagonist: false)
        archivedDead.dossier.life = .deceased
        archivedDead.dossier.isArchived = true

        var profile = StoryDivergenceProfile(
            level: 10,
            alteredCauses: ["唯一改写标记_CAUSE_X"],
            pendingCanonEvents: [.init(chapterTitle: "第四章", summary: "宗门大比", status: .pending)],
            offstageThreads: [.init(actorName: "苏清婉", goal: "观测星象")],
            horizon: StoryCanonHorizonState(pace: .dynamic, segmentIndex: 0, turnsWithoutCanonTouch: 1),
            forbiddenEvents: ["唯一禁演标记_FORBID_Y"]
        )
        profile.agency = .playerOnly
        var tavern = StoryTavernConfiguration()
        tavern.divergenceProfile = profile

        let dupExcerpt = "观星高塔星河垂落，占星师苏清婉推演天机。"
        let uniqueExcerpt = "只有此处才有的远方伏笔_UNIQUE_Z。"
        let draft = try StoryGenerationBuilder.prepare(
            session: session,
            turns: [StoryTurn(id: UUID(), sequence: 1, action: "进塔", narration: "塔内星光摇曳。")],
            preset: bgPreset,
            action: "静坐听风",
            configuration: try model(),
            tavern: tavern,
            bookSnippets: [
                StoryBookSnippet(text: dupExcerpt, spoilerGuard: false),
                StoryBookSnippet(text: uniqueExcerpt, spoilerGuard: false)
            ],
            visualSheets: [archivedDead],
            canonHorizon: alignedWindow,
            canonDeconstruction: deconstruction
        )
        let contents = draft.messages.map(\.content)
        // alteredCauses & forbiddenEvents appear exactly once (inside horizon block, not duplicated in timeline block).
        #expect(contents.filter { $0.contains("唯一改写标记_CAUSE_X") }.count == 1)
        #expect(contents.filter { $0.contains("唯一禁演标记_FORBID_Y") }.count == 1)
        // Non-duplicated timeline items (agency / pending / offstage) still survive.
        #expect(contents.contains { $0.contains("宗门大比") && $0.contains("苏清婉的目标是观测星象") })
        // Duplicate ordinary snippet already in horizon is filtered out, while unique snippet remains.
        let readBlock = try #require(contents.first { $0.hasPrefix("【原著已读参考】") || $0.hasPrefix("【原著全书参考】") })
        #expect(!readBlock.contains(dupExcerpt) && readBlock.contains(uniqueExcerpt))
        // Archived deceased NPC is excluded from map card's unmet canon roles.
        let mapCard = try #require(contents.first { $0.hasPrefix("【原著沙盒坐标卡") })
        #expect(!mapCard.contains("周衡") && mapCard.contains("苏清婉"))
        // Preset <background> tag triggers off-stage synergy guidance.
        let horizonBlock = try #require(contents.first { $0.hasPrefix("【原著沙盒世界风向") })
        #expect(horizonBlock.contains("<background>"))

        // Stage analysis passes knownAlteredCanon into context so repeated runs avoid duplicates.
        let suiteName = "StoryBuild80.KnownAltered.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        StoryDivergenceStore.save(profile, sessionID: session.id, defaults: defaults)
        let turn = try await f.service.writeStoryMessage("夜风拂过高塔。", kind: .assistant, session: session, after: nil)
        let preparedStage = try await StoryBranchAnalysis.prepare(turn: turn, interval: 4, sessionID: session.id, store: f.store, defaults: defaults)
        #expect(preparedStage.input.contains("knownAlteredCanon") && preparedStage.input.contains("唯一改写标记_CAUSE_X"))
    }
}
