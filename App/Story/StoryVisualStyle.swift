import Foundation
import ReaderDomain
import SwiftUI
import UIKit

@MainActor
enum StorySafeSymbol {
    private static var availability: [String: Bool] = [:]

    private static func available(_ name: String) -> Bool {
        if let found = availability[name] { return found }
        let found = UIImage(systemName: name) != nil
        availability[name] = found
        return found
    }

    static func resolved(_ primary: String, fallback: String = "circle") -> String {
        if available(primary) { return primary }
        return available(fallback) ? fallback : "circle"
    }
}

/// Reading spacing density tier for Story theater prose.
enum StoryReadingDensity: String, CaseIterable, Equatable, Sendable {
    case compact = "compact"
    case comfortable = "comfortable"
    case relaxed = "relaxed"

    static let storageKey = "story.reading.density"

    var displayName: String {
        switch self {
        case .compact: return "紧致"
        case .comfortable: return "舒适"
        case .relaxed: return "宽松"
        }
    }

    var horizontalInset: CGFloat {
        switch self {
        case .compact: return 16
        case .comfortable: return 22
        case .relaxed: return 28
        }
    }

    var lineSpacingDelta: CGFloat {
        switch self {
        case .compact: return -1.5
        case .comfortable: return 1.5
        case .relaxed: return 4.0
        }
    }

    var paragraphSpacingDelta: CGFloat {
        switch self {
        case .compact: return -2.0
        case .comfortable: return 3.0
        case .relaxed: return 7.0
        }
    }

    static func resolved(from raw: String) -> StoryReadingDensity {
        StoryReadingDensity(rawValue: raw) ?? .comfortable
    }
}

enum StoryWorldMotif: String, CaseIterable, Sendable {
    case cloud, bamboo, court, arch, orbit, editorial, mystery, plain

    var symbol: String {
        switch self {
        case .cloud: return "cloud"
        case .bamboo: return "leaf"
        case .court: return "building.columns"
        case .arch: return "moon.stars"
        case .orbit: return "scope"
        case .editorial: return "text.alignleft"
        case .mystery: return "eye"
        case .plain: return "book.closed"
        }
    }

    fileprivate var recipe: StoryVisualRecipe {
        let values: (String, String, String)
        switch self {
        case .cloud: values = ("inkPaper", "inkPetals", "calligraphicHeader")
        case .bamboo: values = ("inkPaper", "rainFog", "classicSerif")
        case .court: values = ("warmAmber", "inkPetals", "calligraphicHeader")
        case .arch: values = ("noirBrass", "warmDust", "classicSerif")
        case .orbit: values = ("deepOrbit", "starOrbit", "editorialSans")
        case .editorial: values = ("default", "calm", "editorialSans")
        case .mystery: values = ("crimsonMist", "embers", "classicSerif")
        case .plain: return .standard
        }
        return StoryVisualRecipe(palette: values.0, atmosphere: values.1, typography: values.2) ?? .standard
    }

    fileprivate func colors(dark: Bool, eldritch: Bool) -> (name: String, page: Int, accent: Int) {
        switch self {
        case .cloud: return dark ? ("苍青夜墨", 0x112326, 0x8ECFC0) : ("月白宣纸", 0xF2F6F2, 0x22695D)
        case .bamboo: return dark ? ("墨竹", 0x17221F, 0xF2937D) : ("江湖麻纸", 0xF3EFE3, 0x9B392A)
        case .court: return dark ? ("黛褐朱印", 0x241D1A, 0xEFA582) : ("绢黄朱印", 0xF8EED8, 0x92352E)
        case .arch: return dark ? ("藏蓝古金", 0x121D32, 0xE3BE7B) : ("羊皮古金", 0xF7F0DE, 0x79571D)
        case .orbit: return dark ? ("深靛星图", 0x10192C, 0x78D7EE) : ("冷白星图", 0xF0F5FA, 0x176583)
        case .editorial: return dark ? ("石墨夜刊", 0x1B1C20, 0xAFC5EA) : ("雾白日刊", 0xF4F5F5, 0x405D79)
        case .mystery:
            if eldritch { return dark ? ("幽海铜绿", 0x122122, 0x7AC8B7) : ("雾港铜绿", 0xECF1EC, 0x216356) }
            return dark ? ("煤黑酒红", 0x211B22, 0xEC9FB0) : ("冷灰酒红", 0xF1EFF1, 0x8A354A)
        case .plain: return ("素纸", 0, 0)
        }
    }
}

