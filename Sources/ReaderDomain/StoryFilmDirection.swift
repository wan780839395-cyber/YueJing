import Foundation

/// Only what was used for this version. The render never writes personality,
/// inferred poses, user preferences or generated image content back to the story.
public struct StoryFilmReport: Equatable, Sendable, Codable {
    public var beat = ""
    public var camera = ""
    public var light = ""
    public var acting: [String] = []
    public var continuity: [String] = []
    public var art: [String] = []
    public var preferences: [String] = []
    public var people: [String] = []
    public var source: String = ""
    public var previousTurn: Int?
    public var origin: StoryFilmOrigin?

    public var directions: [String] {
        var result = [String]()
        if !beat.isEmpty { result.append("本镜节奏 · " + beat) }
        if !camera.isEmpty { result.append(camera) }
        if !light.isEmpty { result.append(light) }
        if !acting.isEmpty {
            result.append("表演参考，仅在动作允许时选用，不摆拍，不增加物件或剧情\n" + acting.joined(separator: "\n"))
        }
        if !continuity.isEmpty {
            result.append("此前可见状态，只有在现场仍成立时才延续，本镜已发生的变化优先\n" + continuity.joined(separator: "\n"))
        }
        if !art.isEmpty {
            result.append("美术处理，只调整已在场的人物和环境，不改变衣着、身份或世界设定\n" + art.joined(separator: "\n"))
        }
        if !preferences.isEmpty {
            result.append("玩家审美偏好，仅影响呈现方式，服从原文与本镜修改\n" + preferences.joined(separator: "\n"))
        }
        return result
    }
}

struct StoryFilmCarry: Equatable, Sendable {
    struct Cue: Equatable, Sendable {
        let text: String
        var other: UUID?
    }

    let source: StoryIllustrationSource
    let observations: [UUID: [Cue]]
    let identities: [UUID: UUID]
    struct PlaceCue: Equatable, Sendable {
        let text: String
        let namesActor: Bool
    }
    let locations: [UUID: [PlaceCue]]

    init(source: StoryIllustrationSource, cues: String, people: [StoryCharacterVisualSheet],
         locations: [StoryCinemaLocation] = [], viewpoint: String? = nil) {
        self.source = source
        let known = Self.visiblePeople(people, viewpoint: viewpoint)
        observations = StoryFilmDirection.clauses(cues, people: known)
        self.locations = StoryFilmDirection.placeDetails(cues, people: known, places: locations)
        identities = Dictionary(known.map { ($0.id, $0.bodyIdentity ?? $0.id) }, uniquingKeysWith: { first, _ in first })
    }

    static func visiblePeople(_ sheets: [StoryCharacterVisualSheet], viewpoint: String?) -> [StoryCharacterVisualSheet] {
        var known = sheets.filter { $0.dossier.isKnown }
        if let viewpoint, let i = StoryPeople.uniqueIndex(name: viewpoint, in: known),
           known[i].isProtagonist, known[i].locked {
            known[i].aliases.append(contentsOf: ["你", "you"])
        }
        return known
    }

    static func allowed(_ settings: StoryCinemaSettings, defaults: UserDefaults = .standard) -> Bool {
        guard settings[.identity].enabled || settings[.scene].enabled, settings[.continuity].enabled,
              StoryInlineImageGuidance.includeSceneFacts(defaults: defaults) else { return false }
        let world = StoryWorldSettings.load(defaults: defaults)
        return world.enabled && world.visualContinuity
    }
}

enum StoryFilmDirection {
    /// Aliases and speaker ownership have already been resolved for this time.
    /// Never send these local classification inputs to either model.
    static func planningPerformance(_ people: [StoryCharacterVisualSheet], turn: Int) -> [String] {
        guard !people.isEmpty else { return [] }
        // An end-of-turn mood or movement must not direct an earlier moment.
        let cast = casting(people, current: [:], through: turn, planning: true)
        return StoryFilmLanguage.advise(focus: "", preceding: "", cast: cast, stage: [],
                                        position: 0, style: "adaptive")?.acting ?? []
    }

