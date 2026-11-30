import SwiftUI

/// Management UI only. Raw values and storage are unrelated to reading preferences.
enum AppAppearance: String, CaseIterable, Sendable {
    case clear = "clear"
    case mist = "mist"
    case ink = "ink"

    static let storageKey = "dev.yuejing.ui.appAppearance.v1"
    static let defaultAppearance: AppAppearance = .mist

    static func restored(from rawValue: String) -> AppAppearance {
        AppAppearance(rawValue: rawValue) ?? defaultAppearance
    }

    var title: String {
        switch self {
        case .clear: "清朗"
        case .mist: "柔雾"
        case .ink: "墨夜"
        }
    }

    var subtitle: String {
        switch self {
        case .clear: "天青琉璃 · 星轨澄明"
        case .mist: "缃叶冷玉 · 浮光藏书"
        case .ink: "玄漆鎏金 · 深夜观星"
        }
    }
}

/// Local, immutable UI tokens; no service, environment singleton or reader state.
@MainActor
struct AppVisualStyle {
    let appearance: AppAppearance
    let colorScheme: ColorScheme

    static let minimumControlHeight: CGFloat = 44
    static let compactSpacing: CGFloat = 8
    static let dividerHeight: CGFloat = 0.5
    static var pageTitleFont: Font { .system(.largeTitle, design: .serif).weight(.bold) }
    static var sectionTitleFont: Font { .system(.title3, design: .serif).weight(.bold) }
    static var bookTitleFont: Font { .system(.headline, design: .serif).weight(.semibold) }
    static var heroBookTitleFont: Font { .system(.title2, design: .serif).weight(.bold) }
    static var panelTitleFont: Font { .system(.title2, design: .serif).weight(.bold) }
    static var actionFont: Font { .subheadline.weight(.medium) }

    // Ink is an explicitly dark management palette, not a forced app color scheme.
    var controlColorScheme: ColorScheme { appearance == .ink ? .dark : colorScheme }
    var isDarkSurface: Bool { controlColorScheme == .dark }

    var page: Color { color(palette.page) }
    var surface: Color { color(palette.surface) }
    var elevatedSurface: Color { color(palette.elevated) }
    var subtleSurface: Color { color(palette.subtle) }
    var foreground: Color { color(palette.foreground) }
    var secondary: Color { color(palette.secondary) }
    var edge: Color { color(palette.edge) }
    var accent: Color { color(palette.accent) }
    var accentSoft: Color { accent.opacity(isDarkSurface ? 0.19 : 0.115) }
    var sealAccent: Color { color(palette.seal) }
    var sealSoft: Color { sealAccent.opacity(isDarkSurface ? 0.19 : 0.11) }
    var coverSurface: Color { color(palette.cover) }
    var shadow: Color { Color.black.opacity(isDarkSurface ? 0.42 : 0.085) }
    var cardShadow: Color { Color.black.opacity(isDarkSurface ? 0.30 : 0.055) }

    private struct Palette {
        let page: UInt32
        let surface: UInt32
        let elevated: UInt32
        let subtle: UInt32
        let foreground: UInt32
        let secondary: UInt32
        let edge: UInt32
        let accent: UInt32
        let seal: UInt32
        let cover: UInt32
    }

    private var palette: Palette {
        switch (appearance, colorScheme) {
        case (.clear, .light):
            Palette(
                page: 0xEEF4FA, surface: 0xFAFCFF, elevated: 0xFFFFFF, subtle: 0xE2ECF6,
                foreground: 0x102030, secondary: 0x4A6075, edge: 0xC4D6E8,
                accent: 0x185B94, seal: 0xC66A2B, cover: 0xD7E5F2
            )
        case (.clear, _):
            Palette(
                page: 0x0B121B, surface: 0x131E2B, elevated: 0x1B293A, subtle: 0x0F1824,
                foreground: 0xECF3FA, secondary: 0x95AEC4, edge: 0x293D52,
                accent: 0x72C2FF, seal: 0xF0A05A, cover: 0x1E3044
            )
        case (.mist, .light):
            Palette(
                page: 0xF3EEE3, surface: 0xFCFBF7, elevated: 0xFFFFFF, subtle: 0xE7DFCF,
                foreground: 0x18221E, secondary: 0x506159, edge: 0xD2C9B8,
                accent: 0x1F6B57, seal: 0xBD4738, cover: 0xDCD5C6
            )
        case (.mist, _):
            Palette(
                page: 0x111714, surface: 0x19221E, elevated: 0x222E28, subtle: 0x151D19,
                foreground: 0xECEFE9, secondary: 0x9FB0A5, edge: 0x314138,
                accent: 0x7ED1B2, seal: 0xE57A69, cover: 0x26342C
            )
        case (.ink, _):
            Palette(
                page: 0x0A0E13, surface: 0x121922, elevated: 0x1A2430, subtle: 0x0E141C,
                foreground: 0xF0EEE9, secondary: 0x9BA9B4, edge: 0x2A3846,
                accent: 0xD9A95B, seal: 0xE06B58, cover: 0x1E2A36
            )
        }
    }

