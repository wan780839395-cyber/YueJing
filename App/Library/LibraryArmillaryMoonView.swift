import SwiftUI

/// Discrete three-phase lunar progress tier for the lead book on the shelf.
/// Returns `nil` when persisted reading progress is absent; never invents sample progress.
enum LibraryMoonPhaseTier: Equatable, Sendable {
    /// Early reading (< 34%): crisp waxing crescent.
    case crescent
    /// Mid reading (34% ..< 68%): balanced first-quarter half moon.
    case half
    /// Late reading (>= 68%): full-bodied waxing gibbous with a distinct dark western rim.
    case gibbous

    init?(fraction: Double?) {
        guard let fraction, fraction.isFinite else { return nil }
        let clamped = min(max(fraction, 0.0), 1.0)
        if clamped < 0.34 {
            self = .crescent
        } else if clamped < 0.68 {
            self = .half
        } else {
            self = .gibbous
        }
    }

    /// Orthographic illumination ratio chosen for unmistakable legibility inside a 30pt slot.
    var visualIllumination: Double {
        switch self {
        case .crescent: return 0.16
        case .half:     return 0.50
        case .gibbous:  return 0.82
        }
    }

    var accessibilitySummary: String {
        switch self {
        case .crescent: return "初读弯月"
        case .half:     return "过半弦月"
        case .gibbous:  return "将满盈月"
        }
    }
}

/// Static armillary-ring & orthographic lunar phase emblem seated in the hero card's upper-right astrolabe slot.
/// Zero percentage digits, zero extra progress bars, and zero continuous animations.
@MainActor
struct LibraryArmillaryMoonView: View {
    let tier: LibraryMoonPhaseTier
    let appearance: LibraryAppearance
    var size: CGFloat = 30

    private var litColor: Color {
        if appearance.appAppearance == .ink {
            return Color(.sRGB, red: 0.953, green: 0.835, blue: 0.573, opacity: 1.0)
        }
        return appearance.accent
    }

    private var darkDiscColor: Color {
        if appearance.isDarkSurface {
            return appearance.page.opacity(0.82)
        }
        return appearance.subtleSurface.opacity(0.94)
    }

    private var ringColor: Color {
        appearance.accent.opacity(appearance.isDarkSurface ? 0.38 : 0.34)
    }

