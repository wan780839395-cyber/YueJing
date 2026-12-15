import Foundation

/// Static build output discovered while walking the extension's module graph.
/// Never enumerate a directory, execute a path helper, or fall back to another
/// origin. The caller's fetch may represent an actor-owned ZIP archive.
struct StoryTavernBuildManifest {
    typealias Fetch = StoryTavernRemoteInstaller.Fetch

    enum Failure: LocalizedError, Equatable {
        case invalid, outside, missing(String), unavailableHost(String)

        var errorDescription: String? {
            switch self {
            case .invalid: return "插件构建清单格式不完整，无法确定需要哪些资源。"
            case .outside: return "扩展引用了目录外、服务端或当前不支持的资源。请核对客户端构建包和宿主依赖，已有版本未替换。"
            case .unavailableHost(let name): return "插件依赖酒馆宿主模块「\(name)」，当前版本未提供。请使用兼容的客户端构建包，已有版本未替换。"
            case .missing(let path): return "无法取得插件构建文件「\(path)」，未替换已有版本。"
            }
        }
    }

    struct File: Sendable {
        let url: URL
        let data: Data
    }

    private struct Output: Decodable {
        struct Node: Decodable {
            let file: String?
            let imports: [String]?
            let dynamicImports: [String]?
            let css: [String]?
        }
        let entries: [String: Node]
        let resources: [String: Node]
        let pages: [String]?
    }

    // Skip comments and strings. Recognize a literal fetch, a root asset
    // helper (including a minified alias), and URLs relative to import.meta.
    // Bundlers can wrap a worker URL in a second new URL("" + ...).
    private static let references = try! NSRegularExpression(
        pattern: #"(?s)//[^\r\n]*|/\*.*?\*/|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|\x60(?:\\.|[^\x60\\])*\x60|\bfetch\s*\(\s*(?:([\w$]+(?:\.[\w$]+)*)\s*\(\s*)?['"\x60]([^'"\x60]+)['"\x60](?=\s*[,)])|\bnew\s+(?:Shared)?Worker\s*\(\s*(?:new\s+URL\s*\(\s*["'\x60]{2}\s*\+\s*)?(?:new\s+URL\s*\(\s*)?['"\x60]([^'"\x60]+)['"\x60](?=\s*[,)])|\bnew\s+URL\s*\(\s*['"\x60]([^'"\x60]+)['"\x60]\s*,\s*import\s*\.\s*meta\s*\.\s*url\s*\)"#
    )
    // Also recognise "const entry = new URL(..., import.meta.url); new Worker(entry)".
    // Match the declaration to a consumer in the same block, not the filename or a
    // similarly named variable in another function. The normal URL scanner below
    // still requires a literal and checks the package boundary.
    private static let workerBindings = try! NSRegularExpression(
        pattern: #"(?s)//[^\r\n]*|/\*.*?\*/|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|\x60(?:\\.|[^\x60\\])*\x60|\bconst\s+([A-Za-z_$][\w$]*)\s*=\s*(?=new\s+URL\s*\()|\bnew\s+(?:Shared)?Worker\s*\(\s*([A-Za-z_$][\w$]*)(?:\.href)?(?=\s*[,)])|([{}])"#
    )

    private static func boundWorkerURLs(in text: String, range: NSRange) -> Set<Int> {
        guard text.contains("Worker"), text.contains("const") else { return [] }
        let source = text as NSString
        var blocks: [[String: Int]] = [[:]]
        var locations = Set<Int>()
        workerBindings.enumerateMatches(in: text, range: range) { match, _, stop in
            if Task.isCancelled { stop.pointee = true; return }
            guard let match else { return }
            let block = blocks.count - 1
            if match.range(at: 1).location != NSNotFound {
                blocks[block][source.substring(with: match.range(at: 1))] = NSMaxRange(match.range)
            } else if match.range(at: 2).location != NSNotFound,
                      let offset = blocks[block][source.substring(with: match.range(at: 2))] {
                locations.insert(offset)
            } else if match.range(at: 3).location != NSNotFound {
                if source.substring(with: match.range(at: 3)) == "{" { blocks.append([:]) }
                else if block > 0 { blocks.removeLast() }
            }
        }
        return locations
    }

