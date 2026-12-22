import Foundation
import Testing
@testable import ReaderDomain

struct StoryContinuityAndVisualConsistencyTests {
    @Test func adjacentSystemMessagesMergeWithoutCrossingRoleBoundaries() throws {
        let legacyJSON = Data(#"{"streamEnabled":true,"firstTokenTimeoutSeconds":90,"totalTimeoutSeconds":240}"#.utf8)
        let decoded = try JSONDecoder().decode(StoryModelRuntimeSettings.self, from: legacyJSON)
        #expect(decoded.mergeAdjacentSystemMessages == false)
        #expect(decoded.firstTokenTimeoutSeconds == 90)

        let raw: [StoryModelMessage] = [
            .init(role: "system", content: "系统一"),
            .init(role: "system", content: "系统二"),
            .init(role: "user", content: "用户一"),
            .init(role: "system", content: "系统三"),
            .init(role: "system", content: "系统四"),
            .init(role: "assistant", content: "回复一")
        ]
        let merged = StoryModelMessage.mergeAdjacentSystemMessages(raw)
        #expect(merged.count == 4)
        #expect(merged[0] == .init(role: "system", content: "系统一\n\n系统二"))
        #expect(merged[1] == .init(role: "user", content: "用户一"))
        #expect(merged[2] == .init(role: "system", content: "系统三\n\n系统四"))
        #expect(merged[3] == .init(role: "assistant", content: "回复一"))
    }

    @Test func profileUpdatePreservesCustomOpeningAndReloads() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let session = try await f.service.startStory(book: book, roleKind: .canon, roleName: "林舟", premise: "初入青云")
        _ = try await f.service.updateStoryOpening(sessionID: session.id, customOpening: "雨夜灯火未熄。")

        let updatedProfile = StoryCharacterProfile(
            identity: "外门执事",
            personality: "沉稳克制",
            background: "出自青云山",
            entryHook: "暗中相助",
            worldGenre: "修仙玄幻",
            traits: ["境界": "筑基初期", "性别与年龄": "男 · 二十四岁"]
        )
        let updated = try await f.service.updateStoryProfile(sessionID: session.id, profile: updatedProfile)
        #expect(updated.customOpening == "雨夜灯火未熄。")
        #expect(updated.profile == updatedProfile)

        let reopenedStore = try LibraryStore(root: f.managed)
        let reopened = try await reopenedStore.storySessions().first { $0.id == session.id }
        #expect(reopened?.customOpening == "雨夜灯火未熄。")
        #expect(reopened?.profile?.traits["境界"] == "筑基初期")
    }

