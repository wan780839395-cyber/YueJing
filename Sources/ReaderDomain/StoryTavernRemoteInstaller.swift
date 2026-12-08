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

    /// Inspection can describe host-only scripts; only real native behavior may be installed.
    public func requireInstallable() throws {
        guard !spec.rules.isEmpty ||
              spec.tools.contains(where: { StoryPluginHost.xbTool($0.name) != nil }) ||
              !(spec.scriptSource?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true) else {
            throw StoryPluginInstallError.noNativeBehavior(format, spec.name)
        }
        _ = try StoryDeclarativePlugin(spec)
    }
}

public typealias StoryRemotePluginInstallResult = StoryTavernRemoteInstallResult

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
            if path.count >= 5, path[2] == "blob", isPluginFile { return [try raw(Array(path.dropFirst(3)))] }
        }
        guard isPluginFile else { throw URLError(.badURL) }
        return [url]
    }

    public static func install(from rawURL: String, fetch: Fetch = defaultFetch) async throws -> StoryRemotePluginInstallResult {
        let result = try await inspect(from: rawURL, fetch: fetch)
        try result.requireInstallable()
        return result
    }

    public static func inspect(from rawURL: String, fetch: Fetch = defaultFetch) async throws -> StoryRemotePluginInstallResult {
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
            if ["js", "mjs"].contains(url.pathExtension.lowercased()) {
                let mapping = StoryTavernPluginMapper.map(manifestJSON: nil, scriptSource: text)
                return .init(spec: mapping.spec, sourceURL: url.absoluteString, version: nil,
                             unmappedFeatures: mapping.unmappedFeatures, isManifestPlugin: false, matchedBuiltinSuite: nil, format: mapping.format,
                             scriptButtons: mapping.scriptButtons, info: mapping.info)
            }
            if let manifest = try? JSONDecoder().decode(Manifest.self, from: data) {
                let entry = manifest.js.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !entry.isEmpty, let scriptURL = URL(string: entry, relativeTo: url)?.absoluteURL,
                      isWebURL(scriptURL) else { throw URLError(.badURL) }
                let script = try await fetch(scriptURL)
                guard script.count <= fileLimit else { throw URLError(.dataLengthExceedsMaximum) }
                let mapping = StoryTavernPluginMapper.map(manifestJSON: text, scriptSource: try utf8(script))
                let identities = url.pathComponents + [manifest.name ?? "", manifest.display_name ?? ""]
                let matchesSuite = identities.contains { ["littlewhitebox", "xiaobaix"].contains($0.lowercased()) }
                let spec = mapping.spec
                let enabledSpec = StoryDeclarativePluginSpec(id: spec.id, name: spec.name, enabled: spec.enabled || matchesSuite,
                    tools: matchesSuite && spec.tools.isEmpty ? StoryPluginHost.xbDeclarations : spec.tools,
                    rules: matchesSuite && spec.rules.isEmpty ? ["plot-log", "state", "YJ_VARS"].map { tag in
                        .afterModelReply(pattern: "(?s)<\(tag)>(.*?)</\(tag)>", group: 1, key: "xb.capture.\(tag)")
                    } : spec.rules)
                return .init(spec: enabledSpec, sourceURL: url.absoluteString, version: manifest.version,
                             unmappedFeatures: mapping.unmappedFeatures, isManifestPlugin: true,
                             matchedBuiltinSuite: matchesSuite ? "小白X 兼容套件" : nil, format: .extensionManifest)
            }
            // Fallback: SillyTavern / JS-Slash-Runner script export JSON or tool declaration JSON hosted at a direct .json URL.
            let fallbackName = url.deletingPathExtension().lastPathComponent
            let mappings = try StoryTavernPluginMapper.importJSON(data, fallbackName: fallbackName)
            guard mappings.count == 1 else { throw StoryPluginInstallError.multipleItems }
            if let first = mappings.first {
                return .init(spec: first.spec, sourceURL: url.absoluteString, version: nil,
                             unmappedFeatures: first.unmappedFeatures, isManifestPlugin: false, matchedBuiltinSuite: nil,
                             format: first.format, scriptButtons: first.scriptButtons, info: first.info)
            }
            throw URLError(.cannotDecodeContentData)
        }
        throw URLError(.badURL)
    }

    private struct Manifest: Decodable {
        let js: String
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
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 20
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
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