/// A bounded, local visual choice. The strict three-field recipe and book metadata stay unchanged.
struct StoryWorldTheme: Equatable, Sendable {
    let motif: StoryWorldMotif
    let eldritch: Bool
    let manual: StoryVisualRecipe?
    var isAutoWorldTheme: Bool { manual == nil }
    var recipe: StoryVisualRecipe { manual ?? motif.recipe }

    static func resolve(session: StorySession, chapterTitles: [String] = []) -> Self {
        let title = String(session.bookTitle.prefix(160))
        let excerpt = String(session.opening.prefix(1536))
        let premise = String(session.premise.prefix(512))
        let chapters = chapterTitles.prefix(12).map { String($0.prefix(80)) }
        let explicit = StoryWorldGenre.fromLabel(session.profile?.worldGenre)
        let hint = StoryWorldGenre.visualMotif(bookTitle: title, excerpt: excerpt, premise: premise)
        let genre: StoryWorldGenre
        if let explicit, explicit != .general {
            genre = explicit
        } else {
            let titleGenre = StoryImmersiveOpeningGenerator.inferWorldGenre(bookTitle: title, excerpt: "", chapterTitles: [])
            let contentGenre = StoryImmersiveOpeningGenerator.inferWorldGenre(bookTitle: "", excerpt: premise + "\n" + excerpt, chapterTitles: chapters)
            // Conflicting clues are not a reason to force a strong genre treatment.
            if titleGenre != .general && contentGenre != .general && titleGenre != contentGenre { genre = .general }
            else { genre = titleGenre == .general ? contentGenre : titleGenre }
        }
        let motif: StoryWorldMotif
        if (explicit == nil || explicit == .general), hint != nil {
            motif = hint == .eldritch ? .mystery : .court
        } else {
            switch genre {
            case .xianxia: motif = .cloud
            case .wuxiaHistorical: motif = hint == .historicalCourt ? .court : .bamboo
            case .westernFantasy: motif = .arch
            case .scifiCyber: motif = .orbit
            case .urbanModern: motif = .editorial
            case .mysterySuspense: motif = .mystery
            case .general: motif = .plain
            }
        }
        return .init(motif: motif, eldritch: hint == .eldritch, manual: StoryTheaterRecipeStore.load(sessionID: session.id))
    }
}

/// Resolves a `StoryVisualRecipe` whitelist into concrete native iOS 16.6 SwiftUI
/// colors, typography, atmosphere physics, and surface geometry while guaranteeing
/// high legibility for long-form novel reading.
struct StoryResolvedStyle: Equatable {
    enum PaletteKind: String, CaseIterable {
        case `default` = "default"
        case noirBrass = "noirBrass"
        case inkPaper = "inkPaper"
        case deepOrbit = "deepOrbit"
        case warmAmber = "warmAmber"
        case crimsonMist = "crimsonMist"

        var displayName: String {
            switch self {
            case .default: return "阅境默认"
            case .noirBrass: return "暗夜黄铜"
            case .inkPaper: return "宣纸青墨"
            case .deepOrbit: return "深空冷蓝"
            case .warmAmber: return "暖纸琥珀"
            case .crimsonMist: return "赤雾暗红"
            }
        }

        var swatchColor: Color {
            switch self {
            case .default: return Color(red: 0.56, green: 0.62, blue: 0.68)
            case .noirBrass: return Color(red: 0.92, green: 0.72, blue: 0.34)
            case .inkPaper: return Color(red: 0.16, green: 0.44, blue: 0.46)
            case .deepOrbit: return Color(red: 0.24, green: 0.84, blue: 1.00)
            case .warmAmber: return Color(red: 0.85, green: 0.46, blue: 0.22)
            case .crimsonMist: return Color(red: 0.92, green: 0.30, blue: 0.36)
            }
        }
    }

    enum AtmosphereKind: String, CaseIterable {
        case calm = "calm"
        case rainFog = "rainFog"
        case inkPetals = "inkPetals"
        case starOrbit = "starOrbit"
        case warmDust = "warmDust"
        case embers = "embers"

