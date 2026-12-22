import Foundation

/// Only the people task sees these excerpts. Explicit plugin records and
/// player-owned identities are resolved locally before this projection.
extension StoryWorldInference {
    static let identityEvidence: Set<StoryPersonField> = [.gender, .age, .apparentAge, .species]
    /// Gender and apparentAge can be naturally judged from pronouns/honorifics/cues
    /// in Chinese prose (e.g. "她", "少女", "师兄") as `.inferred`, while remaining
    /// seamlessly overridable by explicit `.story` revelations or `.player` edits.
    static let contextualIdentityFields: Set<StoryPersonField> = [.gender, .apparentAge]

    static func needsCastReview(_ frame: StoryWorldFrame, settings: StoryWorldSettings,
                                people: [StoryCharacterVisualSheet], manual: Bool = false) -> Bool {
        let stage = frame.stage
        guard settings.people, (manual || settings.automaticPeople), !stage.managed.contains("present") else { return false }
        if stage.castHints?.contains(where: publicText) == true { return true }
        if settings.perTurnCastReview && stage.castWithheld != true {
            if stage.paragraphs.contains(where: { !$0.isEmpty && publicText($0) })
                || (!stage.summary.isEmpty && publicText(stage.summary)) {
                return true
            }
        }
        // Manual rescan from 人物册 or 世界与场记 can re-review any visible scene (turn >= 0).
        if manual && stage.castWithheld != true {
            return stage.paragraphs.contains(where: { !$0.isEmpty && publicText($0) })
                || (!stage.summary.isEmpty && publicText(stage.summary))
        }
        // Prologue (turn 0) or first public scene with visible text should index characters once.
        if frame.cursor.turn == 0 && stage.castWithheld != true {
            return stage.paragraphs.contains(where: { !$0.isEmpty && publicText($0) })
                || (!stage.summary.isEmpty && publicText(stage.summary))
        }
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
        guard !value.isEmpty, let evidence, !evidence.isEmpty else { return false }
        let normSources = sources.map(normalizedEvidence)
        let joined = normSources.joined(separator: " ")
        guard evidenceMatches(evidence, in: sources, normalizedSources: normSources, joinedNormalized: joined) else { return false }
        let normEvidence = normalizedEvidence(evidence)
        let normValue = normalizedEvidence(value)
        guard evidence.contains(value) || normEvidence.contains(normValue) else { return false }
        return ([actor.name] + actor.aliases).contains(where: { term in
            !term.isEmpty && (evidence.contains(term) || termSharesAnchor(term, with: evidence))
        })
    }

    private static let recognizedGenders: Set<String> = [
        "男", "女", "男性", "女性", "男子", "女子", "双性", "无性", "中性", "非二元",
        "male", "female", "man", "woman", "non-binary", "nonbinary", "androgynous", "intersex", "agender"
    ]

