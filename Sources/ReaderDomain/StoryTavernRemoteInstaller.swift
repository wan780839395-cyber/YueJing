import Foundation

public struct StoryTavernRemoteInstallResult: Sendable {
    public let spec: StoryDeclarativePluginSpec
    /// The resolved URL of the spec, manifest or standalone script (not a manifest's JS entry).
    public let sourceURL: String
    public let version: String?
    public let unmappedFeatures: [String]
    public let isManifestPlugin: Bool
    public let matchedBuiltinSuite: String?
    public internal(set) var format: StoryTavernPluginFormat = .declarativeSpec
    public internal(set) var scriptButtons: [String] = []
    public internal(set) var info: String? = nil
    // Resolve dependencies against the exact manifest that supplied this entry script.
    var manifestEntry: String? = nil
    var manifestCSS: String? = nil
    var manifestMetadata: StoryTavernManifest? = nil
    var manifestBytes: Data? = nil
    public internal(set) var bundle: StoryPluginBundleStorage.Bundle? = nil
    public internal(set) var referencedLibraries: [String] = []

    /// Inspection can describe host-only scripts; only real native behavior or TavernHelper script exports may be installed.
    public func requireInstallable() throws {
        let hasTavernScript = format == .tavernHelperScript
            && !(spec.scriptSource?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        guard !spec.rules.isEmpty ||
              spec.tools.contains(where: { StoryPluginHost.xbTool($0.name) != nil }) ||
              hasTavernScript else {
            throw StoryPluginInstallError.noNativeBehavior(format, spec.name)
        }
        _ = try StoryDeclarativePlugin(spec)
    }
}

public typealias StoryRemotePluginInstallResult = StoryTavernRemoteInstallResult

public enum StoryPluginRemoteFetchError: LocalizedError, Equatable {
    case httpStatus(Int, host: String)
    case htmlPageReturned(host: String)
    case incompleteBundle
    case unavailableModule(file: String, httpStatus: Int)
    case invalidModule(file: String)
    case bundleWriteFailed

    public var errorDescription: String? {
        switch self {
        case .incompleteBundle:
            return "插件入口、样式或模块未能完整获取，未替换已有版本。请检查插件链接与依赖。"
        case let .unavailableModule(file, code):
            return "未取得插件模块「\(file)」（HTTP \(code)）。请核对该版本的模块和依赖，已有版本保持不变。"
        case let .invalidModule(file):
            return "插件模块「\(file)」返回了网页或无效文本。请检查该版本的文件直链，已有版本保持不变。"
        case .bundleWriteFailed:
            return "插件资源保存失败，未替换已有版本。请检查设备可用空间。"
        case let .httpStatus(code, host):
            if code == 403 || code == 404 || code == 410 {
                if host.contains("discord") {
                    return "远端拒绝或链接已失效（HTTP \(code)）。Discord 附件链接含时效签名（ex/hm 参数），请重新复制最新链接或下载后本地导入。"
                }
                return "远端返回 HTTP \(code)（\(host.isEmpty ? "服务器" : host)），链接可能已失效、无权访问或未包含 manifest.json。"
            }
            if code == 429 {
                return "远端请求过于频繁（HTTP 429），请稍后再试或先下载文件本地导入。"
            }
            return "远端返回异常状态码 HTTP \(code)（\(host)）。"
        case let .htmlPageReturned(host):
            return "目标地址返回的是网页（HTML），不是 .json / .js 插件原文。请改用直链（如 Raw 链接）或先下载到本地导入（\(host)）。"
        }
    }
}

public enum StoryPluginInstallError: LocalizedError {
    case noNativeBehavior(StoryTavernPluginFormat, String), multipleItems
    public var errorDescription: String? {
        switch self {
        case let .noNativeBehavior(format, name):
            return "已识别「\(name)」（\(format.displayTitle)），但没有可用的原生规则。宿主扩展不是脚本配置；请在酒馆助手中导出具体脚本 JSON，再使用本地插件导入检查兼容性。依赖浏览器宿主的脚本不能原样运行。没有保存空配置。"
        case .multipleItems: return "这是多项插件包。请下载 JSON 后使用本地插件导入，以保留所有条目。"
        }
    }
}

/// Downloads plugin descriptions for static import. Never executes remote JavaScript.
public enum StoryTavernRemoteInstaller {
    public typealias Fetch = @Sendable (URL) async throws -> Data
    private static let fileLimit = StoryTavernPluginMapper.scriptLimit

    /// Earlier Foundation builds require literal spaces and non-ASCII
    /// characters in authored paths to be escaped before URL resolution.
    static func resourceURL(_ path: String, relativeTo base: URL? = nil) -> URL? {
        for part in path.prefix(while: { $0 != "?" && $0 != "#" }).split(separator: "/") where part.contains("%") {
            guard let decoded = String(part).removingPercentEncoding,
                  decoded != ".", decoded != "..", !decoded.contains("/"), !decoded.contains("\\"),
                  !decoded.contains("%"), !decoded.contains("\0") else { return nil }
        }
        // When an authored path mixes Unicode with an existing escape, automatic
        // URL repair can encode the percent sign as well (e.g. %20 -> %2520).
        // Escape the raw characters ourselves, preserving the validated escapes.
        if !path.contains("%"), let url = URL(string: path, relativeTo: base) {
            return url.absoluteURL.standardized
        }
        var allowed = CharacterSet.urlPathAllowed.union(.urlQueryAllowed)
        allowed.formUnion(.urlFragmentAllowed)
        allowed.insert(charactersIn: "%?#[]")
        guard let escaped = path.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: escaped, relativeTo: base)?.absoluteURL.standardized
    }

    private static func isWebURL(_ url: URL) -> Bool {
        ["https", "http"].contains(url.scheme?.lowercased() ?? "") && !(url.host ?? "").isEmpty
            && url.user == nil && url.password == nil
    }

