import Foundation

public struct StoryHostPromptInjection: Identifiable, Codable, Equatable, Sendable {
    public let id: String, role: String, content: String, position: String
    public let depth: Int, order: Int

    public init(id: String, role: String = "system", content: String, position: String = "before_prompt", depth: Int = 0, order: Int = 0) {
        self.id = id; self.role = role; self.content = content; self.position = position
        self.depth = depth; self.order = order
    }
}

public enum StoryHostPromptInjectionStore {
    private static let lock = NSLock()
    private static func key(_ id: UUID) -> String { "story.hostPromptInjections.\(id.uuidString)" }

    private static func read(_ id: UUID, _ defaults: UserDefaults) -> [StoryHostPromptInjection] {
        guard let data = defaults.data(forKey: key(id)) else { return [] }
        return (try? JSONDecoder().decode([StoryHostPromptInjection].self, from: data)) ?? []
    }

    private static func write(_ items: [StoryHostPromptInjection], _ id: UUID, _ defaults: UserDefaults) {
        if items.isEmpty { defaults.removeObject(forKey: key(id)) }
        else if let data = try? JSONEncoder().encode(items) { defaults.set(data, forKey: key(id)) }
    }

    public static func load(sessionID: UUID, defaults: UserDefaults = .standard) -> [StoryHostPromptInjection] {
        lock.withLock { read(sessionID, defaults) }
    }

    public static func save(_ items: [StoryHostPromptInjection], sessionID: UUID, defaults: UserDefaults = .standard) {
        lock.withLock { write(items, sessionID, defaults) }
    }

    public static func upsert(_ item: StoryHostPromptInjection, sessionID: UUID, defaults: UserDefaults = .standard) {
        upsert([item], sessionID: sessionID, defaults: defaults)
    }

    public static func upsert(_ items: [StoryHostPromptInjection], sessionID: UUID, defaults: UserDefaults = .standard) {
        apply(items, removing: [], sessionID: sessionID, defaults: defaults)
    }

    public static func remove(ids: [String], sessionID: UUID, defaults: UserDefaults = .standard) {
        apply([], removing: Set(ids), sessionID: sessionID, defaults: defaults)
    }

    // Publish a successful script's changes together, preserving unaffected IDs from other runs.
    static func apply(_ updates: [StoryHostPromptInjection], removing ids: Set<String>, sessionID: UUID, defaults: UserDefaults = .standard) {
        guard !updates.isEmpty || !ids.isEmpty else { return }
        lock.withLock {
            var rows = read(sessionID, defaults).filter { !ids.contains($0.id) }
            for item in updates {
                if let index = rows.firstIndex(where: { $0.id == item.id }) { rows[index] = item }
                else { rows.append(item) }
            }
            write(rows, sessionID, defaults)
        }
    }

    public static func clone(from source: UUID, to destination: UUID, defaults: UserDefaults = .standard) {
        lock.withLock { write(read(source, defaults), destination, defaults) }
    }
}

public struct StoryContinuityFact: Identifiable, Codable, Equatable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Equatable, Sendable {
        case establishedFact
        case characterBelief
        case causalAttribution
        case relationshipShift

        public var displayTitle: String {
            switch self {
            case .establishedFact: return "已确立事实"
            case .characterBelief: return "角色已知/猜到"
            case .causalAttribution: return "事件真实因果"
            case .relationshipShift: return "关系立场变化"
            }
        }

