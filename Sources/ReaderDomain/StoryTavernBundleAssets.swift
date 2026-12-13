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
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let reference = (1..<match.numberOfRanges).first(where: { match.range(at: $0).location != NSNotFound }),
                  let span = Range(match.range(at: reference), in: text) else { return nil }
            let template = regex === js && reference == 1
            var name = String(text[span].prefix { $0 != "?" && $0 != "#" })
            if template && (name as NSString).pathExtension.isEmpty { name += ".html" }
            guard let url = localURL(name, source: template ? manifest : source, manifest: manifest, aliases: aliases),
                  types.contains(url.pathExtension.lowercased()) else { return nil }
            return url
        }
    }

    // A srcdoc/Blob document cannot resolve a server-root URL through
    // window.fetch. Capture only real attributes on resource-bearing tags.
    private static let tag = try! NSRegularExpression(
        pattern: #"(?is)<!--.*?-->|<(script|link|iframe|img|source|video|audio|track|embed)(?=[\s/>])[^<>]*+>"#
    )
    private static let attribute = try! NSRegularExpression(
        pattern: #"(?is)\s+([a-z][\w:.-]*)\s*=\s*(?:\\?"([^"<>]*?)\\?"|\\?'([^'<>]*?)\\?'|([^\s"'<>\x60=]+))"#
    )
    private static let scriptTypes: Set<String> = [
        "", "module", "text/javascript", "application/javascript", "text/ecmascript", "application/ecmascript"
    ]

    struct PageLink {
        let span: NSRange
        let target: URL
        let script: Bool
        let needsAddress: Bool
    }

    static func pageLinks(_ text: String, source: URL, manifest: URL, aliases: [String]) -> [PageLink] {
        let embedded: Bool
        switch source.pathExtension.lowercased() {
        case "js", "mjs", "": embedded = true
        case "html", "htm", "hbs", "handlebars": embedded = false
        default: return []
        }
        guard text.utf8.contains(60) else { return [] }
        let matches = tag.matches(in: text, range: NSRange(text.startIndex..., in: text))
        let tags = embedded ? StoryTavernModuleSyntax.literalMarkup(in: text, candidates: matches) : matches
        var links: [PageLink] = []
        for tag in tags {
            guard let kindRange = Range(tag.range(at: 1), in: text), let tagRange = Range(tag.range, in: text) else { continue }
            let kind = text[kindRange].lowercased()
            let markup = String(text[tagRange])
            let script = kind == "script"
            var seen: Set<String> = []
            var module = false
            var stylesheet = false
            var targets: [(NSRange, Substring)] = []
            for match in attribute.matches(in: markup, range: NSRange(markup.startIndex..., in: markup)) {
                guard let keyRange = Range(match.range(at: 1), in: markup),
                      let index = (2...4).first(where: { match.range(at: $0).location != NSNotFound }),
                      let range = Range(match.range(at: index), in: markup) else { continue }
                let key = markup[keyRange].lowercased()
                guard seen.insert(key).inserted else { continue }
                if script && key == "type" {
                    let type = markup[range].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    // Data blocks, JSON and templates are not executable page scripts.
                    if !scriptTypes.contains(type) { targets.removeAll(); break }
                    module = type == "module"
                } else if kind == "link" && key == "rel" {
                    stylesheet = markup[range].lowercased() == "stylesheet"
                } else if key == (kind == "link" ? "href" : "src") || (kind == "video" && key == "poster") {
                    targets.append((match.range(at: index), markup[range]))
                }
            }
            for (span, value) in targets {
                // Preserve the authored query and fragment on the local
                // address. The fetch is for the file path alone.
                let raw = String(value.prefix { $0 != "?" && $0 != "#" })
                let name = embedded ? raw.replacingOccurrences(of: "\\/", with: "/") : raw
                // Never replace a versioned, integrity-checked, module or
                // parameterized distribution with a different build.
                if (script || stylesheet), !module, !seen.contains("integrity"), raw.count == value.count,
                   let builtin = StoryTavernFrameLibrary.address(for: name, script: script) {
                    let absolute = NSRange(location: tag.range.location + span.location, length: span.length)
                    links.append(.init(span: absolute, target: builtin, script: script, needsAddress: true))
                    continue
                }
                guard let url = localURL(name, source: source, manifest: manifest, aliases: aliases) else { continue }
                let ext = url.pathExtension.lowercased()
                guard script ? (ext == "js" || ext == "mjs") : types.contains(ext) else { continue }
                // Relative URLs in file-backed HTML already resolve at the
                // mounted page. Keep those original bytes intact.
                let needsAddress = embedded || name.hasPrefix("/scripts/extensions/") ||
                    name.hasPrefix("scripts/extensions/") || name.hasPrefix("./scripts/extensions/")
                links.append(.init(span: NSRange(location: tag.range.location + span.location, length: raw.utf16.count),
                                   target: url, script: script, needsAddress: needsAddress))
            }
        }
        return links
    }

    private static func localURL(_ raw: String, source: URL, manifest: URL, aliases: [String]) -> URL? {
        let root = manifest.deletingLastPathComponent().standardized.path
        let rootPath = root.hasSuffix("/") ? root : root + "/"
        guard !raw.isEmpty, !raw.contains(":"), !raw.contains("$"), !raw.contains("{"),
              !raw.contains("\\"), raw.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        var name = raw
        var base = source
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
        // URL.standardized clamps extra parents at a website root. Check
        // each component before resolving, including a root-level manifest.
        let directory = base.deletingLastPathComponent().standardized.path
        let relative = directory == root ? "" : String(directory.dropFirst(rootPath.count))
        var depth = relative.split(separator: "/").count
        for token in name.split(separator: "/") {
            if token == ".." {
                guard depth > 0 else { return nil }
                depth -= 1
            } else if token != "." {
                depth += 1
            }
        }
        guard !name.hasPrefix("/"), let url = StoryTavernRemoteInstaller.resourceURL(name, relativeTo: base)?.standardized,
              url.scheme == manifest.scheme, url.host == manifest.host, url.port == manifest.port,
              url.user == nil, url.password == nil, url.path.hasPrefix(rootPath),
              !url.path.dropFirst(rootPath.count).split(separator: "/").contains(where: {
                  ["server", "server-plugins"].contains($0.lowercased())
              }) else { return nil }
        return url
    }
}
