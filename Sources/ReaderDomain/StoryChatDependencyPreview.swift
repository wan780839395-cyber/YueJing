import CryptoKit
import Foundation

/// Only explicit structural keys count as traces. No body, URL, arbitrary metadata key,
/// variable, or credential value is exposed by this projection.
public struct StoryChatDependencyPreview: Equatable, Sendable {
    public enum Kind: CaseIterable, Hashable, Sendable {
        case card, avatar, worldBook, preset, helper, regex, quickReply, plugin, media
    }

    public enum Location: CaseIterable, Hashable, Sendable {
        case header, metadata, message, candidate
    }

    public struct Trace: Equatable, Sendable, Identifiable {
        public let kind: Kind
        public var id: Kind { kind }
        public fileprivate(set) var locations: Set<Location> = []
        public fileprivate(set) var populated = 0
        public fileprivate(set) var emptyOrUnclear = 0
    }

    /// Labels are compared locally, never displayed, persisted or used for automatic binding.
    public struct Card: Equatable, Sendable {
        public let embedded: Bool
        public let entries: Int
        public let enabledEntries: Int
        public let regexRules: Int
        public let helperScripts: Int
        fileprivate let sourceID: String?
        fileprivate let names: Set<Data>

        public init(_ card: StoryTavernCard) {
            sourceID = card.sourceID
            embedded = card.fields.hasEmbeddedBook
            entries = card.worldBookEntries.count
            enabledEntries = card.worldBookEntries.lazy.filter(\.enabled).count
            regexRules = card.regexRules.count
            helperScripts = card.helperScripts.count
            let labels = Set(card.worldBookEntries.lazy.compactMap { $0.triggers.sourceBook })
            names = Set(labels.compactMap { StoryChatDependencyPreview.label($0) })
        }
    }

    public struct Selection: Equatable, Sendable {
        public let slots: Int
        public fileprivate(set) var bound = 0
        public fileprivate(set) var embedded = 0
        public fileprivate(set) var included = 0
        public fileprivate(set) var entries = 0
        public fileprivate(set) var enabledEntries = 0
        public fileprivate(set) var helpers = 0
        public fileprivate(set) var regexRules = 0
        public fileprivate(set) var labelsInSelectedSources = 0
        public var unbound: Int { slots - bound }
    }

    public let traces: [Trace]
    public let unclassified: Int
    public let variableCount: Int
    public let namedSpeakerCount: Int
    public let hasHeaderName: Bool
    public let headerPresent: Bool
    public var declaredWorldBookLabels: Int { names.count }
    fileprivate let names: Set<Data>

    public func selection(in cast: StoryCast, linked: [UUID: Card]) -> Selection {
        var result = Selection(slots: cast.members.count)
        var includedNames = Set<Data>()
        for member in cast.members {
            guard let binding = linked[member.id], let id = binding.sourceID, member.card.sourceID == id else { continue }
            result.bound += 1
            result.helpers += binding.helperScripts
            result.regexRules += binding.regexRules
            guard binding.embedded else { continue }
            result.embedded += 1
            guard member.isPresent, member.includeWorldBook else { continue }
            result.included += 1
            result.entries += binding.entries
            result.enabledEntries += binding.enabledEntries
            includedNames.formUnion(binding.names)
        }
        result.labelsInSelectedSources = names.intersection(includedNames).count
        return result
    }