    /// Validates contextual AI judgment for identity fields (`.gender`, `.apparentAge`, `.age`, `.species`)
    /// when the literal token isn't verbatim in the quote (e.g. "她/少女/师兄/半兽人" in prose),
    /// while rejecting nonsensical placeholders or unsupported fabrications.
    static func isValidContextualValue(_ value: String, for field: StoryPersonField,
                                       actor: StoryCharacterVisualSheet, evidence: String?,
                                       sources: [String]) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !StoryPersonDossier.unknownValues.contains(trimmed.lowercased()),
              publicText(trimmed), !sources.isEmpty else { return false }
        let normSources = sources.map(normalizedEvidence)
        let joined = normSources.joined(separator: " ")
        let strippedJoined = strippedForGrounding(joined)
        if let evidence, !evidence.isEmpty {
            guard evidenceMatches(evidence, in: sources, normalizedSources: normSources,
                                  joinedNormalized: joined, strippedJoined: strippedJoined) else {
                return false
            }
        } else {
            let terms = [actor.name] + actor.aliases
            guard terms.contains(where: { term in
                !term.isEmpty && sources.contains(where: { $0.contains(term) || termSharesAnchor(term, with: $0) })
            }) else { return false }
        }
        switch field {
        case .gender:
            return recognizedGenders.contains(trimmed.lowercased())
        case .apparentAge, .age, .species:
            return trimmed.count <= 24
        default:
            return false
        }
    }

    static let reviewInstructions = """
    核对 castEvidence 中本幕实际到场、可单独辨认的公开人物（也包含已有资料发生更新或新披露的已知角色，包括主角），按首次出场顺序返回顶层 cast 数组，没有则返回 []。群体、旁观人群、地点方位、比喻、仅顺口谈及但未到场或已经离场的人不要新建为新人物，不要把方位和连接词当成人名。
    严格区分人物重要度，每项增加 importance 字段：
    - "major"（重要/主要/可互动角色）：有名有姓的角色、与主角直接对话/交易/冲突/同行的角色、带有鲜明剧情伏笔或明显还会再登场的角色——绝对不要遗漏。
    - "minor"（暂记路人）：仅一句带过、无姓名、无实质剧情推进的一次性背景工具人（如普通门卫、店小二、背景助教、围观甲乙）。
    每人一项：kind 为 "person"，present 为 true，importance 为 "major" 或 "minor"，name 优先使用原文中的姓名或清晰称呼，named 表示是否已揭示真名，aliases 仅列原文明确指向同一人的其他称呼。
    核对输入中的 knownCast（含已有角色 id、名称、别名及简短外貌特征 cue）：若本幕人物（包括跨幕换了称呼的无名角色，或主角）与 knownCast 中某位角色特征一致确为同一人，请直接填入其 id，不要新建重复角色；代称角色若在本幕揭示真名，name 填新真名、named 填 true 并把旧代称放入 aliases，原地升级。evidence 从 castEvidence 中摘录包含该人的公开原句。没有对应 knownCast 时不要发明 id，不确定同一身份时不要合并；不要新建第二个主角。
    核对输入中的 currentlyPresent（上一幕在场配角列表）：若某位已知在场配角在本幕明确离场、被支开/赶走，或场景已明显切换至新地点而其并非同行旅伴（travelling=false）且未随行，请在 cast 中返回该角色并设 present 为 false（填入其 id、name 与离场或转场依据 evidence）。若其仍在现场或作为同行旅伴随行，不要标为离场。
    在同一项的 fields 中补充并随剧情持续更新该人的完整公开档案，优先精炼填写核心大块（不必机械拆碎为大量空白细项）：
    - 基础身份：gender、age、apparentAge、species、identity、faction、occupation、realm、mentor
    - 外貌与装扮：优先用整段自然鲜活的中文写 appearance（整体外貌描写，含五官发色体态气质与辨识特征）、outfit（常驻服饰）、weapon（随身器物）。严格忠于原著设定，绝不擅自增减衣物或篡改角色形象；表述上请使用自然高级的服化剪裁、材质纹理、体态轮廓与光影氛围语言，避免堆砌粗直标签词，适配任意题材世界观。
    - 性情与经历：personality、habits、speech、likes、past、goal、skills
    - 当前近况：location、mood、injuries、condition、action
    关于性别、年龄与种族：正文虽未直接写“男/女”或具体岁数，但若出现明显代词、称谓、种族或外貌特征，请结合语境自然判断并填写；完全看不出线索时留空。已有角色在本幕新披露的年龄、外貌、身份、境界、性情、过往或近况变化，也请直接写入 fields 以便持续更新档案。
    若输入中的时间、地点、天气或本幕摘要缺失，可在顶层附加可选 scene 对象 {"time":"...","location":"...","weather":"...","summary":"一句话公开摘要"}，仅填原文明确写到的公开信息，没写到的留空。
    """

    private static func normalizedEvidence(_ text: String) -> String {
        let folded = text.precomposedStringWithCompatibilityMapping
            .replacingOccurrences(of: "“", with: "\"")
            .replacingOccurrences(of: "”", with: "\"")
            .replacingOccurrences(of: "‘", with: "\"")
            .replacingOccurrences(of: "’", with: "\"")
            .replacingOccurrences(of: "'", with: "\"")
            .replacingOccurrences(of: "「", with: "\"")
            .replacingOccurrences(of: "」", with: "\"")
            .replacingOccurrences(of: "『", with: "\"")
            .replacingOccurrences(of: "』", with: "\"")
        return folded.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    private static let groundingPunctuation = CharacterSet.whitespacesAndNewlines
        .union(.punctuationCharacters)
        .union(CharacterSet(charactersIn: "“”‘’「」『』《》【】（）()[]—–-…·"))

    private static func strippedForGrounding(_ text: String) -> String {
        String(text.precomposedStringWithCompatibilityMapping.unicodeScalars.filter {
            !groundingPunctuation.contains($0)
        }).lowercased()
    }

    /// Lightweight scene-grounding check: prevents completely fabricated off-scene characters
    /// while never falsely dropping valid characters due to trailing ellipses (`……`), quote
    /// normalization (`‘’` vs `“”`), stitched verbatim sentences, or minor punctuation differences.
    private static func evidenceMatches(_ quote: String, in sources: [String], normalizedSources: [String],
                                        joinedNormalized: String, strippedJoined: String? = nil) -> Bool {
        if sources.contains(where: { $0.contains(quote) }) { return true }
        let normQuote = normalizedEvidence(quote)
        guard !normQuote.isEmpty else { return false }
        if normalizedSources.contains(where: { $0.contains(normQuote) }) || joinedNormalized.contains(normQuote) {
            return true
        }
        let targetStripped = strippedJoined ?? strippedForGrounding(joinedNormalized)
        let quoteStripped = strippedForGrounding(normQuote)
        if !quoteStripped.isEmpty, targetStripped.contains(quoteStripped) {
            return true
        }
        // Split on ellipses AND sentence punctuation so trailing `……` or stitched sentences
        // from the same turn verify cleanly against the scene without brittle exact-string drops.
        let segmentSeparators = CharacterSet(charactersIn: "。！？!?\n")
        let ellipsisPieces = normQuote
            .replacingOccurrences(of: "……", with: "\n")
            .replacingOccurrences(of: "…", with: "\n")
            .replacingOccurrences(of: "...", with: "\n")
            .components(separatedBy: segmentSeparators)
            .map { strippedForGrounding($0) }
            .filter { $0.count >= 3 }
        if ellipsisPieces.contains(where: { $0.count >= 4 && targetStripped.contains($0) }) {
            return true
        }
        if !ellipsisPieces.isEmpty && ellipsisPieces.allSatisfy({ targetStripped.contains($0) }) {
            return true
        }
        return false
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
            !$0.dossier.isKnown || ($0.dossier.isArchived && !$0.dossier.isMinorTransient)
        }.flatMap { [$0.name] + $0.aliases }.map(StoryPeople.key))
        let stated = frame.stage.changes.filter { $0.fields["presence"] != nil }
        func isPresenceStated(_ person: StoryCharacterVisualSheet) -> Bool {
            stated.contains { record in
                if let owner = record.id { return owner == person.id }
                return StoryPeople.matches(StoryPeople.key(record.name), person)
            }
        }
        var accepted = rows.isEmpty
        let prose = frame.stage.paragraphs.joined(separator: "\n")
        let normalizedSources = request.publicEvidence.map(normalizedEvidence)
        let joinedNormalized = normalizedSources.joined(separator: " ")
        let strippedJoined = strippedForGrounding(joinedNormalized)
        var present = frame.stage.present ?? (frame.stage.castHints == nil ? frame.state.present ?? [] : [])
        var activelyPresentIDs = Set<UUID>()
        var explicitlyDepartedIDs = Set<UUID>()
        @discardableResult
        func departCharacter(_ person: StoryCharacterVisualSheet, reason: String) -> Bool {
            guard !person.isProtagonist,
                  person.dossier.isKnown,
                  person.dossier.life != .deceased,
                  person.dossier.presence == .present,
                  !person.dossier.isStatusLocked("presence"),
                  !isPresenceStated(person),
                  person.effectiveTurnIndex <= request.turn else { return false }
            let event = StoryPersonEvent(personID: person.id, name: person.name, turn: request.turn,
                                         fields: ["presence": "away"], origin: .story,
                                         evidence: reason, allowCreation: false)
            guard StoryPeople.apply(event, to: &people.sheets) else { return false }
            people.ids.insert(person.id)
            present.removeAll { StoryPeople.matches(StoryPeople.key($0), person) }
            return true
        }
        for row in rows {
            guard let data = row as? [String: Any], StoryStagePrivacy.visible(data),
                  let kind = data["kind"] as? String, let quote = data["evidence"] as? String,
                  !quote.isEmpty,
                  evidenceMatches(quote, in: request.publicEvidence, normalizedSources: normalizedSources,
                                  joinedNormalized: joinedNormalized, strippedJoined: strippedJoined)
            else { continue }
            if kind == "group" { accepted = true; continue }
            if kind == "person", data["present"] as? Bool == false {
                var targetIndex: Int?
                if let key = data["id"] as? String, let id = UUID(uuidString: key),
                   request.knownCast[id] != nil {
                    targetIndex = people.sheets.firstIndex(where: { $0.id == id })
                } else if let rawName = data["name"] as? String {
                    let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                    let key = StoryPeople.key(trimmed)
                    if !key.isEmpty {
                        let candidates = people.sheets.indices.filter {
                            request.knownCast[people.sheets[$0].id] != nil && StoryPeople.matches(key, people.sheets[$0])
                        }
                        if candidates.count == 1 { targetIndex = candidates.first }
                    }
                }
                if targetIndex == nil, let rawAliases = data["aliases"] as? [String], !rawAliases.isEmpty {
                    let aliasKeys = Set(rawAliases.map { StoryPeople.key($0) }.filter { !$0.isEmpty })
                    if !aliasKeys.isEmpty {
                        let candidates = people.sheets.indices.filter { idx in
                            request.knownCast[people.sheets[idx].id] != nil && aliasKeys.contains { StoryPeople.matches($0, people.sheets[idx]) }
                        }
                        if candidates.count == 1 { targetIndex = candidates.first }
                    }
                }
                if let idx = targetIndex {
                    var target = people.sheets[idx]
                    // Even if an unnamed character reveals their real name and leaves in the same turn,
                    // still upgrade their card name and public fields before applying departure.
                    if !target.isProtagonist, target.dossier.isKnown, target.dossier.life != .deceased,
                       target.effectiveTurnIndex <= request.turn,
                       data["named"] as? Bool == true, let rawName = data["name"] as? String {
                        let newName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let validHandle = !newName.isEmpty && newName.count <= 20 && publicText(newName) && StoryPeople.names(newName) == [newName]
                        let grounded = validHandle && (
                            quote.contains(newName) || termSharesAnchor(newName, with: quote) ||
                            request.publicEvidence.contains(where: { $0.contains(newName) }) ||
                            (!strippedForGrounding(newName).isEmpty && strippedJoined.contains(strippedForGrounding(newName)))
                        )
                        let newKey = StoryPeople.key(newName)
                        let conflictsOther = people.sheets.contains {
                            $0.id != target.id && (StoryPeople.key($0.name) == newKey || StoryPeople.matches(newKey, $0))
                        }
                        let rawAliases = (data["aliases"] as? [String] ?? []).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        let linksToTarget = target.firstPublicTitle != nil
                            || rawAliases.contains(where: { StoryPeople.key($0) == StoryPeople.key(target.name) })
                        if grounded, !reserved.contains(newKey), !conflictsOther,
                           !target.dossier.isLocked(.identity), target.sceneIdentityKey == nil,
                           StoryPeople.key(target.name) != newKey, linksToTarget {
                            let prior = target.name
                            target.aliases.removeAll { StoryPeople.key($0) == newKey }
                            if !target.aliases.contains(where: { StoryPeople.key($0) == StoryPeople.key(prior) }) {
                                target.aliases.append(prior)
                            }
                            target.name = newName
                            target.firstPublicTitle = nil
                            target.dossier.remember(turn: request.turn, origin: .story, changes: ["姓名揭示 · " + newName], reason: quote)
                            if target.dossier.isMinorTransient {
                                target.dossier.significance = .major
                                target.dossier.isArchived = false
                                target.dossier.remember(turn: request.turn, origin: .story, changes: ["升格正式人物册"], reason: quote)
                            }
                            people.sheets[idx] = target
                            people.ids.insert(target.id)
                            present.removeAll { StoryPeople.key($0) == StoryPeople.key(prior) }
                        }
                    }
                    if let rawFields = data["fields"] as? [String: Any], StoryStagePrivacy.visible(rawFields) {
                        if applyCastFields(rawFields, to: people.sheets[idx], at: idx, quote: quote,
                                           request: request, people: &people) {
                            filled.insert(people.sheets[idx].id)
                            people.ids.insert(people.sheets[idx].id)
                        }
                    }
                    let refreshed = people.sheets[idx]
                    if departCharacter(refreshed, reason: quote) {
                        explicitlyDepartedIDs.insert(refreshed.id)
                    }
                }
                accepted = true
                continue
            }
            guard kind == "person", data["present"] as? Bool == true, let raw = data["name"] as? String else { continue }
            let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 20, publicText(name), StoryPeople.names(name) == [name] else { continue }
            let isNamed = data["named"] as? Bool == true
            func isValidHandle(_ term: String) -> Bool {
                !term.isEmpty && term.count <= 20 && publicText(term) && StoryPeople.names(term) == [term]
            }
            func attestedInScene(_ term: String) -> Bool {
                guard isValidHandle(term) else { return false }
                if quote.contains(term) || termSharesAnchor(term, with: quote) { return true }
                if request.publicEvidence.contains(where: { $0.contains(term) }) { return true }
                let strippedTerm = strippedForGrounding(term)
                return !strippedTerm.isEmpty && strippedJoined.contains(strippedTerm)
            }
            var claimedSheet: StoryCharacterVisualSheet?
            if let claimed = data["id"], !(claimed is NSNull) {
                let rawKey = (claimed as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if !rawKey.isEmpty {
                    guard let id = UUID(uuidString: rawKey),
                          request.knownCast[id] != nil,
                          let found = people.sheets.first(where: { $0.id == id }) else { continue }
                    claimedSheet = found
                }
            }
            // AI-first trust for unnamed handles (`named == false`) once the row's evidence is grounded
            // in this turn's prose; keep strict name grounding for brand-new `named == true` characters
            // so hallucinated proper names remain blocked.
            if isNamed {
                let matchesClaimed = claimedSheet.map { StoryPeople.key($0.name) == StoryPeople.key(name) } ?? false
                guard matchesClaimed || attestedInScene(name) else { continue }
            }
            let rawAliases = (data["aliases"] as? [String] ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { isValidHandle($0) }
            let aliases = isNamed ? rawAliases.filter(attestedInScene) : rawAliases
            let keys = Set(([name] + aliases).map(StoryPeople.key))
            guard keys.isDisjoint(with: reserved) else { continue }
            let previous: StoryCharacterVisualSheet?
            if let claimedSheet {
                let conflicting = people.sheets.contains { person in
                    person.id != claimedSheet.id && (
                        isNamed
                        ? (keys.contains(StoryPeople.key(person.name)) || StoryPeople.matches(StoryPeople.key(name), person))
                        : ([person.name] + person.aliases).contains { keys.contains(StoryPeople.key($0)) }
                    )
                }
                guard !conflicting else { continue }
                previous = claimedSheet
            } else {
                let matches = people.sheets.filter { person in
                    // A shared occupation is not a link between two different
                    // named people. Either an exact name or a disclosed title
                    // that was itself the old card name can establish a link.
                    if isNamed {
                        return keys.contains(StoryPeople.key(person.name)) || StoryPeople.matches(StoryPeople.key(name), person)
                    }
                    return ([person.name] + person.aliases).contains { keys.contains(StoryPeople.key($0)) }
                }
                guard matches.count <= 1 else { continue }
                previous = matches.first
            }
            // Existing protagonist rows can receive public dossier updates and gentle
            // polishing, but cast review never renames the protagonist or creates a duplicate.
            if let previous, previous.isProtagonist {
                guard previous.dossier.isKnown, !previous.dossier.isArchived,
                      previous.dossier.life != .deceased, previous.effectiveTurnIndex <= request.turn,
                      request.knownCast[previous.id] != nil || people.ids.contains(previous.id) else { continue }
                if let index = people.sheets.firstIndex(where: { $0.id == previous.id }),
                   let rawFields = data["fields"] as? [String: Any], StoryStagePrivacy.visible(rawFields) {
                    let updated = applyCastFields(rawFields, to: previous, at: index, quote: quote,
                                                  request: request, people: &people)
                    if updated {
                        filled.insert(previous.id)
                        people.ids.insert(previous.id)
                        let latest = people.sheets[index]
                        if latest.canStartFirstPortrait && latest.hasPortraitBasics() && !previous.hasPortraitBasics() {
                            people.portraitIDs.insert(previous.id)
                        }
                    }
                }
                activelyPresentIDs.insert(previous.id)
                accepted = true
                continue
            }
            if let previous {
                guard previous.dossier.isKnown, !previous.isProtagonist,
                      !previous.dossier.isArchived || previous.dossier.isMinorTransient,
                      previous.dossier.life != .deceased, previous.effectiveTurnIndex <= request.turn,
                      request.knownCast[previous.id] != nil || people.ids.contains(previous.id) else { continue }
                // A scene or plugin may explicitly say that a mentioned person
                // left. A prose review never reverses that record.
                if previous.dossier.presence != .present, stated.contains(where: { record in
                    if let owner = record.id { return owner == previous.id }
                    return StoryPeople.matches(StoryPeople.key(record.name), previous)
                }) { continue }
            }
            let rawImportance = (data["importance"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let markedMinor = rawImportance == "minor" || rawImportance == "background" || rawImportance == "extra"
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
            actor.dossier.recordAppearance(request.turn)
            if previous == nil {
                actor.firstSeenOffset = StorySceneCast.firstMention([name], in: prose)
                    ?? StorySceneCast.firstMention(aliases, in: prose)
            }
            var revealedRealName = false
            if previous == nil, data["named"] as? Bool == false {
                actor.firstPublicTitle = name
            } else if !locked, data["named"] as? Bool == true,
                      actor.sceneIdentityKey == nil, name != actor.name,
                      (actor.firstPublicTitle == actor.name || aliases.contains(where: { StoryPeople.key($0) == StoryPeople.key(actor.name) })) {
                let prior = actor.name
                actor.aliases.removeAll { StoryPeople.key($0) == StoryPeople.key(name) }
                if !actor.aliases.contains(prior) { actor.aliases.append(prior) }
                actor.name = name
                actor.firstPublicTitle = nil
                actor.dossier.remember(turn: request.turn, origin: .story, changes: ["姓名揭示 · " + name], reason: quote)
                revealedRealName = true
            }
            if previous == nil {
                if markedMinor {
                    actor.dossier.significance = .minor
                    actor.dossier.isArchived = true
                } else if rawImportance == "major" || rawImportance == "supporting" {
                    actor.dossier.significance = rawImportance == "supporting" ? .supporting : .major
                }
            } else if actor.dossier.isMinorTransient {
                let crossTurnRepeat = actor.dossier.appearanceTurns.count >= 2
                if !markedMinor || crossTurnRepeat || revealedRealName {
                    actor.dossier.significance = .major
                    actor.dossier.isArchived = false
                    actor.dossier.remember(turn: request.turn, origin: .story,
                                           changes: ["升格正式人物册"], reason: quote)
                }
            }
            people.sheets[index] = actor
            if let rawFields = data["fields"] as? [String: Any], StoryStagePrivacy.visible(rawFields) {
                if applyCastFields(rawFields, to: actor, at: index, quote: quote,
                                   request: request, people: &people) {
                    filled.insert(id)
                }
            }
            let person = people.sheets[index]
            if previous != person {
                people.ids.insert(id)
                if !person.dossier.isMinorTransient,
                   person.canStartFirstPortrait && person.hasPortraitBasics() && previous?.hasPortraitBasics() != true {
                    people.portraitIDs.insert(id)
                }
            }
            if !person.dossier.isMinorTransient {
                if let existingIdx = present.firstIndex(where: { StoryPeople.matches(StoryPeople.key($0), person) }) {
                    if revealedRealName || StoryPeople.key(present[existingIdx]) != StoryPeople.key(person.name) {
                        present[existingIdx] = person.name
                    }
                } else {
                    present.append(person.name)
                }
            }
            activelyPresentIDs.insert(id)
            accepted = true
        }
        // Layer 2 (clear location change) & Layer 3 (consecutive silent turns) auto-departure:
        // Only runs on turn > 0; never departs protagonist, travelling companions, locked presence,
        // or anyone mentioned in the current turn's prose/evidence.
        if accepted && request.turn > 0 {
            let searchableText = ([prose, frame.stage.summary] + request.publicEvidence).joined(separator: "\n")
            let oldLocation = StoryPeople.key(frame.priorLocation)
            let newLocation = StoryPeople.key(frame.state.location)
            let locationChanged = !oldLocation.isEmpty && !newLocation.isEmpty
                && oldLocation != newLocation
                && !oldLocation.contains(newLocation)
                && !newLocation.contains(oldLocation)
            let snapshotSheets = people.sheets
            for sheet in snapshotSheets {
                guard !sheet.isProtagonist,
                      sheet.dossier.isKnown,
                      sheet.dossier.life != .deceased,
                      sheet.dossier.presence == .present,
                      sheet.dossier.companionship != .travelling,
                      !activelyPresentIDs.contains(sheet.id),
                      !explicitlyDepartedIDs.contains(sheet.id) else { continue }
                let mentionedInTurn = ([sheet.name] + sheet.aliases).contains { term in
                    !term.isEmpty && searchableText.contains(term)
                }
                guard !mentionedInTurn else { continue }
                let lastSeen = sheet.dossier.appearanceTurns.max() ?? sheet.dossier.firstSeenTurn ?? sheet.effectiveTurnIndex
                let silentTurns = request.turn - lastSeen
                if locationChanged && silentTurns > 0 {
                    departCharacter(sheet, reason: "场景已切换至\(frame.state.location)，未随行")
                } else {
                    let threshold = sheet.dossier.isMinorTransient ? 2 : 5
                    if silentTurns >= threshold {
                        departCharacter(sheet, reason: "连续 \(silentTurns) 幕未再出场，自动退场")
                    }
                }
            }
        }
        if accepted {
            frame.stage.present = present
            frame.state.present = present
        }
        return accepted
    }

    /// Applies public dossier updates extracted from the current turn's prose.
    /// - Supports all dossier fields (identity, background, appearance, personality, history, status)
    ///   plus holistic `appearance` / `outfit` / `weapon` / `roleTag` tokens.
    /// - Does NOT block later-turn fact revelations (e.g. age or eye color) after a portrait exists.
    /// - Allows contextual AI judgment for `.gender` and `.apparentAge` as `.inferred` when the
    ///   literal token isn't verbatim in the quote, so later `.story` or `.player` facts can override it.
    private static func applyCastFields(_ rawFields: [String: Any], to actor: StoryCharacterVisualSheet,
                                        at index: Int, quote: String, request: StoryWorldRequest,
                                        people: inout StorySceneCast.Delta) -> Bool {
        var storyFacts = [String: String]()
        var canonFacts = [String: String]()
        var inferredFacts = [String: String]()
        var updatedTokens = false

        for (key, raw) in rawFields {
            let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let rawValue = raw as? String else { continue }
            let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, !StoryPersonDossier.unknownValues.contains(value.lowercased()),
                  publicText(value) else { continue }

            switch trimmedKey.lowercased() {
            case "appearance", "外貌", "外貌描写", "形象":
                if !actor.dossier.isLocked(.face), people.sheets[index].appearanceTokens != value {
                    // Allow filling empty appearance or gently polishing/expanding existing prose
                    // without overwriting locked records.
                    if people.sheets[index].appearanceTokens.isEmpty || !actor.portraitLocked {
                        people.sheets[index].appearanceTokens = value
                        updatedTokens = true
                    }
                }
                continue
            case "outfit", "服饰", "衣着", "常驻服饰":
                if people.sheets[index].outfitTokens != value {
                    people.sheets[index].outfitTokens = value
                    updatedTokens = true
                }
                continue
            case "weapon", "武器", "随身器物", "法宝":
                if people.sheets[index].weaponAndPropsTokens != value {
                    people.sheets[index].weaponAndPropsTokens = value
                    updatedTokens = true
                }
                continue
            case "roletag", "角色定位", "身份定位":
                if !actor.isProtagonist, people.sheets[index].roleTag != value {
                    people.sheets[index].roleTag = value
                    updatedTokens = true
                }
                continue
            default:
                break
            }

            guard let field = StoryPersonField.resolve(trimmedKey),
                  !actor.dossier.isLocked(field) else { continue }

            let existingFact = actor.dossier.fact(field)
            let canAcceptCanon = existingFact == nil
                || existingFact?.value.isEmpty == true
                || existingFact?.origin == .inferred

            if identityEvidence.contains(field) {
                if supported(value, for: actor, evidence: quote, sources: request.publicEvidence) {
                    storyFacts[field.rawValue] = value
                } else if !request.canonEvidence.isEmpty, canAcceptCanon,
                          supported(value, for: actor, evidence: quote, sources: request.canonEvidence) {
                    canonFacts[field.rawValue] = value
                } else if actor.dossier[field].isEmpty,
                          isValidContextualValue(value, for: field, actor: actor, evidence: quote, sources: request.publicEvidence + request.canonEvidence) {
                    // Natural contextual judgment (e.g. "她/少女/师兄/半兽人" -> gender/apparentAge/age/species)
                    // stored as `.inferred` so later explicit revelations or player edits can seamlessly refine it.
                    inferredFacts[field.rawValue] = value
                }
            } else {
                // Non-identity fields (background, appearance, personality, past, status, etc.)
                // evolve continuously with the story while respecting field locks and turn order.
                storyFacts[field.rawValue] = value
            }
        }

        var changed = updatedTokens
        if !inferredFacts.isEmpty {
            if StoryPeople.apply(.init(personID: actor.id, name: actor.name, turn: request.turn,
                                       fields: inferredFacts, origin: .inferred, evidence: quote),
                                 to: &people.sheets) {
                changed = true
            }
        }
        if !canonFacts.isEmpty {
            if StoryPeople.apply(.init(personID: actor.id, name: actor.name, turn: request.turn,
                                       fields: canonFacts, origin: .canon,
                                       evidence: quote.isEmpty ? "原著设定对齐" : quote),
                                 to: &people.sheets) {
                changed = true
            }
        }
        if !storyFacts.isEmpty {
            if StoryPeople.apply(.init(personID: actor.id, name: actor.name, turn: request.turn,
                                       fields: storyFacts, origin: .story, evidence: quote),
                                 to: &people.sheets) {
                changed = true
            }
        }
        if updatedTokens {
            people.sheets[index].effectiveTurnIndex = max(people.sheets[index].effectiveTurnIndex, request.turn)
            people.sheets[index].automaticTurn = request.turn
        }
        return changed
    }
}