    @Test func continuityLedgerInjectsAntiContradictionGuardInPresetAndDefaultModes() throws {
        let suite = "StoryContinuityLedgerTest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let sid = UUID()
        let fact = StoryContinuityFact(
            kind: .characterBelief,
            subject: "陆师兄",
            detail: "已猜到是林舟暗中出手相助，并非自身内伤",
            turnSequence: 3,
            locked: true
        )
        StoryContinuityLedgerStore.upsert(fact, sessionID: sid, defaults: defaults)
        let loaded = StoryContinuityLedgerStore.load(sessionID: sid, defaults: defaults)
        #expect(loaded.count == 1)
        let block = StoryContinuityLedgerStore.buildPromptBlock(facts: loaded)
        #expect(block.contains("严禁推翻或吃书"))
        #expect(block.contains("陆师兄"))
        #expect(block.contains("并非自身内伤"))

        let session = StorySession(
            id: sid, bookID: "b", versionID: "v", bookTitle: "青云志", roleKind: .canon,
            roleName: "林舟", premise: "慎言", opening: "雨夜钟响。", presetID: nil, createdAt: Date()
        )
        var config = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!, model: "m")
        config.runtime.mergeAdjacentSystemMessages = true
        let draft = try StoryGenerationBuilder.prepare(
            session: session, turns: [], preset: nil, action: "上前查看",
            configuration: config, continuityFacts: loaded
        )
        let allContent = draft.messages.map(\.content).joined(separator: "\n")
        #expect(allContent.contains("已猜到是林舟暗中出手相助"))
    }

    @Test func branchAnalysisParsesFencedJSONAndMergesContinuityFacts() async throws {
        let suite = "StoryBranchAnalysisContinuityTest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let session = try await f.service.startStory(book: book, roleKind: .canon, roleName: "林舟", premise: "初入")
        let config = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!, model: "summary-m")
        let draft = try await f.service.prepareStoryGeneration(session: session, expectedCount: 0, action: "暗中递去丹药", configuration: config)
        let turn = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "陆师兄接过丹药，眼神微动，已猜出是你暗中相助。" }

        let fencedReply = """
        <thinking>梳理本段因果</thinking>
        ```json
        {
          "summary": "林舟暗中相助，陆师兄已经察觉真相。",
          "entries": [{"content": "陆师兄知晓林舟暗中出手", "keywords": ["陆师兄", "相助"]}],
          "continuityFacts": [
            {"kind": "characterBelief", "subject": "陆师兄", "detail": "已猜到是林舟暗中出手相助，并非自身内伤"}
          ]
        }
        ```
        """
        let summaryDraft = try await StoryBranchAnalysis.run(
            turn: turn, interval: 5, sessionID: session.id, store: f.service.store,
            customPromptTemplate: nil, configuration: config, defaults: defaults
        ) { _, _ in fencedReply }
        #expect(summaryDraft?.text == "林舟暗中相助，陆师兄已经察觉真相。")
        let ledger = StoryContinuityLedgerStore.load(sessionID: session.id, defaults: defaults)
        #expect(ledger.count == 1)
        #expect(ledger[0].kind == .characterBelief)
        #expect(ledger[0].subject == "陆师兄")
    }

    @Test func actionTemplatesAppendWithoutOverwritingAndPersistFavorites() {
        let suite = "StoryActionTemplateTest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let fav = StoryActionTemplate(title: "细查周边", text: "（仔细查看周围脚印）")
        StoryActionTemplateStore.saveFavorite(fav, defaults: defaults)
        #expect(StoryActionTemplateStore.favorites(defaults: defaults).count == 1)
        #expect(StoryActionTemplateStore.allTemplates(defaults: defaults).first?.title == "细查周边")

        let appended = StoryActionTemplateStore.insert("（压低声音追问）", into: "我走上前去", mode: .append)
        #expect(appended == "我走上前去\n（压低声音追问）")
        let noDup = StoryActionTemplateStore.insert("（压低声音追问）", into: appended, mode: .append)
        #expect(noDup == appended)
        let replaced = StoryActionTemplateStore.insert("直接替换", into: appended, mode: .replace)
        #expect(replaced == "直接替换")

        StoryActionTemplateStore.deleteFavorite(id: fav.id, defaults: defaults)
        #expect(StoryActionTemplateStore.favorites(defaults: defaults).isEmpty)
    }

    @Test func visualSheetsKeepProtagonistAndSideCharacterDesignsWithWeapons() {
        let suite = "StoryVisualSheetTest.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let sid = UUID()
        let hero = StoryCharacterVisualSheet(
            name: "陆沉", aliases: ["Lu Chen"], isProtagonist: true,
            appearanceTokens: "young man, dark eyes, tied black hair",
            outfitTokens: "humble cyan Daoist robe",
            weaponAndPropsTokens: "bamboo green flying sword, small green bottle at waist"
        )
        let ally = StoryCharacterVisualSheet(
            name: "苏清婉", aliases: ["Su Qingwan"], isProtagonist: false,
            appearanceTokens: "elegant woman, long black hair",
            outfitTokens: "white silk gown",
            weaponAndPropsTokens: "crimson phoenix hairpin, vermilion ring"
        )
        let absent = StoryCharacterVisualSheet(
            name: "墨居仁", aliases: [], isProtagonist: false,
            appearanceTokens: "gaunt old man", outfitTokens: "dark robe", weaponAndPropsTokens: "iron staff"
        )
        StoryCharacterVisualStore.upsert(hero, sessionID: sid, defaults: defaults)
        StoryCharacterVisualStore.upsert(ally, sessionID: sid, defaults: defaults)
        StoryCharacterVisualStore.upsert(absent, sessionID: sid, defaults: defaults)

        let sheets = StoryCharacterVisualStore.load(sessionID: sid, defaults: defaults)
        let applied = StoryCharacterVisualStore.applyConsistency(
            to: "Lu Chen and 苏清婉 standing on a misty cliff",
            sheets: sheets
        )
        #expect(applied.appliedNames == ["陆沉", "苏清婉"])
        #expect(applied.prompt.contains("bamboo green flying sword"))
        #expect(applied.prompt.contains("vermilion ring"))
        #expect(!applied.prompt.contains("iron staff"))

        let withStyle = StoryImageStylePreset.composePrompt(base: applied.prompt, style: StoryImageStylePreset.builtInPresets[3])
        #expect(withStyle.contains("Chinese guofeng"))
        #expect(withStyle.contains("bamboo green flying sword"))

        let guidance = StoryCharacterVisualStore.buildPromptGuidance(for: sheets)
        #expect(guidance.contains("陆沉") && guidance.contains("苏清婉") && guidance.contains("武器"))
    }

    @Test func worldVisualAnchorAdaptsChineseXianxiaAndPreventsWesternDrift() throws {
        let suite = "StoryWorldVisualAnchor.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let resolved = StoryWorldGenre.resolve(
            profileGenre: "中式修仙",
            bookTitle: "山居修真录",
            excerpt: "他取出几枚灵石与丹药，御剑飞向灵山洞府。"
        )
        #expect(resolved == .xianxia)

        let inferred = StoryWorldGenre.resolve(
            profileGenre: nil,
            bookTitle: "青云剑修传",
            excerpt: "宗门长老拂袖取出法宝，令炼气弟子赴洞府闭关。"
        )
        #expect(inferred == .xianxia)

        let anchored = StoryWorldVisualStore.applyWorldAnchor(
            to: "a young cultivator standing beneath pine trees",
            genre: inferred
        )
        #expect(anchored.appliedLabel == "修仙玄幻")
        #expect(anchored.prompt.contains("Chinese xianxia"))
        #expect(anchored.prompt.contains("East Asian Chinese facial features"))
        #expect(anchored.prompt.contains("avoid Western medieval fantasy"))

        let sid = UUID()
        StoryWorldVisualStore.save(
            StoryWorldVisualProfile(enabled: true, genreOverride: .wuxiaHistorical, customWorldTokens: "Song dynasty ink courtyard"),
            sessionID: sid,
            defaults: defaults
        )
        let loaded = StoryWorldVisualStore.load(sessionID: sid, defaults: defaults)
        let overridden = StoryWorldVisualStore.applyWorldAnchor(to: "lone swordsman in rain", genre: .xianxia, profile: loaded)
        #expect(overridden.appliedLabel == "古代武侠")
        #expect(overridden.prompt.contains("Song dynasty ink courtyard"))

        let disabled = StoryWorldVisualStore.applyWorldAnchor(
            to: "lone swordsman in rain",
            genre: .xianxia,
            profile: StoryWorldVisualProfile(enabled: false)
        )
        #expect(disabled.appliedLabel == nil && disabled.prompt == "lone swordsman in rain")

        let painterly = StoryImageStylePreset.builtInPresets.first { $0.id == "painterly-fantasy" }
        #expect(painterly != nil)
        #expect(!(painterly?.promptTokens.lowercased().contains("fantasy") ?? true))

        let xianxiaSession = StorySession(
            id: sid, bookID: "b1", versionID: "v1", bookTitle: "青云剑修传",
            roleKind: .original, roleName: "林青", premise: "宗门外门弟子",
            opening: "灵气氤氲的山门前，飞剑划过云海。", presetID: nil, createdAt: Date()
        )
        let config = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!, model: "m")
        let draft = try StoryGenerationBuilder.prepare(
            session: xianxiaSession, turns: [], preset: nil, action: "步入药园",
            configuration: config, worldVisualProfile: StoryWorldVisualProfile(enabled: true)
        )
        let fullPrompt = draft.messages.map { $0.content }.joined(separator: "\n")
        #expect(fullPrompt.contains("插画世界观与文化审美锚点"))
        #expect(fullPrompt.contains("东亚/中式面孔"))
    }

    @Test func layeredVisualConsistencyKeepsCoreIdentityWhileAdaptingOutfitAndWeaponToPlot() async throws {
        let suite = "StoryLayeredVisual.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let sid = UUID()
        let hero = StoryCharacterVisualSheet(
            name: "陆沉", aliases: ["Lu Chen"], isProtagonist: true,
            appearanceTokens: "East Asian young man, calm dark eyes, tied black hair",
            outfitTokens: "humble cyan Daoist robe",
            weaponAndPropsTokens: "bamboo green flying sword",
            allowSceneOutfitOverride: true,
            weaponCarryMode: .contextual
        )
        let ally = StoryCharacterVisualSheet(
            name: "云霓", aliases: ["Zi Ling"], isProtagonist: false,
            appearanceTokens: "East Asian woman, violet-tinted long black hair, delicate mole under eye",
            outfitTokens: "lavender silk Hanfu",
            weaponAndPropsTokens: "jade lotus pendant at waist",
            allowSceneOutfitOverride: true,
            weaponCarryMode: .always
        )
        StoryCharacterVisualStore.upsert(hero, sessionID: sid, defaults: defaults)
        StoryCharacterVisualStore.upsert(ally, sessionID: sid, defaults: defaults)
        let sheets = StoryCharacterVisualStore.load(sessionID: sid, defaults: defaults)

        // 1) Plot disguise / outfit change: keeps recognizable face, yields old cyan robe.
        let disguised = StoryCharacterVisualStore.applyConsistencyDetailed(
            to: "Lu Chen wearing tattered black cloak in a moonlit bamboo alley",
            sheets: sheets
        )
        #expect(disguised.appliedNames == ["陆沉"])
        #expect(disguised.sceneAdaptedNames == ["陆沉"])
        #expect(disguised.prompt.contains("calm dark eyes, tied black hair"))
        #expect(!disguised.prompt.contains("humble cyan Daoist robe"))

        // 2) Unarmed casual scene: yields sword for contextual hero, keeps always-worn pendant for ally.
        let teaScene = StoryCharacterVisualStore.applyConsistencyDetailed(
            to: "Lu Chen and 云霓 drinking tea quietly at a wooden pavilion",
            sheets: sheets
        )
        #expect(teaScene.appliedNames == ["陆沉", "云霓"])
        #expect(teaScene.sceneAdaptedNames == ["陆沉"])
        #expect(!teaScene.prompt.contains("bamboo green flying sword"))
        #expect(teaScene.prompt.contains("jade lotus pendant at waist"))

        // 3) Switching weapon in scene: yields old sword when holding a jade flute.
        let switchedWeapon = StoryCharacterVisualStore.applyConsistencyDetailed(
            to: "Lu Chen holding a jade flute on a misty bridge",
            sheets: sheets
        )
        #expect(switchedWeapon.sceneAdaptedNames == ["陆沉"])
        #expect(!switchedWeapon.prompt.contains("bamboo green flying sword"))
        #expect(switchedWeapon.prompt.contains("calm dark eyes, tied black hair"))

        // 4) Plot-driven persistent visual evolution via StoryBranchAnalysis updates outfit/weapon while preserving core face, and registers new side character.
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let session = try await f.service.startStory(book: book, roleKind: .original, roleName: "陆沉", premise: "散修")
        StoryCharacterVisualStore.upsert(hero, sessionID: session.id, defaults: defaults)
        let config = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!, model: "summary-m")
        let draft = try await f.service.prepareStoryGeneration(session: session, expectedCount: 0, action: "更换秘境所得袍服与新法宝", configuration: config)
        let turn = try await f.service.runConfirmedStoryGeneration(draft) { _, _ in "陆沉换上墨紫玄纹道袍，改以玄铁重尺御敌；一旁的霜华首次现出银发狐眸真容。" }
        let analysisReply = """
        ```json
        {
          "summary": "陆沉在秘境中换穿新袍并更换法宝，霜华显露真容。",
          "entries": [],
          "continuityFacts": [],
          "visualUpdates": [
            {"name":"陆沉","outfit":"dark purple embroidered Daoist robe","weapon":"black iron spirit ruler","changeReason":"秘境中更换常驻道袍与新法宝"},
            {"name":"霜华","aliases":["Shuang Hua"],"isProtagonist":false,"appearance":"East Asian woman, silver hair, amber fox-like eyes","outfit":"moon-white silk Hanfu","weapon":"silver crescent bell","changeReason":"首次显露真容"}
          ]
        }
        ```
        """
        _ = try await StoryBranchAnalysis.run(
            turn: turn, interval: 5, sessionID: session.id, store: f.service.store,
            customPromptTemplate: nil, configuration: config, defaults: defaults
        ) { _, _ in analysisReply }
        let evolved = StoryCharacterVisualStore.load(sessionID: session.id, defaults: defaults)
        let updatedHero = try #require(evolved.first { $0.name == "陆沉" })
        #expect(updatedHero.appearanceTokens.contains("calm dark eyes, tied black hair"))
        #expect(updatedHero.outfitTokens == "dark purple embroidered Daoist robe")
        #expect(updatedHero.weaponAndPropsTokens == "black iron spirit ruler")
        #expect(updatedHero.lastChangeNote.contains("第1幕"))

        let newAlly = try #require(evolved.first { $0.name == "霜华" })
        #expect(!newAlly.isProtagonist)
        #expect(newAlly.appearanceTokens.contains("silver hair"))
        #expect(newAlly.weaponAndPropsTokens == "silver crescent bell")
    }
}

