import Foundation
import Testing
@testable import ReaderDomain

struct StoryCharacterBuildAndDeconstructionTests {
    @Test func difficultyBudgetsAndLedgerTrackPickedKeepsakesAndTraits() {
        #expect(StoryCharacterDifficulty.hard.pointBudget == 24 && StoryCharacterDifficulty.hard.defaultAttributes.totalAllocated == 18)
        #expect(StoryCharacterDifficulty.normal.pointBudget == 36 && StoryCharacterDifficulty.normal.defaultAttributes.totalAllocated == 30)
        #expect(StoryCharacterDifficulty.breeze.pointBudget == 52 && StoryCharacterDifficulty.breeze.defaultAttributes.totalAllocated == 33)
        #expect(StoryCharacterDifficulty.unlimited.pointBudget == nil)

        let flaw = StoryCharacterTraitCatalog.all.first { $0.tier == .flaw && $0.bonusPoints == 3 }!
        let fine = StoryCharacterTraitCatalog.all.first { $0.tier == .fine && $0.cost == 4 }!
        let keepsake = StoryCharacterKeepsake.builtInCatalog.first { $0.cost == 4 }!

        let base = StoryCharacterBuildLedger.compute(
            difficulty: .normal,
            attributes: .balanced,
            pickedTraits: [flaw, fine],
            pickedKeepsakes: [keepsake]
        )
        // 36 + 3 - 30 - 4 - 4 = 1
        #expect(base.remainingPoints == 1 && base.negativeBonus == 3)
        #expect(!StoryCharacterBuildLedger.canRemovePickedTrait(flaw, ledger: base))

        let refunded = StoryCharacterBuildLedger.compute(
            difficulty: .normal,
            attributes: .balanced,
            pickedTraits: [flaw, fine],
            pickedKeepsakes: []
        )
        #expect(refunded.remainingPoints == 5)
        #expect(StoryCharacterBuildLedger.canRemovePickedTrait(flaw, ledger: refunded))
        #expect(StoryCharacterBuildLedger.canAddPickedKeepsake(keepsake, currentPicked: [], currentRolled: [], ledger: refunded))

        func key(_ id: String, _ version: String = "v1") -> StoryCreationDraft.BookKey {
            .init(LibraryBook(id: id, title: "同名书", encodingRaw: "utf8", versionID: version,
                              byteCount: 5, utf16Count: 5, addedAt: 1))
        }
        var draft = StoryCreationDraft()
        draft.selectBook(key("a"))
        draft.world.race = "灵族"
        draft.world.origin = "山城"
        draft.world.build.attributes = StoryCharacterDifficulty.hard.defaultAttributes
        draft.world.build.rolledTraits = [fine]
        draft.world.build.rolledKeepsakes = [keepsake]
        draft.world.build.rollTicketsSpent = 6
        draft.world.build.misfortuneCompensation = 1
        draft.world.build.realm = .init(id: "a", name: "学徒", cost: 3, summary: "", promptRule: "")
        draft.world.build.replaceOpening("甲序幕", dossier: "甲小传")
        let paid = draft.world.build.ledger
        draft.world.selectDifficulty(.normal)
        #expect(draft.world.build.ledger == paid && draft.world.build.attributes.totalAllocated == 18)
        draft.world.selectDifficulty(.unlimited)
        #expect(draft.world.build.rolledTraits.isEmpty && draft.world.build.dossier == nil)
        draft.world.build.rolledTraits = [flaw]
        draft.world.selectDifficulty(.normal)
        #expect(draft.world.build.ledger == paid && draft.world.build.rolledTraits == [fine])
        draft.selectBook(key("b"))
        #expect(draft.world.origin.isEmpty && draft.world.race.isEmpty && draft.world.build.realm == nil)
        #expect(draft.world.build.rolledKeepsakes.isEmpty && draft.world.build.ledger.rollTicketsSpent == 0)
        #expect(draft.world.build.opening.isEmpty && draft.world.build.dossier == nil)
        draft.world.build.replaceOpening("乙手写")
        draft.selectBook(key("a", "v2"))
        #expect(draft.world.build.opening.isEmpty)
        draft.selectBook(key("a"))
        #expect(draft.world.build.opening == "甲序幕" && draft.world.build.dossier == "甲小传")
        #expect(draft.world.build.ledger == paid && draft.world.build.rolledKeepsakes == [keepsake])
        draft.world.build.replaceOpening("本地序幕")
        #expect(draft.world.build.dossier == nil)
        draft.selectBook(nil)
        draft.selectBook(key("b"))
        #expect(draft.world.build.opening == "乙手写")
    }

