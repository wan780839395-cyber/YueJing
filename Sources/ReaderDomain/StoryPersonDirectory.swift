import Foundation

public enum StoryPersonShelf: String, StoryPersonChoice {
    case everyone, hand, favorites, here, company, departed, absent, missing, rumors, memorial, archived
    public var title: String {
        switch self {
        case .everyone: "全部"
        case .hand: "常用手牌"
        case .favorites: "置顶"
        case .here: "在场"
        case .company: "同行"
        case .departed: "已离队"
        case .absent: "长期未见"
        case .missing: "失踪"
        case .rumors: "传闻身死"
        case .memorial: "故人册"
        case .archived: "已收纳"
        }
    }
}

public enum StoryPersonOrder: String, StoryPersonChoice {
    case lastSeen, firstSeen, name
    public var title: String {
        switch self {
        case .lastSeen: "最近登场"
        case .firstSeen: "新面孔"
        case .name: "姓名"
        }
    }
}

/// Independent facets combine with the selected shelf. New faces means order by
/// the first public sighting, without guessing an absence threshold from local time.
public struct StoryPersonQuery: Hashable, Sendable {
    public var search = ""
    public var shelf: StoryPersonShelf = .everyone
    public var sort: StoryPersonOrder = .lastSeen
    public var group = ""
    public var faction = ""
    public var relation = ""
    public var life: StoryPersonLife?
    public var presence: StoryPersonPresence?
    public var companionship: StoryPersonCompanionship?

    public init() {}
}

public struct StoryPersonDirectory: Sendable {
    public struct Entry: Identifiable, Sendable {
        public let id: UUID
        public let name: String
        public let subtitle: String
        public let pinned: Bool
        public let archived: Bool
        public let isMinorTransient: Bool
        public let firstSeen: Int?
        public let lastSeen: Int?
        let names: [String]
        let relations: Set<String>
    }

    public let groups: [String]
    public let factions: [String]
    public let relations: [String]
    public let people: [UUID: StoryCharacterVisualSheet]
    private let entries: [Entry]
    private let uniqueNames: [String: UUID]
    public var count: Int { entries.count }

    public init(sheets: [StoryCharacterVisualSheet]) {
        var result: [Entry] = []
        var people: [UUID: StoryCharacterVisualSheet] = [:]
        var groups: Set<String> = []
        var factions: Set<String> = []
        var relations: Set<String> = []
        let visible = StoryPeople.visible(sheets)
        let ids = Set(visible.map(\.id))
        for var sheet in visible {
            sheet.dossier.relations = sheet.dossier.relations.filter { ids.contains($0.key) }
            sheet.dossier.history.removeAll { item in item.targetID.map { !ids.contains($0) } ?? false }
            let dossier = sheet.dossier
            let names = ([sheet.name] + sheet.aliases).map(StoryPeople.key).filter { !$0.isEmpty }
            var labels = Set(dossier.relations.values.map { $0[.label] }.filter { !$0.isEmpty })
            if !sheet.isProtagonist { labels.insert(sheet.favorabilityTier.displayTitle) }
            relations.formUnion(labels)
            groups.formUnion(dossier.groups.filter { !$0.isEmpty })
            if !dossier.faction.isEmpty { factions.insert(dossier.faction) }
            let subtitle = Self.subtitle(sheet)
            result.append(.init(id: sheet.id, name: sheet.name, subtitle: subtitle, pinned: dossier.isPinned,
                                archived: dossier.isArchived, isMinorTransient: dossier.isMinorTransient,
                                firstSeen: dossier.firstSeenTurn, lastSeen: dossier.lastSeenTurn,
                                names: names, relations: labels))
            people[sheet.id] = sheet
        }
        self.groups = groups.sorted()
        self.factions = factions.sorted()
        self.relations = relations.sorted()
        self.people = people
        self.entries = result
        self.uniqueNames = StoryPeople.Names(visible).owners
    }

    public func unambiguousNames(for id: UUID) -> [String] {
        guard let person = people[id] else { return [] }
        return ([person.name] + person.aliases).filter { uniqueNames[StoryPeople.key($0)] == id }
    }

