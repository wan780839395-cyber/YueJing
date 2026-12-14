import Foundation
import Testing
@testable import ReaderDomain

struct StoryPluginPreferencesTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        "yuejing-prefs-" + UUID().uuidString, isDirectory: true
    )
    private typealias Store = StoryPluginWebStorageStore

    // A settings review may inspect one enabled installation. Loading that
    // subset must not migrate, truncate or activate any of the other scripts.
    @Test func inspectingOneEnabledPluginLeavesDisabledAndLegacySourcesIntact() throws {
        typealias Library = StoryDeclarativePluginStorage
        let suite = "settings.review." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        let items = ["first", "second", "dormant"].map { name in
            StoryDeclarativePluginSpec(id: name, name: name, enabled: name != "dormant",
                tools: [], rules: [], scriptSource: "console.log('\(name)')")
        }
        let old = try JSONEncoder().encode(items)
        defaults.set(old, forKey: Library.defaultsKey)
        let single = Library.loadEnabled(matching: "second", defaults: defaults, directory: directory)
        #expect(single.map(\.id) == ["second"] && single.first?.scriptSource == items[1].scriptSource)
        #expect(defaults.data(forKey: Library.defaultsKey) == old)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        let migrated = Library.loadAll(defaults: defaults, directory: directory)
        #expect(migrated.map(\.scriptSource) == items.map(\.scriptSource))
        #expect(Library.loadEnabled(defaults: defaults, directory: directory).map(\.id) == ["first","second"])
        #expect(Library.loadEnabled(matching: "dormant", defaults: defaults, directory: directory).isEmpty)
        #expect(Library.loadAll(defaults: defaults, directory: directory).map(\.scriptSource) == items.map(\.scriptSource))
    }

    @Test func largeStorageValuesAndPreferencesSurviveACompleteReopen() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = Store(directory: directory)
        let values = ["small": "a", "large": String(repeating: "x", count: 4 * 1024 * 1024 + 1)]
        let json = try JSONEncoder().encode(["theme": String(repeating: "b", count: 1024 * 1024 + 1)])
        let saved = store.replaceLocalStorage(values)
        let written = store.saveExtensionSettingsJSONData(json)
        #expect(saved && written)
        let reopened = Store(directory: directory)
        let recovered = reopened.loadLocalStorage()
        let matches = values == recovered && reopened.loadExtensionSettingsJSONData() == json
        #expect(matches)
    }

    @Test func independentPagesMergeUnrelatedChangesAndRejectSameKeyConflictAsAUnit() {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = Store(directory: directory)
        let start = ["shared": "base", "removed": "text"]
        store.replaceLocalStorage(start)
        var first = Store.Page(), other = Store.Page()
        first.load(from: store)
        other.load(from: store)
        let one = first.saveStorage(["shared": "new", "onlyFirst": "a"], to: store)
        var second = start
        second["onlyOther"] = "b"
        let two = other.saveStorage(second, to: store)
        #expect(one && two)
        let merged = ["shared": "new", "onlyFirst": "a", "onlyOther": "b"]
        #expect(store.loadLocalStorage() == merged)
        #expect(other.storage == second)
        second["onlyOther"] = "c"
        second["shared"] = "stale"
        let stale = other.saveStorage(second, to: store)
        #expect(!stale)
        #expect(store.loadLocalStorage() == merged && other.storage["onlyOther"] == "b")
        other.load(from: store)
        let retried = other.saveStorage(["shared": "reloaded"], to: store)
        #expect(retried && store.loadLocalStorage() == ["shared": "reloaded"])
    }

    @Test func warmPluginFormRejectsOldSessionEditsAndReopensThePersistedSelection() {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = Store(directory: directory)
        var draft = Store.Page(), other = Store.Page()
        draft.load(from: store)
        other.load(from: store)
        #expect(draft.isCurrent(in: store))
        let saved = other.saveSettings(Data(#"{"rain":{"enabled":true,"mode":"light"}}"#.utf8), to: store)
        #expect(saved && other.isCurrent(in: store) && !draft.isCurrent(in: store))
        let conflict = draft.saveSettings(Data(#"{"rain":{"enabled":false}}"#.utf8), to: store)
        #expect(!conflict && !draft.isCurrent(in: store))
        let reopened = Store(directory: directory)
        draft.load(from: reopened)
        #expect(draft.settings == other.settings && draft.isCurrent(in: reopened))
        let updated = other.saveStorage(["paper": "mist"], to: store)
        #expect(updated && !draft.isCurrent(in: reopened))
        draft.load(from: reopened)
        #expect(draft.storage["paper"] == "mist" && draft.isCurrent(in: reopened))
    }

    @Test func nestedSettingsMergeWhileNullNumbersBooleansAndArraysRemainDistinct() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = Store(directory: directory)
        store.saveExtensionSettingsJSONData(Data(#"{"p":{"switch":true,"arr":[1],"drop":1}}"#.utf8))
        var a = Store.Page(), b = Store.Page()
        a.load(from: store)
        b.load(from: store)
        let first = a.saveSettings(Data(#"{"p":{"switch":1,"arr":[1,2],"color":"tea"}}"#.utf8), to: store)
        let other = b.saveSettings(Data(#"{"p":{"switch":true,"arr":[1],"drop":1,"explicit":null}}"#.utf8), to: store)
        #expect(first && other)
        let merged = store.loadExtensionSettingsJSONData()
        let canonical = try JSONSerialization.data(withJSONObject: JSONSerialization.jsonObject(with: merged), options: [.sortedKeys])
        #expect(String(decoding: canonical, as: UTF8.self) == #"{"p":{"arr":[1,2],"color":"tea","explicit":null,"switch":1}}"#)
        let wrongType = b.saveSettings(Data(#"{"p":{"switch":false,"arr":[1],"drop":1}}"#.utf8), to: store)
        let wrongList = b.saveSettings(Data(#"{"p":{"switch":true,"arr":[1,3],"drop":1}}"#.utf8), to: store)
        #expect(!wrongType && !wrongList && store.loadExtensionSettingsJSONData() == merged)
        let malformed = b.saveSettings(Data("[]".utf8), to: store)
        #expect(!malformed && store.loadExtensionSettingsJSONData() == merged)
    }

    @Test func unreadablePreferencesAreNotReplacedWithAnEmptyHostSnapshot() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let storage = directory.appendingPathComponent("webstorage_v1.json")
        let settings = directory.appendingPathComponent("extension_settings_v1.json")
        let broken = Data("{".utf8)
        for url in [storage, settings] { try broken.write(to: url) }
        let store = Store(directory: directory)
        var page = Store.Page()
        page.load(from: store)
        let first = page.saveStorage(["badge": "new"], to: store)
        let second = page.saveSettings(Data("{}".utf8), to: store)
        #expect(!first && !second)
        for url in [storage, settings] {
            let bytes = try Data(contentsOf: url)
            #expect(bytes == broken)
        }
    }
}