    fileprivate static func label(_ value: String?) -> Data? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return Data(SHA256.hash(data: Data(value.utf8)))
    }

    private struct Counter {
        typealias Object = [String: Any]
        var traces: [Kind: Trace] = [:]
        var names = Set<Data>()
        var unclassified = 0

        /// Only enter these explicitly structural buckets. A key inside user variables,
        /// arbitrary plugin data, a world entry, or a credential object is not a trace.
        mutating func inspect(_ object: Object, at location: Location, extensions: Bool = false, extra: Bool = false) {
            for (key, value) in object {
                let normalized = key.lowercased().replacingOccurrences(of: "_", with: "")
                let kind: Kind
                switch normalized {
                case "characterid", "charactercard", "charactercardid", "cardid": kind = .card
                case "avatar", "originalavatar", "forceavatar", "characteravatar": kind = .avatar
                case "worldinfo", "worldbook", "worldbooks", "lorebook", "characterbook": kind = .worldBook
                case "preset", "presetid", "presetname", "chatcompletionpreset": kind = .preset
                case "tavernhelper", "jsslashrunner", "scripts", "scriptdata": kind = .helper
                case "regexscripts", "regexes", "regexbinding": kind = .regex
                case "quickreply", "quickreplies", "quickreplysets": kind = .quickReply
                case "plugins", "plugin", "extensions", "extensionsettings": kind = .plugin
                case "image", "file", "media", "attachments", "files": kind = .media
                default:
                    if extensions || (location == .metadata && key != "variables") ||
                        (location == .header && !["user_name", "character_name", "chat_metadata", "create_date"].contains(key)) ||
                        (extra && !["type", "model", "api", "reasoning", "display_text", "token_count"].contains(key)) {
                        unclassified += 1
                    }
                    continue
                }
                var trace = traces[kind] ?? Trace(kind: kind)
                trace.locations.insert(location)
                if Self.populated(value) { trace.populated += 1 } else { trace.emptyOrUnclear += 1 }
                traces[kind] = trace
                if kind == .worldBook {
                    for item in (value as? [Any]) ?? [value] {
                        let title = (item as? String) ?? ((item as? Object)?["name"] as? String)
                        if let digest = StoryChatDependencyPreview.label(title) { names.insert(digest) }
                    }
                } else if kind == .plugin, !extensions, let fields = value as? Object {
                    inspect(fields, at: location, extensions: true)
                }
            }
        }

        private static func populated(_ value: Any) -> Bool {
            if let string = value as? String { return !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            if let records = value as? [Any] { return !records.isEmpty }
            if let record = value as? Object { return !record.isEmpty }
            return false
        }

        mutating func envelope(_ object: Object, at location: Location) {
            inspect(object, at: location)
            if let extra = object["extra"] as? Object { inspect(extra, at: location, extra: true) }
            else if object["extra"] != nil { unclassified += 1 }
        }
    }

    fileprivate init(_ source: StoryChatImport) throws {
        try Task.checkCancellation()
        let header = try StoryChatJSONL.object(source.header)
        var counter = Counter()
        counter.inspect(header, at: .header)
        if let fields = header["chat_metadata"] as? [String: Any] {
            counter.inspect(fields, at: .metadata)
            if fields["variables"] != nil, !(fields["variables"] is [String: Any]) { counter.unclassified += 1 }
        } else if header["chat_metadata"] != nil { counter.unclassified += 1 }
        for message in source.messages {
            try Task.checkCancellation()
            counter.envelope(try StoryChatJSONL.object(message.bytes), at: .message)
            for bytes in message.info {
                try Task.checkCancellation()
                let raw = try JSONSerialization.jsonObject(with: bytes, options: [.fragmentsAllowed])
                guard let candidate = raw as? [String: Any] else { counter.unclassified += 1; continue }
                counter.envelope(candidate, at: .candidate)
            }
        }
        let author = (header["character_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        hasHeaderName = !author.isEmpty && author.lowercased() != "unused"
        headerPresent = source.header != nil
        namedSpeakerCount = source.speakers.count
        variableCount = source.variables.count
        traces = Kind.allCases.compactMap { counter.traces[$0] }
        unclassified = counter.unclassified
        names = counter.names
    }
}

public extension StoryChatImport {
    /// Same stable slot order used by StoryChatRows when pairing historical speakers to UUIDs.
    var originalActorNames: [String] { [characterName] + speakers.filter { $0 != characterName } }

    func dependencyPreview() async throws -> StoryChatDependencyPreview {
        try StoryChatDependencyPreview(self)
    }
}
