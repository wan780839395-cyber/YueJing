import Foundation

public enum StoryTavernEcosystem {
    public enum ExternalHostKind: String, Sendable, Equatable {
        case tavernHelper
        case littleWhiteBox

        public var coexistenceNote: String {
            switch self {
            case .tavernHelper:
                "已与阅境内置酒馆助手宿主自动协同，按钮与持久化事件互不冲突。"
            case .littleWhiteBox:
                "已与阅境内置前端卡片与变量套件自动去重协同，避免预设定时任务重复触发。"
            }
        }
    }

    public static func detectExternalHost(
        id: String,
        name: String,
        sourceURL: String? = nil,
        hasScriptOrBundle: Bool = true
    ) -> ExternalHostKind? {
        guard hasScriptOrBundle else { return nil }
        let haystack = [id, name, sourceURL ?? ""].joined(separator: " ").lowercased()
        if haystack.contains("littlewhitebox") || haystack.contains("xiaobaix") || haystack.contains("小白x") {
            return .littleWhiteBox
        }
        if haystack.contains("js-slash-runner") || haystack.contains("酒馆助手") || haystack.contains("tavern_helper") {
            return .tavernHelper
        }
        return nil
    }

    public static func hasExternalLittleWhiteBox(in specs: [StoryDeclarativePluginSpec]) -> Bool {
        specs.contains { spec in
            guard spec.enabled,
                  let script = spec.scriptSource?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !script.isEmpty else { return false }
            return detectExternalHost(id: spec.id, name: spec.name, hasScriptOrBundle: true) == .littleWhiteBox
        }
    }
}

public extension StoryTavernRemoteInstaller {
    /// Explicit URL installations may resolve an unqualified public GitHub repository
    /// against its actual default branch. Pure mapping and ZIP imports never use this API.
    static func prepareForURLInstallation(
        from input: String,
        useArchiveFastPath: Bool = false,
        fetch: Fetch = defaultFetch
    ) async throws -> [StoryRemotePluginInstallResult] {
        let source = try await repositorySource(input, fetch: fetch)
        try Task.checkCancellation()
        if useArchiveFastPath, let fast = try await prepareFromGitHubArchiveIfAvailable(
            originalInput: input, resolvedSource: source, fetch: fetch
        ) {
            return fast
        }
        let requested = resourceURL(input.trimmingCharacters(in: .whitespacesAndNewlines))
        return try await prepareForOpenHost(from: source, including: [], standaloneURL: requested, fetch: fetch)
    }

    /// Download a public GitHub repository once via `codeload.github.com` ZIP archive
    /// and unpack through `StoryTavernLocalPackage` instead of issuing hundreds of raw HTTP calls.
    /// Returns `nil` on any non-cancellation error so callers transparently fall back to raw fetch.
    internal static func prepareFromGitHubArchiveIfAvailable(
        originalInput: String,
        resolvedSource: String,
        fetch: Fetch
    ) async throws -> [StoryRemotePluginInstallResult]? {
        let plain = originalInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let originalURL = resourceURL(plain),
              originalURL.host?.lowercased() == "github.com" else { return nil }
        let origParts = originalURL.path.split(separator: "/").map(String.init)
        guard origParts.count == 2 || (origParts.count == 4 && origParts[2] == "tree") else { return nil }
        let owner = origParts[0]
        let repo = origParts[1].hasSuffix(".git") ? String(origParts[1].dropLast(4)) : origParts[1]
        guard validRepositoryComponent(owner), validRepositoryComponent(repo) else { return nil }

        var candidateRefs: [String] = []
        if let resolvedURL = URL(string: resolvedSource),
           resolvedURL.host?.lowercased() == "raw.githubusercontent.com" {
            let parts = resolvedURL.path.split(separator: "/").map(String.init)
            if parts.count >= 4 { candidateRefs.append(parts[2]) }
        }
        if candidateRefs.isEmpty {
            if origParts.count == 4 { candidateRefs.append(origParts[3]) }
            else { candidateRefs.append(contentsOf: ["main", "master"]) }
        }

        for ref in candidateRefs {
            try Task.checkCancellation()
            var archiveComponents = URLComponents()
            archiveComponents.scheme = "https"
            archiveComponents.host = "codeload.github.com"
            archiveComponents.path = isCommitID(ref)
                ? "/\(owner)/\(repo)/zip/\(ref)"
                : "/\(owner)/\(repo)/zip/refs/heads/\(ref)"
            guard let archiveURL = archiveComponents.url else { continue }
            do {
                let zipBytes = try await fetch(archiveURL)
                try Task.checkCancellation()
                guard zipBytes.count >= 4,
                      zipBytes[0] == 0x50, zipBytes[1] == 0x4B,
                      zipBytes[2] == 0x03, zipBytes[3] == 0x04 else { continue }
                let tempURL = FileManager.default.temporaryDirectory
                    .appendingPathComponent("yj-gh-ext-\(UUID().uuidString).zip")
                try zipBytes.write(to: tempURL, options: .atomic)
                defer { try? FileManager.default.removeItem(at: tempURL) }
                let package = try await StoryTavernLocalPackage.inspect(tempURL)
                guard let chosenManifest = package.manifests.min(by: {
                    let a = $0.split(separator: "/").count
                    let b = $1.split(separator: "/").count
                    return a != b ? a < b : $0 < $1
                }) else { continue }
                let preview = try await package.prepare(manifest: chosenManifest)
                let base = preview.result
                let pinnedSourceURL = "https://raw.githubusercontent.com/\(owner)/\(repo)/\(ref)/manifest.json"
                let wrapped = StoryTavernRemoteInstallResult(
                    spec: base.spec,
                    sourceURL: pinnedSourceURL,
                    version: base.version,
                    unmappedFeatures: base.unmappedFeatures,
                    isManifestPlugin: base.isManifestPlugin,
                    matchedBuiltinSuite: base.matchedBuiltinSuite,
                    format: base.format,
                    scriptButtons: base.scriptButtons,
                    info: base.info,
                    bundle: base.bundle,
                    referencedLibraries: base.referencedLibraries
                )
                return [wrapped]
            } catch {
                try Task.checkCancellation()
                if error is CancellationError || (error as? URLError)?.code == .cancelled { throw error }
                continue
            }
        }
        return nil
    }