        var displayName: String {
            switch self {
            case .calm: return "静谧柔光"
            case .rainFog: return "斜雨微雾"
            case .inkPetals: return "烟岚落叶"
            case .starOrbit: return "深空星轨"
            case .warmDust: return "暖光浮尘"
            case .embers: return "微火星烬"
            }
        }
    }

    enum TypographyKind: String, CaseIterable {
        case classicSerif = "classicSerif"
        case editorialSans = "editorialSans"
        case calligraphicHeader = "calligraphicHeader"

        var displayName: String {
            switch self {
            case .classicSerif: return "古典书卷"
            case .editorialSans: return "现代冷峻"
            case .calligraphicHeader: return "重墨章名"
            }
        }
    }

    let recipe: StoryVisualRecipe
    let palette: PaletteKind
    let atmosphere: AtmosphereKind
    let typography: TypographyKind

    let isDark: Bool
    let pageBackground: Color
    let surface: Color
    let subtleSurface: Color
    let foreground: Color
    let secondary: Color
    let accent: Color
    let accentSoft: Color
    let sealAccent: Color
    let sealSoft: Color
    let edge: Color
    let readingTypography: StoryReadingTypography
    let customFontName: String?
    var readingDensity: StoryReadingDensity = .comfortable
    var dialogueLayeringEnabled: Bool = true
    var worldMotif: StoryWorldMotif = .plain
    var automaticName: String?
    var isAutoWorldTheme: Bool { automaticName != nil }

    @MainActor
    static func resolve(world: StoryWorldTheme, base: LibraryAppearance,
                        readingTypography: StoryReadingTypography = .default, customFontName: String? = nil,
                        readingDensity: StoryReadingDensity = .comfortable, dialogueLayeringEnabled: Bool = true) -> Self {
        var style = resolve(recipe: world.recipe, base: base, readingTypography: readingTypography,
                            customFontName: customFontName, readingDensity: readingDensity,
                            dialogueLayeringEnabled: dialogueLayeringEnabled)
        style.worldMotif = world.motif
        if let manual = world.manual {
            switch manual.atmosphere {
            case "inkPetals": style.worldMotif = .cloud
            case "rainFog": style.worldMotif = .bamboo
            case "starOrbit": style.worldMotif = .orbit
            case "warmDust": style.worldMotif = .arch
            case "embers": style.worldMotif = .mystery
            default: style.worldMotif = .plain
            }
            return style
        }
        let dark = base.isDarkSurface
        let colors = world.motif.colors(dark: dark, eldritch: world.eldritch)
        style.automaticName = colors.name
        guard world.motif != .plain else { return style }
        func ink(_ hex: Int) -> Color {
            Color(red: Double((hex >> 16) & 255) / 255, green: Double((hex >> 8) & 255) / 255,
                  blue: Double(hex & 255) / 255)
        }
        func paper(_ fraction: Double) -> Color {
            func channel(_ shift: Int) -> Double {
                let n = Double((colors.page >> shift) & 255) / 255
                return n + (1 - n) * fraction
            }
            return Color(red: channel(16), green: channel(8), blue: channel(0))
        }
        let accent = ink(colors.accent)
        let seal = ink(dark ? 0xF0A18C : 0x963C31)
        return .init(recipe: world.recipe, palette: style.palette, atmosphere: style.atmosphere, typography: style.typography,
                     isDark: dark, pageBackground: ink(colors.page), surface: paper(dark ? 0.05 : 0.55),
                     subtleSurface: paper(dark ? 0.09 : 0.2), foreground: ink(dark ? 0xEDEBE5 : 0x212526),
                     secondary: ink(dark ? 0xB4BEC6 : 0x50585A), accent: accent, accentSoft: accent.opacity(dark ? 0.18 : 0.10),
                     sealAccent: seal, sealSoft: seal.opacity(dark ? 0.18 : 0.10), edge: accent.opacity(dark ? 0.30 : 0.22),
                     readingTypography: style.readingTypography, customFontName: customFontName,
                     readingDensity: readingDensity, dialogueLayeringEnabled: dialogueLayeringEnabled,
                     worldMotif: world.motif, automaticName: colors.name)
    }

    var isStandard: Bool {
        recipe == .standard
    }

    var shortLabel: String {
        if let automaticName { return "随世界 · \(automaticName)" }
        if isStandard {
            return "默认风格"
        }
        return "\(palette.displayName) · \(atmosphere.displayName)"
    }

