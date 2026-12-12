import Foundation

/// A server origin or subdirectory supplied by the reader. Never append a query,
/// authorization, session ID or any other data from the local conversation.
public struct StoryTavernServerAddress: Identifiable, Equatable, Sendable {
    public let url: URL
    public var id: String { url.absoluteString }
    public var usesHTTP: Bool { url.scheme?.lowercased() == "http" }

    public init?(_ input: String) {
        let raw = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.contains("\\"), !raw.contains(where: \.isWhitespace),
              let parsed = URLComponents(string: raw),
              let scheme = parsed.scheme?.lowercased(), ["http", "https"].contains(scheme),
              parsed.host?.isEmpty == false, parsed.user == nil, parsed.password == nil,
              parsed.query == nil, parsed.fragment == nil, let url = parsed.url else { return nil }
        self.url = url
    }
}