    private static func casting(_ people: [StoryCharacterVisualSheet], current: [UUID: [String]],
                                through turn: Int?, planning: Bool = false) -> [StoryFilmLanguage.Casting] {
        func established(_ fact: StoryPersonFact) -> Bool {
            guard let turn else { return true }
            return fact.turn < turn || (fact.turn == turn && fact.establishedIdentity)
        }
        let visible = people.filter { $0.dossier.isKnown }
        let indices = Dictionary(visible.enumerated().map { ($0.element.id, $0.offset) },
                                 uniquingKeysWith: { first, _ in first })
        return visible.map { actor in
            let dossier = actor.dossier
            func known(_ field: StoryPersonField) -> String {
                guard let fact = dossier.fact(field), established(fact),
                      !StoryStagePrivacy.hasPrivateMaterial(fact.value) else { return "" }
                return fact.value
            }
            var relationships = [StoryFilmLanguage.Partner]()
            // Consult existing bonds only, in cast order. A crowd scene
            // with few links should not generate every possible pair.
            let partners = dossier.relations.keys.compactMap { indices[$0] }.sorted()
            for index in partners {
                let other = visible[index]
                guard other.id != actor.id, let bond = dossier.relations[other.id] else { continue }
                var axes = [String: String]()
                for (axis, item) in bond.dimensions where established(item) {
                    if !StoryStagePrivacy.hasPrivateMaterial(item.value) { axes[axis] = item.value }
                }
                if !axes.isEmpty { relationships.append(.init(name: other.name, bond: axes)) }
            }
            let visible = (current[actor.id] ?? []).joined(separator: " ")
            return .init(name: actor.name, temperament: known(.personality), habit: known(.habits),
                         experience: known(.past) + " " + known(.memories),
                         emotion: planning ? "" : known(.mood), partners: relationships, observed: visible)
        }
    }

    /// Visible clauses only. An unnamed sentence is never assigned to the previous
    /// speaker, and an ambiguous name cannot inherit either actor's state.
    fileprivate static func clauses(_ text: String, people: [StoryCharacterVisualSheet]) -> [UUID: [StoryFilmCarry.Cue]] {
        guard !text.isEmpty, !people.isEmpty else { return [:] }
        let names = StoryPeople.Names(people)
        let hits = names.matches(in: text)
        let targets = ["递给", "交给", "朝向", "望向", "看向", "注视", "看着", "盯着", "走向", "面向", "跟着", "拉住", "站在", "靠近", "背对"]
        var result: [UUID: [StoryFilmCarry.Cue]] = [:]
        var object: Int?
        for (index, hit) in hits.enumerated() {
            if object == index { continue }
            let following = index + 1 < hits.count ? hits[index + 1] : nil
            let end = following?.range.lowerBound ?? text.endIndex
            let span = text[hit.range.upperBound..<end]
            let sentence = span.prefix { !"。！？；;!?\n".contains($0) }
            for raw in sentence.split(whereSeparator: { "，,".contains($0) }) {
                let clause = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clause.isEmpty, !names.hasAmbiguousMention(in: clause),
                      !StoryStagePrivacy.hasPrivateMaterial(clause) else { continue }
                if targets.contains(where: { clause.hasSuffix($0) }) {
                    guard let following, raw.endIndex == span.endIndex else { continue }
                    object = index + 1
                    let relation = clause + String(text[following.range])
                    result[hit.id, default: []].append(.init(text: relation, other: following.id))
                } else {
                    result[hit.id, default: []].append(.init(text: clause))
                }
            }
        }
        return result
    }

