import Foundation

/// Selective portable modules, without branch state, endpoint IDs, provider settings or auto-send switches.
public struct StoryWorldPackage: Sendable, Identifiable {
    public let id = UUID()
    public let data: Data
    public let modules: Set<StoryWorldSettings.Module>
    public let cinema: StoryCinemaPreset?
    private let worldData, cinemaData: Data?

    private static func object(_ data: Data) throws -> [String:Any] {
        guard let object = try JSONSerialization.jsonObject(with:data) as? [String:Any] else { throw StoryTaskProblem.unsupported }
        return object
    }
    private static func bytes(_ value: Any) throws -> Data {
        guard let object = value as? [String: Any], JSONSerialization.isValidJSONObject(object) else {
            throw StoryTaskProblem.unsupported
        }
        return try JSONSerialization.data(withJSONObject:object, options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes])
    }

    public static func export(_ settings: StoryWorldSettings, modules: Set<StoryWorldSettings.Module>,
                              includeCinema: Bool, defaults: UserDefaults = .standard) throws -> Data {
        guard !modules.isEmpty || includeCinema else { throw StoryTaskProblem.unsupported }
        var package: [String:Any] = ["format":"yuejing.production.v1"]
        if !modules.isEmpty { package["world"] = try object(settings.export(modules)) }
        if includeCinema { package["cinema"] = try object(StoryCinemaPreset.export(defaults:defaults)) }
        return try bytes(package)
    }

    public init(data: Data) throws {
        let raw = try Self.object(data)
        let world: Data?, cinema: Data?
        switch raw["format"] as? String {
        case "yuejing.production.v1":
            world = try raw["world"].map { try Self.bytes($0) }
            cinema = try raw["cinema"].map { try Self.bytes($0) }
        case "yuejing.world.v1":
            world = data
            cinema = nil
        case nil:
            world = nil
            cinema = data
        default: throw StoryTaskProblem.unsupported
        }
        guard world != nil || cinema != nil else { throw StoryTaskProblem.unsupported }
        var available = Set<StoryWorldSettings.Module>()
        if let world {
            _ = try StoryWorldSettings().importing(world)
            let fields = try Self.object(world)
            if fields["portraitPrompt"] != nil { available.insert(.portrait) }
            if fields["peoplePrompt"] != nil { available.insert(.people) }
            if fields["worldPrompt"] != nil || fields["worldBookPrompt"] != nil || fields["calendar"] != nil || fields["activity"] != nil { available.insert(.world) }
            if fields["extraction"] != nil { available.insert(.rules) }
        }
        self.modules = available
        self.worldData = world
        self.cinemaData = cinema
        self.cinema = try cinema.map { try StoryCinemaPreset.decode($0) }
        self.data = try Self.bytes(raw)
    }

    public func applying(to settings: StoryWorldSettings, modules: Set<StoryWorldSettings.Module>,
                         includeCinema: Bool, defaults: UserDefaults = .standard) throws -> StoryWorldSettings {
        let selected = self.modules.intersection(modules)
        guard !selected.isEmpty || (includeCinema && cinemaData != nil) else { throw StoryTaskProblem.unsupported }
        var revised = settings
        if let worldData, !selected.isEmpty {
            let imported = try settings.importing(worldData)
            if selected.contains(.portrait) { revised.portraitPrompt = imported.portraitPrompt }
            if selected.contains(.people) { revised.peoplePrompt = imported.peoplePrompt }
            if selected.contains(.world) {
                revised.activity = imported.activity
                revised.worldPrompt = imported.worldPrompt
                revised.worldBookPrompt = imported.worldBookPrompt
                revised.daysPerYear = imported.daysPerYear
                revised.daysPerMonth = imported.daysPerMonth
                revised.hoursPerDay = imported.hoursPerDay
            }
            if selected.contains(.rules) { revised.extraction = imported.extraction }
        }
        if let cinemaData, includeCinema { try StoryCinemaPreset.apply(cinemaData, defaults:defaults) }
        return revised
    }
}
