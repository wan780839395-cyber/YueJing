import Foundation
import Testing
import ZIPFoundation
@testable import ReaderDomain

struct StoryCastTests {
    private var source: Data {
        Data(#"""
        {"spec":"chara_card_v3","spec_version":"3.0","opaque":{"future":[0,null,false]},
         "data":{"name":"灯匠","nickname":"阿灯","description":"替人修灯","personality":"说话简短","scenario":"南渡口",
          "creator":"试笔","creator_notes":"仅作者可见的标记","character_version":"3.4","tags":["城中","夜晚"],
          "assets":[{"type":"icon","name":"remote","uri":"https://example.invalid/ignored.png"},
                    {"type":"icon","name":"main","uri":"embeded://assets/opaque.bin"}],
          "first_mes":"  {{char}}递给{{user}}一盏灯。\n","alternate_greetings":["", "  {{user}}，灯芯呢？\n"],
          "group_only_greetings":["都进来吧。"],"extensions":{"opaque":{"value":"never sent"},
          "tavern_helper":{"scripts":[{"id":"ink","name":"铃","enabled":true,"content":"inert fixture","data":{"index":2},"button":{"buttons":[]}}]}},
          "character_book":{"name":"灯铺","entries":[{"keys":["灯罩"],"content":"亮蓝灯罩","constant":true},
          {"keys":["灯罩"],"content":"关闭的卡片条目","enabled":false}]}}}
        """#.utf8)
    }

    @Test func standaloneCardLaunchOwnsOnlyChosenLoreAndGreeting() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let old = try await f.service.startStory(book: nil, roleKind: .original, roleName: "前局", premise: "")
        let global = StoryWorldBookRecord(content: "全局", constant: true)
        try await f.store.saveStoryWorldBookEntry(global)
        let card = try StoryTavernCardParser.parse(data: source)
        var cast = StoryCast(playerName: "执伞人", persona: "从北边来")
        cast.add(.init(card: card.fields))
        var omitted = StoryCastMember(card: card.fields, includeWorldBook: false)
        omitted.card.name = "邻座"
        omitted.card.nickname = nil
        cast.add(omitted)
        var absent = StoryCastMember(card: card.fields, isPresent: false)
        absent.card.name = "远客"
        cast.add(absent)
        #expect(cast.greetings.map(\.id) == ["first", "alt-1", "group-0"])
        let greeting = try #require(cast.greetings.first { $0.id == "alt-1" })
        let session = try await f.service.startStory(
            book: nil, roleKind: .original, roleName: "不应被采用", premise: "夜晚来访",
            profile: cast.applying(to: .init()), customOpening: greeting.text
        )
        #expect(session.isStandalone && session.versionID.isEmpty && session.opening.isEmpty)
        #expect(session.playerName == "执伞人" && session.roleName == "执伞人" && session.characterName == "阿灯")
        #expect(session.interactionMode == .dialogue && session.isPureTavern && session.personaText == "从北边来")
        #expect(session.customOpening == "  {{user}}，灯芯呢？\n" && session.displayOpening == "  执伞人，灯芯呢？\n")
        #expect(session.activeCharacterNames == ["阿灯", "邻座"])
        #expect(session.castPrompt.contains("邻座") && !session.castPrompt.contains("远客"))
        #expect(session.profile?.tavernCard?.hasEmbeddedBook == false)
        let store = try LibraryStore(root: f.managed)
        #expect(try await store.books().isEmpty)
        #expect(try await store.storySessions().contains(session))
        #expect(try await store.storyWorldBookEntries() == [global])
        #expect(try await store.storyWorldBookEntries(sessionID: old.id) == [global])
        let entries = try await store.storyWorldBookEntries(sessionID: session.id).filter { $0.sessionID == session.id.uuidString }
        #expect(entries.map(\.content) == ["亮蓝灯罩", "关闭的卡片条目"])
        #expect(entries.map(\.enabled) == [true, false])
        #expect(entries.allSatisfy { $0.groupName == "灯铺" })
        #expect(entries.allSatisfy { $0.triggers?.sourceCard == "灯匠" })
        #expect(entries.allSatisfy { $0.triggers?.speakerID == cast.speakerID && $0.applies(to: session) })
        #expect(card.worldBookEntries.allSatisfy { $0.triggers.sourceCard == "灯匠" })
        #expect(try await store.storyTurns(sessionID: session.id).isEmpty)
        try await store.deleteStorySession(id: session.id)
        #expect(try await store.storyWorldBookEntries(sessionID: session.id) == [global])
        #expect(try await store.storySessions() == [old])
    }

    @Test func cardCreationRollbackAndStandalonePickerCannotLeakLore() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let old = try await f.service.startStory(book: nil, roleKind: .original, roleName: "寨主", premise: "")
        let card = try StoryTavernCardParser.parse(data: source)
        #expect(throws: DecodingError.self) { try StoryTavernCardParser.parseStandaloneWorldBook(data: source) }
        await #expect(throws: StoryPresetStorageError.self) {
            try await f.service.startStory(book: nil, roleKind: .original, roleName: "铁匠", premise: "",
                                           presetID: "absent", profile: card.sessionProfile)
        }
        for scope: UUID? in [nil, old.id] {
            await #expect(throws: DecodingError.self) {
                try await f.service.importTavernWorldBook(data: source, sessionID: scope)
            }
        }
        #expect(try await f.store.storySessions() == [old])
        #expect(try await f.store.storyWorldBookEntries(sessionID: old.id).isEmpty)
        var addToOld = StoryCast(session: old)
        addToOld.add(.init(card: card.fields))
        let edited = try await f.service.updateStoryCast(addToOld, expected: old)
        #expect(edited.characterName == card.fields.promptName)
        #expect(try await f.store.storyWorldBookEntries(sessionID: old.id).isEmpty)
    }

    @Test func castSwitchPreservesOpeningAndRejectsStaleEditor() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let card = try StoryTavernCardParser.parse(data: source)
        var cast = StoryCast(playerName: "甲", persona: "手持旧伞")
        cast.add(.init(card: card.fields))
        let companion = StoryCastMember(name: "乙", description: "提灯路过")
        cast.add(companion)
        let session = try await f.service.startStory(book: nil, roleKind: .original, roleName: "甲", premise: "",
                                                     profile: cast.applying(to: .init()), customOpening: card.firstMessage)
        let played = try await f.store.playStoryTurn(sessionID: session.id, expectedCount: 0, action: "点灯")
        var updated = StoryCast(session: session)
        let observer = StoryPersona(name: "丙", description: "掌镜人")
        updated.personas.append(observer)
        updated.personaID = observer.id
        updated.speakerID = companion.id
        updated.mode = .observe
        updated.isPureTavern = false
        let saved = try await f.service.updateStoryCast(updated, expected: session)
        #expect(saved.playerName == "丙" && saved.roleName == "丙" && saved.personaText == "掌镜人")
        #expect(saved.characterName == "乙" && saved.profile?.tavernCard?.description == "提灯路过")
        #expect(saved.interactionMode == .observe && !saved.isPureTavern && saved.castPrompt.contains("旁观"))
        #expect(saved.displayOpening == "  阿灯递给甲一盏灯。\n" && saved.customOpening == card.firstMessage)
        #expect(saved.openingSpeakerName == "阿灯")
        let stale = StoryCast(session: session)
        await #expect(throws: StoryTurnError.self) { try await f.service.updateStoryCast(stale, expected: session) }
        let store = try LibraryStore(root: f.managed)
        #expect(try await store.storySessions() == [saved])
        #expect(try await store.storyTurns(sessionID: session.id) == [played])
        let fork = try await f.service.forkStory(sessionID: session.id, after: 1, expectedCount: 1)
        #expect(fork.isStandalone && fork.profile == saved.profile && fork.characterName == "乙")
        var child = StoryCast(session: fork)
        child.setPresent(false, id: companion.id)
        let branch = try await f.service.updateStoryCast(child, expected: fork)
        #expect(branch.characterName == "阿灯" && branch.activeCharacterNames == ["阿灯"])
        #expect(try await store.storySessions().contains(saved))
    }

    @Test func blankConversationKeepsOptionalOpeningAndNoFictitiousBook() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let cast = StoryCast(playerName: "玩家", mode: .roleplay, isPureTavern: false)
        let s = try await f.service.startStory(book: nil, roleKind: .original, roleName: "玩家", premise: "",
                                              profile: cast.applying(to: .init()), title: "  自由演练 ")
        #expect(s.bookTitle == "自由演练" && s.customOpening == nil && s.displayOpening == nil)
        #expect(s.characterName == "执笔者" && s.playerName == "玩家" && s.personaText.isEmpty)
        #expect(s.profile?.tavernCard == nil && s.interactionMode == .roleplay && !s.isPureTavern)
        #expect(try await f.store.storyWorldBookEntries(sessionID: s.id).isEmpty)
        #expect(try await f.store.books().isEmpty)
        #expect(try await f.store.storySessions() == [s])
        let legacy = try JSONDecoder().decode(StoryCharacterProfile.self, from: Data(#"{"identity":"旧主角"}"#.utf8))
        #expect(legacy.cast == nil && legacy.tavernCard == nil && legacy.identity == "旧主角")
    }

    @Test func cardArchiveReopensOriginalJSONAndCHARXWithoutRunningAssets() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let folder = f.root.appendingPathComponent("fixtures")
        let archive = StoryCharacterCardArchive(root: folder)
        let raw = Data([0xef, 0xbb, 0xbf]) + source
        let json = try await archive.importCard(raw)
        #expect(json.originalData == raw && json.creator == "试笔" && json.tags == ["城中", "夜晚"])
        #expect(json.nickname == "阿灯" && json.characterVersion == "3.4" && json.groupOnlyGreetings == ["都进来吧。"])
        let file = f.root.appendingPathComponent("sample.charx")
        try EPUBTestSupport.writeZIP(at: file, entries: [
            ("assets/opaque.bin", Data([7, 8, 9]), .none), ("card.json", source, .deflate)
        ])
        let charx = try await archive.importCard(at: file)
        #expect(charx.name == json.name && charx.sourceID != json.sourceID)
        let originalArchive = try Data(contentsOf: file)
        #expect(charx.originalData == originalArchive)
        try await archive.importCard(raw)
        let reopened = StoryCharacterCardArchive(root: folder)
        let list = try await reopened.summaries()
        #expect(list.count == 2 && Set(list.map(\.format)) == ["json", "charx"])
        let jsonID = try #require(json.sourceID)
        let charxID = try #require(charx.sourceID)
        #expect(try await reopened.localIcon(id: jsonID) == nil)
        #expect(try await reopened.localIcon(id: charxID) == Data([7, 8, 9]))
        #expect(try await reopened.original(id: jsonID) == raw)
        #expect(try await reopened.load(id: charxID).originalData == charx.originalData)
        let persona = StoryPersona(name: "你", description: "安静", usesCharacterProfile: true)
        try await archive.savePersona(persona)
        #expect(try await reopened.personas() == [StoryPersona(id: persona.id, name: "你", description: "安静")])
        try await reopened.remove(id: jsonID)
        #expect(try await reopened.summaries().map(\.id) == [charxID])
        #expect(try Data(contentsOf: file) == charx.originalData)
        await #expect(throws: CocoaError.self) { try await reopened.original(id: "../sample") }
        try Data([0, 1]).write(to: folder.appendingPathComponent(charxID + ".source"))
        await #expect(throws: CocoaError.self) { try await reopened.original(id: charxID) }
    }

    @Test func cardScriptRequiresExplicitConsentAndLegacyFieldsStillDecode() throws {
        let card = try StoryTavernCardParser.parse(data: source)
        var fields = card.fields
        #expect(fields.enabledHelperScripts.isEmpty)
        #expect(fields.helperScripts?.first?.helperScriptJSON?.contains("index") == true)
        fields.helperScriptsAllowed = true
        #expect(fields.enabledHelperScripts.map(\.id) == ["ink"])
        fields.setScriptIncluded(false, id: "ink")
        #expect(fields.enabledHelperScripts.isEmpty)
        fields.setScriptIncluded(true, id: "ink")
        #expect(fields.enabledHelperScripts.count == 1)
        #expect(card.fields.enabledHelperScripts.isEmpty)
        var folders = try StoryTavernCardParser.parse(data: Data(#"""
        {"name":"渡客","creator_notes":"hello","creator_notes_multilingual":{"zh":"你好"},
         "extensions":{"regex_scripts":[{"id":"old-rule","findRegex":"/x/","replaceString":"y","placement":[2],"runOnEdit":true}],
         "SPreset":{"RegexBinding":{"regexes":[{"findRegex":"y","replaceString":"z","placement":[2],"runOnEdit":false}]}},
         "tavern_helper":{"scripts":[{"enable":false,"children":[{"enabled":true,"id":"a","content":"inert"}]},
         {"enabled":true,"scripts":[{"id":"b","content":"inert"}]}]}}}
        """#.utf8)).fields
        folders.helperScriptsAllowed = true
        #expect(folders.translatedNotes == ["zh": "你好", "en": "hello"])
        #expect(folders.helperScripts?.count == 2 && folders.enabledHelperScripts.map(\.id) == ["b"])
        #expect(folders.regexRules.compactMap(\.runOnEdit) == [true, false])
        let pipeline = StoryRegexPipeline().addingPresetRules(folders.regexRules, origin: .card)
        #expect(pipeline.editedSource("xx") == "yx")
        #expect(pipeline.apply(.source, to: "yy", placement: .narration) == "zy")
        folders.setRegexEnabled(false, at: 0)
        #expect(folders.regexRules.first?.enabled == false && folders.regexRules.first?.placement == [2])
        #expect(folders.regexRules.first?.runOnEdit == true)
        #expect(folders.regexRules.first?.scriptID == "old-rule")
        let saved = try JSONEncoder().encode(StoryCharacterProfile(tavernCard: fields))
        let decoded = try JSONDecoder().decode(StoryCharacterProfile.self, from: saved)
        #expect(decoded.tavernCard == fields && decoded.cast == nil)
        let flat = try StoryTavernCardParser.parse(data: Data(#"{"char_name":"猫","char_persona":"怕水","char_greeting":"喵","example_dialogue":"示例"}"#.utf8))
        #expect(flat.name == "猫" && flat.description == "怕水" && flat.firstMessage == "喵" && flat.mesExample == "示例")
        let literal = StoryCast(playerName: "$1 {{char}}", characterName: "猫")
        #expect(literal.renderGreeting("{{USER}} / {{ char }}") == "$1 {{char}} / 猫")
        let heavy = String(repeating: "灯", count: 100_000)
        let flatData = try JSONSerialization.data(withJSONObject: ["name": "渡客", "description": heavy, "future": ["unknown": true]])
        let parsed = try StoryTavernCardParser.parse(data: flatData)
        #expect(parsed.description == heavy && parsed.originalData == flatData)
    }

    @Test func chapterChoiceReadsOnlySelectedTXTAndEPUBWithoutMovingProgress() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let txt = f.root.appendingPathComponent("fixture.txt")
        let text = "第一章 北边\n未选的前文。\n第二章 南边\n选中的😀正文。\n第三章 渡口\n未选的后文。"
        try (Data([0xef, 0xbb, 0xbf]) + Data(text.utf8)).write(to: txt)
        let book = try await f.install(txt).book
        let epub = try await f.install(f.archive()).book
        let before = try await f.store.books()
        let chapters = try await f.service.storyOpeningChapters(for: book)
        let second = try #require(chapters.first { $0.title == "第二章 南边" })
        let cast = StoryCast(playerName: "甲", characterName: "乙", mode: .roleplay, isPureTavern: false)
        let profile = cast.applying(to: .init())
        let session = try await f.service.startStory(book: book, roleKind: .original, roleName: "甲", premise: "",
                                                    profile: profile, chapter: second)
        #expect(session.opening == "第二章 南边\n选中的😀正文。")
        #expect(!session.isStandalone && session.profile?.cast?.openingChapter == second)
        let lore = try await f.store.storyWorldBookEntries(sessionID: session.id).map(\.content).joined()
        #expect(!lore.contains("未选的"))
        let epubChoices = try await f.service.storyOpeningChapters(for: epub)
        let tail = try #require(epubChoices.first { $0.title == "Second" })
        let other = try await f.service.startStory(book: epub, roleKind: .original, roleName: "乙", premise: "", chapter: tail)
        #expect(other.opening.contains("Second chapter") && !other.opening.contains("First chapter"))
        await #expect(throws: LibraryError.self) {
            try await f.service.startStory(book: epub, roleKind: .original, roleName: "甲", premise: "", chapter: second)
        }
        let sessions = try await f.store.storySessions()
        #expect(sessions.count == 2 && sessions.contains(session) && sessions.contains(other))
        #expect(try await f.store.books() == before)
    }

    @Test func sharedEPUBChapterRequiresBothTextBoundaries() throws {
        let one = EPUBNavigationItem(title: "首", path: "shared", fragment: "1")
        let two = EPUBNavigationItem(title: "尾", path: "shared", fragment: "2")
        let excerpt = try LibraryService.epubChapterExcerpt(one, siblings: [one, two], nodes: ["封面", "首", "来访", "尾", "离开"])
        #expect(excerpt == "首\n来访")
        #expect(throws: StoryLaunchError.self) {
            try LibraryService.epubChapterExcerpt(one, siblings: [one, two], nodes: ["首", "来访", "离开"])
        }
    }

    @Test func perCardPlayersAreExplicitCopiesAndKeepBranchSettingsSeparate() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let folder = f.root.appendingPathComponent("templates")
        let archive = StoryCharacterCardArchive(root: folder)
        var manual = StoryCastMember(name: "船夫", description: "守渡口")
        manual.modelProfileID = UUID()
        manual.speechVoiceID = "private-voice"
        manual.privateKnowledge = [.init(text: "旧局秘密")]
        let original = try await archive.saveCharacter(manual.card)
        let sameName = try await archive.saveCharacter(manual.card)
        let sourceID = try #require(original.sourceID)
        let unrelated = try #require(sameName.sourceID)
        #expect(unrelated != sourceID)
        let bytes = try await archive.original(id: sourceID)
        let exported = String(decoding: bytes, as: UTF8.self)
        #expect(!exported.contains("旧局秘密") && !exported.contains("private-voice"))
        manual.card = original.fields
        var first = StoryCast(playerName: "过客", persona: "守桥人")
        first.personas[0].usesCharacterProfile = true
        first.add(manual)
        let firstSession = try await f.service.startStory(book: nil, roleKind: .original, roleName: "过客", premise: "",
                                                         profile: first.applying(to: .init()))
        #expect(try await archive.playerTemplates(for: sourceID).isEmpty)
        var actor = first.personas[0]
        try await archive.keepPlayer(actor, for: sourceID)
        actor.description = "听雨的人"
        try await archive.keepPlayer(actor, for: sourceID)
        try await archive.keepPlayer(actor, for: sourceID)
        let restored = StoryCharacterCardArchive(root: folder)
        let templates = try await restored.playerTemplates(for: sourceID)
        #expect(templates.map(\.description) == ["听雨的人", "守桥人"])
        #expect(try await restored.playerTemplates(for: unrelated).isEmpty)
        #expect(try await restored.personas().isEmpty)
        let chosen = try #require(templates.first)
        var second = StoryCast(playerName: "旅客")
        second.add(.init(card: original.fields))
        second.reusePlayer(chosen.makePlayer())
        #expect(second.activePersona?.id != actor.id && second.activePersona?.usesCharacterProfile == false)
        let another = try await f.service.startStory(book: nil, roleKind: .original, roleName: "旅客", premise: "",
                                                    profile: second.applying(to: .init()))
        #expect(another.personaText == "听雨的人" && another.speakerKnowledge.isEmpty && another.speakerProfileID == nil)
        #expect(another.profile?.cast?.speaker?.speechVoiceID == nil)
        second.personas[1].description = "新局改写"
        let edited = try await f.service.updateStoryCast(second, expected: another)
        #expect(edited.personaText == "新局改写")
        #expect(try await restored.playerTemplates(for: sourceID) == templates)
        try await restored.removePlayer(chosen.id, for: sourceID)
        #expect(try await restored.playerTemplates(for: sourceID).count == 1)
        #expect(try await restored.original(id: sourceID) == bytes)
        try await restored.remove(id: sourceID)
        #expect(try await restored.playerTemplates(for: sourceID).isEmpty)
        let sessions = try await f.store.storySessions()
        #expect(sessions.contains(firstSession) && sessions.contains(edited))
        #expect(firstSession.speakerKnowledge == ["旧局秘密"] && firstSession.personaText == "守桥人")
    }

    @Test func defaultPersonaFollowsNewStartingCardButNeverReplacesChatOrManualIdentity() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let root = f.root.appendingPathComponent("identity-defaults")
        let archive = StoryCharacterCardArchive(root: root)
        let card = try await archive.importCard(source)
        let cardID = try #require(card.sourceID)
        let global = StoryPersona(name: "旅人", description: "默认说明", usesCharacterProfile: true)
        let local = StoryPersona(name: "掌柜", description: "专属说明")
        try await archive.savePersona(global)
        let templates = try await archive.keepPlayer(local, for: cardID)
        let linked = try #require(templates.first)
        #expect(try await archive.suggestedPlayer(for: cardID) == nil)
        try await archive.setDefaultPlayer(global.id)
        try await archive.setDefaultPlayer(linked.id, for: cardID)
        await #expect(throws: StoryLaunchError.self) { try await archive.setDefaultPlayer(global.id, for: cardID) }
        let reopened = StoryCharacterCardArchive(root: root)
        let suggested = try await reopened.suggestedPlayer(for: cardID)
        let fallback = try await reopened.suggestedPlayer(for: nil)
        #expect(suggested?.name == "掌柜" && suggested?.cardID == cardID && fallback?.name == "旅人")
        var cast = StoryCast()
        var prefill = StoryPlayerPrefill(placeholder: cast.personas[0])
        let appliedGlobal = prefill.apply(fallback, for: nil, to: &cast)
        #expect(appliedGlobal)
        #expect(cast.activePersona?.id != global.id && cast.activePersona?.usesCharacterProfile == false)
        cast.add(.init(card: card.fields))
        let acceptedLateGlobal = prefill.apply(fallback, for: nil, to: &cast)
        #expect(!acceptedLateGlobal)
        let appliedLinked = prefill.apply(suggested, for: cardID, to: &cast)
        #expect(appliedLinked)
        #expect(cast.activePersona?.name == "掌柜" && cast.personas.count == 1)
        cast.personas[0].name = "局内指定"
        prefill.recordEdit(cast)
        let replacedManual = prefill.apply(suggested, for: cardID, to: &cast)
        #expect(!replacedManual)
        let saved = try await f.service.startStory(book: nil, roleKind: .original, roleName: "", premise: "",
                                                   profile: cast.applying(to: .init()))
        try await archive.removePlayer(linked.id, for: cardID)
        #expect(try await archive.defaultPlayerID(for: cardID) == nil)
        #expect(try await archive.suggestedPlayer(for: cardID) == fallback)
        try await archive.deletePersona(id: global.id)
        #expect(try await archive.suggestedPlayer(for: cardID) == nil)
        let rows = try await f.store.storySessions()
        let reloaded = try #require(rows.first { $0.id == saved.id })
        #expect(reloaded.playerName == "局内指定" && reloaded.personaText == "专属说明")
    }

    @Test func changingPersonaDetachesOnlyExactBuilderFieldsAndKeepsAuthoredPremise() throws {
        let profile = StoryCharacterProfile(gender: "男", age: "三十", identity: "旧身份", personality: "健谈",
                                            background: "旧故乡", entryHook: "失船")
        let fields = "性别：男；年龄：三十；身份：旧身份；性格：健谈；来历：旧故乡；入场：失船"
        let note = "桥下有信；勿折返"
        let combined = profile.novelPremise(note: note)
        #expect(combined == fields + "；" + note)
        func legacy(_ premise: String) -> StorySession {
            StorySession(id: UUID(), bookID: "book", versionID: "version", bookTitle: "桥", roleKind: .original,
                         roleName: "甲", premise: premise, opening: "引文", presetID: nil, createdAt: Date(), profile: profile)
        }
        var session = legacy(combined)
        #expect(session.activePremise == combined)
        var cast = StoryCast(session: session)
        session.profile = cast.applying(to: profile)
        #expect(session.activePremise == combined)
        cast.reusePlayer(.init(name: "乙", description: "新身份"))
        for pure in [true, false] {
            cast.isPureTavern = pure
            session.profile = cast.applying(to: profile)
            #expect(session.activePremise == note && session.premise == combined)
            let brief = StorySceneBrief(session: session, turns: [], memory: .empty, action: "过桥")
            let messages = brief.history.map(\.content).joined(separator: "\n")
            #expect(messages.contains(note) && messages.contains("引文"))
            #expect(!messages.contains("旧身份") && !messages.contains("旧故乡"))
            #expect(brief.entries.first?.text.contains("新身份") == true)
        }
        var noNote = legacy(fields)
        noNote.profile = cast.applying(to: profile)
        #expect(noNote.activePremise.isEmpty)
        for raw in [note + "；" + fields, "身份：旧身份；" + note, fields + "记"] {
            var manual = legacy(raw)
            manual.profile = cast.applying(to: profile)
            #expect(manual.activePremise == raw)
        }
    }

    @Test func previewLinksOnlyExactCardAndFrozenChapterWithoutGuessingFromNames() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let book = try await f.install(f.archive()).book
        let choice = try #require(try await f.service.storyOpeningChapters(for: book).last)
        let card = try StoryTavernCardParser.parse(data: source)
        let id = try #require(card.sourceID)
        var cast = StoryCast(playerName: "过客")
        cast.add(.init(card: card.fields))
        var peer = StoryCastMember(name: "船夫")
        peer.isPresent = false
        cast.add(peer)
        let branch = try await f.service.startStory(book: book, roleKind: .original, roleName: "过客", premise: "",
                                                   profile: cast.applying(to: .init()), chapter: choice)
        let child = try await f.service.forkStory(sessionID: branch.id, after: 0, expectedCount: 0)
        var changed = StoryCast(session: child)
        changed.members[0].card.nickname = "新名"
        changed.setPresent(true, id: peer.id)
        _ = try await f.service.updateStoryCast(changed, expected: child)
        // A mention of the source hash in a player's description is not a character link.
        let unrelated = StoryCast(playerName: "过客", characterName: "阿灯", persona: id)
        _ = try await f.service.startStory(book: nil, roleKind: .original, roleName: "过客", premise: "",
                                          profile: unrelated.applying(to: .init()))
        let rows = try await f.service.storyCardConnections(for: id)
        #expect(rows.count == 2 && rows.allSatisfy { $0.chapterTitle == "Second" && $0.chapterNumber == 2 })
        let parentRow = try #require(rows.first { $0.id == branch.id })
        let childRow = try #require(rows.first { $0.id == child.id })
        #expect(parentRow.names == ["阿灯"] && parentRow.coStars.first?.name == "船夫")
        #expect(parentRow.coStars.first?.present == false && childRow.coStars.first?.present == true)
        #expect(childRow.names == ["新名"] && childRow.parentSessionID == branch.id && childRow.forkSequence == 0)
        #expect(try await f.service.storyCardConnections(for: "unknown").isEmpty)
        try await f.store.deleteStorySession(id: child.id)
        #expect(try await f.service.storyCardConnections(for: id) == [parentRow])
        #expect(try await f.store.storyTurns(sessionID: branch.id).isEmpty)
    }

    @Test func speakerSelectionHonorsMentionsPresenceOrderAndRerolls() throws {
        let card = try StoryTavernCardParser.parse(data: source)
        var cast = StoryCast(playerName: "旅人")
        let first = StoryCastMember(name: "Ann")
        var second = StoryCastMember(card: card.fields)
        second.modelProfileID = UUID()
        second.card.helperScriptsAllowed = true
        second.privateKnowledge = [.init(text: "蓝纸"), .init(text: "已关闭", enabled: false)]
        let third = StoryCastMember(name: "守门人")
        var hidden = StoryCastMember(name: "隐士")
        hidden.isPresent = false
        for actor in [first, second, hidden, third] { cast.add(actor) }
        func session(_ mode: StoryGroupSpeakerMode) -> StorySession {
            var group = cast
            group.speakerMode = mode
            return StorySession(id: UUID(), bookID: "", versionID: "", bookTitle: "会面", roleKind: .original,
                                roleName: "旅人", premise: "", opening: "", presetID: nil, createdAt: Date(),
                                profile: group.applying(to: .init()))
        }
        func turn(_ n: Int, _ actor: StoryCastMember) -> StoryTurn {
            .init(id: UUID(), sequence: n, action: "说话", narration: "在。",
                  envelope: .init(kind: .pair, speaker: actor.card.promptName, speakerID: actor.id))
        }
        let natural = session(.natural)
        var legacy = natural
        legacy.profile = nil
        let player = legacy.selectingSpeaker(for: "", turns: [], generationType: .impersonate)
        #expect(player.isPlayerImpersonation && !legacy.isPlayerImpersonation)
        #expect(!player.selectingSpeaker(for: "前行", turns: []).isPlayerImpersonation)
        var manual = session(.manual)
        manual.profile?.cast?.speakerID = second.id
        let writingAsPlayer = manual.selectingSpeaker(for: "", turns: [], generationType: .impersonate)
        #expect(writingAsPlayer.speakerProfileID == nil && writingAsPlayer.speakerKnowledge.isEmpty)
        let resumed = writingAsPlayer.selectingSpeaker(for: "前行", turns: [])
        #expect(resumed.speakerProfileID == second.modelProfileID && resumed.speakerKnowledge == ["蓝纸"])
        let narrator = StoryTurn(id: UUID(), sequence: 2, action: "", narration: "灯亮了。",
                                 envelope: .init(kind: .narrator, speaker: "旁白"))
        for type: StoryGenerationType in [.continue, .regenerate, .swipe] {
            let result = manual.selectingSpeaker(for: "", turns: [turn(1, hidden), narrator], generationType: type)
            #expect(result.isNarratorGeneration && result.characterName == "旁白")
            #expect(result.speakerSelectionIssue == nil && result.speakerID == nil && result.speakerCard == nil)
            #expect(result.speakerProfileID == nil && result.speakerKnowledge.isEmpty && result.castPrompt.isEmpty)
            #expect(result.profile == manual.profile && result.isSameCast(as: manual))
            #expect(result.openingSpeakerName == manual.openingSpeakerName)
            #expect(result.selectingSpeaker(for: "下一幕", turns: [narrator]).speakerID == second.id)
            let restored = try #require(result.selectingGroupMember(second.id))
            #expect(!restored.isNarratorGeneration && restored.speakerCard?.enabledHelperScripts.map(\.id) == ["ink"])
        }
        legacy.profile = StoryCharacterProfile(tavernCard: card.fields)
        let oldNarrator = legacy.selectingSpeaker(for: "", turns: [narrator], generationType: .continue)
        #expect(oldNarrator.isNarratorGeneration && oldNarrator.speakerCard == nil)
        #expect(oldNarrator.profile == legacy.profile && oldNarrator.selectingGroupMember(second.id) == nil)
        let explicit = try #require(writingAsPlayer.selectingGroupMember(first.id))
        let chained = try #require(explicit.selectingGroupMember(third.id))
        #expect(!explicit.isPlayerImpersonation && explicit.speakerID == first.id)
        #expect(chained.routingSourceSpeakerID == second.id && chained.isSameCast(as: manual))
        #expect(chained.selectingGroupMember(hidden.id) == nil && chained.selectingGroupMember(UUID()) == nil)
        var changedManual = manual
        changedManual.profile?.cast?.speakerID = first.id
        #expect(!chained.isSameCast(as: changedManual))
        let selected = natural.selectingSpeaker(for: "Ann，请问 @阿灯 和 @隐士 呢？", turns: [])
        #expect(selected.speakerID == second.id && selected.characterName == "阿灯")
        #expect(selected.speakerProfileID == second.modelProfileID && selected.speakerKnowledge == ["蓝纸"])
        #expect(selected.profile?.tavernCard?.enabledHelperScripts.map(\.id) == ["ink"])
        #expect(selected.isSameCast(as: natural))
        #expect(natural.speakerID == first.id && natural.speakerProfileID == nil && natural.speakerKnowledge.isEmpty)
        #expect(natural.selectingSpeaker(for: "Joanne，灯匠在吗？", turns: []).speakerID == second.id)
        #expect(natural.selectingSpeaker(for: "＠隐士，请转告守门人。", turns: []).speakerID == third.id)
        let history = [turn(1, second), turn(2, first)]
        #expect(session(.manual).selectingSpeaker(for: "@阿灯", turns: history).speakerID == first.id)
        #expect(session(.ordered).selectingSpeaker(for: "@守门人", turns: history).speakerID == second.id)
        #expect(session(.roundRobin).selectingSpeaker(for: "@阿灯", turns: history).speakerID == third.id)
        #expect(natural.selectingSpeaker(for: "继续说。", turns: history).speakerID == third.id)
        for type: StoryGenerationType in [.continue, .regenerate, .swipe] {
            let routed = natural.selectingSpeaker(for: "@守门人", turns: [turn(1, second)], generationType: type)
            #expect(routed.speakerID == second.id && routed.speakerSelectionIssue == nil)
        }
        let blocked = natural.selectingSpeaker(for: "", turns: [turn(1, hidden)], generationType: .regenerate)
        #expect(blocked.speakerSelectionIssue != nil && !blocked.isSameCast(as: natural))
        var stale = natural
        stale.profile?.cast?.members[1].modelProfileID = UUID()
        #expect(!selected.isSameCast(as: stale))
        stale = natural
        stale.profile?.cast?.speakerID = third.id
        #expect(!selected.isSameCast(as: stale))
    }

    @Test func duplicatedCardActorsNeverExchangeLegacyRoutingOrPrivateBindings() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let card = try StoryTavernCardParser.parse(data: source)
        var first = StoryCastMember(card: card.fields)
        var second = StoryCastMember(card: card.fields)
        var third = StoryCastMember(name: "守门人")
        first.modelProfileID = UUID()
        second.modelProfileID = UUID()
        third.modelProfileID = UUID()
        first.privateKnowledge = [.init(text: "甲的灯芯")]
        second.privateKnowledge = [.init(text: "乙的灯芯")]
        third.privateKnowledge = [.init(text: "丙的钥匙")]
        first.card.helperScriptsAllowed = true
        var cast = StoryCast(playerName: "旅人", persona: "本局身份")
        for member in [first, second, third] { cast.add(member) }
        let link = StoryCastRelationship(source: third.id, target: .member(second.id), note: "旧友")
        try cast.saveRelationship(link)
        let original = try await f.service.startStory(book: nil, roleKind: .original, roleName: "旅人", premise: "",
            profile: cast.applying(to: .init()), customOpening: "{{char}}点灯。")
        let entries = try await f.store.storyWorldBookEntries(sessionID: original.id)
        #expect(entries.count == 4 && Set(entries.compactMap { $0.triggers?.speakerID }) == [first.id, second.id])
        for member in [first, second, third] {
            let selected = try #require(original.selectingGroupMember(member.id))
            #expect(selected.isSameCast(as: original) && selected.speakerID == member.id)
            #expect(selected.speakerProfileID == member.modelProfileID)
            #expect(selected.speakerKnowledge == member.privateKnowledge.map(\.text))
            #expect(selected.profile?.cast?.personaID == cast.personaID && selected.personaText == "本局身份")
            #expect(selected.speakerCard?.enabledHelperScripts.count == (member.id == first.id ? 1 : 0))
            let owned = entries.filter { $0.applies(to: selected) }
            #expect(owned.count == (member.id == third.id ? 0 : 2))
            #expect(owned.allSatisfy { $0.triggers?.speakerID == member.id })
        }

        var next = StoryCast(session: original)
        next.setPresent(false, id: second.id)
        let away = try await f.service.updateStoryCast(next, expected: original)
        #expect(away.selectingGroupMember(second.id) == nil)
        #expect(away.profile?.cast?.relationships == [link])
        func message(_ member: UUID?) -> StoryTurn {
            .init(id: UUID(), sequence: 1, action: "", narration: "灯还亮着。",
                  envelope: .init(kind: .assistant, speaker: "阿灯", speakerID: member))
        }
        let unsigned = message(nil)
        for kind: StoryGenerationType in [.swipe, .regenerate, .continue] {
            let ambiguous = away.selectingSpeaker(for: "", turns: [unsigned], generationType: kind)
            #expect(ambiguous.speakerSelectionIssue != nil && !ambiguous.isSameCast(as: away))
            #expect(ambiguous.speakerID == nil && ambiguous.speakerCard == nil && ambiguous.speakerProfileID == nil)
            #expect(ambiguous.speakerKnowledge.isEmpty && ambiguous.castPrompt.isEmpty)
            #expect(!entries.contains { $0.applies(to: ambiguous) })
            let absent = away.selectingSpeaker(for: "", turns: [message(second.id)], generationType: kind)
            #expect(absent.speakerSelectionIssue != nil && absent.speakerCard == nil)
            let active = away.selectingSpeaker(for: "", turns: [message(first.id)], generationType: kind)
            #expect(active.speakerSelectionIssue == nil && active.speakerProfileID == first.modelProfileID)
        }
        for mode: StoryGroupSpeakerMode in [.ordered, .roundRobin, .natural] {
            var automatic = away
            automatic.profile?.cast?.speakerMode = mode
            #expect(automatic.selectingSpeaker(for: "接着说", turns: [unsigned]).speakerID == first.id)
        }
        next.setPresent(true, id: second.id)
        let returned = try await f.service.updateStoryCast(next, expected: away)
        let restored = returned.selectingSpeaker(for: "", turns: [message(second.id)], generationType: .regenerate)
        #expect(restored.speakerID == second.id && restored.speakerProfileID == second.modelProfileID)
        #expect(restored.speakerKnowledge == ["乙的灯芯"] && restored.speakerCard?.enabledHelperScripts.isEmpty == true)
        #expect(try await f.store.storyWorldBookEntries(sessionID: returned.id) == entries)
    }

    @Test func selectedSpeakerAloneContributesPrivateKnowledgeAndPersistsOnReply() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        var cast = StoryCast(playerName: "访客", persona: "手持纸伞")
        cast.speakerMode = .natural
        var first = StoryCastMember(name: "船夫", description: "替{{user}}撑船")
        first.privateKnowledge = [.init(text: "甲的秘密")]
        var second = StoryCastMember(name: "药师", description: "替人辨药")
        second.privateKnowledge = [.init(text: "乙的秘密"), .init(text: "停用资料", enabled: false)]
        cast.add(first)
        cast.add(second)
        let session = try await f.service.startStory(book: nil, roleKind: .original, roleName: "访客", premise: "到渡口",
                                                     profile: cast.applying(to: .init()), customOpening: "{{char}}在桥头。")
        let action = "@药师，请讲。"
        let current = session.selectingSpeaker(for: action, turns: [])
        let config = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!, model: "fixture")
        var settings = StoryTavernConfiguration()
        settings.illustrationMode = .off
        let draft = try await f.service.prepareStoryGeneration(session: current, expectedCount: 0, action: action,
                                                               configuration: config, tavern: settings)
        let turn = try await f.service.runConfirmedStoryGeneration(draft) { _, body in
            let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            let messages = try #require(json["messages"] as? [[String: Any]])
            let text = messages.compactMap { $0["content"] as? String }.joined(separator: "\n")
            #expect(text.contains("乙的秘密") && !text.contains("甲的秘密") && !text.contains("停用资料"))
            #expect(text.contains("替访客撑船") && text.contains("手持纸伞") && text.contains("船夫在桥头。"))
            return "这个方子需再细看。"
        }
        #expect(turn.speakerID == second.id && turn.speakerName == "药师" && turn.playerName == "访客")
        let reopened = try LibraryStore(root: f.managed)
        let turns = try await reopened.storyTurns(sessionID: session.id)
        #expect(turns == [turn])
        let saved = try #require(try await reopened.storySessions().first)
        #expect(saved.speakerID == first.id && saved.openingSpeakerName == "船夫")
        let reroll = saved.selectingSpeaker(for: "", turns: turns, generationType: .regenerate)
        #expect(reroll.speakerID == second.id && reroll.speakerKnowledge == ["乙的秘密"])
        let requested = try #require(saved.selectingGroupMember(second.id))
        settings.requestSpeakerOnly = true
        let projected = try await f.service.prepareStoryGeneration(session: requested, expectedCount: 1, action: "",
                                                                    configuration: config, tavern: settings)
        #expect(projected.speakerName == "药师" && projected.speakingSession.speakerKnowledge == ["乙的秘密"])
        #expect(try await reopened.storySessions().first?.speakerID == first.id)
    }
}
