import Foundation

/// A stage summary, its lore and the visible ledger are player-facing.
/// Keep the same public boundary when a result came from a shared request.
enum StoryStagePrivacy {
    private static let privateHeading = try! NSRegularExpression(pattern:
        #"(?im)(?:^|[。！？!?，,;；|｜])\h*(?:[-*•#]+\h*)?[【\[]?(?:幕后|隐藏|保密|隐私|仅供模型|未揭晓|未公开|玩家(?:暂|尚|还|并)?不知(?:情)?|秘密|private|hidden|secret)(?:事项|真相|信息|设定|事件|身份|计划|行动|剧情|事实)?(?:[】\]]|\h*[：:;；]|\h*$)"#)
    private static let privateTag = try! NSRegularExpression(pattern:
        #"(?i)<(?:private|hidden|secret|variables|mvu|updatevariable|json_?patch|tool_call|tool_result)\b"#)

    static func hasPrivateMaterial(_ raw: String) -> Bool {
        let span = NSRange(raw.startIndex..., in: raw)
        return privateTag.firstMatch(in: raw, range: span) != nil ||
            privateHeading.firstMatch(in: raw, range: span) != nil
    }

    static func prose(_ raw: String) -> String {
        guard !raw.isEmpty else { return "" }
        let visible = StoryMemorySource(raw).text
        if let marker = privateHeading.firstMatch(in:visible,range:NSRange(visible.startIndex...,in:visible)),
           let range = Range(marker.range,in:visible) {
            let end = "。！？!?，,;；|｜".contains(visible[range.lowerBound]) ? visible.index(after:range.lowerBound) : range.lowerBound
            return visible[..<end].trimmingCharacters(in:.whitespacesAndNewlines)
        }
        return visible.trimmingCharacters(in:.whitespacesAndNewlines)
    }

    /// Only the branch's unguarded, generally accessible rows may be
    /// proposed as write targets. A duplicate of a guarded row stays private.
    static func records(_ rows: [StoryWorldBookRecord], for owner: StorySession) -> [StoryWorldBookRecord] {
        let scan = StoryWorldBook.ScanContext(session:owner)
        let guarded = Set(rows.lazy.filter {
            $0.spoilerGuard || $0.isIdentityBound || $0.triggers?.wasIdentityBound == true
        }.map { $0.content.trimmingCharacters(in: .whitespacesAndNewlines) })
        return rows.filter { row in
            let content = row.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard row.sessionID == owner.id.uuidString, row.enabled,
                  !guarded.contains(content), scan.accepts(row.entry.triggers),
                  !content.isEmpty, prose(row.content) == content
            else { return false }
            return row.keywords.allSatisfy { prose($0) == $0.trimmingCharacters(in:.whitespacesAndNewlines) }
        }
    }

    static func visible(_ item: [String:Any]) -> Bool {
        func flag(_ key: String) -> String? {
            item[key].map { StoryPeople.key(String(describing:$0)) }
        }
        for key in ["hidden","private","secret","spoilerGuard","隐藏","保密"] {
            if let value = flag(key), !["0","false","no","否"].contains(value) { return false }
        }
        for key in ["known","isKnown","playerKnows","publicExcerpt","玩家已知","已公开"] {
            if let value = flag(key), !["1","true","yes","是"].contains(value) { return false }
        }
        for key in ["visibility","可见性"] {
            if let scope = flag(key), !["public","visible","known","公开","已知","玩家已知"].contains(scope) {
                return false
            }
        }
        return true
    }

    /// Do not salvage an identifier, a target name, or a corrected field
    /// by splicing text across a hidden block. Reject that particular update.
    private static func safeUpdate(_ item: [String:Any]) -> Bool {
        guard visible(item) else { return false }
        func plain(_ value: String) -> Bool { prose(value) == value.trimmingCharacters(in:.whitespacesAndNewlines) }
        for value in item.values {
            if let text = value as? String, !plain(text) { return false }
            if let list = value as? [String], !list.allSatisfy(plain) { return false }
        }
        if let fields = item["fields"] as? [String:Any] {
            guard visible(fields), fields.values.compactMap({ $0 as? String }).allSatisfy(plain) else { return false }
        }
        return true
    }

    static func reply(_ raw: String, publicInput: String) throws -> StoryBranchAnalysis {
        let answer = try StoryAutomaticSections.object(raw)
        let disclosure = StoryAutomaticDisclosure(answer, sources:[publicInput])
        guard var document = disclosure.publicStage(answer) else { throw StoryGenerationError.incomplete }
        if let summary = document["summary"] as? String { document["summary"] = prose(summary) }
        for key in ["entries","continuityFacts","visualUpdates","offstageUpdates"] {
            if let rows = document[key] as? [[String:Any]] { document[key] = rows.filter(safeUpdate) }
        }
        if let anchor = document["stateAnchor"] as? [String:Any], !safeUpdate(anchor) {
            document.removeValue(forKey:"stateAnchor")
        }
        if let altered = document["alteredCanon"] as? [String] {
            document["alteredCanon"] = altered.compactMap { item -> String? in
                let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty, prose(trimmed) == trimmed else { return nil }
                return trimmed
            }
        }
        return try JSONDecoder().decode(StoryBranchAnalysis.self,from:JSONSerialization.data(withJSONObject:document))
    }

    static func repeatsSummary(_ text: String, at sequence: Int, in turns: [[String:Any]]) -> Bool {
        guard let last = turns.last, last["sequence"] as? Int == sequence else { return false }
        return (last["narration"] as? String)?.contains(text) == true ||
            (last["action"] as? String)?.contains(text) == true
    }

    /// Reuse the parsed public summary, including one removed from the displayed
    /// text by a preset. Never read the private world state into the stage input.
    static func sceneSummary(for source: StoryIllustrationSource, owner: StorySession, defaults: UserDefaults) -> String? {
        let settings = StoryWorldSettings.load(defaults:defaults)
        guard settings.enabled, !owner.isPureTavern,
              settings.extraction.presetSummaries || settings.extraction.pluginVariables,
              let frame = StoryWorldJournal.latest(owner.id, through:source.sequence, defaults:defaults),
              frame.cursor.turn == source.sequence, frame.source == source else { return nil }
        if frame.stage.managed.contains("summary") {
            guard settings.extraction.pluginVariables else { return nil }
        } else if !settings.extraction.presetSummaries { return nil }
        let value = frame.stage.summary.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !value.isEmpty, prose(value) == value, !hasPrivateMaterial(value) else { return nil }
        return value
    }

    static func nonempty(_ value: String?) -> String? {
        guard let text = value?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }

    /// The comparison and the wire projection are intentionally the same.
    /// IDs are used only on this device, never added to the model's JSON.
    struct Person: Hashable, Sendable {
        let id: UUID
        let name, appearance, outfit, roleTag, favorabilityTier, weapon: String
        let isProtagonist: Bool

        init?(_ sheet: StoryCharacterVisualSheet, through sequence: Int) {
            let publicName = StoryStagePrivacy.prose(sheet.name)
            guard sheet.dossier.isKnown, sheet.effectiveTurnIndex <= sequence, !publicName.isEmpty,
                  publicName == sheet.name.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
            id = sheet.id
            name = publicName
            isProtagonist = sheet.isProtagonist
            appearance = StoryStagePrivacy.prose(StoryAppearance.description(of: sheet))
            outfit = StoryStagePrivacy.prose(sheet.outfitTokens)
            roleTag = StoryStagePrivacy.prose(sheet.roleTag)
            favorabilityTier = sheet.favorabilityTier.rawValue
            weapon = StoryStagePrivacy.prose(sheet.weaponAndPropsTokens)
        }

        var context: [String:Any] {
            ["name": name, "isProtagonist": isProtagonist, "appearance": appearance, "outfit": outfit,
             "roleTag": roleTag, "favorabilityTier": favorabilityTier, "weapon": weapon]
        }
    }

    struct Fact: Hashable, Sendable {
        let id: UUID
        let kind, subject, detail: String

        init?(_ fact: StoryContinuityFact, through sequence: Int) {
            guard fact.effectiveTurnIndex <= sequence, (fact.turnSequence ?? 0) <= sequence else { return nil }
            let topic = StoryStagePrivacy.prose(fact.subject)
            let text = StoryStagePrivacy.prose(fact.detail)
            guard !topic.isEmpty, !text.isEmpty, topic == fact.subject.trimmingCharacters(in: .whitespacesAndNewlines),
                  text == fact.detail.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
            id = fact.id
            kind = fact.kind.rawValue
            subject = topic
            detail = text
        }

        var context: [String:String] { ["kind": kind, "subject": subject, "detail": detail] }
    }
}
