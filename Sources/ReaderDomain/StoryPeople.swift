import CryptoKit
import Foundation

/// A revealed event from one branch. Secret knowledge belongs to the world layer;
/// there is deliberately no path from a hidden event into the player's directory.
public struct StoryPersonEvent: Codable, Equatable, Sendable {
    public var personID: UUID?
    public var name: String
    public var turn: Int
    public var fields: [String: String]
    public var origin: StoryPersonOrigin
    public var isKnown: Bool
    public var evidence: String
    public var allowCreation: Bool
    public var newIdentity: Bool
    public var relationTargetID: UUID?
    public var relationTarget: String
    public var relation: [String: String]

    public init(personID: UUID? = nil, name: String, turn: Int, fields: [String: String] = [:],
                origin: StoryPersonOrigin = .story, isKnown: Bool = true, evidence: String = "",
                allowCreation: Bool = false, newIdentity: Bool = false,
                relationTargetID: UUID? = nil, relationTarget: String = "", relation: [String: String] = [:]) {
        self.personID = personID
        self.name = name
        self.turn = turn
        self.fields = fields
        self.origin = origin
        self.isKnown = isKnown
        self.evidence = evidence
        self.allowCreation = allowCreation
        self.newIdentity = newIdentity
        self.relationTargetID = relationTargetID
        self.relationTarget = relationTarget
        self.relation = relation
    }
}