extension StoryContinuityAndVisualConsistencyTests {
    @Test func sceneTransitionsRespectManualFieldsAndForkCutoff() {
        typealias Store = StoryContinuityLedgerStore
        let suite = UUID().uuidString, id = UUID(), fork = UUID()
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let delta = StoryContinuityLedgerDelta(currentLocation: "山门", presentCharacters: ["阿青", "阿青"], keyItems: ["茶杯", "令牌"])
        let first = Store.mergeDetailed(sessionID: id, delta: delta, effectiveTurnIndex: 1, defaults: defaults)
        #expect(first.transitionSignal.newlyVisitedLocation == "山门")
        #expect(first.transitionSignal.newlyMetCharacters == ["阿青"])
        #expect(first.stateAnchor.keyItems == ["令牌"])
        let repeatVisit = Store.mergeDetailed(sessionID: id, delta: delta, effectiveTurnIndex: 2, defaults: defaults)
        #expect(!repeatVisit.transitionSignal.hasTransition)
        Store.applyManualStateAnchorEdit(sessionID: id, effectiveTurnIndex: 3, currentLocation: "密室", defaults: defaults)
        let latest = Store.mergeDetailed(sessionID: id, delta: .init(currentLocation: "客栈", presentCharacters: []), effectiveTurnIndex: 4, defaults: defaults)
        #expect(latest.stateAnchor.currentLocation == "密室")
        #expect(latest.stateAnchor.presentCharacters.isEmpty)
        #expect(latest.stateAnchor.manuallyEditedFields == ["currentLocation"])
        Store.clone(from: id, to: fork, maxTurnIndex: 2, defaults: defaults)
        #expect(Store.loadStateAnchor(sessionID: fork, defaults: defaults) == first.stateAnchor)
        Store.applyManualStateAnchorEdit(sessionID: fork, effectiveTurnIndex: 3, currentTime: "黎明", defaults: defaults)
        #expect(Store.loadStateAnchor(sessionID: id, defaults: defaults).currentTime.isEmpty)
    }

