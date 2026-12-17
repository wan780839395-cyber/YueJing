import Foundation

/// Only the people task sees these excerpts. Explicit plugin records and
/// player-owned identities are resolved locally before this projection.
extension StoryWorldInference {
    static let identityEvidence: Set<StoryPersonField> = [.gender, .age, .apparentAge, .species]

    static func needsCastReview(_ frame: StoryWorldFrame, settings: StoryWorldSettings,
                                people: [StoryCharacterVisualSheet]) -> Bool {
        let stage = frame.stage
        guard settings.people, settings.automaticPeople, !stage.managed.contains("present") else { return false }
        if stage.castHints?.contains(where: publicText) == true { return true }
        // The first public scene may only have an event summary and no
        // character IDs. Do not schedule a fresh census on every message.
        return frame.cursor.turn == 1 && stage.present == nil && stage.castWithheld != true
            && !stage.summary.isEmpty && publicText(stage.summary)
            && !people.contains { !$0.isProtagonist && $0.dossier.isKnown && $0.dossier.presence == .present }
    }

    static func excerpts(_ stage: StorySceneRecorder.Result, settings: StoryWorldSettings,
                         reviewCast: Bool, subjects: [StoryCharacterVisualSheet]) -> [String] {
        let hints = reviewCast ? stage.castHints ?? [] : []
        let names = subjects.flatMap { [$0.name] + $0.aliases }.filter { !$0.isEmpty }
        var material = hints
        if stage.castWithheld != true {
            if !stage.summary.isEmpty { material.append(stage.summary) }
            if settings.extraction.narration {
                material += stage.paragraphs.filter { paragraph in
                    reviewCast || names.contains(where: { paragraph.contains($0) })
                }
            }
        }
        var seen = Set<String>()
        return material.filter { !$0.isEmpty && seen.insert($0).inserted && publicText($0) }
    }

    static func supported(_ value: String, for actor: StoryCharacterVisualSheet, evidence: String?,
                          sources: [String]) -> Bool {
        guard !value.isEmpty, let evidence, evidence.contains(value),
              ([actor.name] + actor.aliases).contains(where: { !$0.isEmpty && evidence.contains($0) }) else { return false }
        return sources.contains { $0.contains(evidence) }
    }

    static let reviewInstructions = """
    核对 castEvidence 中本幕实际到场、可单独辨认的公开人物（重点覆盖正文和提示名单里与剧情互动的主要角色，不要遗漏已具名角色）。按首次出场顺序返回顶层 cast 数组，没有则返回 []。群体、旁观人群、地点方位、比喻、谈及或已经离场的人都不是新人物。不要把方位和连接词当成人名。
    每人一项，kind 为 "person"，present 为 true，name 只写原文中的姓名或稳定称呼，named 表示是否已揭示真名，aliases 仅列原文明确指向同一人的其他称呼。evidence 必须从 castEvidence 中摘录包含该人及相关别称的公开原句。有对应 knownCast 时填其 id，不能发明 id。不确定同一身份时不要合并。不要返回玩家。
    在同一项的 fields 补充该人的公开资料，沿用 people 的字段规则。性别、年龄、外貌年龄和种族仅在 evidence 原文明示时摘录原词，缺少依据留空。
    """

