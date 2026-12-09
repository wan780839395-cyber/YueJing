import Foundation
import Testing
@testable import ReaderDomain

struct StoryPresetPresentationTests {
    private func preset(_ instruction: String = "Write.") throws -> StoryPresetVersion {
        let json = #"""
        {"prompts":[{"identifier":"main","role":"system","content":"\#(instruction)"},{"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"main","enabled":true},{"identifier":"chatHistory","enabled":true}]}],
         "extensions":{"regex_scripts":[{"scriptName":"first","findRegex":"/old/g","replaceString":"BADa","markdownOnly":true}],
         "SPreset":{"RegexBinding":{"regexes":[{"findRegex":"/(BADa)/g","replaceString":"BAD[$1]{{match}}","trimStrings":["BAD"],"placement":[2],"minDepth":1,"maxDepth":2,"markdownOnly":true,"promptOnly":true},
         {"findRegex":"/a/g","replaceString":"unexpected","disabled":true,"markdownOnly":true}]}}}}
        """#
        return try StoryPresetParser.parse(Data(json.utf8), fallbackName: "Fixture")
    }

    @Test func bindingRulesFollowLegacyRulesAndTrimOnlySubstitutions() throws {
        let rules = try preset().regexRules
        #expect(rules.count == 3)
        #expect(rules.last?.enabled == false)
        let pipeline = StoryRegexPipeline().addingPresetRules(rules)
        #expect(pipeline.displayText("outsideBAD old old", depth: 1) == "outsideBAD BAD[a]a BAD[a]a")
        #expect(pipeline.displayText("old", depth: 3) == "BADa")
        #expect(pipeline.apply(.promptHistory, to: "BADa", placement: .narration, depth: 2) == "BAD[a]a")
        #expect(pipeline.apply(.promptHistory, to: "BADa", placement: .action, depth: 2) == "BADa")
        let native = StoryRegexRule(name: "ICU", pattern: "(?s)(BADa)", replacement: "BAD[$1]{{match}}", trimStrings: ["BAD"], enabled: true, stages: [.display], placement: [])
        #expect(StoryRegexPipeline().addingPresetRules([native]).displayText("BADa BADa") == "BAD[a]a BAD[a]a")
    }

    @Test func detailsAndCommentsAreNativeOutsideHTMLPanels() {
        let text = "A<details open><summary>Title</summary>Body</details><comment>Note</comment>B</comment></details>"
        #expect(StoryFrontendBlockParser.split(text) == [.prose("A"), .details(summary: "Title", body: "Body"), .comment("Note"), .prose("B")])
        let panel = "<div><details><summary>Title</summary>Body</details></div>"
        #expect(StoryFrontendBlockParser.split(panel) == [.html(panel)])
    }

    @Test func nyaTagsGameWrapperAndFencedLiterals() {
        let result = StoryThinkingExtractor.extract(from: "<think_nya~>plan</think_nya><report_nya>report</report_nya~><!-- </think> --><game>scene</game>")
        #expect(result.thinking == "plan\n\nreport")
        #expect(result.prose == "scene")
        let sentinel = StoryThinkingExtractor.extract(from: "<think_nya>plan<!-- </think> --><game>scene</game>")
        #expect(sentinel.thinking == "plan" && sentinel.prose == "scene")
        let fenced = "```xml\n<game><think_nya>x</think_nya></game>\n```"
        #expect(StoryThinkingExtractor.extract(from: fenced).prose == fenced)
        #expect(StoryThinkingExtractor.extract(from: "<report_nya>open", allowUnclosed: true).isStreamingThinking)
    }

    @Test func builtInGuidanceYieldsToActiveDefinitionsInDraft() throws {
        var session = StorySession(id: UUID(), bookID: "book", versionID: "v", bookTitle: "青云剑修传", roleKind: .original, roleName: "林", premise: "剑修", opening: "山门", presetID: nil, createdAt: Date())
        let config = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!, model: "fixture")
        func content(_ enabled: Bool, _ preset: StoryPresetVersion?, external: String? = nil) throws -> String {
            var tavern = StoryTavernConfiguration()
            tavern.inlineImageGuidanceEnabled = enabled
            tavern.externalToolsJSON = external.map { Data($0.utf8) }
            let draft = try StoryGenerationBuilder.prepare(session: session, turns: [], preset: preset, action: "Enter", configuration: config, tavern: tavern)
            return draft.messages.map(\.content).joined(separator: "\n")
        }
        let builtIn = StoryInlineImageGuidance.instruction
        #expect(try content(true, nil).contains(builtIn))
        #expect(try !content(false, nil).contains("[img:"))
        #expect(try content(true, preset()).contains(builtIn))
        let owned = try content(true, preset("Use <image_prompt> instead."))
        #expect(owned.contains("Use <image_prompt> instead.") && !owned.contains("[img:"))
        session.profile = StoryTavernCard(name: "Artist", description: "", personality: "", scenario: "", firstMessage: "", mesExample: "", worldBookEntries: [], systemPrompt: "Use [img: card format].").sessionProfile
        let cardOwned = try content(true, nil)
        #expect(cardOwned.contains("[img: card format]") && !cardOwned.contains(builtIn))
        session.profile = nil
        let tools = #"[{"type":"function","function":{"name":"xb_generate_image","description":"render","parameters":{"type":"object","properties":{}}}}]"#
        #expect(try !content(true, nil, external: tools).contains("[img:"))
    }
}

extension StoryPresetPresentationTests {
    @Test func bareSummaryAndRichOptionsDoNotLoseUnparsedContent() {
        let raw = "A<summary>Memo</summary>B<options><option><b>Go</b></option><option>Wait</option><br>3. Ask</options>"
        let parsed = StoryActionSuggestions.extractSmallBlock(from: raw)
        #expect(parsed.choices == ["Go", "Wait", "Ask"])
        #expect(StoryFrontendBlockParser.split(parsed.prose) == [.prose("A"), .details(summary: "剧情小总结", body: "Memo"), .prose("B")])
        let malformed = "A<options><b></b><br></options>B"
        #expect(StoryActionSuggestions.extractSmallBlock(from: malformed).prose == malformed)
    }

    @Test func quoteLayersAndListsKeepOriginalPunctuation() throws {
        let item = try #require(StoryProseLayers.listItem("  2. 【提示】“向左”，她说，「继续」。"))
        #expect(item.marker == "2.")
        let runs = StoryProseLayers.dialogueRuns(item.body)
        #expect(runs.map(\.text).joined() == item.body)
        #expect(runs.filter(\.isDialogue).map(\.text) == ["“向左”", "「继续」"])
        #expect(StoryProseLayers.listItem("---") == nil)
    }

    @Test func timelineIncludesOnlySummariesFromTheirOwnTurns() {
        func turn(_ n: Int, _ text: String) -> StoryTurn { .init(id: UUID(), sequence: n, action: "", narration: text) }
        let a = turn(1, "<think><summary>private</summary></think>Opening"), b = turn(2, "<summary>First</summary>"), c = turn(3, "<details><summary>本幕总结</summary>Second</details>")
        let recap = StoryTurnSummaryRecap.entries(from: [a,b,c])
        #expect(recap.map(\.id) == [b.id, c.id] && recap.map(\.sequence) == [2,3])
        #expect(recap.map(\.text) == ["First", "Second"])
    }

    @Test func illustrationModesPriorityAndSourceAnchors() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite)); defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: StoryInlineImageGuidance.enabledKey)
        #expect(StoryInlineImageGuidance.mode(defaults: defaults) == .off)
        defaults.set("directorAPI", forKey: StoryInlineImageGuidance.modeKey)
        defaults.set(7, forKey: StoryInlineImageGuidance.countKey)
        defaults.set("Ink wash", forKey: StoryInlineImageGuidance.promptKey)
        #expect(StoryInlineImageGuidance.mode(defaults: defaults) == .directorAPI && StoryInlineImageGuidance.count(defaults: defaults) == 3)
        #expect(StoryInlineImageGuidance.prompt(defaults: defaults) == "Ink wash")
        defaults.removeObject(forKey: StoryInlineImageGuidance.promptKey)
        #expect(StoryInlineImageGuidance.prompt(defaults: defaults) == StoryInlineImageGuidance.instruction)
        let source = "<think>private</think>First 🌙\r\n\r\nSecond.\n<summary>Memo</summary>"
        let plan = try #require(try StoryIllustrationDirector.plan(source, limit: 2))
        #expect(plan.paragraphs.map(\.text) == ["First 🌙", "Second."])
        let edited = try plan.applying(#"[{"paragraph":2,"prompt":"Night sky"},{"paragraph":1,"prompt":"Moonlight"}]"#)
        #expect(edited.contains("First 🌙\n[img: Moonlight]") && edited.contains("Second.\n[img: Night sky]"))
        #expect(edited.hasPrefix("<think>private</think>") && edited.hasSuffix("<summary>Memo</summary>"))
        #expect(throws: StoryIllustrationDirector.Failure.self) { try plan.applying(#"[{"paragraph":3,"prompt":"Oops"}]"#) }
        for existing in ["<img src='example'>", "[IMG: existing]"] {
            #expect(try StoryIllustrationDirector.plan(existing, limit: 1) == nil)
        }
        let session = StorySession(id: UUID(), bookID: "b", versionID: "v", bookTitle: "Book", roleKind: .original, roleName: "Reader", premise: "", opening: "Start", presetID: nil, createdAt: Date())
        let config = StoryModelConfiguration(endpoint: URL(string: "https://example.invalid/v1/chat/completions")!, model: "fixture")
        func draft(_ instruction: String) throws -> StoryGenerationDraft {
            var tavern = StoryTavernConfiguration(); tavern.illustrationMode = .directorAPI
            return try StoryGenerationBuilder.prepare(session: session, turns: [], preset: preset(instruction), action: "Act", configuration: config, tavern: tavern)
        }
        let allowed = try draft("Describe the scene.")
        #expect(allowed.permitsIllustrationDirector && !allowed.messages.contains { $0.content.contains(StoryInlineImageGuidance.instruction) })
        #expect(try !draft("Use xb_generate_image").permitsIllustrationDirector)
    }
}

extension StoryPresetPresentationTests {
    @Test func staticAvatarLeavesInlineGuidanceNearActionAndDirectorRequiresConsent() throws {
        let card = StoryTavernCard(name: "Cat", description: "", personality: "", scenario: "", firstMessage: "", mesExample: "", worldBookEntries: [], regexRules: [.init(name: "Avatar", pattern: "/panel/g", replacement: "<img src='cat.png'>", enabled: true, stages: [.display], placement: [])])
        let session = StorySession(id: UUID(), bookID: "b", versionID: "v", bookTitle: "Book", roleKind: .original, roleName: "R", premise: "", opening: "Start", presetID: nil, createdAt: Date(), profile: card.sessionProfile)
        let config = StoryModelConfiguration(endpoint: URL(string: "https://example.invalid/v1/chat/completions")!, model: "m")
        var tavern = StoryTavernConfiguration(); tavern.illustrationMode = .inline
        let draft = try StoryGenerationBuilder.prepare(session: session, turns: [], preset: nil, action: "Go", configuration: config, tavern: tavern)
        let note = try #require(draft.messages.dropLast().last)
        #expect(note.role == "system" && note.content.contains("[img: 英文画面描述]") && note.content.contains("<game>"))
        #expect(draft.messages.last?.content == "Go" && !draft.sceneBrief.history.contains { $0.content.contains("[img:") })
        #expect(StoryInlineImageGuidance.shouldInject(enabled: true, definitions: ["<img src='avatar.png'>"]))
        #expect(!StoryInlineImageGuidance.shouldInject(enabled: true, definitions: ["Use <image_prompt> for output"]))
        #expect(throws: StoryIllustrationDirector.Failure.self) { try StoryIllustrationDirector.selectedModel(summary: nil, chat: config, follow: false) }
        #expect(try StoryIllustrationDirector.selectedModel(summary: nil, chat: config, follow: true).credentialScope == .directorChat)
        #expect(try StoryIllustrationDirector.selectedModel(summary: config, chat: config, follow: true).credentialScope == .directorSummary)
    }

    @Test func nestedThoughtTagsCannotExposeOuterReasoning() {
        let stream = "<thinking>outer<think_nya>inner</think_nya><!-- </think> -->tail"
        let pending = StoryThinkingExtractor.extract(from: stream, allowUnclosed: true)
        #expect(pending.isStreamingThinking && pending.prose.isEmpty)
        let settled = StoryThinkingExtractor.extract(from: stream + "</thinking>Scene")
        #expect(settled.prose == "Scene" && settled.thinking?.contains("tail") == true)
        #expect(StoryThinkingExtractor.extract(from: "A<think>1<think>2</think>3</think>B").prose == "AB")
    }

    @Test func attachedPanelsAndTemplatesAreOpaqueToOptions() {
        let options = "<options><option>Panel only</option></options>"
        let html = "<!DOCTYPE html><html><body><section><details>\(options)</details><script>void 0</script></section></body></html>"
        let decorated = "<game>A</game>```html\n" + html + "\n```\n<background>B</background>"
        let segments = StoryFrontendBlockParser.split(decorated)
        #expect(segments.contains(.html(html + "\n")) && segments.contains(.details(summary: "背景剧情", body: "B")))
        #expect(segments.first == .prose("A"))
        for opaque in [decorated, html, "<template><template>x</template>\(options)</template>", "```txt\n\(options)\n```", "```txt\n\(options)"] {
            #expect(StoryActionSuggestions.extractSmallBlock(from: opaque).prose == opaque)
            #expect(StoryActionSuggestions.extractSmallBlock(from: opaque).choices.isEmpty)
        }
        let mixed = StoryActionSuggestions.extractSmallBlock(from: html + "<choices>Walk</choices>")
        #expect(mixed.prose == html && mixed.choices == ["Walk"])
    }

    @Test func openingDimensionsOfferPlayableChoices() {
        let questions = StoryImmersiveOpeningGenerator.adaptiveOfflineQuestions(for: .xianxia, roleKind: .original, roleName: "林")
        #expect(questions.map(\.dimension) == ["登场姿态与小动作", "性格反差与口癖", "随身旧物与秘密牵绊", "开篇冲突中的本能反应"])
        #expect(questions.allSatisfy { (3...4).contains($0.suggestions.count) && Set($0.suggestions).count == $0.suggestions.count })
    }
}

extension StoryPresetPresentationTests {
    @Test func legacyGenderDefaultsEmptyAndDeclaredAddressIsFirst() throws {
        let old = try JSONDecoder().decode(StoryCharacterProfile.self, from: Data(#"{"identity":"Courier"}"#.utf8))
        #expect(old.gender.isEmpty && !old.formattedAnchorText.contains("性别与称谓："))
        var declared = old; declared.gender = "她 / 船长"
        #expect(declared.formattedAnchorText.hasPrefix("性别与称谓：她 / 船长\n"))
        #expect(try JSONDecoder().decode(StoryCharacterProfile.self, from: JSONEncoder().encode(declared)) == declared)
    }

    @Test func reusableTemplateStoresOnlyPortableCharacterFields() throws {
        let suite = UUID().uuidString, store = StoryCharacterCardStore.self
        let defaults = try #require(UserDefaults(suiteName: suite)); defer { defaults.removePersistentDomain(forName: suite) }
        let profile = StoryCharacterProfile(gender: "she", identity: "pilot", personality: "quiet", background: "harbor", entryHook: "ferry", traits: ["habit":"counts ropes"])
        let visual = StoryCharacterVisualSheet(name: "Lin", isProtagonist: true, appearanceTokens: "silver braid")
        var template = StoryCharacterCardTemplate(name: "Lin", profile: profile, visualSheet: visual)
        try store.save(template, defaults: defaults)
        template.name = "Lin II"; try store.save(template, defaults: defaults)
        let saved = try store.load(defaults: defaults)
        #expect(saved.map(\.name) == ["Lin II"] && saved.first?.id == template.id && saved.first?.appearanceAnchor == "silver braid")
        let target = StoryCharacterProfile(worldGenre: "current branch", qaRecords: [.init(dimension: "old", question: "old", answer: "old")])
        let applied = try #require(saved.first).applying(to: target)
        #expect(applied.gender == profile.gender && applied.identity == profile.identity && applied.traits == profile.traits && applied.worldGenre == target.worldGenre && applied.qaRecords.isEmpty)
        try store.delete(id: template.id, defaults: defaults)
        #expect(try store.load(defaults: defaults).isEmpty)
    }

    @Test func foundationQuestionsLeadWithAddressAndFallBackByDimension() async throws {
        typealias G = StoryImmersiveOpeningGenerator
        let questions = G.foundationOfflineQuestions(for: .urbanModern, roleKind: .original, roleName: "林")
        #expect(questions.compactMap(\.dimension) == ["性别与称谓", "身份与来历", "性格底色与说话腔调", "眼下入场契机"])
        #expect(Array(questions[0].suggestions.prefix(3)) == ["男，用‘他’", "女，用‘她’", "按开篇称谓"])
        let fixture = try EPUBLibraryFixture(); defer { fixture.remove() }
        let book = try await fixture.install(fixture.archive()).book
        let config = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!, model: "local")
        let draft = try G.prepareQuestionsDraft(book: book, excerpt: "手机响了。", chapterTitles: [], roleKind: .original, roleName: "林", configuration: config, foundation: true)
        let fallback = try await G.generateQuestions(draft) { _, _ in "[]" }
        #expect(fallback.compactMap(\.dimension) == questions.compactMap(\.dimension))
    }

    @Test func advisorUsesOnlyOpeningAndReturnsOneAnswerAndTwoIdeas() async throws {
        typealias G = StoryImmersiveOpeningGenerator
        let config = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!, model: "local")
        let draft = try G.prepareAdvisorDraft(excerpt: String(repeating: "前", count: 1600) + "后文标记", dimension: "身份与来历", style: "谨慎但不憋屈", configuration: config)
        let result = try await G.generateAdvisorSuggestion(draft) { _, body in
            let body = String(decoding: body, as: UTF8.self)
            #expect(!body.contains("后文标记") && body.contains("身份与来历") && body.contains("谨慎但不憋屈"))
            return #"{"answer":"先问来意。","alternatives":["站在门边。","等对方报上姓名。"]}"#
        }
        #expect(result.answer == "先问来意。" && result.alternatives == ["站在门边。", "等对方报上姓名。"])
        await #expect(throws: G.AdvisorError.self) {
            try await G.generateAdvisorSuggestion(draft) { _, _ in #"{"answer":"A","alternatives":["B","B"]}"# }
        }
    }
}

extension StoryPresetPresentationTests {
    @Test func portraitCompositionUsesTheSameMainStyleForBothRoles() throws {
        let style = try #require(StoryImageStylePreset.builtInPresets.first { $0.id == "guofeng-ink" })
        let profile = StoryCharacterProfile(gender: "女", identity: "信使", personality: "沉静", traits: ["习惯":"挽袖"])
        var sheet = StoryCharacterVisualSheet(name: "林", isProtagonist: true, appearanceTokens: "乌发", outfitTokens: "青袍", weaponAndPropsTokens: "铜铃", roleTag: "访客", notes: "利落", favorabilityImpression: "从容")
        func prompt() -> String { StoryImageGenerator.characterPortraitPrompt(for: sheet, stylePrompt: "临江古城", profile: profile, stylePreset: style) }
        let hero = prompt()
        for text in [style.promptTokens, "乌发", "青袍", "铜铃", "信使", "挽袖", "waist-up", "rim light", "临江古城"] { #expect(hero.contains(text)) }
        sheet.isProtagonist = false
        let supporting = prompt()
        #expect(supporting.contains(style.promptTokens) && supporting.contains("利落") && supporting.contains("从容") && !supporting.contains("信使"))
    }

    @Test func portraitReadinessRequiresDrawableInformationNotJustAName() {
        var sheet = StoryCharacterVisualSheet(name: "林", isProtagonist: true)
        #expect(sheet.hasPortraitBasics(profile: StoryCharacterProfile(gender: "女")) == false)
        #expect(sheet.hasPortraitBasics(profile: StoryCharacterProfile(gender: "女", background: "山城")))
        sheet.isProtagonist = false; sheet.outfitTokens = "青袍"
        #expect(sheet.hasPortraitBasics(profile: StoryCharacterProfile(gender: "女", identity: "信使")) == false)
        sheet.roleTag = "配角"; #expect(sheet.hasPortraitBasics())
        sheet.roleTag = ""; sheet.outfitTokens = ""; sheet.appearanceTokens = "乌发"; #expect(sheet.hasPortraitBasics())
        sheet.name = "  "; #expect(sheet.hasPortraitBasics() == false)
    }

    @Test func portraitFingerprintIgnoresRelationshipUpdatesAndRejectsConcurrentWork() throws {
        let session = UUID(), suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite)); defer { defaults.removePersistentDomain(forName: suite) }
        typealias Store = StoryCharacterVisualStore
        var sheet = StoryCharacterVisualSheet(name: "林", appearanceTokens: "silver braid")
        func pending(_ style: StoryImageStylePreset? = nil) -> [UUID] {
            Store.portraitCandidates(sessionID: session, profile: nil, stylePreset: style, defaults: defaults).map(\.id)
        }
        Store.upsert(sheet, sessionID: session, defaults: defaults)
        #expect(pending() == [sheet.id])
        let stored = try Store.beginPortrait(sheet, sessionID: session, profile: nil, stylePreset: nil, automatic: true, defaults: defaults)
        #expect(pending().isEmpty)
        #expect(throws: CancellationError.self) { try Store.beginPortrait(sheet, sessionID: session, profile: nil, stylePreset: nil, automatic: true, defaults: defaults) }
        sheet = try Store.finishPortrait(sheet, sessionID: session, profile: nil, stylePreset: nil, wasStored: stored, path: "saved-portrait", turn: 0, defaults: defaults)
        Store.endPortrait(sheet, sessionID: session)
        sheet.favorabilityImpression = "now friendly"; sheet.notes = "new note"; sheet.favorabilityReason = "helped"
        Store.upsert(sheet, sessionID: session, defaults: defaults)
        #expect(pending().isEmpty)
        #expect(pending(StoryImageStylePreset.builtInPresets[1]) == [sheet.id])
        sheet.outfitTokens = "new blue coat"; Store.upsert(sheet, sessionID: session, defaults: defaults)
        #expect(pending() == [sheet.id])
    }
}