    @Test func protectedFactsRejectRewritesAndForksRecoverPriorRevisions() throws {
        typealias Store = StoryContinuityLedgerStore
        let suite = UUID().uuidString, id = UUID(), fork = UUID()
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let locked = StoryContinuityFact(kind: .characterBelief, subject: "门卫", detail: "知道密道存在")
        let lost = StoryContinuityFact(kind: .establishedFact, subject: "古镜", detail: "已毁", locked: false)
        let mood = StoryContinuityFact(kind: .relationshipShift, subject: "小青", detail: "戒备", locked: false)
        let original = Store.merge(sessionID: id, delta: .init(facts: [locked, lost, mood]), effectiveTurnIndex: 1, defaults: defaults)
        var a = locked, b = lost, c = mood
        a.detail = "从未听说密道"; b.detail = "完好无损"; c.detail = "信任"
        let report = Store.mergeDetailed(sessionID: id, delta: .init(facts: [a, b, c]), effectiveTurnIndex: 4, defaults: defaults)
        #expect(report.contradictions.map(\.subject) == [a.subject, b.subject])
        #expect(Store.lastContradictions(sessionID: id, defaults: defaults) == report.contradictions)
        #expect(report.facts.map(\.detail) == [locked.detail, lost.detail, c.detail])
        Store.clone(from: id, to: fork, maxTurnIndex: 3, defaults: defaults)
        #expect(Store.load(sessionID: fork, defaults: defaults) == original)
        #expect(try JSONDecoder().decode(StoryContinuityLedgerDelta.self, from: Data("{}".utf8)).effectiveTurnIndex == 0)
    }