        public static func fromLooseString(_ raw: String?) -> Kind {
            let lower = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if lower.contains("belief") || lower.contains("know") || lower.contains("认知") || lower.contains("猜") || lower.contains("知情") {
                return .characterBelief
            }
            if lower.contains("caus") || lower.contains("reason") || lower.contains("因果") || lower.contains("原因") || lower.contains("真相") {
                return .causalAttribution
            }
            if lower.contains("relat") || lower.contains("关系") || lower.contains("立场") || lower.contains("态度") {
                return .relationshipShift
            }
            return .establishedFact
        }
    }

    public let id: UUID
    public var kind: Kind
    public var subject: String
    public var detail: String
    public var turnSequence: Int?
    public var locked: Bool
    public var updatedAt: Date
    public var effectiveTurnIndex: Int

    public init(
        id: UUID = UUID(),
        kind: Kind,
        subject: String,
        detail: String,
        turnSequence: Int? = nil,
        locked: Bool = true,
        updatedAt: Date = Date(), effectiveTurnIndex: Int = 0
    ) {
        self.id = id
        self.kind = kind
        self.subject = subject
        self.detail = detail
        self.turnSequence = turnSequence
        self.locked = locked
        self.updatedAt = updatedAt
        self.effectiveTurnIndex = effectiveTurnIndex
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(id: c.decode(UUID.self, forKey: .id), kind: c.decode(Kind.self, forKey: .kind),
                      subject: c.decode(String.self, forKey: .subject), detail: c.decode(String.self, forKey: .detail),
                      turnSequence: c.decodeIfPresent(Int.self, forKey: .turnSequence), locked: c.decode(Bool.self, forKey: .locked),
                      updatedAt: c.decode(Date.self, forKey: .updatedAt), effectiveTurnIndex: c.decodeIfPresent(Int.self, forKey: .effectiveTurnIndex) ?? 0)
    }
}

public struct StoryContinuityContradiction: Codable, Equatable, Sendable {
    public let subject: String, kind: StoryContinuityFact.Kind
    public let existingFact: StoryContinuityFact, rejectedCandidate: StoryContinuityFact
    public let turnIndex: Int, reason: String
}

public struct StoryStateTransitionSignal: Codable, Equatable, Sendable {
    public var turnIndex: Int = 0
    public var newlyVisitedLocation: String?
    public var newlyMetCharacters: [String] = []

    public init(turnIndex: Int = 0, newlyVisitedLocation: String? = nil, newlyMetCharacters: [String] = []) {
        self.turnIndex = turnIndex
        self.newlyVisitedLocation = newlyVisitedLocation
        self.newlyMetCharacters = newlyMetCharacters
    }
    public var hasTransition: Bool { newlyVisitedLocation != nil || !newlyMetCharacters.isEmpty }
}

public struct StoryStateAnchor: Codable, Equatable, Sendable {
    public var effectiveTurnIndex = 0
    public var currentTime = "", currentLocation = ""
    public var presentCharacters: [String] = [], keyItems: [String] = []
    public var visitedLocations: [String] = [], metCharacters: [String] = []
    public var manuallyEditedFields: Set<String> = []
    public var lastTransitionSignal: StoryStateTransitionSignal?

    public init(effectiveTurnIndex: Int = 0, currentTime: String = "", currentLocation: String = "",
                presentCharacters: [String] = [], keyItems: [String] = [], visitedLocations: [String] = [], metCharacters: [String] = [],
                manuallyEditedFields: Set<String> = [], lastTransitionSignal: StoryStateTransitionSignal? = nil) {
        self.effectiveTurnIndex = effectiveTurnIndex
        self.currentTime = currentTime
        self.currentLocation = currentLocation
        self.presentCharacters = presentCharacters
        self.keyItems = keyItems
        self.visitedLocations = visitedLocations
        self.metCharacters = metCharacters
        self.manuallyEditedFields = manuallyEditedFields
        self.lastTransitionSignal = lastTransitionSignal
    }
}

public struct StoryContinuityLedgerDelta: Codable, Equatable, Sendable {
    public var facts: [StoryContinuityFact]
    public var currentTime: String?, currentLocation: String?
    // nil means omitted; an empty array explicitly clears a scene list.
    public var presentCharacters: [String]?, keyItems: [String]?
    public var effectiveTurnIndex: Int