    public static func resolveURLCandidates(from rawURL: String) throws -> [URL] {
        let input = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = resourceURL(input), isWebURL(url) else { throw URLError(.badURL) }
        let isPluginFile = ["json", "js", "mjs"].contains(url.pathExtension.lowercased())
        if url.host?.lowercased() == "github.com", let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            let path = parts.percentEncodedPath.split(separator: "/").map(String.init)
            guard path.count >= 2 else { throw URLError(.badURL) }
            let repo = path[1].hasSuffix(".git") ? String(path[1].dropLast(4)) : path[1]
            guard !repo.isEmpty else { throw URLError(.badURL) }
            func raw(_ suffix: [String]) throws -> URL {
                var raw = URLComponents()
                raw.scheme = "https"
                raw.host = "raw.githubusercontent.com"
                raw.percentEncodedPath = "/" + ([path[0], repo] + suffix).joined(separator: "/")
                guard let result = raw.url else { throw URLError(.badURL) }
                return result
            }
            if path.count == 2 { return try ["main", "master"].map { try raw([$0, "manifest.json"]) } }
            // A tree URL selects a particular branch (and possibly a subdirectory).
            if path.count >= 4, path[2] == "tree" { return [try raw(Array(path.dropFirst(3)) + ["manifest.json"])] }
            if path.count >= 5, path[2] == "blob" { return [try raw(Array(path.dropFirst(3)))] }
        }
        if isPluginFile || url.host?.lowercased() != "github.com" {
            return [url]
        }
        throw URLError(.badURL)
    }

    public static func install(from rawURL: String, fetch: Fetch = defaultFetch) async throws -> StoryRemotePluginInstallResult {
        let result = try await inspect(from: rawURL, fetch: fetch)
        try result.requireInstallable()
        return result
    }

    public static func installAll(from rawURL: String, fetch: Fetch = defaultFetch) async throws -> [StoryRemotePluginInstallResult] {
        let results = try await inspectAll(from: rawURL, fetch: fetch)
        var installable: [StoryRemotePluginInstallResult] = []
        var lastError: Error?
        for item in results {
            do {
                try item.requireInstallable()
                installable.append(item)
            } catch {
                lastError = error
            }
        }
        if installable.isEmpty {
            throw lastError ?? StoryPluginInstallError.noNativeBehavior(.rawScript, "远端插件")
        }
        return installable
    }

    /// Compatibility entry point for callers that need a prepared bundle or
    /// an isolated scratch copy. Never publish to an active installation here.
    @available(*, deprecated, message: "Use prepareForURLInstallation, then StoryDeclarativePluginStorage.install after review.")
    public static func installForOpenHost(
        from rawURL: String,
        bundleDirectory: URL? = nil,
        fetch: Fetch = defaultFetch
    ) async throws -> [StoryRemotePluginInstallResult] {
        let scratch = try bundleDirectory.map { try StoryPluginBundleStorage.scratchDirectory($0) }
        let results = try await prepareForURLInstallation(from: rawURL, fetch: fetch)
        guard let scratch else { return results }
        for result in results {
            if let bundle = result.bundle {
                try StoryPluginBundleStorage.publish(bundle, directory: scratch)
            }
        }
        return results
    }

    /// Fetch without changing the running version. The UI commits only its still-current request.
    public static func prepareForOpenHost(
        from rawURL: String, fetch: Fetch = defaultFetch
    ) async throws -> [StoryRemotePluginInstallResult] {
        try await prepareForOpenHost(from: rawURL, including: [], fetch: fetch)
    }

    static func prepareForOpenHost(
        from rawURL: String, including roots: Set<String>, standaloneURL: URL? = nil, fetch: Fetch
    ) async throws -> [StoryRemotePluginInstallResult] {
        let results = try await inspectAll(from: rawURL, bridgeNativeSuite: false, standaloneURL: standaloneURL, fetch: fetch)
        var installable: [StoryRemotePluginInstallResult] = []
        var lastError: Error?
        for item in results {
            let hasScript = !(item.spec.scriptSource?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            if hasScript {
                let bundle = item.manifestEntry != nil ? try await fetchModuleBundle(item, including: roots, fetch: fetch) : item.bundle
                let s = item.spec
                let enabled = StoryDeclarativePluginSpec(
                    id: s.id,
                    name: s.name,
                    enabled: item.format == .tavernHelperScript || item.format == .declarativeSpec ? s.enabled : true,
                    tools: s.tools,
                    rules: s.rules,
                    scriptSource: s.scriptSource
                )
                let adjusted = StoryTavernRemoteInstallResult(
                    spec: enabled,
                    sourceURL: item.sourceURL,
                    version: item.version,
                    unmappedFeatures: item.unmappedFeatures,
                    isManifestPlugin: item.isManifestPlugin,
                    matchedBuiltinSuite: item.matchedBuiltinSuite,
                    format: item.format,
                    scriptButtons: item.scriptButtons,
                    info: item.info,
                    bundle: bundle,
                    referencedLibraries: StoryTavernLibrary.referencedNames(in: s.scriptSource ?? "")
                )
                installable.append(adjusted)
                continue
            }
            do {
                try item.requireInstallable()
                installable.append(item)
            } catch {
                lastError = error
            }
        }
        if installable.isEmpty {
            throw lastError ?? StoryPluginInstallError.noNativeBehavior(.rawScript, "远端插件")
        }
        return installable
    }

    public static func inspect(from rawURL: String, fetch: Fetch = defaultFetch) async throws -> StoryRemotePluginInstallResult {
        let results = try await inspectAll(from: rawURL, fetch: fetch)
        guard results.count == 1 else { throw StoryPluginInstallError.multipleItems }
        if let first = results.first { return first }
        throw URLError(.cannotDecodeContentData)
    }

    public static func inspectAll(from rawURL: String, fetch: Fetch = defaultFetch) async throws -> [StoryRemotePluginInstallResult] {
        try await inspectAll(from: rawURL, bridgeNativeSuite: true, fetch: fetch)
    }

    private static func inspectAll(
        from rawURL: String, bridgeNativeSuite: Bool, standaloneURL: URL? = nil, fetch: Fetch
    ) async throws -> [StoryRemotePluginInstallResult] {
        let candidates = try resolveURLCandidates(from: rawURL)
        for (index, url) in candidates.enumerated() {
            let data: Data
            try Task.checkCancellation()
            do { data = try await fetch(url) }
            catch {
                try Task.checkCancellation()
                guard !(error is CancellationError), (error as? URLError)?.code != .cancelled,
                      index + 1 < candidates.count else { throw error }
                continue
            }
            guard data.count <= fileLimit else { throw URLError(.dataLengthExceedsMaximum) }
            let text = try utf8(data)
            let trimmedHead = text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(256).lowercased()
            if trimmedHead.hasPrefix("<!doctype html") || trimmedHead.hasPrefix("<html") {
                throw StoryPluginRemoteFetchError.htmlPageReturned(host: url.host ?? "")
            }
            if ["js", "mjs"].contains(url.pathExtension.lowercased()) {
                let mapping = StoryTavernPluginMapper.map(manifestJSON: nil, scriptSource: text, standaloneURL: standaloneURL ?? url)
                return [.init(spec: mapping.spec, sourceURL: url.absoluteString, version: nil,
                              unmappedFeatures: mapping.unmappedFeatures, isManifestPlugin: false, matchedBuiltinSuite: nil, format: mapping.format,
                              scriptButtons: mapping.scriptButtons, info: mapping.info, manifestEntry: url.absoluteString)]
            }
            if let manifest = try? JSONDecoder().decode(Manifest.self, from: data) {
                let entry = manifest.js.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !entry.isEmpty, let scriptURL = resourceURL(entry, relativeTo: url),
                      isWebURL(scriptURL) else { throw URLError(.badURL) }
                let script = try await fetch(scriptURL)
                guard script.count <= fileLimit else { throw URLError(.dataLengthExceedsMaximum) }
                let scriptText = try utf8(script)
                let mapping = StoryTavernPluginMapper.map(manifestJSON: text, scriptSource: scriptText)
                let identities = url.pathComponents + [manifest.name ?? "", manifest.display_name ?? ""]
                // Native-only import can offer a compatibility suite. The original browser
                // module supplies its own behavior and must never inherit synthetic tools.
                let matchesSuite = bridgeNativeSuite && identities.contains { ["littlewhitebox", "xiaobaix"].contains($0.lowercased()) }
                let spec = mapping.spec
                let preservedScript = spec.scriptSource ?? scriptText
                let enabledSpec = StoryDeclarativePluginSpec(
                    id: spec.id,
                    name: spec.name,
                    enabled: spec.enabled || matchesSuite,
                    tools: matchesSuite && spec.tools.isEmpty ? StoryPluginHost.xbDeclarations : spec.tools,
                    rules: matchesSuite && spec.rules.isEmpty ? ["plot-log", "state", "YJ_VARS"].map { tag in
                        .afterModelReply(pattern: "(?s)<\(tag)>(.*?)</\(tag)>", group: 1, key: "xb.capture.\(tag)")
                    } : spec.rules,
                    scriptSource: preservedScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : preservedScript
                )
                return [.init(spec: enabledSpec, sourceURL: url.absoluteString, version: manifest.version,
                              unmappedFeatures: mapping.unmappedFeatures, isManifestPlugin: true,
                              matchedBuiltinSuite: matchesSuite ? "前端卡片与变量套件" : nil, format: .extensionManifest,
                              manifestEntry: entry, manifestCSS: manifest.css, manifestMetadata: .init(json: text), manifestBytes: data)]
            }
            let fallbackName = url.deletingPathExtension().lastPathComponent.isEmpty
                ? "Remote Plugin"
                : url.deletingPathExtension().lastPathComponent
            if !trimmedHead.hasPrefix("{"), !trimmedHead.hasPrefix("[") {
                let mapping = StoryTavernPluginMapper.map(manifestJSON: nil, scriptSource: text, standaloneURL: standaloneURL ?? url)
                return [.init(spec: mapping.spec, sourceURL: url.absoluteString, version: nil,
                              unmappedFeatures: mapping.unmappedFeatures, isManifestPlugin: false, matchedBuiltinSuite: nil,
                              format: mapping.format, scriptButtons: mapping.scriptButtons, info: mapping.info)]
            }
            // Fallback: SillyTavern / JS-Slash-Runner script export JSON or tool declaration JSON hosted at a direct URL.
            let mappings = try StoryTavernPluginMapper.importJSON(data, fallbackName: fallbackName)
            guard !mappings.isEmpty else { throw URLError(.cannotDecodeContentData) }
            return mappings.map { item in
                .init(spec: item.spec, sourceURL: url.absoluteString, version: nil,
                      unmappedFeatures: item.unmappedFeatures, isManifestPlugin: false, matchedBuiltinSuite: nil,
                      format: item.format, scriptButtons: item.scriptButtons, info: item.info, bundle: item.helperBundle)
            }
        }
        throw URLError(.badURL)
    }

    // Capture plain paths, bare dynamic bindings and literal backtick paths
    // separately. Never treat an interpolated expression as a download URL.
    private static let moduleImports = try! NSRegularExpression(
        pattern: #"(?<![\w$.])(?:import|export)\s*(?:(?:[\w$*,\s{}]+?)\bfrom\s*|\(\s*)?['"]((?:\.{1,2}/|/(?!/))[^'"\r\n]+)['"]|(?<![\w$.])(import)(?=\s*\(\s*[a-zA-Z_$][\w$]*\s*\))|(?<![\w$.])import\s*\(\s*\x60((?:\.{1,2}/|/(?!/))(?:[^\x60\\$]++|\$(?!\{))++)\x60(?=\s*\))"#
    )

    private static func references(in text: String) -> [NSTextCheckingResult] {
        let candidates = moduleImports.matches(in: text, range: NSRange(text.startIndex..., in: text))
        return StoryTavernModuleSyntax.code(in: text, candidates: candidates)
    }

    private static func pathSpan(_ match: NSTextCheckingResult) -> NSRange {
        match.range(at: 1).location == NSNotFound ? match.range(at: 3) : match.range(at: 1)
    }

    public static func rewriteHostImports(in text: String, source: URL? = nil, root: String? = nil) -> String {
        rewriteHostImports(in: text, source: source, root: root, digest: nil)
    }

    /// The script runner supplies these bindings as lexical arguments. A
    /// standalone extension can keep its actual Window and share its own APIs.
    public static func rewriteScriptImports(in text: String) -> String {
        rewriteHostImports(in: text, source: nil, root: nil, digest: nil, prefix: "")
    }

    private static func rewriteHostImports(
        in text: String, source: URL?, root: String?, digest: String?, prefix: String = "window."
    ) -> String {
        guard text.contains("import") || text.contains("export") else { return text }
        let output = NSMutableString(string: text)
        for match in references(in: text).reversed() {
            // Inline helpers sometimes select a host module through a variable.
            // Bundled ES modules retain native resolution relative to their URL.
            if source == nil, match.range(at: 2).location != NSNotFound {
                output.replaceCharacters(in: match.range, with: prefix + "__yjImportHost")
                continue
            }
            let span = pathSpan(match)
            guard span.location != NSNotFound,
                  let pathRange = Range(span, in: text), let statement = Range(match.range, in: text) else { continue }
            let path = String(text[pathRange])
            if let source, let root, !path.hasPrefix("/") {
                guard path.hasPrefix("../"), let target = resourceURL(path, relativeTo: source) else { continue }
                let prefix = root.hasSuffix("/") ? root : root + "/"
                if target.path.hasPrefix(prefix) {
                    // At a web origin's root URL normalization clamps excess "..".
                    // Only an actual climb above the package is a host reference.
                    guard prefix == "/",
                          path.split(separator: "/").prefix(while: { $0 == ".." }).count >=
                          source.path.split(separator: "/").count else { continue }
                }
            }
            let modulePath = String(path.prefix { $0 != "?" && $0 != "#" })
            // A sibling file is not a Tavern module just because it has a
            // common basename such as events.js. Preserve the legacy ./script.js alias.
            if source == nil && modulePath.hasPrefix("./") && !modulePath.hasPrefix("./scripts/") &&
                modulePath != "./script.js" { continue }
            guard let module = hostModule(for: modulePath) else { continue }
            let label = String(text[statement])
            let head = String(label.dropFirst(6).dropLast(path.count + 2))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // A delayed callback may run during a different plugin's import.
            // Use the same hex digest as the mount, including for import()
            // inside classic scripts where import.meta is a syntax error.
            var object = prefix + module
            if let digest, !head.isEmpty, module == "__stContextModule" ||
                ((module == "__stScriptModule" || module == "__stExtensionsModule") &&
                 (!head.hasPrefix("{") || head.contains("eventSource") || head.contains("getContext"))) {
                object = "window.__yjModuleFor(\(object),'\(digest)')"
            }
            if head == "(" {
                guard let close = text[statement.upperBound...].firstIndex(where: { !$0.isWhitespace }), text[close] == ")" else { continue }
                let span = statement.lowerBound..<text.index(after: close)
                output.replaceCharacters(in: NSRange(span, in: text), with: "Promise.resolve(\(object))")
                continue
            }
            if label.hasPrefix("export") {
                guard head.hasSuffix("from") else { continue }
                let spec = String(head.dropLast(4)).trimmingCharacters(in: .whitespacesAndNewlines)
                if let replacement = reexport(spec, object: object, offset: match.range.location, source: text) {
                    output.replaceCharacters(in: match.range, with: replacement)
                }
                continue
            }
            if head.isEmpty {
                output.replaceCharacters(in: match.range, with: "void \(object);")
                continue
            }
            guard head.hasSuffix("from") else { continue }
            var names = String(head.dropLast(4)).trimmingCharacters(in: .whitespacesAndNewlines)
            var lines: [String] = []
            if !names.hasPrefix("*"), !names.hasPrefix("{") {
                let parts = names.split(separator: ",", maxSplits: 1)
                guard let first = parts.first else { continue }
                lines.append("const \(first) = \(object).default ?? \(object);")
                names = parts.count == 2 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
            }
            if names.hasPrefix("*") {
                guard let alias = names.split(whereSeparator: \.isWhitespace).last else { continue }
                lines.append("const \(alias) = \(object);")
            } else if names.hasPrefix("{"), names.hasSuffix("}") {
                let renamed = names.replacingOccurrences(of: #"\s+as\s+"#, with: ": ", options: .regularExpression)
                lines.append(StoryTavernLiveImport.named(names, from: module, object: object, prefix: prefix, digest: digest)
                             ?? "const \(renamed) = \(object);")
            } else if !names.isEmpty { continue }
            output.replaceCharacters(in: match.range, with: lines.joined(separator: "\n"))
        }
        return output as String
    }

    private static func fetchModuleBundle(
        _ item: StoryRemotePluginInstallResult, including roots: Set<String>, fetch: Fetch
    ) async throws -> StoryPluginBundleStorage.Bundle {
        guard let manifestURL = URL(string: item.sourceURL),
              let entry = item.manifestEntry,
              let entryURL = resourceURL(entry, relativeTo: manifestURL),
              let script = item.spec.scriptSource else { throw StoryPluginRemoteFetchError.incompleteBundle }

        if item.isManifestPlugin, entryURL.standardized.path == manifestURL.standardized.path {
            throw StoryPluginRemoteFetchError.incompleteBundle
        }
        var css: String?
        var cssURL: URL?
        var resources: [URL] = []
        let manifestDir = manifestURL.deletingLastPathComponent()
        let repoParts = manifestURL.path.split(separator: "/")
        let folder = manifestURL.host == "raw.githubusercontent.com" && repoParts.count == 4
            ? String(repoParts[1]) : manifestDir.lastPathComponent
        let aliases = [item.spec.id, item.spec.name, item.manifestMetadata?.name ?? "",
                       item.manifestMetadata?.repositoryAlias ?? "", folder]
        if let translations = item.manifestMetadata?.locales {
            resources += Set(translations.values).sorted().map { manifestDir.appendingPathComponent($0) }
        }
        if let path = item.manifestCSS?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
            guard let url = resourceURL(path, relativeTo: manifestURL), isWebURL(url),
                  url.standardized.path != manifestURL.standardized.path else {
                throw StoryPluginRemoteFetchError.incompleteBundle
            }
            let text = try utf8(try await fetch(url))
            try validateAsset(text)
            css = text
            if url.scheme == manifestURL.scheme, url.host == manifestURL.host, url.port == manifestURL.port {
                cssURL = url
                resources += StoryTavernBundleAssets.references(text, source: url, manifest: manifestURL, aliases: aliases)
            }
        }
        try validateAsset(script)
        var total = script.utf8.count + (css?.utf8.count ?? 0)
        guard total <= StoryPluginBundleStorage.maxBundleBytes else { throw URLError(.dataLengthExceedsMaximum) }
        var files = [entryURL.path: Data(script.utf8)]
        var queue = [entryURL]
        // NSString and JavaScript use UTF-16 positions. Remember the exact
        // specifier spans and chosen targets, including extensionless imports.
        var imports: [String: [(span: NSRange, path: String)]] = [:]
        var build = StoryTavernBuildManifest(manifest: manifestURL)
        var pageLinks: [String: [StoryTavernBundleAssets.PageLink]] = [:]
        var pageScripts: [URL] = []
        func discover(_ text: String, at url: URL) throws {
            resources += StoryTavernBundleAssets.references(text, source: url, manifest: manifestURL, aliases: aliases)
            guard !build.isWorker(url) else { return }
            let links = StoryTavernBundleAssets.pageLinks(text, source: url, manifest: manifestURL, aliases: aliases)
            guard !links.isEmpty else { return }
            let projections = links.filter(\.needsAddress)
            if !projections.isEmpty { pageLinks[url.path] = projections }
            for link in links {
                if StoryTavernFrameLibrary.name(for: link.target) != nil { continue }
                if link.script {
                    try build.registerPageScript(link.target)
                    pageScripts.append(link.target)
                } else {
                    resources.append(link.target)
                }
            }
        }
        // ZIP additions and build outputs use the same graph. In particular a
        // lazy module still goes through host import projection and discovery.
        func include(_ url: URL, data: Data) throws {
            try Task.checkCancellation()
            guard files[url.path] == nil, url.path != cssURL?.path else { return }
            guard data.count <= StoryPluginBundleStorage.maxBundleBytes - total else {
                throw URLError(.dataLengthExceedsMaximum)
            }
            switch url.pathExtension.lowercased() {
            case "js", "mjs":
                try validateAsset(try utf8(data))
                queue.append(url)
            case "html", "htm", "hbs", "handlebars", "css":
                let text = try utf8(data)
                if url.pathExtension.lowercased() == "css" { try validateAsset(text) }
                try discover(text, at: url)
            default: break
            }
            files[url.path] = data
            total += data.count
        }
        for path in roots.sorted() {
            try Task.checkCancellation()
            let url = manifestDir.appendingPathComponent(path)
            guard files[url.path] == nil, url.path != cssURL?.path else { continue }
            let data = try await fetch(url)
            try include(url, data: data)
        }
        var cursor = 0, pageCursor = 0, assetCursor = 0
        var missingAssets = Set<String>()
        let digest = StoryPluginBundleStorage.pluginDigest(for: item.spec.id)
        while cursor < queue.count || pageCursor < pageScripts.count || assetCursor < resources.count {
            try Task.checkCancellation()
            // An optional template may itself contain a local script. Walk
            // each new script through the same module graph as the entry.
            if cursor >= queue.count {
                let required = pageCursor < pageScripts.count
                let asset: URL
                if required {
                    asset = pageScripts[pageCursor]
                    pageCursor += 1
                } else {
                    asset = resources[assetCursor]
                    assetCursor += 1
                    if missingAssets.contains(asset.path) || build.missingOptional.contains(asset.path) { continue }
                }
                guard files[asset.path] == nil, asset.path != cssURL?.path else { continue }
                do {
                    let bytes = try await fetch(asset)
                    try include(asset, data: bytes)
                } catch {
                    try Task.checkCancellation()
                    if error is CancellationError || (error as? URLError)?.code == .cancelled ||
                        (error as? URLError)?.code == .dataLengthExceedsMaximum { throw error }
                    if required {
                        if let cause = error as? StoryPluginRemoteFetchError, case let .httpStatus(status, _) = cause {
                            throw StoryPluginRemoteFetchError.unavailableModule(file: asset.lastPathComponent, httpStatus: status)
                        }
                        throw error
                    }
                    missingAssets.insert(asset.path)
                }
                continue
            }
            let current = queue[cursor]
            cursor += 1
            guard let data = files[current.path], current.pathExtension.lowercased() != "json" else { continue }
            let original = try utf8(data)
            let additions = try await build.additions(
                in: original, source: current, files: files, cssPath: cssURL?.path,
                usedBytes: total, fetch: fetch
            )
            for asset in additions { try include(asset.url, data: asset.data) }
            if build.requestsManifest, files[manifestURL.path] == nil,
               item.isManifestPlugin, let manifest = item.manifestMetadata {
                try include(manifestURL, data: visibleManifest(manifest, item: item))
            }
            let root = (manifestURL.path as NSString).deletingLastPathComponent
            // Workers have no page globals. Keep their own dynamic imports.
            let text = build.isWorker(current) ? original :
                rewriteHostImports(in: original, source: current, root: root, digest: digest)
            try discover(text, at: current)
            for match in references(in: text) {
                let span = pathSpan(match)
                guard span.location != NSNotFound, let range = Range(span, in: text) else { continue }
                try Task.checkCancellation()
                let relative = String(text[range])
                if relative.hasPrefix("/") {
                    throw build.rejectedImport(relative, from: current, fallback: StoryPluginRemoteFetchError.incompleteBundle)
                }
                guard let requested = resourceURL(relative, relativeTo: current), isWebURL(requested) else {
                    throw StoryPluginRemoteFetchError.incompleteBundle
                }
                let candidates = requested.pathExtension.isEmpty
                    ? [requested, requested.appendingPathExtension("js"), requested.appendingPathExtension("mjs"),
                       requested.appendingPathComponent("index.js")]
                    : [requested]
                var found: URL?
                var missingModule: StoryPluginRemoteFetchError?
                var firstFailure: Error?
                for url in candidates {
                    do { try build.registerImport(url, from: current) }
                    catch { throw build.rejectedImport(relative, from: current, fallback: error) }
                    // Deduplicate cycles and shared imports before scheduling the next download.
                    if files[url.path] != nil { found = url; break }
                    if item.isManifestPlugin, let manifest = item.manifestMetadata,
                       url.standardized.path == manifestURL.standardized.path {
                        try include(manifestURL, data: visibleManifest(manifest, item: item))
                        found = manifestURL
                        break
                    }
                    do {
                        let asset = try await fetch(url)
                        try Task.checkCancellation()
                        guard asset.count <= StoryPluginBundleStorage.maxBundleBytes - total else {
                            throw URLError(.dataLengthExceedsMaximum)
                        }
                        try validateAsset(try utf8(asset))
                        files[url.path] = asset
                        total += asset.count
                        queue.append(url)
                        found = url
                        break
                    } catch let error as StoryTavernPackageError {
                        if case .missing = error { continue }
                        if case .outside = error { throw build.rejectedImport(relative, from: current, fallback: error) }
                        throw error
                    } catch let error as StoryPluginRemoteFetchError {
                        try Task.checkCancellation()
                        // A later missing fallback must not hide a transport failure.
                        // Keep only the leaf name, never a source URL or query.
                        if case .httpStatus(let status, _) = error {
                            let detail = StoryPluginRemoteFetchError.unavailableModule(
                                file: requested.lastPathComponent, httpStatus: status)
                            if status == 404 || status == 410 { missingModule = missingModule ?? detail }
                            else if firstFailure == nil { firstFailure = detail }
                        } else if firstFailure == nil {
                            firstFailure = StoryPluginRemoteFetchError.invalidModule(file: url.lastPathComponent)
                        }
                    } catch {
                        try Task.checkCancellation()
                        if error is CancellationError || (error as? URLError)?.code == .cancelled ||
                            (error as? URLError)?.code == .dataLengthExceedsMaximum { throw error }
                        if let transport = error as? URLError, transport.code != .fileDoesNotExist, firstFailure == nil {
                            if transport.code == .cannotDecodeContentData {
                                firstFailure = StoryPluginRemoteFetchError.invalidModule(file: url.lastPathComponent)
                            } else {
                                firstFailure = URLError(transport.code)
                            }
                        }
                    }
                }
                guard let found else {
                    if let firstFailure { throw firstFailure }
                    throw missingModule ?? StoryPluginRemoteFetchError.incompleteBundle
                }
                imports[current.path, default: []].append((span, found.path))
            }
            if text != original {
                let rewritten = Data(text.utf8)
                total += rewritten.count - data.count
                guard total <= StoryPluginBundleStorage.maxBundleBytes else { throw URLError(.dataLengthExceedsMaximum) }
                files[current.path] = rewritten
            }
        }
        if item.isManifestPlugin, let manifest = item.manifestMetadata {
            // fetch("./manifest.json") and JSON imports must see the same
            // public fields as the host. Keep the opaque archive off the page.
            let path = manifestURL.standardized.path
            for key in Array(files.keys) where (key as NSString).standardizingPath == path {
                files[key] = try visibleManifest(manifest, item: item)
            }
        }
        total = files.values.reduce(css?.utf8.count ?? 0, { $0 + $1.count })
        guard total <= StoryPluginBundleStorage.maxBundleBytes else {
            throw URLError(.dataLengthExceedsMaximum)
        }
        // Preserve ../ relationships by giving every file the same in-bundle base directory.
        var base = (manifestURL.path as NSString).deletingLastPathComponent
        for path in Array(files.keys) + [cssURL?.path].compactMap({ $0 }) {
            while base != "/", !base.isEmpty, !path.hasPrefix(base + "/") {
                base = (base as NSString).deletingLastPathComponent
            }
        }
        func local(_ path: String) -> String { String(path.dropFirst(base == "/" || base.isEmpty ? 1 : base.count + 1)) }
        try Task.checkCancellation()
        var bundle = StoryPluginBundleStorage.Bundle(
            pluginID: item.spec.id, entryPath: local(entryURL.path), cssText: css,
            files: Dictionary(uniqueKeysWithValues: files.map { (local($0.key), $0.value) }),
            manifest: item.manifestMetadata
        )
        // Keep unknown manifest fields verbatim for a local version rollback.
        // Only the projected manifest participates in runtime configuration.
        bundle.originalManifest = item.manifestBytes
        bundle.manifestRoot = (local(manifestURL.path) as NSString).deletingLastPathComponent
        bundle.extensionFolder = folder == "/" ? nil : folder
        bundle.cssPath = cssURL.map { local($0.path) }
        // Project stored assets and the fixed browser distributions onto
        // local WebKit mounts. Keep the original source, manifest, ZIP, all
        // other external references and missing optional assets untouched.
        let mount = StoryTavernBundleMount(bundle)
        for (path, links) in pageLinks {
            try Task.checkCancellation()
            guard let original = files[path] else { continue }
            let rendered = NSMutableString(string: try utf8(original))
            for link in links.reversed() {
                if StoryTavernFrameLibrary.name(for: link.target) != nil {
                    rendered.replaceCharacters(in: link.span, with: link.target.absoluteString)
                    continue
                }
                let destination = link.target.path
                guard files[destination] != nil || destination == cssURL?.path,
                      let address = mount.address(local(destination)) else { continue }
                rendered.replaceCharacters(in: link.span, with: address)
            }
            let projected = rendered as String
            let bytes = Data(projected.utf8)
            total += bytes.count - original.count
            guard total <= StoryPluginBundleStorage.maxBundleBytes else { throw URLError(.dataLengthExceedsMaximum) }
            bundle.files[local(path)] = bytes
            if !build.workerEntries.isEmpty, let previous = imports[path] {
                // A shared module can also be needed by a worker. Keep its
                // UTF-16 substitution table aligned after the URL edits.
                let spans = references(in: projected).map(pathSpan)
                guard spans.count == previous.count else { throw StoryPluginRemoteFetchError.incompleteBundle }
                imports[path] = zip(spans, previous).map { (span: $0.0, path: $0.1.path) }
            }
        }
        if !build.workerEntries.isEmpty {
            var pending = Array(build.workerEntries)
            var visited = Set<String>()
            var links: [String: [StoryPluginBundleStorage.Bundle.WorkerImport]] = [:]
            bundle.workerPaths = pending.filter { files[$0] != nil }.map(local).sorted()
            if !build.workerAliases.isEmpty {
                bundle.workerAliases = build.workerAliases.mapValues { $0.map(local).sorted() }
            }
            while let path = pending.popLast() {
                guard visited.insert(path).inserted, let rows = imports[path] else { continue }
                links[local(path)] = rows.map {
                    .init(start: $0.span.location, length: $0.span.length, path: local($0.path))
                }
                pending.append(contentsOf: rows.map { $0.path })
            }
            bundle.workerImports = links
        }
        bundle.missingAssetCount = missingAssets.union(build.missingOptional).subtracting(files.keys).count
        return bundle
    }

    private static func visibleManifest(_ manifest: StoryTavernManifest, item: StoryRemotePluginInstallResult) throws -> Data {
        var fields: [String: Any] = [
            "name": manifest.name, "display_name": item.spec.name, "loading_order": manifest.loadingOrder,
            "dependencies": manifest.dependencies, "requires": manifest.requires, "optional": manifest.optional
        ]
        fields["version"] = item.version
        fields["generate_interceptor"] = manifest.interceptor
        fields["hooks"] = manifest.hooks
        fields["i18n"] = manifest.locales
        for (key, path) in [("js", item.manifestEntry), ("css", item.manifestCSS)] {
            guard let path, !path.contains(":"), !path.hasPrefix("//") else { continue }
            fields[key] = String(path.prefix { $0 != "?" && $0 != "#" })
        }
        return try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// Re-exports need local bindings because the host objects are provided
    /// by the page, not by a module fetched from the extension directory.
    private static func reexport(_ spec: String, object: String, offset: Int, source: String) -> String? {
        func name(_ s: String) -> Bool {
            s.range(of: #"^[\p{L}_$][\p{L}\p{N}_$]*$"#, options: .regularExpression) != nil
        }
        var prefix = "__yjExport_\(offset)_"
        while source.contains(prefix) { prefix += "_" }
        if spec.hasPrefix("*") {
            let pair = spec.dropFirst().split(whereSeparator: \.isWhitespace)
            guard pair.count == 2, pair[0] == "as", name(String(pair[1])) else { return nil }
            return "const \(prefix) = \(object); export { \(prefix) as \(pair[1]) };"
        }
        guard spec.hasPrefix("{"), spec.hasSuffix("}") else { return nil }
        var parts = [String]()
        for entry in spec.dropFirst().dropLast().split(separator: ",") {
            let words = entry.split(whereSeparator: \.isWhitespace).map(String.init)
            if words.isEmpty { continue }
            guard words.count == 1 || (words.count == 3 && words[1] == "as"),
                  let original = words.first, let alias = words.last, name(original), name(alias) else { return nil }
            let key = prefix + String(parts.count)
            parts.append("const \(key) = \(object).\(original); export { \(key) as \(alias) };")
        }
        return parts.isEmpty ? "export {};" : parts.joined(separator: "\n")
    }

    private static func hostModule(for path: String) -> String? {
        // A file in another plugin's folder is never a Tavern module.
        guard !path.hasPrefix("/scripts/extensions/third-party/") else { return nil }
        var canonical = path[...]
        while canonical.hasPrefix("../") { canonical = canonical.dropFirst(3) }
        if path == "/lib/eventemitter.js" || (path.hasPrefix("../") && canonical == "lib/eventemitter.js") {
            return "__stScriptModule"
        }
        if canonical.hasPrefix("./") { canonical = canonical.dropFirst(2) }
        if canonical.hasPrefix("/") { canonical = canonical.dropFirst() }
        if canonical.hasPrefix("scripts/") { canonical = canonical.dropFirst(8) }
        if canonical.contains("/"),
           !canonical.hasPrefix("slash-commands/"), !canonical.hasPrefix("macros/"),
           canonical != "util/AccountStorage.js", canonical != "util/SimpleMutex.js",
           canonical != "extensions/regex/engine.js",
           canonical != "regex/engine.js" { return nil }
        if path.hasSuffix("/scripts/extensions/regex/engine.js") || path.hasSuffix("/regex/engine.js") {
            return "__stRegexModule"
        }
        switch (path as NSString).lastPathComponent {
        case "lib.js":
            let parents = path.split(separator: "/").dropLast()
            guard path == "/lib.js" || (!parents.isEmpty && parents.allSatisfy({ $0 == ".." })) else { return nil }
            return "__stLibModule"
        case "script.js": return "__stScriptModule"
        case "openai.js": return "__stOpenAIModule"
        case "world-info.js": return "__stWorldInfoModule"
        case "extensions.js": return "__stExtensionsModule"
        case "st-context.js": return "__stContextModule"
        case "user.js": return "__stUserModule"
        case "chats.js" where canonical == "chats.js": return "__stChatsModule"
        case "group-chats.js": return "__stGroupModule"
        case "personas.js": return "__stPersonaModule"
        case "RossAscends-mods.js": return "__stTimeModule"
        case "PromptManager.js": return "__stPromptModule"
        case "variables.js": return "__stVariablesModule"
        case "custom-request.js": return "__stRequestModule"
        case "preset-manager.js": return "__stPresetModule"
        case "AccountStorage.js": return "__stStorageModule"
        case "constants.js": return "__stConstantsModule"
        case "tags.js": return "__stTagsModule"
        case "authors-note.js": return "__stAuthorsNoteModule"
        case "events.js": return "__stScriptModule"
        case "slash-commands.js", "SlashCommandParser.js", "SlashCommand.js",
             "SlashCommandArgument.js", "SlashCommandNamedArgument.js", "SlashCommandEnumValue.js",
             "SlashCommandCommonEnumsProvider.js", "SlashCommandScope.js", "SlashCommandAbortController.js",
             "SlashCommandClosure.js", "SlashCommandClosureResult.js": return "__stSlashModule"
        case "macros.js", "macro-system.js", "MacroRegistry.js", "MacroEngine.js": return "__stMacrosModule"
        case "tool-calling.js", "tools.js": return "__stToolsModule"
        case "popup.js": return "__stPopupModule"
        case "message-formatter.js": return "__stFormatterModule"
        case "loader.js": return "__stLoaderModule"
        case "action-loader.js": return "__stActionLoaderModule"
        case "SimpleMutex.js": return "__stMutexModule"
        case "power-user.js": return "__stPowerUserModule"
        case "utils.js": return "__stUtilsModule"
        case "i18n.js": return "__stI18nModule"
        case "tokenizers.js": return "__stTokenizersModule"
        case "reasoning.js": return "__stReasoningModule"
        case "sse-stream.js": return "__stSSEModule"
        case "templates.js": return "__stTemplatesModule"
        default: return nil
        }
    }

    private static func validateAsset(_ text: String) throws {
        let head = text.prefix(256).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if head.hasPrefix("<!doctype html") || head.hasPrefix("<html") {
            throw StoryPluginRemoteFetchError.incompleteBundle
        }
    }

    private struct Manifest: Decodable {
        let js: String
        let css: String?
        let version: String?
        let name: String?
        let display_name: String?
    }

    private static func utf8(_ data: Data) throws -> String {
        guard let text = String(data: data, encoding: .utf8) else { throw URLError(.cannotDecodeContentData) }
        return text
    }

    // Hundreds of files can share one connection. No cookies, credentials or cached
    // responses survive between imports, including imports of the same branch.
    private static let publicDownloads: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 60
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    public static func defaultFetch(_ url: URL) async throws -> Data {
        guard isWebURL(url) else { throw URLError(.badURL) }
        let retryDelays: [UInt64] = [400_000_000, 1_200_000_000]
        var lastError: Error?
        for attempt in 0...retryDelays.count {
            try Task.checkCancellation()
            do {
                return try await fetchOnce(url)
            } catch {
                try Task.checkCancellation()
                if error is CancellationError || (error as? URLError)?.code == .cancelled { throw error }
                let retryable: Bool = {
                    if let fetchErr = error as? StoryPluginRemoteFetchError,
                       case let .httpStatus(code, _) = fetchErr {
                        return code == 429 || (500...599).contains(code)
                    }
                    if let urlErr = error as? URLError {
                        return [.timedOut, .networkConnectionLost, .cannotConnectToHost].contains(urlErr.code)
                    }
                    return false
                }()
                lastError = error
                guard retryable, attempt < retryDelays.count else { throw error }
                try await Task.sleep(nanoseconds: retryDelays[attempt])
            }
        }
        throw lastError ?? URLError(.unknown)
    }

    private static func fetchOnce(_ url: URL) async throws -> Data {
        var req = URLRequest(url: url)
        req.timeoutInterval = 60
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 16_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148", forHTTPHeaderField: "User-Agent")
        req.setValue("application/json, text/javascript, text/plain, application/zip, */*;q=0.8", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await publicDownloads.bytes(for: req)
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw StoryPluginRemoteFetchError.httpStatus(http.statusCode, host: url.host ?? "")
        }
        guard response.expectedContentLength <= Int64(fileLimit) else { throw URLError(.dataLengthExceedsMaximum) }
        var data = Data()
        if response.expectedContentLength > 0 {
            data.reserveCapacity(Int(response.expectedContentLength))
        }
        for try await byte in bytes {
            guard data.count < fileLimit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return data
    }
}
