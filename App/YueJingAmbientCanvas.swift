import SwiftUI

private struct ReaderMountedEnvironmentKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

extension EnvironmentValues {
    var isReaderMounted: Bool {
        get { self[ReaderMountedEnvironmentKey.self] }
        set { self[ReaderMountedEnvironmentKey.self] = newValue }
    }
}

/// Ambient celestial-astrolabe & ink-aurora backdrop used across YueJing's shelf, explore, and settings surfaces.
/// Uses explicit Double/CGFloat separation for fast Swift 6 / Xcode 16.4 type-checking,
/// caps frame rate to 24fps when active, and renders a zero-cost static composition under Reduce Motion.
@MainActor
struct YueJingCelestialBackdrop: View {
    let appearance: LibraryAppearance
    var intensity: Double = 1.0
    var activeSectionIndex: Int = 0

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isReaderMounted) private var isReaderMounted

    private var prefersStaticBackdrop: Bool {
        reduceMotion || isReaderMounted
    }

    private struct StarNode {
        let x: Double
        let y: Double
        let radius: Double
        let drift: Double
        let phase: Double
        let isSeal: Bool
    }

    private static let nodes: [StarNode] = (0..<18).map { i in
        let seed = Double(i)
        let rawX = sin(seed * 19.173 + 1.4) * 43758.5453
        let rawY = cos(seed * 47.821 + 2.7) * 24634.6345
        let fracX = rawX - floor(rawX)
        let fracY = rawY - floor(rawY)
        return StarNode(
            x: fracX,
            y: fracY * 0.72,
            radius: 1.0 + Double(i % 3) * 0.75,
            drift: 0.004 + Double(i % 4) * 0.0025,
            phase: seed * 0.91,
            isSeal: i % 4 == 0
        )
    }

    var body: some View {
        Group {
            if prefersStaticBackdrop {
                Canvas { context, size in
                    drawBackdrop(in: context, size: size, time: 0, animated: false)
                }
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { timeline in
                    let t: Double = timeline.date.timeIntervalSinceReferenceDate
                    Canvas { context, size in
                        drawBackdrop(in: context, size: size, time: t, animated: true)
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .animation(prefersStaticBackdrop ? nil : .easeInOut(duration: 0.55), value: activeSectionIndex)
    }

    private func drawBackdrop(in context: GraphicsContext, size: CGSize, time: Double, animated: Bool) {
        let isDark: Bool = appearance.isDarkSurface
        let sectionShift: Double = Double(activeSectionIndex) * 0.14
        let waveX: CGFloat = animated ? CGFloat(sin(time * 0.24 + sectionShift) * 26.0) : 0
        let waveY: CGFloat = animated ? CGFloat(cos(time * 0.19 + sectionShift) * 16.0) : 0

        // 1. Primary celestial aurora wash (top-trailing)
        let primaryCenter = CGPoint(
            x: size.width * CGFloat(0.82 - sectionShift * 0.45) + waveX,
            y: size.height * 0.11 + waveY
        )
        let primaryRadius: CGFloat = max(size.width, size.height) * 0.56
        let primaryAlpha: Double = (isDark ? 0.22 : 0.125) * intensity
        let secondaryAlpha: Double = (isDark ? 0.09 : 0.05) * intensity
        let primaryRect = CGRect(
            x: primaryCenter.x - primaryRadius,
            y: primaryCenter.y - primaryRadius,
            width: primaryRadius * 2,
            height: primaryRadius * 2
        )
        context.fill(
            Path(ellipseIn: primaryRect),
            with: .radialGradient(
                Gradient(colors: [
                    appearance.accent.opacity(primaryAlpha),
                    appearance.sealAccent.opacity(secondaryAlpha),
                    Color.clear
                ]),
                center: primaryCenter,
                startRadius: 6,
                endRadius: primaryRadius
            )
        )

        // 2. Warm seal counter-glow (mid-leading)
        let sealCenter = CGPoint(
            x: size.width * CGFloat(0.12 + sectionShift * 0.35) - waveX * 0.65,
            y: size.height * 0.44 - waveY * 0.5
        )
        let sealRadius: CGFloat = max(size.width, size.height) * 0.42
        let sealAlpha: Double = (isDark ? 0.13 : 0.075) * intensity
        let sealRect = CGRect(
            x: sealCenter.x - sealRadius,
            y: sealCenter.y - sealRadius,
            width: sealRadius * 2,
            height: sealRadius * 2
        )
        context.fill(
            Path(ellipseIn: sealRect),
            with: .radialGradient(
                Gradient(colors: [
                    appearance.sealAccent.opacity(sealAlpha),
                    Color.clear
                ]),
                center: sealCenter,
                startRadius: 8,
                endRadius: sealRadius
            )
        )

        // 3. Precision astrolabe meridian arcs near the header horizon
        let arcOrigin = CGPoint(x: size.width * 0.88 + waveX * 0.35, y: -size.width * 0.12 + waveY * 0.35)
        let ringRadii: [CGFloat] = [size.width * 0.42, size.width * 0.60, size.width * 0.78]
        let ringStrokeAlpha: Double = (isDark ? 0.14 : 0.09) * intensity

        for (index, r) in ringRadii.enumerated() {
            let rect = CGRect(x: arcOrigin.x - r, y: arcOrigin.y - r, width: r * 2, height: r * 2)
            let isDashed = index == 1
            let style = isDashed
                ? StrokeStyle(lineWidth: 0.75, lineCap: .round, dash: [4, 7])
                : StrokeStyle(lineWidth: 0.65)
            let strokeColor: Color = index == 2
                ? appearance.sealAccent.opacity(ringStrokeAlpha * 0.75)
                : appearance.accent.opacity(ringStrokeAlpha)
            context.stroke(Path(ellipseIn: rect), with: .color(strokeColor), style: style)

            // Orbiting astrolabe bead on each meridian ring
            let baseAngle: Double = Double(index) * 1.15 + 2.05
            let angle: Double = animated ? (baseAngle + time * (0.045 - Double(index) * 0.011)) : baseAngle
            let bx: CGFloat = arcOrigin.x + CGFloat(cos(angle)) * r
            let by: CGFloat = arcOrigin.y + CGFloat(sin(angle)) * r
            if bx >= -8 && bx <= size.width + 8 && by >= -8 && by <= size.height * 0.62 {
                let dotR: CGFloat = index == 0 ? 2.6 : 2.0
                let dotRect = CGRect(x: bx - dotR, y: by - dotR, width: dotR * 2, height: dotR * 2)
                let beadColor: Color = index == 0 ? appearance.sealAccent : appearance.accent
                context.fill(
                    Path(ellipseIn: dotRect),
                    with: .color(beadColor.opacity((isDark ? 0.55 : 0.38) * intensity))
                )
            }
        }

        // 4. Subtle luminous dust motes
        let moteBaseAlpha: Double = (isDark ? 0.24 : 0.14) * intensity
        let count: Int = animated ? Self.nodes.count : 10
        for idx in 0..<count {
            let node = Self.nodes[idx]
            let rawY: Double = animated ? (node.y - time * node.drift).truncatingRemainder(dividingBy: 0.78) : node.y
            let normY: Double = rawY < 0 ? rawY + 0.78 : rawY
            let swayX: CGFloat = animated ? CGFloat(sin(time * 0.45 + node.phase) * 10.0) : 0
            let px: CGFloat = CGFloat(node.x) * size.width + swayX
            let py: CGFloat = CGFloat(normY) * size.height
            let pulse: Double = animated ? (0.45 + 0.55 * sin(time * 1.1 + node.phase)) : 0.75
            let r: CGFloat = CGFloat(node.radius)
            let rect = CGRect(x: px - r, y: py - r, width: r * 2, height: r * 2)
            let c: Color = node.isSeal ? appearance.sealAccent : appearance.accent
            context.fill(Path(ellipseIn: rect), with: .color(c.opacity(moteBaseAlpha * pulse)))
        }
    }
}

/// Specular glass-and-lacquer border modifier for hero and elevated cards.
@MainActor
struct YueJingSpecularCardBorder: View {
    let cornerRadius: CGFloat
    let appearance: LibraryAppearance
    var accentTinted: Bool = false
    var lineWidth: CGFloat = 0.9

    var body: some View {
        let topHighlight = Color.white.opacity(appearance.isDarkSurface ? 0.18 : 0.82)
        let midTint = (accentTinted ? appearance.accent : appearance.edge)
            .opacity(appearance.isDarkSurface ? 0.42 : 0.55)
        let bottomTint = (accentTinted ? appearance.sealAccent : appearance.edge)
            .opacity(appearance.isDarkSurface ? 0.26 : 0.38)

        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .strokeBorder(
                LinearGradient(
                    colors: [topHighlight, midTint, bottomTint],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: lineWidth
            )
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
