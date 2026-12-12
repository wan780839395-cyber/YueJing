import Foundation

/// Discover local resources referenced by a manifest's source without evaluating
/// code. Only literal relative assets under the same extension directory qualify.
enum StoryTavernBundleAssets {
    private static let js = try! NSRegularExpression(pattern: #"(?s)//[^\r\n]*|/\*.*?\*/|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|\x60(?:\\.|[^\x60\\])*\x60|\brenderExtensionTemplate(?:Async)?\s*\(\s*[^,()]+\s*,\s*['"\x60]([^'"\x60]+)['"\x60]|(?:\bfetch|\bnew\s+URL|\$\.(?:get|getJSON))\s*\(\s*['"\x60]([^'"\x60]+)['"\x60]"#)
    private static let css = try! NSRegularExpression(pattern: #"(?is)/\*.*?\*/|(?:url\(\s*|@import\s+)['"]?([^)'"\s]+)"#)
    private static let html = try! NSRegularExpression(pattern: #"(?is)<!--.*?-->|(?:src|href|poster)\s*=\s*['"]([^'"]+)['"]"#)
    private static let types: Set<String> = [
        "css", "json", "html", "htm", "hbs", "handlebars", "txt", "jpg", "jpeg", "gif", "png",
        "svg", "webp", "avif", "woff", "woff2", "ttf", "otf", "ico"
    ]

    static func references(_ text: String, source: URL, manifest: URL, aliases: [String]) -> [URL] {
        let regex: NSRegularExpression
        switch source.pathExtension.lowercased() {
        case "css": regex = css
        case "html", "htm", "hbs", "handlebars": regex = html
        case "js", "mjs", "": regex = js
        default: return []
        }
        let root = manifest.deletingLastPathComponent()
        let rootPath = root.path == "/" ? "/" : root.path + "/"
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let reference = (1..<match.numberOfRanges).compactMap({ index -> Int? in
                match.range(at: index).location == NSNotFound ? nil : index
            }).first, let span = Range(match.range(at: reference), in: text) else { return nil }
            // The local mount serves the same stored path for cache-busted
            // and fragment references. Never forward their parameters.
            var name = String(text[span].prefix { $0 != "?" && $0 != "#" })
            guard !name.isEmpty, !name.contains(":"), !name.contains("$"), !name.contains("{"),
                  !name.contains("\\") else { return nil }
            var base = source
            if regex === js && reference == 1 {
                base = manifest
                if (name as NSString).pathExtension.isEmpty { name += ".html" }
            }
            while name.hasPrefix("./") { name.removeFirst(2) }
            if name.hasPrefix("/scripts/extensions/") || name.hasPrefix("scripts/extensions/") {
                let parts = name.split(separator: "/").dropFirst(2)
                let path = parts.first == "third-party" ? parts.dropFirst() : parts
                guard let rawFolder = path.first, let folder = String(rawFolder).removingPercentEncoding,
                      !folder.isEmpty, folder != ".", folder != "..", !folder.contains("/"), !folder.contains("\\"),
                      aliases.contains(where: { $0.caseInsensitiveCompare(folder) == .orderedSame }) else { return nil }
                name = path.dropFirst().joined(separator: "/")
                base = manifest
            }
            guard !name.hasPrefix("/"), let url = StoryTavernRemoteInstaller.resourceURL(name, relativeTo: base)?.standardized,
                  url.scheme == manifest.scheme, url.host == manifest.host, url.port == manifest.port,
                  url.user == nil, url.password == nil, url.path.hasPrefix(rootPath),
                  types.contains(url.pathExtension.lowercased()) else { return nil }
            return url
        }
    }

    /// Templates and images can reference further styles or images. Retain the
    /// module graph even when an optional image is absent and report partial assets.
    static func collect(
        initial: [URL], manifest: URL, aliases: [String], files: [String: Data],
        usedBytes: Int, fetch: StoryTavernRemoteInstaller.Fetch
    ) async throws -> (extra: [String: Data], missing: Int) {
        var queue = initial
        var cursor = 0
        var seen = Set(files.keys)
        var extra: [String: Data] = [:]
        var total = usedBytes
        var missing = 0
        while cursor < queue.count {
            try Task.checkCancellation()
            let item = queue[cursor]
            cursor += 1
            guard seen.insert(item.path).inserted else { continue }
            do {
                let data = try await fetch(item)
                try Task.checkCancellation()
                guard data.count <= StoryPluginBundleStorage.maxBundleBytes - total else {
                    throw URLError(.dataLengthExceedsMaximum)
                }
                if ["html", "htm", "hbs", "handlebars", "css"].contains(item.pathExtension.lowercased()) {
                    guard let text = String(data: data, encoding: .utf8) else { throw URLError(.cannotDecodeContentData) }
                    queue.append(contentsOf: references(text, source: item, manifest: manifest, aliases: aliases))
                }
                extra[item.path] = data
                total += data.count
            } catch {
                try Task.checkCancellation()
                if error is CancellationError || (error as? URLError)?.code == .cancelled
                    || (error as? URLError)?.code == .dataLengthExceedsMaximum { throw error }
                missing += 1
            }
        }
        return (extra, missing)
    }
}
