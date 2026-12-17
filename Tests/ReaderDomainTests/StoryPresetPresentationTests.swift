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

    // A highlighted name is still prose when panels are folded. A hidden
    // thought cannot be spoken or promoted into the player's choice list.
    @Test func inlineProseSharesVisibilityWithSpeechChoicesAndFoldedHistory() {
        let name = #"<span style="background-color:transparent; opacity:0.7; color:rgb(255,0,0)">青羽</span>"#
        let shift = #"<span title="展开 > 收起" role="button" aria-expanded="false" style="color:transparent">密语<options>1. 偷听</options></span>"#
        let line = "她叫\(name)，\(shift)停在门口。"
        #expect(StoryFrontendBlockParser.split(line) == [.inlineHTML(source: line, fallback: "她叫青羽，…停在门口。")])
        let speech = StoryFrontendBlockParser.narrativeProse(in: line)
        #expect(speech.contains("她叫青羽") && speech.contains("停在门口"))
        #expect(!speech.contains("密语") && !speech.contains("偷听"))
        let draft = StoryActionSuggestions.extractSmallBlock(from: line + "<options><option>\(name)</option><option>离开</option></options>")
        #expect(draft.prose == line)
        #expect(draft.choices == ["青羽", "离开"])
        let accent = #"<span title="展开 > 收起"><b>青</b>羽</span>"#
        let example = #"<span title="<options>1. 假行动</options>">灯</span>"#
        let visible = "她叫\(accent)。"
        #expect(StoryFrontendBlockParser.narrativeProse(in: visible) == "她叫青羽。")
        let actions = StoryActionSuggestions.extractSmallBlock(from: example +
            "<options><option>\(accent)</option><option>歇脚</option></options>")
        #expect(actions.prose == example && actions.choices == ["青羽", "歇脚"])
        let siblings = "<span>夜<!-- </span> --><span hidden><b>密</b></span>幕</span>"
        #expect(StoryFrontendBlockParser.split(siblings) == [.inlineHTML(source: siblings, fallback: "夜…幕")])
        #expect(StoryFrontendBlockParser.narrativeProse(in: siblings) == "夜\n幕")
        for style in ["color:rgba(255,0,0,0)", "color:rgb(255 0 0 / 0)", "opacity:0.00", "display:none"] {
            let concealed = "<span style=\"\(style)\">内心</span>"
            #expect(StoryFrontendBlockParser.split(concealed) == [.inlineHTML(source: concealed, fallback: "…")])
            #expect(StoryFrontendBlockParser.narrativeProse(in: concealed).isEmpty)
        }
    }

    // Inline layouts can span consecutive lines. Keep native paragraphs and
    // complete escaped / nested illustration tags outside the web document.
    @Test func inlineDialoguePreservesIllustrationBoundariesAndNativeParagraphs() {
        let accent = "<span style='color:red'>光</span>"
        let rows = (1...90).map { "第\($0)盏\(accent)" }
        let dialogue = rows.joined(separator: "\n")
        let fallback = dialogue.replacingOccurrences(of: accent, with: "光")
        let panel = StoryProseSegment.inlineHTML(source: dialogue, fallback: fallback)
        #expect(StoryFrontendBlockParser.split(dialogue) == [panel])
        #expect(StoryFrontendBlockParser.split(dialogue + "\n幕间\n" + dialogue) == [panel, .prose("\n幕间\n"), panel])
        for prompt in ["远山 [夜间] 船影", "月光] 渡船"] {
            let tag = prompt.contains("[") ? "[img: \(prompt)]" : StoryImageTagParser.tag(for: prompt)
            let scene = dialogue + tag + dialogue
            #expect(StoryFrontendBlockParser.split(scene) == [panel, .prose(tag), panel])
            #expect(StoryImageTagParser.split(tag) == [.imagePrompt(prompt)])
            #expect(!StoryFrontendBlockParser.narrativeProse(in: scene).contains(prompt))
            let source = "<span title='\(tag)'>星<b>\(tag)</b>夜</span><span hidden>\(tag)</span>"
            let content = StoryFrontendBlockParser.inlineIllustrations(in: source, fallback: "星\(tag)夜…")
            #expect(content.html == "<span title='\(tag)'>星<b></b>夜</span><span hidden>\(tag)</span>")
            #expect(content.fallback == "星夜…" && content.prompts == [prompt])
            // Equal prompts on adjacent native and inline cards still belong
            // to different saved images after a reopen.
            let repeated = tag + "<span>星\(tag)夜\(tag)</span>"
            let order = StoryShotOrder(text: repeated, segments: StoryImageTagParser.split(repeated))
            #expect(order.ordinal(proposed: nil, slot: "0-text-0", original: prompt) == 0)
            #expect(order.ordinal(proposed: nil, slot: "1-html-1-0", original: prompt) == 1)
            #expect(order.ordinal(proposed: nil, slot: "1-html-1-1", original: prompt) == 2)
            #expect(order.ordinal(proposed: nil, slot: "1-html-1-2", original: prompt) == nil)
        }
    }

    // A styled disclosure or a JS-populated mount owns a single document.
    // Never execute a commented-out example or an incomplete streaming tail.
    @Test func mixedPanelsKeepAuthorMarkupWithoutReplayingOrActivatingExamples() {
        let title = "<details><summary><span>关系<span>面板</span></span></summary>故人</details>"
        let root = "<div id='ledger'></div>"
        let setup = "<style>#ledger{color:blue}</style>\n<script>document.querySelector('#ledger').textContent='灯塔'</script>"
        #expect(StoryFrontendBlockParser.split("甲\(title)乙\(root)\(setup)丙") ==
                [.prose("甲"), .html(title), .prose("乙"), .html(root + setup), .prose("丙")])
        #expect(StoryFrontendBlockParser.split(root + "正文" + setup) == [.html(root), .prose("正文"), .html(setup)])
        #expect(StoryFrontendBlockParser.split("前<!--<html>\(setup)</html>-->后") == [.prose("前后")])
        #expect(StoryFrontendBlockParser.split("前<span hidden>密语\(setup)") == [.prose("前…")])
        #expect(StoryFrontendBlockParser.narrativeProse(in: "前<span hidden>密语\(setup)") == "前")
        #expect(StoryFrontendBlockParser.split("临别时<b>他挥手") == [.prose("临别时他挥手")])
        #expect(StoryFrontendBlockParser.split("临别时<b hidden>密语") == [.prose("临别时…")])
        let caption = "<span title='<think>示例</think>'>渡口</span>见。"
        #expect(StoryThinkingExtractor.extract(from: caption, allowUnclosed: true).prose == caption)

        // The prompt may itself illustrate an incomplete tag. It must not
        // swallow the actual mask after the image when tag matches are reused.
        let prompt = "[img: panel <span ]"
        let mask = "<span hidden>密语</span>"
        let mixed = root + prompt + mask + "清晨"
        #expect(StoryFrontendBlockParser.split(mixed) == [
            .html(root), .prose(prompt), .inlineHTML(source: mask + "清晨", fallback: "…清晨")
        ])
        #expect(StoryFrontendBlockParser.literalProse(in: mixed) == [prompt, "清晨"])
        let partial = root + root + "<div>开头<div>已完整</div>"
        #expect(StoryFrontendBlockParser.split(partial) == [
            .html(root), .html(root), .prose("<div>开头"), .html("<div>已完整</div>")
        ])
    }

    // A disabled or concealed row is not a draft. Visible neighbors, player
    // placeholders and the undisclosed original must survive the projection.
    @Test func nativeChoicesAndNarrationKeepOnlyVisibleAuthorText() {
        let visible = #"<strong title="not hidden > label" style="color:rgb(255,0,0)">回家</strong>"#
        let hidden = "<b hidden>密语<template>示例</template>尾声</b>"
        let excluded = "<choices hidden>1. 剧透</choices><comment hidden>答案</comment><details hidden>解谜</details>"
        let list = """
        <options title="next > step"><option>\(visible)</option>
        <option hidden>隐藏内容</option><option aria-disabled="true">不可用</option>
        <option><span style="opacity:0">密语</span><user>停下</option></options>
        """
        let source = visible + hidden + excluded + list
        let parsed = StoryActionSuggestions.extractSmallBlock(from: source)
        #expect(parsed.choices == ["回家", "<user>停下"])
        #expect(parsed.prose == visible + hidden + excluded)
        #expect(StoryFrontendBlockParser.narrativeProse(in: source) == "回家")
        #expect(StoryFrontendBlockParser.split(parsed.prose) == [
            .inlineHTML(source: visible + hidden, fallback: "回家…")
        ])
        #expect(StoryFrontendBlockParser.split("<comment>看\(hidden)海</comment><summary>\(visible)</summary>") ==
            [.comment("看海"), .details(summary: "剧情小总结", body: "回家")])
        let unknown = "<choices><div><button>作者控件</button></div></choices>"
        #expect(StoryActionSuggestions.extractSmallBlock(from: unknown).prose == unknown)
        #expect(StoryFrontendBlockParser.split(unknown) == [.html(unknown)])
        let controls = "<options><button hidden>密语</button><span role='button'>选船</span><li>1. 靠岸</li></options>"
        let initPage = "<script>void 0;</script>"
        let mixed = StoryActionSuggestions.extractSmallBlock(from: controls + initPage)
        #expect(mixed.choices == ["靠岸"])
        #expect(StoryFrontendBlockParser.split(mixed.prose) == [.html(controls + initPage)])
        #expect(StoryFrontendBlockParser.narrativeProse(in: mixed.prose).isEmpty)
        let disabled = "<choices><button disabled>等待</button></choices>"
        #expect(StoryActionSuggestions.choices(for: disabled).isEmpty)
        #expect(StoryFrontendBlockParser.split(disabled) == [.html(disabled)])
        let bare = StoryActionSuggestions.extractSmallBlock(from: "<choices>1. 继续</choices>")
        #expect(bare.choices == ["继续"] && bare.prose.isEmpty)
        #expect(StoryFrontendBlockParser.split(bare.prose).isEmpty)
    }

    // A script sample or a concealed image must never steal the next
    // occurrence of the same prompt when the user reopens a saved scene.
    @Test func galleryOrderSkipsPanelSourceAndPreservesVisibleOccurrences() {
        let image = "[img: lamp]"
        let marker = StoryImageTagParser.tag(for: "夜 [雨] ]")
        let setup = """
        <div title="a > b \(image)"><span hidden>\(image)</span>
        <script>const text = '[img: incomplete';</script><style>p::after{content:'\(image)'}</style>
        <template>\(image)</template><!--\(image)--><div hidden><div></div>\(image)</div>
        """
        let panel = setup + marker + image + "</div>"
        #expect(StoryImageTagParser.split(panel) == [.text(setup), .imagePrompt("夜 [雨] ]"), .imagePrompt("lamp"), .text("</div>")])
        let text = image + panel + image
        let order = StoryShotOrder(text: text, segments: StoryImageTagParser.split(text))
        #expect(order.ordinal(proposed: nil, slot: "0-text-0", original: "lamp") == 0)
        #expect(order.ordinal(proposed: nil, slot: "1-html-1-0", original: "夜 [雨] ]") == 1)
        #expect(order.ordinal(proposed: nil, slot: "1-html-1-1", original: "lamp") == 2)
        #expect(order.ordinal(proposed: nil, slot: "2-text-0", original: "lamp") == 3)
        #expect(order.ordinal(proposed: nil, slot: "1-html-1-2", original: "lamp") == nil)
        let page = "<div><script>const hint='[img: unfinished';</script></div>"
        #expect(StoryImageTagParser.removingPrompts(from: page + "船头" + image + "灯火") == page + "船头灯火")
        #expect(StoryImageTagParser.removingPrompts(from: "船头[img: unfinished") == "船头")
        let original = page + "船头" + image + "灯火" + image
        var locations = [Range<String.Index>]()
        _ = StoryImageTagParser.split(original) { range, _ in locations.append(range) }
        #expect(locations.map { String(original[..<$0.lowerBound]) } == [page + "船头", page + "船头" + image + "灯火"])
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

        let heading = #"<summary class="title" role="button" aria-expanded="false" title="x > y">本幕总结</summary>"#
        let body = "与<span style='color:red'>青羽</span>相遇。<span hidden>密语</span>"
        let styled = "<details>\(heading)\(body)</details>"
        #expect(StoryFrontendBlockParser.split(styled) == [.html(styled)])
        let cases = [styled, "<details><summary>剧情总结</summary>\(body)</details>"]
        for text in cases {
            #expect(StoryTurnSummaryRecap.summary(in: text) == "与青羽相遇。")
            for example in ["<div>\(text)</div>", "<span hidden>\(text)</span>",
                            "<details hidden>\(heading)\(body)</details>",
                            "<details><summary hidden>本幕总结</summary>\(body)</details>",
                            "<details>\(heading)<div>网页示例</div></details>"] {
                #expect(StoryTurnSummaryRecap.summary(in: example) == nil)
            }
        }
    }

    @Test func illustrationModesPriorityAndSourceAnchors() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite)); defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(false, forKey: StoryInlineImageGuidance.enabledKey)
        #expect(StoryInlineImageGuidance.mode(defaults: defaults) == .off)
        defaults.set("directorAPI", forKey: StoryInlineImageGuidance.modeKey)
        defaults.set(7, forKey: StoryInlineImageGuidance.countKey)
        defaults.set("Ink wash", forKey: StoryInlineImageGuidance.promptKey)
        #expect(StoryInlineImageGuidance.mode(defaults: defaults) == .directorAPI && StoryInlineImageGuidance.count(defaults: defaults) == 4)
        #expect(StoryInlineImageGuidance.prompt(defaults: defaults) == "Ink wash")
        defaults.removeObject(forKey: StoryInlineImageGuidance.promptKey)
        #expect(StoryInlineImageGuidance.prompt(defaults: defaults) == StoryInlineImageGuidance.instruction)
        let source = "<think>private</think>First 🌙\r\n\r\nSecond.\n<summary>Memo</summary>"
        let plan = try #require(try StoryIllustrationDirector.plan(source, limit: 2))
        #expect(plan.paragraphs.map(\.text) == ["First 🌙", "Second."])
        let edited = try plan.applying(#"[{"paragraph":2,"prompt":"Night sky"},{"paragraph":1,"prompt":"Moonlight"}]"#)
        #expect(edited.text.contains("First 🌙\n[img: Moonlight]") && edited.text.contains("Second.\n[img: Night sky]"))
        #expect(edited.text.hasPrefix("<think>private</think>") && edited.text.hasSuffix("<summary>Memo</summary>"))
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
        #expect(note.role == "system" && note.content.contains("[img: 中文画面描述]") && note.content.contains("<game>"))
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
        #expect(old.gender.isEmpty && old.age.isEmpty && !old.formattedAnchorText.contains("性别："))
        var declared = old; declared.gender = "女"; declared.age = "二十二岁"
        #expect(declared.formattedAnchorText.hasPrefix("性别：女\n年龄：二十二岁\n"))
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
        #expect(questions.compactMap(\.dimension) == ["利益与暗中试探", "陌生人求助与牵连", "顺逆之间的言行反差", "底线与长期执念"])
        #expect(questions.allSatisfy { (3...4).contains($0.suggestions.count) })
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
        func prompt(_ language: StoryIllustrationPromptLanguage? = nil) -> String {
            StoryImageGenerator.characterPortraitPrompt(for: sheet, stylePrompt: "临江古城", profile: profile, stylePreset: style, language: language)
        }
        // Default Chinese portrait prompt follows Chinese director & Chinese style tokens.
        let heroChinese = prompt(.chinese)
        #expect(heroChinese.hasPrefix("85mm 平视半身定妆照") && heroChinese.range(of: "外貌与发饰")!.lowerBound < heroChinese.range(of: "角色气质与身份参考")!.lowerBound)
        for text in [style.effectiveTokens(for: .chinese), "性别：女", "乌发", "青袍", "铜铃", "信使", "挽袖", "临江古城"] {
            #expect(heroChinese.contains(text))
        }
        // English portrait prompt remains intact when English prompt language is selected.
        let heroEnglish = prompt(.english)
        #expect(heroEnglish.hasPrefix("85mm") && heroEnglish.range(of: "Face and hair")!.lowerBound < heroEnglish.range(of: "Profile role context")!.lowerBound)
        for text in [style.promptTokens, "Gender: 女", "乌发", "青袍", "铜铃", "信使", "挽袖", "waist-up", "rim light", "临江古城"] {
            #expect(heroEnglish.contains(text))
        }
        sheet.isProtagonist = false
        let supportingChinese = prompt(.chinese)
        #expect(supportingChinese.contains(style.effectiveTokens(for: .chinese)) && supportingChinese.contains("利落") && supportingChinese.contains("从容") && !supportingChinese.contains("信使"))
        let supportingEnglish = prompt(.english)
        #expect(supportingEnglish.contains(style.promptTokens) && supportingEnglish.contains("利落") && supportingEnglish.contains("从容") && !supportingEnglish.contains("信使"))
    }

    @Test func portraitReadinessRequiresDrawableInformationNotJustAName() {
        var sheet = StoryCharacterVisualSheet(name: "林", isProtagonist: true)
        // Scheme A: valid name + gender (without age) or valid name + recognizable cue unlocks automatic portrait.
        #expect(!sheet.hasPortraitBasics())
        #expect(sheet.canManuallyDrawPortrait())
        #expect(sheet.suggestedPortraitDetails().contains("年龄或外貌年龄"))
        #expect(sheet.hasPortraitBasics(profile: StoryCharacterProfile(gender: "女")))
        #expect(sheet.hasPortraitBasics(profile: StoryCharacterProfile(gender: "女", age: "二十岁")))
        sheet.isProtagonist = false
        sheet.roleTag = "配角"
        #expect(!sheet.hasPortraitBasics())
        #expect(sheet.canManuallyDrawPortrait())
        sheet.dossier.gender = "女"
        #expect(sheet.hasPortraitBasics())
        sheet.dossier.gender = "未知"
        #expect(!sheet.hasPortraitBasics())
        sheet.outfitTokens = "青袍"
        #expect(sheet.hasPortraitBasics())
        sheet.outfitTokens = ""; sheet.roleTag = ""; sheet.appearanceTokens = "乌发"
        #expect(sheet.hasPortraitBasics())
        sheet.appearanceTokens = ""; sheet.dossier.identity = "剑宗弟子"
        #expect(sheet.hasPortraitBasics())
        sheet.name = "  "
        #expect(!sheet.hasPortraitBasics())
        #expect(!sheet.canManuallyDrawPortrait())
    }

    @Test func portraitFingerprintIgnoresRelationshipUpdatesAndRejectsConcurrentWork() throws {
        let session = UUID(), suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite)); defer { defaults.removePersistentDomain(forName: suite) }
        typealias Store = StoryCharacterVisualStore
        var sheet = StoryCharacterVisualSheet(name: "林", appearanceTokens: "silver braid")
        sheet.dossier.gender = "女"; sheet.dossier.age = "二十岁"
        func pending(_ style: StoryImageStylePreset? = nil) -> [UUID] {
            Store.portraitCandidates(sessionID: session, profile: nil, stylePreset: style, defaults: defaults).map(\.id)
        }
        Store.upsert(sheet, sessionID: session, defaults: defaults)
        #expect(pending().isEmpty) // Merely opening a legacy roster is not a request.
        try Store.prepareFirstPortraits(sessionID: session, changedIDs: [sheet.id], turn: 0, defaults: defaults)
        sheet = try #require(Store.load(sessionID: session, defaults: defaults).first)
        #expect(pending() == [sheet.id])
        let stored = try Store.beginPortrait(sheet, sessionID: session, profile: nil, stylePreset: nil, automatic: true, defaults: defaults)
        #expect(pending().isEmpty)
        #expect(throws: CancellationError.self) { try Store.beginPortrait(sheet, sessionID: session, profile: nil, stylePreset: nil, automatic: true, defaults: defaults) }
        sheet = try Store.finishPortrait(sheet, sessionID: session, profile: nil, stylePreset: nil, wasStored: stored, path: "saved-portrait", turn: 0, defaults: defaults)
        Store.endPortrait(sheet, sessionID: session)
        sheet.favorabilityImpression = "now friendly"; sheet.notes = "new note"; sheet.favorabilityReason = "helped"
        Store.upsert(sheet, sessionID: session, defaults: defaults)
        #expect(pending().isEmpty)
        #expect(pending(StoryImageStylePreset.builtInPresets[1]).isEmpty)
        sheet.outfitTokens = "new blue coat"; Store.upsert(sheet, sessionID: session, defaults: defaults)
        #expect(sheet.majorPortraitFingerprint() != sheet.lastPortraitFingerprint)
        #expect(pending().isEmpty)
        #expect(throws: CancellationError.self) { try Store.beginPortrait(sheet, sessionID: session, profile: nil, stylePreset: nil, automatic: true, defaults: defaults) }
    }
}

