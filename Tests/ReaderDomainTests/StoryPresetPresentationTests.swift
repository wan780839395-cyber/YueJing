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
