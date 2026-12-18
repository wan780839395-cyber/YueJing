import CryptoKit
import Foundation

/// A user-selected standalone browser build, stored as a disabled plugin.
public struct StoryTavernLibrary: Codable, Sendable, Equatable {
    public enum Style: String, CaseIterable, Sendable, Codable {
        case classic, defaultExport, namedExport, namespace
    }
    public enum Failure: Error, LocalizedError {
        case unreadable, oversized, name, symbol
        public var errorDescription: String? {
            switch self {
            case .unreadable: "请选择本机可读的 UTF-8 单文件浏览器库（.js 或 .mjs）。"
            case .oversized: "这个文件超出扩展资源包的大小预算。"
            case .name: "请填写有效的共享库名。"
            case .symbol: "请填写脚本实际提供的全局名称或导出名称。"
            }
        }
    }

    public let name: String
    public let style: Style
    public let symbol: String?
    public var id: String { Self.prefix + name }
    private static let prefix = "yj-shared-library::"
    public static func isLibrary(_ id: String) -> Bool { id.hasPrefix(prefix) }

    /// Installed with the App. The same names can still be overridden per page.
    public static let bundled = "lodash Fuse DOMPurify hljs localforage Handlebars css Bowser DiffMatchPatch Readability isProbablyReaderable SVGInject showdown moment seedrandom Popper droll morphdom slideToggle chalk yaml chevrotain gzipSync gzip sha256 marked JSON5 Zod JSZip dayjs React ReactDOM Vue jQuery"
        .split(separator: " ").map(String.init)
    public static let suggestions = bundled

    /// Applies to the main document, not to dependencies of a child frame.
    public static func providesInHost(_ name: String) -> Bool {
        bundled.contains(name) || ["_", "lodash / _", "YAML", "diff_match_patch", "$", "toastr", "Cropper", "zod"].contains(name)
    }

    // Hints for the workshop, never a reason to install, enable, or reject a
    // package. Bundles can also provide their own globals. Skip comments, literal
    // code examples, and lookalike object properties when collecting these uses.
    private static let sharedCalls = try! NSRegularExpression(
        pattern: #"(?<![\w$])(?:_\s*\.\s*(?:debounce|throttle|cloneDeep|isEqual|merge|groupBy|uniqBy)|Popper\s*\.\s*createPopper|hljs\s*\.\s*highlight(?:Element|Block|Auto)?)\s*\("#
    )

    static func referencedNames(in source: String) -> [String] {
        let matches = sharedCalls.matches(in: source, range: NSRange(source.startIndex..., in: source))
        let text = source as NSString
        let names: Set<String> = Set(StoryTavernModuleSyntax.code(in: source, candidates: matches).compactMap { match in
            switch text.character(at: match.range.location) {
            case 95: return "lodash"
            case 80: return "Popper"
            case 104: return "hljs"
            default: return nil
            }
        })
        return suggestions.filter(names.contains)
    }

    public static func suggestedName(for filename: String) -> String? {
        let stem = filename.lowercased().split(whereSeparator: { ".-@".contains($0) }).first.map(String.init)
        if stem == "purify" { return "DOMPurify" }
        if stem == "highlight" { return "hljs" }
        return suggestions.first { $0.lowercased() == stem }
    }

    public static func suggestedGlobal(for name: String) -> String {
        switch name {
        case "lodash": "_"
        case "DiffMatchPatch": "diff_match_patch"
        case "yaml": "YAML"
        case "zod": "Zod"
        default: name
        }
    }

    public init(name: String, style: Style, symbol: String = "") throws {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines)
        func valid(_ value: String) -> Bool {
            value.range(of: #"^[a-zA-Z_$][a-zA-Z0-9_$]*\z"#, options: .regularExpression) != nil &&
                !["__proto__", "constructor", "prototype", "then"].contains(value)
        }
        guard valid(key), key != "default", key != "initLibraryShims" else { throw Failure.name }
        self.name = key
        self.style = style
        switch style {
        case .classic, .namedExport:
            let custom = symbol.trimmingCharacters(in: .whitespacesAndNewlines)
            let provided = custom.isEmpty ? (style == .classic ? Self.suggestedGlobal(for: key) : key) : custom
            guard valid(provided) else { throw Failure.symbol }
            self.symbol = provided
        case .defaultExport, .namespace:
            self.symbol = nil
        }
    }

    public struct File: Sendable {
        public let digest: String
        public let data: Data
        private let source: String

        public init(data: Data) throws {
            guard data.count <= StoryPluginBundleStorage.maxBundleBytes else { throw Failure.oversized }
            guard let text = String(data: data, encoding: .utf8), !text.utf8.contains(0),
                  let first = text.first(where: { !$0.isWhitespace && $0 != "\u{FEFF}" }),
                  first != "<" else { throw Failure.unreadable }
            self.data = data
            source = text
            digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }

        public static func read(_ url: URL) async throws -> Self {
            try Task.checkCancellation()
            guard url.isFileURL, ["js", "mjs"].contains(url.pathExtension.lowercased()) else { throw Failure.unreadable }
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            guard let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true else { throw Failure.unreadable }
            if let length = values.fileSize, length > StoryPluginBundleStorage.maxBundleBytes { throw Failure.oversized }
            guard let bytes = try? Data(contentsOf: url) else { throw Failure.unreadable }
            try Task.checkCancellation()
            let file = try Self(data: bytes)
            try Task.checkCancellation()
            return file
        }

        public func package(_ library: StoryTavernLibrary) -> (spec: StoryDeclarativePluginSpec, bundle: StoryPluginBundleStorage.Bundle) {
            let spec = StoryDeclarativePluginSpec(id: library.id, name: "共享库 · " + library.name, enabled: false,
                                                  tools: [], rules: [], scriptSource: source)
            var bundle = StoryPluginBundleStorage.Bundle(pluginID: spec.id, entryPath: "library.js", files: ["library.js": data])
            bundle.library = library
            return (spec, bundle)
        }
    }
}