    var body: some View {
        Canvas { context, canvasSize in
            let w: CGFloat = canvasSize.width
            let h: CGFloat = canvasSize.height
            let s: CGFloat = min(w, h)
            let cx: CGFloat = w * 0.5
            let cy: CGFloat = h * 0.5
            let center = CGPoint(x: cx, y: cy)

            let outerR: CGFloat = s * 0.428
            let moonR: CGFloat = s * 0.275

            // 1. Stationary dashed equatorial armillary ring
            let outerRect = CGRect(x: cx - outerR, y: cy - outerR, width: outerR * 2, height: outerR * 2)
            context.stroke(
                Path(ellipseIn: outerRect),
                with: .color(ringColor),
                style: StrokeStyle(lineWidth: 0.9, lineCap: .round, dash: [2.1, 1.7])
            )

            // 2. Four cardinal meridian ticks
            let tickOuter: CGFloat = s * 0.476
            let tickInner: CGFloat = s * 0.404
            var ticks = Path()
            ticks.move(to: CGPoint(x: cx, y: cy - tickOuter))
            ticks.addLine(to: CGPoint(x: cx, y: cy - tickInner))
            ticks.move(to: CGPoint(x: cx, y: cy + tickInner))
            ticks.addLine(to: CGPoint(x: cx, y: cy + tickOuter))
            ticks.move(to: CGPoint(x: cx - tickOuter, y: cy))
            ticks.addLine(to: CGPoint(x: cx - tickInner, y: cy))
            ticks.move(to: CGPoint(x: cx + tickInner, y: cy))
            ticks.addLine(to: CGPoint(x: cx + tickOuter, y: cy))
            context.stroke(
                ticks,
                with: .color(ringColor),
                style: StrokeStyle(lineWidth: 0.95, lineCap: .round)
            )

            // 3. Subtle inclined ecliptic ring (-24 degrees)
            var eclipticContext = context
            eclipticContext.translateBy(x: cx, y: cy)
            eclipticContext.rotate(by: .degrees(-24))
            let rxEcliptic: CGFloat = s * 0.388
            let ryEcliptic: CGFloat = s * 0.154
            let eclipticRect = CGRect(x: -rxEcliptic, y: -ryEcliptic, width: rxEcliptic * 2, height: ryEcliptic * 2)
            eclipticContext.stroke(
                Path(ellipseIn: eclipticRect),
                with: .color(ringColor.opacity(0.62)),
                style: StrokeStyle(lineWidth: 0.65)
            )

            // 4. Unlit lunar disc base + crisp rim
            let moonRect = CGRect(x: cx - moonR, y: cy - moonR, width: moonR * 2, height: moonR * 2)
            let moonCircle = Path(ellipseIn: moonRect)
            context.fill(moonCircle, with: .color(darkDiscColor))
            context.stroke(moonCircle, with: .color(ringColor), style: StrokeStyle(lineWidth: 0.85))

            // 5. Spherical orthographic illuminated lunar phase (waxing from right limb)
            let litPath = Self.waxingMoonPath(center: center, radius: moonR, fraction: tier.visualIllumination)
            context.fill(litPath, with: .color(litColor))

            // 6. Stationary vernier bead along the outer armillary ring
            let beadAngle: Double = (-90.0 + tier.visualIllumination * 360.0) * (.pi / 180.0)
            let bx: CGFloat = cx + outerR * CGFloat(cos(beadAngle))
            let by: CGFloat = cy + outerR * CGFloat(sin(beadAngle))
            let beadR: CGFloat = max(1.3, s * 0.045)
            let beadRect = CGRect(x: bx - beadR, y: by - beadR, width: beadR * 2, height: beadR * 2)
            context.fill(Path(ellipseIn: beadRect), with: .color(litColor))
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    /// Exact orthographic projection of a waxing lunar phase:
    /// - Eastern (right) outer semicircle from North Pole to South Pole;
    /// - Elliptical terminator from South Pole back to North Pole with semi-axis `x = R * (1 - 2f)`.
    private static func waxingMoonPath(center: CGPoint, radius: CGFloat, fraction: Double) -> Path {
        let f: Double = min(max(fraction, 0.04), 0.98)
        let steps: Int = 28
        let terminatorScaleX: CGFloat = CGFloat(1.0 - 2.0 * f)

        var path = Path()
        // Outer right limb: angle -pi/2 (North) -> +pi/2 (South)
        for i in 0...steps {
            let ratio: Double = Double(i) / Double(steps)
            let theta: Double = -Double.pi * 0.5 + ratio * Double.pi
            let px: CGFloat = center.x + radius * CGFloat(cos(theta))
            let py: CGFloat = center.y + radius * CGFloat(sin(theta))
            if i == 0 {
                path.move(to: CGPoint(x: px, y: py))
            } else {
                path.addLine(to: CGPoint(x: px, y: py))
            }
        }

        // Terminator curve: South (+pi/2) -> North (-pi/2)
        // When f < 0.5, terminatorScaleX > 0 (curves inward on the right half: crescent);
        // when f == 0.5, terminatorScaleX == 0 (straight meridian line: half moon);
        // when f > 0.5, terminatorScaleX < 0 (curves outward into the left half: gibbous).
        for i in 1...steps {
            let ratio: Double = Double(i) / Double(steps)
            let theta: Double = Double.pi * 0.5 - ratio * Double.pi
            let px: CGFloat = center.x + radius * terminatorScaleX * CGFloat(cos(theta))
            let py: CGFloat = center.y + radius * CGFloat(sin(theta))
            path.addLine(to: CGPoint(x: px, y: py))
        }
        path.closeSubpath()
        return path
    }
}