extension StoryPresetPresentationTests {
    @Test func sixAttributesEnforceBudgetAndTranslateExtremeScores() throws {
        let weak = StoryFateDiceRoller.result(roll: 1, attribute: .body, opposition: .weaker, profile: nil)
        let even = StoryFateDiceRoller.result(roll: 1, attribute: .will, opposition: .even, profile: nil)
        let strong = StoryFateDiceRoller.result(roll: 100, attribute: .luck, opposition: .stronger, profile: nil)
        #expect(weak.ruling.contains("不写战败") && weak.outcome == "顺遂得手" && even.outcome == "凶险吃瘪" && strong.ruling.contains("完成关键目标并脱身"))
        #expect(strong.badgeText == "🎲 气运检定 · 大成功")
        func fused(_ score: Int?, _ luck: Int, _ mode: StoryFateDiceMode, _ relative: StoryFateDiceRoller.Opposition = .even) -> StoryFateDiceRollResult {
            StoryFateDiceRoller.fusedResult(situationScore: score, luck: luck, mode: mode, attribute: .body, opposition: relative, profile: nil)
        }
        #expect(fused(34, 4, .hybrid).totalScore == 38 && fused(34, 4, .hybrid).outcome == "小挫受阻")
        #expect(fused(52, 100, .hybrid).roll == 15 && fused(52, -100, .hybrid).roll == -15)
        #expect(fused(nil, 100, .aiRealismOnly) == fused(52, -100, .aiRealismOnly))
        #expect(fused(nil, 0, .aiRealismOnly, .stronger).situationScore == 36 && fused(0, -15, .hybrid, .weaker).totalScore == 72)
        #expect(fused(38, 15, .aiRealismOnly).badgeText.hasPrefix("⚖️") && fused(99, 0, .hybrid).situationScore == 90)
        var attrs = StoryCharacterAttributes.balanced
        #expect(attrs.totalAllocated == 30 && attrs.remainingPoints == 0 && attrs.isBalanced)
        for (_, preset) in StoryCharacterAttributes.presets { #expect(preset.isBalanced) }
        #expect(StoryCharacterAttributes.random().isBalanced)
        #expect(attrs.adjusted(.grace, by: 1) == attrs)
        #expect([1, 4, 5, 6, 8].map { StoryCharacterAttributeKey.grace.tierLabel(for: $0) } == ["短板", "略弱", "寻常", "擅长", "卓绝"])
        #expect(attrs.narrativeAnchorLines == ["全项 5/10·寻常：按普通人水准随剧情常理发展，不加额外光环也不无故短板。"])
        let mid = attrs.adjusted(.eloquence, by: -1).adjusted(.resolve, by: -1).adjusted(.fortune, by: -1)
            .adjusted(.grace, by: 2).adjusted(.martial, by: 1)
        let midLines = mid.narrativeAnchorLines.joined(separator: "\n")
        #expect(mid.isBalanced && midLines.contains("擅长") && midLines.contains("略弱") && midLines.contains("其余寻常项") && midLines.contains("相对倾向：相比「口才」，更习惯倚重「风骨」"))
        attrs = attrs.adjusted(.martial, by: -3).adjusted(.wit, by: 3)
        #expect(attrs[.martial] == 2 && attrs[.wit] == 8 && attrs.isBalanced)
        #expect(attrs.narrativeAnchorLines.count == 4)
        var profile = StoryCharacterProfile(gender: "女", age: "十八岁", attributes: attrs, identity: "剑修")
        #expect(profile.formattedAnchorText.contains("六维属性（总点数 30）") && profile.formattedAnchorText.contains("心智 8/10·卓绝"))
        profile.attributes?.enabled = false
        #expect(!profile.formattedAnchorText.contains("六维属性"))
        let sheet = StoryCharacterVisualSheet(name: "林", isProtagonist: true)
        let heroProfile = StoryCharacterProfile(gender: "女", age: "十八岁")
        #expect(sheet.hasPortraitBasics(profile: heroProfile))
        #expect(sheet.majorPortraitFingerprint(profile: .init(age: "十八岁")) != sheet.majorPortraitFingerprint(profile: .init(age: "三十岁")))
        let template = StoryCharacterCardTemplate(name: "林", profile: profile, visualSheet: sheet)
        let restored = try JSONDecoder().decode(StoryCharacterCardTemplate.self, from: JSONEncoder().encode(template))
        #expect(restored.age == "十八岁" && restored.attributes == profile.attributes)
    }

    @Test func situationQuestionsAndAdvisorStripThinkingAndReferenceAttributes() async throws {
        typealias G = StoryImmersiveOpeningGenerator
        let fixture = try EPUBLibraryFixture(); defer { fixture.remove() }
        let book = try await fixture.install(fixture.archive()).book
        let config = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!, model: "local")
        let draft = try G.prepareQuestionsDraft(book: book, excerpt: "渡口起雾。", chapterTitles: [], roleKind: .original, roleName: "林", configuration: config, foundation: true, traitSummary: "心智8、身手2")
        let body = String(decoding: draft.messages.map(\.content).joined(separator: "\n").utf8, as: UTF8.self)
        #expect(body.contains("心智8、身手2"))
        let custom = [
            G.Question(question: "试探如何应对？", placeholder: "写做法", suggestions: ["A", "B", "C"], dimension: "试探"),
            G.Question(question: "求助如何回应？", placeholder: "写态度", suggestions: ["D", "E", "F"], dimension: "求助"),
            G.Question(question: "底线是什么？", placeholder: "写底线", suggestions: ["G", "H", "I"], dimension: "底线")
        ]
        let parsed = try await G.generateQuestions(draft) { _, _ in
            String(decoding: try JSONEncoder().encode(custom), as: UTF8.self)
        }
        #expect(parsed.map(\.dimension) == ["试探", "求助", "底线"])
        let advisorDraft = try G.prepareAdvisorDraft(excerpt: "渡口起雾。", dimension: "利益与暗中试探", style: "外表随和", configuration: config, traitSummary: "口才8")
        let suggestion = try await G.generateAdvisorSuggestion(advisorDraft) { _, _ in
            "<thinking>内部思考</thinking>\n```json\n{\"answer\":\"先笑纳，再反客为主。\",\"alternatives\":[\"装作不懂。\",\"顺势打听来意。\"]}\n```"
        }
        #expect(suggestion.answer == "先笑纳，再反客为主。" && suggestion.alternatives.count == 2)
    }

