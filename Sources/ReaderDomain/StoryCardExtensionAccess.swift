import Foundation
import CryptoKit

/// Settings carried by a character card are input data. A permission applies
/// to one field and one active member on one branch, never to another script
/// scope or to another character using the same original PNG.
public struct StoryCardExtensionAccess: Equatable, Sendable {
    public enum Mode: String, CaseIterable, Sendable, Hashable {
        case hidden, read, edit
        public var title: String {
            switch self {
            case .hidden: return "不分享"
            case .read: return "只读"
            case .edit: return "可改本局副本"
            }
        }
    }

    public enum Failure: Error, Equatable { case inaccessible, stale, invalid }

    public let sessionID: UUID
    public let memberID: UUID
    public let sourceID: String?
    public let modes: [String: Mode]
    public let sharesPortrait: Bool
    // Dotted names are outside the permission namespace for extension fields.
    private static let portraitKey = ".yuejing.portrait"

    private static func key(_ id: UUID) -> String { "story.tavern.cardFields." + id.uuidString }
    private var owner: String { memberID.uuidString + ":" + (sourceID ?? "") }

    public init?(session: StorySession, defaults: UserDefaults = .standard) {
        guard !session.isPlayerImpersonation, !session.isNarratorGeneration,
              let memberID = session.speakerID, let card = session.speakerCard else { return nil }
        self.init(sessionID: session.id, memberID: memberID, sourceID: card.sourceID, defaults: defaults)
    }

    init(sessionID: UUID, memberID: UUID, sourceID: String?, defaults: UserDefaults) {
        self.sessionID = sessionID
        self.memberID = memberID
        self.sourceID = sourceID
        let saved = defaults.dictionary(forKey: Self.key(sessionID)) as? [String: [String: String]]
        let id = memberID.uuidString + ":" + (sourceID ?? "")
        sharesPortrait = sourceID != nil && saved?[id]?[Self.portraitKey] == "yes"
        modes = (saved?[id] ?? [:]).compactMapValues(Mode.init(rawValue:))
            .filter { $0.value != .hidden && Self.canShare($0.key) }
    }

    public var fingerprint: String {
        let rights = modes.keys.sorted().flatMap { [$0, modes[$0]?.rawValue ?? ""] }
        let encoded = (try? JSONEncoder().encode([owner, sharesPortrait ? "portrait" : "private"] + rights)) ?? Data()
        return Data(SHA256.hash(data: encoded)).base64EncodedString()
    }

    public static func canShare(_ key: String) -> Bool {
        // Core fields already have their own permissions, origin checks and
        // versioned writers. Do not expose an alternate way to edit them.
        let normalized = key.lowercased().filter(\.isLetter)
        guard !key.isEmpty, !key.contains("."), !key.contains("\0"),
              key.trimmingCharacters(in: .whitespacesAndNewlines) == key,
              !["__proto__", "constructor", "prototype"].contains(key),
              !["world", "depthprompt", "talkativeness", "fav", "regexscripts", "tavernhelper",
                "tavernhelperdata", "xiaobaixtasks", "scripts", "credentials", "refreshtoken",
                "reverseproxypassword", "clientsecret", "proxyauthorization"].contains(normalized),
              !normalized.hasSuffix("apikey") else { return false }
        return StoryTavernHostData.sanitized([key: true])[key] != nil
    }

    @MainActor
    public func replacing(_ updated: [String: Mode], sharesPortrait: Bool? = nil,
                          defaults: UserDefaults = .standard) throws {
        guard Self(sessionID: sessionID, memberID: memberID, sourceID: sourceID, defaults: defaults) == self
        else { throw Failure.stale }
        guard updated.keys.allSatisfy(Self.canShare) else { throw Failure.invalid }
        let key = Self.key(sessionID)
        var saved = defaults.dictionary(forKey: key) as? [String: [String: String]] ?? [:]
        var active = updated.filter { $0.value != .hidden }.mapValues(\.rawValue)
        if sharesPortrait ?? self.sharesPortrait {
            guard sourceID != nil else { throw Failure.invalid }
            active[Self.portraitKey] = "yes"
        }
        saved[owner] = active.isEmpty ? nil : active
        if saved.isEmpty { defaults.removeObject(forKey: key) }
        else { defaults.set(saved, forKey: key) }
    }

