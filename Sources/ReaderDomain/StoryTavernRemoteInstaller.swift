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

    public var errorDescription: String? {
        switch self {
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

    private static func isWebURL(_ url: URL) -> Bool {
        ["https", "http"].contains(url.scheme?.lowercased() ?? "") && !(url.host ?? "").isEmpty
    }

    public static func resolveURLCandidates(from rawURL: String) throws -> [URL] {
        let input = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: input), isWebURL(url) else { throw URLError(.badURL) }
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

    public static func installForOpenHost(
        from rawURL: String,
        bundleDirectory: URL? = nil,
        fetch: Fetch = defaultFetch
    ) async throws -> [StoryRemotePluginInstallResult] {
        let results = try await inspectAll(from: rawURL, fetch: fetch)
        var installable: [StoryRemotePluginInstallResult] = []
        var lastError: Error?
        for item in results {
            if item.isManifestPlugin, let sourceURL = URL(string: item.sourceURL) {
                await fetchAndPersistManifestBundle(
                    manifestURL: sourceURL,
                    pluginID: item.spec.id,
                    entryScript: item.spec.scriptSource ?? "",
                    bundleDirectory: bundleDirectory,
                    fetch: fetch
                )
            }
            let hasScript = !(item.spec.scriptSource?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            if hasScript {
                let s = item.spec
                let enabled = StoryDeclarativePluginSpec(
                    id: s.id,
                    name: s.name,
                    enabled: true,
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
                    info: item.info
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
                let mapping = StoryTavernPluginMapper.map(manifestJSON: nil, scriptSource: text)
                return [.init(spec: mapping.spec, sourceURL: url.absoluteString, version: nil,
                              unmappedFeatures: mapping.unmappedFeatures, isManifestPlugin: false, matchedBuiltinSuite: nil, format: mapping.format,
                              scriptButtons: mapping.scriptButtons, info: mapping.info)]
            }
            if let manifest = try? JSONDecoder().decode(Manifest.self, from: data) {
                let entry = manifest.js.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !entry.isEmpty, let scriptURL = URL(string: entry, relativeTo: url)?.absoluteURL,
                      isWebURL(scriptURL) else { throw URLError(.badURL) }
                let script = try await fetch(scriptURL)
                guard script.count <= fileLimit else { throw URLError(.dataLengthExceedsMaximum) }
                let scriptText = try utf8(script)
                let mapping = StoryTavernPluginMapper.map(manifestJSON: text, scriptSource: scriptText)
                let identities = url.pathComponents + [manifest.name ?? "", manifest.display_name ?? ""]
                let matchesSuite = identities.contains { ["littlewhitebox", "xiaobaix"].contains($0.lowercased()) }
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
                              matchedBuiltinSuite: matchesSuite ? "小白X 兼容套件" : nil, format: .extensionManifest)]
            }
            let fallbackName = url.deletingPathExtension().lastPathComponent.isEmpty
                ? "Remote Plugin"
                : url.deletingPathExtension().lastPathComponent
            if !trimmedHead.hasPrefix("{"), !trimmedHead.hasPrefix("[") {
                let mapping = StoryTavernPluginMapper.map(manifestJSON: nil, scriptSource: text)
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
                      format: item.format, scriptButtons: item.scriptButtons, info: item.info)
            }
        }
        throw URLError(.badURL)
    }

    private static let relativeModuleImportRegex = try! NSRegularExpression(
        pattern: #"(?:import|export)\s+(?:[^'"]+\s+from\s+)?['"](\.{1,2}/[^'"]+)['"]|import\(\s*['"](\.{1,2}/[^'"]+)['"]\s*\)"#
    )

    private static func fetchAndPersistManifestBundle(
        manifestURL: URL,
        pluginID: String,
        entryScript: String,
        bundleDirectory: URL?,
        fetch: Fetch
    ) async {
        guard let manifestData = try? await fetch(manifestURL),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: manifestData) else { return }
        let entry = manifest.js.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let entryURL = URL(string: entry, relativeTo: manifestURL)?.absoluteURL else { return }

        var cssChunks: [String] = []
        if let cssPath = manifest.css?.trimmingCharacters(in: .whitespacesAndNewlines),
           !cssPath.isEmpty,
           let cssURL = URL(string: cssPath, relativeTo: manifestURL)?.absoluteURL,
           isWebURL(cssURL),
           let cssData = try? await fetch(cssURL),
           cssData.count <= fileLimit,
           let cssText = String(data: cssData, encoding: .utf8) {
            cssChunks.append(cssText)
        }

        var files: [String: Data] = [:]
        var queue: [(url: URL, text: String)] = []
        if !entryScript.isEmpty {
            let entryRel = relativePath(of: entryURL, against: manifestURL) ?? entry
            files[entryRel] = Data(entryScript.utf8)
            queue.append((entryURL, entryScript))
        }

        var totalBytes = files.values.reduce(0) { $0 + $1.count } + cssChunks.joined(separator: "\n").utf8.count
        var visited: Set<String> = [entryURL.absoluteString]
        let maxFiles = 32

        while let current = queue.first, visited.count < maxFiles, totalBytes < StoryPluginBundleStorage.maxBundleBytes {
            queue.removeFirst()
            let nsText = current.text as NSString
            let matches = relativeModuleImportRegex.matches(in: current.text, range: NSRange(location: 0, length: nsText.length))
            for match in matches {
                guard visited.count < maxFiles, totalBytes < StoryPluginBundleStorage.maxBundleBytes else { break }
                let specRange = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 2)
                guard specRange.location != NSNotFound else { continue }
                let rawRel = nsText.substring(with: specRange)
                let candidates = [rawRel, rawRel.hasSuffix(".js") || rawRel.hasSuffix(".mjs") || rawRel.hasSuffix(".json") ? nil : rawRel + ".js"].compactMap { $0 }
                for rel in candidates {
                    guard let targetURL = URL(string: rel, relativeTo: current.url)?.absoluteURL,
                          isWebURL(targetURL),
                          !visited.contains(targetURL.absoluteString) else { continue }
                    guard let assetData = try? await fetch(targetURL),
                          assetData.count <= fileLimit,
                          totalBytes + assetData.count <= StoryPluginBundleStorage.maxBundleBytes else { continue }
                    visited.insert(targetURL.absoluteString)
                    totalBytes += assetData.count
                    let relPath = relativePath(of: targetURL, against: manifestURL) ?? rel.trimmingCharacters(in: CharacterSet(charactersIn: "./"))
                    files[relPath] = assetData
                    if let assetText = String(data: assetData, encoding: .utf8) {
                        queue.append((targetURL, assetText))
                    }
                    break
                }
            }
        }

        let cssJoined = cssChunks.isEmpty ? nil : cssChunks.joined(separator: "\n")
        if cssJoined != nil || files.count > 1 {
            let bundle = StoryPluginBundleStorage.Bundle(
                pluginID: pluginID,
                entryPath: relativePath(of: entryURL, against: manifestURL) ?? entry,
                cssText: cssJoined,
                files: files
            )
            StoryPluginBundleStorage.save(bundle, directory: bundleDirectory)
        }
    }

    private static func relativePath(of assetURL: URL, against manifestURL: URL) -> String? {
        let baseDir = manifestURL.deletingLastPathComponent().path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let assetPath = assetURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if baseDir.isEmpty { return assetPath }
        if assetPath.hasPrefix(baseDir + "/") {
            return String(assetPath.dropFirst(baseDir.count + 1))
        }
        return assetURL.lastPathComponent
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


    public static func defaultFetch(_ url: URL) async throws -> Data {
        guard isWebURL(url) else { throw URLError(.badURL) }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 60
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var req = URLRequest(url: url)
        req.timeoutInterval = 60
        req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 16_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148", forHTTPHeaderField: "User-Agent")
        req.setValue("application/json, text/javascript, text/plain, */*;q=0.8", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw URLError(.badServerResponse)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw StoryPluginRemoteFetchError.httpStatus(http.statusCode, host: url.host ?? "")
        }
        guard response.expectedContentLength <= Int64(fileLimit) else { throw URLError(.dataLengthExceedsMaximum) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < fileLimit else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        return data
    }
}