    @Test func blindBoxRollChargesNonRefundableTicketsAndCapsNegativeFlaws() {
        var ledger = StoryCharacterBuildLedger.compute(
            difficulty: .normal,
            attributes: .balanced,
            pickedTraits: [],
            pickedKeepsakes: []
        )
        #expect(ledger.remainingPoints == 6)

        let flaws = StoryCharacterTraitCatalog.all.filter { $0.tier == .flaw }
        let perk = StoryCharacterTraitCatalog.all.first { $0.tier == .common }!
        let offer = StoryBuildRollEngine.rollTraits(excluding: [], negativeCount: 0, ledger: ledger, catalog: [perk])!
        #expect(offer.candidates == [perk] && offer.chargedTickets == 3)
        #expect(StoryBuildRollEngine.rollTraits(excluding: [perk.id], negativeCount: 0, ledger: ledger, catalog: [perk]) == nil)
        let fullFlawOffer = StoryBuildRollEngine.rollTraits(excluding: [], negativeCount: 2, ledger: ledger)!
        #expect(fullFlawOffer.candidates.count == 1 && fullFlawOffer.candidates[0].tier != .flaw)
        let keepsakeOffer = StoryBuildRollEngine.rollKeepsakes(excluding: [], ledger: ledger)!
        #expect(keepsakeOffer.candidates.count == 1 && keepsakeOffer.chargedTickets == 3)
        let accept1 = StoryBuildRollEngine.acceptRolledTrait(flaws[0], difficulty: .normal, negativeCount: 0, chargedTickets: offer.chargedTickets)
        #expect(accept1.accepted && accept1.ticketRefund == 3 && accept1.misfortuneBonus == 1)
        let accept3 = StoryBuildRollEngine.acceptRolledTrait(flaws[2], difficulty: .normal, negativeCount: 2, chargedTickets: 3)
        #expect(!accept3.accepted && accept3.ticketRefund == 0 && accept3.misfortuneBonus == 0)
        ledger = .compute(difficulty: .normal, attributes: .balanced, pickedTraits: [], pickedKeepsakes: [], rollTicketsSpent: offer.chargedTickets + keepsakeOffer.chargedTickets)
        #expect(ledger.remainingPoints == 0)
        #expect(StoryBuildRollEngine.rollKeepsakes(excluding: [], ledger: ledger) == nil)
    }

    @Test func traitCatalogMeetsMinimumCountAndHasUniqueValidEntries() {
        let all = StoryCharacterTraitCatalog.all
        #expect(all.count >= 110)
        let items = StoryCharacterKeepsake.builtInCatalog
        #expect(items.count >= 30 && Set(items.map(\.id)).count == items.count)
        for item in items {
            let costs = item.tier == .common ? 1...2 : (item.tier == .treasured ? 3...4 : 5...7)
            #expect(costs.contains(item.cost) && !item.name.isEmpty && !item.description.isEmpty && !item.promptRule.isEmpty)
        }
        #expect(Set(all.map(\.id)).count == all.count)
        for trait in all {
            #expect(!trait.name.isEmpty && !trait.category.isEmpty && !trait.summary.isEmpty && !trait.promptRule.isEmpty)
            switch trait.tier {
            case .flaw: #expect((-3...(-2)).contains(trait.cost) && trait.bonusPoints >= 2)
            case .common: #expect((1...2).contains(trait.cost))
            case .fine: #expect((3...4).contains(trait.cost))
            case .rare: #expect((5...6).contains(trait.cost))
            case .legendary: #expect((8...9).contains(trait.cost))
            }
        }
    }

