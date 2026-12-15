import Foundation
import Testing
@testable import ReaderDomain

struct StoryPresetDisplayTests {
    private func displayRule(_ pattern: String, _ replacement: String, placement: [Int] = [2],
                             minDepth: Int? = nil, maxDepth: Int? = nil, enabled: Bool = true) -> StoryRegexRule {
        .init(name: "display", pattern: pattern, replacement: replacement, enabled: enabled, stages: [.display],
              placement: placement, minDepth: minDepth, maxDepth: maxDepth, runOnEdit: false)
    }

    @Test func playerDisplayUsesItsOwnMessageDepthWithoutEditingSavedContent() {
        let pair = StoryTurn(id: UUID(), sequence: 1, action: "first [fold]", narration: "answer [fold]")
        let hidden = StoryTurn(id: UUID(), sequence: 2, action: "unused", narration: "unused",
                               envelope: .init(kind: .pair, hidden: true))
        let player = StoryTurn(id: UUID(), sequence: 3, action: "[fold]", narration: "", envelope: .init(kind: .user))
        let depths = StoryRegexPipeline.visibleMessageDepths(in: [pair, hidden, player])
        let pipeline = StoryRegexPipeline().addingPresetRules([
            displayRule(#"/\[fold\]/g"#, "", placement: [1, 2], minDepth: 2),
            displayRule(#"/\[fold\]/g"#, "reply", placement: [2]),
            displayRule(#"/^\[fold\]$/"#, "", placement: [1], maxDepth: 0)
        ])
        #expect(depths[pair.sequence].action == 2 && depths[pair.sequence].narration == 1)
        #expect(depths[hidden.sequence].action == nil && depths[player.sequence].action == 0)
        #expect(pipeline.displayAction(pair.action, depth: 1, visibleMessageDepth: depths[1].action) == "first ")
        #expect(pipeline.displayText(pair.narration, depth: 1, visibleMessageDepth: depths[1].narration) == "answer reply")
        #expect(pipeline.displayAction(player.action, depth: 0, visibleMessageDepth: depths[3].action).isEmpty)
        #expect(pipeline.sourceText(pair.action, placement: .action) == "first [fold]")
        #expect(pipeline.apply(.promptHistory, to: player.action, placement: .action) == "[fold]")
        #expect(player.userText == "[fold]")
    }

    @Test func thoughtPanelFollowsWholeMessageCapturesAndOrderedReplacements() {
        let input = "lead<think_nya~>clue<!-- </think> -->\n<game>scene</game>"
        let fence = String(repeating: "\u{60}", count: 3)
        let pipeline = StoryRegexPipeline().addingPresetRules([
            displayRule("/^lead/", "🌙"),
            displayRule(#"/<think_nya~>(?<part>[\s\S]*?)<!-- <\/think> -->/g"#, "plan:$<part>"),
            displayRule(#"/plan:(\w+)(?=\n<game>)/g"#, "\(fence)html\n<html><body>$1</body></html>\n\(fence)"),
            displayRule("/clue/g", "answer"),
            displayRule("/scene/g", "<div>other</div>")
        ])
        let panels = pipeline.thoughtPanels(in: input, depth: 0)
        #expect(panels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } == ["<html><body>answer</body></html>"])
        let split = StoryThinkingExtractor.extract(from: input)
        #expect(split.thinking == "clue")
        #expect(pipeline.displayText(split.prose) == "🌙\n<div>other</div>")
        #expect(pipeline.displayedThinking(split, depth: 0).thinking == "clue")
        #expect(pipeline.sourceText(input) == input)
        #expect(pipeline.apply(.promptHistory, to: input, placement: .narration) == input)
    }

    @Test func onlyPanelsGeneratedFromThoughtsAreEligible() {
        let pipeline = StoryRegexPipeline().addingPresetRules([
            displayRule(#"/<think>(.*?)<\/think>/g"#, "<div>Panel $1</div>"),
            displayRule(#"/<report_nya>(.*?)<\/report_nya>/g"#, "<section>$1</section>"),
            displayRule("/visible/g", "<div>ordinary panel</div>")
        ])
        let input = "<div>untouched</div>🌙<think>one</think>visible<report_nya>two</report_nya>"
        #expect(pipeline.thoughtPanels(in: input, depth: 0) == ["<div>Panel one</div>", "<section>two</section>"])
        #expect(pipeline.thoughtPanels(in: "visible<div>untouched</div>", depth: 0).isEmpty)
        let plain = StoryRegexPipeline().addingPresetRules([
            displayRule(#"/<think>(.*?)<\/think>/g"#, "$1"),
            displayRule("/visible/g", "<div>ordinary panel</div>")
        ])
        #expect(plain.thoughtPanels(in: "<think><div>raw</div></think>visible", depth: 0).isEmpty)
        let mixed = StoryRegexPipeline().addingPresetRules([displayRule("/^.+$/", "<div>{{match}}</div>")])
        #expect(mixed.thoughtPanels(in: "public<think>private</think>", depth: 0).isEmpty)
    }

    @Test func panelRespectsDepthPlacementAndSuppressionRules() {
        let input = "<think>note</think>"
        let rule = displayRule(#"/<think>(.*?)<\/think>/g"#, "<div>$1</div>", minDepth: 2, maxDepth: 2)
        let version = StoryPresetVersion(summary: .init(id: "display", name: "panel", canSelect: true),
            entries: [], issues: [], parameters: [:], ignoredFields: [], regexRules: [rule])
        let report = StoryPresetDiagnostics.diagnose(version.authorizingPresetRegex(true))
        #expect(report.items.first(where: { $0.category == .thinkingCoT })?.summary.contains("预设思考面板") == true)
        let card = StoryRegexPipeline().addingPresetRules([
            displayRule("/note/g", "x", placement: [1]),
            displayRule("/note/g", "y", enabled: false),
            rule
        ], origin: .card)
        #expect(card.thoughtPanels(in: input, depth: 1, visibleMessageDepth: 2) == ["<div>note</div>"])
        #expect(card.thoughtPanels(in: input, depth: 2, visibleMessageDepth: 3).isEmpty)
        #expect(card.thoughtPanels(in: input, depth: 1).isEmpty)
        let suppressed = StoryRegexPipeline().addingPresetRules([displayRule("/^.+$/", ""), rule])
        #expect(suppressed.thoughtPanels(in: input, depth: 2).isEmpty)
        let removed = StoryRegexPipeline().addingPresetRules([rule, displayRule(#"/<div>.*?<\/div>/g"#, "")])
        #expect(removed.thoughtPanels(in: input, depth: 2).isEmpty)
        let unclosed = StoryRegexPipeline().addingPresetRules([displayRule("/note/g", "<div>note</div>")])
        #expect(unclosed.thoughtPanels(in: "<thinking>note", depth: 0).isEmpty)
    }
}