    var cardCornerRadius: CGFloat {
        switch typography {
        case .editorialSans: return 10
        case .classicSerif: return 18
        case .calligraphicHeader: return 14
        }
    }

    var primaryButtonForeground: Color {
        isDark ? Color.black.opacity(0.92) : Color.white
    }

    var bookTitleFont: Font {
        switch typography {
        case .classicSerif:
            return .system(.title3, design: .serif).weight(.bold)
        case .editorialSans:
            return .system(.title3, design: .default).weight(.bold)
        case .calligraphicHeader:
            return .system(.title2, design: .serif).weight(.heavy)
        }
    }

    var proseHorizontalInset: CGFloat {
        readingDensity.horizontalInset
    }

    var proseParagraphSpacing: CGFloat {
        max(8, CGFloat(readingTypography.validated.paragraphSpacing) + readingDensity.paragraphSpacingDelta)
    }

    var chapterHeadingFont: Font {
        let baseSize = CGFloat(readingTypography.validated.fontSize)
        let headingSize = max(16, baseSize + (typography == .calligraphicHeader ? 3 : 1.5))
        return resolvedFont(size: headingSize, weight: typography == .editorialSans ? .semibold : .bold)
    }

    var proseFont: Font {
        let baseSize = CGFloat(readingTypography.validated.fontSize)
        return resolvedFont(size: baseSize, weight: .regular)
    }

    var proseLineSpacing: CGFloat {
        let custom = readingTypography.validated
        let base: CGFloat
        if !custom.isDefault {
            base = CGFloat(custom.lineSpacing)
        } else {
            switch typography {
            case .classicSerif: base = 9.5
            case .editorialSans: base = 7.5
            case .calligraphicHeader: base = 10.0
            }
        }
        return max(4, base + readingDensity.lineSpacingDelta)
    }

    /// High-contrast visual layering: quoted dialogue pops clearly while narration recedes gently.
    var dialogueHighlightColor: Color {
        isDark
            ? Color(red: 0.99, green: 0.96, blue: 0.90)
            : Color(red: 0.08, green: 0.11, blue: 0.15)
    }

    var narrationSoftColor: Color {
        foreground.opacity(isDark ? 0.70 : 0.72)
    }

    /// Distinct yet harmonious inner-monologue foreground color calibrated per palette and surface polarity.
    var innerThoughtColor: Color {
        switch palette {
        case .default:
            return isDark
                ? Color(red: 0.67, green: 0.78, blue: 0.85)
                : Color(red: 0.23, green: 0.41, blue: 0.47)
        case .noirBrass:
            return Color(red: 0.64, green: 0.80, blue: 0.86)
        case .inkPaper:
            return Color(red: 0.18, green: 0.43, blue: 0.47)
        case .deepOrbit:
            return Color(red: 0.64, green: 0.83, blue: 0.96)
        case .warmAmber:
            return Color(red: 0.25, green: 0.48, blue: 0.40)
        case .crimsonMist:
            return Color(red: 0.89, green: 0.74, blue: 0.56)
        }
    }

    var innerThoughtFont: Font {
        let baseSize = max(12.5, CGFloat(readingTypography.validated.fontSize) - 1.0)
        return resolvedFont(size: baseSize, weight: .regular).italic()
    }

    private static let cachedKaitiFontName: String? = {
        if UIFont(name: "STKaiti", size: 17) != nil { return "STKaiti" }
        if UIFont(name: "Kaiti SC", size: 17) != nil { return "Kaiti SC" }
        return nil
    }()

    private func resolvedFont(size: CGFloat, weight: Font.Weight) -> Font {
        let custom = readingTypography.validated
        switch custom.fontFamily {
        case .followStyle:
            switch typography {
            case .classicSerif, .calligraphicHeader:
                return .system(size: size, weight: weight, design: .serif)
            case .editorialSans:
                return .system(size: size, weight: weight, design: .default)
            }
        case .systemSerif:
            return .system(size: size, weight: weight, design: .serif)
        case .systemSans:
            return .system(size: size, weight: weight, design: .default)
        case .systemRounded:
            return .system(size: size, weight: weight, design: .rounded)
        case .kaiti:
            if let kaiti = Self.cachedKaitiFontName {
                return .custom(kaiti, size: size)
            }
            return .system(size: size, weight: weight, design: .serif)
        case .customImported:
            if let customFontName, !customFontName.isEmpty {
                return .custom(customFontName, size: size)
            }
            return .system(size: size, weight: weight, design: typography == .editorialSans ? .default : .serif)
        }
    }
    var colorSchemeOverride: ColorScheme? {
        palette == .default ? nil : (isDark ? .dark : .light)
    }

