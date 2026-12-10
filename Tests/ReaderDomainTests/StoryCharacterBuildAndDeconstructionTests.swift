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
