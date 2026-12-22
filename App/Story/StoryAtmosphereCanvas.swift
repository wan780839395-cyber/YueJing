import Foundation
import ReaderDomain
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Lightweight tactile feedback helper for Story interactions.
@MainActor
enum StoryHaptics {
    static let enabledKey = "story.haptics.enabled"
    private static var lastFeedback: TimeInterval = -.infinity

    private static func admit() -> Bool {
        guard UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true else { return false }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastFeedback >= 0.12 else { return false }
        lastFeedback = now
        return true
    }

    static func cardTick() { selection() }
    static func diceSettle() { impact(.light) }
    static func commitSuccess() { success() }

    #if canImport(UIKit)
    private static let selectionGenerator = UISelectionFeedbackGenerator()
    private static let lightImpactGenerator = UIImpactFeedbackGenerator(style: .light)
    private static let mediumImpactGenerator = UIImpactFeedbackGenerator(style: .medium)
    private static let heavyImpactGenerator = UIImpactFeedbackGenerator(style: .heavy)
    private static let notificationGenerator = UINotificationFeedbackGenerator()
    #endif

    static func selection() {
        guard admit() else { return }
        #if canImport(UIKit)
        selectionGenerator.selectionChanged()
        #endif
    }

    static func impact(_ style: UIImpactFeedbackGenerator.FeedbackStyle = .light) {
        guard admit() else { return }
        #if canImport(UIKit)
        switch style {
        case .light: lightImpactGenerator.impactOccurred()
        case .medium: mediumImpactGenerator.impactOccurred()
        case .heavy: heavyImpactGenerator.impactOccurred()
        default: UIImpactFeedbackGenerator(style: style).impactOccurred()
        }
        #endif
    }

    static func success() {
        guard admit() else { return }
        #if canImport(UIKit)
        notificationGenerator.notificationOccurred(.success)
        #endif
    }
}