    @MainActor
    static func resolve(
        recipe: StoryVisualRecipe,
        base: LibraryAppearance,
        readingTypography: StoryReadingTypography = .default,
        customFontName: String? = nil,
        readingDensity: StoryReadingDensity = .comfortable,
        dialogueLayeringEnabled: Bool = true
    ) -> StoryResolvedStyle {
        let p = PaletteKind(rawValue: recipe.palette) ?? .default
        let a = AtmosphereKind(rawValue: recipe.atmosphere) ?? .calm
        let t = TypographyKind(rawValue: recipe.typography) ?? .classicSerif
        let validatedTypography = readingTypography.validated

        switch p {
        case .default:
            return StoryResolvedStyle(
                recipe: recipe,
                palette: p,
                atmosphere: a,
                typography: t,
                isDark: base.isDarkSurface,
                pageBackground: base.page,
                surface: base.surface,
                subtleSurface: base.subtleSurface,
                foreground: base.foreground,
                secondary: base.secondary,
                accent: base.accent,
                accentSoft: base.accentSoft,
                sealAccent: base.sealAccent,
                sealSoft: base.sealSoft,
                edge: base.edge,
                readingTypography: validatedTypography,
                customFontName: customFontName,
                readingDensity: readingDensity,
                dialogueLayeringEnabled: dialogueLayeringEnabled
            )
        case .noirBrass:
            return StoryResolvedStyle(
                recipe: recipe,
                palette: p,
                atmosphere: a,
                typography: t,
                isDark: true,
                pageBackground: Color(red: 0.043, green: 0.071, blue: 0.102),
                surface: Color(red: 0.082, green: 0.129, blue: 0.176),
                subtleSurface: Color(red: 0.118, green: 0.176, blue: 0.231),
                foreground: Color(red: 0.945, green: 0.937, blue: 0.914),
                secondary: Color(red: 0.725, green: 0.745, blue: 0.753),
                accent: Color(red: 0.898, green: 0.718, blue: 0.369),
                accentSoft: Color(red: 0.898, green: 0.718, blue: 0.369).opacity(0.18),
                sealAccent: Color(red: 0.482, green: 0.667, blue: 0.718),
                sealSoft: Color(red: 0.482, green: 0.667, blue: 0.718).opacity(0.18),
                edge: Color(red: 0.898, green: 0.718, blue: 0.369).opacity(0.32),
                readingTypography: validatedTypography,
                customFontName: customFontName,
                readingDensity: readingDensity,
                dialogueLayeringEnabled: dialogueLayeringEnabled
            )
        case .inkPaper:
            return StoryResolvedStyle(
                recipe: recipe,
                palette: p,
                atmosphere: a,
                typography: t,
                isDark: false,
                pageBackground: Color(red: 0.953, green: 0.933, blue: 0.894),
                surface: Color(red: 0.988, green: 0.976, blue: 0.953),
                subtleSurface: Color(red: 0.918, green: 0.898, blue: 0.855),
                foreground: Color(red: 0.106, green: 0.133, blue: 0.149),
                secondary: Color(red: 0.329, green: 0.376, blue: 0.396),
                accent: Color(red: 0.745, green: 0.231, blue: 0.169),
                accentSoft: Color(red: 0.745, green: 0.231, blue: 0.169).opacity(0.13),
                sealAccent: Color(red: 0.173, green: 0.392, blue: 0.431),
                sealSoft: Color(red: 0.173, green: 0.392, blue: 0.431).opacity(0.14),
                edge: Color(red: 0.173, green: 0.392, blue: 0.431).opacity(0.28),
                readingTypography: validatedTypography,
                customFontName: customFontName,
                readingDensity: readingDensity,
                dialogueLayeringEnabled: dialogueLayeringEnabled
            )
        case .deepOrbit:
            return StoryResolvedStyle(
                recipe: recipe,
                palette: p,
                atmosphere: a,
                typography: t,
                isDark: true,
                pageBackground: Color(red: 0.024, green: 0.043, blue: 0.086),
                surface: Color(red: 0.055, green: 0.098, blue: 0.176),
                subtleSurface: Color(red: 0.086, green: 0.145, blue: 0.247),
                foreground: Color(red: 0.918, green: 0.965, blue: 1.000),
                secondary: Color(red: 0.659, green: 0.796, blue: 0.914),
                accent: Color(red: 0.267, green: 0.847, blue: 1.000),
                accentSoft: Color(red: 0.267, green: 0.847, blue: 1.000).opacity(0.18),
                sealAccent: Color(red: 1.000, green: 0.616, blue: 0.231),
                sealSoft: Color(red: 1.000, green: 0.616, blue: 0.231).opacity(0.18),
                edge: Color(red: 0.267, green: 0.847, blue: 1.000).opacity(0.34),
                readingTypography: validatedTypography,
                customFontName: customFontName,
                readingDensity: readingDensity,
                dialogueLayeringEnabled: dialogueLayeringEnabled
            )
        case .warmAmber:
            return StoryResolvedStyle(
                recipe: recipe,
                palette: p,
                atmosphere: a,
                typography: t,
                isDark: false,
                pageBackground: Color(red: 0.984, green: 0.949, blue: 0.890),
                surface: Color(red: 1.000, green: 0.984, blue: 0.957),
                subtleSurface: Color(red: 0.953, green: 0.898, blue: 0.824),
                foreground: Color(red: 0.220, green: 0.141, blue: 0.106),
                secondary: Color(red: 0.451, green: 0.341, blue: 0.278),
                accent: Color(red: 0.831, green: 0.337, blue: 0.424),
                accentSoft: Color(red: 0.831, green: 0.337, blue: 0.424).opacity(0.14),
                sealAccent: Color(red: 0.310, green: 0.580, blue: 0.471),
                sealSoft: Color(red: 0.310, green: 0.580, blue: 0.471).opacity(0.15),
                edge: Color(red: 0.831, green: 0.337, blue: 0.424).opacity(0.26),
                readingTypography: validatedTypography,
                customFontName: customFontName,
                readingDensity: readingDensity,
                dialogueLayeringEnabled: dialogueLayeringEnabled
            )
        case .crimsonMist:
            return StoryResolvedStyle(
                recipe: recipe,
                palette: p,
                atmosphere: a,
                typography: t,
                isDark: true,
                pageBackground: Color(red: 0.086, green: 0.039, blue: 0.051),
                surface: Color(red: 0.145, green: 0.071, blue: 0.086),
                subtleSurface: Color(red: 0.204, green: 0.106, blue: 0.125),
                foreground: Color(red: 0.969, green: 0.933, blue: 0.925),
                secondary: Color(red: 0.796, green: 0.690, blue: 0.698),
                accent: Color(red: 0.918, green: 0.357, blue: 0.396),
                accentSoft: Color(red: 0.918, green: 0.357, blue: 0.396).opacity(0.20),
                sealAccent: Color(red: 0.910, green: 0.690, blue: 0.420),
                sealSoft: Color(red: 0.910, green: 0.690, blue: 0.420).opacity(0.18),
                edge: Color(red: 0.918, green: 0.357, blue: 0.396).opacity(0.34),
                readingTypography: validatedTypography,
                customFontName: customFontName,
                readingDensity: readingDensity,
                dialogueLayeringEnabled: dialogueLayeringEnabled
            )
        }
    }