    public init(facts: [StoryContinuityFact] = [], currentTime: String? = nil, currentLocation: String? = nil,
                presentCharacters: [String]? = nil, keyItems: [String]? = nil, effectiveTurnIndex: Int = 0) {
        self.facts = facts
        self.currentTime = currentTime
        self.currentLocation = currentLocation
        self.presentCharacters = presentCharacters
        self.keyItems = keyItems
        self.effectiveTurnIndex = effectiveTurnIndex
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(facts: c.decodeIfPresent([StoryContinuityFact].self, forKey: .facts) ?? [],
                      currentTime: c.decodeIfPresent(String.self, forKey: .currentTime), currentLocation: c.decodeIfPresent(String.self, forKey: .currentLocation),
                      presentCharacters: c.decodeIfPresent([String].self, forKey: .presentCharacters), keyItems: c.decodeIfPresent([String].self, forKey: .keyItems),
                      effectiveTurnIndex: c.decodeIfPresent(Int.self, forKey: .effectiveTurnIndex) ?? 0)
    }
}

public struct StoryContinuityMergeReport: Equatable, Sendable {
    public let facts: [StoryContinuityFact], contradictions: [StoryContinuityContradiction]
    public let stateAnchor: StoryStateAnchor, transitionSignal: StoryStateTransitionSignal
}

// Caller holds its store lock. Retain superseded revisions so an earlier fork can
// recover the prior value, not merely drop an entity updated after the cutoff.
enum StoryTurnHistory {
    static func read<T: Decodable>(_ key: String, _ defaults: UserDefaults) -> [T] {
        guard let data = defaults.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([T].self, from: data)) ?? []
    }

    static func write<T: Encodable>(_ values: [T], _ key: String, _ defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(values) { defaults.set(data, forKey: key) }
    }

    static func save<T: Identifiable & Codable>(_ values: [T], key: String, turn: KeyPath<T, Int>, defaults: UserDefaults) {
        let old: [T] = read(key, defaults)
        var history: [T] = read(key + ".history", defaults)
        let current = Dictionary(values.map { ($0.id, $0[keyPath: turn]) }, uniquingKeysWith: max)
        history.removeAll { $0[keyPath: turn] >= (current[$0.id] ?? Int.min) }
        history += old.filter { $0[keyPath: turn] < (current[$0.id] ?? Int.min) }
        write(history, key + ".history", defaults)
        write(values, key, defaults)
    }

    static func clone<T: Identifiable & Codable>(from: String, to: String, through cutoff: Int, turn: KeyPath<T, Int>, defaults: UserDefaults) {
        let history: [T] = read(from + ".history", defaults)
        let current: [T] = read(from, defaults)
        let prefix = history.filter { $0[keyPath: turn] <= cutoff }
        let prior = Dictionary(prefix.map { ($0.id, $0) }, uniquingKeysWith: { a, b in a[keyPath: turn] > b[keyPath: turn] ? a : b })
        let selected = current.compactMap { $0[keyPath: turn] <= cutoff ? $0 : prior[$0.id] }
        let selectedTurns = Dictionary(selected.map { ($0.id, $0[keyPath: turn]) }, uniquingKeysWith: max)
        write(prefix.filter { $0[keyPath: turn] < (selectedTurns[$0.id] ?? Int.min) }, to + ".history", defaults)
        write(selected, to, defaults)
    }
}

public enum StoryContinuityLedgerStore {
    private static let keyPrefix = "story.continuity.ledger.v1."
    private static let lock = NSLock()

    private static func storageKey(for sessionID: UUID) -> String {
        keyPrefix + sessionID.uuidString
    }

    public static func load(sessionID: UUID, defaults: UserDefaults = .standard) -> [StoryContinuityFact] {
        guard let data = defaults.data(forKey: storageKey(for: sessionID)),
              let list = try? JSONDecoder().decode([StoryContinuityFact].self, from: data) else {
            return []
        }
        return list
    }

    public static func save(_ facts: [StoryContinuityFact], sessionID: UUID, defaults: UserDefaults = .standard) {
        lock.withLock {
            StoryTurnHistory.save(facts, key: storageKey(for: sessionID), turn: \.effectiveTurnIndex, defaults: defaults)
        }
    }

