import Foundation

public enum StoryArtPart: String, CaseIterable, Codable, Sendable {
    case character, wardrobe, architecture, palette, effects

    public var title: String {
        switch self {
        case .character: "人物审美"
        case .wardrobe: "服饰与材质"
        case .architecture: "建筑与环境"
        case .palette: "色彩与光影"
        case .effects: "特效与气氛"
        }
    }

    public var suggestions: [String] {
        switch self {
        case .character: ["自然质感，保留个体差异", "东方古典，眉眼含蓄", "清透线稿，神态生动"]
        case .wardrobe: ["朴素棉麻，衣褶有重量", "细腻丝织，暗纹随光显现", "依角色身份区分用料与磨损"]
        case .architecture: ["木构院落，檐下留白", "山水相依，建筑顺应地势", "保留生活痕迹与时代材质"]
        case .palette: ["低饱和，自然反射", "暖灰底色，局部冷光", "墨色层次，保留深暗处"]
        case .effects: ["克制微光，照亮附近材质", "以烟尘与衣角反应体现力量", "水墨晕染，余韵渐散"]
        }
    }

    var module: StoryCinemaModule {
        switch self {
        case .character: .identity
        case .architecture: .scene
        case .palette: .lighting
        case .wardrobe, .effects: .art
        }
    }
}

/// Visual conventions are optional and portable with the art module. They
/// never change an identity, make an object present, or supply a new location.
public struct StoryCinemaArt: Codable, Equatable, Sendable {
    public struct Motif: Identifiable, Codable, Equatable, Sendable {
        public var id = UUID()
        public var name: String
        public var design: String
        public init(name: String, design: String) {
            self.name = name
            self.design = design
        }
    }

    private var details = [String: String]()
    public var motifs: [Motif] = []
    public init() {}

    public subscript(_ part: StoryArtPart) -> String {
        get { details[part.rawValue] ?? "" }
        set { details[part.rawValue] = newValue.isEmpty ? nil : newValue }
    }
    public var isEmpty: Bool { details.isEmpty && motifs.isEmpty }
    var valid: Bool {
        details.keys.allSatisfy { StoryArtPart(rawValue: $0) != nil } &&
        Set(motifs.map(\.id)).count == motifs.count &&
        motifs.allSatisfy { !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !$0.design.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    var summary: [String] {
        StoryArtPart.allCases.compactMap { part in
            self[part].isEmpty ? nil : part.title + " · " + self[part]
        } + motifs.map { $0.name + " · " + $0.design }
    }

    func directions(_ cinema: StoryCinemaSettings, cues: String, people: [StoryCharacterVisualSheet], turn: Int?) -> [String] {
        guard cinema[.art].enabled, !isEmpty else { return [] }
        var result = StoryArtPart.allCases.compactMap { part -> String? in
            let note = self[part].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !note.isEmpty, cinema[part.module].enabled else { return nil }
            return part.title + " · " + note
        }
        if cinema[.scene].enabled {
            for motif in motifs {
                let term = StoryPeople.key(motif.name)
                guard !term.isEmpty else { continue }
                if !StoryPeople.Names.ranges(of: term, in: cues).isEmpty {
                    result.append(motif.name + " · " + motif.design)
                } else if cinema[.identity].enabled {
                    // A known person's school can affect their clothing. Never
                    // infer that the scene takes place at that school.
                    let members = people.filter { person in
                        guard person.dossier.isKnown, let faction = person.dossier.fact(.faction),
                              StoryPeople.key(faction.value) == term, !StoryStagePrivacy.hasPrivateMaterial(faction.value) else { return false }
                        guard let turn else { return true }
                        return faction.turn < turn || (faction.turn == turn && faction.establishedIdentity)
                    }
                    if !members.isEmpty {
                        result.append("仅用于" + members.map(\.name).joined(separator: "、") + "的服饰细节 · " + motif.design)
                    }
                }
            }
        }
        return result
    }
}

/// Local, explicitly saved preferences. Kept out of all shareable presets,
/// character metadata, turn history, suggestions and image feedback.
public struct StoryCinemaTaste: Codable, Equatable, Sendable, Identifiable {
    public let id: UUID
    public var module: StoryCinemaModule
    public var text: String
    public var enabled: Bool

    public init(id: UUID = UUID(), module: StoryCinemaModule, text: String, enabled: Bool = true) {
        self.id = id
        self.module = module
        self.text = text
        self.enabled = enabled
    }

    public static let choices: [StoryCinemaModule] = [.camera, .art, .lighting, .performance, .scene, .storyboard]
    private static let key = "story.cinema.confirmedTaste.v1"

    public static func load(defaults: UserDefaults = .standard) -> [Self] {
        guard let data = defaults.data(forKey: key),
              let rows = try? JSONDecoder().decode([Self].self, from: data) else { return [] }
        return rows
    }

    public static func save(_ rows: [Self], defaults: UserDefaults = .standard) throws {
        guard rows.allSatisfy({ choices.contains($0.module) && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }),
              rows.count == Set(rows.map(\.id)).count else { throw StoryCinemaPreset.Failure.invalid }
        if rows.isEmpty { defaults.removeObject(forKey: key) }
        else { defaults.set(try JSONEncoder().encode(rows), forKey: key) }
    }

    static func directions(for cinema: StoryCinemaSettings, action: StoryCinemaAction,
                           defaults: UserDefaults) -> [String] {
        load(defaults: defaults).compactMap { row in
            guard row.enabled, choices.contains(row.module), cinema[row.module].enabled,
                  !action.changesCamera || (row.module != .camera && row.module != .storyboard),
                  action != .style || row.module != .art else { return nil }
            return row.module.title + " · " + row.text
        }
    }
}