    private func color(_ value: UInt32) -> Color {
        Color(.sRGB, red: Double((value >> 16) & 0xFF) / 255,
              green: Double((value >> 8) & 0xFF) / 255,
              blue: Double(value & 0xFF) / 255, opacity: 1)
    }
}

/// Tactile micro-spring press style; preserves exact 44pt hit bounds while adding physical depth.
@MainActor
struct AppControlButtonStyle: ButtonStyle {
    let foreground: Color
    var surface: Color = .clear
    var border: Color = .clear
    var cornerRadius: CGFloat = 22
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let pressed = isEnabled && configuration.isPressed
        let animatePress = isEnabled && !reduceMotion
        return configuration.label
            .foregroundStyle(foreground)
            .scaleEffect(pressed && animatePress ? 0.972 : 1.0)
            .background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(surface)
                    .overlay {
                        if surface != .clear {
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [Color.white.opacity(0.22), Color.clear],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ),
                                    lineWidth: 0.65
                                )
                        }
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .fill(foreground.opacity(pressed ? 0.11 : 0))
                    }
                    .overlay {
                        if border != .clear {
                            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                                .strokeBorder(border, lineWidth: 0.85)
                        }
                    }
                    .allowsHitTesting(false)
            }
            .animation(animatePress ? .spring(response: 0.24, dampingFraction: 0.76) : nil, value: pressed)
            .transaction { if !animatePress { $0.animation = nil } }
            .opacity(isEnabled ? 1 : 0.42)
    }
}

/// Custom-drawn YueJing Celestial Astrolabe & Open-Folio brand emblem; purely decorative.
@MainActor
struct YueJingBrandMark: View {
    let tint: Color
    let sealTint: Color
    var size: CGFloat = 24
    var animated: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var orbitPhase = false

    var body: some View {
        let radius = size * 0.30
        ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [tint.opacity(0.18), sealTint.opacity(0.08)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [tint.opacity(0.50), sealTint.opacity(0.28)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.85
                )

            // Precision astrolabe orbit ring
            Circle()
                .trim(from: 0.08, to: 0.86)
                .stroke(
                    tint.opacity(0.32),
                    style: StrokeStyle(lineWidth: max(0.8, size * 0.032), lineCap: .round, dash: [size * 0.10, size * 0.07])
                )
                .frame(width: size * 0.78, height: size * 0.78)
                .rotationEffect(.degrees(animated && !reduceMotion && orbitPhase ? 360 : -24))

            Path { path in
                let s = size / 24.0
                // Celestial archway
                path.move(to: CGPoint(x: 5.0 * s, y: 18.2 * s))
                path.addLine(to: CGPoint(x: 5.0 * s, y: 9.0 * s))
                path.addQuadCurve(to: CGPoint(x: 9.2 * s, y: 4.6 * s), control: CGPoint(x: 5.0 * s, y: 4.6 * s))
                path.addLine(to: CGPoint(x: 14.8 * s, y: 4.6 * s))
                path.addQuadCurve(to: CGPoint(x: 19.0 * s, y: 9.0 * s), control: CGPoint(x: 19.0 * s, y: 4.6 * s))
                path.addLine(to: CGPoint(x: 19.0 * s, y: 18.2 * s))

                // Open illuminated folio
                path.move(to: CGPoint(x: 7.4 * s, y: 11.4 * s))
                path.addQuadCurve(to: CGPoint(x: 12.0 * s, y: 12.9 * s), control: CGPoint(x: 10.1 * s, y: 11.1 * s))
                path.addQuadCurve(to: CGPoint(x: 16.6 * s, y: 11.4 * s), control: CGPoint(x: 13.9 * s, y: 11.1 * s))
                path.addLine(to: CGPoint(x: 16.6 * s, y: 17.8 * s))
                path.addQuadCurve(to: CGPoint(x: 12.0 * s, y: 19.1 * s), control: CGPoint(x: 13.9 * s, y: 17.6 * s))
                path.addQuadCurve(to: CGPoint(x: 7.4 * s, y: 17.8 * s), control: CGPoint(x: 10.1 * s, y: 17.6 * s))
                path.closeSubpath()

                // Spine axis
                path.move(to: CGPoint(x: 12.0 * s, y: 12.9 * s))
                path.addLine(to: CGPoint(x: 12.0 * s, y: 19.1 * s))
            }
            .stroke(tint, style: StrokeStyle(lineWidth: max(1.15, size * 0.055), lineCap: .round, lineJoin: .round))

            // Zenith star & cinnabar seal spark
            Circle()
                .fill(sealTint)
                .frame(width: max(3.0, size * 0.135), height: max(3.0, size * 0.135))
                .shadow(color: sealTint.opacity(0.55), radius: 2.5, x: 0, y: 0)
                .offset(y: -size * 0.19)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .onAppear {
            guard animated, !reduceMotion else { return }
            withAnimation(.linear(duration: 28).repeatForever(autoreverses: false)) {
                orbitPhase = true
            }
        }
    }
}