    @Test func favorabilityRequiresEventAndCoexistsWithTavernAndPortraitBinding() throws {
        typealias Store = StoryCharacterVisualStore
        let suite = UUID().uuidString, id = UUID(), fork = UUID()
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let initial = Store.mergeDetailed(sessionID: id, updates: [.init(name: "青", aliases: ["Qing"], favorabilityTier: .friendly, favorabilityImpression: "健谈", favorabilityReason: "好")], effectiveTurnIndex: 1, defaults: defaults)
        let old = try #require(initial.sheets.first)
        #expect(Store.load(sessionID: id, defaults: defaults) == [old])
        #expect(old.portrait.firstRequest == .pending && old.portrait.pendingSessionID == id)
        #expect(old.favorabilityTier == .stranger && old.favorabilityImpression == "健谈" && initial.shifts.isEmpty)
        let shifted = Store.mergeDetailed(sessionID: id, updates: [
            .init(name: "Qing", favorabilityTier: .friendly, favorabilityReason: "归还遗失的令牌"),
            .init(name: "青", favorabilityTier: .trusted, favorabilityImpression: "可靠", favorabilityReason: "守住山门一夜")
        ], effectiveTurnIndex: 2, defaults: defaults)
        #expect(shifted.shifts.map(\.currentTier) == [.friendly])
        #expect(Store.lastFavorabilityShifts(sessionID: id, defaults: defaults) == shifted.shifts)
        #expect(shifted.sheets.first?.favorabilityImpression == "可靠")
        let dir = try EPUBTestSupport.makeWorkspace(prefix: "YueJing-identity-")
        defer { try? FileManager.default.removeItem(at: dir) }
        let photo = dir.appendingPathComponent("portrait.png")
        try EPUBTestSupport.pngData().write(to: photo)
        let bound = Store.bindReferenceImage(sessionID: id, characterID: old.id, name: old.name, referenceImagePath: photo.path, effectiveTurnIndex: 3, defaults: defaults)
        let context = Store.resolveSceneVisualContext(for: "Qing in the garden", sheets: [bound])
        #expect(context.referenceImagePaths == [photo.path] && context.matchedSheets == [bound])
        #expect(bound.portraitReferencePath == photo.path)
        let friend = StoryCharacterVisualSheet(name: "莲", favorabilityTier: .trusted)
        let prompt = try #require(Store.buildFavorabilityPromptBlock(sheets: [bound, friend], presentCharacters: ["Qing", "莲"], tavernVariables: ["Qing.好感度": "5"]))
        #expect(prompt.contains("莲") && !prompt.contains("青"))
        Store.clone(from: id, to: fork, maxTurnIndex: 1, defaults: defaults)
        // Keep the exact first-turn card, but never authorize the new branch
        // to send a portrait request on behalf of the original branch.
        var forked = old
        forked.portrait.firstRequest = .restored
        forked.portrait.pendingSessionID = nil
        #expect(Store.load(sessionID: fork, defaults: defaults) == [forked])
    }

