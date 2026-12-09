import Foundation
import Testing
@testable import ReaderDomain

struct StoryAdvancedTavernTests {
    @Test func generationTypeSelectsEntriesNudgePrefillAndSystemRuns() throws {
        let json = #"""
        {"assistant_prefill":"Prefix {{char}}","continue_nudge_prompt":"Continue {{user}}","squash_system_messages":true,
         "extensions":{"SPreset":{"ChatSquash":{"enabled":true,"separator":"|","prefix":"<","suffix":">"}}},
         "prompts":[{"identifier":"a","content":"A","injection_trigger":[]},{"identifier":"b","content":"B","injection_trigger":["normal"]},{"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"a","enabled":true},{"identifier":"b","enabled":true},{"identifier":"chatHistory","enabled":true}]}]}
        """#
        let preset = try StoryPresetParser.parse(Data(json.utf8), fallbackName: "Preset")
        #expect(!preset.effectiveIgnoredFields.contains("continue_nudge_prompt"))
        let frozen = try JSONDecoder().decode(StoryPresetVersion.self, from: JSONEncoder().encode(preset))
        let session = StorySession(id: UUID(), bookID: "b", versionID: "v", bookTitle: "book", roleKind: .original, roleName: "Reader", premise: "", opening: "start", presetID: nil, createdAt: Date())
        let config = StoryModelConfiguration(endpoint: URL(string: "https://example.invalid/v1/chat/completions")!, model: "fixture")
        func messages(_ type: StoryGenerationType, preset: StoryPresetVersion) throws -> [StoryModelMessage] {
            var tavern = StoryTavernConfiguration()
            tavern.characterName = "Writer"; tavern.generationType = type; tavern.inlineImageGuidanceEnabled = false
            return try StoryGenerationBuilder.prepare(session: session, turns: [], preset: preset, action: "Act", configuration: config, tavern: tavern).messages
        }
        let normal = try messages(.normal, preset: frozen)
        #expect(normal.first == .init(role: "system", content: "<A|B>"))
        #expect(normal.last == .init(role: "assistant", content: "Prefix Writer"))
        #expect(!normal.contains { $0.content.contains("Continue Reader") })
        let continuation = try messages(.continue, preset: frozen)
        #expect(continuation.first?.content == "<A>")
        #expect(continuation.suffix(2).map(\.content) == ["<Continue Reader>", "Prefix Writer"])
        var basic = frozen; basic.chatFormat?.chatSquash = nil
        #expect(try messages(.normal, preset: basic).first?.content == "A\n\nB")
    }

    @Test func regexMacroModesAndDraftVerbs() throws {
        let macros = StoryRegexPipeline.macroValues(user: "A.B", character: "W", variables: ["word": "x+y"])
        func apply(_ mode: Int, pattern: String = "/{{user}}/g", text: String = "A.B AxB") -> String {
            let rule = StoryRegexRule(name: "macro", pattern: pattern, replacement: "!", substituteRegex: mode, enabled: true, stages: [.display], placement: [])
            return StoryRegexPipeline().addingPresetRules([rule], macros: macros).displayText(text)
        }
        #expect(apply(0) == "A.B AxB")
        #expect(apply(1) == "! !")
        #expect(apply(2) == "! AxB")
        #expect(apply(2, pattern: "/{{getvar::word}}/g", text: "x+y xxy") == "! xxy")
        #expect(StorySTscriptCommandParser.parse("/setinput") == .setInput(""))
        #expect(StorySTscriptCommandParser.parse("/appendinput A B") == .appendInput("A B"))
    }

    @Test func worldBookDefaultsControlBoundaryCaseDepthAndRecursion() throws {
        let json = #"{"scan_depth":0,"case_sensitive":true,"match_whole_words":true,"recursive_scanning":false,"entries":[{"keys":["Cat"],"content":"Seed"},{"keys":["Seed"],"content":"Second"}]}"#
        func contents(_ action: String, recursive: Bool = false) throws -> [String] {
            let source = recursive ? json.replacingOccurrences(of: "false", with: "true") : json
            let entries = try StoryWorldBookEntry.importSillyTavernJSON(Data(source.utf8))
            let previous = StoryTurn(id: UUID(), sequence: 1, action: "Cat", narration: "Seed")
            return StoryWorldBook(entries: entries).references(turns: [previous], action: action)[.beforeHistory]?.map(\.content) ?? []
        }
        #expect(try contents("cat Cats") == [])
        #expect(try contents("Cat!") == ["Seed"])
        #expect(try contents("Cat!", recursive: true) == ["Seed", "Second"])
    }

    @Test func staleScriptEditCannotOverwriteNewerTurn() async throws {
        let fixture = try EPUBLibraryFixture(); defer { fixture.remove() }
        let book = try await fixture.install(fixture.archive()).book
        let session = try await fixture.service.startStory(book: book, roleKind: .original, roleName: "Reader", premise: "")
        let original = try await fixture.store.playStoryTurn(sessionID: session.id, expectedCount: 0, action: "Start")
        let edited = try await fixture.service.editStoryTurn(sessionID: session.id, turnID: original.id, action: nil, narration: "New", expected: original)
        do {
            _ = try await fixture.service.editStoryTurn(sessionID: session.id, turnID: original.id, action: nil, narration: "Late", expected: original)
            Issue.record("A stale snapshot changed the turn")
        } catch StoryTurnError.staleCount { }
        #expect(try await fixture.store.storyTurns(sessionID: session.id) == [edited])
    }
}
