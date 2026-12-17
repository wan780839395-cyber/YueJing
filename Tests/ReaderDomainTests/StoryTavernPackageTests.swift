import Foundation
import Testing
import ZIPFoundation
@testable import ReaderDomain

struct StoryTavernPackageTests {
    private func zip(_ files: [(String, String)], at url: URL) throws {
        let archive = try Archive(url: url, accessMode: .create)
        for (path, content) in files {
            let data = Data(content.utf8)
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .deflate) {
                offset, size in
                let start = Int(offset)
                return data.subdata(in: start..<(start + size))
            }
        }
    }

    private func makeRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private var files: [(String, String)] {
        [
            ("Lamps-main/manifest.json", #"{"name":"Lamps","display_name":"纸灯","js":"main.js","css":"skin/style.css","version":"2.3","dependencies":["third-party/Bells"]}"#),
            ("Lamps-main/main.js", #"import {eventSource} from "../../../../script.js"; import {light} from "./lib/lamp"; fetch("./ui/menu.html"); throw new Error("never execute while preparing");"#),
            ("Lamps-main/lib/lamp.mjs", #"export const light = 1; import "../main.js";"#),
            ("Lamps-main/ui/menu.html", #"<img src="./lamp.png">"#),
            ("Lamps-main/ui/lamp.png", "synthetic image"),
            ("Lamps-main/skin/style.css", #"body{background:url(./night.webp)}"#),
            ("Lamps-main/skin/night.webp", "synthetic background"),
            ("Lamps-main/late/extra.mjs", #"import {getContext} from "../../../../../script.js"; export const x = getContext;"#),
            ("Lamps-main/late/手册.html", "late page"),
            ("Lamps-main/notes.txt", "unselected"),
            ("__MACOSX/Lamps-main/manifest.json", "ignored")
        ]
    }

    @Test func gitArchiveUsesRealModuleGraphAndReadsOnlyRequestedMembers() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("纸灯.zip")
        try zip(files, at: file)
        let source = try Data(contentsOf: file)
        let package = try await StoryTavernLocalPackage.inspect(file)
        #expect(package.manifests == ["Lamps-main/manifest.json"])
        let preview = try await package.prepare(manifest: package.manifests[0])
        let bundle = try #require(preview.result.bundle)
        #expect(preview.result.version == "2.3" && bundle.extensionFolder == "Lamps")
        #expect(bundle.manifest?.dependencies == ["third-party/Bells"])
        #expect(bundle.entryPath == "main.js" && bundle.cssPath == "skin/style.css")
        let entry = try #require(bundle.files["main.js"])
        #expect(String(decoding: entry, as: UTF8.self).contains("window.__stScriptModule"))
        #expect(bundle.files["lib/lamp.mjs"] != nil && bundle.files["ui/lamp.png"] != nil)
        #expect(StoryPluginBundleStorage.asset(in: bundle, path: "lib/lamp")?.data == bundle.files["lib/lamp.mjs"])
        #expect(bundle.files["skin/night.webp"] != nil && bundle.files["notes.txt"] == nil)
        #expect(bundle.missingAssetCount == 0 && preview.included.count == 6)
        #expect(Set(preview.additional.map(\.path)) == ["late/extra.mjs", "late/手册.html", "notes.txt"])
        #expect(try Data(contentsOf: file) == source)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path) == ["纸灯.zip"])
    }

    @Test func embeddedPagesAlsoWorkInOfflineArchivesWithoutChangingOriginals() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let manifest = #"{"name":"灯","homePage":"https://github.com/fixture/Lamps","js":"dist/index.js"}"#
        let script = #"""
        const page = `<script src="/scripts/extensions/third-party/Lamps/lib/style.min.js"><\/script>
        <script src="/scripts/extensions/third-party/Lamps-alt/lib/style.min.js"></script>
        <img src="../paper.png"><img src="../missing.png">`;
        """#
        let file = root.appendingPathComponent("灯.zip")
        let base = [
            ("Copy-4.0/manifest.json", manifest),
            ("Copy-4.0/dist/index.js", script),
            ("Copy-4.0/paper.png", "synthetic image"),
            ("Lamps-alt/manifest.json", #"{"name":"Other","js":"entry.js"}"#),
            ("Lamps-alt/lib/style.min.js", "throw Error('wrong package');")
        ]
        let style = #"import "./base.mjs";"#
        try zip(base + [
            ("Copy-4.0/lib/style.min.js", style), ("Copy-4.0/lib/base.mjs", "throw Error('inert');")
        ], at: file)
        let original = try Data(contentsOf: file)
        let package = try await StoryTavernLocalPackage.inspect(file)
        let preview = try await package.prepare(manifest: "Copy-4.0/manifest.json")
        let bundle = try #require(preview.result.bundle)
        let entry = try #require(bundle.files["dist/index.js"])
        let mounted = try #require(StoryTavernBundleMount(bundle).address("lib/style.min.js"))
        let rendered = String(decoding: entry, as: UTF8.self)
        #expect(rendered.contains(mounted) && rendered.contains("/scripts/extensions/third-party/Lamps-alt/lib/style.min.js"))
        #expect(preview.result.spec.scriptSource == script && bundle.originalManifest == Data(manifest.utf8))
        #expect(bundle.files["lib/style.min.js"] == Data(style.utf8) && bundle.missingAssetCount == 1)
        #expect(Set(preview.included) == ["dist/index.js", "lib/style.min.js", "lib/base.mjs", "paper.png"])
        #expect(try Data(contentsOf: file) == original)

        // A sibling package cannot supply a missing script, even if its basename matches.
        let partial = root.appendingPathComponent("partial.zip")
        try zip(base, at: partial)
        let partialBytes = try Data(contentsOf: partial)
        let broken = try await StoryTavernLocalPackage.inspect(partial)
        do {
            _ = try await broken.prepare(manifest: "Copy-4.0/manifest.json")
            Issue.record("The archive omitted a required page script")
        } catch StoryTavernPackageError.missing(let path) {
            #expect(path == "lib/style.min.js")
        }
        #expect(try Data(contentsOf: partial) == partialBytes)
        #expect(try Data(contentsOf: file) == original)
    }

    @Test func computedResourcesAreOptionalAndReachTheSameDisabledInstallation() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("package.zip")
        try zip(files, at: file)
        let package = try await StoryTavernLocalPackage.inspect(file)
        let path = try #require(package.manifests.first)
        let base = try await package.prepare(manifest: path)
        let revised = try await package.prepare(manifest: path, adding: ["late/手册.html", "late/extra.mjs"])
        #expect(revised.bytes > base.bytes && revised.additional == base.additional)
        let result = revised.result
        let bundle = try #require(result.bundle)
        let entry = try #require(bundle.files["late/extra.mjs"])
        #expect(String(decoding: entry, as: UTF8.self).contains("window.__stScriptModule"))
        #expect(bundle.files["notes.txt"] == nil && bundle.files["late/手册.html"] == Data("late page".utf8))
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let installed = try StoryDeclarativePluginStorage.install(result.spec, bundle: bundle, version: result.version,
            defaults: defaults, directory: root, bundleDirectory: root)
        #expect(!installed.enabled)
        let loaded = try #require(StoryPluginBundleStorage.load(forPluginID: installed.id, directory: root))
        #expect(loaded == bundle)
        #expect(StoryPluginBundleStorage.asset(in: loaded, path: "late/手册.html")?.data == Data("late page".utf8))
    }

    @Test func multipleManifestsAreIsolatedIncludingComputedResources() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("collection.zip")
        try zip(files + [
            ("第二份/manifest.json", #"{"display_name":"钟","js":"./entry.js"}"#),
            ("第二份/entry.js", "export const tone = 2;"),
            ("第二份/说明.txt", "second")
        ], at: file)
        let package = try await StoryTavernLocalPackage.inspect(file)
        #expect(package.manifests.count == 2)
        let selected = try await package.prepare(manifest: "第二份/manifest.json")
        #expect(selected.included == ["entry.js"])
        #expect(selected.additional.map(\.path) == ["说明.txt"])
        do {
            _ = try await package.prepare(manifest: "第二份/manifest.json", adding: ["../Lamps-main/notes.txt"])
            Issue.record("Selected another extension's resource")
        } catch StoryTavernPackageError.outside {}
    }

    @Test func missingOrExternalEntryHasNoNetworkFallback() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("partial.zip")
        try zip([
            ("manifest.json", #"{"name":"A","js":"https://example.invalid/a.js"}"#),
            ("inner/manifest.json", #"{"name":"B","js":"../b.js"}"#),
            ("b.js", "window.b = true;"),
            ("third/manifest.json", #"{"name":"C","js":"absent.js"}"#)
        ], at: file)
        let package = try await StoryTavernLocalPackage.inspect(file)
        for name in ["manifest.json", "inner/manifest.json"] {
            do {
                _ = try await package.prepare(manifest: name)
                Issue.record("Unexpected external entry")
            } catch StoryTavernPackageError.outside {}
        }
        do {
            _ = try await package.prepare(manifest: "third/manifest.json")
            Issue.record("Unexpected missing entry")
        } catch StoryTavernPackageError.missing(let path) { #expect(path == "absent.js") }
    }

    @Test func duplicateNormalizedNamesCannotSilentlyReplaceFiles() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("duplicate.zip")
        try zip([("manifest.json", "{}"), ("a.js", "first"), ("./a.js", "second")], at: file)
        do {
            _ = try await StoryTavernLocalPackage.inspect(file)
            Issue.record("Ambiguous name was accepted")
        } catch StoryTavernPackageError.duplicatePath {}
    }

    @Test func changedArchiveBetweenSelectionAndPreparationDoesNotReplacePlugin() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("sample.zip")
        try zip(files, at: file)
        let package = try await StoryTavernLocalPackage.inspect(file)
        try FileManager.default.removeItem(at: file)
        try zip(files + [("Lamps-main/added.txt", "late")], at: file)
        do {
            _ = try await package.prepare(manifest: "Lamps-main/manifest.json")
            Issue.record("Substitution was accepted")
        } catch StoryTavernPackageError.changed {}
    }

    @Test func nestedExtensionsAreIndependentButWebAppManifestsRemainAvailable() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("many.zip")
        try zip([
            ("manifest.json", #"{"display_name":"A","js":"a.js"}"#),
            ("a.js", #"fetch("./nested/private.html");"#),
            ("icons/manifest.json", #"{"icons":[]}"#),
            ("nested/manifest.json", #"{"display_name":"B","js":"b.js"}"#),
            ("nested/b.js", "export const b=1;"),
            ("nested/private.html", "own template")
        ], at: file)
        let package = try await StoryTavernLocalPackage.inspect(file)
        #expect(package.manifests == ["manifest.json", "nested/manifest.json"])
        let a = try await package.prepare(manifest: "manifest.json")
        #expect(a.result.bundle?.missingAssetCount == 1)
        #expect(a.included == ["a.js"] && a.additional.map(\.path) == ["icons/manifest.json"])
        do {
            _ = try await package.prepare(manifest: "manifest.json", adding: ["nested/private.html"])
            Issue.record("Child extension was merged into its parent")
        } catch StoryTavernPackageError.outside {}
        let b = try await package.prepare(manifest: "nested/manifest.json", adding: ["private.html"])
        #expect(b.included == ["b.js", "private.html"])
    }

    @Test func manualGraphRootsAlsoDiscoverNestedImportsAndTemplateAssets() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("resources.zip")
        try zip(files + [
            ("Lamps-main/widgets/list.mjs", #"import "./state.js"; fetch("./body.html");"#),
            ("Lamps-main/widgets/state.js", "export let state = {};"),
            ("Lamps-main/widgets/body.html", #"<img src="badge.svg">"#),
            ("Lamps-main/widgets/badge.svg", "<svg/>"),
            ("Lamps-main/widgets/theme.css", #"@import "./colors.css";"#),
            ("Lamps-main/widgets/colors.css", ":root{--primary:orange}")
        ], at: file)
        let package = try await StoryTavernLocalPackage.inspect(file)
        let chosen: Set<String> = ["widgets/list.mjs", "widgets/theme.css"]
        let plan = try await package.prepare(manifest: "Lamps-main/manifest.json", adding: chosen)
        #expect(plan.selected == chosen)
        #expect(Set(plan.included).isSuperset(of: chosen))
        #expect(plan.included.contains("widgets/state.js") && plan.included.contains("widgets/body.html"))
        #expect(plan.included.contains("widgets/badge.svg") && plan.included.contains("widgets/colors.css"))
        #expect(plan.result.bundle?.missingAssetCount == 0 && !plan.included.contains("notes.txt"))
    }

    @Test func nativeNamesSpacesAndEscapedURLsResolveOnceWithinThePackage() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("风 铃.zip")
        try zip([
            ("manifest.json", #"{"display_name":"风铃","js":"脚本/入口 文件.js","css":"样式/字体.css"}"#),
            ("脚本/入口 文件.js", #"import "./另 一段.mjs"; fetch("../卡片/说明%20页面.html");"#),
            ("脚本/另 一段.mjs", "export const value = 1;"),
            ("卡片/说明 页面.html", "中文资源"),
            ("样式/字体.css", "body{font-size: 1em}")
        ], at: file)
        let package = try await StoryTavernLocalPackage.inspect(file)
        let preview = try await package.prepare(manifest: "manifest.json")
        #expect(preview.result.bundle?.entryPath == "脚本/入口 文件.js")
        #expect(preview.result.bundle?.cssPath == "样式/字体.css")
        #expect(preview.included.contains("脚本/另 一段.mjs") && preview.included.contains("卡片/说明 页面.html"))
        #expect(preview.result.bundle?.missingAssetCount == 0)
        #expect(preview.result.bundle?.files["卡片/说明 页面.html"] == Data("中文资源".utf8))

        let base = try #require(URL(string: "https://package.invalid/ext/entry.js"))
        let mixed = try #require(StoryTavernRemoteInstaller.resourceURL("卡片/说明%20页面.html", relativeTo: base))
        #expect(mixed.path == "/ext/卡片/说明 页面.html")
        #expect(!mixed.absoluteString.contains("%2520"))
        #expect(StoryTavernRemoteInstaller.resourceURL("卡片/%2E%2E/页面.html", relativeTo: base) == nil)
        #expect(StoryTavernRemoteInstaller.resourceURL("卡片/说明%2520页面.html", relativeTo: base) == nil)
    }

    @Test func manifestReadByAPluginGetsOnlyProjectedFieldsAndTheArchiveStaysIntact() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("data.zip")
        let raw = #"{"display_name":"A","js":"entry.js","version":"2","hooks":{"activate":"start"},"extra_bag":{"private":"NOT_FOR_JS"}}"#
        try zip([
            ("manifest.json", raw),
            ("entry.js", #"fetch("./manifest.json"); import data from "./manifest.json"; export const start = () => data.version;"#)
        ], at: file)
        let package = try await StoryTavernLocalPackage.inspect(file)
        let plan = try await package.prepare(manifest: "manifest.json")
        let bundle = try #require(plan.result.bundle)
        #expect(bundle.originalManifest == Data(raw.utf8))
        let allowed = try #require(StoryPluginBundleStorage.asset(in: bundle, path: "manifest.json")?.data)
        let json = try #require(try JSONSerialization.jsonObject(with: allowed) as? [String: Any])
        #expect(json["version"] as? String == "2" && (json["hooks"] as? [String: String])?["activate"] == "start")
        #expect(!String(decoding: allowed, as: UTF8.self).contains("NOT_FOR_JS"))
        #expect(StoryTavernRemoteInstaller.resourceURL("icons/%2e%2e/secret.txt") == nil)
        #expect(StoryTavernRemoteInstaller.resourceURL("icons/%252fsecret.txt") == nil)
    }

    @Test func looseHelperLocalModulesAreNotCapturedByTheirBasenames() {
        let inline = #"""
        import { mine } from "./events.js";
        import { util } from "./parts/utils.js";
        import { state } from "./st-context.js";
        import { getContext } from "./script.js";
        import { eventSource } from "/scripts/events.js";
        import { modules } from "../extensions.js";
        import { SlashCommandScope } from "../../../slash-commands/SlashCommandScope.js";
        import { ARGUMENT_TYPE } from "/scripts/slash-commands/SlashCommandArgument.js";
        import { enumIcons } from "../../../slash-commands/SlashCommandCommonEnumsProvider.js";
        import { example } from "./src/SlashCommandScope.js";
        """#
        let rewritten = StoryTavernRemoteInstaller.rewriteHostImports(in: inline)
        #expect(rewritten.contains(#"from "./events.js""#))
        #expect(rewritten.contains(#"from "./parts/utils.js""#))
        #expect(rewritten.contains(#"from "./st-context.js""#))
        #expect(rewritten.contains(#"from "./src/SlashCommandScope.js""#))
        #expect(rewritten.components(separatedBy: "window.__stSlashModule").count == 4)
        #expect(!rewritten.contains(#"from "./script.js""#))
        #expect(rewritten.contains("window.__stScriptModule") && rewritten.contains("window.__stExtensionsModule"))
    }

    @Test func libraryImportsShareTheHostOnlyAtTheTavernRoot() throws {
        let source = #"""
        import all, { lodash as utils, DOMPurify } from "../../../../lib.js";
        import * as lib from "/lib.js?release=1";
        const late = await import("/lib.js#fallback");
        import { local } from "./lib.js";
        import vendor from "../vendor/lib.js";
        import own from "/scripts/extensions/third-party/mine/lib.js";
        """#
        let text = StoryTavernRemoteInstaller.rewriteHostImports(in: source)
        #expect(text.contains("const all = window.__stLibModule.default ?? window.__stLibModule"))
        #expect(text.contains("lodash: utils, DOMPurify"))
        #expect(text.contains("const lib = window.__stLibModule"))
        #expect(text.contains("Promise.resolve(window.__stLibModule)"))
        #expect(text.contains(#"from "./lib.js""#) && text.contains(#"from "../vendor/lib.js""#))
        #expect(text.contains(#"from "/scripts/extensions/third-party/mine/lib.js""#))
        let current = try #require(URL(string: "https://package.invalid/mine/src/index.js"))
        let sibling = #"import { yaml } from "../lib.js";"#
        #expect(StoryTavernRemoteInstaller.rewriteHostImports(in: sibling, source: current, root: "/mine") == sibling)
        let atOrigin = try #require(URL(string: "https://fixture.invalid/dist/index.js"))
        let owned = #"import { EventEmitter } from "../lib/eventemitter.js";"#
        let external = #"import { EventEmitter } from "../../lib/eventemitter.js";"#
        #expect(StoryTavernRemoteInstaller.rewriteHostImports(in: owned, source: atOrigin, root: "/") == owned)
        let host = StoryTavernRemoteInstaller.rewriteHostImports(in: external, source: atOrigin, root: "/")
        #expect(host.contains("window.__stScriptModule"))
    }

    @Test func libraryFileRetainsReviewedBytesEvenIfPickerCopyChanges() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("purify.min.js")
        let data = Data([0xef, 0xbb, 0xbf]) + Data(#"throw Error("static file only");"#.utf8)
        try data.write(to: file)
        let read = try await StoryTavernLibrary.File.read(file)
        try Data("different".utf8).write(to: file)
        let key = try #require(StoryTavernLibrary.suggestedName(for: file.lastPathComponent))
        let target = try StoryTavernLibrary(name: key, style: .classic)
        let item = read.package(target)
        #expect(key == "DOMPurify" && target.symbol == "DOMPurify")
        #expect(!item.spec.enabled && item.spec.nativeDeclarations == nil && item.spec.id == target.id)
        #expect(item.bundle.files == ["library.js": data] && item.bundle.library == target && read.digest.count == 64)
        #expect(try JSONDecoder().decode(StoryPluginBundleStorage.Bundle.self, from: JSONEncoder().encode(item.bundle)) == item.bundle)
        let legacy = Data(#"{"pluginID":"other","entryPath":"m.js","files":{}}"#.utf8)
        #expect(try JSONDecoder().decode(StoryPluginBundleStorage.Bundle.self, from: legacy).library == nil)
    }

    @Test func libraryNamesAndModuleBindingsPreserveExactCaseAndRefuseInvalidExports() throws {
        #expect(try StoryTavernLibrary(name: "lodash", style: .classic).symbol == "_")
        #expect(try StoryTavernLibrary(name: "yaml", style: .namedExport).symbol == "yaml")
        #expect(try StoryTavernLibrary(name: "custom", style: .namedExport, symbol: "decode").symbol == "decode")
        #expect(try StoryTavernLibrary(name: "custom", style: .namespace, symbol: "ignore").symbol == nil)
        #expect(try StoryTavernLibrary(name: "Other", style: .defaultExport).id != StoryTavernLibrary(name: "other", style: .classic).id)
        for name in ["", "   ", "__proto__", "constructor", "prototype", "then", "default", "initLibraryShims", "x.y", "a-b"] {
            #expect(throws: StoryTavernLibrary.Failure.self) { try StoryTavernLibrary(name: name, style: .classic) }
        }
        #expect(throws: StoryTavernLibrary.Failure.self) {
            try StoryTavernLibrary(name: "ok", style: .namedExport, symbol: "a.b")
        }
        for bad in [Data(), Data("  ".utf8), Data([0xff, 0x00]), Data(" <html>error</html>".utf8)] {
            #expect(throws: StoryTavernLibrary.Failure.self) { try StoryTavernLibrary.File(data: bad) }
        }
    }

    @Test func changingOnlyTheLibraryExportRevokesTheGrantAndAllowsRestoringPriorMapping() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "library-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let bundles = root.appendingPathComponent("bundles")
        let file = try StoryTavernLibrary.File(data: Data("export const a=1,b=2;".utf8))
        let first = file.package(try StoryTavernLibrary(name: "demo", style: .namedExport, symbol: "a"))
        let second = file.package(try StoryTavernLibrary(name: "demo", style: .namedExport, symbol: "b"))
        typealias Store = StoryDeclarativePluginStorage
        let saved = try Store.install(first.spec, bundle: first.bundle, version: file.digest,
                                      defaults: defaults, directory: root, bundleDirectory: bundles)
        #expect(!saved.enabled)
        _ = try Store.change(saved, enabled: true, defaults: defaults, directory: root, bundleDirectory: bundles)
        let identical = try Store.install(first.spec, bundle: first.bundle, version: file.digest,
                                          defaults: defaults, directory: root, bundleDirectory: bundles)
        #expect(identical.enabled && !Store.hasRollback(forPluginID: saved.id, directory: root))
        let changed = try Store.install(second.spec, bundle: second.bundle, version: file.digest,
                                        defaults: defaults, directory: root, bundleDirectory: bundles)
        #expect(!changed.enabled)
        let previous = try #require(try Store.pendingRollback(forPluginID: saved.id, directory: root))
        #expect(previous.bundle?.library?.symbol == "a")
        let restored = try Store.install(previous.spec, bundle: previous.bundle, version: previous.version,
                                         defaults: defaults, directory: root, bundleDirectory: bundles, restoring: previous.revision)
        #expect(!restored.enabled && StoryPluginBundleStorage.load(forPluginID: saved.id, directory: bundles) == first.bundle)
    }

    @Test func serverPluginArchiveReportsUnsupportedAndFrontendApiCallsSurfaceDependencyNote() async throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }

        let serverZip = root.appendingPathComponent("st-voice-server.zip")
        try zip([
            ("st-voice-server/package.json", #"{"name":"st-voice-server","dependencies":{"express":"^4.19.0"}}"#),
            ("st-voice-server/index.js", #"async function init(router) { router.post('/speak', () => {}); } module.exports = { init };"#),
        ], at: serverZip)
        do {
            _ = try await StoryTavernLocalPackage.inspect(serverZip)
            Issue.record("Expected serverPluginUnsupported error")
        } catch let error as StoryTavernPackageError {
            #expect(error == .serverPluginUnsupported("st-voice-server"))
            #expect(error.localizedDescription.contains("Node 后端插件"))
        }

        let hybridZip = root.appendingPathComponent("hybrid-frontend.zip")
        try zip([
            ("hybrid-frontend/manifest.json", #"{"display_name":"混合扩展","js":"index.js"}"#),
            ("hybrid-frontend/index.js", #"async function ping() { return fetch('/api/plugins/custom-helper/ping'); }"#),
        ], at: hybridZip)
        let opened = try await StoryTavernLocalPackage.inspect(hybridZip)
        let manifest = try #require(opened.manifests.first)
        let preview = try await opened.prepare(manifest: manifest)
        #expect(preview.serverDependencyNote?.contains("/api/plugins/") == true)
    }
}