    /// V1「浑仪书阁」default theater recipe used only when a session has no stored recipe yet.
    static let celestialDefaultRecipe: StoryVisualRecipe =
        StoryVisualRecipe(palette: "noirBrass", atmosphere: "rainFog", typography: "classicSerif") ?? .standard

    static let curatedPresets: [(title: String, subtitle: String, recipe: StoryVisualRecipe)] = {
        var list: [(String, String, StoryVisualRecipe)] = []
        if let r = StoryVisualRecipe(palette: "noirBrass", atmosphere: "rainFog", typography: "classicSerif") {
            list.append(("浑仪暗夜", "黄铜雾雨 · 书卷衬线", r))
        }
        list.append(("跟随书架", "阅境默认 · 跟随全局外观", .standard))
        if let r = StoryVisualRecipe(palette: "inkPaper", atmosphere: "inkPetals", typography: "calligraphicHeader") {
            list.append(("东方山海", "宣纸青墨 · 重墨章名", r))
        }
        if let r = StoryVisualRecipe(palette: "deepOrbit", atmosphere: "starOrbit", typography: "editorialSans") {
            list.append(("深空科幻", "冷蓝星轨 · 现代无衬线", r))
        }
        if let r = StoryVisualRecipe(palette: "warmAmber", atmosphere: "warmDust", typography: "classicSerif") {
            list.append(("暖灯童话", "暖纸琥珀 · 柔和浮尘", r))
        }
        if let r = StoryVisualRecipe(palette: "crimsonMist", atmosphere: "embers", typography: "calligraphicHeader") {
            list.append(("诡谲赤雾", "暗红星烬 · 肃穆章名", r))
        }
        return list
    }()
}