    private static let scripts: Set<String> = ["js", "mjs"]
    private let manifest: URL
    private let prefix: String
    private var examined = Set<String>()
    private var restricted = Set<String>()
    private var workers = Set<String>()
    private(set) var workerEntries = Set<String>()
    private(set) var workerAliases: [String: Set<String>] = [:]
    private(set) var missingOptional = Set<String>()
    private(set) var requestsManifest = false

    init(manifest: URL) {
        self.manifest = manifest
        let root = manifest.deletingLastPathComponent().standardized.path
        prefix = root.hasSuffix("/") ? root : root + "/"
    }

    func isWorker(_ source: URL) -> Bool { workers.contains(source.path) }

    /// Diagnostic only, after resolution has failed. Never display arbitrary
    /// module paths. Match the public scripts imported by Tavern 1.19.1 at
    /// /scripts or relative to /scripts/extensions/third-party/<extension>/.
    func rejectedImport(_ reference: String, from source: URL, fallback: any Error) -> any Error {
        guard !isWorker(source), source.path.hasPrefix(prefix) else { return fallback }
        let depth = source.path.dropFirst(prefix.count).split(separator: "/").dropLast().count
        let parent = String(repeating: "../", count: depth + 3)
        let path = reference.prefix { $0 != "?" && $0 != "#" }
        guard let name = [
            "action-loader-slashcommands.js", "backgrounds.js", "browser-fixes.js", "char-data.js",
            "chat-templates.js", "filters.js", "instruct-mode.js", "kai-settings.js", "keyboard.js",
            "logit-bias.js", "logprobs.js", "nai-settings.js", "request-compression.js", "scrapers.js",
            "secrets.js", "sysprompt.js", "textgen-models.js", "textgen-settings.js"
        ].first(where: { path == "/scripts/" + $0 || path == parent + $0 || path == parent + "../scripts/" + $0 })
        else { return fallback }
        return Failure.unavailableHost(name)
    }

    /// A script declared inside a page can import other local modules,
    /// including across asset folders within this extension.
    mutating func registerPageScript(_ url: URL) throws {
        guard owns(url), Self.scripts.contains(url.pathExtension.lowercased()) else { throw Failure.outside }
        restricted.insert(url.path)
    }

    /// Called after host imports have been projected. A declared module may
    /// traverse from one output folder to another, but not escape the plugin.
    mutating func registerImport(_ target: URL, from source: URL) throws {
        guard restricted.contains(source.path) else { return }
        guard owns(target), ["", "js", "mjs", "json", "css"].contains(target.pathExtension.lowercased()) else {
            throw Failure.outside
        }
        restricted.insert(target.path)
        if isWorker(source) { workers.insert(target.path) }
    }

    private func owns(_ url: URL) -> Bool {
        let url = url.standardized
        guard url.scheme == manifest.scheme, url.host == manifest.host, url.port == manifest.port,
              url.user == nil, url.password == nil, url.path.hasPrefix(prefix),
              !url.path.contains("\\"), !url.path.contains("\0") else { return false }
        let components = url.path.dropFirst(prefix.count).split(separator: "/").dropLast()
        return !components.contains { ["server", "server-plugins"].contains($0.lowercased()) }
    }