    @Test func personalityCompassCompanionAndAntiCheatAnchorText() async throws {
        var compass = StoryPersonalityCompass(biasTargetNote: "护短师妹", signatureCatchphrase: "先看看再说")
        compass[.socialBias] = .init(enabled: true, value: 2)
        compass[.speechTone] = .init(enabled: true, value: -1)
        compass[.romanceStance] = .init(enabled: false, value: 2)
        #expect(compass.anchorLines.contains("偏心双标（极强）") && compass.anchorLines.contains("端方雅正（偏重）"))
        #expect(!compass.anchorLines.contains(where: { $0.contains("风流多情") }))

        let flaw = StoryCharacterTraitCatalog.all.first { $0.tier == .flaw }!
        let perk = StoryCharacterTraitCatalog.all.first { $0.tier == .rare }!
        let keepsake = StoryCharacterKeepsake.builtInCatalog[0]
        let companion = StoryOpeningCompanion(enabled: true, name: "阿青", gender: "女", age: "十七", race: "人族", appearance: "青衫短剑", personality: "机敏", relationshipToPlayer: "师妹")

        let profile = StoryCharacterProfile(
            gender: "男",
            age: "二十",
            attributes: StoryCharacterAttributes.balanced.adjusted(.martial, by: -3).adjusted(.wit, by: 3),
            race: "人族",
            origin: "边城散修",
            appearanceNote: "眉目清隽",
            initialRelationship: "与师妹同行",
            difficulty: .normal,
            pickedTraits: [flaw, perk],
            pickedKeepsakes: [keepsake],
            personalityCompass: compass,
            companion: companion
        )
        let text = profile.formattedAnchorText
        for marker in ["种族：人族", "出身：边城散修", "外貌与仪态：眉目清隽", "性情罗盘：", "已定特质：", "负向短板：", "开局随身物：", "开局同行搭子：", "【设定防口胡约束】"] {
            #expect(text.contains(marker))
        }

        let decodedLegacy = try JSONDecoder().decode(StoryCharacterProfile.self, from: Data(#"{"identity":"游侠"}"#.utf8))
        #expect(decodedLegacy.race.isEmpty && decodedLegacy.pickedTraits.isEmpty && decodedLegacy.companion == nil)

        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let session = try await f.service.startStory(book: book, roleKind: .original, roleName: "林", premise: "同行", profile: profile)
        let sheets = StoryCharacterVisualStore.load(sessionID: session.id)
        #expect(sheets.contains { !$0.isProtagonist && $0.name == "阿青" && $0.appearanceTokens == "青衫短剑" })
    }

    @Test func threeLayerDeconstructionContextAndResultParseJSON() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let ctx = try await f.service.storyWorldDeconstructionContext(for: book)
        #expect(ctx.bookTitle == book.title && !ctx.openingProse.isEmpty)

        let config = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!, model: "local")
        let draft = try StoryWorldDeconstructor.prepareDraft(context: ctx, configuration: config)
        let result = try await StoryWorldDeconstructor.deconstruct(draft) { _, _ in
            """
            <thinking>分析开篇</thinking>
            ```json
            {"worldGenre":"xianxia","worldSummary":"青云山外灵气微薄。","powerSystem":"练气筑基","ageSuggestions":["少年"],"races":["人族"],"origins":["散修"],"canonRoles":["陆沉"],"keepsakes":[{"id":"k1","name":"残玉","tier":"common","cost":9,"description":"微温","promptRule":"贴身佩戴。"}]}
            ```
            """
        }
        #expect(result.worldGenre == .xianxia && result.canonRoles == ["陆沉"])
        #expect(result.keepsakes.first?.cost == 2) // Clamped to common tier max (2).

        let fallback = try await StoryWorldDeconstructor.deconstruct(draft) { _, _ in "not json" }
        #expect(!fallback.origins.isEmpty && !fallback.keepsakes.isEmpty)
    }