    public func results(_ query: StoryPersonQuery = .init()) -> [Entry] {
        let search = StoryPeople.key(query.search)
        let rows = entries.filter { entry in
            guard let sheet = people[entry.id], Self.includes(sheet, shelf: query.shelf) else { return false }
            let d = sheet.dossier
            return (search.isEmpty || entry.names.contains { $0.contains(search) })
                && (query.group.isEmpty || d.groups.contains(query.group))
                && (query.relation.isEmpty || entry.relations.contains(query.relation))
                && (query.faction.isEmpty || d.faction == query.faction)
                && (query.life == nil || query.life == d.life)
                && (query.presence == nil || query.presence == d.presence)
                && (query.companionship == nil || query.companionship == d.companionship)
        }
        switch query.sort {
        case .firstSeen: return rows.sorted { ($0.firstSeen ?? -1) > ($1.firstSeen ?? -1) }
        case .lastSeen: return rows.sorted { ($0.lastSeen ?? -1) > ($1.lastSeen ?? -1) }
        case .name: return rows.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    private static func includes(_ sheet: StoryCharacterVisualSheet, shelf: StoryPersonShelf) -> Bool {
        let d = sheet.dossier
        switch shelf {
        case .everyone: return !d.isMinorTransient
        case .hand: return StoryPeople.handScope(for: sheet) == .common
        case .favorites: return d.isPinned
        case .here: return !d.isMinorTransient && d.presence == .present && d.life != .deceased
        case .company: return !d.isMinorTransient && d.companionship == .travelling && d.life != .deceased
        case .departed: return !d.isMinorTransient && d.companionship == .departed
        case .absent: return !d.isMinorTransient && d.presence == .longAbsent
        case .missing: return !d.isMinorTransient && d.life == .missing
        case .rumors: return !d.isMinorTransient && d.life == .rumoredDead
        case .memorial: return d.life == .deceased
        case .archived: return d.isArchived
        }
    }

    private static func subtitle(_ sheet: StoryCharacterVisualSheet) -> String {
        let d = sheet.dossier
        var parts: [String] = []
        if d.isMinorTransient { parts.append("暂记路人") }
        parts.append(contentsOf: [sheet.isProtagonist ? "主角" : sheet.roleTag, d.faction, d.realm])
        if d.life != .unknown && d.life != .alive { parts.append(d.life.title) }
        if d.life != .deceased {
            if d.presence != .unknown { parts.append(d.presence.title) }
            if d.companionship != .none { parts.append(d.companionship.title) }
        }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

extension StoryPeople {
    public static func unambiguousNames(in sheets: [StoryCharacterVisualSheet]) -> [UUID: [String]] {
        let people = visible(sheets)
        let owners = Names(people).owners
        return Dictionary(uniqueKeysWithValues: people.map { person in
            (person.id, ([person.name] + person.aliases).filter { owners[key($0)] == person.id })
        })
    }

    /// A mention is a navigation hint, not evidence that someone is present,
    /// alive or accompanying the player. A hidden message never supplies a hint.
    public static func lastMention(names: [String], turns: [StoryTurn]) -> Int {
        guard !names.isEmpty else { return 0 }
        for turn in turns.reversed() where !turn.isSystem && turn.messageKind != .ooc {
            if Task.isCancelled { return 0 }
            for raw in [turn.assistantText, turn.userText].compactMap({ $0 }) {
                guard names.contains(where: { raw.localizedCaseInsensitiveContains($0) }) else { continue }
                let text = StoryFrontendBlockParser.narrativeProse(in: raw)
                if names.contains(where: { !Names.ranges(of: $0, in: text).isEmpty }) { return turn.sequence }
            }
        }
        return 0
    }

    public static func visible(_ sheets: [StoryCharacterVisualSheet]) -> [StoryCharacterVisualSheet] {
        let hidden = Set(sheets.lazy.filter { !$0.dossier.isKnown }.map(\.id))
        var seen: Set<UUID> = []
        return sheets.filter { sheet in
            !hidden.contains(sheet.id) && !key(sheet.name).isEmpty && seen.insert(sheet.id).inserted
        }
    }

    public enum HandScope: String, Sendable {
        case common, collection

        public static func preferenceKey(sessionID: UUID) -> String {
            "story.hand.scope." + sessionID.uuidString
        }
    }

    /// Only a display projection. Unclassified pre-directory sheets may be browsed
    /// without inventing a sighting, making them a companion or submitting them to AI.
    public struct HandSelection: Sendable {
        public let common: [StoryCharacterVisualSheet]
        public let others: [StoryCharacterVisualSheet]

        /// The stage can always show its player's card, even before there is a portrait.
        public func cardCount(preference: String?) -> Int {
            1 + common.lazy.filter { !$0.isProtagonist }.count + (scope(preference: preference) == .collection ? others.count : 0)
        }

        public func scope(preference: String?) -> HandScope {
            if let preference, let saved = HandScope(rawValue: preference) { return saved }
            return !others.isEmpty && common.allSatisfy(\.isProtagonist) ? .collection : .common
        }
    }

    public static func hand(_ sheets: [StoryCharacterVisualSheet]) -> [StoryCharacterVisualSheet] {
        handSelection(sheets).common
    }

    /// The caller supplies a visible, deduplicated sheet. Being browsable does
    /// not imply the person is on stage, alive or willing to travel.
    public static func handScope(for sheet: StoryCharacterVisualSheet) -> HandScope? {
        let d = sheet.dossier
        guard d.isKnown else { return nil }
        if sheet.isProtagonist { return .common }
        if d.isArchived || d.life == .deceased { return nil }
        if d.isPinned { return .common }
        if d.life == .missing || d.life == .rumoredDead { return .collection }
        return d.presence == .present || d.companionship == .travelling ? .common : .collection
    }

    /// Partition once, independently of the fan's drag and redraw cycle.
    public static func handSelection(_ sheets: [StoryCharacterVisualSheet]) -> HandSelection {
        var player: [StoryCharacterVisualSheet] = []
        var favorites: [StoryCharacterVisualSheet] = []
        var present: [StoryCharacterVisualSheet] = []
        var companions: [StoryCharacterVisualSheet] = []
        var others: [StoryCharacterVisualSheet] = []
        for sheet in visible(sheets) {
            guard let scope = handScope(for: sheet) else { continue }
            if scope == .collection { others.append(sheet) }
            else if sheet.isProtagonist { player.append(sheet) }
            else if sheet.dossier.isPinned { favorites.append(sheet) }
            else if sheet.dossier.presence == .present { present.append(sheet) }
            else { companions.append(sheet) }
        }
        return HandSelection(common: player + favorites + present + companions, others: others)
    }
}
