import Foundation

/// Address exported modules under the directory shape expected by Tavern
/// extensions. The digest separates two installed packages with the same name.
public struct StoryTavernBundleMount: Sendable {
    public static let scheme = "yuejing-st"
    public let root: String

    public init(_ bundle: StoryPluginBundleStorage.Bundle) {
        let digest = StoryPluginBundleStorage.pluginDigest(for: bundle.pluginID)
        var base = "\(Self.scheme)://bundle/\(digest)/"
        // A bundle with shared code above the manifest needs its common
        // ancestor intact, so its cross-directory imports keep resolving.
        if (bundle.manifestRoot ?? "").isEmpty,
           let folder = bundle.extensionFolder, let encoded = Self.component(folder) {
            base += "scripts/extensions/third-party/\(encoded)/"
        }
        root = base
    }

    private static func component(_ value: String) -> String? {
        guard !value.isEmpty, value != ".", value != "..",
              !value.contains("/"), !value.contains("\\"), !value.contains("\0") else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed)
    }

    public func address(_ path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        let decoded = parts.compactMap { Self.component(String($0)) }
        guard !parts.isEmpty, decoded.count == parts.count else { return nil }
        return root + decoded.joined(separator: "/")
    }

    /// Read only names that belong to the requested package. The custom scheme
    /// never fetches a missing entry from a remote site or a neighboring bundle.
    public func path(for url: URL) -> String? {
        let plain = url.absoluteString.prefix { $0 != "?" && $0 != "#" }
        guard plain.hasPrefix(root) else { return nil }
        let pieces = plain.dropFirst(root.count).split(separator: "/", omittingEmptySubsequences: false)
        var result = [String]()
        for part in pieces {
            guard let value = String(part).removingPercentEncoding, Self.component(value) != nil else { return nil }
            result.append(value)
        }
        return result.isEmpty ? nil : result.joined(separator: "/")
    }
}