    @Test func expandedTraitsAndKeepsakesCatalogIsStrictlyGradedAndDeconstructionExportsSpoilerSafeWorldBook() async throws {
        let traits = StoryCharacterTraitCatalog.all
        let keepsakes = StoryCharacterKeepsake.builtInCatalog
        #expect(traits.count >= 300)
        #expect(keepsakes.count >= 140)
        #expect(traits.count + keepsakes.count >= 450)
        #expect(Set(traits.map(\.id)).count == traits.count)
        #expect(Set(keepsakes.map(\.id)).count == keepsakes.count)
        #expect(!traits.contains(where: { $0.id.hasPrefix("tale_") }))
        #expect(!keepsakes.contains(where: { $0.id.hasPrefix("ks_tale_") }))
        for trait in traits {
            switch trait.tier {
            case .flaw: #expect((-3...(-2)).contains(trait.cost))
            case .common: #expect((1...2).contains(trait.cost))
            case .fine: #expect((3...4).contains(trait.cost))
            case .rare: #expect((5...6).contains(trait.cost))
            case .legendary: #expect((8...9).contains(trait.cost))
            }
        }
        for item in keepsakes {
            switch item.tier {
            case .common: #expect((1...2).contains(item.cost))
            case .treasured: #expect((3...4).contains(item.cost))
            case .relic: #expect((5...7).contains(item.cost))
            }
        }

        let ctx = StoryWorldDeconstructionContext(
            bookTitle: "诡秘测试卷",
            chapterTitles: ["第一章 绯红"],
            openingProse: "绯红月光洒满雾港市的旧书桌。",
            worldSnippets: ["序列九占卜家"],
            worldGenre: .westernFantasy
        )
        let config = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!, model: "local")
        let draft = try StoryWorldDeconstructor.prepareDraft(context: ctx, configuration: config)
        let result = try await StoryWorldDeconstructor.deconstruct(draft) { _, _ in
            #"""
            {
              "worldGenre":"westernFantasy",
              "worldSummary":"蒸汽与神秘学交织的雾都。",
              "powerSystem":"魔药与序列途径。",
              "ageSuggestions":["二十出头"],
              "races":["人类"],
              "origins":["守夜人文职"],
              "canonRoles":["周明远"],
              "keepsakes":[{"id":"dk1","name":"旧黄铜左轮","tier":"common","cost":2,"description":"可靠手枪","promptRule":"防身。"}],
              "exclusiveTraits":[
                {"id":"dt1","name":"右眼单片镜PTSD","tier":"flaw","cost":5,"category":"本书专属","summary":"见到戴单片眼镜的人就想立刻跑路。","promptRule":"遇单片眼镜者本能高度戒备。"},
                {"id":"dt2","name":"灰雾旁听席","tier":"rare","cost":99,"category":"本书专属","summary":"隐约能听见高维祈祷回音。","promptRule":"关键抉择偶有直觉提示。"}
              ],
              "worldBookDrafts":[
                {"id":"w1","name":"雾港市与铁荆棘事务所","keywords":["雾港","铁荆棘"],"content":"雾港市官方守夜人的对外伪装机构。","spoilerGuard":true},
                {"id":"w2","name":"序列魔药常识","keywords":["魔药","序列"],"content":"服用魔药需遵守扮演法以防失控。","spoilerGuard":true}
              ]
            }
            """#
        }
        #expect(result.exclusiveTraits.count == 2)
        #expect(result.exclusiveTraits[0].tier == .flaw && result.exclusiveTraits[0].cost == -3)
        #expect(result.exclusiveTraits[1].tier == .rare && result.exclusiveTraits[1].cost == 6)
        #expect(result.worldBookDrafts.count == 2)

        let records = result.makeWorldBookRecords(bookTitle: "雾港测试卷")
        #expect(records.count == 2)
        #expect(records.allSatisfy { $0.spoilerGuard && $0.groupName == "《雾港测试卷》· 拆书世界书" })
        #expect(records[0].keywords == ["雾港", "铁荆棘"])
    }
}

extension StoryCharacterBuildAndDeconstructionTests {
    @Test func worldDeconstructionCachePersistsUpdatesClearsAndEvictsOldestBeyondTwentyFour() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite)); defer { defaults.removePersistentDomain(forName: suite) }
        func sample(_ summary: String) -> StoryWorldDeconstructionResult {
            .init(worldGenre: .xianxia, worldSummary: summary, powerSystem: "灵气", ageSuggestions: ["青年"],
                  races: ["人族"], origins: ["散修"], canonRoles: [], keepsakes: [])
        }
        let bookID = String(repeating: "a1", count: 32)
        StoryWorldDeconstructionCache.save(sample("SHA"), bookID: bookID, defaults: defaults)
        #expect(StoryWorldDeconstructionCache.load(bookID: bookID, defaults: defaults)?.worldSummary == "SHA")
        StoryWorldDeconstructionCache.clear(bookID: bookID, defaults: defaults)
        #expect(StoryWorldDeconstructionCache.load(bookID: bookID, defaults: defaults) == nil)

        let ids = (0..<26).map { _ in UUID() }
        for (i, id) in ids.enumerated() {
            StoryWorldDeconstructionCache.save(sample("世界\(i)"), bookID: id, defaults: defaults)
        }
        #expect(StoryWorldDeconstructionCache.load(bookID: ids[0], defaults: defaults) == nil)
        #expect(StoryWorldDeconstructionCache.load(bookID: ids[1], defaults: defaults) == nil)
        #expect(StoryWorldDeconstructionCache.load(bookID: ids[2], defaults: defaults)?.worldSummary == "世界2")
        #expect(StoryWorldDeconstructionCache.load(bookID: ids[25], defaults: defaults)?.worldSummary == "世界25")

        StoryWorldDeconstructionCache.save(sample("新版2"), bookID: ids[2], defaults: defaults)
        #expect(StoryWorldDeconstructionCache.load(bookID: ids[2], defaults: defaults)?.worldSummary == "新版2")
        StoryWorldDeconstructionCache.clear(bookID: ids[2], defaults: defaults)
        #expect(StoryWorldDeconstructionCache.load(bookID: ids[2], defaults: defaults) == nil)
    }

    @Test func visualStoreDecodeCacheReflectsUpsertClearAndDirectDefaultsWrites() throws {
        let suite = UUID().uuidString, sessionID = UUID()
        let defaults = try #require(UserDefaults(suiteName: suite)); defer { defaults.removePersistentDomain(forName: suite) }
        let first = StoryCharacterVisualSheet(name: "林", appearanceTokens: "乌发")
        StoryCharacterVisualStore.upsert(first, sessionID: sessionID, defaults: defaults)
        #expect(StoryCharacterVisualStore.load(sessionID: sessionID, defaults: defaults) == [first])
        #expect(StoryCharacterVisualStore.load(sessionID: sessionID, defaults: defaults) == [first])

        let second = StoryCharacterVisualSheet(id: first.id, name: "林", appearanceTokens: "银发")
        StoryCharacterVisualStore.upsert(second, sessionID: sessionID, defaults: defaults)
        #expect(StoryCharacterVisualStore.load(sessionID: sessionID, defaults: defaults) == [second])

        let external = [StoryCharacterVisualSheet(name: "阿青", appearanceTokens: "青衫")]
        defaults.set(try JSONEncoder().encode(external), forKey: "story.characterVisuals.v1." + sessionID.uuidString)
        #expect(StoryCharacterVisualStore.load(sessionID: sessionID, defaults: defaults) == external)

        StoryCharacterVisualStore.clear(sessionID: sessionID, defaults: defaults)
        #expect(StoryCharacterVisualStore.load(sessionID: sessionID, defaults: defaults).isEmpty)
    }
}

extension StoryCharacterBuildAndDeconstructionTests {
    @Test func thirdTurnImageGuidanceFollowsPresetTailAndIgnoresReasoningMarkers() throws {
        let json = #"""
        {"assistant_prefill":"Prefill","squash_system_messages":true,
         "prompts":[{"identifier":"chatHistory","marker":true},{"identifier":"tail","role":"system","content":"Depth zero checklist","injection_position":1,"injection_depth":0}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"chatHistory","enabled":true},{"identifier":"tail","enabled":true}]}]}
        """#
        let preset = try StoryPresetParser.parse(Data(json.utf8), fallbackName: "Fixture")
        let session = StorySession(id: UUID(), bookID: "b", versionID: "v", bookTitle: "Fixture", roleKind: .original, roleName: "R", premise: "", opening: "Start", presetID: nil, createdAt: Date())
        let config = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!, model: "fixture")
        let turns = (1...2).map { StoryTurn(id: UUID(), sequence: $0, action: "Go", narration: "Scene \($0)") }
        var tavern = StoryTavernConfiguration(); tavern.illustrationMode = .inline
        let draft = try StoryGenerationBuilder.prepare(session: session, turns: turns, preset: preset, action: "Continue", configuration: config, tavern: tavern)
        let tail = Array(draft.messages.suffix(3))
        try #require(tail.count == 3)
        #expect(tail[0].content.contains("Depth zero checklist") && tail[1].role == "system" && tail[1].content.contains("[img:") && tail[2].content == "Prefill")
        #expect(tail[1].sources == [.illustration] && tail[2].role == "assistant")
        #expect(!tail[0].content.contains("[img:") && !tail[1].content.contains("Depth zero checklist"))
        let adjacent = StoryModelMessage(role: "system", content: "Author")
        let merged = StoryModelMessage.mergeAdjacentSystemMessages([adjacent] + tail)
        #expect(merged.map(\.content) == ["Author\n\n" + tail[0].content, tail[1].content, "Prefill"])
        let wire = try #require(JSONSerialization.jsonObject(with: draft.body) as? [String: Any])
        let sent = try #require(wire["messages"] as? [[String: String]])
        #expect(sent.suffix(3).compactMap { $0["content"] } == tail.map(\.content))
        let raw = "<thinking>Considering image_prompt</thinking><game>Moonlight on the water.</game>"
        let plan = try #require(try StoryIllustrationDirector.plan(raw, limit: 1))
        #expect(plan.paragraphs.map(\.text) == ["Moonlight on the water."])
        #expect(try StoryIllustrationDirector.plan(raw + "[img: sufficient]", limit: 1) == nil)
    }

    @Test func startingRealmCostsRespectBudgetAndOpeningStageIsOptional() throws {
        let result = try JSONDecoder().decode(StoryWorldDeconstructionResult.self, from: Data(#"{"realmOptions":[{"id":"r1","name":"见习","cost":3,"summary":"初步训练","promptRule":"只能施展入门技法"}]}"#.utf8))
        let realm = try #require(result.realmOptions.first)
        #expect(try JSONDecoder().decode(StoryWorldDeconstructionResult.self, from: Data("{}".utf8)).realmOptions.isEmpty)
        func ledger(_ difficulty: StoryCharacterDifficulty) -> StoryCharacterBuildLedger {
            .compute(difficulty: difficulty, attributes: .balanced, pickedTraits: [], pickedKeepsakes: [], realmSpent: realm.cost)
        }
        #expect(ledger(.normal).realmSpent == 3 && ledger(.normal).remainingPoints == 3 && ledger(.unlimited).remainingPoints == nil)
        let profile = StoryCharacterProfile(entryHook: "远峰访友", realm: realm)
        #expect(profile.formattedAnchorText.contains("开局境界与实力定位：见习。只能施展入门技法"))
        let session = StorySession(id: UUID(), bookID: "b", versionID: "v", bookTitle: "Fixture", roleKind: .original, roleName: "R", premise: "", opening: "山下渡口", presetID: nil, createdAt: Date(), profile: profile)
        let config = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!, model: "fixture")
        let draft = try StoryImmersiveOpeningGenerator.prepareOpeningDraft(session: session, configuration: config)
        #expect(draft.messages.contains { $0.content.contains("远峰访友") && $0.content.contains("不强行同地") })
    }
}

extension StoryCharacterBuildAndDeconstructionTests {
    @Test func seededSingleDrawUsesTierWeightsRatherThanCatalogSize() throws {
        struct Seeded: RandomNumberGenerator {
            var state: UInt64 = 1729
            mutating func next() -> UInt64 {
                state &+= 0x9e3779b97f4a7c15
                var x = state
                x = (x ^ (x >> 30)) &* 0xbf58476d1ce4e5b9
                x = (x ^ (x >> 27)) &* 0x94d049bb133111eb
                return x ^ (x >> 31)
            }
        }
        var rng = Seeded()
        let ledger = StoryCharacterBuildLedger.compute(difficulty: .unlimited, attributes: .balanced, pickedTraits: [], pickedKeepsakes: [])
        // One card per tier: uniform-per-card sampling would fail these checks.
        let traits = try StoryTraitTier.allCases.map { tier in try #require(StoryCharacterTraitCatalog.all.first { $0.tier == tier }) }
        let items = try StoryKeepsakeTier.allCases.map { tier in try #require(StoryCharacterKeepsake.builtInCatalog.first { $0.tier == tier }) }
        var counts: [StoryTraitTier: Int] = [:], itemCounts: [StoryKeepsakeTier: Int] = [:]
        for _ in 0..<4000 {
            let trait = try #require(StoryBuildRollEngine.rollTraits(excluding: [], negativeCount: 0, ledger: ledger, catalog: traits, using: &rng))
            let item = try #require(StoryBuildRollEngine.rollKeepsakes(excluding: [], pool: items, ledger: ledger, using: &rng))
            counts[trait.candidates[0].tier, default: 0] += 1
            itemCounts[item.candidates[0].tier, default: 0] += 1
        }
        #expect((400...800).contains(counts[.flaw, default: 0]))
        #expect((1750...2200).contains(counts[.common, default: 0]) && (50...170).contains(counts[.legendary, default: 0]))
        #expect((2200...2700).contains(itemCounts[.common, default: 0]) && (210...430).contains(itemCounts[.relic, default: 0]))
    }

    @Test func directorSkipsMalformedTagsInsideReasoningWithoutMovingUTF16Anchors() throws {
        let hidden = "<thinking>🧭 <think_nya> <game> <state> 前文。</thinking>"
        let before = "前文。", scene = "灯下🌙，她举杯。", after = "\n远处钟响。"
        let source = before + hidden + "<game>" + scene + after + "</game>"
        let plan = try #require(try StoryIllustrationDirector.plan(source, limit: 1))
        #expect(plan.paragraphs.map(\.text) == [before, scene, "远处钟响。"])
        let illustrated = try plan.applying(#"[{"anchor":"她举杯","prompt":"Moonlit toast"}]"#)
        #expect(illustrated.text == before + hidden + "<game>" + scene + "\n[img: Moonlit toast]\n" + after + "</game>")
        #expect(try StoryIllustrationDirector.plan("<thinking>未收束 <game>", limit: 1) == nil)

        let longSource = String(repeating: "雾", count: 45_000) + "\n🌙雨停。\n她推开门。"
        let large = try #require(try StoryIllustrationDirector.plan(longSource, limit: 2))
        let chinese = String(repeating: "青石路上的月光", count: 900)
        let response = """
        [null,{"paragraph":false,"prompt":"错位"},{"anchor":"不存在","prompt":"跳过"},
        {"anchor":"雨停","prompt":"\(chinese)"},{"paragraph":2,"prompt":"重复"},
        {"paragraph":3,"prompt":"<bad>"},{"paragraph":3,"prompt":"窗外\\n微光"},{"paragraph":1,"prompt":"多余"}]
        """
        let located = try large.applying(response)
        #expect(located.prompts == [chinese, "窗外 微光"])
        #expect(located.text.contains("🌙雨停。\n[img: \(chinese)]\n"))
        #expect(located.text.hasSuffix("她推开门。\n[img: 窗外 微光]\n"))
        #expect(throws: StoryIllustrationDirector.Failure.self) {
            try large.applying(#"[{"paragraph":9,"prompt":"无有效锚点"}]"#)
        }
    }
}

extension StoryCharacterBuildAndDeconstructionTests {
    @Test func recurringAnalysisFailureReportsAuxiliaryNoticeWithoutFailingTurn() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let session = try await f.service.startStory(book: book, roleKind: .original, roleName: "R", premise: "")
        let config = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!, model: "fixture", directStorySend: true)
        var tavern = StoryTavernConfiguration(); tavern.plugins = [StoryRecurringTaskPlugin(every: 1, enabled: true)]
        tavern.automaticEnvironment = .stageFixture()
        let draft = try await f.service.prepareStoryGeneration(session: session, expectedCount: 0, action: "Walk", configuration: config, tavern: tavern)
        let turn = try await f.service.runConfirmedStoryGeneration(draft, analysisCompletion: { _, _ in throw StoryModelTransportError.http(429) }) { _, _ in "River scene." }
        _ = await f.service.storySummaryDrafts(sessionID: session.id) // Join the actual post-commit worker.
        let stage = await tavern.automaticEnvironment.scheduler.snapshot(sessionID:session.id, turn:1)
        #expect(stage.textAttempts == 1 && stage.entries.first?.phase == .failed)
        let notice = await StoryAuxiliaryModelNoticeCenter.shared.latestFailureBySession[session.id]
        #expect(notice?.kind == .stageSummary && notice?.message.contains("429") == true && notice?.taskID == nil)
        #expect(try await f.store.storyTurns(sessionID: session.id) == [turn])
        await StoryAuxiliaryModelNoticeCenter.shared.clear(sessionID: session.id)
    }

    @Test func duePresetTaskFailureReportsAuxiliaryNoticeWithoutBlockingRemainingTasks() async throws {
        try await MainActor.run {
            let id = UUID(), notices = StoryAuxiliaryModelNoticeCenter()
            let sensitive = "https://secret.invalid/book/private-path"
            let error = NSError(domain: sensitive, code: 1, userInfo: [NSLocalizedDescriptionKey: sensitive])
            let first = StoryAuxiliaryModelFailure(kind: .chat, sessionID: id, taskName: sensitive, modelName: sensitive, error: error)
            let second = StoryAuxiliaryModelFailure(kind: .script, sessionID: id, taskName: sensitive, modelName: nil, error: error)
            notices.report(first); notices.report(second)
            #expect(notices.queuedFailures(for: id).map(\.id) == [first.id, second.id])
            notices.dismissFailure(id: second.id, sessionID: id)
            #expect(notices.latestFailureBySession[id]?.id == first.id)
            let suite = UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let log = StoryRequestLogCenter(defaults: defaults)
            log.recordFailure(sessionID: id, role: .script, error: error)
            let stored = try #require(defaults.data(forKey: "story.requestLog.v1"))
            #expect(!String(decoding: stored, as: UTF8.self).contains("secret.invalid"))
            #expect(StoryRequestLogCenter(defaults: defaults).entries == log.entries)
            log.clear(sessionID: id); #expect(log.entries.isEmpty)
        }
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let json = #"{"prompts":[{"identifier":"chatHistory","marker":true}],"prompt_order":[{"character_id":100001,"order":[{"identifier":"chatHistory","enabled":true}]}]}"#
        var preset = try StoryPresetParser.parse(Data(json.utf8), fallbackName: "Fixture")
        preset.scheduledTasks = ["first", "second"].map { name in
            .init(id: name, name: name, commands: "", interval: 1, floorType: "all", triggerTiming: "after_ai", disabled: false, buttonActivated: false, autoEnabled: true, extractRegex: StoryPresetScheduledTask.defaultExtractRegex, scaffold: [.init(role: "system", text: name)])
        }
        for index in preset.scheduledTasks.indices { preset.scheduledTasks[index].automaticModelCallsAllowed = true }
        _ = try await f.store.saveStoryPreset(preset)
        let session = try await f.service.startStory(book: book, roleKind: .original, roleName: "R", premise: "")
        let turn = try await f.store.playStoryTurn(sessionID: session.id, expectedCount: 0, action: "Walk")
        let config = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!, model: "fixture")
        let suite = UUID().uuidString // No global custom tasks or master switch from the user's settings.
        await f.store.runDuePresetTasks(session: session, presetID: preset.summary.id, turn: turn, defaultsSuiteName: suite) { task in
            StoryModelTransport(configuration: config) { _, _ in
                if task.id == "first" { throw NSError(domain: "private.fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "SECRET-URL-OR-BODY"]) }
                return "[summary]Done[/summary]"
            }
        }
        let notice = await StoryAuxiliaryModelNoticeCenter.shared.latestFailureBySession[session.id]
        #expect(notice?.kind == .scheduledTask && notice?.taskID == "first" && notice?.modelName == "fixture")
        #expect(notice?.message.contains("SECRET") == false)
        #expect(try await f.service.exportStoryVariables(sessionID: session.id).values["second.summary"] == "Done")
        #expect(try await f.store.storyTurns(sessionID: session.id) == [turn])
        let retry = StoryModelTransport(configuration: config) { _, _ in "[summary]Retried[/summary]" }
        _ = try await f.service.runStoryPresetScheduledTask(sessionID: session.id, taskID: "first", fallbackPresetID: preset.summary.id, transport: retry)
        let cleared = await StoryAuxiliaryModelNoticeCenter.shared.latestFailureBySession[session.id]
        #expect(cleared == nil)
    }
}