    private static func normalizedEvidence(_ text: String) -> String {
        let folded = text.precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: "“", with: "\"")
            .replacingOccurrences(of: "”", with: "\"")
            .replacingOccurrences(of: "‘", with: "'")
            .replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "「", with: "\"")
            .replacingOccurrences(of: "」", with: "\"")
        return folded.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static func evidenceMatches(_ quote: String, in sources: [String], normalizedSources: [String], joinedNormalized: String) -> Bool {
        if sources.contains(where: { $0.contains(quote) }) { return true }
        let normQuote = normalizedEvidence(quote)
        guard !normQuote.isEmpty else { return false }
        if normalizedSources.contains(where: { $0.contains(normQuote) }) || joinedNormalized.contains(normQuote) {
            return true
        }
        // Allow models to quote two verbatim clauses separated by an ellipsis without inventing text.
        let clauses = normQuote
            .replacingOccurrences(of: "……", with: "...")
            .replacingOccurrences(of: "…", with: "...")
            .components(separatedBy: "...")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard clauses.count > 1, clauses.allSatisfy({ $0.count >= 2 }) else { return false }
        return clauses.allSatisfy { clause in
            normalizedSources.contains(where: { $0.contains(clause) }) || joinedNormalized.contains(clause)
        }
    }

    private static func termSharesAnchor(_ term: String, with quote: String) -> Bool {
        let normTerm = StoryPeople.key(term)
        let normQuote = StoryPeople.key(quote)
        guard !normTerm.isEmpty else { return false }
        if normQuote.contains(normTerm) { return true }
        // Strip common Chinese modifier particles so e.g. "金发紫瞳占星师" matches "金发紫瞳的占星师"
        // or "白衣女祭司" matches "白衣如雪的年轻女祭司".
        let chars = Array(normTerm)
        guard chars.count >= 3 else { return false }
        let suffix2 = String(chars.suffix(2))
        let suffix3 = String(chars.suffix(3))
        if normQuote.contains(suffix3) { return true }
        let prefix2 = String(chars.prefix(2))
        return normQuote.contains(suffix2) && normQuote.contains(prefix2)
    }

    // A response row can only attach to a unique identity in the offered
    // public scene. Missing, private and ambiguous rows do not erase siblings.
    static func applyCast(_ rows: [Any], request: StoryWorldRequest, frame: inout StoryWorldFrame,
                          people: inout StorySceneCast.Delta, filled: inout Set<UUID>) -> Bool {
        let reserved = Set(people.sheets.lazy.filter {
            !$0.dossier.isKnown || $0.dossier.isArchived || $0.isProtagonist
        }.flatMap { [$0.name] + $0.aliases }.map(StoryPeople.key))
        let stated = frame.stage.changes.filter { $0.fields["presence"] != nil }
        var accepted = rows.isEmpty
        let prose = frame.stage.paragraphs.joined(separator: "\n")
        let normalizedSources = request.publicEvidence.map(normalizedEvidence)
        let joinedNormalized = normalizedSources.joined(separator: " ")
        var present = frame.stage.present ?? (frame.stage.castHints == nil ? frame.state.present ?? [] : [])
        for row in rows {
            guard let data = row as? [String: Any], StoryStagePrivacy.visible(data),
                  let kind = data["kind"] as? String, let quote = data["evidence"] as? String,
                  !quote.isEmpty,
                  evidenceMatches(quote, in: request.publicEvidence, normalizedSources: normalizedSources, joinedNormalized: joinedNormalized)
            else { continue }
            if kind == "group" || data["present"] as? Bool == false { accepted = true; continue }
            guard kind == "person", data["present"] as? Bool == true, let raw = data["name"] as? String else { continue }
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            func attested(_ term: String) -> Bool {
                guard !term.isEmpty, publicText(term), StoryPeople.names(term) == [term] else { return false }
                if quote.contains(term) || termSharesAnchor(term, with: quote) { return true }
                // Accept a literal term from the offered public evidence (e.g. castHints or summary)
                // as long as the row's quote is attested in publicEvidence.
                return request.publicEvidence.contains(where: { $0.contains(term) })
            }
            guard attested(name) else { continue }
            let aliases = (data["aliases"] as? [String] ?? []).filter(attested)
            let keys = Set(([name] + aliases).map(StoryPeople.key))
            guard keys.isDisjoint(with: reserved) else { continue }
            let matches = people.sheets.filter { person in
                // A shared occupation is not a link between two different
                // named people. Either an exact name or a disclosed title
                // that was itself the old card name can establish a link.
                if data["named"] as? Bool == true {
                    return keys.contains(StoryPeople.key(person.name)) || StoryPeople.matches(StoryPeople.key(name), person)
                }
                return ([person.name] + person.aliases).contains { keys.contains(StoryPeople.key($0)) }
            }
            guard matches.count <= 1 else { continue }
            let previous = matches.first
            if let claimed = data["id"], !(claimed is NSNull) {
                guard let key = claimed as? String, let id = UUID(uuidString: key),
                      request.knownCast[id] != nil, previous?.id == id else { continue }
            }
            if let previous {
                guard previous.dossier.isKnown, !previous.isProtagonist, !previous.dossier.isArchived,
                      previous.dossier.life != .deceased, previous.effectiveTurnIndex <= request.turn,
                      request.knownCast[previous.id] != nil || people.ids.contains(previous.id) else { continue }
                // A scene or plugin may explicitly say that a mentioned person
                // left. A prose review never reverses that record.
                if previous.dossier.presence != .present, stated.contains(where: { record in
                    if let owner = record.id { return owner == previous.id }
                    return StoryPeople.matches(StoryPeople.key(record.name), previous)
                }) { continue }
            }
            let id = previous?.id ?? UUID()
            let locked = previous?.dossier.isLocked(.identity) == true
            var status = ["presence":"present"]
            if !locked {
                let others = previous == nil ? aliases : [name] + aliases
                status["aliases"] = others.joined(separator: "、")
            }
            let observation = StoryPersonEvent(personID: id, name: name, turn: request.turn, fields: status,
                                                evidence: quote, allowCreation: previous == nil)
            StoryPeople.apply(observation, to: &people.sheets)
            guard let index = people.sheets.firstIndex(where: { $0.id == id }),
                  people.sheets[index].dossier.presence == .present else { continue }
            var actor = people.sheets[index]
            if previous == nil {
                actor.firstSeenOffset = StorySceneCast.firstMention([name], in: prose)
                    ?? StorySceneCast.firstMention(aliases, in: prose)
            }
            if previous == nil, data["named"] as? Bool == false {
                actor.firstPublicTitle = name
            } else if !locked, data["named"] as? Bool == true, actor.firstPublicTitle == actor.name,
                      actor.sceneIdentityKey == nil, name != actor.name {
                let prior = actor.name
                actor.aliases.removeAll { StoryPeople.key($0) == StoryPeople.key(name) }
                if !actor.aliases.contains(prior) { actor.aliases.append(prior) }
                actor.name = name
                actor.dossier.remember(turn: request.turn, origin: .story, changes: ["姓名揭示 · " + name], reason: quote)
            }
            people.sheets[index] = actor
            if let rawFields = data["fields"] as? [String: Any], StoryStagePrivacy.visible(rawFields) {
                let missing = Set(gaps(actor))
                var facts = [String: String]()
                for (key, raw) in rawFields {
                    guard let field = StoryPersonField.resolve(key), missing.contains(field),
                          let value = raw as? String, publicText(value),
                          !identityEvidence.contains(field) || supported(value, for: actor, evidence: quote, sources: request.publicEvidence)
                    else { continue }
                    facts[field.rawValue] = value
                }
                if StoryPeople.apply(.init(personID: id, name: actor.name, turn: request.turn, fields: facts,
                                        origin: .inferred, evidence: quote), to: &people.sheets) { filled.insert(id) }
            }
            let person = people.sheets[index]
            if previous != person {
                people.ids.insert(id)
                if person.canStartFirstPortrait && person.hasPortraitBasics() && previous?.hasPortraitBasics() != true {
                    people.portraitIDs.insert(id)
                }
            }
            if !present.contains(where: { StoryPeople.matches(StoryPeople.key($0), person) }) { present.append(person.name) }
            accepted = true
        }
        if accepted {
            frame.stage.present = present
            frame.state.present = present
        }
        return accepted
    }
}
