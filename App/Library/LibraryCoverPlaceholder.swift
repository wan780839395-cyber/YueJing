import SwiftUI

/// A fine-press clothbound & gilded-lacquer typographic placeholder, not an extracted or downloaded cover.
@MainActor
struct LibraryCoverPlaceholder: View {
    let title: String
    let appearance: LibraryAppearance
    var formatLabel: String? = nil
    var size: CGSize = CGSize(width: LibraryAppearance.coverWidth, height: LibraryAppearance.coverHeight)

    private struct ClothTone {
        let lightFill: UInt32
        let lightDeep: UInt32
        let lightInk: UInt32
        let lightAccent: UInt32
        let darkFill: UInt32
        let darkDeep: UInt32
        let darkInk: UInt32
        let darkAccent: UInt32
    }

    private static let clothTones: [ClothTone] = [
        // 松烟冷玉 Pine Jade
        ClothTone(lightFill: 0xD5E4DC, lightDeep: 0xBED5C9, lightInk: 0x163026, lightAccent: 0x26634D,
                  darkFill: 0x1D332B, darkDeep: 0x13231D, darkInk: 0xE2F0E9, darkAccent: 0x7ED1B2),
        // 天青星蓝 Astral Indigo
        ClothTone(lightFill: 0xD4E1EF, lightDeep: 0xBCCFE5, lightInk: 0x15283C, lightAccent: 0x245785,
                  darkFill: 0x1B2B3D, darkDeep: 0x121D2B, darkInk: 0xE0ECF8, darkAccent: 0x7DC0F5),
        // 朱砂陶泥 Cinnabar Clay
        ClothTone(lightFill: 0xEDD9CF, lightDeep: 0xDEC2B4, lightInk: 0x3D1F16, lightAccent: 0xA64B35,
                  darkFill: 0x38231E, darkDeep: 0x261613, darkInk: 0xF5E3DA, darkAccent: 0xE58872),
        // 鎏金古缃 Gilded Ochre
        ClothTone(lightFill: 0xEDE2C7, lightDeep: 0xDFCFA9, lightInk: 0x382B13, lightAccent: 0x916B26,
                  darkFill: 0x362E1D, darkDeep: 0x241E12, darkInk: 0xF4ECD4, darkAccent: 0xDBB668),
        // 紫檀烟霞 Rosewood Mist
        ClothTone(lightFill: 0xE6D8E4, lightDeep: 0xD4C0D1, lightInk: 0x341E30, lightAccent: 0x7C456F,
                  darkFill: 0x322230, darkDeep: 0x211520, darkInk: 0xEFE3ED, darkAccent: 0xCB96BF),
        // 苍苔墨石 Obsidian Moss
        ClothTone(lightFill: 0xE1E0D4, lightDeep: 0xCFD0BF, lightInk: 0x272B20, lightAccent: 0x566340,
                  darkFill: 0x292E23, darkDeep: 0x1B1F17, darkInk: 0xEAE9DF, darkAccent: 0xACB88E)
    ]

    private var tone: ClothTone {
        let seed = title.unicodeScalars.reduce(into: 0) { acc, scalar in
            acc = (acc &* 31) &+ Int(scalar.value)
        }
        let index = abs(seed) % Self.clothTones.count
        return Self.clothTones[index]
    }

    private var fillColor: Color {
        rgb(appearance.isDarkSurface ? tone.darkFill : tone.lightFill)
    }

    private var deepColor: Color {
        rgb(appearance.isDarkSurface ? tone.darkDeep : tone.lightDeep)
    }

    private var inkColor: Color {
        rgb(appearance.isDarkSurface ? tone.darkInk : tone.lightInk)
    }

    private var accentColor: Color {
        rgb(appearance.isDarkSurface ? tone.darkAccent : tone.lightAccent)
    }

    private var cornerRadius: CGFloat {
        max(6, min(11, size.width * 0.13))
    }

