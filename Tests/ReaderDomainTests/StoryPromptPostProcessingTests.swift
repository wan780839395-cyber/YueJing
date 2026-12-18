import Foundation
import Testing
import ZIPFoundation
@testable import ReaderDomain

struct StoryPromptPostProcessingTests {
    @Test func allSillyTavernPromptPostProcessingModesTransformMessagesDeterministically() {
        let base: [StoryModelMessage] = [
            .init(role: "system", content: "Sys1"),
            .init(role: "system", content: "Sys2"),
            .init(role: "assistant", content: "Greeting"),
            .init(role: "system", content: "MidSys"),
            .init(role: "user", content: "Action1"),
            .init(role: "user", content: "Action2"),
            .init(role: "assistant", content: "Reply1")
        ]

        #expect(StoryPromptPostProcessing.none.apply(to: base) == base)

        let merged = StoryPromptPostProcessing.merge.apply(to: base)
        #expect(merged.map(\.role) == ["system", "assistant", "system", "user", "assistant"])
        #expect(merged[0].content == "Sys1\n\nSys2")
        #expect(merged[3].content == "Action1\n\nAction2")

        let semi = StoryPromptPostProcessing.semi.apply(to: base)
        #expect(semi.map(\.role) == ["system", "assistant", "user", "assistant"])
        #expect(semi[0].content == "Sys1\n\nSys2")
        #expect(semi[2].content == "MidSys\n\nAction1\n\nAction2")

        let strict = StoryPromptPostProcessing.strict.apply(to: base)
        #expect(strict.map(\.role) == ["system", "user", "assistant", "user", "assistant"])
        #expect(strict[1].content == "[Start a new Chat]")
        #expect(strict[2].content == "Greeting")
        #expect(strict[3].content == "MidSys\n\nAction1\n\nAction2")

        let single = StoryPromptPostProcessing.single.apply(to: base)
        #expect(single.count == 1)
        #expect(single[0].role == "user")
        #expect(single[0].content.contains("Sys1"))
        #expect(single[0].content.contains("Reply1"))

        #expect(StoryPromptPostProcessing(tavernValue: "strict_tools") == .strictTools)
        #expect(StoryPromptPostProcessing(tavernValue: "none") == StoryPromptPostProcessing.none)
        #expect(StoryPromptPostProcessing(tavernValue: "unknown_mode") == nil)

        #expect(StoryPromptPostProcessing.resolve(
            presetForced: .strict, presetDefault: .merge, runtime: .semi
        ) == .strict)
        #expect(StoryPromptPostProcessing.resolve(
            presetForced: nil, presetDefault: .merge, runtime: .semi
        ) == .semi)
        #expect(StoryPromptPostProcessing.resolve(
            presetForced: nil, presetDefault: .merge, runtime: .none
        ) == .merge)
    }

    @Test func presetParserAndRuntimeSettingsPreservePromptPostProcessing() throws {
        let presetJSON = """
        {
          "name": "PostProcPreset",
          "custom_prompt_post_processing": "semi",
          "prompts": [
            {"identifier": "main", "name": "Main", "role": "system", "content": "Hello"},
            {"identifier": "chatHistory", "name": "History", "marker": true}
          ],
          "prompt_order": [
            {"character_id": 100001, "order": [
              {"identifier": "main", "enabled": true},
              {"identifier": "chatHistory", "enabled": true}
            ]}
          ],
          "extensions": {
            "SPreset": {
              "ForcedPostProcessing": {"enabled": true, "mode": "strict_tools"}
            }
          }
        }
        """
        let version = try StoryPresetParser.parse(Data(presetJSON.utf8), fallbackName: "Fallback")
        #expect(version.chatFormat?.promptPostProcessing == .semi)
        #expect(version.chatFormat?.forcedPromptPostProcessing == .strictTools)

        // Legacy runtime JSON without promptPostProcessing decodes safely to .none
        let legacyJSON = #"{"streamEnabled":true,"firstTokenTimeoutSeconds":120,"totalTimeoutSeconds":300,"mergeAdjacentSystemMessages":true}"#
        let decoded = try JSONDecoder().decode(StoryModelRuntimeSettings.self, from: Data(legacyJSON.utf8))
        #expect(decoded.mergeAdjacentSystemMessages == true)
        #expect(decoded.promptPostProcessing == .none)
    }

    @Test func globalRegexBridgeLenientWriteAndSillyTavernJSONImportWork() throws {
        let sessionID = UUID()
        let existingGlobal = StoryRegexRecord(
            id: UUID().uuidString, sessionID: nil, name: "ExistingGlobal",
            pattern: "foo", replacement: "bar", stage: .display, priority: 0, enabled: true
        )
        let sessionOnly = StoryRegexRecord(
            id: UUID().uuidString, sessionID: sessionID, name: "SessionRule",
            pattern: "abc", replacement: "xyz", stage: .display, priority: 0, enabled: true
        )
        let bridge = StoryTavernRegexBridge(records: [existingGlobal, sessionOnly], sessionID: sessionID, scope: .global)
        #expect(bridge.originals == [existingGlobal])

        let twintailPayload: [[String: Any]] = [
            [
                "id": existingGlobal.id,
                "scope": "global",
                "script_name": "ExistingGlobal",
                "find_regex": "foo",
                "replace_string": "baz",
                "enabled": true,
                "stages": ["display"]
            ],
            [
                "id": "twintail-broken-bar-id",
                "scope": "global",
                "script_name": "01双马尾_断续竖线¦残留兜底还原",
                "find_regex": "/¦+/g",
                "replace_string": "$1",
                "enabled": true,
                "run_on_edit": true,
                "max_depth": 1,
                "source": ["user_input": false, "ai_output": true],
                "destination": ["display": true, "prompt": false]
            ]
        ]
        let updated = try bridge.replacement(twintailPayload, revision: bridge.revision, lenient: true)
        #expect(updated.count == 2)
        #expect(updated.allSatisfy { $0.sessionID == nil })
        #expect(updated[0].id == existingGlobal.id)
        #expect(updated[0].replacement == "baz")
        #expect(updated[1].name == "01双马尾_断续竖线¦残留兜底还原")
        #expect(updated[1].pattern == "¦+")
        #expect(updated[1].stage == .display)

        let stRegexJSON = """
        [
          {
            "scriptName": "ST Display Rule",
            "findRegex": "/<think>[\\\\s\\\\S]*?</think>/gi",
            "replaceString": "",
            "markdownOnly": true,
            "promptOnly": false,
            "disabled": false
          }
        ]
        """
        let imported = try StoryTavernRegexBridge.importSillyTavernRegexJSON(Data(stRegexJSON.utf8), sessionID: nil)
        #expect(imported.count == 1)
        #expect(imported[0].sessionID == nil)
        #expect(imported[0].name == "ST Display Rule")
        #expect(imported[0].stage == .display)
        #expect(imported[0].enabled == true)
    }

    @Test func ecosystemDetectorAndGitHubArchiveFastPathWorkWithFallback() async throws {
        let lwb = StoryDeclarativePluginSpec(
            id: "ext:littlewhitebox", name: "LittleWhiteBox", enabled: true,
            tools: [], rules: [], scriptSource: "console.log('lwb');"
        )
        let jsr = StoryDeclarativePluginSpec(
            id: "ext:js-slash-runner", name: "酒馆助手", enabled: true,
            tools: [], rules: [], scriptSource: "console.log('jsr');"
        )
        #expect(StoryTavernEcosystem.detectExternalHost(id: lwb.id, name: lwb.name) == .littleWhiteBox)
        #expect(StoryTavernEcosystem.detectExternalHost(id: jsr.id, name: jsr.name) == .tavernHelper)
        #expect(StoryTavernEcosystem.hasExternalLittleWhiteBox(in: [lwb]) == true)
        #expect(StoryTavernEcosystem.hasExternalLittleWhiteBox(in: [jsr]) == false)

        // Build a minimal in-memory GitHub repository ZIP archive and verify 1-shot archive fast-path
        let zipURL = FileManager.default.temporaryDirectory.appendingPathComponent("yj-test-\(UUID().uuidString).zip")
        defer { try? FileManager.default.removeItem(at: zipURL) }
        let archive = try Archive(url: zipURL, accessMode: .create)
        let manifestBytes = Data(#"{"display_name":"SampleExt","version":"1.0.0","js":"index.js"}"#.utf8)
        let scriptBytes = Data("export const ready = true;".utf8)
        try archive.addEntry(with: "SampleExt-main/manifest.json", type: .file, uncompressedSize: Int64(manifestBytes.count)) { pos, size in
            manifestBytes.subdata(in: Int(pos)..<Int(pos) + size)
        }
        try archive.addEntry(with: "SampleExt-main/index.js", type: .file, uncompressedSize: Int64(scriptBytes.count)) { pos, size in
            scriptBytes.subdata(in: Int(pos)..<Int(pos) + size)
        }
        let zipData = try Data(contentsOf: zipURL)
        let sha = String(repeating: "a", count: 40)
        let results = try await StoryTavernRemoteInstaller.prepareForURLInstallation(
            from: "https://github.com/example/SampleExt",
            useArchiveFastPath: true
        ) { url in
            if url.host == "api.github.com" {
                return Data(#"[{"sha":"\#(sha)"}]"#.utf8)
            }
            if url.host == "codeload.github.com", url.path == "/example/SampleExt/zip/\(sha)" {
                return zipData
            }
            throw URLError(.fileDoesNotExist)
        }
        #expect(results.count == 1)
        #expect(results[0].spec.name == "SampleExt")
        #expect(results[0].sourceURL == "https://raw.githubusercontent.com/example/SampleExt/\(sha)/manifest.json")
        #expect(results[0].bundle != nil)
    }
}