public enum StoryPeople {
    public static func names(_ raw: String) -> [String] {
        var seen: Set<String> = []
        return raw.components(separatedBy: CharacterSet(charactersIn: ",，、\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert(key($0)).inserted }
    }

    static func key(_ name: String) -> String {
        name.precomposedStringWithCompatibilityMapping.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func matches(_ name: String, _ sheet: StoryCharacterVisualSheet) -> Bool {
        !name.isEmpty && (key(sheet.name) == name || sheet.aliases.contains { key($0) == name })
    }

    public static func uniqueIndex(id: UUID? = nil, name: String, in sheets: [StoryCharacterVisualSheet]) -> Int? {
        let normalized = key(name)
        var result: Int?
        for i in sheets.indices {
            let sheet = sheets[i]
            guard id.map({ $0 == sheet.id }) ?? matches(normalized, sheet) else { continue }
            guard result == nil, sheet.dossier.isKnown else { return nil }
            result = i
        }
        return result
    }

    /// Only old profile-based protagonists may need a name fallback after a fork.
    /// A separate persona keeps its own ID even when its public name is identical.
    public static func playerID(in session: StorySession, sheets: [StoryCharacterVisualSheet]) -> UUID {
        if let persona = session.profile?.cast?.activePersona, !persona.usesCharacterProfile { return persona.id }
        return primaryOwnerID(sessionID: session.id, name: session.roleName, profile: session.profile, sheets: sheets)
    }

    /// Editing the original profile still targets that profile while another persona
    /// is selected. Include hidden sheets when resolving IDs, then filter for display.
    public static func primaryOwnerID(sessionID: UUID, name: String, profile: StoryCharacterProfile?,
                                      sheets: [StoryCharacterVisualSheet]) -> UUID {
        if sheets.contains(where: { $0.id == sessionID }) { return sessionID }
        let personas = profile?.cast?.personas ?? []
        let separate = Set(personas.lazy.filter { !$0.usesCharacterProfile }.map(\.id))
        let names = Set(([name] + personas.filter(\.usesCharacterProfile).map(\.name)).map(key).filter { !$0.isEmpty })
        let legacy = sheets.filter {
            $0.isProtagonist && $0.personaOwnerID == nil && !separate.contains($0.id) && names.contains(key($0.name))
        }
        return legacy.count == 1 ? legacy[0].id : sessionID
    }

    /// Read-only. Legacy openings are projected onto their saved sheet without
    /// installing every imported card, requesting a portrait, or rewriting the save.
    public static func project(session: StorySession, sheets: [StoryCharacterVisualSheet]) -> [StoryCharacterVisualSheet] {
        let hidden = Set(sheets.lazy.filter { !$0.dossier.isKnown }.map(\.id))
        var result = visible(sheets)
        let cast = session.profile?.cast
        let persona = cast?.activePersona
        let usesProfile = persona?.usesCharacterProfile != false
        let playerName = session.playerName
        let playerID = Self.playerID(in: session, sheets: sheets)
        let known = result.first { $0.id == playerID && $0.isProtagonist }
        result.removeAll { $0.isProtagonist }
        if !hidden.contains(playerID), !result.contains(where: { $0.id == playerID }) {
            var player = known ?? .init(id: playerID, name: playerName, isProtagonist: true)
            player.name = playerName
            if !usesProfile { player.personaOwnerID = persona?.id }
            if let profile = session.profile, usesProfile { projectPlayer(profile, onto: &player) }
            result.insert(player, at: 0)
        }
        let protagonistID = result.first?.isProtagonist == true ? result.first?.id : nil
        if let companion = session.profile?.companion, companion.enabled, !key(companion.name).isEmpty,
           !sheets.contains(where: { !$0.dossier.isKnown && matches(key(companion.name), $0) }) {
            projectCompanion(companion, sessionID: session.id, playerID: protagonistID, hidden: hidden, onto: &result)
        }
        if let cast {
            projectCast(cast, playerID: protagonistID, hidden: hidden, onto: &result)
        } else if let card = session.profile?.tavernCard, !key(card.promptName).isEmpty {
            let id = virtualID(session.id, slot: "speaker")
            let actors = result.indices.filter {
                !result[$0].isProtagonist && result[$0].roleTag == "角色卡" && matches(key(card.promptName), result[$0])
            }
            if let existing = result.firstIndex(where: { $0.id == id }) {
                projectCard(card, present: true, onto: &result[existing])
            } else if actors.count == 1, let existing = actors.first {
                projectCard(card, present: true, onto: &result[existing])
            } else if actors.isEmpty, !hidden.contains(id),
                      !sheets.contains(where: { !$0.dossier.isKnown && matches(key(card.promptName), $0) }) {
                var sheet = StoryCharacterVisualSheet(id: id, name: card.promptName, roleTag: "角色卡")
                projectCard(card, present: true, onto: &sheet)
                result.append(sheet)
            }
        }
        return result
    }

    private static func projectPlayer(_ profile: StoryCharacterProfile, onto sheet: inout StoryCharacterVisualSheet) {
        if sheet.dossier.firstSeenTurn == nil { sheet.dossier.firstSeenTurn = 0 }
        sheet.dossier.seed([.identity: profile.identity, .realm: profile.realm?.name ?? "",
                            .personality: profile.personality, .past: profile.background], source: .player)
        guard sheet.bodyIdentity == nil else { return }
        sheet.dossier.seed([.gender: profile.gender, .age: profile.age, .species: profile.race], source: .player)
        if sheet.appearanceTokens.isEmpty { sheet.appearanceTokens = profile.appearanceNote }
    }

    private static func projectCompanion(_ companion: StoryOpeningCompanion, sessionID: UUID, playerID: UUID?,
                                         hidden: Set<UUID>, onto result: inout [StoryCharacterVisualSheet]) {
        let id = virtualID(sessionID, slot: "companion")
        guard !hidden.contains(id) else { return }
        let match = result.indices.filter { !result[$0].isProtagonist && key(result[$0].name) == key(companion.name) }
        let index: Int
        if let saved = result.firstIndex(where: { $0.id == id }) {
            index = saved
        } else if match.count == 1, let saved = match.first {
            index = saved
        } else if match.isEmpty {
            index = result.count
            result.append(.init(id: id, name: companion.name, appearanceTokens: companion.appearance,
                                roleTag: companion.roleTag))
        } else { return }
        var sheet = result[index]
        if sheet.dossier.firstSeenTurn == nil { sheet.dossier.firstSeenTurn = 0 }
        sheet.dossier.seed([.personality: companion.personality], source: .player)
        if sheet.bodyIdentity == nil {
            sheet.dossier.seed([.gender: companion.gender, .age: companion.age, .species: companion.race], source: .player)
            if sheet.appearanceTokens.isEmpty { sheet.appearanceTokens = companion.appearance }
        }
        if !sheet.dossier.hasStatus("companionship") {
            sheet.dossier.assign(StoryPersonCompanionship.travelling.rawValue, key: "companionship", origin: .story, turn: 0)
        }
        if let playerID { sheet.dossier.seedRelation(to: playerID, label: companion.relationshipToPlayer) }
        result[index] = sheet
    }

    private static func projectCast(_ cast: StoryCast, playerID: UUID?, hidden: Set<UUID>,
                                    onto result: inout [StoryCharacterVisualSheet]) {
        var indices = Dictionary(uniqueKeysWithValues: result.indices.map { (result[$0].id, $0) })
        for member in cast.members where !hidden.contains(member.id) {
            let name = member.card.promptName
            guard !key(name).isEmpty else { continue }
            let index: Int
            if let i = indices[member.id], !result[i].isProtagonist {
                index = i
            } else {
                // A cast ID is definitive even if its nickname matches a local NPC.
                guard member.isPresent, indices[member.id] == nil else { continue }
                index = result.count
                result.append(.init(id: member.id, name: name, roleTag: "角色卡"))
            }
            indices[member.id] = index
            projectCard(member.card, present: member.isPresent, onto: &result[index])
        }
        for link in cast.relationships ?? [] {
            guard let index = indices[link.source] else { continue }
            let targetID: UUID?
            switch link.target {
            case .member(let id): targetID = indices[id].map { result[$0].id }
            case .persona(let id): targetID = id == cast.personaID ? playerID : nil
            }
            if let targetID { result[index].dossier.seedRelation(to: targetID, label: link.note) }
        }
    }

    /// A card can include the entire mystery, future revelations or private
    /// instructions. Only explicitly disclosed fields may seed player-facing data.
    private static func projectCard(_ card: StoryCardFields, present: Bool,
                                    onto sheet: inout StoryCharacterVisualSheet) {
        sheet.name = card.promptName
        sheet.dossier.seedPresence(present ? .present : .away)
        guard present, let fields = publicFields(in: card.description), disclosed(fields) else { return }
        var known: [StoryPersonField: String] = [:]
        for (key, raw) in fields {
            guard let field = StoryPersonField.resolve(key) else { continue }
            if let value = raw as? String { known[field] = value }
            else if let value = raw as? Int, !(raw is Bool), field == .age || field == .apparentAge {
                known[field] = String(value)
            }
        }
        if sheet.bodyIdentity != nil {
            known = known.filter { !StorySceneCast.appearanceFields.contains($0.key) }
        }
        if sheet.bodyIdentity == nil,
           let appearance = (fields["外貌"] ?? fields["appearance"]) as? String {
            if sheet.appearanceTokens.isEmpty { sheet.appearanceTokens = appearance.trimmingCharacters(in: .whitespacesAndNewlines) }
            for (key, value) in StoryAppearance.facets(in: appearance) {
                if let field = StoryPersonField.resolve(key), known[field] == nil { known[field] = value }
            }
        }
        sheet.dossier.seed(known, source: .card)
        for field in ["真名", "name", "姓名", "aliases", "别名"] {
            let values = fields[field] as? [String] ?? names(fields[field] as? String ?? "")
            for value in values {
                let alias = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !alias.isEmpty, !matches(key(alias), sheet) { sheet.aliases.append(alias) }
            }
        }
    }

    private static func publicFields(in description: String) -> [String: Any]? {
        if description.first(where: { !$0.isWhitespace }) == "{" {
            guard let object = try? JSONSerialization.jsonObject(with: Data(description.utf8)) as? [String: Any],
                  disclosed(object) else { return nil }
            return (object["public"] ?? object["公开资料"] ?? object["玩家已知"]) as? [String: Any]
        }
        let headings = ["公开资料", "玩家已知", "public", "public profile"]
        let extras: Set<String> = ["真名", "name", "姓名", "aliases", "别名", "appearance", "外貌"]
        let access = Set(visibilityKeys + privacyKeys + ["visibility", "可见性"])
        var reading = false
        var ended = false
        var fields = [String: Any]()
        for raw in description.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if !reading {
                let label = line.trimmingCharacters(in: CharacterSet(charactersIn: "#* 【】[]:：")).lowercased()
                reading = headings.contains(label)
                continue
            }
            if line.isEmpty && fields.isEmpty { continue }
            guard let split = line.firstIndex(where: { $0 == ":" || $0 == "：" }) else { break }
            let name = line[..<split].trimmingCharacters(in: CharacterSet(charactersIn: "-*• "))
            let value = line[line.index(after: split)...].trimmingCharacters(in: .whitespaces)
            if let flag = access.first(where: { key($0) == key(name) }) {
                if !disclosed([flag: value]) { return nil }
                continue
            }
            guard !ended else { continue }
            guard StoryPersonField.resolve(name) != nil || extras.contains(name), !value.isEmpty,
                  value.range(of: #"[<>【】]|\{\{|隐藏|未公开|仅供|未揭晓|玩家不知|剧透"#, options: .regularExpression) == nil
            else { ended = true; continue }
            fields[name] = value
        }
        return fields.isEmpty ? nil : fields
    }

    private static let privacyKeys = ["hidden", "secret", "private", "隐藏", "保密"]
    private static let visibilityKeys = ["known", "isKnown", "playerKnows", "玩家已知", "已公开"]

    private static func disclosed(_ data: [String: Any]) -> Bool {
        func flag(_ name: String, in forbidden: Set<String>) -> Bool {
            guard let value = data[name] else { return false }
            return forbidden.contains(key(String(describing: value)))
        }
        let on: Set<String> = ["true", "1", "yes", "是", "隐藏", "保密"]
        let off: Set<String> = ["false", "0", "no", "否", "未知", "不知情", "未公开", "未揭晓"]
        if privacyKeys.contains(where: { flag($0, in: on) }) { return false }
        if visibilityKeys.contains(where: { flag($0, in: off) }) { return false }
        guard let visibility = (data["visibility"] ?? data["可见性"]) as? String else { return true }
        return ["public", "visible", "known", "公开", "已知", "玩家已知"].contains(key(visibility))
    }

    private static func virtualID(_ sessionID: UUID, slot: String) -> UUID {
        let hash = SHA256.hash(data: Data("StoryPeople.\(sessionID.uuidString).\(slot)".utf8))
        return hash.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }

    @discardableResult
    public static func apply(_ event: StoryPersonEvent, to sheets: inout [StoryCharacterVisualSheet]) -> Bool {
        let name = event.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard event.isKnown, event.turn >= 0, event.personID != nil || !name.isEmpty else { return false }
        let existing = uniqueIndex(id: event.personID, name: name, in: sheets)
        let index = event.newIdentity && event.personID == nil ? nil : existing
        var sheet: StoryCharacterVisualSheet
        if let index {
            guard event.turn >= sheets[index].effectiveTurnIndex else { return false }
            sheet = sheets[index]
        } else {
            guard event.allowCreation, !name.isEmpty, event.origin != .inferred,
                  !sheets.contains(where: { $0.id == event.personID }),
                  event.newIdentity || event.personID != nil || !sheets.contains(where: { matches(key(name), $0) })
            else { return false }
            sheet = StoryCharacterVisualSheet(id: event.personID ?? UUID(), name: name)
            sheet.dossier.firstSeenTurn = event.turn
        }

        var changes: [String] = index == nil ? ["初识"] : []
        for (key, raw) in event.fields.sorted(by: { $0.key < $1.key }) {
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            if let field = StoryPersonField.resolve(key) {
                let old = sheet.dossier[field]
                if sheet.dossier.assign(value, key: field.rawValue, origin: event.origin, turn: event.turn) {
                    changes.append(StoryPersonDossier.change(field.title, old, value))
                }
            } else if event.origin != .inferred {
                applyStatus(key, value: value, event: event, to: &sheet, changes: &changes)
            }
        }

        if !changes.isEmpty {
            sheet.dossier.remember(turn: event.turn, origin: event.origin, changes: changes, reason: event.evidence)
        }
        if !event.relation.isEmpty, let other = uniqueIndex(id: event.relationTargetID, name: event.relationTarget, in: sheets),
           sheets[other].id != sheet.id {
            sheet.dossier.updateBond(to: sheets[other].id, values: event.relation,
                                     origin: event.origin, turn: event.turn, reason: event.evidence)
        }
        if let index, sheet.dossier == sheets[index].dossier && sheet.aliases == sheets[index].aliases { return false }
        sheet.effectiveTurnIndex = event.turn
        sheet.automaticTurn = event.origin == .player ? nil : event.turn
        if let index { sheets[index] = sheet }
        else { sheets.append(sheet) }
        return true
    }

    private static func applyStatus(_ key: String, value: String, event: StoryPersonEvent,
                                    to sheet: inout StoryCharacterVisualSheet, changes: inout [String]) {
        func set<T: StoryPersonChoice>(_ key: String, _ value: T?, _ old: T) -> Bool {
            guard let value else { return false }
            if sheet.dossier.assign(value.rawValue, key: key, origin: event.origin, turn: event.turn), old != value {
                changes.append("\(old.title) → \(value.title)")
            }
            return value == old || sheet.dossier.hasStatusValue(key, value.rawValue)
        }

        switch key {
        case "aliases", "别名":
            let additions = names(value).filter { !matches(Self.key($0), sheet) }
            guard !additions.isEmpty else { return }
            sheet.aliases.append(contentsOf: additions)
            changes.append("别名 · " + additions.joined(separator: "、"))
        case "life", "生死", "生死状态":
            let resolved = ["生还": StoryPersonLife.alive, "存活": .alive, "复活": .alive,
                            "死亡": .deceased, "已故": .deceased, "传闻去世": .rumoredDead][value]
                ?? StoryPersonLife.matching(value)
            _ = set("life", resolved, sheet.dossier.life)
        case "presence", "在场", "在场状态":
            let resolved = ["离场": StoryPersonPresence.away, "长期未现": .longAbsent][value]
                ?? StoryPersonPresence.matching(value)
            if set("presence", resolved, sheet.dossier.presence), resolved == .present {
                sheet.dossier.observe(event.turn)
            }
        case "companionship", "同行", "同行状态":
            let resolved = ["离队": StoryPersonCompanionship.departed, "同行中": .travelling][value]
                ?? StoryPersonCompanionship.matching(value)
            _ = set("companionship", resolved, sheet.dossier.companionship)
        default: break
        }
    }

    /// Manually merges a duplicate or former-title character record (`sourceID`) into `targetID`,
    /// preferring a revealed proper name over an unnamed title unless `preferredName` overrides it,
    /// preserving the former name as an alias, backfilling richer visual/dossier facts without
    /// overwriting locked target fields, and re-pointing other characters' bonds to `targetID`.
    @discardableResult
    public static func merge(sourceID: UUID, into targetID: UUID, preferredName: String? = nil, turn: Int = 0,
                             in sheets: inout [StoryCharacterVisualSheet]) -> StoryCharacterVisualSheet? {
        guard sourceID != targetID,
              let sourceIndex = sheets.firstIndex(where: { $0.id == sourceID }),
              let targetIndex = sheets.firstIndex(where: { $0.id == targetID }),
              !sheets[sourceIndex].isProtagonist else { return nil }
        let source = sheets[sourceIndex]
        var target = sheets[targetIndex]
        let originalTargetName = target.name

        let chosenName: String? = {
            if let explicit = preferredName?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
                return explicit
            }
            if !target.isProtagonist, target.firstPublicTitle != nil, source.firstPublicTitle == nil {
                let cleanSource = source.name.trimmingCharacters(in: .whitespacesAndNewlines)
                return cleanSource.isEmpty ? nil : cleanSource
            }
            return nil
        }()

        var renamed = false
        if !target.isProtagonist, let chosenName, key(chosenName) != key(target.name) {
            target.aliases.removeAll { key($0) == key(chosenName) }
            if !originalTargetName.isEmpty && !target.aliases.contains(where: { key($0) == key(originalTargetName) }) {
                target.aliases.append(originalTargetName)
            }
            target.name = chosenName
            if key(chosenName) == key(source.name) && source.firstPublicTitle == nil {
                target.firstPublicTitle = nil
            } else if let title = target.firstPublicTitle, key(chosenName) != key(title) {
                target.firstPublicTitle = nil
            }
            renamed = true
        } else if target.firstPublicTitle != nil && source.firstPublicTitle == nil && key(source.name) == key(target.name) {
            target.firstPublicTitle = nil
        }

        let candidateAliases = [source.name] + source.aliases + (renamed ? [originalTargetName] : [])
        for raw in candidateAliases {
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, key(clean) != key(target.name), !matches(key(clean), target) else { continue }
            target.aliases.append(clean)
        }
        func preferRicher(_ existing: String, _ incoming: String, locked: Bool) -> String {
            let a = existing.trimmingCharacters(in: .whitespacesAndNewlines)
            let b = incoming.trimmingCharacters(in: .whitespacesAndNewlines)
            if a.isEmpty { return b }
            guard !locked, !b.isEmpty else { return existing }
            return b.count > a.count + 12 ? b : existing
        }
        let appearanceLocked = [StoryPersonField.face, .body, .skin, .hairColor, .eyeColor, .marks, .hairstyle]
            .contains { target.dossier.isLocked($0) }
        let identityLocked = target.dossier.isLocked(.identity)
        target.appearanceTokens = preferRicher(target.appearanceTokens, source.appearanceTokens, locked: appearanceLocked)
        target.outfitTokens = preferRicher(target.outfitTokens, source.outfitTokens, locked: appearanceLocked)
        target.weaponAndPropsTokens = preferRicher(target.weaponAndPropsTokens, source.weaponAndPropsTokens, locked: appearanceLocked)
        target.roleTag = preferRicher(target.roleTag, source.roleTag, locked: identityLocked)
        target.notes = preferRicher(target.notes, source.notes, locked: identityLocked)
        if target.portraitDisplayPath == nil && source.portraitDisplayPath != nil {
            target.referenceImagePath = source.referenceImagePath
            target.portrait = source.portrait
        }
        target.dossier.merge(from: source.dossier, excludingSelf: target.id)
        let summary = renamed ? "合并档案 · \(source.name)（定名 \(target.name)）" : ("合并档案 · " + source.name)
        target.dossier.remember(turn: max(0, turn), origin: .player,
                                changes: [summary], reason: "玩家手动合并重复角色")
        target.effectiveTurnIndex = max(target.effectiveTurnIndex, max(0, turn))
        target.automaticTurn = nil
        sheets[targetIndex] = target

        for i in sheets.indices where sheets[i].id != sourceID && sheets[i].id != targetID {
            if let bond = sheets[i].dossier.relations.removeValue(forKey: sourceID),
               sheets[i].dossier.relations[targetID] == nil {
                sheets[i].dossier.relations[targetID] = bond
            }
        }
        sheets.removeAll { $0.id == sourceID }
        return target
    }
}

extension StoryPersonDossier {
    mutating func seedRelation(to target: UUID, label: String) {
        var bond = relations[target] ?? .init()
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        if bond[.label].isEmpty, bond.assign(name, axis: .label, origin: .player, turn: 0) {
            relations[target] = bond
        }
    }

    public mutating func updateBond(to target: UUID, values: [String: String], origin: StoryPersonOrigin = .player,
                                    turn: Int, reason: String = "") {
        var bond = relations[target] ?? .init()
        var changes: [String] = []
        for axis in StoryPersonAxis.allCases {
            guard let raw = values[axis.rawValue] ?? values[axis.title] else { continue }
            let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let old = bond[axis]
            if bond.assign(value, axis: axis, origin: origin, turn: turn) {
                changes.append(Self.change(axis.title, old, value))
            }
        }
        guard !changes.isEmpty else { return }
        relations[target] = bond.isEmpty ? nil : bond
        remember(turn: turn, origin: origin, changes: changes, reason: reason, target: target)
    }
}
