import Foundation

public enum StoryFontFamilyOption: String, CaseIterable, Codable, Equatable, Sendable {
    case followStyle, systemSerif, systemSans, systemRounded, kaiti, customImported
}

public struct StoryReadingTypography: Codable, Equatable, Sendable {
    public var fontFamily: StoryFontFamilyOption
    public var customFontID: String?
    public var fontSize: Double
    public var lineSpacing: Double
    public var paragraphSpacing: Double
    public var followPresetHTMLFont: Bool

    public init(fontFamily: StoryFontFamilyOption = .followStyle, customFontID: String? = nil,
                fontSize: Double = 17, lineSpacing: Double = 9, paragraphSpacing: Double = 13,
                followPresetHTMLFont: Bool = true) {
        self.fontFamily = fontFamily; self.customFontID = customFontID; self.fontSize = fontSize
        self.lineSpacing = lineSpacing; self.paragraphSpacing = paragraphSpacing
        self.followPresetHTMLFont = followPresetHTMLFont
    }

    public static let `default` = StoryReadingTypography()
    public var isDefault: Bool { validated == .default }

    public var validated: StoryReadingTypography {
        var result = self
        func clamp(_ value: Double, _ range: ClosedRange<Double>, fallback: Double) -> Double {
            value.isNaN ? fallback : min(range.upperBound, max(range.lowerBound, value))
        }
        result.fontSize = clamp(fontSize, 13...30, fallback: Self.default.fontSize)
        result.lineSpacing = clamp(lineSpacing, 2...20, fallback: Self.default.lineSpacing)
        result.paragraphSpacing = clamp(paragraphSpacing, 6...28, fallback: Self.default.paragraphSpacing)
        if let id = customFontID, id.utf8.count == 64,
           id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) {
            return result
        }
        result.customFontID = nil
        if fontFamily == .customImported { result.fontFamily = .followStyle }
        return result
    }
}

public enum StoryTypographyStore {
    public static let storageKey = "story.reading.typography.v1"

    public static func load(defaults: UserDefaults = .standard) -> StoryReadingTypography {
        guard let data = defaults.data(forKey: storageKey),
              let settings = try? JSONDecoder().decode(StoryReadingTypography.self, from: data) else { return .default }
        return settings.validated
    }

    public static func save(_ settings: StoryReadingTypography, defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(settings.validated) { defaults.set(data, forKey: storageKey) }
    }

    public static func reset(defaults: UserDefaults = .standard) {
        defaults.removeObject(forKey: storageKey)
    }
}