    @discardableResult
    public static func upsert(_ fact: StoryContinuityFact, sessionID: UUID, defaults: UserDefaults = .standard) -> [StoryContinuityFact] {
        lock.withLock {
            var list = load(sessionID: sessionID, defaults: defaults)
            let subject = fact.subject.trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = fact.detail.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !subject.isEmpty, !detail.isEmpty else { return list }
            var clean = fact
            clean.subject = subject
            clean.detail = detail
            if let index = list.firstIndex(where: { $0.id == clean.id }) {
                list[index] = clean
            } else {
                list.append(clean)
            }
            StoryTurnHistory.save(list, key: storageKey(for: sessionID), turn: \.effectiveTurnIndex, defaults: defaults)
            return list
        }
    }

    @discardableResult
    public static func mergeExtracted(_ incoming: [StoryContinuityFact], sessionID: UUID, defaults: UserDefaults = .standard) -> [StoryContinuityFact] {
        merge(sessionID: sessionID, delta: .init(facts: incoming), defaults: defaults)
    }

    public static func delete(id: UUID, sessionID: UUID, defaults: UserDefaults = .standard) {
        lock.withLock {
            var list = load(sessionID: sessionID, defaults: defaults)
            list.removeAll { $0.id == id }
            StoryTurnHistory.save(list, key: storageKey(for: sessionID), turn: \.effectiveTurnIndex, defaults: defaults)
        }
    }

    public static func clear(sessionID: UUID, defaults: UserDefaults = .standard) {
        lock.withLock {
            for suffix in ["", ".history", ".anchors", ".contradictions"] { defaults.removeObject(forKey: storageKey(for: sessionID) + suffix) }
        }
    }

    public static func buildPromptBlock(facts: [StoryContinuityFact], stateAnchor: StoryStateAnchor? = nil) -> String {
        let valid = facts.filter {
            !$0.subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !$0.detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        var lines: [String] = []
        if let a = stateAnchor {
            let fields = [("时间", a.currentTime), ("地点", a.currentLocation), ("在场角色", a.presentCharacters.joined(separator: "、")), ("随身物品", a.keyItems.joined(separator: "、"))]
            let values = fields.filter { !$0.1.isEmpty }.map { "\($0.0)：\($0.1)" }
            if !values.isEmpty { lines += ["[当前场景与随身状态锚点（State Anchor）]"] + values }
        }
        guard !valid.isEmpty else { return lines.joined(separator: "\n") }
        lines += [
            "[已确立事实与角色认知（防吃书红线）] 严禁推翻或吃书",
            "以下记录均为前文已实际发生且已确立的事实、真实因果及各角色已知或已猜到的真相。凡角色在前文已经知晓、目睹或猜到的信息，后续严禁退回“不知情”或编造相互矛盾的解释（例如前文已猜到是他人暗中出手相助，后文绝不可突然改口归咎于自身内伤），除非剧情中明确上演新的误导或反转事件。"
        ]
        for kind in StoryContinuityFact.Kind.allCases {
            let group = valid.filter { $0.kind == kind }
            guard !group.isEmpty else { continue }
            lines.append("· \(kind.displayTitle)：")
            for item in group {
                let seqTag = item.turnSequence.map { "（第\($0)幕）" } ?? ""
                lines.append("  - [\(item.subject)]\(seqTag)：\(item.detail)")
            }
        }
        return lines.joined(separator: "\n")
    }
}

extension StoryContinuityLedgerStore {
    public static func lastContradictions(sessionID: UUID, defaults: UserDefaults = .standard) -> [StoryContinuityContradiction] {
        StoryTurnHistory.read(storageKey(for: sessionID) + ".contradictions", defaults)
    }

    @discardableResult public static func merge(sessionID: UUID, delta: StoryContinuityLedgerDelta, effectiveTurnIndex: Int? = nil, defaults: UserDefaults = .standard) -> [StoryContinuityFact] {
        mergeDetailed(sessionID: sessionID, delta: delta, effectiveTurnIndex: effectiveTurnIndex, defaults: defaults).facts
    }

