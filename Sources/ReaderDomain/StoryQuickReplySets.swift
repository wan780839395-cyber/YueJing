import Foundation

public enum StoryQuickReplyScope: String, CaseIterable, Sendable, Codable {
    case global, chat, character
}

/// Matches QuickReplyConfig.setList. An empty list is an explicit choice.
/// Only an absent global list inherits the order of the installed library.
public struct StoryQuickReplySetConfiguration: Codable, Sendable, Equatable {
    public struct Link: Codable, Sendable, Equatable, Identifiable {
        public let set: String
        public var isVisible: Bool
        public var id: String { self.set }
        public init(_ name: String, visible: Bool = true) {
            self.set = name
            self.isVisible = visible
        }

        private enum CodingKeys: String, CodingKey { case set, isVisible }
        public init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            set = try fields.decode(String.self, forKey: .set)
            isVisible = try fields.decodeIfPresent(Bool.self, forKey: .isVisible) ?? true
        }
    }

    public private(set) var setList: [Link]

    public init(_ links: [Link] = []) {
        var names = Set<String>()
        setList = links.filter { names.insert($0.set).inserted }
    }

    private enum CodingKeys: String, CodingKey { case setList }
    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try fields.decode([Link].self, forKey: .setList))
    }

    public static func installed(in actions: [StoryQuickAction]) -> Self {
        Self(actions.compactMap { $0.quickReply.map { Link($0.setName) } })
    }

    public mutating func set(_ name: String, active: Bool) {
        if !active { setList.removeAll { $0.set == name } }
        else if !setList.contains(where: { $0.set == name }) { setList.append(Link(name)) }
    }

    public mutating func show(_ name: String, visible: Bool) {
        guard let index = setList.firstIndex(where: { $0.set == name }) else { return }
        setList[index].isVisible = visible
    }

    public mutating func move(_ name: String, by offset: Int) {
        guard let index = setList.firstIndex(where: { $0.set == name }),
              setList.indices.contains(index + offset) else { return }
        let link = setList.remove(at: index)
        setList.insert(link, at: index + offset)
    }

    func merging(into prior: Any?) -> [String: Any] {
        var object = prior as? [String: Any] ?? [:]
        let previous = object["setList"] as? [[String: Any]] ?? []
        var byName: [String: [String: Any]] = [:]
        for row in previous {
            if let name = row["set"] as? String { byName[name] = row }
        }
        object["setList"] = setList.map { link -> [String: Any] in
            var row = byName[link.set] ?? [:]
            row["set"] = link.set
            row["isVisible"] = link.isVisible
            return row
        }
        return object
    }
}

public extension StoryTavernChatMetadata {
    /// A file or authorized web page may suggest a list. Names do not grant
    /// auto-execution or overwrite the reader's active sets on their own.
    var proposedQuickReplySets: StoryQuickReplySetConfiguration? {
        guard let data = try? StoryChatJSONL.object(json),
              let raw = data["quickReply"] as? [String: Any],
              let bytes = try? JSONSerialization.data(withJSONObject: raw) else { return nil }
        return try? JSONDecoder().decode(StoryQuickReplySetConfiguration.self, from: bytes)
    }
}

public struct StoryQuickReplyBindings: Sendable, Equatable {
    public typealias List = StoryQuickReplySetConfiguration
    public var global: List?
    public var chat: List?
    public var character: List?

    public init(global: List? = nil, chat: List? = nil, character: List? = nil) {
        self.global = global
        self.chat = chat
        self.character = character
    }

    public subscript(scope: StoryQuickReplyScope) -> List? {
        switch scope {
        case .global: global
        case .chat: chat
        case .character: character
        }
    }

    /// Keep every installed definition for explicit Set.Label calls. Only
    /// selected sets participate in implicit lookup, display or event dispatch.
    /// One set linked to two scopes is offered once, never double-executed.
    public func resolving(_ library: [StoryQuickAction]) -> [StoryQuickAction] {
        let installed = List.installed(in: library)
        var ordered = [String](), scopes = [String: [StoryQuickReplyScope]](), visible = Set<String>()
        for scope in StoryQuickReplyScope.allCases {
            let selected = self[scope] ?? (scope == .global ? installed : List())
            for link in selected.setList {
                if scopes[link.set] == nil { ordered.append(link.set) }
                scopes[link.set, default: []].append(scope)
                if link.isVisible { visible.insert(link.set) }
            }
        }
        let bySet = Dictionary(grouping: library, by: { $0.quickReply?.setName })
        var result = bySet[nil] ?? []
        let unselected = installed.setList.map(\.set).filter { scopes[$0] == nil }
        for name in ordered + unselected {
            for var action in bySet[name] ?? [] {
                action.activeSetScopes = scopes[name] ?? []
                if !visible.contains(name) { action.showInComposer = false }
                result.append(action)
            }
        }
        return result
    }
}

/// Installation and user consent belong to this device. A chat link is a
/// preference like the player's current narrative controls, not a swipe value.
public enum StoryQuickReplySetStore {
    public typealias List = StoryQuickReplySetConfiguration
    private static let prefix = "story.tavern.quickReply.sets."
    private struct Local: Codable {
        var chat: List?
        var members: [String: List] = [:]
    }

    private static func localKey(_ id: UUID) -> String { prefix + "chat." + id.uuidString }
    private static func cardKey(_ session: StorySession) -> String? {
        guard let source = session.speakerCard?.sourceID, !source.isEmpty else { return nil }
        return prefix + "card." + source
    }

    private static func decode<T: Decodable>(_ type: T.Type, key: String, defaults: UserDefaults) -> T? {
        guard let bytes = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: bytes)
    }

    public static func load(for session: StorySession?, defaults: UserDefaults = .standard) -> StoryQuickReplyBindings {
        var bindings = StoryQuickReplyBindings(global: decode(List.self, key: prefix + "global", defaults: defaults))
        guard let session else { return bindings }
        let local = decode(Local.self, key: localKey(session.id), defaults: defaults)
        bindings.chat = local?.chat
        if let key = cardKey(session) {
            bindings.character = decode(List.self, key: key, defaults: defaults)
        } else if let member = session.speakerID {
            bindings.character = local?.members[member.uuidString]
        }
        return bindings
    }

    @MainActor
    public static func save(_ value: List?, scope: StoryQuickReplyScope, session: StorySession?,
                            defaults: UserDefaults = .standard) throws {
        func write(_ key: String) throws {
            if let value { defaults.set(try JSONEncoder().encode(value), forKey: key) }
            else { defaults.removeObject(forKey: key) }
        }
        if scope == .global { try write(prefix + "global"); return }
        guard let session else { throw StoryTurnError.unavailableSession }
        if scope == .character, let key = cardKey(session) { try write(key); return }
        let key = localKey(session.id)
        var local = decode(Local.self, key: key, defaults: defaults) ?? Local()
        if scope == .chat { local.chat = value }
        else if let member = session.speakerID { local.members[member.uuidString] = value }
        else { throw StoryLaunchError.invalidRole }
        defaults.set(try JSONEncoder().encode(local), forKey: key)
    }

    static func clone(from id: UUID, to child: UUID, defaults: UserDefaults = .standard) {
        if let data = defaults.data(forKey: localKey(id)) { defaults.set(data, forKey: localKey(child)) }
    }

    static func clear(sessionID: UUID, defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: localKey(sessionID))
        StoryQuickReplySharing.clear(sessionID: sessionID, defaults: defaults)
    }
}