    static func clear(sessionID: UUID, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: key(sessionID))
    }

    /// Scope deliberately omits sessionID. The snapshot file is branch-local.
    /// A child inherits history but its permission table is initially empty.
    public func stateKey(_ name: String) -> String {
        "yuejing.cardField." + Data(owner.utf8).base64EncodedString() + "." + Data(name.utf8).base64EncodedString()
    }

    public typealias State = [String: [String: Any]]

    /// Only opted-in keys cross the WKWebView boundary. A missing revision
    /// means this field has not been changed since import.
    public func projection(original: [String: Data], state: State) throws -> [String: Any] {
        var fields: [String: Any] = [:], revisions: [String: String] = [:]
        for key in modes.keys {
            if let current = state[stateKey(key)] {
                guard let stamp = current["revision"] as? String, !stamp.isEmpty,
                      current["value"] != nil || current["deleted"] as? Bool == true else { throw Failure.stale }
                revisions[key] = stamp
                if let value = current["value"] { fields[key] = Self.filtered(value) }
            } else if let data = original[key] {
                fields[key] = Self.filtered(try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]))
            }
        }
        return [
            "avatar": memberID.uuidString + ".png", "fingerprint": fingerprint, "fields": fields,
            "writable": modes.keys.filter { modes[$0] == .edit }.sorted(), "revisions": revisions
        ]
    }

    /// The original is content addressed. Validate subsequent writes against
    /// the exact revision seen by this page before assigning a new version.
    public func modification(_ request: [String: Any], state: State) throws -> (key: String, record: [String: Any]) {
        guard let name = request["field"] as? String, modes[name] == .edit,
              request["avatar"] as? String == memberID.uuidString + ".png",
              request["fingerprint"] as? String == fingerprint else { throw Failure.inaccessible }
        let key = stateKey(name)
        guard let previous = request["revision"] as? String,
              previous == (state[key]?["revision"] as? String ?? "") else { throw Failure.stale }
        var record: [String: Any] = ["revision": UUID().uuidString]
        if request["deleted"] as? Bool == true {
            record["deleted"] = true
        } else {
            guard let value = request["value"], JSONSerialization.isValidJSONObject([value]) else { throw Failure.invalid }
            let filtered = Self.filtered(value)
            let raw = try JSONSerialization.data(withJSONObject: [value], options: [.sortedKeys])
            let clean = try JSONSerialization.data(withJSONObject: [filtered], options: [.sortedKeys])
            guard raw == clean else { throw Failure.invalid }
            record["value"] = filtered
        }
        return (key, record)
    }

    static func filtered(_ value: Any) -> Any {
        func removeSecrets(_ raw: Any) -> Any {
            if let object = raw as? [String: Any] {
                return object.filter { pair in
                    let name = pair.key.lowercased().filter(\.isLetter)
                    return !["__proto__", "prototype", "constructor"].contains(pair.key)
                        && !["credentials", "clientsecret", "reverseproxypassword", "proxyauthorization"].contains(name)
                        && !name.hasSuffix("apikey")
                }.mapValues(removeSecrets)
            }
            if let array = raw as? [Any] { return array.map(removeSecrets) }
            return raw
        }
        return removeSecrets(StoryTavernHostData.sanitized(["payload": value])["payload"] ?? NSNull())
    }
}

public extension StoryCharacterCardArchive {
    /// No script execution, author notes, book content or card image is needed
    /// here. Keep JSON as bytes when crossing the actor boundary.
    func extensionFields(id: String, only selected: Set<String>? = nil) throws -> [String: Data] {
        let source = try StoryTavernCardParser.sourceDocument(original(id: id))
        return try Self.extensionFields(in: source.root, only: selected)
    }

    internal static func extensionFields(in root: [String: Any], only selected: Set<String>?) throws -> [String: Data] {
        let outer = root["extensions"] as? [String: Any] ?? [:]
        let inner = (root["data"] as? [String: Any])?["extensions"] as? [String: Any] ?? [:]
        var fields = [String: Data]()
        for (key, value) in outer.merging(inner, uniquingKeysWith: { _, latest in latest }) {
            try Task.checkCancellation()
            guard selected?.contains(key) != false, StoryCardExtensionAccess.canShare(key) else { continue }
            let clean = StoryCardExtensionAccess.filtered(value)
            fields[key] = try JSONSerialization.data(withJSONObject: clean, options: [.fragmentsAllowed, .sortedKeys, .prettyPrinted])
        }
        return fields
    }
}
