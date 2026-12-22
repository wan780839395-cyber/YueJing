import Foundation
import Testing
import ZIPFoundation
@testable import ReaderDomain

struct StoryTavernBuildManifestTests {
    private let root = "https://fixture.invalid/pack/manifest.json"

    private actor Source {
        let files: [String: String]
        var requests: [String: Int] = [:]

        init(_ files: [String: String]) { self.files = files }

        func read(_ url: URL) throws -> Data {
            guard url.scheme == "https", url.host == "fixture.invalid", url.path.hasPrefix("/pack/") else {
                requests["outside", default: 0] += 1
                throw URLError(.badURL)
            }
            let key = String(url.path.dropFirst("/pack/".count))
            requests[key, default: 0] += 1
            guard let value = files[key] else { throw URLError(.fileDoesNotExist) }
            return Data(value.utf8)
        }
    }

    private var package: [String: String] {
        [
            "manifest.json": #"{"name":"lantern","js":"build/main.js","css":"build/skin.css","custom":"only-archive"}"#,
            "build/main.js": #"import "./chunks/loader.js"; fetch(asset("manifest.json")); throw new Error("do not execute");"#,
            "build/chunks/loader.js": #"let result=fetch(s(`build/manifest.json`),{cache:"no-cache"}); fetch(asset('build/manifest.json'));"#,
            "build/manifest.json": #"""
            {"entries":{"ui":{"file":"chunks/panel.js","css":["skin.css"]}},
             "resources":{"chunks/loader.js":{"imports":["main.js"],"dynamicImports":["chunks/panel.js"]},
                          "chunks/panel.js":{"imports":["chunks/loader.js"],"css":["panel.css"]},
                          "chunks/lazy.mjs":{}},
             "pages":["pages/view.html"]}
            """#,
            "build/chunks/panel.js": #"""
            import {getContext} from "/scripts/extensions.js";
            import "./extra.js";
            const worker=new Worker(new URL(""+new URL("../assets/test.worker-123.js",import.meta.url).href,""+import.meta.url),{type:"module"});
            """#,
            "build/chunks/lazy.mjs": #"import "./panel.js";"#,
            "build/chunks/extra.js": "export const extra=1;",
            "build/assets/test.worker-123.js": #"import "./worker-base.js"; self.onmessage=e=>import(e.data);"#,
            "build/assets/worker-base.js": "export const count=1;",
            "build/skin.css": "main { color: red; }",
            "build/panel.css": "main { background: url(./color.png); }",
            "build/color.png": "synthetic image",
            "pages/view.html": #"<link rel="stylesheet" href="./view.css"><img src="./image.svg">"#,
            "pages/view.css": "footer { color: blue; }",
            "pages/image.svg": "<svg/>"
        ]
    }

    @Test func buildGraphIncludesDynamicModulesPagesAndWorkersExactlyOnce() async throws {
        let files = package
        let source = Source(files)
        let result = try await StoryTavernRemoteInstaller.prepareForOpenHost(
            from: root, including: ["build/chunks/lazy.mjs", "build/manifest.json"]
        ) { try await source.read($0) }
        let bundle = try #require(result.first?.bundle)
        let requests = await source.requests
        #expect(Set(requests.keys) == Set(files.keys) && requests.values.allSatisfy { $0 == 1 })
        #expect(Set(bundle.files.keys).union(["build/skin.css"]) == Set(files.keys))
        #expect(bundle.cssPath == "build/skin.css" && bundle.missingAssetCount == 0)
        let page = try #require(bundle.files["build/chunks/panel.js"])
        #expect(String(decoding: page, as: UTF8.self).contains("window.__stExtensionsModule"))
        let worker = "build/assets/test.worker-123.js"
        #expect(bundle.files[worker] == files[worker].map { Data($0.utf8) })
        #expect(bundle.workerPaths == [worker])
        #expect(Set(bundle.workerSources.keys) == [worker, "build/assets/worker-base.js"])
        let ref = try #require(bundle.workerImports?[worker]?.first)
        let body = try #require(bundle.workerSources[worker])
        let range = try #require(Range(NSRange(location: ref.start, length: ref.length), in: body))
        #expect(ref.path == "build/assets/worker-base.js" && body[range] == "./worker-base.js")
        let encodedBundle = try JSONEncoder().encode(bundle)
        let reopened = try JSONDecoder().decode(StoryPluginBundleStorage.Bundle.self, from: encodedBundle)
        #expect(reopened.workerImports == bundle.workerImports && reopened.workerPaths == [worker])
        let publicCopy = try #require(bundle.files["manifest.json"])
        #expect(!String(decoding: publicCopy, as: UTF8.self).contains("only-archive"))
        #expect(bundle.originalManifest == files["manifest.json"].map { Data($0.utf8) })
    }

    @Test func legacyBundleWriterAcceptsOnlyAnIndependentTemporaryDirectory() throws {
        let files = FileManager.default
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let target = directory.appendingPathComponent("data", isDirectory: true)
        let alias = directory.appendingPathComponent("forward")
        defer { try? files.removeItem(at: directory) }
        try files.createDirectory(at: target, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: alias, withDestinationURL: target)
        let bundle = StoryPluginBundleStorage.Bundle(pluginID: "synthetic", files: ["index.js": Data("void 0".utf8)])
        for forbidden in [files.temporaryDirectory, StoryPluginBundleStorage.defaultDirectory(),
                          alias, alias.appendingPathComponent("not-created")] {
            #expect(throws: StoryPluginRemoteFetchError.bundleWriteFailed) {
                _ = try StoryPluginBundleStorage.scratchDirectory(forbidden)
            }
        }
        let path = target.appendingPathComponent(StoryPluginBundleStorage.pluginDigest(for: bundle.pluginID) + ".json")
        let sentinel = directory.appendingPathComponent("untouched.json")
        try Data("unchanged".utf8).write(to: sentinel)
        try files.createSymbolicLink(at: path, withDestinationURL: sentinel)
        #expect(throws: StoryPluginRemoteFetchError.bundleWriteFailed) {
            try StoryPluginBundleStorage.publish(bundle, directory: target)
        }
        #expect(try Data(contentsOf: sentinel) == Data("unchanged".utf8))
        let available = directory.appendingPathComponent("fresh")
        try StoryPluginBundleStorage.publish(bundle, directory: available)
        #expect(StoryPluginBundleStorage.load(forPluginID: bundle.pluginID, directory: available) == bundle)
    }

    @Test func nestedWorkerAliasesAndRootAssetsSurviveArchiveRoundTrip() async throws {
        let files = [
            "manifest.json": #"{"name":"Fixture Pack","js":"dist/host/main.js","hooks":{"activate":"start"}}"#,
            "dist/host/main.js": #"""
            export {start} from "../shared/setup.js";
            new Worker("./task.js");
            fetch("./scripts/extensions/third-party/pack/pages/info.html?revision=1#bottom");
            fetch("./scripts/extensions/third-party/not-mine/private.txt");
            fetch("./scripts/extensions/third-party/pack/%2e%2e/private.txt");
            """#,
            "dist/shared/setup.js": #"""
            export function start() {
                new SharedWorker( './task.js?cache=2' );
                new Worker("./local.js#entry");
                new Worker(new URL("../assets/thread.js?cache=3",import.meta.url));
                const url=new URL("../assets/compute.js?cache=4",import.meta.url);
                const w=window.task=new Worker(url,{type:"module"});
                const shared=new URL("./helper.mjs", import.meta.url);
                new SharedWorker(shared.href);
                const unused=new URL("./ignore.js",import.meta.url);
                // new Worker(unused)
                const example="new Worker(unused)";
            }
            function unrelated() { const url=new URL("./not-used.js",import.meta.url); }
            function dynamic(url) { new Worker(url); }
            """#,
            "dist/host/task.js": "/* first */",
            "dist/shared/task.js": "/* second */",
            "dist/shared/local.js": "/* third */",
            "dist/assets/thread.js": "/* fourth */",
            "dist/assets/compute.js": "self.onmessage=()=>postMessage(5);",
            "dist/shared/helper.mjs": "self.onconnect=()=>{};",
            "pages/info.html": #"<img src="./icon.svg?v=2">"#,
            "pages/icon.svg": "<svg/>"
        ]
        let source = Source(files)
        let plan = try await StoryTavernRemoteInstaller.prepareForOpenHost(from: root) { url in
            guard url.query == nil, url.fragment == nil else { throw URLError(.badURL) }
            return try await source.read(url)
        }
        let bundle = try #require(plan.first?.bundle)
        let requests = await source.requests
        #expect(Set(requests.keys) == Set(files.keys) && requests.values.allSatisfy { $0 == 1 })
        #expect(bundle.manifest?.hooks?["activate"] == "start")
        #expect(bundle.workerAliases?["./task.js"] == ["dist/host/task.js", "dist/shared/task.js"])
        #expect(bundle.workerAliases?["./local.js"] == ["dist/shared/local.js"])
        #expect(bundle.workerAliases?.count == 2)
        #expect(bundle.workerPaths?.contains("dist/assets/thread.js") == true)
        #expect(bundle.workerPaths?.contains("dist/assets/compute.js") == true)
        #expect(bundle.workerSources["dist/assets/compute.js"] == files["dist/assets/compute.js"])
        #expect(bundle.workerPaths?.contains("dist/shared/helper.mjs") == true)
        let data = try JSONEncoder().encode(bundle)
        let restored = try JSONDecoder().decode(StoryPluginBundleStorage.Bundle.self, from: data)
        #expect(restored.workerAliases == bundle.workerAliases)
        var legacy = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy.removeValue(forKey: "workerAliases")
        let old = try JSONDecoder().decode(StoryPluginBundleStorage.Bundle.self, from: JSONSerialization.data(withJSONObject: legacy))
        #expect(old.workerAliases == nil && old.workerPaths == bundle.workerPaths)
        let url = try #require(URL(string: root))
        let links = StoryTavernBundleAssets.references(
            #"fetch("./scripts/extensions/third-party/Fixture%20Pack/pages/info.html?cache=1");"#,
            source: url.deletingLastPathComponent().appendingPathComponent("dist/main.js"),
            manifest: url, aliases: ["Fixture Pack"]
        )
        #expect(links.map(\.absoluteString) == ["https://fixture.invalid/pack/pages/info.html"])
    }

    @Test func directManifestSupportsManyOutputFilesWithoutAFileCountCutoff() async throws {
        let paths = (0..<323).map { "chunks/lazy-\($0).js" }
        let rows = Dictionary(uniqueKeysWithValues: paths.map { ($0, ["dynamicImports": [$0]]) })
        let build: [String: Any] = ["entries": ["panel": ["file": paths[0]]], "resources": rows]
        var files = Dictionary(uniqueKeysWithValues: paths.map { ("out/" + $0, "export const ok=true;") })
        files["manifest.json"] = #"{"name":"many","js":"index.js"}"#
        files["index.js"] = #"fetch(new URL('./out/manifest.json',import.meta.url));"#
        files["out/manifest.json"] = String(decoding: try JSONSerialization.data(withJSONObject: build), as: UTF8.self)
        let source = Source(files)
        let result = try await StoryTavernRemoteInstaller.prepareForOpenHost(from: root) { try await source.read($0) }
        let bundle = try #require(result.first?.bundle)
        #expect(bundle.files.count == paths.count + 2)
        let requests = await source.requests
        #expect(requests.count == files.count && requests.values.allSatisfy { $0 == 1 })
    }

    @Test func untrustedPathsNeverLeaveTheSelectedRoot() async throws {
        for path in ["../other.js", "%2e%2e/out.js", "a%2fb.js", "%252e%252e/out.js", "a\\b.js", "server/main.js",
                     "https://other.invalid/main.js", "//other.invalid/main.js", "/root.js", "tools/backend.cjs"] {
            let object: [String: Any] = ["entries": ["ui": ["file": path]], "resources": ["ok.js": [:] as [String: String]]]
            let data = try JSONSerialization.data(withJSONObject: object)
            let source = Source([
                "manifest.json": #"{"name":"bad","js":"main.js"}"#,
                "main.js": #"fetch(p("out/manifest.json"))"#,
                "out/manifest.json": String(decoding: data, as: UTF8.self)
            ])
            do {
                _ = try await StoryTavernRemoteInstaller.prepareForOpenHost(from: root) { try await source.read($0) }
                Issue.record("Accepted an unsafe build member")
            } catch StoryTavernBuildManifest.Failure.outside {}
            let requests = await source.requests
            #expect(Set(requests.keys) == ["manifest.json", "main.js", "out/manifest.json"])
        }
        let source = Source([
            "manifest.json": #"{"name":"outside","js":"main.js"}"#,
            "main.js": #"const src=new URL("../other/compute.js",import.meta.url); new Worker(src);"#
        ])
        do {
            _ = try await StoryTavernRemoteInstaller.prepareForOpenHost(from: root) { try await source.read($0) }
            Issue.record("Accepted an out-of-package worker URL")
        } catch StoryTavernBuildManifest.Failure.outside {}
        let requests = await source.requests
        #expect(Set(requests.keys) == ["manifest.json", "main.js"])
    }

    @Test func declaredModulesCannotImportFilesAboveTheRoot() async throws {
        var files = package
        files["build/chunks/panel.js"] = #"import "../../../sibling/private.js";"#
        let source = Source(files)
        do {
            _ = try await StoryTavernRemoteInstaller.prepareForOpenHost(from: root) { try await source.read($0) }
            Issue.record("Module escaped the extension")
        } catch StoryTavernBuildManifest.Failure.outside {}
        let requests = await source.requests
        #expect(requests["outside"] == nil)
    }

    @Test func unavailableRequiredBuildMemberNamesItsRelativePath() async throws {
        for path in ["build/manifest.json", "pages/view.html", "build/chunks/lazy.mjs", "build/assets/test.worker-123.js"] {
            var files = package
            files.removeValue(forKey: path)
            let source = Source(files)
            do {
                _ = try await StoryTavernRemoteInstaller.prepareForOpenHost(from: root) { try await source.read($0) }
                Issue.record("Accepted a partial build")
            } catch StoryTavernBuildManifest.Failure.missing(let actual) {
                #expect(actual == path)
            }
        }
        var invalid = package
        invalid["build/manifest.json"] = #"{"entries":{"x":{"file":"x.js"}},"resources":[]}"#
        let malformed = Source(invalid)
        do {
            _ = try await StoryTavernRemoteInstaller.prepareForOpenHost(from: root) { try await malformed.read($0) }
            Issue.record("Accepted a damaged resource map")
        } catch StoryTavernBuildManifest.Failure.invalid {}
    }

    @Test func embeddedMarkupResolvesOnlyOwnedAssetsThroughPackageMount() async throws {
        let manifest = #"{"display_name":"灯","homePage":"https://github.com/fixture/Example-Extension.git","js":"dist/main.js"}"#
        let script = #"""
        import {EventEmitter as Bus} from "/lib/eventemitter.js";
        const other = import(`../../lib/eventemitter.js?v=1`);
        import {EventEmitter as Local} from "../lib/eventemitter.js";
        // '<script src="./comment.js"></script>'
        const pattern = /<script src="pattern.js">/;
        const path = "/scripts/extensions/third-party/Example-Extension/lib/path.js";
        const escaped = "<script src=\"..\/lib\/escaped.js\"><\/script>";
        const page = `😀<script defer src="/scripts/extensions/third-party/Example-Extension/lib/ui.js?v=2#id"><\/script>
        <script src="/scripts/extensions/third-party/Example%2DExtension/lib/ui.js"></script>
        <link rel="stylesheet" href="./theme.css"><iframe src="./preview.html"></iframe>
        <img src="./absent.png"><img src="./absent.png">
        <!-- <script src="hidden.js"></script> -->
        <script src="./data.js" type="application/json"></script><script data-src="./dataset.js"></script>
        <a href="./link.js">link</a><script src="./${folder}/computed.js"></script>
        <script src="https://cdn.invalid/external.js"></script><script src="//cdn.invalid/external.js"></script>
        <script src="/scripts/extensions/third-party/Example-Extension-other/lib/ui.js"></script>
        <script src="../../outside.js"></script><script src="%2e%2e/encoded.js"></script>
        <script src="../server/skip.js"></script><script src="../server-plugins/skip.js"></script>`;
        """#
        let preview = #"<script type="module" src="./child.mjs"></script>"#
        let files = [
            "manifest.json": manifest, "dist/main.js": script, "lib/eventemitter.js": "export class EventEmitter {}",
            "dist/theme.css": "body { background: url(./paper.png) }", "dist/paper.png": "image",
            "dist/preview.html": preview, "dist/child.mjs": #"import "../lib/dependency.js";"#,
            "lib/ui.js": #"import "./dependency.js";"#, "lib/dependency.js": "throw Error('inert');",
            "lib/escaped.js": "void 0;"
        ]
        let source = Source(files)
        let prepared = try await StoryTavernRemoteInstaller.prepareForOpenHost(from: root) { url in
            guard url.query == nil, url.fragment == nil else { throw URLError(.badURL) }
            return try await source.read(url)
        }
        let result = try #require(prepared.first)
        let bundle = try #require(result.bundle)
        let mount = StoryTavernBundleMount(bundle)
        let entry = try #require(bundle.files[bundle.entryPath])
        let rendered = String(decoding: entry, as: UTF8.self)
        let uiAddress = try #require(mount.address("lib/ui.js"))
        let escapedAddress = try #require(mount.address("lib/escaped.js"))
        let iframeAddress = try #require(mount.address("dist/preview.html"))
        let url = try #require(URL(string: uiAddress + "?v=2#id"))
        #expect(mount.path(for: url) == "lib/ui.js")
        #expect(rendered.contains(uiAddress + "?v=2#id") && rendered.components(separatedBy: uiAddress).count == 3)
        #expect(rendered.contains(escapedAddress) && rendered.contains(iframeAddress))
        #expect(rendered.contains("https://cdn.invalid/external.js") && rendered.contains("Example-Extension-other/lib/ui.js"))
        #expect(rendered.contains("./absent.png") && bundle.missingAssetCount == 1)
        #expect(rendered.contains(#"from "../lib/eventemitter.js""#))
        #expect(rendered.components(separatedBy: "window.__stScriptModule").count == 3)
        let digest = StoryPluginBundleStorage.pluginDigest(for: bundle.pluginID)
        #expect(rendered.contains("Promise.resolve(window.__yjModuleFor(window.__stScriptModule,'\(digest)'))"))
        #expect(bundle.files["dist/preview.html"] == Data(preview.utf8))
        #expect(result.spec.scriptSource == script && bundle.originalManifest == Data(manifest.utf8))
        let requests = await source.requests
        #expect(Set(requests.keys) == Set(files.keys).union(["dist/absent.png"]))
        #expect(requests.values.allSatisfy { $0 == 1 })
        #expect(Set(bundle.files.keys) == Set(files.keys).subtracting(["manifest.json"]))

        let missing = Source(files)
        do {
            _ = try await StoryTavernRemoteInstaller.prepareForOpenHost(from: root) { url in
                if url.lastPathComponent == "ui.js" { throw StoryPluginRemoteFetchError.httpStatus(404, host: "fixture.invalid") }
                return try await missing.read(url)
            }
            Issue.record("Accepted a missing embedded script")
        } catch let error as StoryPluginRemoteFetchError {
            #expect(error == .unavailableModule(file: "ui.js", httpStatus: 404))
        }
        var escaping = files
        escaping["lib/ui.js"] = #"import "../../foreign/private.js";"#
        let outside = Source(escaping)
        do {
            _ = try await StoryTavernRemoteInstaller.prepareForOpenHost(from: root) { try await outside.read($0) }
            Issue.record("An embedded page imported a sibling package")
        } catch StoryTavernBuildManifest.Failure.outside {}
        let attempted = await outside.requests
        #expect(attempted["outside"] == nil)
    }

    @Test func optionalManifestsAreAssetsAndExamplesDoNotTriggerDownloads() async throws {
        let source = Source([
            "manifest.json": #"{"name":"unrelated","js":"entry.js"}"#,
            "entry.js": #"""
            // fetch(p("unused/manifest.json"))
            const example = "fetch(p('ignored/manifest.json'))";
            fetch('./icons/manifest.json');
            fetch('./missing/manifest.json');
            fetch('./missing/manifest.json');
            """#,
            "icons/manifest.json": #"{"icons":[]}"#
        ])
        let result = try await StoryTavernRemoteInstaller.prepareForOpenHost(from: root) { try await source.read($0) }
        let bundle = try #require(result.first?.bundle)
        #expect(bundle.missingAssetCount == 1 && bundle.files["icons/manifest.json"] != nil)
        let requests = await source.requests
        #expect(requests.count == 4 && requests["missing/manifest.json"] == 1)
    }

    @Test func cancellationAndCumulativeBudgetAreHonoredDuringBuildAcquisition() async throws {
        let manifest = try #require(URL(string: root))
        let script = manifest.deletingLastPathComponent().appendingPathComponent("entry.js")
        let json = Data(#"{"entries":{},"resources":{"a.js":{},"b.js":{}}}"#.utf8)
        let trigger = #"fetch(p("out/manifest.json"))"#
        var limited = StoryTavernBuildManifest(manifest: manifest)
        do {
            _ = try await limited.additions(in: trigger, source: script, files: [:], cssPath: nil,
                                            usedBytes: StoryPluginBundleStorage.maxBundleBytes - json.count - 5) {
                $0.pathExtension == "json" ? json : Data("123".utf8)
            }
            Issue.record("Accepted two entries over the remaining budget")
        } catch let error as URLError {
            #expect(error.code == .dataLengthExceedsMaximum)
        }
        var interrupted = StoryTavernBuildManifest(manifest: manifest)
        do {
            _ = try await interrupted.additions(in: trigger, source: script, files: [:], cssPath: nil, usedBytes: 0) {
                if $0.pathExtension == "json" { return json }
                throw CancellationError()
            }
            Issue.record("Transport cancellation was ignored")
        } catch is CancellationError {}
    }

    private func writeZip(_ files: [String: String], to file: URL) throws {
        let archive = try Archive(url: file, accessMode: .create)
        for (path, content) in files {
            let data = Data(content.utf8)
            try archive.addEntry(with: "demo/" + path, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .deflate) {
                offset, size in
                let start = Int(offset)
                return data.subdata(in: start..<(start + size))
            }
        }
    }

    @Test func floorDependenciesInstallFromRepositoryAndZipWithoutReplacingOnEscape() async throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let archive = work.appendingPathComponent("fixture.zip")
        let page = "build/chunks/panel.js"
        var source = package
        source[page] = #"""
        import{appendFileContent as add}from"../../../../../chats.js";
        import{setFloatingPrompt as note}from"../../../../../authors-note.js";
        import{local}from"../chats.js";
        export async function preview(row) {note();return add(row,local);}
        """#
        source["build/chats.js"] = "export const local='owned';"
        let files = source
        let sha = String(repeating: "cb", count: 20)
        let base = "https://raw.githubusercontent.com/example/Firefly/\(sha)/"
        let plans = try await StoryTavernRemoteInstaller.prepareForURLInstallation(from: "https://github.com/example/Firefly") { url in
            if url.absoluteString == "https://api.github.com/repos/example/Firefly/commits?per_page=1" {
                return Data("[{\"sha\":\"\(sha)\"}]".utf8)
            }
            guard url.absoluteString.hasPrefix(base), let contents = files[String(url.absoluteString.dropFirst(base.count))]
            else { throw URLError(.badURL) }
            return Data(contents.utf8)
        }
        let plan = try #require(plans.first)
        let remote = try #require(plan.bundle)
        try writeZip(files, to: archive)
        let zip = try await StoryTavernLocalPackage.inspect(archive)
        let preview = try await zip.prepare(manifest: "demo/manifest.json")
        let local = try #require(preview.result.bundle)
        for bundle in [remote, local] {
            let bytes = try #require(bundle.files[page])
            let projected = String(decoding: bytes, as: UTF8.self)
            #expect(projected.contains("window.__stChatsModule") && projected.contains("window.__stAuthorsNoteModule"))
            #expect(bundle.files["build/chats.js"] == Data("export const local='owned';".utf8))
            #expect(!projected.contains("../../../../../chats.js"))
        }
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let installed = try StoryDeclarativePluginStorage.install(plan.spec, bundle: remote, version: plan.version,
            defaults: defaults, directory: work, bundleDirectory: work)
        #expect(!installed.enabled)
        source[page] = #"import "../../../other/chats.js?token=private";"#
        let attempt = Source(source)
        do {
            _ = try await StoryTavernRemoteInstaller.prepareForURLInstallation(from: root) { try await attempt.read($0) }
            Issue.record("A foreign module was treated as a host dependency")
        } catch StoryTavernBuildManifest.Failure.outside {
            let detail = StoryTavernBuildManifest.Failure.outside.localizedDescription
            #expect(!detail.contains("private") && detail.contains("未替换"))
        }
        let requests = await attempt.requests
        #expect(requests["outside"] == nil)
        let damaged = work.appendingPathComponent("update.zip")
        try writeZip(source, to: damaged)
        let bad = try await StoryTavernLocalPackage.inspect(damaged)
        do {
            _ = try await bad.prepare(manifest: "demo/manifest.json")
            Issue.record("An out-of-package reference was accepted")
        } catch StoryTavernPackageError.outside {}
        #expect(StoryPluginBundleStorage.load(forPluginID: installed.id, directory: work) == remote)
    }

    @Test func unavailableHostDiagnosticNamesOnlyAnUnambiguousPublicDependency() async throws {
        let work = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let file = work.appendingPathComponent("host.zip")
        var files = package
        files["build/chunks/panel.js"] = #"import { read } from "../../../../../scrapers.js?sig=PRIVATE";"#
        let remote = Source(files)
        try writeZip(files, to: file)
        let local = try await StoryTavernLocalPackage.inspect(file)
        for useZip in [false, true] {
            do {
                if useZip { _ = try await local.prepare(manifest: "demo/manifest.json") }
                else { _ = try await StoryTavernRemoteInstaller.prepareForURLInstallation(from: root) { try await remote.read($0) } }
                Issue.record("An unavailable host module was treated as a local dependency")
            } catch StoryTavernBuildManifest.Failure.unavailableHost(let name) {
                #expect(name == "scrapers.js")
                let message = StoryTavernBuildManifest.Failure.unavailableHost(name).localizedDescription
                #expect(message.contains("scrapers.js") && !message.contains("PRIVATE") && !message.contains("../"))
            }
        }
        let requests = await remote.requests
        #expect(requests["outside"] == nil)
        for path in ["../../../foreign/scrapers.js", "../../../../../PRIVATE.js", "../../../scrapers.js"] {
            files["build/chunks/panel.js"] = "import '\(path)?sig=PRIVATE';"
            let invalid = Source(files)
            do {
                _ = try await StoryTavernRemoteInstaller.prepareForURLInstallation(from: root) { try await invalid.read($0) }
                Issue.record("An ambiguous import escaped the extension")
            } catch StoryTavernBuildManifest.Failure.outside {}
        }
    }

    @Test func archivedBuildUsesTheSameGraphAndLeavesUnreferencedFilesOut() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".zip")
        defer { try? FileManager.default.removeItem(at: file) }
        var files = package
        files["server/private.cjs"] = "not a client asset"
        try writeZip(files, to: file)
        let archive = try await StoryTavernLocalPackage.inspect(file)
        #expect(archive.manifests == ["demo/manifest.json"])
        let plan = try await archive.prepare(manifest: "demo/manifest.json", adding: ["build/chunks/lazy.mjs"])
        #expect(Set(plan.included) == Set(package.keys))
        #expect(plan.result.bundle?.missingAssetCount == 0)
        #expect(!plan.included.contains("server/private.cjs"))
    }
}