/// Lightweight local UI persistence for per-session theater visual recipes.
/// No stored record means local world matching. Explicit choices (including `.standard`)
/// are respected until the reader restores automatic selection for this session.
enum StoryTheaterRecipeStore {
    private static let keyPrefix = "dev.yuejing.ui.storyRecipe.v1."

    private struct StoredPayload: Codable {
        let palette: String
        let atmosphere: String
        let typography: String
    }

    static func load(sessionID: UUID) -> StoryVisualRecipe? {
        guard let data = UserDefaults.standard.data(forKey: keyPrefix + sessionID.uuidString),
              let payload = try? JSONDecoder().decode(StoredPayload.self, from: data) else {
            return nil
        }
        return StoryVisualRecipe(
            palette: payload.palette,
            atmosphere: payload.atmosphere,
            typography: payload.typography
        )
    }

    static func restoreAutomatic(sessionID: UUID) {
        UserDefaults.standard.removeObject(forKey: keyPrefix + sessionID.uuidString)
    }

    static func save(_ recipe: StoryVisualRecipe, sessionID: UUID) {
        let payload = StoredPayload(
            palette: recipe.palette,
            atmosphere: recipe.atmosphere,
            typography: recipe.typography
        )
        if let data = try? JSONEncoder().encode(payload) {
            UserDefaults.standard.set(data, forKey: keyPrefix + sessionID.uuidString)
        }
    }
}

