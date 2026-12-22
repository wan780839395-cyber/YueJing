import Foundation
import Testing
@testable import ReaderDomain

struct StoryTavernBundleMountTests {
    private typealias Loader = StoryTavernRemoteInstaller
    private typealias Bundle = StoryPluginBundleStorage.Bundle

    @Test func extensionURLHasTavernDirectoryAndRoundTripsAuthoredComponents() throws {
        var bundle = Bundle(pluginID: "one")
        bundle.extensionFolder = "短篇 #1"
        bundle.manifestRoot = ""
        let mount = StoryTavernBundleMount(bundle)
        let path = "dist/界面/风 景#1.css"
        let entry = try #require(mount.address(path))
        #expect(entry.contains("/scripts/extensions/third-party/"))
        #expect(entry.contains("%20%231/") && !entry.contains("#"))
        let url = try #require(URL(string: entry + "?build=42#frame"))
        #expect(mount.path(for: url) == path)
        let script = try #require(mount.address("dist/host/plugin.js"))
        let parent = try #require(URL(string: script))
        let manifest = try #require(URL(string: "../../manifest.json", relativeTo: parent))
        #expect(mount.path(for: manifest.absoluteURL.standardized) == "manifest.json")
    }

    @Test func duplicateFolderNamesDoNotShareResourcesAndTraversalCannotBeMounted() throws {
        var first = Bundle(pluginID: "one"), second = Bundle(pluginID: "two")
        first.extensionFolder = "Light"
        second.extensionFolder = "Light"
        let a = StoryTavernBundleMount(first), b = StoryTavernBundleMount(second)
        let url = try #require(URL(string: a.root + "common.js"))
        #expect(a.path(for: url) == "common.js" && b.path(for: url) == nil)
        for path in ["", "x//foo", "../other.js", "x/./other", "x\\file.js", "/absolute", "x/\0"] {
            #expect(a.address(path) == nil)
        }
        for path in ["%2e%2e/other.js", "x%2Ffile", "x%5Cfile", "%00", "x//file"] {
            let invalid = try #require(URL(string: a.root + path))
            #expect(a.path(for: invalid) == nil)
        }
        first.manifestRoot = "dist/one"
        let nested = StoryTavernBundleMount(first)
        #expect(!nested.root.contains("third-party"))
        let local = try #require(URL(string: nested.root + "shared/a.js"))
        #expect(nested.path(for: local) == "shared/a.js")
    }