    private var leadingGlyph: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return String(trimmed.first ?? "阅")
    }

    var body: some View {
        let isLarge = size.width >= 72
        ZStack(alignment: .leading) {
            // Rich duo-tone clothbound base
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [fillColor, deepColor],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            // Subtle celestial ring watermark in upper trailing corner
            Circle()
                .strokeBorder(accentColor.opacity(appearance.isDarkSurface ? 0.22 : 0.16), lineWidth: 0.65)
                .frame(width: size.width * 0.72, height: size.width * 0.72)
                .offset(x: size.width * 0.42, y: -size.height * 0.26)
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))

            // Book spine band & foil crease
            HStack(spacing: 0) {
                Rectangle()
                    .fill(accentColor.opacity(appearance.isDarkSurface ? 0.28 : 0.18))
                    .frame(width: max(5, size.width * 0.11))
                Rectangle()
                    .fill(inkColor.opacity(0.18))
                    .frame(width: 0.75)
                Rectangle()
                    .fill(Color.white.opacity(appearance.isDarkSurface ? 0.12 : 0.55))
                    .frame(width: 0.75)
                Spacer(minLength: 0)
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))

            // Gilded inner frame
            RoundedRectangle(cornerRadius: max(3, cornerRadius - 3), style: .continuous)
                .strokeBorder(accentColor.opacity(0.34), lineWidth: 0.65)
                .padding(.top, isLarge ? 7 : 5)
                .padding(.bottom, isLarge ? 7 : 5)
                .padding(.trailing, isLarge ? 6 : 4)
                .padding(.leading, max(9, size.width * 0.16))

            // Traditional stitched binding notches along the spine
            if isLarge {
                VStack(spacing: size.height * 0.19) {
                    ForEach(0..<3, id: \.self) { _ in
                        Capsule()
                            .fill(inkColor.opacity(appearance.isDarkSurface ? 0.42 : 0.26))
                            .frame(width: max(4, size.width * 0.07), height: 1.25)
                    }
                }
                .padding(.leading, max(2, size.width * 0.03))
            }

            // Illuminated title cartouche with serif centerpiece glyph & cinnabar seal chop
            VStack(spacing: isLarge ? 6 : 3) {
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(appearance.surface.opacity(appearance.isDarkSurface ? 0.28 : 0.84))
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(accentColor.opacity(0.38), lineWidth: 0.6)
                    Text(leadingGlyph)
                        .font(.system(size: max(18, size.width * 0.34), weight: .bold, design: .serif))
                        .foregroundStyle(inkColor)
                }
                .overlay(alignment: .bottomTrailing) {
                    if isLarge {
                        RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                            .fill(appearance.sealAccent.opacity(0.88))
                            .frame(width: 5, height: 5)
                            .padding(3.5)
                    }
                }
                .frame(width: size.width * 0.50, height: size.height * 0.46)

                if let formatLabel, isLarge {
                    Text(formatLabel)
                        .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                        .tracking(0.8)
                        .foregroundStyle(accentColor)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 2)
                        .background(accentColor.opacity(0.15), in: Capsule())
                } else {
                    Rectangle()
                        .fill(accentColor.opacity(0.45))
                        .frame(width: size.width * 0.28, height: 1)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.leading, size.width * 0.08)

            // Paper fore-edge highlight on trailing edge
            HStack {
                Spacer(minLength: 0)
                Rectangle()
                    .fill(Color.white.opacity(appearance.isDarkSurface ? 0.12 : 0.62))
                    .frame(width: 1.2)
                    .padding(.vertical, 3)
            }

            // Specular outer rim
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(appearance.isDarkSurface ? 0.22 : 0.65),
                            inkColor.opacity(appearance.isDarkSurface ? 0.28 : 0.16)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.7
                )
        }
        .frame(width: size.width, height: size.height)
        .background(alignment: .trailing) {
            if isLarge {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(appearance.isDarkSurface ? Color.white.opacity(0.14) : Color(red: 0.96, green: 0.94, blue: 0.89))
                    .overlay {
                        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                            .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.5)
                    }
                    .padding(.vertical, 3)
                    .offset(x: 3.0)
            }
        }
        .shadow(color: appearance.shadow, radius: isLarge ? 10 : 4, x: 0, y: isLarge ? 5 : 2)
        .accessibilityHidden(true)
    }

    private func rgb(_ value: UInt32) -> Color {
        Color(.sRGB, red: Double((value >> 16) & 0xFF) / 255,
              green: Double((value >> 8) & 0xFF) / 255,
              blue: Double(value & 0xFF) / 255, opacity: 1)
    }
}