/// Static, tiled marginal paper grain shared by the shelf, prologue and theater.
@MainActor
struct StoryPaperSurface: View {
    let dark: Bool
    let tint: Color
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    private static let topBandFibers: UIImage = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 2
        format.opaque = false
        let width: CGFloat = 96
        let height: CGFloat = 156
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { renderer in
            let context = renderer.cgContext
            context.setLineWidth(0.5)
            for tileRow in 0..<2 {
                let yOffset = CGFloat(tileRow) * 96
                for index in 0..<98 {
                    let x = CGFloat((37 * index + index * index) % 88) + 1
                    let y = yOffset + CGFloat((53 * index + 13) % 90) + 2
                    guard y < height else { continue }
                    let fade = max(0, 1 - (y / height))
                    context.setStrokeColor(UIColor.black.withAlphaComponent(0.018 * fade).cgColor)
                    context.move(to: CGPoint(x: x, y: y))
                    context.addLine(to: CGPoint(x: x + CGFloat(2 + index % 5), y: y + CGFloat(index % 3) - 1))
                    context.strokePath()
                }
            }
        }
    }()

    var body: some View {
        if !reduceTransparency && contrast != .increased {
            ZStack(alignment: .topLeading) {
                if dark {
                    LinearGradient(colors: [tint.opacity(0.04), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 180)
                    LinearGradient(colors: [tint.opacity(0.035), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 24)
                } else {
                    LinearGradient(colors: [.white.opacity(0.33), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: 132)
                    Image(uiImage: Self.topBandFibers)
                        .resizable(resizingMode: .tile)
                        .frame(height: 156)
                    LinearGradient(colors: [.black.opacity(0.045), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: 8)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// Existing callers retain their initializer, without any periodic drawing.
struct StoryAtmosphereCanvas: View {
    let appearance: LibraryAppearance
    let pulseToken: Int
    var isPaused: Bool = false

    var body: some View {
        StoryPaperSurface(dark: appearance.isDarkSurface, tint: appearance.accent)
    }

}

/// Deterministic geometric role emblem derived from role kind & name.
struct StorySoulSigilView: View {
    let roleKind: StoryRoleKind
    let roleName: String
    let appearance: LibraryAppearance
    var size: CGFloat = 46

    var body: some View {
        Canvas { context, canvasSize in
            drawSigil(in: context, canvasSize: canvasSize)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var accentColor: Color {
        roleKind == .canon ? appearance.accent : appearance.sealAccent
    }

    private var vertexSides: Int {
        let hashVal: UInt = roleName.unicodeScalars.reduce(0) { ($0 &* 31) &+ UInt($1.value) }
        return 5 + Int(hashVal % 4)
    }

    private func drawSigil(in context: GraphicsContext, canvasSize: CGSize) {
        let center = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
        let outerR: CGFloat = min(canvasSize.width, canvasSize.height) * 0.44
        let innerR: CGFloat = outerR * 0.56
        let accent: Color = accentColor

        let ringRect = CGRect(
            x: center.x - outerR,
            y: center.y - outerR,
            width: outerR * 2,
            height: outerR * 2
        )
        context.stroke(Path(ellipseIn: ringRect), with: .color(accent.opacity(0.38)), lineWidth: 1.0)

        let star = starPath(
            center: center,
            outerRadius: outerR * 0.88,
            innerRadius: innerR,
            sides: vertexSides
        )
        context.fill(star, with: .color(accent.opacity(0.18)))
        context.stroke(star, with: .color(accent.opacity(0.90)), lineWidth: 1.35)

        let dotR: CGFloat = 2.6
        let dotRect = CGRect(
            x: center.x - dotR,
            y: center.y - dotR,
            width: dotR * 2,
            height: dotR * 2
        )
        context.fill(Path(ellipseIn: dotRect), with: .color(accent))
    }

    private func starPath(center: CGPoint, outerRadius: CGFloat, innerRadius: CGFloat, sides: Int) -> Path {
        var path = Path()
        let totalVertices: Int = sides * 2
        for index in 0..<totalVertices {
            let fraction: Double = Double(index) / Double(totalVertices)
            let angle: Double = fraction * Double.pi * 2.0 - Double.pi * 0.5
            let radius: CGFloat = index.isMultiple(of: 2) ? outerRadius : innerRadius
            let dx: CGFloat = CGFloat(cos(angle)) * radius
            let dy: CGFloat = CGFloat(sin(angle)) * radius
            let point = CGPoint(x: center.x + dx, y: center.y + dy)
            if index == 0 {
                path.move(to: point)
            } else {
                path.addLine(to: point)
            }
        }
        path.closeSubpath()
        return path
    }
}

/// Animated living sigil with orbital halo & reactive spring twist on name/role change.
struct StoryLivingSigilView: View {
    let roleKind: StoryRoleKind
    let roleName: String
    let appearance: LibraryAppearance
    var size: CGFloat = 68

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var reactionAngle: Double = 0

    private var accentColor: Color {
        roleKind == .canon ? appearance.accent : appearance.sealAccent
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            accentColor.opacity(appearance.isDarkSurface ? 0.28 : 0.18),
                            accentColor.opacity(0.02)
                        ],
                        center: .center,
                        startRadius: 2,
                        endRadius: size * 0.62
                    )
                )
                .frame(width: size * 1.24, height: size * 1.24)

            Circle()
                .strokeBorder(
                    accentColor.opacity(0.32),
                    style: StrokeStyle(lineWidth: 0.85, dash: [4, 4])
                )
                .frame(width: size * 1.06, height: size * 1.06)
                .rotationEffect(.degrees(reduceMotion ? 0 : reactionAngle))

            StorySoulSigilView(
                roleKind: roleKind,
                roleName: roleName.isEmpty ? "阅境" : roleName,
                appearance: appearance,
                size: size
            )
        }
        .frame(width: size * 1.24, height: size * 1.24)
        .accessibilityHidden(true)
        .onChange(of: roleKind) { _ in
            guard !reduceMotion else { return }
            withAnimation(.spring(response: 0.45, dampingFraction: 0.72)) {
                reactionAngle += 36
            }
        }
        .onChange(of: roleName) { _ in
            guard !reduceMotion else { return }
            withAnimation(.spring(response: 0.35, dampingFraction: 0.78)) {
                reactionAngle += 14
            }
        }
    }
}

/// Subtle sweeping border highlight for hero story portal cards.
struct StoryShimmerBorder: View {
    let cornerRadius: CGFloat
    let appearance: LibraryAppearance

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isReaderMounted) private var isReaderMounted

    @State private var swept = false

    var body: some View {
        staticStroke
            .overlay {
                if !reduceMotion && !isReaderMounted {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .trim(from: swept ? 1 : 0, to: swept ? 1 : 0.11)
                        .stroke(appearance.accent.opacity(0.75), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
                        .onAppear {
                            guard !swept else { return }
                            withAnimation(.easeOut(duration: 1.1)) { swept = true }
                        }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var staticStroke: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .strokeBorder(
                LinearGradient(
                    colors: [
                        appearance.accent.opacity(0.55),
                        appearance.sealAccent.opacity(0.32),
                        appearance.edge.opacity(0.6)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 1.15
            )
    }
}
