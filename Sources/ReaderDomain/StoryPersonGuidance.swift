import Foundation

extension StoryPeople {
    /// The caller scopes the records to the speaking character's knowledge.
    /// Presence comes from this scene, never from the pin or archive controls.
    public static func guidance(sheets: [StoryCharacterVisualSheet], present: [String],
                                context: String, turn: Int) -> String? {
        let visible = Self.visible(sheets)
        let scene = key(context)
        let names = Names(visible)
        let active = names.active(visible, present: present, context: context)
        var participants: [UUID: String] = [:]
        for sheet in visible where active.contains(sheet.id) || sheet.isProtagonist {
            if let name = ([sheet.name] + sheet.aliases).first(where: { names.owners[key($0)] == sheet.id }) {
                participants[sheet.id] = name
            }
        }
        var rows: [[String: String]] = []
        for sheet in visible where !sheet.isProtagonist && active.contains(sheet.id) {
            guard let name = participants[sheet.id] else { continue }
            let dossier = sheet.dossier
            var record: [String: String] = [:]
            if dossier.life != .unknown && dossier.life != .alive {
                record["玩家所知"] = dossier.life.title
            } else {
                record = dossier.storyCues(scene: scene, turn: turn)
                for (other, bond) in dossier.relations where !bond.isEmpty {
                    if let target = participants[other] { record["对\(target)"] = bond.description }
                }
            }
            if !record.isEmpty {
                record["人物"] = name
                rows.append(record)
            }
        }
        guard !rows.isEmpty else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let encoded = try? encoder.encode(rows) else { return nil }
        return "人物线索与防 OOC 锚点（在场人物各有独立的性格底色、说话方式、利益立场与好感节奏；严禁无故性格突变或为讨好主角强行降智/倒贴，关系推进须有合理剧情过程；结合当下情境自然体现，避免复述标签或替玩家行动）\n"
            + String(decoding: encoded, as: UTF8.self)
    }
}

private extension StoryPersonDossier {
    func storyCues(scene: String, turn: Int) -> [String: String] {
        var result: [String: String] = [:]
        // Keep each present supporting character's core persona stable across turns
        // so long sessions never rotate away their personality, speech style, or stance.
        let corePersona: [StoryPersonField] = [.personality, .speech, .innerSelf, .values]
        for field in corePersona where !self[field].isEmpty {
            result[field.title] = self[field]
        }
        // Secondary traits surface when relevant to the current scene, or gently rotate one at a time.
        let secondary: [StoryPersonField] = [
            .likes, .habits, .goal, .dislikes, .strengths,
            .flaws, .attachment, .skills, .ambition, .obsession, .memories, .past, .regret
        ]
        let available = secondary.filter { !self[$0].isEmpty }
        let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",，、。；;·"))
        func relevant(_ value: String) -> Bool {
            value.lowercased().components(separatedBy: separators)
                .contains { !$0.isEmpty && scene.contains($0) }
        }
        var matchedSecondary = false
        for field in available where scene.contains(field.title) || relevant(self[field]) {
            result[field.title] = self[field]
            matchedSecondary = true
        }
        for (key, value) in customFields where !key.isEmpty && !value.isEmpty {
            if scene.contains(key.lowercased()) || relevant(value) {
                result["设定 · \(key)"] = value
                matchedSecondary = true
            }
        }
        if !matchedSecondary, !available.isEmpty {
            // Give one secondary detail room to surface naturally without repeating every trait.
            let slot = (max(1, turn) - 1) % (available.count + 1)
            if slot < available.count {
                let field = available[slot]
                result[field.title] = self[field]
            }
        }
        for field in [StoryPersonField.injuries, .mood, .condition, .action] where !self[field].isEmpty {
            result[field.title] = self[field]
        }
        return result
    }
}
