import Foundation
import Testing
@testable import ReaderDomain

struct StoryPresetDirectiveTests {
    // The processor field is a declaration for routing tests. No hook is evaluated.
    private let fixture = #"""
    {
      "squash_system_messages":false, "assistant_prefill":"READY",
      "prompts":[
        {"identifier":"assign","content":"{{setvar::clue::}}{{setvar::clue::<user> carries a key}}"},
        {"identifier":"head","content":"<<<|catgodml|menu:map:north>>>HEAD<<<|catgodml|historyStart>>>"},
        {"identifier":"chatHistory","marker":true},
        {"identifier":"tail","content":"<<<|catgodml|historyEnd>>>AFTER {{getvar::clue}}"},
        {"identifier":"move","content":"<<<|catgodml|setLastMessage:{{lastUserMessage}}>>>"}
      ],
      "prompt_order":[{"character_id":100001,"order":[
        {"identifier":"assign","enabled":true},{"identifier":"head","enabled":true},
        {"identifier":"chatHistory","enabled":true},{"identifier":"tail","enabled":true},
        {"identifier":"move","enabled":true}
      ]}],
      "extensions":{
        "SPreset":{"FinalRequestProcessing":{"enabled":true,"script":"request => request.messages.some(m => m.content.includes('catgodml|historyStart') || m.content.includes('catgodml|historyEnd') || m.content.includes('catgodml|setLastMessage:{{lastUserMessage}}'))"}},
        "regex_scripts":[{"id":"input","findRegex":"/pending/g","replaceString":"sent","placement":[1],"promptOnly":true}]
      }
    }
    """#

    private func preset() throws -> StoryPresetVersion {
        try StoryPresetParser.parse(Data(fixture.utf8), fallbackName: "Test").authorizingPresetRegex(true)
    }

    private func draft(_ preset: StoryPresetVersion, type: StoryGenerationType = .normal, browser: Bool = false,
                       action: String = "pending") throws -> StoryGenerationDraft {
        var cast = StoryCast(playerName: "Ada")
        cast.add(.init(name: "Kai"))
        let session = StorySession(id: UUID(), bookID: "", versionID: "", bookTitle: "", roleKind: .original,
                                   roleName: "Ada", premise: "", opening: "", presetID: nil, createdAt: Date(),
                                   profile: cast.applying(to: .init()))
        var tavern = StoryTavernConfiguration()
        tavern.generationType = type
        tavern.illustrationMode = .off
        tavern.requiresBrowserProcessing = browser
        tavern.branchVariables[session.id] = ["clue": "earlier"]
        let configuration = StoryModelConfiguration(endpoint: URL(string: "https://fixture.invalid/v1/chat/completions")!,
                                                    model: "fixture")
        let turn = StoryTurn(id: UUID(), sequence: 1, action: "previous", narration: "reply")
        return try StoryGenerationBuilder.prepare(session: session, turns: [turn], preset: preset,
                                                   action: action, configuration: configuration, tavern: tavern)
    }

    @Test func permissionControlsTheActualWireWithoutChangingInputOrRuleSwitches() throws {
        let imported = try StoryPresetParser.parse(Data(fixture.utf8), fallbackName: "Test")
        let allowed = imported.authorizingPresetRegex(true)
        let revoked = allowed.authorizingPresetRegex(false)
        #expect(imported.presetRegexAuthorization == nil && imported.regexRules.first?.enabled == true)
        for version in [imported, imported.authorizingPresetRegex(false), allowed, revoked] {
            let restored = try JSONDecoder().decode(StoryPresetVersion.self, from: JSONEncoder().encode(version))
            let prepared = try draft(restored)
            struct Wire: Decodable { let messages: [StoryModelMessage] }
            let wire = try JSONDecoder().decode(Wire.self, from: prepared.body)
            let expected = version == allowed ? "sent" : "pending"
            #expect(wire.messages.filter { $0.content == expected }.count == 1)
            #expect(prepared.messages.filter { $0.sources.contains(.currentInput) }.map(\.content) == [expected])
            #expect(prepared.action == "pending" && restored.regexRules == imported.regexRules)
        }
    }

    @Test func nativeLastMessageMovesOneFilteredInputWithItsOriginAndKeepsTheSavedAction() throws {
        let version = try preset()
        for type in [StoryGenerationType.normal, .regenerate, .swipe] {
            let request = try draft(version, type: type)
            let tail = Array(request.messages.suffix(3))
            #expect(tail.map(\.content) == ["AFTER Ada carries a key", "sent", "READY"])
            #expect(tail.map(\.role) == ["system", "user", "assistant"])
            #expect(request.messages.filter { $0.sources.contains(.currentInput) }.map(\.content) == ["sent"])
            #expect(request.action == "pending")
            #expect(request.pluginAttempt.context.pendingVariables["clue"] == "Ada carries a key")
            #expect(request.messages.contains { $0.content == "previous" && $0.sources.contains(.turn(1)) })
            #expect(!request.messages.contains { $0.content.contains("catgodml") || $0.content.isEmpty })
            struct Wire: Decodable { let messages: [StoryModelMessage] }
            let wire = try JSONDecoder().decode(Wire.self, from: request.body)
            #expect(wire.messages == request.messages)
        }
    }

    @Test func inputMovementRespectsDisabledRowsTriggersAndNonPlayerRequests() throws {
        var version = try preset()
        let index = try #require(version.entries.firstIndex { $0.identifier == "move" })
        version.entries[index].enabled = false
        let disabled = try draft(version)
        #expect(disabled.messages.suffix(3).map(\.content) == ["sent", "AFTER Ada carries a key", "READY"])
        version.entries[index].enabled = true
        version.entries[index].injectionTriggers = ["swipe"]
        let skipped = try draft(version)
        #expect(skipped.messages == disabled.messages)
        let active = try draft(version, type: .swipe)
        #expect(active.messages.suffix(2).map(\.content) == ["sent", "READY"])
        version.entries[index].injectionTriggers = []
        for type in [StoryGenerationType.continue, .impersonate, .quiet, .regenerate, .swipe] {
            let response = try draft(version, type: type, browser: true, action: type == .quiet ? "pending" : "")
            #expect(!response.messages.contains { $0.content.contains("setLastMessage") })
            #expect(response.messages.filter { $0.content == "previous" }.count == 1)
            if type != .quiet { #expect(!response.messages.contains { $0.sources.contains(.currentInput) }) }
        }
    }

    @Test func browserGetsLiteralProcessorDirectivesAndNeverGetsTheUnfilteredInputTwice() throws {
        let version = try preset()
        let request = try draft(version, browser: true)
        let contents = request.messages.map(\.content)
        #expect(contents.contains("HEAD<<<|catgodml|historyStart>>>"))
        #expect(contents.contains("<<<|catgodml|historyEnd>>>AFTER Ada carries a key"))
        #expect(contents.contains("<<<|catgodml|setLastMessage:{{lastUserMessage}}>>>"))
        #expect(!contents.contains { $0.contains("menu:") || $0.contains("pending") })
        #expect(contents.filter { $0 == "sent" }.count == 1)
        let output = try version.sanitizeBrowserWireBody(request.body)
        struct Wire: Decodable { let messages: [StoryModelMessage] }
        let wire = try JSONDecoder().decode(Wire.self, from: output)
        #expect(!wire.messages.contains { $0.content.contains("catgodml") || $0.content.isEmpty })
        #expect(wire.messages.map(\.content).suffix(3) == ["sent", "AFTER Ada carries a key", "READY"])
        let second = try version.sanitizeBrowserWireBody(output)
        #expect(second == output)
    }

    @Test func cleanupTouchesOnlyExactSystemControlsAndKeepsUnknownOrDisabledPayloads() throws {
        var version = try preset()
        let token = "<<<|catgodml|historyEnd>>>"
        let text = "<<<|catgodml|historyEnd:other>>>"
        let input: [String: Any] = [
            "messages": [
                ["role": "system", "content": [["type": "text", "text": token], ["type": "text", "text": text]]],
                ["role": "user", "content": token],
                ["role": "assistant", "content": token],
                ["role": "tool", "content": token]
            ] as [[String: Any]], "extra": token
        ]
        let data = try JSONSerialization.data(withJSONObject: input)
        let output = try version.sanitizeBrowserWireBody(data)
        let root = try #require(try JSONSerialization.jsonObject(with: output) as? [String: Any])
        let rows = try #require(root["messages"] as? [[String: Any]])
        let parts = try #require(rows.first?["content"] as? [[String: String]])
        #expect(parts.map { $0["text"] ?? "" } == [text])
        #expect(rows.dropFirst().compactMap { $0["content"] as? String } == [token, token, token])
        #expect(root["extra"] as? String == token)
        version.spresetJSON = #"{"FinalRequestProcessing":{"enabled":false,"script":"/* catgodml historyEnd */"}}"#
        let untouched = try version.sanitizeBrowserWireBody(data)
        #expect(untouched == data)
        let fallback = try draft(version, browser: true)
        #expect(!fallback.messages.contains { $0.content.contains("catgodml") })
        #expect(fallback.messages.suffix(2).map(\.content) == ["sent", "READY"])
    }

    @Test func inlineIfAndNestedScopesOnlyCommitTheChosenBranch() throws {
        var variables = ["ready": "yes"], budget = 4000
        let text = #"""
        {{if .ready}}{{if !lastUserMessage::{{setvar::chosen::left}}LEFT{{else}}{{setvar::lost::bad}}RIGHT}}{{else}}{{setvar::lost::bad}}MISS{{/if}}|{{if::0::B{{else}}A}}|{{if::{{getvar::ready}}::{{getvar::chosen}}}}|{{if !charVersion}}EMPTY{{/if}}
        """#
        let output = try StoryMacroExpander.expand(text, user: "Ada", character: "Kai",
                                                    variables: &variables, remainingBytes: &budget)
        #expect(output == "LEFT|A|left|EMPTY")
        #expect(variables == ["ready": "yes", "chosen": "left"])
        #expect(budget == 4000 - output.utf8.count)
    }

    @Test func commentsAndEscapedDataDoNotCaptureElseOrReplayVariableWrites() throws {
        let text = #"{{if false}}{{//}}{{else}}{{///}}{{setvar::leak::1}}{{else}}{{setvar key::\{\{user\}\}}}{{getvar key}}{{/if}}|{{trim}}  <user>  {{/trim}}|{{space::2}}{{reverse::ABC}}{{newline::2}}!"#
        var variables = [String: String](), budget = 1000
        let output = try StoryMacroExpander.expand(text, user: "Ada", character: "Kai",
                                                   variables: &variables, remainingBytes: &budget)
        #expect(output == "{{user}}|Ada|  CBA\n\n!")
        #expect(variables == ["key": "{{user}}"])
        let original = variables
        budget = 1
        #expect(throws: StoryGenerationError.self) {
            try StoryMacroExpander.expand("{{if::true::{{setvar::failed::yes}}}}{{space::2}}", user: "Ada",
                                          character: "Kai", variables: &variables, remainingBytes: &budget)
        }
        #expect(variables == original && budget == 1)
    }

    @Test func randomListsAcceptEscapedLegacyCommasAndPicksStayStableAcrossTurns() throws {
        let text = #"{{random:a\,b,a\,b}}|{{random x::x}}|{{random:y::y}}|{{random::first,last::first,last}}|{{pick red,blue,green}}|{{pick::a::b::c}}|{{pick::a::b::c}}"#
        var variables = [String: String](), budget = 1000
        var context = StoryMacroExpander.Context()
        context.pickChatID = UUID()
        let before = try StoryMacroExpander.expand(text, user: "Ada", character: "Kai", variables: &variables,
                                                   context: context, remainingBytes: &budget)
        context.lastMessageId = 1
        context.messageSeed = 50
        let after = try StoryMacroExpander.expand(text, user: "Ada", character: "Kai", variables: &variables,
                                                  context: context, remainingBytes: &budget)
        #expect(before == after)
        #expect(before.hasPrefix("a,b|x|y|first,last|"))
        let choices = before.components(separatedBy: "|")
        try #require(choices.count == 7)
        #expect(["red", "blue", "green"].contains(choices[4]))
        #expect(choices.suffix(2).allSatisfy { ["a", "b", "c"].contains($0) })
    }

    @Test func completeRegexScriptsSubstituteCapturesWithoutNativeDollarExpansion() throws {
        let rule = StoryRegexRule(name: "wrapper", pattern: "/(?<name>red)/g",
            replacement: #"$'|$$|$&|$12|$1|$0|$<name>|$<absent>|{{MATCH}}|{{user}}"#,
            trimStrings: ["{{char}}"], enabled: true, stages: [.display], placement: [2], scriptID: "html")
        let macros = StoryRegexPipeline.macroValues(user: "$1{{match}}", character: "re",
                                                    variables: ["Tag": "A", "tag": "B"])
        let pipeline = StoryRegexPipeline().addingPresetRules([rule], macros: macros)
        let report = pipeline.inspect(.display, to: "🌙red!", placement: .narration)
        let output = #"$'|$$|$&||d|d|d||d|$1{{match}}"#
        #expect(report.text == "🌙" + output + "!")
        let trace = try #require(report.trace.first)
        #expect(trace.outcome == .replaced)
        #expect(trace.changes.first?.before == NSRange(location: 2, length: 3))
        #expect(trace.changes.first?.after == NSRange(location: 2, length: output.utf16.count))
        let other = StoryRegexPipeline().addingPresetRules([rule], macros: ["user": "different", "char": "re"])
        #expect(other.cacheFingerprint != pipeline.cacheFingerprint)
        let casing = StoryRegexRule(name: "keys", pattern: "x", replacement: "{{ GETVAR :: Tag }}{{GETVAR::tag}}",
                                   enabled: true, stages: [.display], placement: [2], scriptID: "case")
        let cased = StoryRegexPipeline().addingPresetRules([casing], macros: macros)
        #expect(cased.displayText("x") == "AB")
    }

    @Test func completeScriptSkipsEmptyInputAndOnlyTestsDepthWhenSupplied() {
        let modern = StoryRegexRule(name: "start", pattern: "/^/", replacement: "X", enabled: true,
                                    stages: [.display], placement: [2], minDepth: 2, runOnEdit: false)
        let legacy = StoryRegexRule(name: "start", pattern: "/^/", replacement: "X", enabled: true,
                                    stages: [.display], placement: [2], minDepth: 2)
        let pipeline = StoryRegexPipeline().addingPresetRules([modern])
        #expect(pipeline.displayText("", depth: 2).isEmpty)
        #expect(pipeline.displayText("word") == "Xword")
        #expect(pipeline.displayText("word", depth: 0) == "word")
        #expect(pipeline.displayText("word", depth: 0, visibleMessageDepth: 2) == "Xword")
        #expect(StoryRegexPipeline().addingPresetRules([legacy]).displayText("word") == "word")
    }
}
