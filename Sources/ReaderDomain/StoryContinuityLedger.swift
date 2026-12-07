import Foundation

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

    public init(
        id: UUID = UUID(),
        kind: Kind,
        subject: String,
        detail: String,
        turnSequence: Int? = nil,
        locked: Bool = true,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.kind = kind
        self.subject = subject
        self.detail = detail
        self.turnSequence = turnSequence
        self.locked = locked
        self.updatedAt = updatedAt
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
            if let data = try? JSONEncoder().encode(facts) {
                defaults.set(data, forKey: storageKey(for: sessionID))
            }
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
            if let data = try? JSONEncoder().encode(list) {
                defaults.set(data, forKey: storageKey(for: sessionID))
            }
            return list
        }
    }

    @discardableResult
    public static func mergeExtracted(_ incoming: [StoryContinuityFact], sessionID: UUID, defaults: UserDefaults = .standard) -> [StoryContinuityFact] {
        lock.withLock {
            var list = load(sessionID: sessionID, defaults: defaults)
            var changed = false
            for raw in incoming {
                let subject = raw.subject.trimmingCharacters(in: .whitespacesAndNewlines)
                let detail = raw.detail.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !subject.isEmpty, !detail.isEmpty else { continue }
                let normalizedSubject = subject.lowercased()
                let normalizedDetail = detail.lowercased()
                if let idx = list.firstIndex(where: {
                    $0.kind == raw.kind && $0.subject.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalizedSubject
                }) {
                    if list[idx].detail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalizedDetail {
                        continue
                    }
                    if list[idx].locked {
                        // Preserve user-locked core fact while appending new non-duplicate evolution if distinct.
                        if !list.contains(where: { $0.detail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalizedDetail }) {
                            var extra = raw
                            extra.subject = subject
                            extra.detail = detail
                            list.append(extra)
                            changed = true
                        }
                    } else {
                        list[idx].detail = detail
                        list[idx].turnSequence = raw.turnSequence ?? list[idx].turnSequence
                        list[idx].updatedAt = raw.updatedAt
                        changed = true
                    }
                } else {
                    var item = raw
                    item.subject = subject
                    item.detail = detail
                    list.append(item)
                    changed = true
                }
            }
            if changed, let data = try? JSONEncoder().encode(list) {
                defaults.set(data, forKey: storageKey(for: sessionID))
            }
            return list
        }
    }

    public static func delete(id: UUID, sessionID: UUID, defaults: UserDefaults = .standard) {
        lock.withLock {
            var list = load(sessionID: sessionID, defaults: defaults)
            list.removeAll { $0.id == id }
            if let data = try? JSONEncoder().encode(list) {
                defaults.set(data, forKey: storageKey(for: sessionID))
            }
        }
    }

    public static func clear(sessionID: UUID, defaults: UserDefaults = .standard) {
        lock.withLock {
            defaults.removeObject(forKey: storageKey(for: sessionID))
        }
    }

    public static func buildPromptBlock(facts: [StoryContinuityFact]) -> String {
        let valid = facts.filter {
            !$0.subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !$0.detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !valid.isEmpty else { return "" }
        var lines: [String] = [
            "【本局已确立事实与角色认知红线（严禁推翻或吃书）】",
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
