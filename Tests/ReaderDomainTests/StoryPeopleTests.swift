import Foundation
import Testing
@testable import ReaderDomain

struct StoryPeopleTests {
    private typealias Sheet = StoryCharacterVisualSheet
    private typealias Store = StoryCharacterVisualStore

    private func session(_ profile: StoryCharacterProfile, id: UUID = UUID()) -> StorySession {
        StorySession(id: id, bookID: "", versionID: "", bookTitle: "", roleKind: .original,
                     roleName: "行舟", premise: "", opening: "", presetID: nil, createdAt: Date(), profile: profile)
    }

    @Test func legacyOpeningProjectsOnePlayerOneCompanionAndNeverReusesThePriorBody() throws {
        let old = try JSONDecoder().decode(Sheet.self, from: Data(#"{"name":"闻溪","aliases":["溪客"]}"#.utf8))
        let companion = StoryOpeningCompanion(enabled: true, name: "闻溪", gender: "女", age: "三十岁",
                                              race: "人族", personality: "沉着", relationshipToPlayer: "同门")
        let branch = session(.init(gender: "男", age: "二十岁", appearanceNote: "青衫黑发", companion: companion))
        let first = StoryPeople.project(session: branch, sheets: [old])
        #expect(first.count == 2)
        #expect(first == StoryPeople.project(session: branch, sheets: [old]))
        #expect(first.first?.id == branch.id && first.first?.dossier.gender == "男")
        let projected = try #require(first.first { $0.id == old.id })
        #expect(projected.dossier.identityDescription.contains("女"))
        #expect(projected.dossier.species == "人族")
        #expect(projected.dossier.relations[branch.id]?[.label] == "同门")
        #expect(projected.dossier.companionship == .travelling)
        #expect(old.dossier.gender.isEmpty)
        var hero = Sheet(id: branch.id, name: "行舟", isProtagonist: true)
        hero.bodyIdentity = UUID()
        var changed = old
        changed.bodyIdentity = UUID()
        changed.dossier.companionship = .departed
        let later = StoryPeople.project(session: branch, sheets: [hero, changed])
        #expect(later.allSatisfy { $0.dossier.gender.isEmpty && $0.dossier.age.isEmpty && $0.appearanceTokens.isEmpty })
        #expect(StoryPeople.hand(later).map(\.id) == [branch.id])
        var cast = StoryCast(session: branch)
        let second = StoryPersona(name: branch.playerName)
        cast.personas.append(second)
        var other = Sheet(id: second.id, name: second.name, isProtagonist: true, referenceImagePath: "other.png")
        other.dossier.privateNotes = "另一个人的秘密"
        let profile = cast.applying(to: branch.profile ?? .init())
        let firstPlayer = StoryPeople.project(session: session(profile, id: branch.id), sheets: [other])
        #expect(firstPlayer.first?.id == branch.id && firstPlayer.first?.portraitDisplayPath == nil)
        #expect(firstPlayer.first?.dossier.privateNotes.isEmpty == true)
        cast.personaID = second.id
        let switched = StoryPeople.project(session: session(cast.applying(to: profile), id: branch.id), sheets: [other])
        #expect(switched.first?.id == second.id && switched.first?.dossier.privateNotes == "另一个人的秘密")
    }

    @Test func importedNicknamesNeverRevealCardSecretsPrivateRelationshipsOrOffstageMembers() throws {
        var cast = StoryCast(playerName: "执伞人")
        var speaker = StoryCastMember(name: "未揭晓真名", description: "秘密血统")
        speaker.card.nickname = "白衣客"
        speaker.card.personality = "预告后日的背叛"
        speaker.privateKnowledge = [.init(text: "伏笔密语")]
        var hidden = StoryCastMember(name: "暗线")
        hidden.isPresent = false
        cast.add(speaker)
        cast.add(hidden)
        try cast.saveRelationship(.init(source: speaker.id, target: .member(hidden.id), note: "秘盟"))
        let branch = session(cast.applying(to: .init(gender: "旧设定", identity: "旧身份")))
        let projected = StoryPeople.project(session: branch, sheets: [])
        #expect(projected.map(\.name) == ["执伞人", "白衣客"])
        #expect(projected.first?.dossier.gender == "")
        #expect(StoryPeople.hand(projected).map(\.id) == [cast.personaID, speaker.id])
        let json = String(decoding: try JSONEncoder().encode(projected), as: UTF8.self)
        for secret in ["未揭晓真名", "秘密血统", "预告后日的背叛", "伏笔密语", "暗线", "秘盟", "旧身份"] {
            #expect(!json.contains(secret))
        }
        var query = StoryPersonQuery()
        query.search = "未揭晓真名"
        #expect(StoryPersonDirectory(sheets: projected).results(query).isEmpty)
        var masked = Sheet(id: speaker.id, name: "白衣客")
        masked.dossier.isKnown = false
        #expect(StoryPeople.project(session: branch, sheets: [masked]).map(\.name) == ["执伞人"])
        cast.members[0].card.description = #"{"public":{"性别":"女","年龄":25,"别名":["雪衣"]},"hiddenPlot":"日后才知的事"}"#
        let twin = Sheet(name: "白衣客")
        let disclosed = StoryPeople.project(session: session(cast.applying(to: .init())), sheets: [twin])
        let visitor = try #require(disclosed.first { $0.id == speaker.id })
        #expect(disclosed.count == 3 && disclosed.contains(twin))
        #expect(visitor.dossier.gender == "女" && visitor.dossier.age == "25" && visitor.aliases == ["雪衣"])
        #expect(visitor.dossier.fact(.gender)?.origin == .card)
        var transformed = visitor
        transformed.bodyIdentity = UUID()
        transformed.dossier = .init()
        let newBody = StoryPeople.project(session: session(cast.applying(to: .init())), sheets: [transformed])
        #expect(newBody.first { $0.id == speaker.id }?.dossier.gender == "")
        cast.members[0].card.description = #"{"public":{"hidden":true,"别名":"暗号","年龄":"三百岁"}}"#
        let redacted = StoryPeople.project(session: session(cast.applying(to: .init())), sheets: [])
        #expect(redacted.last?.aliases.isEmpty == true && redacted.last?.dossier.age == "")
        cast.members[0].card.description = """
        真名：未揭晓真名
        【公开资料】
        - 性别：女
        - 年龄：二十九岁
        - 外貌：银发，眼角小痣
        - 别名：小雪
        【作者备注】
        真名：幕后人
        种族：秘密血统
        """
        let text = StoryPeople.project(session: session(cast.applying(to: .init())), sheets: [])
        let card = try #require(text.first { $0.id == speaker.id })
        #expect(card.hasPortraitBasics() && card.dossier.gender == "女")
        #expect(card.dossier.hairColor == "银发" && card.aliases == ["小雪"])
        #expect(card.dossier.species.isEmpty && !card.appearanceTokens.contains("秘密"))
        cast.members[0].card.description = #"{"public":{"玩家已知":"否","别名":"暗号","年龄":"三百岁"}}"#
        let privateCard = StoryPeople.project(session: session(cast.applying(to: .init())), sheets: [])
        #expect(privateCard.last?.aliases.isEmpty == true && privateCard.last?.dossier.age == "")
        for blocked in ["【公开资料】\n别名：暗号\n年龄：三百岁\n玩家已知：否",
                        "[public]\nhidden: true\nname: Hidden", "[public]\nname: Hidden\nhidden: true"] {
            cast.members[0].card.description = blocked
            let hidden = StoryPeople.project(session: session(cast.applying(to: .init())), sheets: [])
            #expect(hidden.last?.aliases.isEmpty == true && hidden.last?.dossier.age == "")
        }
    }

    @Test func unclassifiedLegacyCardsOpenWithoutChangingThePartyOrUncoveringSecrets() throws {
        let sessionID = UUID()
        let story = session(.init(), id: sessionID)
        let old = try JSONDecoder().decode(Sheet.self, from: Data(#"{"name":"桥边旧识","aliases":["折柳"]}"#.utf8))
        let namesake = Sheet(name: old.name)
        var hidden = Sheet(name: "未登场")
        hidden.dossier.isKnown = false
        var duplicate = hidden
        duplicate.dossier.isKnown = true
        duplicate.dossier.isPinned = true
        var archived = Sheet(name: "收纳")
        archived.dossier.isArchived = true
        var deceased = Sheet(name: "故人")
        deceased.dossier.life = .deceased
        deceased.dossier.isPinned = true
        let raw = [old, namesake, old, hidden, duplicate, archived, deceased]
        let sheets = StoryPeople.project(session: story, sheets: raw)
        let deck = StoryPeople.handSelection(sheets)
        #expect(deck.scope(preference: nil) == .collection)
        #expect(deck.scope(preference: "common") == .common)
        #expect(deck.cardCount(preference: nil) == 3)
        #expect(deck.cardCount(preference: "common") == 1)
        #expect(StoryPeople.handSelection([archived, deceased, hidden]).cardCount(preference: nil) == 1)
        #expect(deck.common.map(\.id) == [sessionID])
        #expect(deck.others.map(\.id) == [old.id, namesake.id])
        #expect(deck.others.first == old)
        #expect(deck.others.allSatisfy { $0.dossier.presence == .unknown && $0.dossier.companionship == .none })
        #expect(StoryPeople.handSelection([hidden, duplicate, archived, deceased]).others.isEmpty)
        #expect(StoryPeople.handSelection([archived, deceased]).scope(preference: nil) == .common)
        #expect(StoryPeople.HandScope.preferenceKey(sessionID: sessionID) != StoryPeople.HandScope.preferenceKey(sessionID: UUID()))
        var changed = old
        changed.dossier.isPinned = true
        let pinned = StoryPeople.handSelection([changed, namesake])
        #expect(pinned.scope(preference: nil) == .common)
        #expect(pinned.scope(preference: "collection") == .collection)
        #expect(pinned.common.map(\.id) == [old.id])
        #expect(pinned.others.map(\.id) == [namesake.id])
        var query = StoryPersonQuery()
        query.shelf = .hand
        let directory = StoryPersonDirectory(sheets: [changed, namesake, hidden, duplicate, archived, deceased])
        #expect(directory.results(query).map(\.id) == [old.id])
        changed.dossier.life = .missing
        changed.dossier.isPinned = false
        changed.dossier.presence = .present
        #expect(StoryPeople.handScope(for: changed) == .collection)
        changed.dossier.life = .deceased
        #expect(StoryPeople.handScope(for: changed) == nil)
        #expect(StoryPeople.handScope(for: hidden) == nil)
    }

    @Test func commonHandDeduplicatesCardsAndDistinguishesRumorDeathAndReturn() throws {
        let hero = Sheet(name: "行舟", isProtagonist: true)
        var companion = Sheet(name: "云客", referenceImagePath: "fixture-portrait")
        companion.dossier.companionship = .travelling
        companion.dossier.presence = .present
        var pinned = Sheet(name: "归燕")
        pinned.dossier.isPinned = true
        var archived = Sheet(name: "旧相识")
        archived.dossier.isArchived = true
        archived.dossier.isPinned = true
        var roster = [companion, pinned, hero, archived]
        #expect(StoryPeople.hand(roster + [companion]).map(\.name) == ["行舟", "归燕", "云客"])
        var query = StoryPersonQuery()
        query.shelf = .memorial
        let rumor = StoryPersonEvent(name: "云客", turn: 7, fields: ["life": "rumoredDead"], evidence: "据说她已坠崖。")
        StoryPeople.apply(rumor, to: &roster)
        #expect(StoryPersonDirectory(sheets: roster).results(query).isEmpty)
        query.shelf = .rumors
        #expect(StoryPersonDirectory(sheets: roster).results(query).map(\.id) == [companion.id])
        let death = StoryPersonEvent(name: "云客", turn: 8, fields: ["生死": "确认离世"], evidence: "故人的碑立在岸上。")
        StoryPeople.apply(death, to: &roster)
        query.shelf = .memorial
        let directory = StoryPersonDirectory(sheets: roster)
        #expect(directory.results(query).map(\.id) == [companion.id])
        #expect(directory.people[companion.id]?.referenceImagePath == "fixture-portrait")
        #expect(StoryPeople.hand(roster).map(\.name) == ["行舟", "归燕"])
        let returned = StoryPersonEvent(personID: companion.id, name: "云客", turn: 10,
                                        fields: ["life": "alive", "presence": "present"], evidence: "她揭开了假死的真相。")
        StoryPeople.apply(returned, to: &roster)
        #expect(StoryPeople.hand(roster).map(\.id) == [hero.id, pinned.id, companion.id])
        #expect(roster[0].dossier.history.map(\.turn) == [7, 8, 10])
        #expect(roster[0].dossier.lastSeenTurn == 10)
        let repeated = StoryPeople.apply(returned, to: &roster)
        let late = StoryPeople.apply(death, to: &roster)
        #expect(!repeated && !late && roster[0].dossier.life == .alive)
    }

    @Test func secretFactsAliasesCountsAndUnknownTargetsDoNotLeakIntoTheDirectoryOrPrompt() throws {
        var secret = Sheet(name: "幕后主使", aliases: ["暗号"])
        secret.dossier.isKnown = false
        secret.dossier.life = .deceased
        secret.dossier.isPinned = true
        secret.dossier.faction = "影子门"
        secret.dossier.groups = ["密谋"]
        var known = Sheet(name: "苏客")
        known.dossier.privateNotes = "手帐私语"
        known.dossier.likes = "桃花酥"
        known.dossier.updateBond(to: secret.id, values: ["label": "暗中结盟"], turn: 2, reason: "绝密约定")
        var sheets = [secret, known]
        let unrevealed = StoryPersonEvent(name: "苏客", turn: 3, fields: ["life": "deceased", "aliases": "小字"],
                                          isKnown: false, evidence: "在远方去世")
        let wrote = StoryPeople.apply(unrevealed, to: &sheets)
        #expect(!wrote && sheets == [secret, known])
        let directory = StoryPersonDirectory(sheets: sheets)
        #expect(directory.count == 1 && directory.groups.isEmpty && directory.factions.isEmpty)
        #expect(!directory.relations.contains("暗中结盟"))
        let record = try #require(directory.people[known.id])
        #expect(record.dossier.relations.isEmpty && record.dossier.history.isEmpty)
        var query = StoryPersonQuery()
        query.shelf = .memorial
        #expect(directory.results(query).isEmpty)
        query.shelf = .everyone
        for key in ["暗号", "幕后主使", "小字"] {
            query.search = key
            #expect(directory.results(query).isEmpty)
        }
        let prompt = try #require(StoryPeople.guidance(sheets: sheets, present: ["苏客", "幕后主使"],
                                                       context: "刚出炉的桃花酥", turn: 4))
        #expect(prompt.contains("桃花酥"))
        for key in ["幕后主使", "小字", "绝密约定", "手帐私语", "影子门", "暗中结盟", "死亡"] {
            #expect(!prompt.contains(key))
        }
    }

    @Test func ambiguousNamesCannotMergeReincarnationsOrStealRelations() throws {
        let original = Sheet(name: "临川", aliases: ["青衣"])
        var people = [original]
        let rebornID = UUID()
        let rebirth = StoryPersonEvent(personID: rebornID, name: "临川", turn: 8,
                                       fields: ["aliases": "青衣、秋生", "gender": "女"],
                                       allowCreation: true, newIdentity: true)
        StoryPeople.apply(rebirth, to: &people)
        let duplicate = StoryPeople.apply(rebirth, to: &people)
        #expect(!duplicate && people.count == 2)
        for name in ["青衣", "临川"] {
            let changes = StoryPersonEvent(name: name, turn: 9, fields: ["gender": "男"], allowCreation: true)
            let wrote = StoryPeople.apply(changes, to: &people)
            #expect(!wrote)
        }
        let actor = Sheet(name: "归燕")
        people.append(actor)
        let ambiguousBond = StoryPersonEvent(name: actor.name, turn: 9, relationTarget: "临川", relation: ["trust": "信赖"])
        let matched = StoryPeople.apply(ambiguousBond, to: &people)
        #expect(!matched)
        let bond = StoryPersonEvent(name: actor.name, turn: 10, relationTargetID: rebornID,
                                    relation: ["trust": "信赖", "戒备": "仍有疑虑"])
        StoryPeople.apply(bond, to: &people)
        let link = try #require(people[2].dossier.relations[rebornID])
        #expect(link[.trust] == "信赖" && link[.vigilance] == "仍有疑虑")
        #expect(people[2].dossier.relations[original.id] == nil)
        #expect(people[0] == original && people[1].dossier.gender == "女")
        #expect(StoryPeople.unambiguousNames(in: people)[rebornID] == ["秋生"])
        #expect(StoryPeople.guidance(sheets: people, present: ["临川"], context: "青衣来了", turn: 10) == nil)
        let short = Sheet(name: "临", aliases: ["Ann"])
        let longer = Sheet(name: "临川雪")
        let hero = Sheet(name: "行舟", isProtagonist: true)
        let crowd = people + [short, longer, hero]
        #expect(StoryPeople.mentionedIDs(in: crowd, context: "临川与 Anna 都在。").isEmpty)
        #expect(StoryPeople.mentionedIDs(in: crowd, context: "临川雪回来了。") == [longer.id])
        #expect(StoryPeople.relevant(crowd, present: [], context: "Ann 回来了。").map(\.id) == [short.id, hero.id])
        let prose = "临川雪看了看临，随后 Ann 独自走开。"
        let matches = StoryPeople.mentions(in: crowd, context: prose)
        #expect(matches.map { String(prose[$0.range]) } == ["临川雪", "临", "Ann"])
    }

    @Test func intelligentFillRespectsLocksAndGrowthKeepsTheReasonWithoutRepeatingEveryTrait() throws {
        var actor = Sheet(name: "清禾")
        actor.dossier.gender = "女"
        actor.dossier.setLocked(true, for: .gender)
        actor.dossier.setLocked(true, for: .age)
        var sheets = [actor]
        StoryPeople.apply(.init(name: "清禾", turn: 2, fields: [
            "gender": "男", "age": "四十", "personality": "戒备", "likes": "桃花酥",
            "habits": "紧张时摩挲玉戒", "life": "deceased"
        ], origin: .inferred), to: &sheets)
        let proposed = sheets[0].dossier
        #expect(proposed.gender == "女" && proposed.age.isEmpty && proposed.life == .unknown)
        #expect(proposed.fact(.likes)?.origin == .inferred)
        StoryPeople.apply(.init(name: "清禾", turn: 3, fields: ["likes": "糖莲子"], origin: .inferred), to: &sheets)
        StoryPeople.apply(.init(name: "清禾", turn: 4, fields: ["性格": "愿意信任", "性别": "男"],
                                evidence: "同伴冒险带她归来。"), to: &sheets)
        let mature = sheets[0].dossier
        #expect(mature.gender == "女" && mature.likes == "桃花酥" && mature.personality == "愿意信任")
        #expect(mature.history.last?.reason == "同伴冒险带她归来。")
        #expect(mature.history.last?.summary.contains("戒备 → 愿意信任") == true)
        let prompt = try #require(StoryPeople.guidance(sheets: sheets, present: ["清禾"], context: "摊主端来桃花酥", turn: 5))
        #expect(prompt.contains("桃花酥") && !prompt.contains("玉戒"))
        let roundtrip = try JSONDecoder().decode(StoryPersonDossier.self, from: JSONEncoder().encode(mature))
        #expect(roundtrip == mature && roundtrip.isLocked(.gender))
    }

    @Test func establishedIdentitySurvivesConflictingAnalysisButAppearanceAgeCanChange() throws {
        for source in [StoryPersonOrigin.player, .card, .canon, .worldbook] {
            var facts = StoryPersonDossier()
            facts.assign("女", key: "gender", origin: source, turn: 1)
            facts.assign("三百岁", key: "age", origin: source, turn: 1)
            facts.assign("二十岁", key: "apparentAge", origin: source, turn: 1)
            facts.assign("鲛人", key: "species", origin: source, turn: 1)
            facts.assign("男", key: "gender", origin: .story, turn: 2)
            facts.assign("三十二岁", key: "age", origin: .plugin, turn: 2)
            facts.assign("三十二岁", key: "apparentAge", origin: .story, turn: 2)
            facts.assign("人族", key: "species", origin: .inferred, turn: 2)
            #expect(facts.gender == "女" && facts.age == "三百岁" && facts.species == "鲛人")
            #expect(facts.apparentAge == "三十二岁" && facts.fact(.apparentAge)?.origin == .story)
            #expect(facts.fact(.gender)?.origin == source && facts.fact(.age)?.origin == source)
            facts.gender = ""
            facts.assign("未知", key: "gender", origin: .plugin, turn: 3)
            #expect(facts.gender.isEmpty)
            facts.assign("男", key: "gender", origin: .story, turn: 4)
            #expect(facts.gender == "男" && facts.fact(.gender)?.origin == .story)
        }
        let branch = session(.init(gender: "女", age: "二十岁"))
        var actor = Sheet(name: "行舟", isProtagonist: true)
        actor.dossier.assign("男", key: "gender", origin: .inferred, turn: 1)
        let projected = StoryPeople.project(session: branch, sheets: [actor])
        #expect(projected.first?.dossier.gender == "女")
        var edited = try #require(projected.first)
        edited.dossier.age = "三十岁"
        edited.dossier.setLocked(true, for: .age)
        let stored = try JSONDecoder().decode(Sheet.self, from: JSONEncoder().encode(edited))
        #expect(StoryPeople.project(session: branch, sheets: [stored]).first?.dossier.age == "三十岁")
        edited.dossier.gender = ""
        edited.dossier.recordEdit(from: stored.dossier, turn: 3, reason: "删除旧设定")
        let cleared = try JSONDecoder().decode(Sheet.self, from: JSONEncoder().encode(edited))
        let reopened = try #require(StoryPeople.project(session: branch, sheets: [cleared]).first)
        #expect(reopened.dossier.gender.isEmpty && reopened.dossier.fact(.gender) == nil)
        #expect(reopened.suggestedPortraitDetails(profile: branch.profile).contains("性别"))
        #expect(reopened.hasPortraitBasics(profile: branch.profile))
    }

    @Test func referenceTargetsPersistAcrossForkAndStaleEditsCannotEraseNewPhotosOrFacts() throws {
        let suite = "StoryPeople." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let branch = session(.init(gender: "女"))
        let child = UUID()
        let actor = Sheet(name: "旧相识")
        let player = try #require(StoryPeople.project(session: branch, sheets: [actor]).first)
        var changed = actor
        changed.dossier.updateBond(to: player.id, values: ["trust": "深信"], turn: 2)
        let saved = try Store.editPerson(sessionID: branch.id, expected: nil, replacement: changed, turn: 2,
                                         referenced: [player, .init(name: "未关联人物")], defaults: defaults)
        #expect(Store.load(sessionID: branch.id, defaults: defaults).first { $0.id == actor.id } == saved)
        #expect(saved.portrait.firstRequest == .pending && saved.portrait.pendingSessionID == branch.id)
        let laterPhoto = "fixture-only"
        var next = saved
        next.referenceImagePath = laterPhoto
        next.dossier.groups = ["后来才成立的同盟"]
        next.dossier.life = .deceased
        try Store.editPerson(sessionID: branch.id, expected: saved, replacement: next, turn: 5, defaults: defaults)
        #expect(throws: Store.EditFailure.self) {
            try Store.editPerson(sessionID: branch.id, expected: saved, replacement: changed, turn: 5, defaults: defaults)
        }
        Store.clone(from: branch.id, to: child, maxTurnIndex: 2, defaults: defaults)
        let original = Store.load(sessionID: branch.id, defaults: defaults)
        let fork = Store.load(sessionID: child, defaults: defaults)
        let previous = try #require(fork.first { $0.id == actor.id })
        #expect(fork.count == 2 && fork.contains { $0.id == player.id })
        #expect(previous.dossier.relations[player.id]?[.trust] == "深信")
        #expect(previous.dossier.life == .unknown && previous.dossier.groups.isEmpty && previous.referenceImagePath == nil)
        #expect(original.first { $0.id == actor.id }?.referenceImagePath == laterPhoto)
        #expect(Store.snapshot(sessionID: branch.id, through: 1, defaults: defaults).isEmpty)
        let projectedChild = StoryPeople.project(session: session(.init(), id: child), sheets: fork)
        #expect(projectedChild.first?.id == player.id)
    }

    @Test func visibleMentionsIgnorePrivateMessagesWebPanelsMemoryExamplesAndThoughts() {
        let turns = [
            StoryTurn(id: UUID(), sequence: 1, action: "", narration: "云客向我颔首。"),
            StoryTurn(id: UUID(), sequence: 2, action: "", narration: "<summary>云客</summary>雨声未息。"),
            StoryTurn(id: UUID(), sequence: 3, action: "", narration: "<think>云客</think>月色如水。"),
            StoryTurn(id: UUID(), sequence: 4, action: "", narration: "云客",
                      envelope: .init(kind: .system)),
            StoryTurn(id: UUID(), sequence: 5, action: "", narration: "<script>const who = '云客';</script>"),
            StoryTurn(id: UUID(), sequence: 6, action: "", narration: "云客", envelope: .init(kind: .assistant, hidden: true))
        ]
        #expect(StoryPeople.lastMention(names: ["云客"], turns: turns) == 1)
        #expect(StoryPeople.lastMention(names: [], turns: turns) == 0)
    }

    @Test func largeDirectorySupportsCombinedFacetsIndependentSortingAndSceneSizedGuidance() throws {
        var people: [Sheet] = []
        for index in 0..<3_000 {
            var sheet = Sheet(name: "旅人\(index)", aliases: ["Guest-\(index)"])
            sheet.dossier.groups = ["卷\(index / 100)"]
            sheet.dossier.faction = index.isMultiple(of: 2) ? "东山" : "西山"
            sheet.dossier.presence = .away
            sheet.dossier.likes = "喜好\(index)"
            sheet.dossier.firstSeenTurn = index + 1
            sheet.dossier.lastSeenTurn = 6_000 - index
            people.append(sheet)
        }
        people[2048].dossier.presence = .present
        people[2048].dossier.isPinned = true
        people[2048].dossier.companionship = .travelling
        let target = people[2111].id
        people[2048].dossier.updateBond(to: target, values: ["label": "师姐"], turn: 5_000)
        let directory = StoryPersonDirectory(sheets: people)
        #expect(directory.count == 3_000 && directory.groups.count == 30)
        #expect(StoryPeople.hand(people).map(\.id) == [people[2048].id])
        let hand = StoryPeople.handSelection(people)
        #expect(hand.others.count == 2_999)
        #expect(hand.cardCount(preference: nil) == 2)
        #expect(hand.cardCount(preference: "collection") == 3_001)
        #expect(hand.others.first?.id == people.first?.id)
        #expect(hand.others.last?.id == people.last?.id)
        var query = StoryPersonQuery()
        #expect(directory.results(query).first?.name == "旅人0")
        query.sort = .firstSeen
        #expect(directory.results(query).first?.name == "旅人2999")
        query.search = "guest-20"
        query.shelf = .favorites
        query.presence = .present
        query.companionship = .travelling
        query.faction = "东山"
        query.group = "卷20"
        query.relation = "师姐"
        #expect(directory.results(query).map(\.name) == ["旅人2048"])
        query.faction = "西山"
        #expect(directory.results(query).isEmpty)
        let prompt = try #require(StoryPeople.guidance(sheets: people, present: ["Guest-2048"],
                                                       context: "端来喜好2048", turn: 1))
        #expect(prompt.contains("喜好2048"))
        #expect(!prompt.contains("喜好2047") && !prompt.contains("旅人2111"))
    }
}