    public static func mergeDetailed(sessionID: UUID, delta: StoryContinuityLedgerDelta, effectiveTurnIndex: Int? = nil, defaults: UserDefaults = .standard) -> StoryContinuityMergeReport {
        lock.withLock {
            let turn = effectiveTurnIndex ?? delta.effectiveTurnIndex
            let key = storageKey(for: sessionID)
            var facts = load(sessionID: sessionID, defaults: defaults)
            var conflicts: [StoryContinuityContradiction] = []
            for var candidate in delta.facts {
                candidate.subject = candidate.subject.trimmingCharacters(in: .whitespacesAndNewlines)
                candidate.detail = candidate.detail.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !candidate.subject.isEmpty, !candidate.detail.isEmpty else { continue }
                candidate.effectiveTurnIndex = effectiveTurnIndex ?? (delta.effectiveTurnIndex == 0 ? candidate.effectiveTurnIndex : turn)
                let matches = facts.indices.filter { facts[$0].kind == candidate.kind && facts[$0].subject.caseInsensitiveCompare(candidate.subject) == .orderedSame }
                guard !matches.contains(where: { facts[$0].detail.caseInsensitiveCompare(candidate.detail) == .orderedSame }) else { continue }
                if let i = matches.first(where: { protectedFact(facts[$0]) }) {
                    conflicts.append(.init(subject: candidate.subject, kind: candidate.kind, existingFact: facts[i], rejectedCandidate: candidate,
                                           turnIndex: candidate.effectiveTurnIndex, reason: "与已锁定或不可逆的事实不符"))
                } else if let i = matches.first {
                    guard candidate.effectiveTurnIndex >= facts[i].effectiveTurnIndex else { continue }
                    facts[i].detail = candidate.detail
                    facts[i].turnSequence = candidate.turnSequence ?? facts[i].turnSequence
                    facts[i].effectiveTurnIndex = candidate.effectiveTurnIndex
                    facts[i].updatedAt = candidate.updatedAt
                    facts[i].locked = candidate.locked
                } else { facts.append(candidate) }
            }
            if !delta.facts.isEmpty { StoryTurnHistory.save(facts, key: key, turn: \.effectiveTurnIndex, defaults: defaults) }
            StoryTurnHistory.write(conflicts, key + ".contradictions", defaults)
            let (anchor, signal) = updateAnchor(delta, turn: turn, manual: false, sessionID: sessionID, defaults: defaults)
            return .init(facts: facts, contradictions: conflicts, stateAnchor: anchor, transitionSignal: signal)
        }
    }

    private static func protectedFact(_ fact: StoryContinuityFact) -> Bool {
        fact.locked || fact.kind == .causalAttribution || ["不可逆", "永久", "已死", "死亡", "身亡", "已故", "身死", "已毁", "irreversible", "destroyed", "died", " dead"].contains { fact.detail.localizedCaseInsensitiveContains($0) }
    }

    public static func loadStateAnchor(sessionID: UUID, defaults: UserDefaults = .standard) -> StoryStateAnchor {
        let history: [StoryStateAnchor] = StoryTurnHistory.read(storageKey(for: sessionID) + ".anchors", defaults)
        return history.last ?? StoryStateAnchor()
    }

    private static func record(_ anchor: StoryStateAnchor, sessionID: UUID, defaults: UserDefaults) {
        let key = storageKey(for: sessionID) + ".anchors"
        var history: [StoryStateAnchor] = StoryTurnHistory.read(key, defaults)
        guard anchor.effectiveTurnIndex >= (history.last?.effectiveTurnIndex ?? 0) else { return }
        if history.last?.effectiveTurnIndex == anchor.effectiveTurnIndex { history.removeLast() }
        history.append(anchor)
        StoryTurnHistory.write(history, key, defaults)
    }

