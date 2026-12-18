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

    // An old assignment must not defeat a manual edit. Identical new commands
    // and a closing tag split across responses still apply in document order.
    @Test func continuedVariableBlocksUseTheSavedBoundaryAndLatestPendingValue() throws {
        struct Observer: StoryNativePlugin {
            func afterModelReply(_ narration: String, context: inout StoryPluginContext) {
                context.values["seen"] = narration
            }
        }
        let bump = #"<plot-log>{"bump":{"steps":1}}</plot-log>"#
        let prior = #"起🚢<YJ_VARS>{"place":"old"}</YJ_VARS>"# + bump + #"<state>{"gate":"open"}</sta"#
        let all = prior + "te>" + bump + bump
        var attempt = StoryPluginHost().beforePromptBuild(sessionID: UUID(), action: "",
            plugins: [StoryVariablePlugin(), Observer()], variables: ["place": "manual", "steps": "1"])
        attempt.afterModelReply(all, continuing: prior)
        #expect(attempt.context.values["seen"] == all)
        #expect(attempt.context.pendingVariables == ["steps": "3", "gate": "open"])

        let removal = fixture.replacingOccurrences(of: "{{setvar::clue::<user> carries a key}}", with: "{{deletevar::clue}}")
        var next = try draft(StoryPresetParser.parse(Data(removal.utf8), fallbackName: "Recreate")).pluginAttempt
        #expect(next.context.removedVariables.contains("clue"))
        next.context.pendingVariables["clue"] = "8"
        next.afterModelReply(#"<plot-log>{"bump":{"clue":1}}</plot-log>"#)
        #expect(next.context.pendingVariables["clue"] == "9" && !next.context.removedVariables.contains("clue"))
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
            let expected = version.presetRegexAuthorization != false ? "sent" : "pending"
            #expect(wire.messages.filter { $0.content == expected }.count == 1)
            #expect(prepared.messages.filter { $0.sources.contains(.currentInput) }.map(\.content) == [expected])
            #expect(prepared.action == "pending" && restored.regexRules == imported.regexRules)
        }
    }

    // The same player line must be sourced once, even across previews and
    // rerolls. A new swipe and a continuation address different candidates.
    @Test func previewAndReplayKeepInputStagesSeparateFromSwipeCounters() throws {
        let source = #"""
        {"continue_prefill":true,"prompts":[
          {"identifier":"main","content":"{{lastGenerationType}} [{{lastSwipeId}}/{{currentSwipeId}}] {{incvar::visits}}"},
          {"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"main","enabled":true},{"identifier":"chatHistory","enabled":true}]}],
         "extensions":{"regex_scripts":[
           {"id":"once","findRegex":"/go/g","replaceString":"go!","placement":[1]},
           {"id":"request","findRegex":"/go/g","replaceString":"sent","placement":[1],"promptOnly":true},
           {"id":"screen","findRegex":"/go/g","replaceString":"shown","placement":[1],"markdownOnly":true}]}}
        """#
        let version = try StoryPresetParser.parse(Data(source.utf8), fallbackName: "Road").authorizingPresetRegex(true)
        let cast = StoryCast(playerName: "P", characterName: "C")
        let session = StorySession(id: UUID(), bookID: "", versionID: "", bookTitle: "", roleKind: .original,
            roleName: "P", premise: "", opening: "", presetID: nil, createdAt: Date(), profile: cast.applying(to: .init()))
        let config = StoryModelConfiguration(endpoint: try #require(URL(string: "https://fixture.invalid/v1")), model: "test")
        let saved = StoryTurn(id: UUID(), sequence: 1, action: "go!", narration: "reply")
        let cases: [(StoryGenerationType, String)] = [
            (.normal, "normal [/] 1"), (.regenerate, "regenerate [/] 1"), (.swipe, "swipe [2/3] 1"), (.continue, "continue [2/1] 2")
        ]
        for (type, expected) in cases {
            var options = StoryTavernConfiguration()
            options.illustrationMode = .off
            options.generationType = type
            options.actionAlreadyStored = type == .regenerate || type == .swipe
            if type == .continue || type == .swipe { options.replySelection = (2, 1) }
            let before = type == .continue ? "1" : "0"
            options.branchVariables[session.id] = ["visits": before]
            func preview() throws -> StoryGenerationDraft {
                try StoryGenerationBuilder.prepare(session: session, turns: type == .continue ? [saved] : [],
                    preset: version, action: type == .normal ? "go" : (type == .continue ? "" : saved.action),
                    configuration: config, tavern: options)
            }
            let first = try preview()
            let retry = try preview()
            #expect(first.body == retry.body && first.messages.first?.content == expected)
            #expect(first.messages.filter { $0.role == "user" }.map(\.content) == ["sent!"])
            #expect(first.messages.filter { $0.role == "assistant" }.map(\.content) == (type == .continue ? ["reply"] : []))
            #expect(first.pluginAttempt.context.pendingVariables["visits"] == (type == .continue ? "2" : "1"))
            #expect(options.branchVariables[session.id] == ["visits": before])
            #expect(first.action == (type == .continue ? "" : saved.action))
            #expect(first.regex.displayAction(saved.action) == "shown!")
        }
        // A generic template expansion has no pending Tavern candidate.
        var values = [String: String](), room = StoryBuffer.maxBytes
        let defaults = try StoryMacroExpander.expand("{{lastSwipeId}}/{{currentSwipeId}}", user: "P", character: "C",
            variables: &values, context: .init(generationType: "swipe"), remainingBytes: &room)
        #expect(defaults == "1/1")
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

    // A bag stays a list across full and shorthand commands. Local and global
    // names do not alias one another, even when rendering runs out of space.
    @Test func additionsPreserveArrayElementsTextAndScopeUntilSuccessfulExpansion() throws {
        let input = #"{{addvar::bag::4}}{{.bag += blue}}{{.bag++}}|{{decglobalvar::bag}}|{{$bag -= 2}}{{getglobalvar::bag}}|{{incvar::label}}|{{decvar::label}}|{{addvar::stats.bag::new}}{{getvar::stats.bag}}|{{incvar::coins}}"#
        var locals = ["bag": #"["red"]"#, "label": "slot", "stats": #"{"bag":[1],"level":2}"#, "coins": " 2.5 "]
        var globals = ["bag": "[9]"]
        let original = locals
        var small = 2
        #expect(throws: StoryGenerationError.self) {
            try StoryMacroExpander.expand("{{addglobalvar::bag::trial}}" + input, user: "Ada", character: "Kai",
                variables: &locals, globalVariables: &globals, remainingBytes: &small)
        }
        #expect(locals == original && globals == ["bag": "[9]"] && small == 2)
        var remaining = StoryBuffer.maxBytes
        let value = try StoryMacroExpander.expand(input, user: "Ada", character: "Kai", variables: &locals,
            globalVariables: &globals, remainingBytes: &remaining)
        #expect(value == #"["red","4","blue",1]|[9,-1]|[9,-1,-2]|slot1|slot1-1|[1,"new"]|3.5"#)
        #expect(locals["bag"] == #"["red","4","blue",1]"# && globals == ["bag": "[9,-1,-2]"])
        #expect(StoryVariablePath.read("stats.bag.1", in: locals) == "new")
        #expect(StoryVariablePath.read("stats.level", in: locals) == "2")
        // Tavern reads numeric strings as numbers before appending text.
        // A zero prefix is empty here. A zero element in an array is data.
        locals["rank"] = "0"
        globals["rank"] = "03.00"
        let ranks = try StoryMacroExpander.expand("{{.rank += 级}}{{addglobalvar::rank::级}}{{.rank}}|{{$rank}}",
            user: "Ada", character: "Kai", variables: &locals, globalVariables: &globals, remainingBytes: &remaining)
        #expect(ranks == "级|3级")
        #expect(StoryVariableAddition.value("级").applying(to: "0") == "级")
        #expect(StoryVariableAddition.value("级").applying(to: "[0]") == #"[0,"级"]"#)
        #expect(StoryVariableAddition.value("级").applying(to: "false") == "false级")
    }

    // Literal dotted keys from older saves must not overwrite another variable's contents.
    @Test func literalDottedNamesStaySeparateFromNestedAndScalarRoots() throws {
        var locals = ["hero": #"{"hp":4,"mp":8}"#, "hero.hp": "10", "boat": "keep", "boat.flag": "red"]
        var remaining = StoryBuffer.maxBytes
        let value = try StoryMacroExpander.expand(
            "{{incvar::hero.hp}}|{{setvar::boat.flag::blue}}{{getvar::boat.flag}}|{{deletevar::boat.flag}}{{setvar::boat.deck::A}}{{getvar::boat.deck}}",
            user: "Ada", character: "Kai", variables: &locals, remainingBytes: &remaining)
        #expect(value == "11|blue|A")
        #expect(locals["hero.hp"] == "11" && locals["hero"] == #"{"hp":4,"mp":8}"#)
        #expect(locals["boat"] == "keep" && locals["boat.flag"] == nil && locals["boat.deck"] == "A")
        var attempt = StoryPluginHost().beforePromptBuild(sessionID: UUID(), action: "",
            plugins: [StoryVariablePlugin()], variables: locals)
        attempt.afterModelReply(#"<plot-log>{"bump":{"hero.hp":1,"hero.mp":2}}</plot-log>"#)
        let saved = locals.merging(attempt.context.pendingVariables) { _, new in new }
        #expect(saved["hero.hp"] == "12" && StoryVariablePath.read("hero.mp", in: saved) == "10")
        let hero = try #require(saved["hero"])
        #expect(StoryVariablePath.read("hero.hp", in: ["hero": hero]) == "4")
    }

    // A slash edit made while a preview is open must survive its later commit.
    @Test func globalCommandPreservesArrayTypesAndWinsOverAnOlderMacroPreview() throws {
        let suite = "test.tavern.variables." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let original = ["bag": "[7]"]
        StoryGlobalVariablesStore.save(original, defaults: defaults)
        var locals = ["bag": "local"], proposed = original, remaining = StoryBuffer.maxBytes
        _ = try StoryMacroExpander.expand("{{addglobalvar::bag::preview}}", user: "P", character: "C",
            variables: &locals, globalVariables: &proposed, remainingBytes: &remaining)
        #expect(proposed["bag"] == #"[7,"preview"]"# && locals["bag"] == "local")
        let added = StoryGlobalVariablesStore.apply(.value("8"), forKey: "bag", defaults: defaults)
        let stepped = StoryGlobalVariablesStore.apply(.decrement, forKey: "bag", defaults: defaults)
        #expect(added == #"[7,"8"]"# && stepped == #"[7,"8",-1]"#)
        #expect(!StoryGlobalVariablesStore.mergeIfUnchanged(proposed, original: original, defaults: defaults))
        #expect(StoryGlobalVariablesStore.get("bag", defaults: defaults) == stepped)
        StoryGlobalVariablesStore.set("0", forKey: "rank", defaults: defaults)
        let rank = StoryGlobalVariablesStore.apply(.value("级"), forKey: "rank", defaults: defaults)
        #expect(rank == "级" && StoryGlobalVariablesStore.get("rank", defaults: defaults) == rank)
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

    @Test func enhancedPresetKeepsAssistantPrologueGameTagsAndSystemContextBlocksAligned() throws {
        let source = #"""
        {"squash_system_messages":true,"prompts":[
          {"identifier":"personaDescription","marker":true,"role":"system"},
          {"identifier":"pre","role":"system","content":"<<<|catgodml|historyStart>>>"},
          {"identifier":"chatHistory","marker":true},
          {"identifier":"post","role":"system","content":"<<<|catgodml|historyEnd>>>"}],
         "prompt_order":[{"character_id":100001,"order":[
          {"identifier":"personaDescription","enabled":true},
          {"identifier":"pre","enabled":true},
          {"identifier":"chatHistory","enabled":true},
          {"identifier":"post","enabled":true}]}],
         "extensions":{"SPreset":{"FinalRequestProcessing":{"enabled":true,"script":"return request;"}}}}
        """#
        let version = try StoryPresetParser.parse(Data(source.utf8), fallbackName: "Chronicle")
        let opening = """
        <think_nya>隐藏构思</think_nya>
        <game>演武场青石铺地，红衣师姐在台上点名邀战。</game>
        <summary>演武场初遇。</summary>
        """
        let session = StorySession(
            id: UUID(), bookID: "novel-1", versionID: "v1", bookTitle: "问道录",
            roleKind: .original, roleName: "林月", premise: "东洲剑修", opening: "光华七四年，洛京演武场。",
            presetID: version.summary.id, createdAt: Date(), profile: nil, customOpening: opening
        )
        let config = StoryModelConfiguration(endpoint: try #require(URL(string: "https://fixture.invalid/v1")), model: "test")
        var tavern = StoryTavernConfiguration()
        tavern.illustrationMode = .off
        tavern.webHookRequestID = UUID()
        tavern.requiresBrowserProcessing = true
        let memory = StorySceneMemory(entries: [.init(.branchState, "第1幕 · 持有青铜令牌", "测试")], revision: 1)
        let dice = StoryFateDiceRollResult(roll: 42, modifier: 0, attribute: "心智", outcome: "成功", ruling: "【单次内联战局裁决】保持自然节奏。")
        let draft = try StoryGenerationBuilder.prepare(
            session: session, turns: [], preset: version, action: "上前应战",
            configuration: config, memory: memory, tavern: tavern,
            vectorReferences: ["第0幕：演武场偶遇"], tavernSummary: "主角初至洛京。",
            bookSnippets: [.init(text: "原著补段：东洲剑修重算学。", spoilerGuard: false)],
            diceRuling: dice
        )

        // Chat history inside the preset must contain only real dialogue roles: assistant opening + user action.
        let nonSystem = draft.messages.filter { $0.role != "system" }
        #expect(nonSystem.map(\.role) == ["assistant", "user"])
        let openingMsg = try #require(nonSystem.first)
        #expect(openingMsg.content.contains("<game>演武场青石铺地"))
        #expect(openingMsg.content.contains("<summary>演武场初遇。</summary>"))
        #expect(!openingMsg.content.contains("隐藏构思"))
        #expect(!openingMsg.content.contains("非原著引文"))
        #expect(nonSystem.last?.content == "上前应战")

        // Default thinking extractor still strips <game>, while stripGameTags:false keeps it.
        #expect(!StoryThinkingExtractor.extract(from: opening).prose.contains("<game>"))
        #expect(StoryThinkingExtractor.extract(from: opening, stripGameTags: false).prose.contains("<game>"))

        // Non-chat enhancement blocks stay system-role and are mirrored verbatim to browserExtensionPrompts.
        let extValues = draft.browserExtensionPrompts.map(\.value)
        #expect(extValues.contains { $0.contains("光华七四年，洛京演武场。") })
        #expect(extValues.contains { $0.contains("原著补段：东洲剑修重算学。") })
        #expect(extValues.contains { $0.contains("本分支历史幕次摘要") })
        #expect(extValues.contains { $0.contains("本分支阶段剧情摘要") })
        #expect(extValues.contains { $0.contains("本局已整理的现状") })
        #expect(extValues.contains { $0.contains("单次内联战局裁决") })
        for ext in draft.browserExtensionPrompts {
            #expect(draft.messages.contains { $0.role == "system" && $0.content == ext.value })
        }

        // Empty novel opening with personaDescription in enhanced mode must not drop persona or leave an empty user row.
        var cardOnly = session
        let emptyOpeningSession = StorySession(
            id: UUID(), bookID: "novel-2", versionID: "v1", bookTitle: "空白卷",
            roleKind: .original, roleName: "林月", premise: "东洲剑修", opening: "",
            presetID: version.summary.id, createdAt: Date(), profile: nil, customOpening: opening
        )
        let cardOnlyDraft = try StoryGenerationBuilder.prepare(
            session: emptyOpeningSession, turns: [], preset: version, action: "上前应战",
            configuration: config, tavern: tavern
        )
        #expect(cardOnlyDraft.messages.contains { $0.content.contains("东洲剑修") })
        #expect(!cardOnlyDraft.messages.contains { $0.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })
        #expect(cardOnlyDraft.messages.filter { $0.role != "system" }.map(\.role) == ["assistant", "user"])

        // Pure tavern mode never emits YueJing browserExtensionPrompts.
        var pureCast = StoryCast(playerName: "林月", characterName: "师姐")
        pureCast.isPureTavern = true
        cardOnly.profile = pureCast.applying(to: .init())
        let pureDraft = try StoryGenerationBuilder.prepare(
            session: cardOnly, turns: [], preset: version, action: "上前应战",
            configuration: config, tavern: tavern
        )
        #expect(pureDraft.browserExtensionPrompts.isEmpty)
    }
}
