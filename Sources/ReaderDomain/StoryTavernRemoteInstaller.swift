import Foundation

public struct StoryTavernRemoteInstallResult: Sendable {
    public let spec: StoryDeclarativePluginSpec
    /// The resolved URL of the spec, manifest or standalone script (not a manifest's JS entry).
    public let sourceURL: String
    public let version: String?
    public let unmappedFeatures: [String]
    public let isManifestPlugin: Bool
    public let matchedBuiltinSuite: String?
}

public typealias StoryRemotePluginInstallResult = StoryTavernRemoteInstallResult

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
        let isPluginFile = ["json", "js"].contains(url.pathExtension.lowercased())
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
            if let spec = try decodeSpec(data) {
                return .init(spec: spec, sourceURL: url.absoluteString, version: nil, unmappedFeatures: [], isManifestPlugin: false, matchedBuiltinSuite: nil)
            }
            let text = try utf8(data)
            if url.pathExtension.lowercased() == "js" {
                let mapping = StoryTavernPluginMapper.map(manifestJSON: nil, scriptSource: text)
                return .init(spec: mapping.spec, sourceURL: url.absoluteString, version: nil,
                             unmappedFeatures: mapping.unmappedFeatures, isManifestPlugin: false, matchedBuiltinSuite: nil)
            }
            let manifest = try JSONDecoder().decode(Manifest.self, from: data)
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
                         matchedBuiltinSuite: matchesSuite ? "小白X 兼容套件" : nil)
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

    private static func decodeSpec(_ data: Data) throws -> StoryDeclarativePluginSpec? {
        let decoder = JSONDecoder()
        if let spec = try? decoder.decode(StoryDeclarativePluginSpec.self, from: data) { return spec }
        // Remote declarative specs may omit enabled; preserve any explicit choice and the local Codable format.
        guard var json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              json["rules"] != nil, json["id"] != nil, json["enabled"] == nil else { return nil }
        json["enabled"] = true
        return try decoder.decode(StoryDeclarativePluginSpec.self, from: JSONSerialization.data(withJSONObject: json))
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