    internal static func repositorySource(_ input: String, fetch: Fetch) async throws -> String {
        let plain = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = try resolveURLCandidates(from: plain)
        guard let url = resourceURL(plain), url.host?.lowercased() == "github.com",
              let source = candidates.first, source.host == "raw.githubusercontent.com",
              var parts = URLComponents(url: source, resolvingAgainstBaseURL: false) else { return plain }
        var path = parts.percentEncodedPath.split(separator: "/").map(String.init)
        guard path.count >= 4, validRepositoryComponent(path[0]), validRepositoryComponent(path[1]),
              !isCommitID(path[2]) else { return plain }
        var api = URLComponents()
        api.scheme = "https"
        api.host = "api.github.com"
        api.path = "/repos/\(path[0])/\(path[1])/commits"
        var query = [URLQueryItem(name: "per_page", value: "1")]
        if candidates.count == 1 {
            guard let ref = path[2].removingPercentEncoding else { return plain }
            query.append(.init(name: "sha", value: ref))
        }
        api.queryItems = query
        guard let endpoint = api.url else { return plain }
        struct Commit: Decodable { let sha: String }
        try Task.checkCancellation()
        do {
            let response = try await fetch(endpoint)
            try Task.checkCancellation()
            guard let revision = try JSONDecoder().decode([Commit].self, from: response).first?.sha,
                  isCommitID(revision) else { return plain }
            path[2] = revision
            parts.percentEncodedPath = "/" + path.joined(separator: "/")
            return parts.url?.absoluteString ?? plain
        } catch {
            try Task.checkCancellation()
            if error is CancellationError || (error as? URLError)?.code == .cancelled { throw error }
            // Raw remains usable on hosts where the public commits API is rate-limited.
            // The receipt distinguishes this case from a pinned import.
            return plain
        }
    }

    private static func validRepositoryComponent(_ text: String) -> Bool {
        !text.isEmpty && text != "." && text != ".." &&
            text.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
                || $0 == 45 || $0 == 46 || $0 == 95 }
    }

    internal static func isCommitID(_ text: String) -> Bool {
        text.utf8.count == 40 && text.utf8.allSatisfy {
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }
    }
}

public extension StoryTavernRemoteInstallResult {
    var repositoryReceipt: String? {
        guard let url = URL(string: sourceURL), url.host?.lowercased() == "raw.githubusercontent.com" else { return nil }
        let parts = url.path.split(separator: "/")
        guard parts.count >= 4 else { return nil }
        let ref = String(parts[2])
        if StoryTavernRemoteInstaller.isCommitID(ref) {
            return "仓库入口固定在提交 \(ref.prefix(12))。"
        }
        return "此地址未锁定仓库提交。需要精确复现时可粘贴指定提交的链接。"
    }
}