    @Test func minifiedHostImportsAreRewrittenOnlyOutsideTheInstalledFolder() throws {
        let source = try #require(URL(string: "https://example.invalid/repo/dist/host/plugin.js"))
        let script = #"""
        import{getUserAvatar as view}from"../../../../../user.js";
        import*as context from"../../../../../st-context.js";
        import api,{getContext as ctx}from"/scripts/st-context.js";
        import {local} from "../user.js"; import "./script.js";
        import * as peer from "/scripts/extensions/third-party/Other/script.js";
        const future=import("/scripts/world-info.js?v=42");
        const sample='import {p} from "/scripts/variables.js"';
        // export {a} from "/scripts/tags.js"
        """#
        let result = Loader.rewriteHostImports(in: script, source: source, root: "/repo")
        #expect(result.contains("const {getUserAvatar: view} = window.__stUserModule;"))
        #expect(result.contains("const context = window.__stContextModule;"))
        #expect(result.contains("const api = window.__stContextModule.default ?? window.__stContextModule;"))
        #expect(result.contains("const {getContext: ctx} = window.__stContextModule;"))
        #expect(result.contains(#"import {local} from "../user.js"; import "./script.js";"#))
        #expect(result.contains(#"from "/scripts/extensions/third-party/Other/script.js""#))
        #expect(result.contains("const future=Promise.resolve(window.__stWorldInfoModule)"))
        #expect(result.contains(#"const sample='import {p} from "/scripts/variables.js"';"#))
        #expect(result.contains(#"// export {a} from "/scripts/tags.js""#))
    }

    @Test func namedAndNamespaceReexportsPreserveTheirExternalNames() {
        let script = #"""
        export{eventSource as bus,event_types}from"/script.js";
        export * as macros from "/scripts/macros/macro-system.js";
        export * from "./child.js";
        """#
        let output = Loader.rewriteHostImports(in: script)
        #expect(!output.contains("__yjModuleFor") && !output.contains("import.meta"))
        #expect(output.contains("window.__stScriptModule.eventSource;") && output.contains(" as bus };"))
        #expect(output.contains("window.__stScriptModule.event_types;") && output.contains(" as event_types };"))
        #expect(output.contains("window.__stMacrosModule;") && output.contains(" as macros };"))
        #expect(output.contains(#"export * from "./child.js";"#))
    }

    @Test func rootInstallPinsDefaultBranchAndOnlyInstallsAuthoredBrowserBehavior() async throws {
        let sha = String(repeating: "ab", count: 20)
        let repo = "https://github.com/example/LittleWhiteBox.git"
        let base = "https://raw.githubusercontent.com/example/LittleWhiteBox/\(sha)/"
        let items = try await Loader.prepareForURLInstallation(from: repo) { url in
            switch url.absoluteString {
            case "https://api.github.com/repos/example/LittleWhiteBox/commits?per_page=1":
                return Data("[{\"sha\":\"\(sha)\"}]".utf8)
            case base + "manifest.json":
                return Data(#"{"name":"demo","js":"dist/host/plugin.js","css":"style.css"}"#.utf8)
            case base + "dist/host/plugin.js":
                return Data(#"import{part}from"../part.js";import{eventSource}from"/script.js";"#.utf8)
            case base + "dist/part.js": return Data("export const part=1;".utf8)
            case base + "style.css": return Data("body{}".utf8)
            default: throw URLError(.badURL)
            }
        }
        let item = try #require(items.first)
        #expect(item.spec.rules.isEmpty && item.spec.tools.isEmpty && item.matchedBuiltinSuite == nil)
        #expect(item.sourceURL == base + "manifest.json" && item.repositoryReceipt?.contains(String(sha.prefix(12))) == true)
        let bundle = try #require(item.bundle)
        #expect(bundle.files["dist/part.js"] != nil && bundle.cssPath == "style.css")
        #expect(bundle.extensionFolder == "LittleWhiteBox")
        let data = try #require(bundle.files["dist/host/plugin.js"])
        #expect(String(decoding: data, as: UTF8.self).contains("window.__stScriptModule"))
    }

    @Test func explicitTreeSubfolderKeepsItsRootAndCommitURLsSkipTheAPI() async throws {
        let sha = String(repeating: "bc", count: 20)
        let base = "https://github.com/example/demo/tree/"
        let branch = try await Loader.repositorySource(base + "preview/client", fetch: { url in
            guard url.absoluteString == "https://api.github.com/repos/example/demo/commits?per_page=1&sha=preview" else {
                throw URLError(.badURL)
            }
            return Data("[{\"sha\":\"\(sha)\"}]".utf8)
        })
        #expect(branch == "https://raw.githubusercontent.com/example/demo/\(sha)/client/manifest.json")
        for input in [base + sha, "https://example.invalid/file.js?tag=test", branch] {
            let result = try await Loader.repositorySource(input) { _ in
                Issue.record("Explicit commits and raw addresses must skip the commits API")
                throw URLError(.badURL)
            }
            #expect(result == input)
        }
    }

    @Test func rateLimitOrMalformedCommitAllowsRawImportButCancellationStops() async throws {
        let url = "https://github.com/example/demo"
        let fallback = try await Loader.repositorySource(url) { _ in
            throw StoryPluginRemoteFetchError.httpStatus(429, host: "api.github.com")
        }
        let malformed = try await Loader.repositorySource(url) { _ in Data(#"[{"sha":"../wrong"}]"#.utf8) }
        #expect(fallback == url && malformed == url)
        await #expect(throws: CancellationError.self) {
            try await Loader.repositorySource(url) { _ in throw CancellationError() }
        }
    }
}
