import Foundation
import Testing
@testable import ReaderDomain

struct StoryPresetImportTests {
    @Test func localPresetImportChecksOrderAndPinsImmutableStoryVersion() async throws {
        try checkStoryPresetParser()
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let url = f.root.appendingPathComponent("sample.json")
        let json = #"{"name":"test","prompts":[{"identifier":"B","name":"Tone","role":"system","content":"Quiet prose.","system_prompt":false},{"identifier":"chatHistory","name":"Chat History","marker":true,"system_prompt":true}],"prompt_order":[{"character_id":100001,"order":[{"identifier":"B","enabled":true},{"identifier":"chatHistory","enabled":true}]}]}"#
        let original = Data(json.utf8); try original.write(to: url)
        let first = try await f.service.importStoryPreset(from: url)
        let duplicate = try await f.service.importStoryPreset(from: url)
        #expect(first.summary.id == duplicate.summary.id && first.summary.canSelect)
        #expect(try Data(contentsOf: url) == original)
        let book = try await f.install(f.archive()).book
        let session = try await f.service.startStory(book: book, roleKind: .original, roleName: "书客", premise: "", presetID: first.summary.id)
        try Data(json.replacingOccurrences(of: "Quiet prose.", with: "Short lines.").utf8).write(to: url)
        let newer = try await f.service.importStoryPreset(from: url)
        #expect(first.summary.id != newer.summary.id)
        try Data(json.replacingOccurrences(of: #""role":"system""#, with: #""role":"tool""#).utf8).write(to: url)
        let blocked = try await f.service.importStoryPreset(from: url)
        #expect(!blocked.summary.canSelect && !blocked.issues.isEmpty)
        await #expect(throws: StoryPresetStorageError.self) {
            try await f.service.startStory(book: book, roleKind: .canon, roleName: "书客", premise: "", presetID: blocked.summary.id)
        }
        let fresh = try LibraryStore(root: f.managed)
        let sessions = try await fresh.storySessions()
        #expect(sessions.count == 1 && sessions[0].id == session.id && sessions[0].presetID == first.summary.id)
        let kept = try await fresh.storyPreset(id: first.summary.id)
        #expect(kept == first)
        let all = try await fresh.storyPresets()
        #expect(all.count == 3)
    }

    @Test func presetExtractsRegexScriptsWithoutExecutingThem() throws {
        let json = #"""
        {"prompts":[{"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"chatHistory","enabled":true}]}],
         "future":true,"extensions":{"other":{"CANARY_private":true},"regex_scripts":[
           {"scriptName":"历史","findRegex":"/(旧)门/g","replaceString":"$1桥","promptOnly":true,"placement":[1,2]},
           {"findRegex":42},
           {"scriptName":"显示","findRegex":"注释","replaceString":"","markdownOnly":true,"disabled":true,"placement":[2]},
           {"scriptName":"原文","findRegex":"a","replaceString":"b"}]}}
        """#
        let preset = try StoryPresetParser.parse(Data(json.utf8), fallbackName: "样本")
        #expect(preset.summary.canSelect)
        #expect(preset.regexRules == [
            .init(name: "历史", pattern: "/(旧)门/g", replacement: "$1桥", enabled: true, stages: [.promptHistory], placement: [1, 2]),
            .init(name: "显示", pattern: "注释", replacement: "", enabled: false, stages: [.display], placement: [2]),
            .init(name: "原文", pattern: "a", replacement: "b", enabled: true, stages: [.source], placement: [])
        ])
        let data = try JSONEncoder().encode(preset)
        #expect(!String(decoding: data, as: UTF8.self).contains("CANARY_"))
        #expect(try JSONDecoder().decode(StoryPresetVersion.self, from: data) == preset)
        var legacy = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy.removeValue(forKey: "regexRules")
        var legacyEntries = try #require(legacy["entries"] as? [[String: Any]])
        legacyEntries[0].removeValue(forKey: "name")
        legacy["entries"] = legacyEntries
        let oldData = try JSONSerialization.data(withJSONObject: legacy)
        let decoded = try JSONDecoder().decode(StoryPresetVersion.self, from: oldData)
        #expect(decoded.regexRules.isEmpty && decoded.entries.first?.name == "")
    }

    @Test func editedPresetEntriesRoundTripWithoutResetOnReimport() async throws {
        let f = try EPUBLibraryFixture(); defer { f.remove() }
        let url = f.root.appendingPathComponent("edit.json")
        let json = #"""
        {"prompts":[{"identifier":"main","name":"原名","content":"原文"},{"identifier":"chatHistory","marker":true}],
         "prompt_order":[{"character_id":100001,"order":[{"identifier":"main","enabled":true},{"identifier":"chatHistory","enabled":true}]}]}
        """#
        try Data(json.utf8).write(to: url)
        var version = try await f.service.importStoryPreset(from: url)
        let history = version.entries[1]
        version.entries[0] = .init(identifier: "main", name: "新名", role: "assistant", enabled: false, content: "新文",
                                   isHistory: false, injectionPosition: 1, injectionDepth: 2, injectionOrder: 7)
        version.entries[1] = .init(identifier: "chatHistory", role: "", enabled: false, content: "", isHistory: true)
        var saved = try await f.service.updateStoryPresetVersion(version)
        #expect(!saved.summary.canSelect && !saved.issues.isEmpty)
        let reopened = try LibraryStore(root: f.managed)
        #expect(try await reopened.storyPresets() == [saved.summary])
        #expect(try await reopened.storyPreset(id: saved.summary.id) == saved)
        saved.entries[1] = history
        let ready = try await f.service.updateStoryPresetVersion(saved)
        #expect(ready.summary.canSelect && ready.issues.isEmpty && ready.entries == [version.entries[0], history])
        #expect(try await reopened.storyPresets() == [ready.summary])
        #expect(try await f.service.importStoryPreset(from: url) == ready)

        // Reimport the original bytes from an edited v1 snapshot that dropped empty host markers.
        let data = Data(json.replacingOccurrences(of: #""prompts":["#, with: #""prompts":[{"identifier":"scenario","marker":true},"#)
            .replacingOccurrences(of: #""order":["#, with: #""order":[{"identifier":"scenario","enabled":true},"#).utf8)
        var previous = try StoryPresetParser.parse(data, fallbackName: "旧档")
        previous.snapshotRevision = 1
        previous.entries.removeAll { $0.identifier == "scenario" }
        previous.entries[0] = ready.entries[0]
        _ = try await f.store.saveStoryPreset(previous)
        try data.write(to: url)
        let upgraded = try await f.service.importStoryPreset(from: url)
        #expect(upgraded.entries.map(\.identifier) == ["scenario", "main", "chatHistory"])
        #expect(upgraded.entries[0].slot == .scenario && upgraded.entries[1] == ready.entries[0])

        // Explicitly re-importing the same v5 bytes only fills the absent
        // empty-message template, preserving the player's previous edits.
        let newer = Data(json.replacingOccurrences(of: #""prompts":["#,
            with: #""send_if_empty":"请继续","prompts":["#).utf8)
        var legacy = try StoryPresetParser.parse(newer, fallbackName: "旧档")
        #expect(legacy.chatFormat?.sendIfEmpty == "请继续")
        legacy.snapshotRevision = 5
        legacy.chatFormat?.sendIfEmpty = nil
        legacy.entries[0] = ready.entries[0]
        #expect(legacy.effectiveIgnoredFields.contains("send_if_empty"))
        _ = try await f.store.saveStoryPreset(legacy)
        try newer.write(to: url)
        let reimported = try await f.service.importStoryPreset(from: url)
        #expect(reimported.entries[0] == ready.entries[0])
        #expect(reimported.chatFormat?.sendIfEmpty == "请继续")
        #expect(!reimported.effectiveIgnoredFields.contains("send_if_empty"))
    }
}