/// A small decorative seal, never a full-bleed frame over the artwork.
struct StoryWorldSeal: View {
    let motif: StoryWorldMotif
    let tint: Color
    var size: CGFloat = 44
    var body: some View {
        Image(systemName: StorySafeSymbol.resolved(motif.symbol, fallback: "book.closed"))
            .font(.system(size: size * 0.42, weight: .medium))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(tint.opacity(0.09), in: Circle())
            .overlay { Circle().strokeBorder(tint.opacity(0.32), lineWidth: 0.5) }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct StoryWorldEmptyState: View {
    let motif: StoryWorldMotif
    let tint: Color
    let title: String
    let subtitle: String
    var body: some View {
        VStack(spacing: 10) {
            StoryWorldSeal(motif: motif, tint: tint)
            Text(title).font(.system(.title3, design: .serif).weight(.semibold)).accessibilityAddTraits(.isHeader)
            Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
    }
}

/// Static backdrop. Overlay transitions never need to invalidate the paper.
struct StoryStyledAtmosphereCanvas: View {
    let style: StoryResolvedStyle
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    var body: some View {
        ZStack {
            style.pageBackground
            StoryPaperSurface(dark: style.isDark, tint: style.accent)
            if !reduceTransparency && contrast != .increased && style.worldMotif != .plain {
                Image(systemName: style.worldMotif.symbol)
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(style.accent.opacity(0.08))
                    .padding(.top, 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: style.pageBackground)
    }

}

/// Interactive style comparison & typography control sheet for the current story session.
@MainActor
struct StoryStyleCompareSheet: View {
    @Binding var recipe: StoryVisualRecipe
    let appearance: LibraryAppearance
    var automaticLabel: String? = nil
    var onRestoreAutomatic: (() -> Void)? = nil

    @ObservedObject private var typographyStore = StoryTypographyObservableStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    if let onRestoreAutomatic {
                        Button {
                            StoryHaptics.selection()
                            onRestoreAutomatic()
                        } label: {
                            Label(automaticLabel ?? "恢复随世界观自动匹配", systemImage: "book.closed")
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                        .disabled(automaticLabel != nil)
                        .accessibilityIdentifier("story.style.automaticWorld")
                    }
                    StoryTypographySettingsSection(appearance: appearance, store: typographyStore)

                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("一键视觉对照")
                                .font(LibraryAppearance.sectionTitleFont)
                                .accessibilityAddTraits(.isHeader)
                            Spacer()
                            if recipe != .standard {
                                Button("还原默认") {
                                    StoryHaptics.selection()
                                    recipe = .standard
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(appearance.accent)
                                .accessibilityIdentifier("story.style.reset")
                            }
                        }

                        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                            ForEach(Array(StoryResolvedStyle.curatedPresets.enumerated()), id: \.offset) { idx, item in
                                let selected = recipe == item.recipe
                                Button {
                                    StoryHaptics.selection()
                                    recipe = item.recipe
                                } label: {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.title)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(selected ? appearance.accent : appearance.foreground)
                                        Text(item.subtitle)
                                            .font(.caption2)
                                            .foregroundStyle(appearance.secondary)
                                            .lineLimit(2)
                                    }
                                    .padding(12)
                                    .frame(maxWidth: .infinity, minHeight: 68, alignment: .topLeading)
                                    .background(
                                        selected ? appearance.accentSoft : appearance.surface,
                                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    )
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            .strokeBorder(selected ? appearance.accent : appearance.edge.opacity(0.75), lineWidth: selected ? 1.3 : 0.75)
                                            .allowsHitTesting(false)
                                    }
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("story.style.preset.\(idx)")
                            }
                        }
                    }

                    dimensionSection(
                        title: "色系基底",
                        items: StoryResolvedStyle.PaletteKind.allCases.map { ($0.rawValue, $0.displayName) },
                        current: recipe.palette
                    ) { newVal in
                        if let next = StoryVisualRecipe(palette: newVal, atmosphere: recipe.atmosphere, typography: recipe.typography) {
                            StoryHaptics.selection()
                            recipe = next
                        }
                    }

                    dimensionSection(
                        title: "装帧纹样",
                        items: StoryResolvedStyle.AtmosphereKind.allCases.map { ($0.rawValue, $0.displayName) },
                        current: recipe.atmosphere
                    ) { newVal in
                        if let next = StoryVisualRecipe(palette: recipe.palette, atmosphere: newVal, typography: recipe.typography) {
                            StoryHaptics.selection()
                            recipe = next
                        }
                    }

                    dimensionSection(
                        title: "字族排版",
                        items: StoryResolvedStyle.TypographyKind.allCases.map { ($0.rawValue, $0.displayName) },
                        current: recipe.typography
                    ) { newVal in
                        if let next = StoryVisualRecipe(palette: recipe.palette, atmosphere: recipe.atmosphere, typography: newVal) {
                            StoryHaptics.selection()
                            recipe = next
                        }
                    }
                }
                .padding(.horizontal, LibraryAppearance.horizontalInset)
                .padding(.top, 12)
                .padding(.bottom, 30)
            }
            .background(appearance.page.ignoresSafeArea())
            .foregroundStyle(appearance.foreground)
            .navigationTitle("书境视觉风格")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(appearance.page, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(appearance.controlColorScheme, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                        .font(AppVisualStyle.actionFont)
                        .foregroundStyle(appearance.accent)
                        .accessibilityIdentifier("story.style.close")
                }
            }
        }
        .storySheetChrome(appearance)
        .accessibilityIdentifier("story.style.sheet")
    }

    private func dimensionSection(
        title: String,
        items: [(id: String, name: String)],
        current: String,
        onPick: @escaping (String) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(appearance.secondary)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 8)], spacing: 8) {
                ForEach(items, id: \.id) { item in
                    let isSelected = current == item.id
                    Button {
                        onPick(item.id)
                    } label: {
                        Text(item.name)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isSelected ? appearance.primaryButtonForeground : appearance.foreground)
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .padding(.horizontal, 8)
                            .background(
                                isSelected ? appearance.accent : appearance.subtleSurface,
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("story.style.dim.\(item.id)")
                }
            }
        }
    }
}

private extension LibraryAppearance {
    var primaryButtonForeground: Color {
        isDarkSurface ? Color.black.opacity(0.9) : Color.white
    }
}