    /// Carry only environmental observations tied to a single registered location.
    /// Unattributed dialogue, an unseen room and a previous image never establish facts.
    fileprivate static func placeDetails(_ text: String, people: [StoryCharacterVisualSheet],
                                         places: [StoryCinemaLocation]) -> [UUID: [StoryFilmCarry.PlaceCue]] {
        guard !places.isEmpty else { return [:] }
        let names = StoryPeople.Names(people)
        // Scan names once per scene. Substrings keep the original indices.
        let hits = names.matches(in: text)
        var hit = 0
        var details: [UUID: [StoryFilmCarry.PlaceCue]] = [:]
        // The caller already limits this input to witnessed narration in the
        // current scene. A single location can span several sentences. A
        // second, ambiguous setting ends attribution until it is clear again.
        var active: UUID?
        for sentence in text.split(whereSeparator: { "。！？；;!?\n".contains($0) }) {
            let line = String(sentence)
            let mentioned = places.filter { $0.appears(in: line) }
            if !mentioned.isEmpty { active = mentioned.count == 1 ? mentioned.first?.id : nil }
            guard let site = active else { continue }
            for part in sentence.split(whereSeparator: { "，,".contains($0) }) {
                let clause = part.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !clause.isEmpty, !StoryStagePrivacy.hasPrivateMaterial(clause) else { continue }
                // A person interacting with a fixture may invalidate its last
                // known state. Never copy that person's action into the next set.
                while hit < hits.count, hits[hit].range.upperBound <= part.startIndex { hit += 1 }
                let named = (hit < hits.count && hits[hit].range.lowerBound < part.endIndex)
                    || names.hasAmbiguousMention(in: clause)
                details[site, default: []].append(.init(text: clause, namesActor: named))
            }
        }
        return details
    }

    static func build(focus: String, cues: String, facts: String, prior: StoryFilmCarry?,
                      position: Int, turn: Int?, people: [StoryCharacterVisualSheet], settings: StoryCinemaSettings,
                      action: StoryCinemaAction, defaults: UserDefaults, source: String,
                      places: [StoryCinemaLocation] = [], leadIn: String = "", viewpoint: String? = nil) -> StoryFilmReport {
        var report = StoryFilmReport()
        report.source = source
        report.people = people.map(\.name)
        report.art = settings.design.directions(settings, cues: cues + "\n" + facts, people: people, turn: turn)
        report.preferences = StoryCinemaTaste.directions(for: settings, action: action, defaults: defaults)
        let board = settings[.storyboard]
        let camera = settings[.camera]
        let light = settings[.lighting]
        let acting = settings[.performance].enabled && settings[.identity].enabled
        let useMemory = prior != nil && StoryFilmCarry.allowed(settings, defaults: defaults)
        let names = StoryFilmCarry.visiblePeople(people, viewpoint: viewpoint)
        let current = (acting || useMemory) ? clauses(cues, people: names).mapValues { $0.map(\.text) } : [:]
        let cast = acting ? casting(people, current: current, through: turn) : []
        var stage = [StoryFilmLanguage.Stage]()
        if useMemory, let prior, let turn, turn > 0, prior.source.sequence == turn - 1 {
            let scene = cues + "\n" + facts
            let sites = settings[.scene].enabled ? places.filter { $0.appears(in: scene) } : []
            let samePlace = sites.isEmpty || (sites.count == 1 && (prior.locations.isEmpty ||
                            (prior.locations.count == 1 && prior.locations[sites[0].id] != nil)))
            if samePlace && settings[.identity].enabled {
                let present = people.filter { prior.identities[$0.id] == ($0.bodyIdentity ?? $0.id) }
                let ids = Set(present.map(\.id))
                for person in present {
                    guard let previous = prior.observations[person.id] else { continue }
                    let history = previous.filter { $0.other.map(ids.contains) ?? true }.map(\.text)
                    stage.append(.init(name: person.name, prior: history, current: current[person.id] ?? []))
                }
            }
            if samePlace, let site = sites.first, let details = prior.locations[site.id] {
                let now = placeDetails(scene, people: people, places: sites)[site.id] ?? []
                let interactions = (details + now).filter(\.namesActor).map(\.text)
                stage.append(.init(name: site.name, prior: details.map(\.text), current: now.map(\.text),
                                   environment: true, interactions: interactions))
            }
        }
        guard let advice = StoryFilmLanguage.advise(focus: focus, preceding: leadIn, cast: cast,
                                                    stage: stage, position: position,
                                                    style: board.enabled ? board.optionID : "") else { return report }
        if board.enabled && board.optionID != "custom" { report.beat = advice.beat }
        if camera.enabled, camera.optionID == "adaptive", !action.changesCamera,
           !(board.enabled && board.optionID == "pov") { report.camera = advice.camera }
        if light.enabled && light.optionID == "adaptive" { report.light = advice.light }
        report.acting = advice.acting
        report.continuity = advice.memory
        if !advice.memory.isEmpty { report.previousTurn = prior?.source.sequence }
        return report
    }
}