    private func resolve(_ path: String, base: URL, types: Set<String>, fromSource: Bool = false) throws -> URL {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        let forbidden = CharacterSet(charactersIn: ":\\/?#%").union(.controlCharacters)
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("${"),
              parts.allSatisfy({ part in
                  guard let decoded = String(part).removingPercentEncoding else { return false }
                  return !decoded.isEmpty && (fromSource || decoded != "..") &&
                      decoded.rangeOfCharacter(from: forbidden) == nil
              }),
              let url = StoryTavernRemoteInstaller.resourceURL(path, relativeTo: base)?.standardized,
              owns(url), types.contains(url.pathExtension.lowercased()) else { throw Failure.outside }
        return url
    }

    private func members(_ bytes: Data, at url: URL, required: Bool) throws -> [URL]? {
        // A web-app icon manifest or other fetched settings are ordinary
        // assets, not a reason to enumerate or reject the extension.
        guard let output = try? JSONDecoder().decode(Output.self, from: bytes) else {
            if !required {
                let object = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any]
                if object?["entries"] == nil || object?["resources"] == nil { return nil }
            }
            throw Failure.invalid
        }
        guard !output.entries.isEmpty || !output.resources.isEmpty else { throw Failure.invalid }
        var targets: [URL] = []
        func visit(_ node: Output.Node, path: String) throws {
            try Task.checkCancellation()
            targets.append(try resolve(path, base: url, types: Self.scripts))
            for paths in [node.imports, node.dynamicImports] {
                for path in paths ?? [] {
                    try Task.checkCancellation()
                    targets.append(try resolve(path, base: url, types: Self.scripts))
                }
            }
            for path in node.css ?? [] {
                try Task.checkCancellation()
                targets.append(try resolve(path, base: url, types: ["css"]))
            }
        }
        for node in output.entries.values {
            guard let path = node.file else { throw Failure.invalid }
            try visit(node, path: path)
        }
        for (path, node) in output.resources { try visit(node, path: path) }
        // Page paths belong to the extension, not the nested build folder.
        for path in output.pages ?? [] {
            try Task.checkCancellation()
            targets.append(try resolve(path, base: manifest, types: ["html", "htm"]))
        }
        return targets
    }

    mutating func additions(
        in text: String, source: URL, files: [String: Data], cssPath: String?,
        usedBytes: Int, fetch: Fetch
    ) async throws -> [File] {
        guard text.contains("manifest.json") || text.contains("Worker") || text.contains("worker") else { return [] }
        try Task.checkCancellation()
        var remaining = StoryPluginBundleStorage.maxBundleBytes - usedBytes
        var added: [File] = []
        var pending: [String: URL] = [:]
        let range = NSRange(text.startIndex..., in: text)
        let boundWorkers = Self.boundWorkerURLs(in: text, range: range)
        try Task.checkCancellation()
        for match in Self.references.matches(in: text, range: range) {
            try Task.checkCancellation()
            guard let slot = (2...4).first(where: { match.range(at: $0).location != NSNotFound }),
                  let span = Range(match.range(at: slot), in: text) else { continue }
            // A cache key or fragment is not part of the stored path. Do
            // not copy it into a request, an alias, or an error message.
            let path = String(text[span].prefix { $0 != "?" && $0 != "#" })
            if path.contains("${") { continue }
            let leaf = (path as NSString).lastPathComponent.lowercased()
            let workerURL = slot == 4 && (boundWorkers.contains(match.range.location) || leaf.contains("worker"))
            if (slot == 3 || workerURL) && Self.scripts.contains((leaf as NSString).pathExtension) {
                let worker = try resolve(path, base: source, types: Self.scripts, fromSource: true)
                workerEntries.insert(worker.path)
                // Only a directly quoted argument needs an alias. In
                // new Worker(new URL(...)), the browser supplies an absolute
                // URL which already identifies both the package and module.
                if slot == 3, let matchSpan = Range(match.range, in: text),
                   let open = text[matchSpan.lowerBound..<span.lowerBound].firstIndex(of: "("),
                   text[text.index(after: open)..<span.lowerBound]
                    .trimmingCharacters(in: .whitespacesAndNewlines).count == 1 {
                    workerAliases[path, default: []].insert(worker.path)
                }
                workers.insert(worker.path)
                restricted.insert(worker.path)
                pending[worker.path] = worker
                continue
            }
            guard slot != 3, leaf == "manifest.json" || leaf.hasSuffix("-manifest.json") else { continue }
            let required = match.range(at: 1).location != NSNotFound
            let url: URL
            do { url = try resolve(path, base: required ? manifest : source, types: ["json"], fromSource: !required) }
            catch {
                if required { throw error }
                continue
            }
            if url.path == manifest.standardized.path {
                requestsManifest = true
                continue
            }
            if missingOptional.contains(url.path), required { throw Failure.missing(String(url.path.dropFirst(prefix.count))) }
            guard examined.insert(url.path).inserted else { continue }
            let data: Data
            if let existing = files[url.path] {
                data = existing
            } else {
                do { data = try await Self.read(url, prefix: prefix, fetch: fetch) }
                catch {
                    if required || Self.mustStop(error) { throw error }
                    missingOptional.insert(url.path)
                    continue
                }
                guard data.count <= remaining else { throw URLError(.dataLengthExceedsMaximum) }
                remaining -= data.count
                added.append(File(url: url, data: data))
            }
            guard let members = try members(data, at: url, required: required) else { continue }
            for member in members {
                try Task.checkCancellation()
                pending[member.path] = member
                restricted.insert(member.path)
            }
        }
        let urls = pending.values.filter { files[$0.path] == nil && $0.path != cssPath }
            .sorted { $0.path < $1.path }
        if !urls.isEmpty {
            let downloads = Downloads(urls: urls, prefix: prefix, remaining: remaining)
            let width = max(1, URLSessionConfiguration.ephemeral.httpMaximumConnectionsPerHost)
            try await downloads.run(min(urls.count, width), fetch: fetch)
            try Task.checkCancellation()
            let batch = await downloads.files
            added.append(contentsOf: batch.sorted { $0.url.path < $1.url.path })
        }
        return added
    }

    private static func mustStop(_ error: Error) -> Bool {
        if error is CancellationError { return true }
        if let url = error as? URLError { return url.code == .cancelled || url.code == .dataLengthExceedsMaximum }
        if let package = error as? StoryTavernPackageError {
            if case .missing = package { return false }
            return true
        }
        return false
    }

    private static func read(_ url: URL, prefix: String, fetch: Fetch) async throws -> Data {
        try Task.checkCancellation()
        do {
            let data = try await fetch(url)
            try Task.checkCancellation()
            return data
        } catch {
            try Task.checkCancellation()
            if mustStop(error) || error is StoryTavernPackageError { throw error }
            throw Failure.missing(String(url.path.dropFirst(prefix.count)))
        }
    }

    /// One shared byte counter, one claim per URL. Structured child tasks keep
    /// cancellation attached to the import and don't escape the caller's fetch.
    private actor Downloads {
        let urls: [URL]
        let prefix: String
        var remaining: Int
        var cursor = 0
        var failed = false
        var files: [File] = []

        init(urls: [URL], prefix: String, remaining: Int) {
            self.urls = urls
            self.prefix = prefix
            self.remaining = remaining
        }

        func run(_ width: Int, fetch: Fetch) async throws {
            if width > 1 {
                async let left: Void = run(width / 2, fetch: fetch)
                try await run(width - width / 2, fetch: fetch)
                try await left
                return
            }
            do {
                while !failed && cursor < urls.count {
                    try Task.checkCancellation()
                    let url = urls[cursor]
                    cursor += 1
                    let data = try await StoryTavernBuildManifest.read(url, prefix: prefix, fetch: fetch)
                    guard !failed else { return }
                    guard data.count <= remaining else { throw URLError(.dataLengthExceedsMaximum) }
                    remaining -= data.count
                    files.append(File(url: url, data: data))
                }
            } catch {
                failed = true
                throw error
            }
        }
    }
}
