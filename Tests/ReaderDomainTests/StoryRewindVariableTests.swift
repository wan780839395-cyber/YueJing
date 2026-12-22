import Foundation
import Testing
@testable import ReaderDomain

struct StoryRewindVariableTests {
    @Test func nativeOnlyRewindKeepsSharedGlobalsButCannotReadOrReplaceSessionScopedKeys() async throws {
        let f = try EPUBLibraryFixture()
        defer { f.remove() }
        let cast = StoryCast(playerName: "旅人", characterName: "船夫", isPureTavern: true)
        let room = try await f.service.startStory(book: nil, roleKind: .original, roleName: "旅人", premise: "",
            profile: cast.applying(to: .init()), title: "渡口")
        let target = try await f.service.writeStoryMessage("江上有雾。", kind: .assistant, session: room, after: nil)
        let shared = "shared_" + UUID().uuidString
        let existing = "last_" + room.id.uuidString
        let new = "new_" + room.id.uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        defer {
            for name in [shared, existing, new] { StoryGlobalVariablesStore.set(nil, forKey: name) }
        }
        StoryGlobalVariablesStore.set("MAP", forKey: shared)
        StoryGlobalVariablesStore.set("FUTURE_BRIDGE", forKey: existing)
        let json = """
        {"prompts":[{"identifier":"main","role":"system","content":"MAP={{getglobalvar::\(shared)}} BRIDGE={{getglobalvar::\(existing)}} {{setglobalvar::\(existing)::changed}}{{setglobalvar::\(new)::blocked}}{{setglobalvar::\(shared)::updated}}"},
        {"identifier":"chatHistory","marker":true}],
        "prompt_order":[{"character_id":100001,"order":[{"identifier":"main","enabled":true},{"identifier":"chatHistory","enabled":true}]}],
        "extensions":{"regex_scripts":[{"findRegex":"/PLACE/g","replaceString":"地点{{getglobalvar::\(existing)}}","placement":[1]}]}}
        """
        let preset = try StoryPresetParser.parse(Data(json.utf8), fallbackName: "fixture").authorizingPresetRegex(true)
        let config = StoryModelConfiguration(endpoint: try #require(URL(string: "https://example.invalid/v1/chat/completions")),
                                              model: "fixture")
        var options = StoryTavernConfiguration()
        options.generationType = .continue
        let ongoing = try await f.service.prepareStoryGeneration(session: room, expectedCount: 1, action: "",
            configuration: config, preset: preset, tavern: options)
        #expect(ongoing.messages.contains { $0.content.contains("BRIDGE=FUTURE_BRIDGE") })
        let rewind = try await f.service.prepareStoryGeneration(session: room, expectedCount: 1, action: "PLACE",
            configuration: config, preset: preset, replacingLatestTurnID: target.id)
        #expect(rewind.hookWrite == nil && rewind.messages.contains { $0.content.contains("MAP=MAP") })
        #expect(!rewind.messages.contains { $0.content.contains("FUTURE_BRIDGE") })
        #expect(rewind.currentPlayerInput.hasPrefix("地点") && !rewind.currentPlayerInput.contains("FUTURE_BRIDGE"))
        #expect(rewind.priorGlobalVariables[existing] == nil && rewind.globalVariableUpdates[existing] == nil)
        #expect(rewind.globalVariableUpdates[new] == nil && rewind.globalVariableUpdates[shared] == "updated")
        _ = try await f.service.runConfirmedStoryGeneration(rewind) { _, _ in "远处传来船歌。" }
        #expect(StoryGlobalVariablesStore.get(existing) == "FUTURE_BRIDGE")
        #expect(StoryGlobalVariablesStore.get(new) == nil)
        #expect(StoryGlobalVariablesStore.get(shared) == "updated")
    }

    @Test func nativeRetrievalAndPromptUseOneFrozenGlobalInput() {
        let key = "read_" + UUID().uuidString
        defer { StoryGlobalVariablesStore.set(nil, forKey: key) }
        StoryGlobalVariablesStore.set("before", forKey: key)
        var options = StoryTavernConfiguration()
        options.captureGlobals(for: UUID(), rewinding: false)
        StoryGlobalVariablesStore.set("after", forKey: key)
        #expect(options.originalGlobals[key] == "before" && options.activeGlobals[key] == "before")
        #expect(StoryGlobalVariablesStore.get(key) == "after")
    }
}
