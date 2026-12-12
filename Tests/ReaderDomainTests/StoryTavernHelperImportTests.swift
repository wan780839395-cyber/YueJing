import Foundation
import Testing
@testable import ReaderDomain

struct StoryTavernHelperImportTests {
    private typealias Import = StoryTavernJSONImport

    private func inspect(_ json: String, file: String = "fixture") throws -> Import.Item {
        let items = try Import.inspect(Data(json.utf8), fallbackName: file)
        return try #require(items.first)
    }

    @Test func aHelperTakesPriorityOverExtraDeclarativeKeysAndKeepsTheExactSource() throws {
        let item = try inspect(#"""
        {"type":"script","enabled":true,"id":"  pack  ","name":"Kit","tools":[],"rules":[],
         "info":"Author note","content":"\r\n  (()=>{ctx.fetch = next; window.localStorage.getItem('x');})();\n",
         "button":{"enabled":true,"buttons":[{"name":"Run ","visible":true},{"name":"Quiet","visible":false}]},
         "data":{"group":{"numbers":[1,2,3],"api_key":"excluded"},"auth":"excluded"}}
        """#)
        let mapping = item.mapping
        #expect(mapping.format == .tavernHelperScript)
        #expect(mapping.spec.enabled && mapping.spec.id == "pack")
        #expect(mapping.spec.scriptSource == "\r\n  (()=>{ctx.fetch = next; window.localStorage.getItem('x');})();\n")
        #expect(mapping.info == "Author note")
        #expect(mapping.scriptButtons == ["Run "])
        let summary = try #require(mapping.helperSummary)
        #expect(summary.enabled == true && summary.buttonEnabled == true && !summary.derivedID)
        #expect(summary.buttonCount == 2 && summary.visibleButtonCount == 1)
        #expect(summary.assignsFetch && summary.storageAPIs == ["localStorage"])
        #expect(item.tier == .partialWithBrowserNetworkHook)
        let raw = try #require(mapping.helperBundle?.helperScriptJSON)
        let helper = StoryTavernHostData.object(raw)
        #expect(helper["id"] as? String == "pack")
        #expect(helper["content"] == nil && !raw.contains("excluded"))
        let button = try #require(helper["button"] as? [String: Any])
        #expect((button["buttons"] as? [[String: Any]])?.count == 2)
        let data = try #require(helper["data"] as? [String: Any])
        #expect((data["group"] as? [String: [Int]])?["numbers"] == [1, 2, 3])
    }

    @Test func scriptSwitchIsIndependentOfGroupAndPerButtonVisibility() throws {
        let json = #"""
        {"scripts":[
          {"type":"script","name":"A","enabled":true,"content":"void 1;",
           "button":{"enabled":false,"buttons":[{"name":"Show","visible":true}]}},
          {"type":"script","name":"B","enabled":true,"content":"void 2;",
           "button":{"enabled":false,"buttons":[{"name":"Hidden","visible":false}]}},
          {"type":"script","name":"C","enabled":false,"content":"void 3;",
           "button":{"buttons":[{"name":"Legacy"},{"name":"Legacy"},{"name":"Hidden","visible":false}]}}
        ]}
        """#
        let items = try Import.inspect(Data(json.utf8))
        #expect(items.map(\.mapping.spec.enabled) == [true, true, false])
        #expect(items.map(\.mapping.scriptButtons) == [[], [], ["Legacy"]])
        #expect(items.map(\.mapping.helperSummary?.buttonCount) == [1, 1, 3])
        #expect(items.map(\.mapping.helperSummary?.buttonEnabled) == [false, false, nil])
        #expect(items.map(\.mapping.helperSummary?.visibleButtonCount) == [0, 0, 1])
    }

    @Test func generatedIdentityDoesNotDependOnFilenameKeyOrderBOMOrArrayPosition() throws {
        let json = #"{"type":"script","name":"A","content":"void 1;","data":{"x":1,"y":2}}"#
        let first = try inspect(json)
        let other = #"{"data":{"y":2,"x":1},"name":"A","content":"void 1;","type":"script","id":"  "}"#
        let again = try inspect("\u{FEFF}" + other, file: "renamed")
        #expect(first.id == again.id && first.mapping.helperSummary?.derivedID == true)
        #expect(StoryTavernHostData.object(again.mapping.helperScriptJSON)["id"] == nil)
        let modified = json.replacingOccurrences(of: "void 1", with: "void 2")
        let reordered = try Import.inspect(Data("[\(modified),\(json)]".utf8))
        #expect(reordered.last?.id == first.id && reordered.first?.id != first.id)
        let dataChanged = try inspect(json.replacingOccurrences(of: #""y":2"#, with: #""y":3"#))
        #expect(dataChanged.id != first.id)
        let legacy = try first.targeting("tavern:A")
        #expect(legacy.id == "tavern:A" && legacy.mapping.helperBundle?.pluginID == legacy.id)
        #expect(throws: Import.Failure.missingIdentity) { try first.targeting("tavern:B") }
        let explicit = try inspect(#"{"type":"script","id":"assigned","name":"A","content":"void 1;"}"#)
        #expect(throws: Import.Failure.missingIdentity) { try explicit.targeting("tavern:A") }
    }

    @Test func assignmentHintsAreSeparateFromCallsAndCannotRegisterNestedNativeCommands() throws {
        let item = try inspect(#"""
        {"type":"script","content":"const target = context;target['fetch'] = f; eventOn('a',()=>{setVar('a','b')});sessionStorage.clear();indexedDB.open('db');"}
        """#)
        let summary = try #require(item.mapping.helperSummary)
        #expect(summary.assignsFetch && summary.networkAPIs == ["fetch"])
        #expect(summary.storageAPIs == ["sessionStorage", "indexedDB"])
        #expect(item.mapping.spec.tools.isEmpty && item.mapping.spec.rules.isEmpty)
        #expect(item.mapping.unmappedFeatures.contains("eventOn"))
        #expect(StoryTavernPluginMapper.requiresBrowserNetworkHook("target['fetch'] = f"))
        let call = try inspect(#"{"type":"script","content":"if (fetch === old) { fetch('test'); }"}"#)
        #expect(call.mapping.helperSummary?.assignsFetch == false)
        #expect(call.mapping.helperSummary?.networkAPIs == ["fetch"])
        let arrow = try inspect(#"{"type":"script","content":"items.map(fetch => fetch);"}"#)
        #expect(arrow.mapping.helperSummary?.assignsFetch == false)
    }

    @Test func localReviewRejectsInvalidItemsBeforeAnyInstall() throws {
        let blank = #"{"type":"script","name":"Empty","content":" \n"}"#
        let valid = #"{"type":"script","id":"a","name":"A","content":"void 1;"}"#
        #expect(throws: Import.Failure.missingScript) { try inspect("[\(valid),\(blank)]") }
        #expect(throws: Import.Failure.duplicateID) { try inspect("[\(valid),\(valid)]") }
        #expect(throws: Import.Failure.invalidControls) {
            try inspect(#"{"type":"script","content":"void 1;","enabled":"false"}"#)
        }
        #expect(throws: Import.Failure.invalidControls) {
            try inspect(#"{"type":"script","content":"void 1;","button":{"buttons":[{"visible":"false"}]}}"#)
        }
        #expect(throws: Import.Failure.preset) { try inspect(#"{"prompts":[],"prompt_order":[]}"#) }
        #expect(throws: Import.Failure.malformed) { try inspect("{") }
        #expect(throws: Import.Failure.unsupported) { try inspect("{}") }
        #expect(throws: Import.Failure.reservedID) {
            try inspect(#"{"type":"script","id":"yj-shared-library::a","content":"void 1;"}"#)
        }
    }

    @Test func commandGrammarStillHandlesCommentsAndDeclarativeRowsInMixedBatches() throws {
        let data = Data(#"""
        [
          {"type":"script","name":"Literal","content":"// example\n; /* safe */ setVar('k','v');"},
          {"id":"native","name":"Native","rules":[]},
          {"display_name":"Ext","js":"main.js"},
          {"tools":[{"name":"declare"}]}
        ]
        """#.utf8)
        let items = try Import.inspect(data)
        #expect(items.map(\.mapping.format) == [.tavernHelperScript, .declarativeSpec, .extensionManifest, .toolDeclarations])
        let literal = try #require(items.first)
        #expect(literal.mapping.spec.rules.count == 1 && literal.mapping.unmappedFeatures.isEmpty)
        #expect(literal.mapping.spec.tools.map(\.name) == ["tavern_variables"])
    }

    @Test func moduleEntriesOnlyReportBrowserHintsAndDoNotMapNestedCommands() {
        let module = "/* import example */ ; // entry\nimport { f } from './f.js';\n"
            + String(repeating: "void 0;\n", count: 280_000)
            + "eventOn('ready',()=>{setVar('k','v');window.localStorage.clear();});"
        let manifest = StoryTavernPluginMapper.map(
            manifestJSON: #"{"name":"bundle","requires":["host"]}"#, scriptSource: module
        )
        #expect(manifest.format == .extensionManifest && manifest.spec.scriptSource == module)
        #expect(manifest.spec.rules.isEmpty && manifest.spec.tools.isEmpty && !manifest.spec.enabled)
        #expect(manifest.unmappedFeatures == ["eventOn", "localStorage", "requires",
                                              "unsupported script syntax", "window.localStorage"])
        let raw = StoryTavernPluginMapper.map(
            manifestJSON: nil, scriptSource: "/* entry */ export function main(){fetch('/x');}"
        )
        #expect(raw.unmappedFeatures == ["fetch", "unsupported script syntax"])
        let script = StoryTavernPluginMapper.map(
            manifestJSON: nil, scriptSource: "// import fetch\n document.querySelector('fetch');"
        )
        #expect(script.unmappedFeatures == ["document.querySelector", "unsupported script syntax"])
    }

    @Test func multiMegabytePickerCopyIsReadOnceAndRestoresBothScriptAndDataFromDisk() async throws {
        let suite = "helper-import-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        let url = dir.appendingPathComponent("helper.json")
        let source = "  (()=>{" + String(repeating: "void 0;\n", count: 550_000)
            + "target.fetch=next;localStorage.clear();})();\r\n"
        let json: [String: Any] = [
            "type": "script", "enabled": true, "name": "Fixture", "content": source,
            "button": ["enabled": false], "data": ["answer": 42]
        ]
        let bytes = try JSONSerialization.data(withJSONObject: json)
        try bytes.write(to: url)
        let items = try await Import.inspect(url)
        let item = try #require(items.first)
        #expect(item.mapping.helperSummary?.sourceBytes == source.utf8.count)
        #expect(item.mapping.helperSummary?.assignsFetch == true)
        #expect(item.mapping.helperSummary?.storageAPIs == ["localStorage"])
        let unchanged = try Data(contentsOf: url) == bytes
        #expect(unchanged)
        try FileManager.default.removeItem(at: url)
        let installed = try StoryDeclarativePluginStorage.install(item.mapping.spec, bundle: item.mapping.helperBundle,
            defaults: defaults, directory: dir, bundleDirectory: dir)
        #expect(!installed.enabled)
        #expect(StoryDeclarativePluginStorage.loadLight(defaults: defaults).first?.scriptSource == nil)
        let stored = StoryDeclarativePluginStorage.loadAll(defaults: defaults, directory: dir)
        let exact = stored.first?.scriptSource?.utf8.elementsEqual(source.utf8) == true
        #expect(exact)
        let bundle = try #require(StoryPluginBundleStorage.load(forPluginID: item.id, directory: dir))
        let helper = StoryTavernHostData.object(bundle.helperScriptJSON)
        #expect((helper["data"] as? [String: Int])?["answer"] == 42 && helper["content"] == nil)
    }

    @Test func chosenSameNameUpgradeKeepsRollbackAndRequiresFreshLocalConsent() throws {
        let suite = "helper-update-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: dir)
        }
        func install(_ item: Import.Item) throws -> StoryDeclarativePluginSpec {
            try StoryDeclarativePluginStorage.install(item.mapping.spec, bundle: item.mapping.helperBundle,
                defaults: defaults, directory: dir, bundleDirectory: dir)
        }
        let first = try inspect(#"{"type":"script","name":"Name","content":"void 1;","data":{"v":1}}"#)
        let second = try inspect(#"{"type":"script","name":"Name","content":"void 2;","data":{"v":2}}"#)
        let original = try install(first)
        _ = try StoryDeclarativePluginStorage.change(original, enabled: true, defaults: defaults,
                                                      directory: dir, bundleDirectory: dir)
        let identical = try install(first)
        #expect(identical.enabled)
        let upgraded = try install(second.targeting(first.id))
        #expect(!upgraded.enabled && upgraded.id == first.id && second.id != first.id)
        let archived = try StoryDeclarativePluginStorage.pendingRollback(forPluginID: first.id, directory: dir)
        #expect(archived?.spec.scriptSource == "void 1;" && archived?.bundle == first.mapping.helperBundle)
        let restored = StoryDeclarativePluginStorage.loadAll(defaults: defaults, directory: dir)
        #expect(restored.count == 1 && restored.first?.scriptSource == "void 2;")
    }
}
