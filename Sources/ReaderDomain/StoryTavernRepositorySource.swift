import Foundation

public extension StoryTavernRemoteInstaller {
    /// Explicit URL installations may resolve an unqualified public GitHub repository
    /// against its actual default branch. Pure mapping and ZIP imports never use this API.
    static func prepareForURLInstallation(
        from input: String, fetch: Fetch = defaultFetch
    ) async throws -> [StoryRemotePluginInstallResult] {
        let source = try await repositorySource(input, fetch: fetch)
        try Task.checkCancellation()
        let requested = resourceURL(input.trimmingCharacters(in: .whitespacesAndNewlines))
        return try await prepareForOpenHost(from: source, including: [], standaloneURL: requested, fetch: fetch)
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