    @Test func anchorIllustrationDirectorRoutesByAnchorAndRespectsToggles() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite)); defer { defaults.removePersistentDomain(forName: suite) }
        #expect(StoryInlineImageGuidance.batchMode(defaults: defaults) == .concurrent)
        #expect(StoryInlineImageGuidance.sendReferenceImages(defaults: defaults) && StoryInlineImageGuidance.includeSceneFacts(defaults: defaults) && StoryInlineImageGuidance.autoIllustrate(defaults: defaults))
        StoryInlineImageGuidance.setBatchMode(.sequential, defaults: defaults)
        StoryInlineImageGuidance.setSendReferenceImages(false, defaults: defaults)
        #expect(StoryInlineImageGuidance.batchMode(defaults: defaults) == .sequential)
        let sheets = [StoryCharacterVisualSheet(name: "林", isProtagonist: true, referenceImagePath: "/tmp/lin.png")]
        #expect(StoryIllustrationDirector.referencePaths(forPrompt: "林在灯下看信", sheets: sheets, defaults: defaults).isEmpty)
        StoryInlineImageGuidance.setSendReferenceImages(true, defaults: defaults)
        #expect(StoryIllustrationDirector.referencePaths(forPrompt: "林在灯下看信", sheets: sheets, defaults: defaults) == ["/tmp/lin.png"])
        let prose = "第一段雨落青石。\n\n第二段林执灯回望长街。"
        let plan = try #require(try StoryIllustrationDirector.plan(prose, limit: 2))
        let result = try plan.applying("<think>思考</think>\n```json\n[{\"anchor\":\"执灯回望 长街\",\"prompt\":\"A traveler holding a lantern on a wet stone street, cinematic rim light\"}]\n```")
        #expect(result.text.contains("第二段林执灯回望长街。\n[img: A traveler holding a lantern on a wet stone street, cinematic rim light]"))
        #expect(result.prompts == ["A traveler holding a lantern on a wet stone street, cinematic rim light"])
        #expect(StoryImageStylePreset.builtInPresets.contains { $0.id == "nextgen-3d-cg" })
    }

    @Test func htmlFenceWithInnerBackticksAndInlineTagsParseAndDetectInteractiveOptions() {
        let html = "<!DOCTYPE html><html><body><script>const x = `\n```\n`;</script><template><options><option>Ignore</option></options></template><div class=\"oracle-panel\">Pick</div></body></html>"
        let fenced = "<game>正文</game>```html\n" + html + "\n```"
        let segments = StoryFrontendBlockParser.split(fenced)
        #expect(segments == [.prose("正文"), .html(html + "\n")])
        #expect(StoryFrontendBlockParser.containsInteractiveOptions(fenced))
        #expect(!StoryFrontendBlockParser.containsInteractiveOptions("普通正文<div>无选项</div>"))
        let inlineScript = "前文><script>void 0</script>后文"
        #expect(StoryFrontendBlockParser.split(inlineScript) == [.prose("前文>"), .html("<script>void 0</script>"), .prose("后文")])
    }
}