    @Test func portraitRetriesRejectedReferenceAndBindsSavedBytes() async throws {
        actor Attempts {
            var attachments: [[String]] = []
            func record(_ refs: [String]) { attachments.append(refs) }
        }
        let suite = UUID().uuidString, id = UUID(), attempts = Attempts()
        let defaults = UserDefaults(suiteName: suite)!
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: dir) }
        let reference = dir.appendingPathComponent("old.png"), bytes = try EPUBTestSupport.pngData(width: 2, height: 2)
        let returned = try EPUBTestSupport.pngData(width: 3, height: 4)
        let response = try JSONSerialization.data(withJSONObject: ["data": [["b64_json": returned.base64EncodedString()]]])
        try bytes.write(to: reference)
        let sheet = StoryCharacterVisualSheet(name: "青", appearanceAnchor: "silver hair", referenceImagePath: reference.path)
        let config = StoryImageModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/images/generations")!, model: "fixture")
        for size in ["", "512x512", "1024x1024"] {
            var variant = config; variant.size = size
            #expect(StoryImageGenerator.portraitConfiguration(for: variant).size == "768x1024")
        }
        var vertical = config; vertical.size = "900x1200"
        #expect(StoryImageGenerator.portraitConfiguration(for: vertical) == vertical)
        actor Sizes {
            var seen: [String] = []
            func add(_ size: String) { seen.append(size) }
        }
        let fallback = Sizes()
        _ = try await StoryImageGenerator.generateCharacterPortrait(
            for: .init(name: "Test"), stylePrompt: "ink", configuration: config, sessionID: UUID(),
            effectiveTurnIndex: 0, directory: dir, defaults: defaults, allowSizeFallback: true,
            fetch: { request in
                #expect(request.httpMethod == "POST" && request.url == config.endpoint)
                #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                let data = try #require(request.httpBody)
                let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
                let size = try #require(body["size"] as? String)
                await fallback.add(size)
                if size == "768x1024" { throw StoryModelTransportError.http(400) }
                return response
            }
        )
        #expect(await fallback.seen == ["768x1024", "1024x1024"])
        let denied = Sizes()
        do {
            _ = try await StoryImageGenerator.generateCharacterPortrait(
                for: .init(name: "Denied"), stylePrompt: "ink", configuration: config, sessionID: UUID(),
                effectiveTurnIndex: 0, directory: dir, defaults: defaults,
                fetch: { request in
                    #expect(request.httpMethod == "POST" && request.url == config.endpoint)
                    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                    await denied.add("call")
                    throw StoryModelTransportError.http(403)
                }
            )
            Issue.record("Unexpected success for denied portrait")
        } catch StoryModelTransportError.http(403) { }
        #expect(await denied.seen == ["call"])
        let expectedEditsURL = try #require(URL(string: config.endpoint.absoluteString.replacingOccurrences(of: "/images/generations", with: "/images/edits")))
        let result = try await StoryImageGenerator.generateCharacterPortrait(
            for: sheet, stylePrompt: "ink", configuration: config, sessionID: id, effectiveTurnIndex: 5,
            directory: dir, defaults: defaults, method: .retainIdentity, allowTextFallback: true,
            fetch: { request in
                #expect(request.httpMethod == "POST")
                #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
                if request.url == expectedEditsURL {
                    let parsed = try StoryMultipartRequestParser.parse(request)
                    #expect(parsed.fields["size"] == "768x1024")
                    #expect(parsed.fields["prompt"]?.contains("silver hair") == true)
                    let refs = parsed.images.map { "data:image/png;base64," + $0.base64EncodedString() }
                    await attempts.record(refs)
                    throw StoryModelTransportError.http(422)
                }
                #expect(request.url == config.endpoint)
                let data = try #require(request.httpBody)
                let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
                let refs = json["reference_images"] as? [String] ?? []
                #expect(json["size"] as? String == "768x1024")
                await attempts.record(refs)
                #expect((json["prompt"] as? String)?.contains("silver hair") == true)
                return response
            }
        )
        let attachments = await attempts.attachments
        #expect(attachments == [["data:image/png;base64," + bytes.base64EncodedString()], []])
        #expect(result.imageData == returned)
        let receipt = try #require(result.updatedSheet.portrait.accepted?.referenceReceipt)
        #expect(receipt.requested == 1 && receipt.sent == 1 && !receipt.accepted && receipt.rejectedStatus == 422)
        #expect(StoryImageGenerator.loadReferenceImageData(from: [result.savedPath, reference.path]) == [result.imageData, bytes])
        #expect(result.updatedSheet.referenceImagePath == result.savedPath && result.updatedSheet.effectiveTurnIndex == 5)
        #expect(StoryCharacterVisualStore.load(sessionID: id, defaults: defaults) == [result.updatedSheet])
    }
}