    public static func saveStateAnchor(_ anchor: StoryStateAnchor, sessionID: UUID, defaults: UserDefaults = .standard) {
        lock.withLock { record(anchor, sessionID: sessionID, defaults: defaults) }
    }

    @discardableResult public static func applyManualStateAnchorEdit(sessionID: UUID, effectiveTurnIndex: Int, currentTime: String? = nil, currentLocation: String? = nil, presentCharacters: [String]? = nil, keyItems: [String]? = nil, defaults: UserDefaults = .standard) -> StoryStateAnchor {
        lock.withLock {
            updateAnchor(.init(currentTime: currentTime, currentLocation: currentLocation, presentCharacters: presentCharacters, keyItems: keyItems), turn: effectiveTurnIndex, manual: true, sessionID: sessionID, defaults: defaults).0
        }
    }

    private static func updateAnchor(_ delta: StoryContinuityLedgerDelta, turn: Int, manual: Bool, sessionID: UUID, defaults: UserDefaults) -> (StoryStateAnchor, StoryStateTransitionSignal) {
        var anchor = loadStateAnchor(sessionID: sessionID, defaults: defaults)
        var signal = StoryStateTransitionSignal(turnIndex: turn)
        guard turn >= anchor.effectiveTurnIndex else { return (anchor, signal) }
        let previous = anchor
        func assign<T>(_ value: T?, _ field: String, _ path: WritableKeyPath<StoryStateAnchor, T>) {
            guard let value, manual || !anchor.manuallyEditedFields.contains(field) else { return }
            anchor[keyPath: path] = value
            if manual { anchor.manuallyEditedFields.insert(field) }
        }
        func clean(_ values: [String]) -> [String] {
            var seen = Set<String>()
            return values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        }
        assign(delta.currentTime?.trimmingCharacters(in: .whitespacesAndNewlines), "currentTime", \.currentTime)
        assign(delta.currentLocation?.trimmingCharacters(in: .whitespacesAndNewlines), "currentLocation", \.currentLocation)
        assign(delta.presentCharacters.map(clean), "presentCharacters", \.presentCharacters)
        let props: Set<String> = ["桌子", "椅子", "桌椅", "茶杯", "茶桌", "木桌", "木椅", "背景摆设", "table", "chair", "cup", "teacup"]
        assign(delta.keyItems.map { clean($0).filter { manual || !props.contains($0.lowercased()) } }, "keyItems", \.keyItems)
        if !anchor.currentLocation.isEmpty && !anchor.visitedLocations.contains(where: { $0.caseInsensitiveCompare(anchor.currentLocation) == .orderedSame }) {
            signal.newlyVisitedLocation = anchor.currentLocation
            anchor.visitedLocations.append(anchor.currentLocation)
        }
        let known = Set(anchor.metCharacters.map { $0.lowercased() })
        signal.newlyMetCharacters = anchor.presentCharacters.filter { !known.contains($0.lowercased()) }
        anchor.metCharacters += signal.newlyMetCharacters
        if signal.hasTransition { anchor.lastTransitionSignal = signal }
        if previous != anchor {
            anchor.effectiveTurnIndex = turn
            record(anchor, sessionID: sessionID, defaults: defaults)
        }
        return (anchor, signal)
    }

    public static func clone(from source: UUID, to destination: UUID, maxTurnIndex: Int, defaults: UserDefaults = .standard) {
        lock.withLock {
            let from = storageKey(for: source), to = storageKey(for: destination)
            StoryTurnHistory.clone(from: from, to: to, through: maxTurnIndex, turn: \StoryContinuityFact.effectiveTurnIndex, defaults: defaults)
            let history: [StoryStateAnchor] = StoryTurnHistory.read(from + ".anchors", defaults)
            StoryTurnHistory.write(history.filter { $0.effectiveTurnIndex <= maxTurnIndex }, to + ".anchors", defaults)
            defaults.removeObject(forKey: to + ".contradictions")
        }
    }
}
