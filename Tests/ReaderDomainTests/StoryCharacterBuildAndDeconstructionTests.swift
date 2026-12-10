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
    }

    @Test func blindBoxRollChargesNonRefundableTicketsAndCapsNegativeFlaws() {
        var ledger = StoryCharacterBuildLedger.compute(
            difficulty: .normal,
            attributes: .balanced,
            pickedTraits: [],
            pickedKeepsakes: []
        )
        #expect(ledger.remainingPoints == 6)

        let offer = StoryBuildRollEngine.rollTraits(excluding: [], negativeCount: 0, ledger: ledger)!
        #expect(offer.candidates.count == 3 && Set(offer.candidates.map(\.id)).count == 3 && offer.chargedTickets == 2)

        // Spending 2 tickets for a reroll keeps old tickets spent; removing rolled item never refunds tickets.
        ledger = StoryCharacterBuildLedger.compute(
            difficulty: .normal,
            attributes: .balanced,
            pickedTraits: [],
            rolledTraits: [offer.candidates.first(where: { $0.tier != .flaw }) ?? offer.candidates[0]],
            pickedKeepsakes: [],
            rollTicketsSpent: 4
        )
        #expect(ledger.remainingPoints == 2)

        let flaws = StoryCharacterTraitCatalog.all.filter { $0.tier == .flaw }
        let accept1 = StoryBuildRollEngine.acceptRolledTrait(flaws[0], difficulty: .normal, negativeCount: 0, chargedTickets: 2)
        #expect(accept1.accepted && accept1.ticketRefund == 2 && accept1.misfortuneBonus == 1)
        let accept3 = StoryBuildRollEngine.acceptRolledTrait(flaws[2], difficulty: .normal, negativeCount: 2, chargedTickets: 2)
        #expect(!accept3.accepted && accept3.ticketRefund == 0 && accept3.misfortuneBonus == 0)

        let fullFlawOffer = StoryBuildRollEngine.rollTraits(excluding: [], negativeCount: 2, ledger: ledger)!
        #expect(fullFlawOffer.candidates.allSatisfy { $0.tier != .flaw })

        let keepsakeOffer = StoryBuildRollEngine.rollKeepsakes(excluding: [], ledger: ledger)!
        #expect(keepsakeOffer.candidates.count == 3 && keepsakeOffer.chargedTickets == 2)
    }

    @Test func traitCatalogMeetsMinimumCountAndHasUniqueValidEntries() {
        let all = StoryCharacterTraitCatalog.all
        #expect(all.count >= 72)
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
            {"worldGenre":"xianxia","worldSummary":"青云山外灵气微薄。","powerSystem":"练气筑基","ageSuggestions":["少年"],"races":["人族"],"origins":["散修"],"canonRoles":["韩立"],"keepsakes":[{"id":"k1","name":"残玉","tier":"common","cost":9,"description":"微温","promptRule":"贴身佩戴。"}]}
            ```
            """
        }
        #expect(result.worldGenre == .xianxia && result.canonRoles == ["韩立"])
        #expect(result.keepsakes.first?.cost == 2) // Clamped to common tier max (2).

        let fallback = try await StoryWorldDeconstructor.deconstruct(draft) { _, _ in "not json" }
        #expect(!fallback.origins.isEmpty && !fallback.keepsakes.isEmpty)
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
