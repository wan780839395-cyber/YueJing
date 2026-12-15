import Foundation
import Testing
@testable import ReaderDomain

struct StoryTavernLiveImportTests {
    @Test func pageStateAliasesStayInTheirOwnScopesForInlineAndPackageImports() throws {
        let text = #"""
        import{this_chid as i,name2 as who,characters as rows,setCharacterId}from"../../../../../../script.js";
        import{selected_group,is_group_generating as active}from"../../../../../group-chats.js";
        function inspect(who){return {who,active:'active',i:'this_chid'}}
        const capture=()=>[i,who,active,rows,selected_group];
        """#
        let source = try #require(URL(string: "https://example.invalid/repo/dist/host/entry.js"))
        let installer = StoryTavernRemoteInstaller.self
        let projected = installer.rewriteHostImports(in: text, source: source, root: "/repo")
        let inline = installer.rewriteHostImports(in: text)
        // Standalone extensions run with real window identity. Only the
        // generated imports should use their per-invocation arguments.
        let bound = installer.rewriteScriptImports(in: text + #"""
        import {eventSource as bus} from "/script.js";
        const dynamic=await import('/scripts/events.js');
        const path='/scripts/events.js', byName=await import(path);
        const shared=window.eventSource;
        """#)
        #expect(bound.contains("const {eventSource: bus} = __stScriptModule;"))
        #expect(bound.contains("let who = __stScriptModule.name2; __yjWatchHostValue?.('name2',()=>{who = __stScriptModule.name2;});"))
        #expect(bound.contains("const dynamic=await Promise.resolve(__stScriptModule);"))
        #expect(bound.contains("byName=await __yjImportHost(path);"))
        #expect(bound.contains("const shared=window.eventSource;"))
        for result in [projected, inline] {
            #expect(result.contains("const {characters: rows,setCharacterId} = window.__stScriptModule;"))
            #expect(result.contains("const {selected_group} = window.__stGroupModule;"))
            #expect(result.contains("let i = window.__stScriptModule.this_chid;"))
            #expect(result.contains("window.__yjWatchHostValue?.('name2',()=>{who = window.__stScriptModule.name2;});"))
            #expect(result.contains("window.__yjWatchHostValue?.('is_group_generating',()=>{active = window.__stGroupModule.is_group_generating;});"))
            #expect(result.contains("function inspect(who){return {who,active:'active',i:'this_chid'}}"))
            #expect(result.contains("const capture=()=>[i,who,active,rows,selected_group];"))
        }
    }

    @Test func statusBindingsPreserveFalsyValuesAndLeaveSiblingAndNamespaceImportsAlone() throws {
        let source = try #require(URL(string: "https://example.invalid/repo/dist/entry.js"))
        let text = #"""
        import{online_status as state,streamingProcessor,is_send_press,isChatSaving as saving}from"/script.js";
        import * as group from "/scripts/group-chats.js";
        import {this_chid} from "../script.js";
        import {is_group_generating} from "/scripts/utils.js";
        const sample='import {name2} from "/script.js"';
        """#
        let result = StoryTavernRemoteInstaller.rewriteHostImports(in: text, source: source, root: "/repo")
        for (key, alias) in [("online_status", "state"), ("streamingProcessor", "streamingProcessor"),
                             ("is_send_press", "is_send_press"), ("isChatSaving", "saving")] {
            #expect(result.contains("let \(alias) = window.__stScriptModule.\(key);"))
            #expect(result.contains("window.__yjWatchHostValue?.('\(key)',()=>{\(alias) = window.__stScriptModule.\(key);});"))
        }
        #expect(result.contains("const group = window.__stGroupModule;"))
        #expect(result.contains(#"import {this_chid} from "../script.js";"#))
        #expect(result.contains("const {is_group_generating} = window.__stUtilsModule;"))
        #expect(result.contains(#"const sample='import {name2} from "/script.js"';"#))
    }

    @Test func sharedBrowserModulesResolveByPathWithoutReplacingLocalLookalikes() throws {
        let page = try #require(URL(string: "https://example.invalid/repo/dist/main.js"))
        let source = #"""
        import {MessageFormatter} from "/scripts/message-formatter.js";
        import {loader} from "/scripts/action-loader.js";
        import {showLoader} from "/scripts/loader.js";
        import {SimpleMutex} from "/scripts/util/SimpleMutex.js";
        import {ownTool} from "./loader.js";
        import {other} from "../lib/SimpleMutex.js";
        """#
        let projected = StoryTavernRemoteInstaller.rewriteHostImports(in: source, source: page, root: "/repo")
        for (name, provider) in [("MessageFormatter", "Formatter"), ("loader", "ActionLoader"),
                                 ("showLoader", "Loader"), ("SimpleMutex", "Mutex")] {
            #expect(projected.contains("const {\(name)} = window.__st\(provider)Module;"))
        }
        #expect(projected.contains(#"import {ownTool} from "./loader.js";"#))
        #expect(projected.contains(#"import {other} from "../lib/SimpleMutex.js";"#))
        #expect(StoryTavernLibrary.bundled.contains("lodash"))
        #expect(StoryTavernLibrary.bundled.contains("jQuery"))
        #expect(!StoryTavernLibrary.bundled.contains("Vue"))
        #expect(StoryTavernLibrary.providesInHost("lodash / _"))
        #expect(StoryTavernLibrary.providesInHost("hljs"))
        #expect(StoryTavernLibrary.providesInHost("YAML"))
        #expect(!StoryTavernLibrary.providesInHost("jsyaml"))
        #expect(!StoryTavernLibrary.providesInHost("Vue"))
    }

    @Test func embeddedDistributionsKeepPinnedOrIntegrityCheckedReferencesIntact() throws {
        let manifest = try #require(URL(string: "https://example.invalid/manifest.json"))
        let origin = try #require(URL(string: "https://example.invalid/dist/panel.html"))
        let html = #"""
        <script src="https://testingcf.jsdelivr.net/npm/vue/dist/vue.runtime.global.prod.min.js"></script>
        <link rel="stylesheet" href="https://cdn.jsdelivr.net/npm/@fortawesome/fontawesome-free/css/all.min.css">
        <script src="https://cdn.jsdelivr.net/npm/jquery@3.7.0/dist/jquery.min.js"></script>
        <script src="https://testingcf.jsdelivr.net/gh/N0VI028/JS-Slash-Runner/src/iframe/node_modules/log.js"></script>
        <script src="https://cdn.jsdelivr.net/npm/jquery/dist/jquery.min.js" integrity="sha384-sample"></script>
        <script type="module" src="https://cdn.jsdelivr.net/npm/jquery/dist/jquery.min.js"></script>
        <script src="https://cdn.jsdelivr.net/npm/jquery/dist/jquery.min.js?version=pinned"></script>
        <script src="https://example.invalid/npm/jquery/dist/jquery.min.js"></script>
        <script src="../../outside.js"></script>
        <script src="../%2e%2e/escaped.js"></script>
        <script src="../assets/local.js"></script>
        """#
        let links = StoryTavernBundleAssets.pageLinks(html, source: origin, manifest: manifest, aliases: [])
        #expect(links.compactMap { StoryTavernFrameLibrary.name(for: $0.target) } == ["vue.js", "fontawesome.css", "frame-console.js"])
        let dynamic = StoryTavernFrameLibrary.scriptAddresses
        let reference = "https://testingcf.jsdelivr.net/npm/vue/dist/vue.runtime.global.prod.min.js"
        #expect(dynamic[reference] == "yuejing-st://builtin/v1/vue.js")
        #expect(dynamic[reference + "?version=2"] == nil)
        #expect(dynamic["https://cdn.jsdelivr.net/npm/jquery@3.7.0/dist/jquery.min.js"] == nil)
        #expect(links.filter { $0.target.scheme == "https" }.map { $0.target.path } == ["/assets/local.js"])
        #expect(!links.contains { $0.target.host == "cdn.jsdelivr.net" })
        let entry = try #require(URL(string: "https://example.invalid/dist/entry.js"))
        let script = #"""
        if (ok) /['<script src="ghost.js">']/.test(s); const page = '<script src="./real.js"></script>';
        """#
        let embedded = StoryTavernBundleAssets.pageLinks(script, source: entry, manifest: manifest, aliases: [])
        #expect(embedded.map { $0.target.path } == ["/dist/real.js"])
        for bad in ["yuejing-st://builtin/v1/other.js", "yuejing-st://builtin/v1/vue.js?x",
                    "yuejing-st://other/v1/vue.js", "yuejing-st://builtin/untrusted/vue.js"] {
            let url = try #require(URL(string: bad))
            #expect(StoryTavernFrameLibrary.name(for: url) == nil)
        }
    }

    private actor MockFiles {
        private let files: [String: String]
        private(set) var requests: [String] = []

        init(_ files: [String: String]) { self.files = files }

        func fetch(_ url: URL) throws -> Data {
            requests.append(url.absoluteString)
            guard let text = files[url.absoluteString] else {
                throw StoryPluginRemoteFetchError.httpStatus(404, host: url.host ?? "")
            }
            return Data(text.utf8)
        }
    }

    @Test func helperURLInstallPinsHostModulesAndSharesTranslations() async throws {
        // Synthetic module graph with the same import shapes as Helper 4.13.0.
        let routes: [(String, String)] = [
            ("scripts/utils.js", "Utils"), ("script.js", "Script"), ("scripts/world-info.js", "WorldInfo"),
            ("scripts/extensions/regex/engine.js", "Regex"), ("scripts/preset-manager.js", "Preset"),
            ("scripts/extensions.js", "Extensions"), ("scripts/openai.js", "OpenAI"),
            ("scripts/power-user.js", "PowerUser"), ("scripts/macros.js", "Macros"),
            ("scripts/RossAscends-mods.js", "Time"), ("scripts/user.js", "User"),
            ("scripts/authors-note.js", "AuthorsNote"), ("scripts/PromptManager.js", "Prompt"),
            ("scripts/reasoning.js", "Reasoning"), ("scripts/sse-stream.js", "SSE"),
            ("scripts/personas.js", "Persona"), ("scripts/slash-commands.js", "Slash"),
            ("scripts/slash-commands/SlashCommand.js", "Slash"),
            ("scripts/slash-commands/SlashCommandArgument.js", "Slash"),
            ("scripts/slash-commands/SlashCommandCommonEnumsProvider.js", "Slash"),
            ("scripts/slash-commands/SlashCommandEnumValue.js", "Slash"),
            ("scripts/slash-commands/SlashCommandParser.js", "Slash"),
            ("scripts/popup.js", "Popup"), ("scripts/tokenizers.js", "Tokenizers")
        ]
        let lazyRoutes: [(String, String)] = [
            ("script.js", "Script"), ("scripts/openai.js", "OpenAI"), ("scripts/openai.js", "OpenAI"),
            ("scripts/power-user.js", "PowerUser"), ("script.js", "Script"), ("scripts/group-chats.js", "Group"),
            ("scripts/openai.js", "OpenAI"), ("scripts/macros/engine/MacroRegistry.js", "Macros"),
            ("scripts/templates.js", "Templates")
        ]
        let imports = routes.enumerated().map { i, route in
            "import*as host\(i) from\"../../../../../\(route.0)\";"
        }.joined()
        let lazyImports = lazyRoutes.enumerated().map { i, route in
            "const lazy\(i)=()=>import(`../../../../../\(route.0)`);"
        }.joined()
        let editor = #"import{edit}from"../lib/jsoneditor.js";"#
        let entry = imports + #"import{t as tr,getCurrentLocale}from"../../../../../scripts/i18n.js";"# + editor + lazyImports
            + "const later = () => { _.debounce(fn, 20); Popper.createPopper(el, target); hljs.highlightElement(el); };"
        let manifest = #"""
        {"display_name":"Helper fixture","js":"dist/index.js","css":"dist/index.css","version":"4.13.0",
         "i18n":{"en":"i18n/en.json","en_US":"./i18n/en.json?v=5","en-gb":"i18n/en.json#top",
                 "en-au":"i18n/en.json","en-ca":"i18n/en.json","escape":"%2e%2e/other.json",
                 "external":"https://example.invalid/other.json","backend":"server/private.json"}}
        """#
        let translation = #"{"测试":"Fixture"}"#
        let sha = String(repeating: "9a", count: 20)
        let base = "https://raw.githubusercontent.com/example/Helper/\(sha)/"
        let files = [
            "https://api.github.com/repos/example/Helper/commits?per_page=1": "[{\"sha\":\"\(sha)\"}]",
            base + "manifest.json": manifest, base + "dist/index.js": entry, base + "dist/index.css": "body{}",
            base + "lib/jsoneditor.js": "export const edit=()=>0;", base + "i18n/en.json": translation
        ]
        let mock = MockFiles(files)
        let results = try await StoryTavernRemoteInstaller.prepareForURLInstallation(from: "https://github.com/example/Helper.git") {
            try await mock.fetch($0)
        }
        let requests = await mock.requests
        #expect(requests.sorted() == files.keys.sorted())
        let item = try #require(results.first)
        #expect(item.sourceURL == base + "manifest.json" && item.version == "4.13.0")
        #expect(item.referencedLibraries == ["lodash", "hljs", "Popper"])
        let examples = #"const example = "_.debounce(fn,10)"; api.hljs.highlightElement(el); /* Popper.createPopper(a,b) */"#
        #expect(StoryTavernLibrary.referencedNames(in: examples).isEmpty)
        let bundle = try #require(item.bundle)
        #expect(bundle.entryPath == "dist/index.js" && bundle.cssPath == "dist/index.css")
        #expect(bundle.files["i18n/en.json"] == Data(translation.utf8) && bundle.missingAssetCount == 0)
        #expect(bundle.files["lib/jsoneditor.js"] == Data("export const edit=()=>0;".utf8))
        let locales = try #require(bundle.manifest?.locales)
        #expect(locales.keys.sorted() == ["en", "en-au", "en-ca", "en-gb", "en-us"])
        #expect(Set(locales.values) == ["i18n/en.json"])
        let script = try #require(bundle.files[bundle.entryPath])
        let text = String(decoding: script, as: UTF8.self)
        #expect(text.contains(editor) && text.contains("const {t: tr,getCurrentLocale} = window.__stI18nModule;"))
        let digest = StoryPluginBundleStorage.pluginDigest(for: bundle.pluginID)
        func host(_ module: String) -> String {
            let shared = "window.__st\(module)Module"
            return ["Script", "Extensions"].contains(module) ? "window.__yjModuleFor(\(shared),'\(digest)')" : shared
        }
        for (i, route) in routes.enumerated() {
            #expect(text.contains("const host\(i) = \(host(route.1));"))
        }
        for (i, route) in lazyRoutes.enumerated() {
            #expect(text.contains("const lazy\(i)=()=>Promise.resolve(\(host(route.1)));"))
        }
        #expect(!text.contains("../../../../../"))
    }

    @Test func helperURLInstallKeepsLocalNamesAndNestedTemplateImports() async throws {
        let examples = #"""
        // import("./comment.js")
        /* import("../../../scripts/utils.js") */
        const sample = 'import("./quoted.js")';
        const pattern = /[import("./regex.js")]/;
        const quotes = /['"`]/, url = "https://example.invalid/🐉";
        const text = `literal import("./template.js")`;
        const variable = name => import(`./${name}.js`);
        receiver. import(`./property.js`);
        """#
        let controls = #"""
        if /* head */ (ok && ready(fn())) /[import("./fake.js")]/.test(s); import("./ok.js");
        while ((ok)) /"/.test(s); import("./loop.js");
        if (ok) { let x = {}; } /"/.test(s); import("./block.js");
        async function demo() { for await (const item of items) /"/.test(item); import("./async.js"); }
        const x = receiver.if(ok) / (await import("./method.js")).n / 2;
        const y = (fn()) / (await import("./expr.js")).n / 2;
        const of = 1; of / (await import("./operand.js")).n / 2;
        const t = [... /"/.exec(s)]; import("./spread.js");
        for (const row of /[import("../../../scripts/utils.js")]/.exec(s)) break;
        try {} catch {} /"/.test(s); import("./catch.js");
        const method = receiver?.while /* call */ (ok) / (await import("./optional.js")).n / 2;
        const value = receiver.return / (await import("./member.js")).n / 2;
        const ratio = { n: 2 } / (await import("./object.js")).n / 2;
        """#
        let script = examples + "\n" + controls + "\n" + #"""
        const nested = `outer ${`inner ${import(`../../../scripts/templates.js`)}`}`;
        import{chat}from"../../../script.js";
        import{local}from"../script.js";
        const later = import(`../scripts/utils.js`);
        """#
        let base = "https://example.invalid/fixture/"
        var files = [
            base + "manifest.json": #"{"name":"Local","js":"dist/index.js"}"#,
            base + "dist/index.js": script, base + "script.js": "export const local = 0;",
            base + "scripts/utils.js": "throw Error('inert');"
        ]
        let imports = ["ok", "loop", "block", "async", "method", "expr", "operand", "spread",
                       "catch", "optional", "member", "object"]
        for name in imports { files[base + "dist/" + name + ".js"] = "export const n = 2;" }
        let mock = MockFiles(files)
        let results = try await StoryTavernRemoteInstaller.prepareForURLInstallation(from: base + "manifest.json") {
            try await mock.fetch($0)
        }
        let requests = await mock.requests
        #expect(requests.sorted() == files.keys.sorted())
        let bundle = try #require(results.first?.bundle)
        let data = try #require(bundle.files[bundle.entryPath])
        let projected = String(decoding: data, as: UTF8.self)
        #expect(projected.hasPrefix(examples))
        #expect(projected.contains(controls))
        for name in imports {
            let path = "dist/" + name + ".js"
            #expect(bundle.files[path] == Data("export const n = 2;".utf8))
        }
        #expect(projected.contains("`inner ${Promise.resolve(window.__stTemplatesModule)}`"))
        #expect(projected.contains("const {chat} = window.__stScriptModule;"))
        #expect(projected.contains(#"import{local}from"../script.js";"#))
        #expect(projected.contains("const later = import(`../scripts/utils.js`);"))
        #expect(bundle.files["scripts/utils.js"] == Data("throw Error('inert');".utf8))
    }

    @Test func helperURLInstallReportsMissingModuleWithoutReplacingLocalVersion() async throws {
        let base = "https://example.invalid/private/"
        let manifest = base + "manifest.json"
        let required = base + "dist/required.js?trace=internal"
        let files = [
            manifest: #"{"name":"Reinstall","version":"1","js":"dist/index.js"}"#,
            base + "dist/index.js": "export const load=()=>import(`./required.js?trace=internal`);",
            required: "export const version = 1;"
        ]
        let first = MockFiles(files)
        let results = try await StoryTavernRemoteInstaller.prepareForURLInstallation(from: manifest) {
            try await first.fetch($0)
        }
        let previous = try #require(results.first)
        let bundle = try #require(previous.bundle)
        #expect(bundle.files["dist/required.js"] == Data("export const version = 1;".utf8))

        typealias Storage = StoryDeclarativePluginStorage
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        let saved = try Storage.install(previous.spec, bundle: bundle, version: previous.version,
                                        defaults: defaults, directory: root, bundleDirectory: root)
        _ = try Storage.change(saved, enabled: true, defaults: defaults, directory: root, bundleDirectory: root)
        var updated = files
        updated[manifest] = #"{"name":"Reinstall","version":"2","js":"dist/index.js"}"#
        updated.removeValue(forKey: required)
        let broken = MockFiles(updated)
        do {
            let candidates = try await StoryTavernRemoteInstaller.prepareForURLInstallation(from: manifest) {
                try await broken.fetch($0)
            }
            let item = try #require(candidates.first)
            _ = try Storage.install(item.spec, bundle: item.bundle, version: item.version,
                                    defaults: defaults, directory: root, bundleDirectory: root)
            Issue.record("A missing lazy module must prevent publication")
        } catch let error as StoryPluginRemoteFetchError {
            #expect(error == .unavailableModule(file: "required.js", httpStatus: 404))
            let message = try #require(error.errorDescription)
            #expect(message.contains("required.js") && message.contains("404"))
            #expect(!message.contains("private") && !message.contains("example.invalid") && !message.contains("internal"))
        }
        let requested = await broken.requests
        #expect(requested.last == required)
        for code in [URLError.Code.timedOut, .networkConnectionLost, .notConnectedToInternet] {
            do {
                _ = try await StoryTavernRemoteInstaller.prepareForURLInstallation(from: manifest) { url in
                    if url.absoluteString == required { throw URLError(code) }
                    return try await broken.fetch(url)
                }
                Issue.record("A transport failure must not be hidden")
            } catch let failure as URLError {
                #expect(failure.code == code)
            }
        }
        do {
            _ = try await StoryTavernRemoteInstaller.prepareForURLInstallation(from: manifest) { url in
                if url.absoluteString == required { return Data("<!doctype html><html>Sign in</html>".utf8) }
                return try await broken.fetch(url)
            }
            Issue.record("An HTML error page cannot be installed as a module")
        } catch let failure as StoryPluginRemoteFetchError {
            #expect(failure == .invalidModule(file: "required.js"))
        }
        let active = try #require(Storage.loadAll(defaults: defaults, directory: root).first)
        #expect(active.id == saved.id && active.enabled && active.scriptSource == previous.spec.scriptSource)
        #expect(StoryPluginBundleStorage.load(forPluginID: saved.id, directory: root) == bundle)
        #expect(!Storage.hasRollback(forPluginID: saved.id, directory: root))
    }
}
