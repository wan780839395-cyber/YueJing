import Foundation
import ImageIO
import ReaderDomain
import SwiftUI
import UIKit
import WebKit

// MARK: - 0A. Async Downsampled Local Portrait Image Cache

final class StoryLocalImageCache: @unchecked Sendable {
    static let shared = StoryLocalImageCache()
    @MainActor static var cardPixels: Int { Int(540 * UIScreen.main.scale) }

    private let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 80
        cache.totalCostLimit = 48 * 1024 * 1024
        return cache
    }()

    private func cacheKey(path: String, maxPixelSize: Int) -> NSString {
        "\(path)#\(maxPixelSize)" as NSString
    }

    func cachedImage(forPath path: String, maxPixelSize: Int) -> UIImage? {
        cache.object(forKey: cacheKey(path: path, maxPixelSize: maxPixelSize))
    }

    func loadDownsampled(path: String, maxPixelSize: Int) async -> UIImage? {
        let key = cacheKey(path: path, maxPixelSize: maxPixelSize)
        if let existing = cache.object(forKey: key) {
            return existing
        }
        let image: UIImage? = await Task.detached(priority: .userInitiated) {
            Self.decodeDownsampled(path: path, maxPixelSize: maxPixelSize)
        }.value
        if let image {
            let cost = Int(image.size.width * image.size.height * image.scale * image.scale * 4)
            cache.setObject(image, forKey: key, cost: max(1, cost))
        }
        return image
    }

    func loadFullImage(path: String) async -> UIImage? {
        await Task.detached(priority: .userInitiated) {
            UIImage(contentsOfFile: path)
        }.value
    }

    private static func decodeDownsampled(path: String, maxPixelSize: Int) -> UIImage? {
        let url = URL(fileURLWithPath: path)
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return UIImage(contentsOfFile: path)
        }
        let downsampleOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixelSize)
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, downsampleOptions as CFDictionary) else {
            return UIImage(contentsOfFile: path)
        }
        return UIImage(cgImage: cgImage)
    }
}

@MainActor
struct StoryCachedLocalImageView<Placeholder: View>: View {
    let path: String?
    let maxPixelSize: Int
    let alignment: Alignment
    let placeholder: () -> Placeholder

    @State private var loadedImage: UIImage?
    @State private var loadedPath: String?

    init(
        path: String?,
        maxPixelSize: Int,
        alignment: Alignment = .center,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.path = path
        self.maxPixelSize = maxPixelSize
        self.alignment = alignment
        self.placeholder = placeholder
        let trimmed = path?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty,
           let cached = StoryLocalImageCache.shared.cachedImage(forPath: trimmed, maxPixelSize: maxPixelSize) {
            _loadedImage = State(initialValue: cached)
            _loadedPath = State(initialValue: trimmed)
        } else {
            _loadedImage = State(initialValue: nil)
            _loadedPath = State(initialValue: nil)
        }
    }

    private var normalizedPath: String {
        path?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private var displayedImage: UIImage? {
        guard !normalizedPath.isEmpty else { return nil }
        if loadedPath == normalizedPath, let loadedImage {
            return loadedImage
        }
        return StoryLocalImageCache.shared.cachedImage(forPath: normalizedPath, maxPixelSize: maxPixelSize)
    }

    var body: some View {
        Group {
            if let img = displayedImage {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
                    .clipped()
            } else {
                placeholder()
            }
        }
        .task(id: "\(normalizedPath)#\(maxPixelSize)") {
            let target = normalizedPath
            guard !target.isEmpty else {
                loadedImage = nil
                loadedPath = nil
                return
            }
            if let cached = StoryLocalImageCache.shared.cachedImage(forPath: target, maxPixelSize: maxPixelSize) {
                loadedImage = cached
                loadedPath = target
                return
            }
            let decoded = await StoryLocalImageCache.shared.loadDownsampled(path: target, maxPixelSize: maxPixelSize)
            guard !Task.isCancelled, normalizedPath == target else { return }
            loadedImage = decoded
            loadedPath = target
        }
    }
}

// MARK: - 0.5. 6-Dimension Fixed 30-Point Attributes Allocator & 3D Collectible Card

@MainActor
private func storyAttributeTierColor(for score: Int, appearance: LibraryAppearance, goldAccent: Color) -> Color {
    switch score {
    case ...2:
        return appearance.isDarkSurface
            ? Color(red: 0.90, green: 0.42, blue: 0.40)
            : Color(red: 0.76, green: 0.22, blue: 0.22)
    case 3...4:
        return appearance.isDarkSurface
            ? Color(red: 0.88, green: 0.64, blue: 0.34)
            : Color(red: 0.72, green: 0.44, blue: 0.12)
    case 5:
        return appearance.secondary
    case 6...7:
        return appearance.accent
    default:
        return goldAccent
    }
}

@MainActor
struct StoryCharacterAttributesAllocatorView: View {
    @Binding var attributes: StoryCharacterAttributes
    let appearance: LibraryAppearance
    var compact: Bool = false
    /// When provided (e.g. from `StoryCharacterBuildLedger.remainingPoints`), caps `+` increments and guides random rolls.
    /// `nil` means unlimited (`.unlimited` difficulty) when `useExternalBudget` is true; when `useExternalBudget` is false, falls back to `StoryCharacterAttributes.totalBudget`.
    var useExternalBudget: Bool = false
    var budgetRemaining: Int? = nil
    var budgetHint: String? = nil
    var defaultResetAttributes: StoryCharacterAttributes = .balanced

    private var effectiveRemaining: Int? {
        useExternalBudget ? budgetRemaining : attributes.remainingPoints
    }

    private var goldAccent: Color {
        appearance.isDarkSurface
            ? Color(red: 0.87, green: 0.72, blue: 0.42)
            : Color(red: 0.62, green: 0.44, blue: 0.16)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 12) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(budgetHint ?? "六维固定点数（总计 \(StoryCharacterAttributes.totalBudget) 点）")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                    Text("有舍有得：高分决定剧情优势，低分成为真实弱点")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                }
                Spacer(minLength: 6)
                Toggle("", isOn: $attributes.enabled)
                    .labelsHidden()
                    .tint(appearance.accent)
                    .accessibilityLabel("启用六维属性")
                    .accessibilityIdentifier("story.attributes.enabled")
            }

            if attributes.enabled {
                StoryFittingRow {
                    StoryFittingRow(spacing: 6, stackedSpacing: 3) {
                        Text("属性已用 \(attributes.totalAllocated) 点")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(goldAccent)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(goldAccent.opacity(0.16), in: RoundedRectangle(cornerRadius: 10))

                        if let rem = effectiveRemaining {
                            Text("可用 \(rem) 点")
                                .font(.caption2.weight(.medium).monospacedDigit())
                                .foregroundStyle(rem > 0 ? appearance.accent : appearance.secondary)
                        } else {
                            Text("∞ 无限点数")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(goldAccent)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Button {
                        StoryHaptics.selection()
                        attributes = defaultResetAttributes
                    } label: {
                        Text("均衡")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(appearance.secondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(appearance.subtleSurface, in: Capsule())
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("story.attributes.balanced")

                    Button {
                        StoryHaptics.selection()
                        let targetBudget: Int
                        if useExternalBudget {
                            if let rem = budgetRemaining {
                                targetBudget = max(6, min(60, attributes.totalAllocated + rem))
                            } else {
                                targetBudget = 42
                            }
                        } else {
                            targetBudget = StoryCharacterAttributes.totalBudget
                        }
                        attributes = StoryCharacterAttributes.random(totalBudget: targetBudget)
                    } label: {
                        Text("🎲 摇点")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(goldAccent)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(goldAccent.opacity(0.15), in: Capsule())
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("story.attributes.random")
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(StoryCharacterAttributes.presets, id: \.name) { preset in
                            let isCurrent = attributes == preset.attributes
                            let canAffordPreset: Bool = {
                                guard useExternalBudget, let rem = budgetRemaining else { return true }
                                return preset.attributes.totalAllocated <= attributes.totalAllocated + rem
                            }()
                            Button {
                                StoryHaptics.selection()
                                attributes = preset.attributes
                            } label: {
                                Text(preset.name)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(isCurrent ? (appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white) : appearance.foreground)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(
                                        isCurrent ? goldAccent : appearance.subtleSurface.opacity(0.85),
                                        in: Capsule()
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(!canAffordPreset)
                            .opacity(canAffordPreset ? 1 : 0.45)
                        }
                    }
                }

                VStack(spacing: compact ? 8 : 10) {
                    ForEach(StoryCharacterAttributeKey.allCases, id: \.rawValue) { key in
                        attributeRow(key)
                    }
                }
            }
        }
        .padding(compact ? 12 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier("story.attributes.allocator")
    }

    private func attributeRow(_ key: StoryCharacterAttributeKey) -> some View {
        let score = attributes[key]
        let tierTint = storyAttributeTierColor(for: score, appearance: appearance, goldAccent: goldAccent)
        let tierText = key.tierLabel(for: score)
        let canDec = score > StoryCharacterAttributes.minScore
        let canInc = score < StoryCharacterAttributes.maxScore && (effectiveRemaining.map { $0 > 0 } ?? true)

        return VStack(alignment: .leading, spacing: 4) {
            StoryFittingRow(spacing: 6, stackedSpacing: 0) {
                HStack(spacing: 6) {
                    Text(key.title)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(goldAccent)

                    Text(tierText)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(tierTint)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(tierTint.opacity(0.15), in: Capsule())
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 6) {
                    Button {
                        StoryHaptics.selection()
                        attributes = useExternalBudget
                            ? attributes.adjusted(key, by: -1, budgetRemaining: budgetRemaining)
                            : attributes.adjusted(key, by: -1)
                    } label: {
                        Image(systemName: "minus")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(canDec ? appearance.foreground : appearance.secondary.opacity(0.35))
                            .frame(width: 28, height: 28)
                            .background(appearance.subtleSurface, in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canDec)
                    .accessibilityLabel("减少\(key.title)")

                    Text("\(score)")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(tierTint)
                        .fixedSize()
                        .frame(minWidth: 22)

                    Button {
                        StoryHaptics.selection()
                        attributes = useExternalBudget
                            ? attributes.adjusted(key, by: 1, budgetRemaining: budgetRemaining)
                            : attributes.adjusted(key, by: 1)
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(canInc ? appearance.foreground : appearance.secondary.opacity(0.35))
                            .frame(width: 28, height: 28)
                            .background(appearance.subtleSurface, in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canInc)
                    .accessibilityLabel("增加\(key.title)")
                }
            }

            Text(key.detail)
                .font(.caption2)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)

            GeometryReader { geo in
                let fraction = CGFloat(score) / CGFloat(StoryCharacterAttributes.maxScore)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(appearance.subtleSurface)
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [tierTint.opacity(0.65), tierTint],
                                startPoint: .leading,
                                endPoint: .trailing
                            )
                        )
                        .frame(width: max(6, geo.size.width * fraction))
                }
            }
            .frame(height: 5)
            .accessibilityHidden(true)
        }
    }
}

/// JOJO Stand-panel inspired hexagonal 6-attribute radar chart (pure SwiftUI Shape/Path, iOS 16.6 compatible).
private struct StoryHexagonGridShape: Shape {
    let scale: CGFloat

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) * 0.5 * scale
        var path = Path()
        for i in 0..<6 {
            let angle = -CGFloat.pi / 2 + CGFloat(i) * (CGFloat.pi / 3)
            let pt = CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        path.closeSubpath()
        return path
    }
}

private struct StoryHexagonAxesShape: Shape {
    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let radius = min(rect.width, rect.height) * 0.5
        var path = Path()
        for i in 0..<6 {
            let angle = -CGFloat.pi / 2 + CGFloat(i) * (CGFloat.pi / 3)
            path.move(to: center)
            path.addLine(to: CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius))
        }
        return path
    }
}

private struct StoryAttributeRadarPolygonShape: Shape {
    let fractions: [CGFloat]

    func path(in rect: CGRect) -> Path {
        guard fractions.count == 6 else { return Path() }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let maxRadius = min(rect.width, rect.height) * 0.5
        var path = Path()
        for i in 0..<6 {
            let angle = -CGFloat.pi / 2 + CGFloat(i) * (CGFloat.pi / 3)
            let r = maxRadius * max(0.08, min(1.0, fractions[i]))
            let pt = CGPoint(x: center.x + cos(angle) * r, y: center.y + sin(angle) * r)
            if i == 0 { path.move(to: pt) } else { path.addLine(to: pt) }
        }
        path.closeSubpath()
        return path
    }
}

@MainActor
struct StoryAttributeRadarView: View {
    let attributes: StoryCharacterAttributes
    let appearance: LibraryAppearance
    let goldAccent: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .caption) private var legendWidth: CGFloat = 82

    private var keys: [StoryCharacterAttributeKey] {
        StoryCharacterAttributeKey.allCases
    }

    private var fractions: [CGFloat] {
        keys.map { CGFloat(attributes[$0]) / CGFloat(StoryCharacterAttributes.maxScore) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            StoryFittingRow(stackedSpacing: 3) {
                Text("六维面板（\(attributes.totalAllocated)/\(StoryCharacterAttributes.totalBudget)）")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(goldAccent)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("2 · 4 · 6 · 8 · 10")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(appearance.secondary.opacity(0.8))
            }

            if typeSize > .large {
                radarWithLegend
            } else {
                ViewThatFits(in: .horizontal) {
                    radarChart(inlineLabels: true).frame(minWidth: 254)
                    radarWithLegend
                }
            }
        }
        .padding(10)
        .background(appearance.subtleSurface.opacity(0.52), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(goldAccent.opacity(0.28), lineWidth: 0.7)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("story.profile.attributeRadar")
    }

    private var radarWithLegend: some View {
        VStack(spacing: 8) {
            radarChart(inlineLabels: false)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: legendWidth), spacing: 6)], spacing: 8) {
                ForEach(keys, id: \.rawValue) { key in
                    radarLabel(key)
                }
            }
        }
    }

    private func radarLabel(_ key: StoryCharacterAttributeKey) -> some View {
        let score = attributes[key]
        let tint = storyAttributeTierColor(for: score, appearance: appearance, goldAccent: goldAccent)
        return VStack(spacing: 2) {
            HStack(spacing: 3) {
                Text(key.title).foregroundStyle(appearance.foreground)
                Text("\(score)").monospacedDigit().foregroundStyle(tint)
            }
            .font(.caption.weight(.bold))
            Text(key.tierLabel(for: score))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(tint)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(tint.opacity(0.16), in: Capsule())
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func radarChart(inlineLabels: Bool) -> some View {
        GeometryReader { geo in
            let width = geo.size.width
            let height = geo.size.height
            let center = CGPoint(x: width * 0.5, y: height * 0.5)
            let radarRadius = inlineLabels ? min(width * 0.27, height * 0.29) : min(width, height) * 0.38
            let radarSize = radarRadius * 2

            ZStack {
                // JOJO Stand-panel outer double concentric rings
                Circle()
                    .stroke(goldAccent.opacity(0.24), style: StrokeStyle(lineWidth: 0.8, dash: [3, 3]))
                    .frame(width: radarSize + 18, height: radarSize + 18)
                    .position(center)

                Circle()
                    .stroke(goldAccent.opacity(0.45), lineWidth: 1.0)
                    .frame(width: radarSize + 8, height: radarSize + 8)
                    .position(center)

                // 5 concentric hexagon scale rings (2, 4, 6, 8, 10)
                ForEach([0.2, 0.4, 0.6, 0.8, 1.0], id: \.self) { level in
                    StoryHexagonGridShape(scale: level)
                        .stroke(
                            level == 1.0 ? goldAccent.opacity(0.48) : appearance.edge.opacity(0.42),
                            lineWidth: level == 1.0 ? 1.0 : 0.65
                        )
                        .frame(width: radarSize, height: radarSize)
                        .position(center)
                }

                // 6 radial axes
                StoryHexagonAxesShape()
                    .stroke(appearance.edge.opacity(0.45), lineWidth: 0.65)
                    .frame(width: radarSize, height: radarSize)
                    .position(center)

                // Data polygon fill + glow stroke
                StoryAttributeRadarPolygonShape(fractions: fractions)
                    .fill(
                        RadialGradient(
                            colors: [
                                goldAccent.opacity(appearance.isDarkSurface ? 0.46 : 0.36),
                                appearance.accent.opacity(appearance.isDarkSurface ? 0.24 : 0.18)
                            ],
                            center: .center,
                            startRadius: 4,
                            endRadius: radarRadius
                        )
                    )
                    .frame(width: radarSize, height: radarSize)
                    .position(center)
                    .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.82), value: fractions)

                StoryAttributeRadarPolygonShape(fractions: fractions)
                    .stroke(goldAccent, lineWidth: 1.8)
                    .frame(width: radarSize, height: radarSize)
                    .position(center)
                    .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.82), value: fractions)

                // Highlighted vertex dots
                ForEach(0..<6, id: \.self) { idx in
                    let angle = -CGFloat.pi / 2 + CGFloat(idx) * (CGFloat.pi / 3)
                    let r = radarRadius * max(0.08, min(1.0, fractions[idx]))
                    let vx = center.x + cos(angle) * r
                    let vy = center.y + sin(angle) * r
                    Circle()
                        .fill(goldAccent)
                        .frame(width: 6, height: 6)
                        .overlay(Circle().stroke(Color.white.opacity(0.85), lineWidth: 1))
                        .position(x: vx, y: vy)
                        .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.82), value: fractions)
                }

                if inlineLabels {
                    ForEach(0..<6, id: \.self) { idx in
                        let angle = -CGFloat.pi / 2 + CGFloat(idx) * (CGFloat.pi / 3)
                        let offset: CGFloat = idx == 0 || idx == 3 ? 29 : 22
                        radarLabel(keys[idx])
                            .fixedSize()
                            .position(
                                x: center.x + cos(angle) * (radarRadius + 42),
                                y: center.y + sin(angle) * (radarRadius + offset)
                            )
                    }
                }
            }
        }
        .frame(height: inlineLabels ? 244 : 154)
    }
}

/// Fit all available actions into equal columns, then wrap by the scaled short-label width.
@MainActor
private struct StoryPortraitActionGrid<Content: View>: View {
    let count: Int
    private let content: Content
    @ScaledMetric(relativeTo: .caption) private var minimumWidth: CGFloat = 52

    init(count: Int, @ViewBuilder content: () -> Content) {
        self.count = count
        self.content = content()
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) { content }
                .frame(minWidth: minimumWidth * CGFloat(count) + CGFloat(count - 1) * 6)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: minimumWidth), spacing: 6)], spacing: 6) {
                content
            }
        }
        .buttonStyle(StoryPortraitActionStyle())
    }
}

@MainActor
private struct StoryPortraitActionLabel: View {
    let title: String
    let symbol: String
    var isDrawing = false

    var body: some View {
        VStack(spacing: 4) {
            if isDrawing {
                ProgressView().controlSize(.small).accessibilityHidden(true)
            } else {
                Image(systemName: symbol).font(.subheadline.weight(.semibold)).accessibilityHidden(true)
            }
            Text(title).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 11))
    }
}

struct StoryPortraitActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.caption.weight(.semibold))
            .frame(minWidth: 44, maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.65 : 1)
    }
}

struct StoryPortraitTitle: View {
    let name: String
    let badge: String
    let identity: String
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            LinearGradient(colors: [.clear, .black.opacity(0.55), .black.opacity(0.91)],
                           startPoint: UnitPoint(x: 0.5, y: 0.69), endPoint: .bottom)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(name).font(.system(.title2, design: .serif).weight(.bold)).lineLimit(1)
                    Text(badge).font(.caption2.weight(.semibold)).lineLimit(1)
                        .padding(.horizontal, 7).padding(.vertical, 3)
                        .overlay { RoundedRectangle(cornerRadius: 4).stroke(Color.white.opacity(0.65), lineWidth: 0.6) }
                }
                if !identity.isEmpty { Text(identity).font(.caption).lineLimit(1) }
            }
            .foregroundStyle(.white).padding(20)
        }
        .allowsHitTesting(false)
    }
}

@MainActor
struct StoryPortraitHeader: View {
    let name: String
    let relation: String
    private let portraitPath: String?
    private let aliases: [String]
    let turns: [StoryTurn]
    let tint: Color
    let motif: StoryWorldMotif
    let knownMention: Int?
    @State private var lastMention = 0

    init(name: String, relation: String, sheet: StoryCharacterVisualSheet?,
         turns: [StoryTurn], tint: Color, motif: StoryWorldMotif, knownMention: Int? = nil) {
        self.name = name
        self.relation = relation
        portraitPath = sheet?.portraitDisplayPath
        aliases = sheet?.aliases ?? []
        self.turns = turns
        self.tint = tint
        self.motif = motif
        self.knownMention = knownMention
    }

    var body: some View {
        HStack(spacing: 10) {
            StoryCachedLocalImageView(path: portraitPath, maxPixelSize: 160, alignment: .top) {
                Text(String(name.prefix(1))).font(.system(.title3, design: .serif))
            }
            .frame(width: 36, height: 48)
            .background(tint.opacity(0.12))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(.system(.headline, design: .serif).weight(.bold)).lineLimit(1)
                let sequence = knownMention ?? lastMention
                Text(sequence > 0 ? "\(relation) · 第 \(sequence) 幕提及" : relation).font(.caption).lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: StorySafeSymbol.resolved(motif.symbol, fallback: "book.closed")).accessibilityHidden(true)
        }
        .foregroundStyle(tint)
        .task(id: turns.isEmpty) {
            guard knownMention == nil, !turns.isEmpty, lastMention == 0 else { return }
            let names = ([name] + aliases).filter { !$0.isEmpty }
            let found = await StoryHandFanCharacterDeckOverlay.findLastMention(names: names, turns: turns)
            guard !Task.isCancelled else { return }
            lastMention = found
        }
    }
}

/// Swap the single displayed face only while the card is edge-on.
@MainActor
struct StoryCollectible3DCard<Front: View, Back: View>: View {
    @Binding var isFlipped: Bool
    let borderTint: Color
    let isDarkSurface: Bool
    var worldMotif: StoryWorldMotif = .plain
    var highlightedOnDraw = false
    let portraitPath: String?
    let onOpenPortrait: (UIImage) -> Void
    @ViewBuilder let front: () -> Front
    @ViewBuilder let back: () -> Back

    @State private var tiltX: Double = 0
    @State private var tiltY: Double = 0
    @State private var shineUnit: UnitPoint = .topLeading
    @State private var revealShine = false
    @State private var isDragging = false
    @State private var showingBack = false
    @State private var flipAngle = 0.0
    @State private var flipID = UUID()
    @State private var flipTask: Task<Void, Never>?
    @State private var portraitTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var portrait: String? {
        guard let path = portraitPath?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else { return nil }
        return path
    }

    // One recognizer owns the face. A front portrait opens on a double tap,
    // the back and a portrait-free face keep their original flip gesture.
    private func activateFace() {
        guard showingBack == isFlipped else { return }
        StoryHaptics.selection()
        cancelPortrait()
        guard !showingBack, let path = portrait else {
            isFlipped.toggle()
            return
        }
        portraitTask = Task { @MainActor in
            let image = await StoryLocalImageCache.shared.loadFullImage(path: path)
            guard !Task.isCancelled, !isFlipped, !showingBack else { return }
            portraitTask = nil
            if let image = image ?? StoryLocalImageCache.shared.cachedImage(
                forPath: path, maxPixelSize: StoryLocalImageCache.cardPixels
            ) {
                onOpenPortrait(image)
            } else {
                isFlipped = true
            }
        }
    }

    private func cancelPortrait() {
        portraitTask?.cancel()
        portraitTask = nil
    }

    private func syncFace(_ target: Bool, animated: Bool) {
        cancelPortrait()
        flipTask?.cancel()
        flipTask = nil
        let token = UUID()
        flipID = token
        if !animated || reduceMotion {
            withAnimation(animated ? .easeOut(duration: 0.12) : nil) {
                showingBack = target
                flipAngle = 0
            }
            return
        }
        let settle = Animation.spring(response: 0.26, dampingFraction: 0.84)
        guard showingBack != target else {
            withAnimation(settle) { flipAngle = 0 }
            return
        }
        withAnimation(.easeIn(duration: 0.15)) { flipAngle = 90 }
        flipTask = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            guard !Task.isCancelled, token == flipID, isFlipped == target, !reduceMotion else { return }
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                showingBack = target
                flipAngle = -90
            }
            // Give SwiftUI a separate update for the invisible midpoint before settling.
            do { try await Task.sleep(for: .milliseconds(17)) } catch { return }
            guard !Task.isCancelled, token == flipID, isFlipped == target, !reduceMotion else { return }
            withAnimation(settle) { flipAngle = 0 }
            flipTask = nil
        }
    }

    var body: some View {
        Color.clear
            .aspectRatio(3.0 / 4.0, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .overlay {
                ZStack {
                    if showingBack {
                        back()
                    } else {
                        front()
                            .accessibilityElement(children: .combine)
                            .accessibilityAddTraits(.isButton)
                            .accessibilityHint(portrait == nil ? "翻到背面" : "查看角色大图")
                            .accessibilityAction(.default) { activateFace() }
                            .accessibilityIdentifier("story.card.front")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .task { @MainActor in
                guard highlightedOnDraw, !reduceMotion else { return }
                revealShine = true
                withAnimation(.easeOut(duration: 0.36)) { shineUnit = .bottomTrailing }
                try? await Task.sleep(for: .milliseconds(360))
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.12)) { revealShine = false }
            }
            .overlay {
                if (isDragging || revealShine) && !reduceMotion {
                    RadialGradient(
                        colors: [
                            Color.white.opacity(isDarkSurface ? 0.22 : 0.34),
                            borderTint.opacity(0.14),
                            Color.clear
                        ],
                        center: shineUnit,
                        startRadius: 8,
                        endRadius: 220
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .allowsHitTesting(false)
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [borderTint.opacity(0.85), borderTint.opacity(0.28), borderTint.opacity(0.75)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 0.8
                    )
                    .allowsHitTesting(false)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 15.5, style: .continuous)
                    .strokeBorder(borderTint.opacity(0.28), lineWidth: 0.5)
                    .padding(5)
                    .allowsHitTesting(false)
            }
            .shadow(
                color: Color.black.opacity(isDarkSurface ? 0.48 : 0.16),
                radius: isDragging ? 18 : 11,
                x: CGFloat(-tiltY * 0.45),
                y: isDragging ? 10 : 5
            )
            .rotation3DEffect(
                .degrees(reduceMotion ? 0 : tiltX),
                axis: (x: 1, y: 0, z: 0),
                perspective: 0.55
            )
            .rotation3DEffect(
                .degrees(reduceMotion ? 0 : tiltY),
                axis: (x: 0, y: 1, z: 0),
                perspective: 0.55
            )
            .rotation3DEffect(.degrees(reduceMotion ? 0 : flipAngle), axis: (x: 0, y: 1, z: 0), perspective: 0.55)
            .onAppear { syncFace(isFlipped, animated: false) }
            .onChange(of: isFlipped) { target in syncFace(target, animated: true) }
            .onChange(of: reduceMotion) { _ in syncFace(isFlipped, animated: false) }
            .onChange(of: portraitPath) { _ in cancelPortrait() }
            .onDisappear {
                cancelPortrait()
                flipID = UUID()
                flipTask?.cancel()
                flipTask = nil
            }
            .simultaneousGesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { value in
                        guard !reduceMotion else { return }
                        let dx = Double(value.translation.width)
                        let dy = Double(value.translation.height)
                        // Require clearly horizontal drag—especially on the scrollable back—to never fight vertical scrolling.
                        let horizontalBias = isFlipped ? 1.45 : 1.05
                        guard isDragging || (abs(dx) > 12 && abs(dx) > abs(dy) * horizontalBias) else { return }
                        isDragging = true
                        tiltY = max(-16, min(16, dx / 10.0))
                        tiltX = max(-11, min(11, -dy / 16.0))
                        let nx = max(0.05, min(0.95, 0.5 + value.translation.width / 260.0))
                        let ny = max(0.05, min(0.95, 0.5 + value.translation.height / 320.0))
                        shineUnit = UnitPoint(x: nx, y: ny)
                    }
                    .onEnded { _ in
                        guard !reduceMotion, isDragging else { return }
                        withAnimation(.spring(response: 0.42, dampingFraction: 0.72)) {
                            tiltX = 0
                            tiltY = 0
                            isDragging = false
                        }
                    }
            )
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .onTapGesture(count: 2, perform: activateFace)
    }
}

// MARK: - 1. In-Session Character Card Book & Supporting Bond Cards (角色卡册与配角动态羁绊卡)

private final class StoryProfileSource: Sendable {
    let session: StorySession
    let turns: [StoryTurn]

    init(_ session: StorySession, turns: [StoryTurn]) {
        self.session = session
        self.turns = turns
    }

    func load() async -> (hero: StoryPortraitTarget?, supporting: [StoryPortraitTarget], templates: [StoryCharacterCardTemplate]) {
        let saved = StoryCharacterVisualStore.load(sessionID: session.id)
        let owner = StoryPeople.primaryOwnerID(sessionID: session.id, name: session.roleName, profile: session.profile, sheets: saved)
        let hero = saved.first { $0.dossier.isKnown && $0.isProtagonist && $0.id == owner }
        let supporting = saved.compactMap { sheet -> StoryPortraitTarget? in
            guard sheet.dossier.isKnown, !sheet.isProtagonist, sheet.id != hero?.id else { return nil }
            return StoryPortraitTarget(sheet)
        }
        return (hero.map(StoryPortraitTarget.init), supporting, (try? StoryCharacterCardStore.load()) ?? [])
    }
}

@MainActor
struct StoryCharacterProfileSheet: View {
    private let source: StoryProfileSource
    private var session: StorySession { source.session }
    let appearance: LibraryAppearance
    private var turns: [StoryTurn] { source.turns }
    private let worldMotif: StoryWorldMotif
    var onCallCharacter: ((String) -> Void)? = nil
    var onOpenVisuals: (() -> Void)? = nil
    let onSave: @MainActor (StoryCharacterProfile) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var imageStyleStore = StoryImageStyleObservableStore.shared
    @ObservedObject private var autoPortraitCoordinator = StoryCharacterAutoPortraitCoordinator.shared

    @State private var gender: String
    @State private var age: String
    @State private var attributes: StoryCharacterAttributes
    @State private var worldGenre: String
    @State private var identity: String
    @State private var personality: String
    @State private var background: String
    @State private var entryHook: String
    @State private var traitItems: [TraitRow]
    @State private var newTraitKey: String = ""
    @State private var newTraitValue: String = ""
    @State private var protagonistTarget: StoryPortraitTarget?
    @State private var supportingVisualSheets: [StoryPortraitTarget] = []
    @State private var savedTemplates: [StoryCharacterCardTemplate] = []
    @State private var isProtagonistFlipped = false
    @State private var isEditingProfile = false
    @State private var expandedBondIDs: Set<UUID> = []
    @State private var isPresentingTemplatePicker = false
    @State private var portraitStudio: StoryPortraitTarget?
    @State private var fullscreenPortraitImage: UIImage?
    @State private var feedbackMessage: String?
    @State private var isSaving = false
    @State private var errorMessage: String?
    @State private var reloadLocalTask: Task<Void, Never>?

    private struct TraitRow: Identifiable, Equatable {
        let id: UUID
        var key: String
        var value: String
    }

    init(
        session: StorySession,
        appearance: LibraryAppearance,
        turns: [StoryTurn] = [],
        onCallCharacter: ((String) -> Void)? = nil,
        onOpenVisuals: (() -> Void)? = nil,
        onSave: @escaping @MainActor (StoryCharacterProfile) async throws -> Void
    ) {
        source = StoryProfileSource(session, turns: turns)
        self.appearance = appearance
        self.worldMotif = StoryResolvedStyle.resolve(world: StoryWorldTheme.resolve(session: session), base: appearance).worldMotif
        self.onCallCharacter = onCallCharacter
        self.onOpenVisuals = onOpenVisuals
        self.onSave = onSave
        let existing = session.profile ?? StoryCharacterProfile()
        _gender = State(initialValue: existing.gender)
        _age = State(initialValue: existing.age)
        _attributes = State(initialValue: existing.attributes ?? .balanced)
        _worldGenre = State(initialValue: existing.worldGenre)
        _identity = State(initialValue: existing.identity)
        _personality = State(initialValue: existing.personality)
        _background = State(initialValue: existing.background)
        _entryHook = State(initialValue: existing.entryHook)
        let sortedTraits = existing.traits.keys.sorted().map {
            TraitRow(id: UUID(), key: $0, value: existing.traits[$0] ?? "")
        }
        _traitItems = State(initialValue: sortedTraits)
    }

    private var protagonistVisualSheet: StoryCharacterVisualSheet? { protagonistTarget?.sheet }

    private var goldAccent: Color {
        appearance.isDarkSurface
            ? Color(red: 0.87, green: 0.72, blue: 0.42)
            : Color(red: 0.62, green: 0.44, blue: 0.16)
    }

    private var cardBackdropGradient: LinearGradient {
        if appearance.isDarkSurface {
            return LinearGradient(
                colors: [
                    Color(red: 0.12, green: 0.13, blue: 0.16),
                    Color(red: 0.08, green: 0.09, blue: 0.11)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
        return LinearGradient(
            colors: [
                appearance.surface,
                Color(red: 0.96, green: 0.93, blue: 0.87)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let errorMessage {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(appearance.sealAccent)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(appearance.sealSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    if let activeName = autoPortraitCoordinator.activeCharacterName,
                       autoPortraitCoordinator.activeSessionID == session.id {
                        HStack(spacing: 8) {
                            ProgressView()
                                .tint(appearance.accent)
                                .scaleEffect(0.75)
                            Text("正在按主画风「\(imageStyleStore.selectedPreset.name)」自动绘制「\(activeName)」定妆照…")
                                .font(.caption)
                                .foregroundStyle(appearance.accent)
                        }
                        .padding(11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(appearance.accentSoft.opacity(0.82), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    } else if let portraitFailure = autoPortraitCoordinator.failureMessageBySession[session.id] {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(appearance.sealAccent)
                                .padding(.top, 1)
                                .accessibilityHidden(true)
                            Text(portraitFailure)
                                .font(.caption)
                                .foregroundStyle(appearance.sealAccent)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 4)
                            if let retry = autoPortraitCoordinator.retryBySession[session.id] {
                                Button {
                                    StoryHaptics.selection()
                                    autoPortraitCoordinator.retryFailedPortraits(sessionID: session.id, retry: retry)
                                } label: {
                                    Label("重试定妆照", systemImage: "arrow.clockwise")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(appearance.accent)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 5)
                                        .background(appearance.accentSoft, in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .accessibilityIdentifier("story.profile.retryAutoPortrait")
                            }
                            Button {
                                autoPortraitCoordinator.clearFailure(sessionID: session.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(appearance.secondary)
                                    .frame(minWidth: 24, minHeight: 24)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("关闭定妆照失败提示")
                        }
                        .padding(11)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(appearance.sealSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    if let feedbackMessage {
                        Text(feedbackMessage)
                            .font(.caption)
                            .foregroundStyle(appearance.accent)
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(appearance.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }

                    AnyView(protagonistCardSection)
                    if let hero = protagonistVisualSheet {
                        StoryPortraitStatusLine(sessionID: session.id, sheet: hero, appearance: appearance)
                    }
                    templateToolbarRow

                    if isEditingProfile {
                        StoryCharacterAttributesAllocatorView(
                            attributes: $attributes,
                            appearance: appearance
                        )
                        coreFieldsCard
                        traitsCard
                    }

                    AnyView(supportingBondsSection)
                }
                .padding(.horizontal, LibraryAppearance.horizontalInset)
                .padding(.top, 12)
                .padding(.bottom, 28)
            }
            .background(appearance.page.ignoresSafeArea())
            .foregroundStyle(appearance.foreground)
            .tint(appearance.accent)
            .storyKeyboardDismissible()
            .navigationTitle("角色卡册与配角羁绊")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") { dismiss() }
                        .foregroundStyle(appearance.secondary)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(isSaving ? "保存中…" : "保存") {
                        commitProfile()
                    }
                    .font(AppVisualStyle.actionFont)
                    .foregroundStyle(appearance.accent)
                    .disabled(isSaving)
                    .accessibilityIdentifier("story.profile.save")
                }
            }
            .sheet(isPresented: $isPresentingTemplatePicker) {
                StoryCharacterCardTemplatePickerSheet(
                    appearance: appearance,
                    templates: savedTemplates,
                    onSelect: { template in
                        applyTemplate(template)
                        isPresentingTemplatePicker = false
                    },
                    onDelete: { id in
                        try? StoryCharacterCardStore.delete(id: id)
                        reloadLocalState()
                    }
                )
            }
            .onAppear {
                reloadLocalState()
            }
            .onDisappear {
                reloadLocalTask?.cancel()
                reloadLocalTask = nil
            }
            .onChange(of: autoPortraitCoordinator.lastUpdatedToken) { _ in
                reloadLocalState()
            }
            .sheet(item: $portraitStudio, onDismiss: reloadLocalState) { target in
                StoryPortraitStudioSheet(sessionID: session.id, sheet: target.sheet, protagonistName: session.roleName,
                                         profile: target.sheet.isProtagonist ? buildDraftProfile() : nil,
                                         worldGenre: autoPortraitCoordinator.genre(sessionID: session.id), appearance: appearance,
                                         sourceSession: session)
            }
            .fullScreenCover(isPresented: Binding(
                get: { fullscreenPortraitImage != nil },
                set: { if !$0 { fullscreenPortraitImage = nil } }
            )) {
                if let img = fullscreenPortraitImage {
                    StoryFullScreenImageViewer(image: img, onDismiss: { fullscreenPortraitImage = nil })
                }
            }
        }
        .accessibilityIdentifier("story.profile.sheet")
    }

    // MARK: - Protagonist 3D Collectible Card

    private func traitTierColor(_ tier: StoryTraitTier) -> Color {
        switch tier {
        case .flaw: return Color(red: 0.86, green: 0.34, blue: 0.34)
        case .common: return appearance.secondary
        case .fine: return Color(red: 0.28, green: 0.58, blue: 0.88)
        case .rare: return Color(red: 0.64, green: 0.38, blue: 0.86)
        case .legendary: return goldAccent
        }
    }

    private var protagonistCardSection: some View {
        let allEquippedTraits = (session.profile?.pickedTraits ?? []) + (session.profile?.rolledTraits ?? [])
        let allKeepsakes = (session.profile?.pickedKeepsakes ?? []) + (session.profile?.rolledKeepsakes ?? [])

        return VStack(spacing: 8) {
            StoryCollectible3DCard(
                isFlipped: $isProtagonistFlipped,
                borderTint: goldAccent,
                isDarkSurface: appearance.isDarkSurface, worldMotif: worldMotif,
                portraitPath: protagonistVisualSheet?.portraitDisplayPath, onOpenPortrait: { fullscreenPortraitImage = $0 }
            ) {
                ZStack(alignment: .bottomLeading) {
                    cardPortraitFullBleed(
                        name: session.roleName,
                        imagePath: protagonistVisualSheet?.portraitDisplayPath,
                        tint: goldAccent
                    )

                    StoryPortraitTitle(name: session.roleName, badge: "主角",
                                       identity: identity.isEmpty ? (session.roleKind == .canon ? "原著角色" : "原创角色") : identity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(cardBackdropGradient)
            } back: {
                VStack(alignment: .leading, spacing: 10) {
                    StoryPortraitHeader(name: session.roleName, relation: "主角", sheet: protagonistVisualSheet,
                                        turns: isProtagonistFlipped ? turns : [], tint: goldAccent, motif: worldMotif)
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 10) {
                            if attributes.enabled {
                                StoryAttributeRadarView(
                                    attributes: attributes,
                                    appearance: appearance,
                                    goldAccent: goldAccent
                                )
                            }

                            if !allEquippedTraits.isEmpty {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("已装备特质（\(allEquippedTraits.count)）")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(goldAccent)
                                    ScrollView(.horizontal, showsIndicators: false) {
                                        HStack(spacing: 6) {
                                            ForEach(allEquippedTraits.prefix(3)) { trait in
                                                let tint = traitTierColor(trait.tier)
                                                Text("\(trait.tier.title)·\(trait.name)")
                                                    .font(.caption2.weight(.semibold))
                                                    .foregroundStyle(tint)
                                                    .padding(.horizontal, 8)
                                                    .padding(.vertical, 4)
                                                    .background(tint.opacity(0.15), in: Capsule())
                                            }
                                        }
                                    }
                                }
                            }

                            if !allKeepsakes.isEmpty {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("开局随身物（\(allKeepsakes.count)）")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(goldAccent)
                                    ScrollView(.horizontal, showsIndicators: false) {
                                        HStack(spacing: 6) {
                                            ForEach(allKeepsakes) { item in
                                                Text("\(item.tier.title)·\(item.name)")
                                                    .font(.caption2.weight(.medium))
                                                    .foregroundStyle(appearance.foreground)
                                                    .padding(.horizontal, 8)
                                                    .padding(.vertical, 4)
                                                    .background(appearance.subtleSurface, in: Capsule())
                                            }
                                        }
                                    }
                                }
                            }

                            DisclosureGroup("人物小传与档案") {
                                if let compass = session.profile?.personalityCompass, !compass.anchorLines.isEmpty {
                                    dossierDetailRow(label: "双极性情罗盘", value: compass.anchorLines.joined(separator: "\n"))
                                }

                                if let polished = session.profile?.polishedDossier {
                                    dossierDetailRow(label: "人物小传", value: polished)
                                }

                                VStack(alignment: .leading, spacing: 7) {
                                    dossierDetailRow(label: "性别", value: gender)
                                    dossierDetailRow(label: "年龄", value: age)
                                    dossierDetailRow(label: "种族", value: session.profile?.race ?? "")
                                    dossierDetailRow(label: "出身", value: session.profile?.origin ?? "")
                                    if let realm = session.profile?.realm, !realm.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        dossierDetailRow(
                                            label: "初始境界",
                                            value: realm.summary.isEmpty ? realm.name : "\(realm.name)（\(realm.summary)）"
                                        )
                                    }
                                    dossierDetailRow(label: "身份与立场", value: identity)
                                    dossierDetailRow(label: "性格与腔调", value: personality)
                                    dossierDetailRow(label: "出身来历", value: background)
                                    dossierDetailRow(label: "入场契机", value: entryHook)
                                    if let anchor = protagonistVisualSheet?.appearanceAnchor.trimmingCharacters(in: .whitespacesAndNewlines), !anchor.isEmpty {
                                        dossierDetailRow(label: "外貌锚点", value: anchor)
                                    }
                                }
                                LazyVStack(alignment: .leading, spacing: 7) {
                                    ForEach(traitItems) { item in dossierDetailRow(label: item.key, value: item.value) }
                                }
                            }.font(.caption)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(19)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(cardBackdropGradient)
            }
            .accessibilityIdentifier("story.profile.protagonistCard")
            protagonistActions
        }
    }

    private var protagonistActions: some View {
        let hasPortrait = protagonistVisualSheet?.portraitDisplayPath != nil
        let isDrawing = autoPortraitCoordinator.progress(sessionID: session.id, id: protagonistVisualSheet?.id ?? session.id) != nil
        let count = 3 + (onCallCharacter == nil ? 0 : 1) + (onOpenVisuals == nil ? 0 : 1)
        return StoryPortraitActionGrid(count: count) {
            if let onCallCharacter {
                Button { dismiss(); onCallCharacter(session.roleName) } label: {
                    StoryPortraitActionLabel(title: "调用", symbol: "at")
                }
                .accessibilityIdentifier("story.profile.callProtagonist")
            }
            Button { StoryHaptics.cardTick(); isProtagonistFlipped.toggle() } label: {
                StoryPortraitActionLabel(title: "翻面", symbol: StorySafeSymbol.resolved("rectangle.2.swap", fallback: "arrow.triangle.2.circlepath"))
            }
            .accessibilityIdentifier("story.profile.flipProtagonist")

            Button {
                StoryHaptics.selection()
                triggerDirectProtagonistPortrait()
            } label: {
                portraitGenerationLabel(hasPortrait: hasPortrait, isDrawing: isDrawing)
                    .foregroundStyle(goldAccent)
                    .tint(goldAccent)
            }
            .accessibilityIdentifier("story.profile.generateProtagonistPortrait")

            Button {
                StoryHaptics.selection()
                withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                    isEditingProfile.toggle()
                }
            } label: {
                StoryPortraitActionLabel(title: isEditingProfile ? "收起" : "编辑", symbol: "pencil")
                    .foregroundStyle(appearance.foreground)
            }
            .accessibilityLabel(isEditingProfile ? "收起编辑" : "编辑档案")
            .accessibilityIdentifier("story.profile.toggleEdit")

            if let onOpenVisuals {
                Button {
                    StoryHaptics.selection()
                    dismiss()
                    onOpenVisuals()
                } label: {
                    StoryPortraitActionLabel(title: "形象库", symbol: StorySafeSymbol.resolved("photo.on.rectangle.angled", fallback: "photo"))
                        .foregroundStyle(appearance.secondary)
                }
                .accessibilityIdentifier("story.profile.openVisuals")
            }
        }
        .foregroundStyle(appearance.accent)
    }

    private func portraitGenerationLabel(hasPortrait: Bool, isDrawing: Bool) -> some View {
        StoryPortraitActionLabel(
            title: isDrawing ? "处理中" : (hasPortrait ? "定妆室" : "定妆"),
            symbol: hasPortrait ? "arrow.clockwise" : "sparkles",
            isDrawing: isDrawing
        )
        .accessibilityLabel(isDrawing ? "查看定妆进度" : (hasPortrait ? "管理定妆照" : "打开定妆室"))
    }

    private var templateToolbarRow: some View {
        StoryFittingRow(spacing: 10) {
            Button {
                saveCurrentAsTemplate()
            } label: {
                Label("存为角色卡模板", systemImage: "square.and.arrow.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(appearance.accentSoft, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("story.profile.saveTemplate")

            Button {
                reloadLocalState()
                isPresentingTemplatePicker = true
            } label: {
                Label("载入模板（\(savedTemplates.count)）", systemImage: "rectangle.stack")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(appearance.surface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                            .allowsHitTesting(false)
                    }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("story.profile.loadTemplate")
        }
    }

    // MARK: - Supporting Cast Dynamic Bond Cards

    private var supportingBondsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("配角动态羁绊卡")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                Spacer()
                Text("\(supportingVisualSheets.count) 位")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(appearance.secondary)
            }

            if supportingVisualSheets.isEmpty {
                StoryWorldEmptyState(motif: worldMotif, tint: goldAccent, title: "还未相逢",
                                     subtitle: "推进故事，或在形象库收录配角。新羁绊会在这里留下印记。")
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(appearance.edge.opacity(0.65), lineWidth: 0.7)
                        .allowsHitTesting(false)
                }
            } else {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(supportingVisualSheets) { target in
                        supportingBondCard(target)
                    }
                }
            }
        }
    }

    private func supportingBondCard(_ target: StoryPortraitTarget) -> some View {
        let isFlippedBinding = Binding<Bool>(
            get: { expandedBondIDs.contains(target.id) },
            set: { next in
                if next {
                    expandedBondIDs.insert(target.id)
                } else {
                    expandedBondIDs.remove(target.id)
                }
            }
        )
        let tierTint = favorabilityTint(for: target.sheet.favorabilityTier)
        let impression = target.sheet.favorabilityImpression
        let reason = target.sheet.favorabilityReason
        let hasPortrait = target.sheet.portraitDisplayPath != nil
        let isDrawing = autoPortraitCoordinator.progress(sessionID: session.id, id: target.id) != nil

        return VStack(spacing: 8) {
            StoryCollectible3DCard(
                isFlipped: isFlippedBinding,
                borderTint: tierTint,
                isDarkSurface: appearance.isDarkSurface, worldMotif: worldMotif,
                portraitPath: target.sheet.portraitDisplayPath, onOpenPortrait: { fullscreenPortraitImage = $0 }
            ) {
                ZStack(alignment: .bottomLeading) {
                    cardPortraitFullBleed(
                        name: target.sheet.name,
                        imagePath: target.sheet.portraitDisplayPath,
                        tint: tierTint
                    )

                    StoryPortraitTitle(name: target.sheet.name, badge: target.sheet.favorabilityTier.displayTitle,
                                       identity: target.sheet.roleTag.isEmpty ? impression : target.sheet.roleTag)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(cardBackdropGradient)
            } back: {
                VStack(alignment: .leading, spacing: 10) {
                    StoryPortraitHeader(name: target.sheet.name, relation: target.sheet.favorabilityTier.displayTitle, sheet: target.sheet,
                                        turns: isFlippedBinding.wrappedValue ? turns : [], tint: tierTint, motif: worldMotif)
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 6) {
                            if !impression.isEmpty {
                                dossierDetailRow(label: "最新印象", value: impression)
                            }
                            if !reason.isEmpty {
                                dossierDetailRow(label: "羁绊变动原因", value: reason)
                            }
                            dossierDetailRow(label: "最近变化", value: target.sheet.lastChangeNote)
                            DisclosureGroup("形象与装束") {
                                dossierDetailRow(label: "外貌锚点", value: target.sheet.appearanceTokens)
                                dossierDetailRow(label: "常驻装束", value: target.sheet.outfitTokens)
                                dossierDetailRow(label: "武器与随身物", value: target.sheet.weaponAndPropsTokens)
                            }.font(.caption)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .padding(19)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(cardBackdropGradient)
            }
            StoryPortraitActionGrid(count: onCallCharacter == nil ? 2 : 3) {
                if let onCallCharacter {
                    Button { dismiss(); onCallCharacter(target.sheet.name) } label: {
                        StoryPortraitActionLabel(title: "调用", symbol: "at")
                    }
                    .accessibilityIdentifier("story.profile.callSupporting.\(target.id.uuidString)")
                }
                Button { StoryHaptics.cardTick(); isFlippedBinding.wrappedValue.toggle() } label: {
                    StoryPortraitActionLabel(title: "翻面", symbol: StorySafeSymbol.resolved("rectangle.2.swap", fallback: "arrow.triangle.2.circlepath"))
                }
                Button {
                    StoryHaptics.selection()
                    portraitStudio = target
                } label: {
                    portraitGenerationLabel(hasPortrait: hasPortrait, isDrawing: isDrawing)
                        .tint(appearance.accent)
                }
                .accessibilityIdentifier("story.profile.generateSupportingPortrait.\(target.id.uuidString)")
            }
            StoryPortraitStatusLine(sessionID: session.id, sheet: target.sheet, appearance: appearance)
            .foregroundStyle(appearance.accent)
        }
    }

    @ViewBuilder
    private func cardPortraitFullBleed(
        name: String,
        imagePath: String?,
        tint: Color
    ) -> some View {
        let monogram = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1))
        StoryCachedLocalImageView(
            path: imagePath,
            maxPixelSize: StoryLocalImageCache.cardPixels,
            alignment: .top
        ) {
            ZStack {
                LinearGradient(
                    colors: [
                        tint.opacity(appearance.isDarkSurface ? 0.34 : 0.24),
                        appearance.isDarkSurface ? Color(red: 0.09, green: 0.10, blue: 0.13) : Color(red: 0.90, green: 0.86, blue: 0.78)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                StoryWorldSeal(motif: worldMotif, tint: tint, size: 26).offset(y: 48)
                Text(monogram.isEmpty ? "角" : monogram)
                    .font(.system(size: 38, weight: .bold, design: .serif))
                    .foregroundStyle(tint)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .accessibilityLabel("查看「\(name)」全屏高清定妆照")
    }

    @ViewBuilder
    private func dossierDetailRow(label: String, value: String) -> some View {
        if value.contains(where: { !$0.isWhitespace }) {
            VStack(alignment: .leading, spacing: 2) {
                StoryArchiveField(title: "档案项目", text: label)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(goldAccent)
                StoryArchiveField(title: StoryLongTextDisclosure.excerpt(label), text: value)
                    .font(.caption)
                    .foregroundStyle(appearance.foreground.opacity(0.92))
            }
        }
    }

    private func favorabilityTint(for tier: StoryFavorabilityTier) -> Color {
        switch tier {
        case .hostile: return Color(red: 0.86, green: 0.28, blue: 0.28)
        case .wary: return Color(red: 0.84, green: 0.56, blue: 0.24)
        case .stranger: return appearance.secondary
        case .friendly: return Color(red: 0.28, green: 0.68, blue: 0.54)
        case .trusted: return appearance.accent
        case .intimate: return Color(red: 0.90, green: 0.44, blue: 0.62)
        }
    }

    private var coreFieldsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            labeledField(title: "性别", text: $gender, multiline: false, id: "story.profile.gender")
            labeledField(title: "年龄", text: $age, multiline: false, id: "story.profile.age")
            labeledField(title: "身份与立场", text: $identity, multiline: true, id: "story.profile.identity")
            labeledField(title: "核心性格与语态", text: $personality, multiline: true, id: "story.profile.personality")
            labeledField(title: "出身来历", text: $background, multiline: true, id: "story.profile.background")
            labeledField(title: "入场契机 / 当前目标", text: $entryHook, multiline: true, id: "story.profile.entryHook")
        }
        .padding(14)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    private func reloadLocalState() {
        reloadLocalTask?.cancel()
        reloadLocalTask = Task { @MainActor in
            let loaded = await source.load()
            guard !Task.isCancelled else { return }
            protagonistTarget = loaded.hero
            supportingVisualSheets = loaded.supporting
            savedTemplates = loaded.templates
            reloadLocalTask = nil
        }
    }

    private func buildDraftProfile() -> StoryCharacterProfile {
        var traitsDict: [String: String] = [:]
        for row in traitItems {
            let k = row.key.trimmingCharacters(in: .whitespacesAndNewlines)
            let v = row.value.trimmingCharacters(in: .whitespacesAndNewlines)
            if !k.isEmpty && !v.isEmpty {
                traitsDict[k] = v
            }
        }
        var updated = session.profile ?? StoryCharacterProfile()
        updated.gender = gender.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.age = age.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.attributes = attributes
        updated.identity = identity.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.personality = personality.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.background = background.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.entryHook = entryHook.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.worldGenre = worldGenre.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.traits = traitsDict
        return updated
    }

    private func saveCurrentAsTemplate() {
        let profile = buildDraftProfile()
        let template = StoryCharacterCardTemplate(
            name: session.roleName,
            profile: profile,
            visualSheet: protagonistVisualSheet
        )
        do {
            try StoryCharacterCardStore.save(template)
            reloadLocalState()
            StoryHaptics.success()
            feedbackMessage = "已将「\(template.name)」存为可跨局复用的角色卡模板。"
            errorMessage = nil
        } catch {
            errorMessage = "保存模板失败：\(error.localizedDescription)"
        }
    }

    private func applyTemplate(_ template: StoryCharacterCardTemplate) {
        let merged = template.applying(to: buildDraftProfile())
        gender = merged.gender
        age = merged.age
        if let templateAttrs = merged.attributes {
            attributes = templateAttrs
        }
        identity = merged.identity
        personality = merged.personality
        background = merged.background
        entryHook = merged.entryHook
        traitItems = merged.traits.keys.sorted().map {
            TraitRow(id: UUID(), key: $0, value: merged.traits[$0] ?? "")
        }
        StoryHaptics.selection()
        feedbackMessage = "已载入模板「\(template.name)」，点击右上角「保存」即可写入本局。"
        errorMessage = nil
    }

    private var traitsCard: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("细化特征维度（性别、年龄、境界、特质等）")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(traitItems.count) 项")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(appearance.secondary)
            }

            ForEach($traitItems) { $item in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        TextField("", text: $item.key)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        Button {
                            traitItems.removeAll { $0.id == item.id }
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                                .foregroundStyle(appearance.sealAccent)
                        }
                        .buttonStyle(.plain)
                    }
                    TextField("", text: $item.value, axis: .vertical)
                        .font(.caption)
                        .lineLimit(1...4)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .padding(10)
                .background(appearance.page.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("新增维度")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(appearance.secondary)
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("维度名").font(.caption2).foregroundStyle(appearance.secondary)
                        TextField("", text: $newTraitKey)
                            .font(.caption)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .frame(maxWidth: 120)

                    VStack(alignment: .leading, spacing: 3) {
                        Text("设定内容").font(.caption2).foregroundStyle(appearance.secondary)
                        TextField("", text: $newTraitValue)
                            .font(.caption)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
                Button {
                    let k = newTraitKey.trimmingCharacters(in: .whitespacesAndNewlines)
                    let v = newTraitValue.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !k.isEmpty, !v.isEmpty else { return }
                    traitItems.append(TraitRow(id: UUID(), key: k, value: v))
                    newTraitKey = ""
                    newTraitValue = ""
                    StoryHaptics.selection()
                } label: {
                    Label("添加维度", systemImage: "plus.circle.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(appearance.accentSoft, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(
                    newTraitKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || newTraitValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                )
                .accessibilityIdentifier("story.profile.addTrait")
            }
        }
        .padding(14)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    private func labeledField(title: String, text: Binding<String>, multiline: Bool, id: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(appearance.secondary)
            if multiline {
                TextField("", text: text, axis: .vertical)
                    .font(.subheadline)
                    .lineLimit(1...4)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityIdentifier(id)
            } else {
                TextField("", text: text)
                    .font(.subheadline)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(appearance.subtleSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .accessibilityIdentifier(id)
            }
        }
    }

    private func triggerDirectProtagonistPortrait() {
        portraitStudio = StoryPortraitTarget(protagonistVisualSheet ?? StoryCharacterVisualSheet(
            id: session.id, name: session.roleName, isProtagonist: true, roleTag: "主角"
        ))
    }

    private func commitProfile() {
        let next = buildDraftProfile()
        isSaving = true
        errorMessage = nil
        Task { @MainActor in
            defer { isSaving = false }
            do {
                try await onSave(next)
                let identityChanged = session.profile?.gender != next.gender || session.profile?.age != next.age ||
                    session.profile?.race != next.race || session.profile?.appearanceNote != next.appearanceNote
                if !(next.pureTavernPreference ?? session.isPureTavern) {
                    StoryCharacterAutoPortraitCoordinator.shared.enqueueAutoPortraits(
                        sessionID: session.id,
                        protagonistName: session.roleName,
                        profile: next, worldGenre: autoPortraitCoordinator.genre(sessionID: session.id),
                        changedIDs: identityChanged ? [protagonistVisualSheet?.id ?? session.id] : []
                    )
                }
                StoryHaptics.success()
                dismiss()
            } catch {
                errorMessage = "保存角色档案失败：\(error.localizedDescription)"
            }
        }
    }
}

@MainActor
struct StoryCharacterCardTemplatePickerSheet: View {
    let appearance: LibraryAppearance
    let templates: [StoryCharacterCardTemplate]
    let onSelect: (StoryCharacterCardTemplate) -> Void
    let onDelete: ((UUID) -> Void)?

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if templates.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "rectangle.stack")
                            .font(.system(size: 30, weight: .light))
                            .foregroundStyle(appearance.secondary)
                            .accessibilityHidden(true)
                        Text("暂无已保存的角色卡模板")
                            .font(.headline)
                            .foregroundStyle(appearance.foreground)
                        Text("在任意故事的角色卡册中点击「存为角色卡模板」，即可在跨局创建故事时一键载入。")
                            .font(.caption)
                            .foregroundStyle(appearance.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 28)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(templates) { template in
                                VStack(alignment: .leading, spacing: 8) {
                                    HStack(spacing: 8) {
                                        Text(template.name)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(appearance.foreground)
                                        if !template.gender.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                            Text(template.gender)
                                                .font(.caption2.weight(.medium))
                                                .foregroundStyle(appearance.accent)
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 2.5)
                                                .background(appearance.accentSoft, in: Capsule())
                                        }
                                        Spacer(minLength: 4)
                                        if let onDelete {
                                            Button {
                                                StoryHaptics.selection()
                                                onDelete(template.id)
                                            } label: {
                                                Image(systemName: "trash")
                                                    .font(.caption)
                                                    .foregroundStyle(appearance.sealAccent)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }

                                    let preview = [template.identity, template.personality, template.entryHook]
                                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                                        .filter { !$0.isEmpty }
                                        .joined(separator: " · ")
                                    if !preview.isEmpty {
                                        Text(preview)
                                            .font(.caption)
                                            .foregroundStyle(appearance.secondary)
                                            .lineLimit(2)
                                    }

                                    Button {
                                        onSelect(template)
                                    } label: {
                                        Text("套用此角色卡")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(appearance.accent)
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 6)
                                            .background(appearance.accentSoft, in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(14)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .strokeBorder(appearance.edge.opacity(0.7), lineWidth: 0.7)
                                        .allowsHitTesting(false)
                                }
                            }
                        }
                        .padding(.horizontal, LibraryAppearance.horizontalInset)
                        .padding(.top, 12)
                        .padding(.bottom, 24)
                    }
                }
            }
            .background(appearance.page.ignoresSafeArea())
            .storyKeyboardDismissible()
            .navigationTitle("角色卡模板库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                        .foregroundStyle(appearance.accent)
                }
            }
        }
    }
}

// MARK: - 2. Character Visual Consistency Manager (生图角色形象库)

/// Display ordinary names and short facts directly. Only large or many-line
/// fields need a second screen; editing and persistence always use the original.
@MainActor
private struct StoryArchiveField: View {
    let title: String
    let text: String

    var body: some View {
        let excerpt = StoryLongTextDisclosure.excerpt(text)
        if excerpt != text || excerpt.filter(\.isNewline).count >= 3 {
            StoryLongTextDisclosure(title: title, text: text)
        } else {
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// An editor must save against the record it opened, even if a pending portrait
/// finishes while it is visible. Keep that record out of the manager's value type.
private struct StoryVisualDestination: Identifiable {
    enum Screen: Equatable { case create, edit, studio }

    let id = UUID()
    let screen: Screen
    let target: StoryPortraitTarget
}

private final class StoryVisualLibrarySource: Sendable {
    let profile: StoryCharacterProfile?

    init(profile: StoryCharacterProfile?) { self.profile = profile }

    func load(sessionID: UUID, name: String, activeProfile: StoryCharacterProfile?) async
        -> (StoryWorldVisualProfile, [StoryPortraitTarget]) {
        let (world, sheets) = await StoryPortraitWork.visuals(sessionID, name: name, profile: activeProfile ?? profile)
        return (world, sheets.map(StoryPortraitTarget.init))
    }

    static func delete(id: UUID, sessionID: UUID) async {
        StoryCharacterVisualStore.delete(id: id, sessionID: sessionID)
    }
}

@MainActor
struct StoryCharacterVisualManagerSheet: View {
    let sessionID: UUID
    let protagonistName: String?
    let appearance: LibraryAppearance
    let seedPrompt: String?
    let defaultWorldGenre: StoryWorldGenre
    let embedded: Bool
    private let source: StoryVisualLibrarySource

    init(sessionID: UUID, protagonistName: String?, appearance: LibraryAppearance,
         seedPrompt: String? = nil, defaultWorldGenre: StoryWorldGenre = .general,
         protagonistProfile: StoryCharacterProfile? = nil, embedded: Bool = false) {
        self.sessionID = sessionID
        self.protagonistName = protagonistName
        self.appearance = appearance
        self.seedPrompt = seedPrompt
        self.defaultWorldGenre = defaultWorldGenre
        self.embedded = embedded
        source = StoryVisualLibrarySource(profile: protagonistProfile)
    }

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var autoPortraitCoordinator = StoryCharacterAutoPortraitCoordinator.shared
    @State private var worldProfile: StoryWorldVisualProfile = StoryWorldVisualProfile()
    @State private var sheets: [StoryPortraitTarget] = []
    @State private var destination: StoryVisualDestination?
    @State private var reloadToken = 0
    @State private var portraitErrorMessage: String?
    private var effectiveWorldGenre: StoryWorldGenre {
        StoryWorldVisualStore.effectiveGenre(sessionGenre: defaultWorldGenre, profile: worldProfile)
    }

    var body: some View {
        Group {
            if embedded {
                visualManagerContent
            } else {
                NavigationStack {
                    ScrollView {
                        visualManagerContent
                            .padding(.horizontal, LibraryAppearance.horizontalInset)
                            .padding(.top, 12)
                            .padding(.bottom, 28)
                    }
                    .background(appearance.page.ignoresSafeArea())
                    .foregroundStyle(appearance.foreground)
                    .tint(appearance.accent)
                    .storyKeyboardDismissible()
                    .toolbarBackground(appearance.page, for: .navigationBar)
                    .toolbarBackground(.visible, for: .navigationBar)
                    .navigationTitle("形象与定妆")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarTrailing) {
                            Button("完成") { dismiss() }
                                .font(AppVisualStyle.actionFont)
                                .foregroundStyle(appearance.accent)
                                .accessibilityIdentifier("story.visuals.close")
                        }
                    }
                }
            }
        }
        .task(id: reloadToken) {
            let loaded = await source.load(sessionID: sessionID,
                name: autoPortraitCoordinator.primaryName(sessionID: sessionID) ?? protagonistName ?? "",
                activeProfile: autoPortraitCoordinator.profile(sessionID: sessionID))
            guard !Task.isCancelled else { return }
            worldProfile = loaded.0
            sheets = loaded.1
        }
        .onChange(of: autoPortraitCoordinator.lastUpdatedToken) { _ in reload() }
        .sheet(item: $destination, onDismiss: reload) { route in
            switch route.screen {
            case .create, .edit:
                StoryCharacterVisualEditorSheet(initial: route.target.sheet, appearance: appearance) { saved in
                    try await savePerson(saved, replacing: route.screen == .edit ? route.target.sheet : nil)
                }
            case .studio:
                StoryPortraitStudioSheet(sessionID: sessionID, sheet: route.target.sheet, protagonistName: protagonistName ?? "",
                                         profile: route.target.sheet.isProtagonist ? source.profile : nil,
                                         worldGenre: effectiveWorldGenre, appearance: appearance)
            }
        }
        .accessibilityIdentifier("story.visuals.sheet")
    }

    private var visualManagerContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !embedded {
                StoryPortraitAutoToggle()
                    .padding(14)
                    .background(appearance.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            worldAnchorCard

            if let activeName = autoPortraitCoordinator.activeCharacterName,
               autoPortraitCoordinator.activeSessionID == sessionID {
                HStack(spacing: 8) {
                    ProgressView()
                        .tint(appearance.accent)
                        .scaleEffect(0.75)
                    Text("正在自动绘制「\(activeName)」定妆照…")
                        .font(.caption)
                        .foregroundStyle(appearance.accent)
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(appearance.accentSoft.opacity(0.82), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else if let autoFailure = autoPortraitCoordinator.failureMessageBySession[sessionID] {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(appearance.sealAccent)
                        .padding(.top, 1)
                        .accessibilityHidden(true)
                    Text(autoFailure)
                        .font(.caption)
                        .foregroundStyle(appearance.sealAccent)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if let retry = autoPortraitCoordinator.retryBySession[sessionID] {
                        Button {
                            StoryHaptics.selection()
                            autoPortraitCoordinator.retryFailedPortraits(sessionID: sessionID, retry: retry)
                        } label: {
                            Label("重试定妆照", systemImage: "arrow.clockwise")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(appearance.accent)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 5)
                                .background(appearance.accentSoft, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("story.visuals.retryAutoPortrait")
                    }
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(appearance.sealSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            if let portraitErrorMessage {
                Text(portraitErrorMessage)
                    .font(.caption)
                    .foregroundStyle(appearance.sealAccent)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(appearance.sealSoft, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            StoryFittingRow(spacing: 10) {
                Button {
                    newPerson(StoryCharacterVisualSheet(name: "", appearanceTokens: seedPrompt ?? ""))
                } label: {
                    Label("新增角色形象", systemImage: "person.badge.plus")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(appearance.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .frame(minHeight: 44)
                .accessibilityIdentifier("story.visuals.add")

                if let protagonistName, !protagonistName.isEmpty,
                   (autoPortraitCoordinator.profile(sessionID: sessionID) ?? source.profile)?.cast?.activePersona?.usesCharacterProfile != false,
                   !sheets.contains(where: { $0.sheet.isProtagonist }) {
                    Button {
                        newPerson(StoryCharacterVisualSheet(
                            id: sessionID,
                            name: protagonistName,
                            isProtagonist: true,
                            appearanceTokens: seedPrompt ?? ""
                        ))
                    } label: {
                        Label("登记主角「\(protagonistName)」", systemImage: "sparkles")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.accent)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(appearance.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            if sheets.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: StorySafeSymbol.resolved("person.2.crop.square.stack", fallback: "person.2"))
                        .font(.title2)
                        .foregroundStyle(appearance.secondary.opacity(0.7))
                    Text("暂未登记角色视觉形象")
                        .font(.subheadline.weight(.semibold))
                    Text("从主角或配角开始，记下长相，再为这个人选一张定妆照。")
                        .font(.caption)
                        .foregroundStyle(appearance.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(28)
                .frame(maxWidth: .infinity)
                .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(sheets) { target in
                        StoryVisualLibraryRow(
                            target: target, sessionID: sessionID, appearance: appearance,
                            open: { destination = StoryVisualDestination(screen: $0, target: target) },
                            setLocked: { setLocked($0, for: target) },
                            onDelete: reload
                        )
                    }
                }
            }
        }
    }

    private func newPerson(_ person: StoryCharacterVisualSheet) {
        destination = StoryVisualDestination(screen: .create, target: StoryPortraitTarget(person))
    }

    private func setLocked(_ locked: Bool, for target: StoryPortraitTarget) {
        Task { @MainActor in
            var updated = target.sheet
            updated.locked = locked
            do {
                try await savePerson(updated, replacing: target.sheet)
                reload()
            } catch {
                portraitErrorMessage = StoryPortraitWork.message(error)
            }
        }
    }

    private func savePerson(_ person: StoryCharacterVisualSheet, replacing old: StoryCharacterVisualSheet?) async throws {
        _ = try await StoryPortraitWork.saveEdit(person, replacing: old, sessionID: sessionID)
        portraitErrorMessage = nil
    }

    private var worldAnchorCard: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(isOn: Binding(
                    get: { worldProfile.enabled },
                    set: { next in
                        worldProfile.enabled = next
                        StoryWorldVisualStore.save(worldProfile, sessionID: sessionID)
                    }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("自动绑定世界观人物与环境特征")
                            .font(.caption.weight(.medium))
                        Text("让人物服饰和场景建筑沿用本局的时代与地域风格。")
                            .font(.caption2)
                            .foregroundStyle(appearance.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .tint(appearance.accent)
                .accessibilityIdentifier("story.visuals.worldAnchorToggle")

                if worldProfile.enabled {
                    HStack(spacing: 8) {
                        Text("世界观题材")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(appearance.secondary)
                        Spacer()
                        Picker("世界观题材", selection: Binding<String>(
                            get: { worldProfile.genreOverride?.rawValue ?? "__auto__" },
                            set: { value in
                                worldProfile.genreOverride = (value == "__auto__") ? nil : StoryWorldGenre(rawValue: value)
                                StoryWorldVisualStore.save(worldProfile, sessionID: sessionID)
                            }
                        )) {
                            Text("自动识别（\(defaultWorldGenre.rawValue)）").tag("__auto__")
                            ForEach(StoryWorldGenre.allCases, id: \.rawValue) { genre in
                                Text(genre.rawValue).tag(genre.rawValue)
                            }
                        }
                        .pickerStyle(.menu)
                        .tint(appearance.accent)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("补充本局世界观视觉词（可选，如朝代、地域、宗门建筑风格）")
                            .font(.caption2)
                            .foregroundStyle(appearance.secondary)
                        TextField("", text: Binding(
                            get: { worldProfile.customWorldTokens },
                            set: { next in
                                worldProfile.customWorldTokens = next
                                StoryWorldVisualStore.save(worldProfile, sessionID: sessionID)
                            }
                        ))
                        .font(.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .accessibilityIdentifier("story.visuals.worldCustomTokens")
                    }
                }
            }
            .padding(.top, 10)
        } label: {
            StoryToolHeading(appearance: appearance, icon: "globe.asia.australia",
                             title: "世界观与画面", detail: worldProfile.enabled ? effectiveWorldGenre.rawValue : "不附加题材描述")
        }
        .accessibilityIdentifier("story.visuals.world")
        .padding(14)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(worldProfile.enabled ? appearance.accent.opacity(0.4) : appearance.edge.opacity(0.65), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    private func reload() { reloadToken &+= 1 }
}

@MainActor
private struct StoryVisualLibraryRow: View {
    let target: StoryPortraitTarget
    let sessionID: UUID
    let appearance: LibraryAppearance
    let open: (StoryVisualDestination.Screen) -> Void
    let setLocked: (Bool) -> Void
    let onDelete: () -> Void
    @State private var deleting = false

    private var sheet: StoryCharacterVisualSheet { target.sheet }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            details
            HStack(spacing: 6) {
                strategyBadge(sheet.allowSceneOutfitOverride ? "换装随剧情" : "服饰固定")
                strategyBadge("武器：\(sheet.weaponCarryMode.displayTitle)")
            }
            if !sheet.lastChangeNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                detailLine("近期演变", sheet.lastChangeNote)
            }
            StoryPortraitStatusLine(sessionID: sessionID, sheet: sheet, appearance: appearance)
            actions
        }
        .disabled(deleting)
        .padding(14)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(sheet.locked ? appearance.accent.opacity(0.45) : appearance.edge.opacity(0.65), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                StoryArchiveField(title: "角色名", text: sheet.name)
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 4)
                Toggle("启用该角色形象管理", isOn: Binding(get: { target.sheet.locked }, set: { setLocked($0) }))
                    .labelsHidden()
                    .tint(appearance.accent)
            }
            HStack(spacing: 8) {
                if sheet.isProtagonist {
                    Text("主角")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(appearance.accentSoft, in: Capsule())
                }
                strategyBadge("好感：\(sheet.favorabilityTier.displayTitle)")
            }
            if !sheet.roleTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                detailLine("身份定位", sheet.roleTag)
            }
            if !sheet.aliases.isEmpty {
                detailLine("别名", sheet.aliases.joined(separator: " / "))
            }
        }
    }

    private var details: some View {
        HStack(alignment: .top, spacing: 12) {
            if let path = sheet.portraitDisplayPath,
               !path.isEmpty {
                let thumbPixels = Int(68 * UIScreen.main.scale)
                VStack(spacing: 4) {
                    StoryCachedLocalImageView(
                        path: path,
                        maxPixelSize: thumbPixels,
                        alignment: .center
                    ) {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(appearance.subtleSurface)
                            .overlay {
                                Image(systemName: "photo")
                                    .font(.caption)
                                    .foregroundStyle(appearance.secondary.opacity(0.6))
                            }
                    }
                    .frame(width: 68, height: 68)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(appearance.edge.opacity(0.65), lineWidth: 0.75)
                    }
                    Text("定妆照")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                let identity = sheet.dossier.identityDescription
                let appearanceText = sheet.dossier.appearanceDescription
                if !identity.isEmpty {
                    detailLine("身份", identity)
                }
                if !appearanceText.isEmpty {
                    detailLine("外貌", appearanceText)
                }
                if !sheet.appearanceTokens.isEmpty {
                    detailLine("辨识核", sheet.appearanceTokens)
                }
                if !sheet.outfitTokens.isEmpty {
                    detailLine("常驻服饰", sheet.outfitTokens)
                }
                if !sheet.weaponAndPropsTokens.isEmpty {
                    detailLine("常用武器", sheet.weaponAndPropsTokens)
                }
                if !sheet.favorabilityImpression.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    detailLine("好感印象", sheet.favorabilityImpression)
                }
                if !sheet.favorabilityReason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    detailLine("演变缘由", sheet.favorabilityReason)
                }
                if !sheet.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    detailLine("人物备注", sheet.notes)
                }
            }
        }
    }

    private var actions: some View {
        HStack(spacing: 12) {
            Button {
                open(.studio)
            } label: {
                Label("定妆室", systemImage: "person.crop.rectangle")
                .font(.caption.weight(.semibold))
                .foregroundStyle(appearance.accent)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(appearance.accentSoft, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("story.visuals.studio.\(sheet.id.uuidString)")

            Button("编辑") {
                open(.edit)
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(appearance.accent)
            .buttonStyle(.plain)

            Button("删除") {
                deleting = true
                Task { @MainActor in
                    await StoryVisualLibrarySource.delete(id: target.id, sessionID: sessionID)
                    onDelete()
                }
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(appearance.sealAccent)
            .buttonStyle(.plain)
        }
    }

    private func strategyBadge(_ text: String) -> some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(appearance.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(appearance.subtleSurface, in: Capsule())
    }

    private func detailLine(_ label: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(appearance.secondary)
                .frame(width: 56, alignment: .leading)
            StoryArchiveField(title: label, text: text)
                .font(.caption)
                .foregroundStyle(appearance.foreground)
        }
    }
}

@MainActor
struct StoryCharacterVisualEditorSheet: View {
    private let original: StoryPortraitTarget
    private var initial: StoryCharacterVisualSheet { original.sheet }
    let appearance: LibraryAppearance
    let onSave: @MainActor (StoryCharacterVisualSheet) async throws -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var aliasesText: String
    @State private var isProtagonist: Bool
    @State private var roleTag: String
    @State private var favorabilityTier: StoryFavorabilityTier
    @State private var favorabilityImpression: String
    @State private var favorabilityReason: String
    @State private var notes: String
    @State private var referenceImagePath: String?
    @State private var dossier: StoryPersonDossier
    @State private var saving = false
    @State private var saveError: String?
    @State private var appearanceTokens: String
    @State private var outfitTokens: String
    @State private var weaponTokens: String
    @State private var allowSceneOutfitOverride: Bool
    @State private var weaponCarryMode: StoryCharacterVisualSheet.WeaponCarryMode
    @State private var lastChangeNote: String
    @State private var locked: Bool

    init(
        initial: StoryCharacterVisualSheet,
        appearance: LibraryAppearance,
        onSave: @escaping @MainActor (StoryCharacterVisualSheet) async throws -> Void
    ) {
        original = StoryPortraitTarget(initial)
        self.appearance = appearance
        self.onSave = onSave
        _name = State(initialValue: initial.name)
        _aliasesText = State(initialValue: initial.aliases.joined(separator: ", "))
        _isProtagonist = State(initialValue: initial.isProtagonist)
        _roleTag = State(initialValue: initial.roleTag)
        _favorabilityTier = State(initialValue: initial.favorabilityTier)
        _favorabilityImpression = State(initialValue: initial.favorabilityImpression)
        _favorabilityReason = State(initialValue: initial.favorabilityReason)
        _notes = State(initialValue: initial.notes)
        _referenceImagePath = State(initialValue: initial.portraitDisplayPath)
        _dossier = State(initialValue: initial.dossier)
        _appearanceTokens = State(initialValue: initial.appearanceTokens)
        _outfitTokens = State(initialValue: initial.outfitTokens)
        _weaponTokens = State(initialValue: initial.weaponAndPropsTokens)
        _allowSceneOutfitOverride = State(initialValue: initial.allowSceneOutfitOverride)
        _weaponCarryMode = State(initialValue: initial.weaponCarryMode)
        _lastChangeNote = State(initialValue: initial.lastChangeNote)
        _locked = State(initialValue: initial.locked)
    }
    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    editorField("角色名", text: $name, multiline: false)
                    editorField("别名 / 英文名（逗号分隔，用于匹配 [img: ...]）", text: $aliasesText, multiline: false)
                    editorField("身份定位 / 角色标签（如：同门师姐、宿敌、神秘掌柜）", text: $roleTag, multiline: false)
                    Toggle("标记为主角", isOn: $isProtagonist).tint(appearance.accent)
                    Toggle("启用该角色形象管理", isOn: $locked).tint(appearance.accent)
                    StoryPersonDossierEditor(dossier: $dossier, appearance: appearance)
                    if let saveError {
                        Text(saveError).font(.callout).foregroundStyle(appearance.sealAccent)
                    }

                    HStack(spacing: 8) {
                        Text("当前好感度层级")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.secondary)
                        Spacer()
                        Picker("好感度层级", selection: $favorabilityTier) {
                            ForEach(StoryFavorabilityTier.allCases, id: \.self) { tier in
                                Text("\(tier.displayTitle)（\(tier.promptDescription)）").tag(tier)
                            }
                        }
                        .pickerStyle(.menu)
                        .tint(appearance.accent)
                    }
                    editorField("对主角的主观好感印象", text: $favorabilityImpression, multiline: true)
                    editorField("好感度变化缘由", text: $favorabilityReason, multiline: true)
                    editorField("人物补充备注与性格记忆", text: $notes, multiline: true)

                    if let path = referenceImagePath, !path.isEmpty {
                        let thumbPixels = Int(48 * UIScreen.main.scale)
                        HStack(spacing: 10) {
                            StoryCachedLocalImageView(
                                path: path,
                                maxPixelSize: thumbPixels,
                                alignment: .center
                            ) {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(appearance.subtleSurface)
                                    .overlay {
                                        Image(systemName: "photo")
                                            .font(.caption2)
                                            .foregroundStyle(appearance.secondary.opacity(0.6))
                                    }
                            }
                            .frame(width: 48, height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text("已绑定定妆参考照")
                                    .font(.caption.weight(.semibold))
                                Text(initial.portraitLocked ? "照片已锁定，可在定妆室解锁" : "停用后可在定妆室恢复")
                                    .font(.caption2)
                                    .foregroundStyle(appearance.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button("停用定妆照") {
                                referenceImagePath = nil
                            }
                            .disabled(initial.portraitLocked)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(appearance.sealAccent)
                            .buttonStyle(.plain)
                        }
                        .padding(10)
                        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    editorField("补充外貌特征与辨识标记", text: $appearanceTokens, multiline: true)
                    editorField("当前常驻服饰与配色", text: $outfitTokens, multiline: true)
                    Toggle(isOn: $allowSceneOutfitOverride) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("剧情换装/战损时自动让位（推荐）")
                                .font(.caption.weight(.medium))
                            Text("当画面描述已写换穿夜行衣、礼服、战损或乔装时，保留辨识核但不再硬塞旧常驻服饰。")
                                .font(.caption2)
                                .foregroundStyle(appearance.secondary)
                        }
                    }
                    .tint(appearance.accent)
                    editorField("当前常用武器、法宝与随身配饰", text: $weaponTokens, multiline: true)
                    HStack(spacing: 8) {
                        Text("武器/配饰携带策略")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.secondary)
                        Spacer()
                        Picker("武器携带策略", selection: $weaponCarryMode) {
                            ForEach(StoryCharacterVisualSheet.WeaponCarryMode.allCases, id: \.self) { mode in
                                Text(mode.displayTitle).tag(mode)
                            }
                        }
                        .pickerStyle(.menu)
                        .tint(appearance.accent)
                    }
                    editorField("近期剧情外观演变备注（可选，阶段摘要也会自动记录）", text: $lastChangeNote, multiline: false)
                }
                .padding(.horizontal, LibraryAppearance.horizontalInset)
                .padding(.top, 14)
                .padding(.bottom, 28)
            }
            .background(appearance.page.ignoresSafeArea())
            .foregroundStyle(appearance.foreground)
            .storyKeyboardDismissible()
            .navigationTitle(initial.name.isEmpty ? "新增角色形象" : "编辑角色形象")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("取消") { dismiss() }
                        .foregroundStyle(appearance.secondary)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("保存") {
                        let aliases = aliasesText
                            .replacingOccurrences(of: "，", with: ",")
                            .components(separatedBy: ",")
                            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .filter { !$0.isEmpty }
                        // Start with the same full snapshot the user edited. Reconstructing
                        // from visible fields would drop body consent, appearance history and locks.
                        var result = initial
                        result.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                        result.aliases = aliases
                        result.isProtagonist = isProtagonist
                        result.dossier = dossier
                        result.appearanceTokens = appearanceTokens.trimmingCharacters(in: .whitespacesAndNewlines)
                        result.outfitTokens = outfitTokens.trimmingCharacters(in: .whitespacesAndNewlines)
                        result.weaponAndPropsTokens = weaponTokens.trimmingCharacters(in: .whitespacesAndNewlines)
                        result.allowSceneOutfitOverride = allowSceneOutfitOverride
                        result.weaponCarryMode = weaponCarryMode
                        result.lastChangeNote = lastChangeNote.trimmingCharacters(in: .whitespacesAndNewlines)
                        result.locked = locked
                        if referenceImagePath == nil, initial.portraitDisplayPath != nil { result.detachPortrait() }
                        result.roleTag = roleTag.trimmingCharacters(in: .whitespacesAndNewlines)
                        result.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
                        result.favorabilityTier = favorabilityTier
                        result.favorabilityImpression = favorabilityImpression.trimmingCharacters(in: .whitespacesAndNewlines)
                        result.favorabilityReason = favorabilityReason.trimmingCharacters(in: .whitespacesAndNewlines)
                        saving = true
                        Task { @MainActor [result] in
                            defer { saving = false }
                            do { try await onSave(result); dismiss() }
                            catch { saveError = StoryPortraitWork.message(error) }
                        }
                    }
                    .font(AppVisualStyle.actionFont)
                    .foregroundStyle(appearance.accent)
                    .disabled(saving || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func editorField(_ title: String, text: Binding<String>, multiline: Bool) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(appearance.secondary)
            if multiline {
                TextField("", text: text, axis: .vertical)
                    .font(.subheadline)
                    .lineLimit(2...5)
                    .padding(10)
                    .background(appearance.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                TextField("", text: text)
                    .font(.subheadline)
                    .padding(10)
                    .background(appearance.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
    }
}

// MARK: - 3. Quick Action Templates & Favorites Sheet (快捷行动模板与常用指令收藏)

@MainActor
struct StoryActionTemplatesSheet: View {
    let currentDraft: String
    let appearance: LibraryAppearance
    let onInsert: (String, StoryActionTemplate.InsertMode) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var favorites: [StoryActionTemplate] = []
    @State private var insertMode: StoryActionTemplate.InsertMode = .append
    @State private var newFavTitle: String = ""
    @State private var newFavText: String = ""
    @State private var isAddingFavorite = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("插入方式", selection: $insertMode) {
                        Text("追加到草稿末尾").tag(StoryActionTemplate.InsertMode.append)
                        Text("替换当前草稿").tag(StoryActionTemplate.InsertMode.replace)
                    }
                    .pickerStyle(.segmented)

                    if !currentDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button {
                            let trimmed = currentDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                            let autoTitle = String(trimmed.prefix(10))
                            newFavTitle = autoTitle
                            newFavText = trimmed
                            isAddingFavorite = true
                        } label: {
                            Label("将当前输入框内容存为常用收藏", systemImage: StorySafeSymbol.resolved("star.badge.plus", fallback: "star"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(appearance.accent)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(appearance.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("story.templates.saveCurrentDraft")
                    }

                    if isAddingFavorite {
                        addFavoriteCard
                    }

                    favoritesSection

                    ForEach([StoryActionTemplate.Category.action, .pacing, .perspective], id: \.self) { category in
                        let items = StoryActionTemplate.builtInTemplates.filter { $0.category == category }
                        if !items.isEmpty {
                            templateCategorySection(title: category.displayTitle, items: items, deletable: false)
                        }
                    }
                }
                .padding(.horizontal, LibraryAppearance.horizontalInset)
                .padding(.top, 12)
                .padding(.bottom, 28)
            }
            .background(appearance.page.ignoresSafeArea())
            .foregroundStyle(appearance.foreground)
            .tint(appearance.accent)
            .storyKeyboardDismissible()
            .navigationTitle("快捷行动模板与收藏")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        newFavTitle = ""
                        newFavText = ""
                        isAddingFavorite.toggle()
                    } label: {
                        Image(systemName: isAddingFavorite ? "xmark" : "plus")
                            .foregroundStyle(appearance.accent)
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("完成") { dismiss() }
                        .font(AppVisualStyle.actionFont)
                        .foregroundStyle(appearance.accent)
                }
            }
        }
        .onAppear {
            favorites = StoryActionTemplateStore.favorites()
        }
        .accessibilityIdentifier("story.templates.sheet")
    }

    private var addFavoriteCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("新建常用指令收藏")
                .font(.caption.weight(.semibold))
                .foregroundStyle(appearance.accent)
            Text("短标题").font(.caption2).foregroundStyle(appearance.secondary)
            TextField("", text: $newFavTitle)
                .font(.caption)
                .padding(9)
                .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            Text("指令内容").font(.caption2).foregroundStyle(appearance.secondary)
            TextField("", text: $newFavText, axis: .vertical)
                .font(.caption)
                .lineLimit(2...4)
                .padding(9)
                .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            Button("保存收藏") {
                let tpl = StoryActionTemplate(title: newFavTitle, text: newFavText, category: .favorite, isBuiltIn: false)
                favorites = StoryActionTemplateStore.saveFavorite(tpl)
                newFavTitle = ""
                newFavText = ""
                isAddingFavorite = false
                StoryHaptics.success()
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(appearance.accent)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(appearance.accentSoft, in: Capsule())
            .buttonStyle(.plain)
            .disabled(
                newFavTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || newFavText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            )
        }
        .padding(12)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder
    private var favoritesSection: some View {
        if !favorites.isEmpty {
            templateCategorySection(title: "我的常用收藏", items: favorites, deletable: true)
        }
    }

    private func templateCategorySection(title: String, items: [StoryActionTemplate], deletable: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(appearance.secondary)

            ForEach(items) { item in
                HStack(alignment: .top, spacing: 8) {
                    Button {
                        StoryHaptics.selection()
                        onInsert(item.text, insertMode)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(appearance.foreground)
                            Text(item.text)
                                .font(.caption)
                                .foregroundStyle(appearance.secondary)
                                .multilineTextAlignment(.leading)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.plain)

                    if deletable {
                        Button {
                            StoryActionTemplateStore.deleteFavorite(id: item.id)
                            favorites = StoryActionTemplateStore.favorites()
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption)
                                .foregroundStyle(appearance.sealAccent)
                                .padding(6)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(12)
                .background(appearance.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(appearance.edge.opacity(0.65), lineWidth: 0.7)
                        .allowsHitTesting(false)
                }
            }
        }
    }
}

// MARK: - 4. Stage Summary & Continuity Ledger Section (Embedded inside StoryMemoryRepairSheet)

@MainActor
struct StoryContinuityAndSummarySection: View {
    let sessionID: UUID
    let latestStageSummary: String?
    var stageSummaryErrorMessage: String? = nil
    let hasModelConfig: Bool
    let isRunningStageSummary: Bool
    let isOtherBusy: Bool
    let appearance: LibraryAppearance
    let onRunStageSummary: () -> Void

    @ObservedObject private var auxiliaryNoticeCenter = StoryAuxiliaryModelNoticeCenter.shared
    @AppStorage(StoryRecurringAnalysisSettings.enabledKey) private var autoSummaryEnabled = false
    @AppStorage(StoryRecurringAnalysisSettings.intervalKey) private var autoSummaryInterval = StoryRecurringAnalysisSettings.defaultInterval
    @State private var ledgerRevision = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            stageSummaryCard
            StoryContinuityLedgerSection(sessionID: sessionID, appearance: appearance, revision: ledgerRevision)
                .id(sessionID)
        }
        .onChange(of: isRunningStageSummary) { running in
            if !running { ledgerRevision &+= 1 }
        }
        .onChange(of: latestStageSummary) { _ in ledgerRevision &+= 1 }
    }

    private var stageSummaryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("自动阶段摘要", systemImage: StorySafeSymbol.resolved("doc.text.magnifyingglass", fallback: "magnifyingglass"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                Spacer()
                Button {
                    onRunStageSummary()
                } label: {
                    HStack(spacing: 4) {
                        if isRunningStageSummary {
                            ProgressView().tint(appearance.accent).scaleEffect(0.75)
                        } else {
                            Image(systemName: "sparkles")
                        }
                        Text(isRunningStageSummary ? "整理中…" : "立即整理摘要")
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(appearance.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(appearance.accentSoft, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(!hasModelConfig || isRunningStageSummary || isOtherBusy)
                .accessibilityIdentifier("story.memory.runStageSummary")
            }

            let auxiliaryStageFailure = auxiliaryNoticeCenter.queuedFailures(for: sessionID)
                .last(where: { $0.kind == .stageSummary })
            let auxiliaryStageError: String? = auxiliaryStageFailure.map { failure in
                let suffix = failure.modelName.map { "（\($0)）" } ?? ""
                return "摘要模型\(suffix)后台整理失败：\(failure.message)"
            }
            if let summaryError = stageSummaryErrorMessage ?? auxiliaryStageError {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(appearance.sealAccent)
                        .padding(.top, 1)
                        .accessibilityHidden(true)
                    StoryArchiveField(title: "摘要失败详情", text: summaryError)
                        .font(.caption2)
                        .foregroundStyle(appearance.sealAccent)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Button {
                        StoryHaptics.selection()
                        if let failure = auxiliaryStageFailure {
                            StoryAuxiliaryModelNoticeCenter.shared.dismissFailure(id: failure.id, sessionID: sessionID)
                        }
                        onRunStageSummary()
                    } label: {
                        Label("重试摘要", systemImage: "arrow.clockwise")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(appearance.accent)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(appearance.accentSoft, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(!hasModelConfig || isRunningStageSummary || isOtherBusy)
                    .accessibilityIdentifier("story.memory.retryStageSummary")
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(appearance.sealSoft.opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            Toggle(isOn: $autoSummaryEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("自动定期阶段摘要与认知提炼")
                        .font(.caption.weight(.medium))
                    Text("每 \(StoryRecurringAnalysisSettings.normalizedInterval(autoSummaryInterval)) 幕自动总结剧情并同步防吃书账本（优先使用摘要模型档）")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                }
            }
            .tint(appearance.accent)

            if autoSummaryEnabled {
                HStack(spacing: 8) {
                    Text("触发间隔")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                    ForEach(StoryRecurringAnalysisSettings.intervalOptions, id: \.self) { opt in
                        let selected = StoryRecurringAnalysisSettings.normalizedInterval(autoSummaryInterval) == opt
                        Button("每 \(opt) 幕") {
                            autoSummaryInterval = opt
                            StoryHaptics.selection()
                        }
                        .font(.caption2.weight(selected ? .semibold : .medium))
                        .foregroundStyle(selected ? appearance.accent : appearance.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(selected ? appearance.accentSoft : appearance.subtleSurface, in: Capsule())
                        .buttonStyle(.plain)
                    }
                }
            }

            if let latestStageSummary, latestStageSummary.contains(where: { !$0.isWhitespace }) {
                StoryArchiveField(title: "阶段摘要", text: latestStageSummary)
                    .font(.caption)
                    .foregroundStyle(appearance.foreground.opacity(0.9))
                    .lineSpacing(4)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(appearance.subtleSurface.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                Text("本局暂无阶段摘要。可点击右上角「立即整理摘要」或开启自动定期整理。")
                    .font(.caption2)
                    .foregroundStyle(appearance.secondary)
            }
        }
        .padding(14)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }
}

/// Decoding the saved anchor history and facts can dominate an initial settings
/// visit. Keep those reads and the ledger's full-history writes off the UI actor.
private struct StoryContinuityArchive: Sendable {
    let facts: [StoryContinuityFact]
    let anchor: StoryStateAnchor
    let contradictions: [StoryContinuityContradiction]

    static func read(sessionID: UUID) async -> Self {
        Self(facts: StoryContinuityLedgerStore.load(sessionID: sessionID),
             anchor: StoryContinuityLedgerStore.loadStateAnchor(sessionID: sessionID),
             contradictions: StoryContinuityLedgerStore.lastContradictions(sessionID: sessionID))
    }

    enum Change: Sendable {
        case save(StoryContinuityFact)
        case remove(UUID)

        func apply(to sessionID: UUID) async {
            switch self {
            case .save(let fact): _ = StoryContinuityLedgerStore.upsert(fact, sessionID: sessionID)
            case .remove(let id): StoryContinuityLedgerStore.delete(id: id, sessionID: sessionID)
            }
        }
    }
}

@MainActor
private struct StoryContinuityLedgerSection: View {
    let sessionID: UUID
    let appearance: LibraryAppearance
    let revision: Int

    @State private var request = UUID()
    @State private var loaded = false
    @State private var reading = false
    @State private var writing = false
    @State private var facts: [StoryContinuityFact] = []
    @State private var stateAnchor: StoryStateAnchor = StoryStateAnchor()
    @State private var contradictions: [StoryContinuityContradiction] = []
    @State private var isEditingAnchor = false
    @State private var draftCurrentTime: String = ""
    @State private var draftCurrentLocation: String = ""
    @State private var draftNewCharacter: String = ""
    @State private var draftNewItem: String = ""
    @State private var isAddingFact = false
    @State private var newKind: StoryContinuityFact.Kind = .characterBelief
    @State private var newSubject: String = ""
    @State private var newDetail: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if loaded {
                stateAnchorCard
                continuityLedgerCard
            } else {
                ProgressView("正在读取本局记忆…")
            }
        }
        .disabled(reading || writing)
        .onChange(of: revision) { _ in
            if !writing { request = UUID() }
        }
        .task(id: request) {
            let token = request
            reading = true
            let saved = await StoryContinuityArchive.read(sessionID: sessionID)
            guard !Task.isCancelled, request == token, !writing else { return }
            facts = saved.facts
            stateAnchor = saved.anchor
            contradictions = saved.contradictions
            if !isEditingAnchor {
                draftCurrentTime = saved.anchor.currentTime
                draftCurrentLocation = saved.anchor.currentLocation
            }
            loaded = true
            reading = false
        }
    }

    private func changeFact(_ change: StoryContinuityArchive.Change) {
        guard !reading, !writing else { return }
        writing = true
        Task { @MainActor in
            await change.apply(to: sessionID)
            if case .save = change {
                newSubject = ""
                newDetail = ""
                isAddingFact = false
                StoryHaptics.success()
            }
            writing = false
            request = UUID()
        }
    }

    private var stateAnchorCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("当前场景与随身状态锚点（State Anchor）", systemImage: StorySafeSymbol.resolved("location.viewfinder", fallback: "location"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                Spacer()
                Button {
                    if isEditingAnchor {
                        stateAnchor = StoryContinuityLedgerStore.applyManualStateAnchorEdit(
                            sessionID: sessionID,
                            effectiveTurnIndex: stateAnchor.effectiveTurnIndex,
                            currentTime: draftCurrentTime.trimmingCharacters(in: .whitespacesAndNewlines),
                            currentLocation: draftCurrentLocation.trimmingCharacters(in: .whitespacesAndNewlines)
                        )
                        StoryHaptics.success()
                    } else {
                        draftCurrentTime = stateAnchor.currentTime
                        draftCurrentLocation = stateAnchor.currentLocation
                    }
                    isEditingAnchor.toggle()
                } label: {
                    Text(isEditingAnchor ? "保存时间/地点" : "编辑时间/地点")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                }
                .buttonStyle(.plain)
            }

            if isEditingAnchor {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Text("当前时间")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(appearance.secondary)
                            .frame(width: 56, alignment: .leading)
                        TextField("如：子时、第三日清晨", text: $draftCurrentTime)
                            .font(.caption)
                            .padding(7)
                            .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .onSubmit {
                                stateAnchor = StoryContinuityLedgerStore.applyManualStateAnchorEdit(
                                    sessionID: sessionID,
                                    effectiveTurnIndex: stateAnchor.effectiveTurnIndex,
                                    currentTime: draftCurrentTime.trimmingCharacters(in: .whitespacesAndNewlines)
                                )
                            }
                    }
                    HStack(spacing: 8) {
                        Text("当前地点")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(appearance.secondary)
                            .frame(width: 56, alignment: .leading)
                        TextField("如：青云门后山竹林", text: $draftCurrentLocation)
                            .font(.caption)
                            .padding(7)
                            .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .onSubmit {
                                stateAnchor = StoryContinuityLedgerStore.applyManualStateAnchorEdit(
                                    sessionID: sessionID,
                                    effectiveTurnIndex: stateAnchor.effectiveTurnIndex,
                                    currentLocation: draftCurrentLocation.trimmingCharacters(in: .whitespacesAndNewlines)
                                )
                            }
                    }
                }
            } else {
                HStack(spacing: 12) {
                    Label(stateAnchor.currentTime.isEmpty ? "时间未定" : stateAnchor.currentTime, systemImage: "clock")
                        .font(.caption)
                        .foregroundStyle(stateAnchor.currentTime.isEmpty ? appearance.secondary : appearance.foreground)
                    Label(stateAnchor.currentLocation.isEmpty ? "地点未定" : stateAnchor.currentLocation, systemImage: "mappin.and.ellipse")
                        .font(.caption)
                        .foregroundStyle(stateAnchor.currentLocation.isEmpty ? appearance.secondary : appearance.foreground)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("在场人物")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.secondary)
                if stateAnchor.presentCharacters.isEmpty {
                    Text("暂无记录在场人物")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 6) {
                            ForEach(stateAnchor.presentCharacters, id: \.self) { character in
                                HStack(spacing: 4) {
                                    Text(character)
                                        .font(.caption2.weight(.medium))
                                    Button {
                                        let updated = stateAnchor.presentCharacters.filter { $0 != character }
                                        stateAnchor = StoryContinuityLedgerStore.applyManualStateAnchorEdit(
                                            sessionID: sessionID,
                                            effectiveTurnIndex: stateAnchor.effectiveTurnIndex,
                                            presentCharacters: updated
                                        )
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.caption2)
                                            .foregroundStyle(appearance.secondary)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(appearance.subtleSurface, in: Capsule())
                            }
                        }
                    }
                }
                HStack(spacing: 6) {
                    TextField("添加在场人物…", text: $draftNewCharacter)
                        .font(.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    Button("添加") {
                        let trimmed = draftNewCharacter.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        var updated = stateAnchor.presentCharacters
                        if !updated.contains(trimmed) {
                            updated.append(trimmed)
                        }
                        stateAnchor = StoryContinuityLedgerStore.applyManualStateAnchorEdit(
                            sessionID: sessionID,
                            effectiveTurnIndex: stateAnchor.effectiveTurnIndex,
                            presentCharacters: updated
                        )
                        draftNewCharacter = ""
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .buttonStyle(.plain)
                    .disabled(draftNewCharacter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("随身关键物品（点击一键移除已消耗/丢失物品）")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.secondary)
                if stateAnchor.keyItems.isEmpty {
                    Text("暂无随身关键物品")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 6) {
                            ForEach(stateAnchor.keyItems, id: \.self) { item in
                                HStack(spacing: 4) {
                                    Text(item)
                                        .font(.caption2.weight(.medium))
                                    Button {
                                        let updated = stateAnchor.keyItems.filter { $0 != item }
                                        stateAnchor = StoryContinuityLedgerStore.applyManualStateAnchorEdit(
                                            sessionID: sessionID,
                                            effectiveTurnIndex: stateAnchor.effectiveTurnIndex,
                                            keyItems: updated
                                        )
                                    } label: {
                                        Image(systemName: "xmark.circle.fill")
                                            .font(.caption2)
                                            .foregroundStyle(appearance.sealAccent)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(appearance.accentSoft, in: Capsule())
                            }
                        }
                    }
                }
                HStack(spacing: 6) {
                    TextField("添加随身关键物品…", text: $draftNewItem)
                        .font(.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    Button("添加") {
                        let trimmed = draftNewItem.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        var updated = stateAnchor.keyItems
                        if !updated.contains(trimmed) {
                            updated.append(trimmed)
                        }
                        stateAnchor = StoryContinuityLedgerStore.applyManualStateAnchorEdit(
                            sessionID: sessionID,
                            effectiveTurnIndex: stateAnchor.effectiveTurnIndex,
                            keyItems: updated
                        )
                        draftNewItem = ""
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .buttonStyle(.plain)
                    .disabled(draftNewItem.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            if !contradictions.isEmpty {
                StoryContinuityConflicts(items: contradictions, appearance: appearance)
                    .padding(.top, 4)
            }
        }
        .padding(14)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    private var continuityLedgerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("已确立事实与角色认知（防吃书）", systemImage: "checkmark.shield")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                Spacer()
                Button {
                    isAddingFact.toggle()
                } label: {
                    Label(isAddingFact ? "收起" : "记一条", systemImage: isAddingFact ? "chevron.up" : "plus")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("story.continuity.addToggle")
            }

            Text("续写时将作为高优先级红线注入，防止前期已确立的因果与角色已知/猜到的真相在后文被推翻。")
                .font(.caption2)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if isAddingFact {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("类型", selection: $newKind) {
                        ForEach(StoryContinuityFact.Kind.allCases, id: \.self) { kind in
                            Text(kind.displayTitle).tag(kind)
                        }
                    }
                    .pickerStyle(.menu)

                    Text("对象（角色名或事件）").font(.caption2).foregroundStyle(appearance.secondary)
                    TextField("", text: $newSubject)
                        .font(.caption)
                        .padding(8)
                        .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    Text("已确立事实 / 角色已知或猜到的真相").font(.caption2).foregroundStyle(appearance.secondary)
                    TextField("", text: $newDetail, axis: .vertical)
                        .font(.caption)
                        .lineLimit(2...4)
                        .padding(8)
                        .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                    Button("保存至防吃书红线") {
                        let item = StoryContinuityFact(kind: newKind, subject: newSubject, detail: newDetail, locked: true)
                        changeFact(.save(item))
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(appearance.accentSoft, in: Capsule())
                    .buttonStyle(.plain)
                    .disabled(
                        newSubject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || newDetail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }
                .padding(10)
                .background(appearance.page.opacity(0.6), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if facts.isEmpty {
                Text("暂无手动或自动记录。整理阶段摘要时会自动提炼，也可点击右上角「记一条」手动锁定关键真相。")
                    .font(.caption2)
                    .foregroundStyle(appearance.secondary)
            } else {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(facts) { item in
                        StoryContinuityFactRow(item: item, appearance: appearance) {
                            changeFact(.remove(item.id))
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }
}

@MainActor
private struct StoryContinuityConflicts: View {
    let items: [StoryContinuityContradiction]
    let appearance: LibraryAppearance

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 6) {
            Label("已拦截设定冲突诊断（\(items.count)）", systemImage: StorySafeSymbol.resolved("exclamationmark.shield.fill", fallback: "exclamationmark.triangle.fill"))
                .font(.caption.weight(.semibold))
                .foregroundStyle(appearance.sealAccent)
            // One rejected candidate can appear more than once. Read the index
            // from the same immutable array rather than copying enumerated pairs.
            ForEach(items.indices, id: \.self) { index in
                StoryContinuityConflictRow(item: items[index], appearance: appearance)
            }
        }
    }
}

@MainActor
private struct StoryContinuityConflictRow: View {
    let item: StoryContinuityContradiction
    let appearance: LibraryAppearance

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("[\(item.kind.displayTitle)] · 第\(item.turnIndex)幕")
                .font(.caption2.weight(.semibold))
            StoryArchiveField(title: "冲突对象", text: item.subject)
                .font(.caption.weight(.semibold))
            field("已锁定事实", item.existingFact.detail, color: appearance.secondary)
            field("拦截冲突项", item.rejectedCandidate.detail, color: appearance.sealAccent)
            field("拦截原因", item.reason, color: appearance.sealAccent)
        }
        .foregroundStyle(appearance.foreground)
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.sealSoft.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func field(_ title: String, _ value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption2.weight(.semibold))
            StoryArchiveField(title: title, text: value).font(.caption)
        }
        .foregroundStyle(color)
    }
}

@MainActor
private struct StoryContinuityFactRow: View {
    let item: StoryContinuityFact
    let appearance: LibraryAppearance
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(item.kind.displayTitle)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(appearance.accentSoft, in: Capsule())
                if let sequence = item.turnSequence {
                    Text("第\(sequence)幕")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                }
                Spacer(minLength: 4)
                Button(action: remove) {
                    Image(systemName: "trash")
                        .foregroundStyle(appearance.sealAccent)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("删除这条事实")
                .accessibilityIdentifier("story.continuity.delete.\(item.id.uuidString)")
                .buttonStyle(.plain)
            }
            StoryArchiveField(title: "事实对象", text: item.subject)
                .font(.caption.weight(.semibold))
            StoryArchiveField(title: "已确立事实", text: item.detail)
                .font(.caption)
                .foregroundStyle(appearance.foreground)
        }
        .padding(10)
        .background(appearance.subtleSurface.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

// MARK: - 4. SillyTavern + LittleWhiteBox Generic Preset Scheduled Tasks & <<taskjs>> WebView Host

extension LibraryService {
    func storyPresetVersion(id: String) async throws -> StoryPresetVersion {
        try await store.storyPreset(id: id)
    }

    func storyTavernVariables(sessionID: UUID) async throws -> [String: String] {
        try await exportStoryVariables(sessionID: sessionID).values
    }

    func runStoryPresetScheduledTask(
        sessionID: UUID,
        taskID: String,
        presetID: String? = nil,
        transport: StoryModelTransport? = nil
    ) async throws -> [String: String] {
        try await runStoryPresetScheduledTask(
            sessionID: sessionID,
            taskID: taskID,
            fallbackPresetID: presetID,
            transport: transport
        )
    }
}

@MainActor
private struct StoryHostScopePicker<Option: RawRepresentable & Hashable>: View where Option.RawValue == String {
    let title: String
    let options: [Option]
    let selection: Binding<Option>
    @Environment(\.dynamicTypeSize) private var typeSize

    private var picker: some View {
        Picker(title, selection: selection) {
            ForEach(options, id: \.self) { item in Text(item.rawValue).tag(item) }
        }
    }

    var body: some View {
        if typeSize > .large {
            picker.pickerStyle(.menu).frame(minHeight: 44)
        } else {
            picker.pickerStyle(.segmented)
        }
    }
}

@MainActor
struct StoryPresetScheduledTasksSheet: View {
    enum TaskScopeTab: String, CaseIterable, Identifiable {
        case global = "全局任务"
        case character = "角色任务"
        case preset = "预设任务"

        var id: String { rawValue }
    }

    let sessionID: UUID
    let presetID: String?
    let service: LibraryService?
    let appearance: LibraryAppearance
    var embedded: Bool = false
    var hasActiveSession: Bool = true

    @Environment(\.dismiss) private var dismiss
    @AppStorage(StoryCustomScheduledTaskStore.masterEnabledKey) private var masterTasksEnabled = true
    @State private var selectedScope: TaskScopeTab = .preset
    @State private var hasInitializedScope = false
    @State private var globalTasks: [StoryPresetScheduledTask] = []
    @State private var characterTasks: [StoryPresetScheduledTask] = []
    @State private var version: StoryPresetVersion?
    @State private var variables: [String: String] = [:]
    @State private var isLoading = false
    @State private var runningTaskID: String?
    @State private var savingTaskID: String?
    @State private var statusMessage: String?
    @State private var activeScriptTask: StoryPresetScheduledTask?
    @State private var availableTextProfiles: [StoryModelProfile] = []
    @State private var defaultSummaryModelName: String?
    @State private var isPresentingNewTaskSheet = false
    @State private var newTaskName = ""
    @State private var newTaskInterval = 3
    @State private var newTaskHistoryDepth = 5
    @State private var newTaskPrompt = ""
    @StateObject private var pickerHandoff = StoryDocumentPickerHandoff()

    @AppStorage("story.globalPresetID") private var globalPresetID = ""
    @AppStorage("story.globalPresetDisabled") private var presetDisabled = false
    private var resolvedPresetID: String? {
        StoryPresetSelection.active(sessionPresetID: presetID, globalID: globalPresetID, disabled: presetDisabled)
    }

    private var allEnabledButtonTasks: [StoryPresetScheduledTask] {
        var seen = Set<String>()
        var result: [StoryPresetScheduledTask] = []
        let combined = globalTasks + (hasActiveSession ? characterTasks : []) + (version?.scheduledTasks ?? [])
        for task in combined where task.buttonActivated && task.usesBrowserHost && !task.disabled {
            if seen.insert(task.id).inserted {
                result.append(task)
            }
        }
        return result
    }

    var body: some View {
        Group {
            if embedded {
                AnyView(tasksScrollContent)
            } else {
                NavigationStack {
                    AnyView(tasksScrollContent)
                        .storyKeyboardDismissible()
                        .navigationTitle("预设周期任务与脚本")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("关闭") { dismiss() }
                                    .foregroundStyle(appearance.secondary)
                            }
                            ToolbarItem(placement: .confirmationAction) {
                                Button {
                                    Task { await loadPresetAndVariables() }
                                } label: {
                                    Image(systemName: "arrow.clockwise")
                                }
                                .foregroundStyle(appearance.accent)
                                .disabled(isLoading || runningTaskID != nil)
                            }
                        }
                }
            }
        }
        .task {
            await loadPresetAndVariables()
        }
        .onChange(of: resolvedPresetID) { _ in
            Task { await loadPresetAndVariables() }
        }
        .sheet(item: $activeScriptTask) { scriptTask in
            let hostVersion = version ?? StoryPresetVersion(
                summary: StoryPresetSummary(id: "custom-task", name: scriptTask.name, canSelect: true),
                entries: [],
                issues: [],
                parameters: [:],
                ignoredFields: [],
                regexRules: []
            )
            StoryTaskJSWebViewSheet(
                sessionID: sessionID,
                task: scriptTask,
                version: hostVersion,
                variables: variables,
                service: service,
                appearance: appearance,
                onVersionUpdated: { updated in
                    if version != nil {
                        version = updated
                        if let refreshed = updated.scheduledTasks.first(where: { $0.id == scriptTask.id }) {
                            activeScriptTask = refreshed
                        }
                    }
                },
                onVariablesUpdated: { updatedVars in
                    variables = updatedVars
                }
            )
        }
        .sheet(isPresented: $isPresentingNewTaskSheet) {
            newCustomTaskSheet
        }
        .sheet(item: $pickerHandoff.pickerAttempt) { attempt in
            StoryDocumentFilePicker(
                attempt: attempt,
                coordinator: pickerHandoff.coordinator(for: attempt)
            )
            .onDisappear {
                pickerHandoff.handleSheetDismissed()
            }
        }
    }

    private var tasksScrollContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                headerBanner
                if !allEnabledButtonTasks.isEmpty {
                    quickLaunchButtonsBar(allEnabledButtonTasks)
                }
                StoryHostScopePicker(title: "任务范围", options: TaskScopeTab.allCases, selection: $selectedScope)
                    .accessibilityIdentifier("story.scheduledTasks.scopeSegmented")

                if let statusMessage, !statusMessage.isEmpty {
                    Text(statusMessage)
                        .font(.footnote)
                        .foregroundStyle(appearance.accent)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .yuePaper(appearance, selected: true, radius: 12)
                        .yueRevealTransition()
                }

                switch selectedScope {
                case .global:
                    customTasksActionBar(scope: .global)
                    if globalTasks.isEmpty {
                        emptyCustomTasksCard(scopeTitle: "全局任务")
                    } else {
                        ForEach(globalTasks) { task in
                            taskCard(for: task, in: version, customScope: .global)
                        }
                    }
                case .character:
                    if !hasActiveSession {
                        inactiveCharacterScopeCard
                    } else {
                        customTasksActionBar(scope: .character(sessionID))
                        if characterTasks.isEmpty {
                            emptyCustomTasksCard(scopeTitle: "角色任务")
                        } else {
                            ForEach(characterTasks) { task in
                                taskCard(for: task, in: version, customScope: .character(sessionID))
                            }
                        }
                    }
                case .preset:
                    if isLoading && version == nil {
                        HStack(spacing: 8) {
                            ProgressView().tint(appearance.accent)
                            Text("正在读取当前预设与分支变量…")
                                .font(.caption)
                                .foregroundStyle(appearance.secondary)
                        }
                        .padding(16)
                    } else if let currentVersion = version {
                        if currentVersion.scheduledTasks.isEmpty {
                            emptyTasksCard(presetName: currentVersion.summary.name)
                        } else {
                            ForEach(currentVersion.scheduledTasks) { task in
                                taskCard(for: task, in: currentVersion, customScope: nil)
                            }
                        }
                    } else {
                        noPresetCard
                    }
                }
            }
            .padding(16)
        }
        .background(appearance.page.ignoresSafeArea())
    }

    private var headerBanner: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                YueSeal(systemImage: "clock.arrow.circlepath", appearance: appearance, selected: masterTasksEnabled)
                VStack(alignment: .leading, spacing: 5) {
                    Text(masterTasksEnabled ? "自动任务已开启" : "自动任务已暂停")
                        .font(.headline)
                        .foregroundStyle(appearance.foreground)
                    Text(version.map { "\($0.summary.name) · \($0.scheduledTasks.count) 项预设任务" } ??
                         (isLoading ? "正在读取预设…" : "未选择预设"))
                        .font(.footnote)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Toggle("启用循环任务", isOn: $masterTasksEnabled)
                    .labelsHidden()
                    .tint(appearance.accent)
                    .fixedSize()
                    .accessibilityLabel("启用循环任务")
                    .accessibilityIdentifier("story.presetTasks.masterToggle")
            }
            Text(masterTasksEnabled
                 ? "只有已开启的任务才会按各自条件运行。使用模型的自动任务还需单独授权。"
                 : "已暂停周期任务和预设后台脚本。仍可手动打开任务面板，已安装的扩展按各自开关运行。")
                .font(.footnote)
                .foregroundStyle(appearance.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .yuePaper(appearance, selected: masterTasksEnabled)
    }

    private func quickLaunchButtonsBar(_ buttonTasks: [StoryPresetScheduledTask]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            YueSectionTitle(title: "快捷运行 · \(buttonTasks.count)", detail: "点按后打开面板并执行该脚本。", appearance: appearance)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 138), spacing: 8)], spacing: 8) {
                ForEach(buttonTasks) { task in
                    Button {
                        openScript(task)
                    } label: {
                        Label(task.name, systemImage: "play.circle")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(appearance.accent)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .yuePaper(appearance, selected: true, radius: 13)
                    }
                    .buttonStyle(YuePressStyle())
                    .disabled(!canOpenScript(task))
                }
            }
        }
    }

    private var noPresetCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("未绑定预设", systemImage: "slider.horizontal.3")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(appearance.foreground)
            Text("请先在剧场顶部切换或导入包含周期任务的 SillyTavern / LittleWhiteBox 预设。")
                .font(.caption)
                .foregroundStyle(appearance.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func emptyTasksCard(presetName: String) -> some View {
        StoryWorldEmptyState(motif: .plain, tint: appearance.accent, title: "「\(presetName)」暂无周期任务",
                             subtitle: "可以直接继续故事，或在自定义任务里安排下一次整理。")
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
    private func customTasksActionBar(scope: StoryCustomTaskScope) -> some View {
        StoryFittingRow(spacing: 10) {
            Button {
                newTaskName = ""
                newTaskInterval = 3
                newTaskHistoryDepth = 5
                newTaskPrompt = ""
                isPresentingNewTaskSheet = true
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "plus.circle.fill")
                        .font(.caption.weight(.semibold))
                    Text("新建任务")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(appearance.page)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 46)
                .background(appearance.accent, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            }

            Button {
                pickerHandoff.present(kind: .pluginRuleJSON, allowedExtensions: ["json"]) { _, outcome in
                    handleImportedTaskOutcome(outcome, scope: scope)
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "square.and.arrow.down")
                        .font(.caption.weight(.semibold))
                    Text("导入任务 JSON")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(appearance.accent)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 46)
                .yuePaper(appearance, selected: true, radius: 13)
            }
        }
        .buttonStyle(YuePressStyle())
    }

    private func emptyCustomTasksCard(scopeTitle: String) -> some View {
        StoryWorldEmptyState(motif: .plain, tint: appearance.accent, title: "暂无\(scopeTitle)",
                             subtitle: "从上方新建或导入任务，可手动运行，也可设置消息间隔。")
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var inactiveCharacterScopeCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("未进入故事剧场", systemImage: StorySafeSymbol.resolved("person.crop.circle.badge.exclamationmark", fallback: "person.crop.circle"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(appearance.foreground)
            Text("请在具体故事剧场中运行/绑定当前角色任务")
                .font(.caption)
                .foregroundStyle(appearance.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var newCustomTaskSheet: some View {
        let targetScope: StoryCustomTaskScope = (selectedScope == .character && hasActiveSession)
            ? .character(sessionID)
            : .global
        return NavigationStack {
            Form {
                Section {
                    TextField("任务名称，例如剧情状态总结", text: $newTaskName)
                        .foregroundStyle(appearance.foreground)
                    Stepper(value: $newTaskInterval, in: 0...Int.max) {
                        Text(newTaskInterval == 0 ? "仅手动运行" : "每 \(newTaskInterval) 条角色消息")
                            .foregroundStyle(appearance.foreground)
                    }
                    Stepper(value: $newTaskHistoryDepth, in: 0...Int.max) {
                        Text("历史深度 · \(newTaskHistoryDepth)")
                            .foregroundStyle(appearance.foreground)
                    }
                } header: {
                    Text("任务基础信息").foregroundStyle(appearance.secondary)
                } footer: {
                    Text("纯酒馆的历史深度按消息数计算，故事按幕计算。自动调用模型还需在任务卡中单独开启。")
                }
                .listRowBackground(appearance.surface)
                Section {
                    TextField("输入任务执行提示词（可用 [标签]...[/标签] 提取变量）", text: $newTaskPrompt, axis: .vertical)
                        .foregroundStyle(appearance.foreground)
                        .lineLimit(4...10)
                } header: {
                    Text("任务提示词").foregroundStyle(appearance.secondary)
                }
                .listRowBackground(appearance.surface)
            }
            .scrollContentBackground(.hidden)
            .background(appearance.page.ignoresSafeArea())
            .tint(appearance.accent)
            .storyKeyboardDismissible()
            .navigationTitle(selectedScope == .character ? "新建角色任务" : "新建全局任务")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { isPresentingNewTaskSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("创建") {
                        let trimmedName = newTaskName.trimmingCharacters(in: .whitespacesAndNewlines)
                        let trimmedPrompt = newTaskPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmedName.isEmpty else { return }
                        let scaffold: [StoryPresetTaskMessage] = trimmedPrompt.isEmpty
                            ? []
                            : [StoryPresetTaskMessage(role: "user", text: trimmedPrompt)]
                        let newTask = StoryPresetScheduledTask(
                            id: "custom-\(UUID().uuidString.lowercased())",
                            name: trimmedName,
                            commands: trimmedPrompt,
                            interval: max(0, newTaskInterval),
                            floorType: "all",
                            triggerTiming: "after_ai",
                            disabled: false,
                            buttonActivated: false,
                            autoEnabled: newTaskInterval > 0,
                            extractRegex: StoryPresetScheduledTask.defaultExtractRegex,
                            scaffold: scaffold,
                            historyDepth: max(0, newTaskHistoryDepth)
                        )
                        let updated = StoryCustomScheduledTaskStore.upsert(newTask, scope: targetScope)
                        switch targetScope {
                        case .global:
                            globalTasks = updated
                        case .character:
                            characterTasks = updated
                        }
                        statusMessage = "已创建「\(newTask.name)」。"
                        isPresentingNewTaskSheet = false
                    }
                    .disabled(newTaskName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    private func taskCard(
        for task: StoryPresetScheduledTask,
        in currentVersion: StoryPresetVersion?,
        customScope: StoryCustomTaskScope?
    ) -> some View {
        let schedule = TaskSchedule(task, isPreset: customScope == nil)
        let relatedEntryIndices: [Int] = {
            guard customScope == nil, let currentVersion else { return [] }
            return currentVersion.entries.indices.filter { idx in
                currentVersion.entries[idx].content.contains("\(task.name).")
            }
        }()
        let taskVarKeys = variables.keys.filter { $0.hasPrefix("\(task.name).") }.sorted()
        let isRunning = runningTaskID == task.id
        let assignedProfile = task.assignedProfileID.flatMap { pid in
            availableTextProfiles.first(where: { $0.id == pid })
        }
        let activeModelBadgeText: String = {
            if let assignedProfile {
                return "\(assignedProfile.name) · \(assignedProfile.model)"
            }
            if task.assignedProfileID != nil { return "所选本机模型已不可用" }
            if task.requiresModelBinding { return "还需绑定本机模型" }
            if let defaultSummaryModelName, !defaultSummaryModelName.isEmpty {
                return "默认摘要 · \(defaultSummaryModelName)"
            }
            return "跟随默认摘要模型"
        }()

        return VStack(alignment: .leading, spacing: 12) {
            StoryFittingRow(spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    StoryFittingRow(spacing: 6, stackedSpacing: 4) {
                        Text(task.name)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(appearance.foreground)
                        if task.buttonActivated {
                            Text("按钮脚本")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(appearance.accent)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(appearance.accentSoft, in: Capsule())
                        }
                        if !task.scaffold.isEmpty {
                            Text("提示词 \(task.scaffold.count) 条")
                                .font(.caption2)
                                .foregroundStyle(appearance.secondary)
                        }
                    }
                    Text(schedule.summary)
                        .font(.footnote)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Toggle(
                    "启用任务",
                    isOn: Binding(
                        get: { !task.disabled },
                        set: { enabled in
                            var updated = task
                            updated.disabled = !enabled
                            Task { await saveTask(updated, customScope: customScope) }
                        }
                    )
                )
                .font(.subheadline.weight(.medium))
                .tint(appearance.accent)
                .fixedSize()
                .accessibilityLabel("启用任务 \(task.name)")
                .disabled(savingTaskID != nil || isRunning)
            }

            if task.disabled {
                Label("任务已停用。启用后才能运行。", systemImage: "pause.circle")
                    .font(.footnote).foregroundStyle(appearance.secondary)
            }
            taskTriggerControls(task, schedule: schedule, scope: customScope)

            if task.usesBrowserHost {
                Button {
                    openScript(task)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: StorySafeSymbol.resolved("terminal.fill", fallback: "curlybraces"))
                            .font(.caption.weight(.semibold))
                        Text(task.scaffold.isEmpty ? "打开并运行脚本" : "手动执行脚本")
                            .font(.caption.weight(.semibold))
                        Spacer(minLength: 4)
                        Image(systemName: StorySafeSymbol.resolved("arrow.up.forward.app", fallback: "arrow.up.right.square"))
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(appearance.accent)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(appearance.accentSoft.opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(YuePressStyle())
                .disabled(!canOpenScript(task))
            }

            VStack(alignment: .leading, spacing: 8) {
                StoryFittingRow(spacing: 8) {
                    Text("执行模型")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(appearance.foreground)
                    Menu {
                        Button {
                            var updated = task
                            updated.assignedProfileID = nil
                            updated.automaticModelCallsAllowed = false
                            Task { await saveTask(updated, customScope: customScope) }
                        } label: {
                            HStack {
                                Text(task.requiresModelBinding ? "取消本机模型绑定" : "跟随默认摘要模型")
                                if task.assignedProfileID == nil {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                        if !availableTextProfiles.isEmpty {
                            Divider()
                            ForEach(availableTextProfiles) { profile in
                                Button {
                                    var updated = task
                                    if updated.assignedProfileID != profile.id { updated.automaticModelCallsAllowed = false }
                                    updated.assignedProfileID = profile.id
                                    Task { await saveTask(updated, customScope: customScope) }
                                } label: {
                                    HStack {
                                        Text("\(profile.name) · \(profile.model)")
                                        if task.assignedProfileID == profile.id {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(activeModelBadgeText)
                                .font(.caption.weight(.medium))
                                .fixedSize(horizontal: false, vertical: true)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(appearance.accent)
                        .padding(.horizontal, 9)
                        .frame(minHeight: 44)
                        .background(appearance.accentSoft.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
                if task.requiresModelBinding || (!task.usesBrowserHost && !task.scaffold.isEmpty) {
                    let needsSelection = task.requiresModelBinding || task.assignedProfileID != nil
                    let available = !needsSelection || assignedProfile != nil
                    if !available {
                        Text("请先选择可用的本机模型。原任务的独立接口和密钥不会自动启用。")
                            .font(.footnote).foregroundStyle(appearance.secondary)
                    } else if task.usesBrowserHost {
                        Text("脚本可申请使用「\(activeModelBadgeText)」。通过阅境单独调用模型时，每次都要确认，可能产生额外用量。")
                            .font(.footnote).foregroundStyle(appearance.secondary)
                    } else if schedule.interval != nil {
                        Text("开启后，满足自动触发条件时会请求「\(activeModelBadgeText)」，可能产生额外用量。关闭后仍可手动运行。")
                            .font(.footnote).foregroundStyle(appearance.secondary)
                    }
                    if schedule.canAutoStart || schedule.interval != nil || task.automaticModelCallsAllowed {
                        Toggle(task.usesBrowserHost ? "允许自动触发时申请模型" : "允许此任务自动调用模型", isOn: Binding(
                            get: { task.automaticModelCallsAllowed },
                            set: { enabled in
                                var updated = task
                                updated.automaticModelCallsAllowed = enabled && available
                                Task { await saveTask(updated, customScope: customScope) }
                            }
                        ))
                        .disabled((!available && !task.automaticModelCallsAllowed) || savingTaskID != nil)
                    }
                }
                Stepper(
                    value: Binding(
                        get: { max(0, task.historyDepth ?? 5) },
                        set: { newVal in
                            var updated = task
                            updated.historyDepth = max(0, newVal)
                            Task { await saveTask(updated, customScope: customScope) }
                        }
                    ),
                    in: 0...Int.max
                ) {
                    let depth = task.historyDepth.map { String(max(0, $0)) } ?? (task.usesBrowserHost ? "默认 5" : "全部")
                    Text("历史深度 · \(depth)")
                        .font(.subheadline.monospacedDigit())
                        .foregroundStyle(appearance.foreground)
                }
                if !task.usesBrowserHost {
                    Text("纯酒馆按消息数计算，故事按幕计算。")
                        .font(.footnote).foregroundStyle(appearance.secondary)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("自定义偏好 (<user_preference>)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.foreground)
                        Spacer()
                        Toggle(
                            "启用偏好",
                            isOn: Binding(
                                get: { task.userPrefEnabled },
                                set: { enabled in
                                    var updated = task
                                    updated.userPrefEnabled = enabled
                                    Task { await saveTask(updated, customScope: customScope) }
                                }
                            )
                        )
                        .labelsHidden()
                        .scaleEffect(0.8)
                        .tint(appearance.accent)
                    }
                    TextField(
                        "输入附加偏好要求（保存后自动注入任务上下文）…",
                        text: Binding(
                            get: { task.userPrefText },
                            set: { newText in
                                updateLocalTask(task.id, customScope: customScope) {
                                    $0.userPrefText = newText
                                    if !newText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        $0.userPrefEnabled = true
                                    }
                                }
                            }
                        ),
                        axis: .vertical
                    )
                    .font(.caption)
                    .lineLimit(1...4)
                    .padding(8)
                    .background(appearance.subtleSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .onSubmit {
                        if let latest = latestTask(id: task.id, customScope: customScope) {
                            Task { await saveTask(latest, customScope: customScope) }
                        }
                    }
                    HStack {
                        Spacer()
                        Button("保存偏好文本") {
                            if let latest = latestTask(id: task.id, customScope: customScope) {
                                Task { await saveTask(latest, customScope: customScope) }
                            }
                        }
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                        .buttonStyle(YuePressStyle())
                    }
                }
            }
            .padding(10)
            .background(appearance.subtleSurface.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            if !task.usesBrowserHost && !task.scaffold.isEmpty {
                Button {
                    Task { await runTaskNow(task, presetID: currentVersion?.summary.id, customScope: customScope) }
                } label: {
                    HStack(spacing: 6) {
                        if isRunning {
                            ProgressView().tint(appearance.page)
                        } else {
                            Image(systemName: "play.fill")
                                .font(.caption.weight(.semibold))
                        }
                        Text(isRunning ? "正在运行任务…" : (hasActiveSession ? "立即运行任务" : "请在故事剧场中运行"))
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(appearance.page)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .background(hasActiveSession ? appearance.accent : appearance.secondary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(YuePressStyle())
                .disabled(task.disabled || runningTaskID != nil || savingTaskID != nil || !hasActiveSession ||
                          ((task.requiresModelBinding || task.assignedProfileID != nil) && assignedProfile == nil))
            }

            StoryFittingRow(spacing: 8) {
                Button {
                    exportTaskJSON(task)
                } label: {
                    Label("导出 JSON", systemImage: "square.and.arrow.up")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 44)
                        .background(appearance.accentSoft.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(YuePressStyle())

                if let customScope {
                    Button(role: .destructive) {
                        deleteCustomTask(task, scope: customScope)
                    } label: {
                        Label("删除", systemImage: "trash")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.red)
                            .padding(.horizontal, 10)
                            .frame(minHeight: 44)
                            .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(YuePressStyle())
                }
            }

            if !relatedEntryIndices.isEmpty, let currentVersion {
                VStack(alignment: .leading, spacing: 6) {
                    Text("关联预设条目快捷开关（\(relatedEntryIndices.count)）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                    ForEach(relatedEntryIndices, id: \.self) { entryIdx in
                        let entry = currentVersion.entries[entryIdx]
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.name.isEmpty ? entry.identifier : entry.name)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(appearance.foreground)
                                Text("role: \(entry.role) · depth: \(entry.injectionDepth)")
                                    .font(.caption2)
                                    .foregroundStyle(appearance.secondary)
                            }
                            Spacer(minLength: 4)
                            Toggle(
                                "",
                                isOn: Binding(
                                    get: { entry.enabled },
                                    set: { newEnabled in
                                        Task { await toggleRelatedEntry(at: entryIdx, enabled: newEnabled) }
                                    }
                                )
                            )
                            .labelsHidden()
                            .tint(appearance.accent)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(appearance.subtleSurface.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }

            if !taskVarKeys.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("已提取变量预览（\(taskVarKeys.count)）")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                    ForEach(taskVarKeys, id: \.self) { key in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(key)
                                .font(.caption2.monospaced().weight(.semibold))
                                .foregroundStyle(appearance.accent)
                            Text(variables[key] ?? "")
                                .font(.caption2)
                                .foregroundStyle(appearance.foreground)
                                .lineLimit(4)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(appearance.subtleSurface.opacity(0.55), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
            }
        }
        .padding(14)
        .yuePaper(appearance, selected: isRunning)
    }

    /// Derive labels from the same timing predicates used during generation.
    /// Enabling a temporary copy only identifies a native hook while it is off.
    private struct TaskSchedule {
        let summary: String
        let canAutoStart: Bool
        let canSetInterval: Bool
        let interval: StoryPresetInterval?

        init(_ task: StoryPresetScheduledTask, isPreset: Bool) {
            var enabled = task
            enabled.disabled = false
            enabled.autoEnabled = true
            let native = isPreset && enabled.hasLiteralNativeHook
            let hasRunner = task.usesBrowserHost || !task.scaffold.isEmpty
            let starts = !native && task.startsBrowserWithHost
            canAutoStart = native || starts
            canSetInterval = !native && hasRunner &&
                task.correctingSchedule(every: 1, floor: task.floorType, timing: task.triggerTiming) != nil
            interval = !native && hasRunner ? task.messageInterval : nil

            var timing: [String] = []
            if native {
                timing.append("构建提示词前执行")
            } else if starts {
                if task.helperScriptJSON != nil {
                    timing.append("助手随宿主启动")
                } else if task.presetStart {
                    timing.append("预设脚本随宿主启动")
                } else {
                    timing.append("随宿主启动")
                }
            }
            if let interval { timing.append(interval.label) }
            if timing.isEmpty {
                if !hasRunner { timing.append("没有可执行的脚本或提示词模板") }
                else if task.buttonActivated || task.interval <= 0 { timing.append("仅手动运行") }
                else { timing.append("触发时机与消息类型不匹配，仅可手动运行") }
            }
            summary = timing.joined(separator: " · ")
        }
    }

    @ViewBuilder
    private func taskTriggerControls(_ task: StoryPresetScheduledTask, schedule: TaskSchedule,
                                     scope: StoryCustomTaskScope?) -> some View {
        if schedule.canAutoStart || schedule.interval != nil {
            Toggle("允许自动触发", isOn: Binding(
                get: { task.autoEnabled },
                set: { allowed in
                    var updated = task
                    updated.autoEnabled = allowed
                    Task { await saveTask(updated, customScope: scope) }
                }
            ))
            .font(.subheadline)
            .tint(appearance.accent)
            .disabled(task.disabled || savingTaskID != nil)
            if !task.disabled && (!task.autoEnabled || !masterTasksEnabled) {
                Text(masterTasksEnabled ? "当前只允许手动运行。" : "已暂停所有自动任务。")
                    .font(.footnote).foregroundStyle(appearance.secondary)
            }
        }
        if schedule.canSetInterval {
            Stepper(
                value: Binding(
                    get: { max(0, task.interval) },
                    set: { count in
                        var updated = task
                        updated.interval = max(0, count)
                        Task { await saveTask(updated, customScope: scope) }
                    }
                ), in: 0...Int.max
            ) {
                Text(task.interval > 0 ? "消息间隔 · \(task.interval) 条" : "消息间隔已关闭")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(appearance.foreground)
            }
            .disabled(savingTaskID != nil)
        }
    }

    private func canOpenScript(_ task: StoryPresetScheduledTask) -> Bool {
        guard !task.disabled, task.usesBrowserHost, runningTaskID == nil, savingTaskID == nil else { return false }
        return !task.requiresModelBinding || availableTextProfiles.contains { $0.id == task.assignedProfileID }
    }

    private func openScript(_ task: StoryPresetScheduledTask) {
        guard canOpenScript(task) else { return }
        activeScriptTask = task
    }

    private func latestTask(id: String, customScope: StoryCustomTaskScope?) -> StoryPresetScheduledTask? {
        switch customScope {
        case .global:
            return globalTasks.first(where: { $0.id == id })
        case .character:
            return characterTasks.first(where: { $0.id == id })
        case nil:
            return version?.scheduledTasks.first(where: { $0.id == id })
        }
    }

    private func updateLocalTask(
        _ id: String,
        customScope: StoryCustomTaskScope?,
        mutate: (inout StoryPresetScheduledTask) -> Void
    ) {
        switch customScope {
        case .global:
            guard let idx = globalTasks.firstIndex(where: { $0.id == id }) else { return }
            mutate(&globalTasks[idx])
        case .character:
            guard let idx = characterTasks.firstIndex(where: { $0.id == id }) else { return }
            mutate(&characterTasks[idx])
        case nil:
            guard var current = version,
                  let idx = current.scheduledTasks.firstIndex(where: { $0.id == id }) else { return }
            mutate(&current.scheduledTasks[idx])
            version = current
        }
    }

    private func loadPresetAndVariables() async {
        availableTextProfiles = ((try? StoryModelVault.listProfiles()) ?? []).filter {
            $0.role == .chat || $0.role == .summary
        }
        defaultSummaryModelName = (try? StoryModelVault.loadSummaryConfiguration())?.model
        globalTasks = StoryCustomScheduledTaskStore.load(scope: .global)
        characterTasks = hasActiveSession ? StoryCustomScheduledTaskStore.load(scope: .character(sessionID)) : []
        if let service {
            isLoading = true
            defer { isLoading = false }
            do {
                let requested = resolvedPresetID
                if version?.summary.id != requested { version = nil }
                if let requested {
                    let loaded = try await service.storyPresetVersion(id: requested)
                    guard !Task.isCancelled, requested == resolvedPresetID else { return }
                    version = loaded
                }
                if hasActiveSession {
                    variables = try await service.storyTavernVariables(sessionID: sessionID)
                }
            } catch {
                statusMessage = "读取预设任务失败：\(error.localizedDescription)"
            }
        }
        if !hasInitializedScope {
            hasInitializedScope = true
            selectedScope = (version?.scheduledTasks.isEmpty == false) ? .preset : .global
        }
    }

    private func saveTask(_ updatedTask: StoryPresetScheduledTask, customScope: StoryCustomTaskScope?) async {
        if let customScope {
            let updatedList = StoryCustomScheduledTaskStore.upsert(updatedTask, scope: customScope)
            switch customScope {
            case .global:
                globalTasks = updatedList
            case .character:
                characterTasks = updatedList
            }
            statusMessage = "已保存「\(updatedTask.name)」任务设置。"
            return
        }
        guard let service, var current = version else { return }
        guard let idx = current.scheduledTasks.firstIndex(where: { $0.id == updatedTask.id }) else { return }
        let original = current
        current.scheduledTasks[idx] = updatedTask
        savingTaskID = updatedTask.id
        defer { savingTaskID = nil }
        do {
            let saved = try await service.editStoryPreset(current, replacing: original)
            version = saved
            statusMessage = "已保存「\(updatedTask.name)」任务设置。"
        } catch {
            statusMessage = "保存任务失败：\(error.localizedDescription)"
        }
    }

    private func deleteCustomTask(_ task: StoryPresetScheduledTask, scope: StoryCustomTaskScope) {
        let remaining = StoryCustomScheduledTaskStore.delete(id: task.id, scope: scope)
        switch scope {
        case .global:
            globalTasks = remaining
        case .character:
            characterTasks = remaining
        }
        statusMessage = "已删除「\(task.name)」。"
    }

    private func exportTaskJSON(_ task: StoryPresetScheduledTask) {
        do {
            let data = try StoryCustomScheduledTaskStore.exportTaskJSON(task)
            if let jsonString = String(data: data, encoding: .utf8) {
                UIPasteboard.general.string = jsonString
                statusMessage = "已复制「\(task.name)」的 JSON 到剪贴板。"
            }
        } catch {
            statusMessage = "导出 JSON 失败：\(error.localizedDescription)"
        }
    }

    private func handleImportedTaskOutcome(_ outcome: StoryDocumentFilePicker.Outcome, scope: StoryCustomTaskScope) {
        switch outcome {
        case .selected(let url):
            do {
                let data = try Data(contentsOf: url)
                let imported = try StoryCustomScheduledTaskStore.importTaskJSON(data)
                guard !imported.isEmpty else {
                    statusMessage = "导入文件中未找到有效任务。"
                    return
                }
                var updated: [StoryPresetScheduledTask] = []
                for task in imported {
                    updated = StoryCustomScheduledTaskStore.upsert(task, scope: scope)
                }
                switch scope {
                case .global:
                    globalTasks = updated
                case .character:
                    characterTasks = updated
                }
                statusMessage = "已导入 \(imported.count) 项任务。"
            } catch {
                statusMessage = "导入任务 JSON 失败：\(error.localizedDescription)"
            }
        case .unsupported:
            statusMessage = "请选择 .json 格式的任务文件。"
        case .unavailable:
            statusMessage = "无法读取所选任务文件。"
        case .cancelled:
            break
        }
    }

    private func toggleRelatedEntry(at index: Int, enabled: Bool) async {
        guard let service, var current = version, current.entries.indices.contains(index) else { return }
        let original = current
        let old = current.entries[index]
        current.entries[index].enabled = enabled
        do {
            let saved = try await service.editStoryPreset(current, replacing: original)
            version = saved
            statusMessage = "已\(enabled ? "开启" : "关闭")关联条目「\(old.name.isEmpty ? old.identifier : old.name)」。"
        } catch {
            statusMessage = "更新条目开关失败：\(error.localizedDescription)"
        }
    }

    private func runTaskNow(
        _ task: StoryPresetScheduledTask,
        presetID: String?,
        customScope: StoryCustomTaskScope?
    ) async {
        guard let service, !task.disabled, !task.scaffold.isEmpty, !task.usesBrowserHost,
              runningTaskID == nil, savingTaskID == nil else { return }
        guard hasActiveSession else {
            statusMessage = "请在具体故事剧场中运行/绑定当前角色任务"
            return
        }
        runningTaskID = task.id
        defer { runningTaskID = nil }
        do {
            let extracted: [String: String]
            if customScope != nil {
                extracted = try await service.runStoryCustomScheduledTask(
                    sessionID: sessionID,
                    task: task
                )
            } else {
                extracted = try await service.runStoryPresetScheduledTask(
                    sessionID: sessionID,
                    taskID: task.id,
                    fallbackPresetID: presetID
                )
            }
            variables = try await service.storyTavernVariables(sessionID: sessionID)
            statusMessage = extracted.isEmpty
                ? "已运行「\(task.name)」，本次未提取到新增标签变量。"
                : "已运行「\(task.name)」，更新 \(extracted.count) 项变量：\(extracted.keys.sorted().joined(separator: "、"))"
        } catch {
            statusMessage = "运行「\(task.name)」失败：\(error.localizedDescription)"
        }
    }
}

// MARK: - Unified Extensions & State Hub Sheet

@MainActor
struct StoryExtensionsAndStateHubSheet: View {
    enum Tab: String, CaseIterable, Identifiable {
        case presetTasks = "预设任务"
        case charactersAndState = "人物与随身"
        case importedScripts = "本局运行"

        var id: String { rawValue }
    }

    let sessionID: UUID
    let presetID: String?
    let protagonistName: String?
    let defaultWorldGenre: StoryWorldGenre
    let latestStageSummary: String?
    let hasModelConfig: Bool
    let isRunningStageSummary: Bool
    let isOtherBusy: Bool
    let service: LibraryService?
    let appearance: LibraryAppearance
    let onRunStageSummary: () -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var pluginLogCenter = StoryPluginExecutionLogCenter.shared
    @State private var selectedTab: Tab = .presetTasks
    @State private var importedPlugins: [StoryDeclarativePluginSpec] = []
    @State private var reviewedInstallations: [String: UUID] = [:]
    @State private var pluginMetadataMap: [String: StoryDeclarativePluginSettings.PluginImportMetadata] = [:]
    @State private var pluginChangeError: String?
    @State private var resolvedPresetName: String?
    @State private var isPresentingUniversalHost = false
    @State private var originalPanelPlugin: StoryDeclarativePluginSpec?
    @State private var loadingPlugins = true
    @State private var loadAttempt = UUID()
    @AppStorage("story.globalPresetID") private var globalPresetID = ""
    @AppStorage("story.globalPresetDisabled") private var presetDisabled = false

    private var activePresetID: String? {
        StoryPresetSelection.active(sessionPresetID: presetID, globalID: globalPresetID, disabled: presetDisabled)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                StoryHostScopePicker(title: "扩展与状态分区", options: Tab.allCases, selection: $selectedTab)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(appearance.page)
                    .accessibilityIdentifier("story.extensionsHub.segmented")

                Divider()
                    .overlay(appearance.edge.opacity(0.6))

                Group {
                    switch selectedTab {
                    case .presetTasks:
                        StoryPresetScheduledTasksSheet(
                            sessionID: sessionID,
                            presetID: presetID,
                            service: service,
                            appearance: appearance,
                            embedded: true
                        )
                    case .charactersAndState:
                        ScrollView {
                            VStack(alignment: .leading, spacing: 18) {
                                StoryContinuityAndSummarySection(
                                    sessionID: sessionID,
                                    latestStageSummary: latestStageSummary,
                                    hasModelConfig: hasModelConfig,
                                    isRunningStageSummary: isRunningStageSummary,
                                    isOtherBusy: isOtherBusy,
                                    appearance: appearance,
                                    onRunStageSummary: onRunStageSummary
                                )

                                StoryCharacterVisualManagerSheet(
                                    sessionID: sessionID,
                                    protagonistName: protagonistName,
                                    appearance: appearance,
                                    defaultWorldGenre: defaultWorldGenre,
                                    embedded: true
                                )
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 14)
                        }
                        .background(appearance.page.ignoresSafeArea())
                    case .importedScripts:
                        importedScriptsTabContent
                            .task(id: loadAttempt) { await loadPlugins() }
                            .task(id: activePresetID) {
                                resolvedPresetName = nil
                                if let activePresetID, let service,
                                   let preset = try? await service.store.storyPreset(id: activePresetID),
                                   !Task.isCancelled {
                                    resolvedPresetName = preset.summary.name
                                }
                            }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(appearance.page.ignoresSafeArea())
            .foregroundStyle(appearance.foreground)
            .tint(appearance.accent)
            .storyKeyboardDismissible()
            .navigationTitle("扩展与状态")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                        .font(AppVisualStyle.actionFont)
                        .foregroundStyle(appearance.accent)
                        .accessibilityIdentifier("story.extensionsHub.close")
                }
            }
            .sheet(isPresented: $isPresentingUniversalHost) {
                StoryUniversalExtensionsHostSheet(sessionID: sessionID, service: service, appearance: appearance)
            }
            .sheet(item: $originalPanelPlugin) { plugin in
                StoryInstalledPluginPanel(sessionID: sessionID, plugin: plugin, service: service, appearance: appearance,
                    buttons: pluginMetadataMap[plugin.id]?.scriptButtons ?? [], reviewed: reviewedInstallations[plugin.id])
            }
        }
        .accessibilityIdentifier("story.extensionsHub.sheet")
    }

    private func loadPlugins() async {
        loadingPlugins = true
        let reviews = StoryDeclarativePluginSettings.installationIDs
        let loaded = await Task.detached(priority: .userInitiated) {
            (plugins: StoryDeclarativePluginSettings.loadAll(), meta: StoryDeclarativePluginSettings.loadMetadataMap())
        }.value
        guard !Task.isCancelled else { return }
        loadingPlugins = false
        guard reviews == StoryDeclarativePluginSettings.installationIDs else {
            pluginChangeError = "载入期间扩展发生了变更，请重新读取后核对。"
            importedPlugins = []
            return
        }
        importedPlugins = loaded.plugins
        reviewedInstallations = reviews
        pluginMetadataMap = loaded.meta
        pluginChangeError = nil
    }

    private var importedScriptsTabContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if loadingPlugins {
                    ProgressView("正在读取已安装扩展…")
                        .frame(maxWidth: .infinity, minHeight: 72)
                        .tint(appearance.accent)
                } else {
                    if pluginChangeError == nil || !importedPlugins.isEmpty {
                        StoryWorkshopRunSummary(sessionID: sessionID, presetName: resolvedPresetName,
                                                enabledCount: importedPlugins.filter(\.enabled).count, appearance: appearance)
                        openExtensionsPanel
                    }
                    StoryPluginBridgeControlsCard(appearance: appearance)
                    if let pluginChangeError {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(pluginChangeError, systemImage: "exclamationmark.circle")
                                .font(.subheadline).foregroundStyle(appearance.sealAccent)
                            Button("重新读取扩展") { loadAttempt = UUID() }
                                .frame(minHeight: 44)
                                .buttonStyle(YuePressStyle())
                        }
                        .yueRevealTransition()
                    }
                    if !importedPlugins.isEmpty {
                        YueSectionTitle(title: "已安装的扩展 · \(importedPlugins.count)",
                                        detail: "在酒馆工坊导入扩展。核对来源和联网权限后，打开需要的开关。启用状态适用于所有对话。",
                                        appearance: appearance)
                        ForEach(importedPlugins) { plugin in
                            importedPluginCard(plugin)
                        }
                    } else if pluginChangeError == nil {
                        StoryWorldEmptyState(motif: .plain, tint: appearance.accent, title: "还没有安装扩展",
                                             subtitle: "到酒馆工坊导入扩展，再回到这里核对来源、启用和运行。")
                            .padding(16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .yuePaper(appearance)
                    }
                }
                YueSectionTitle(title: "检查本局运行", detail: "根据最近的执行记录和联网结果核对扩展是否生效。", appearance: appearance)
                StorySharedNetworkReceipt(sessionID: sessionID, appearance: appearance)
                StoryPluginExecutionLogSection(
                    entries: pluginLogCenter.entries,
                    plugins: importedPlugins,
                    sessionID: sessionID,
                    appearance: appearance,
                    onClear: {
                        pluginLogCenter.clear(sessionID: sessionID)
                    }
                )
            }
            .padding(16)
        }
        .background(appearance.page.ignoresSafeArea())
    }

    private var openExtensionsPanel: some View {
        Button { isPresentingUniversalHost = true } label: {
            HStack(spacing: 12) {
                YueSeal(systemImage: StorySafeSymbol.resolved("puzzlepiece.extension.fill", fallback: "square.grid.2x2"),
                        appearance: appearance, selected: true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("打开本局扩展面板")
                        .font(.headline)
                        .foregroundStyle(appearance.foreground)
                    Text("载入已启用的脚本。只有提供操作界面的扩展才会显示在面板中。")
                        .font(.footnote)
                        .foregroundStyle(appearance.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .multilineTextAlignment(.leading)
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.accent)
            }
            .padding(14)
            .yuePaper(appearance, selected: true)
        }
        .buttonStyle(YuePressStyle())
        .accessibilityIdentifier("story.extensionsHub.universalHost")
    }

    private func importedPluginCard(_ plugin: StoryDeclarativePluginSpec) -> some View {
        let hasScript = !(plugin.scriptSource?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let meta = pluginMetadataMap[plugin.id]
        let tier = meta?.compatibilityTier ?? meta.map {
            StoryTavernPluginMapper.compatibilityTier(
                for: plugin,
                unmappedFeatures: $0.unmappedFeatures,
                format: $0.format
            )
        }
        let latestLog = pluginLogCenter.entries.first {
            $0.pluginID == plugin.id && $0.sessionID == sessionID && $0.phase != .importCheck
        }

        return VStack(alignment: .leading, spacing: 10) {
            StoryFittingRow(spacing: 10) {
                Text(plugin.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Toggle(
                    "启用脚本",
                    isOn: Binding(
                        get: { plugin.enabled },
                        set: { enabled in
                            do {
                                importedPlugins = try StoryDeclarativePluginSettings.change(
                                    plugin, enabled: enabled, reviewedInstallation: reviewedInstallations[plugin.id]
                                )
                                reviewedInstallations = StoryDeclarativePluginSettings.installationIDs
                                pluginChangeError = nil
                            } catch {
                                importedPlugins = StoryDeclarativePluginSettings.loadAll()
                                pluginMetadataMap = StoryDeclarativePluginSettings.loadMetadataMap()
                                reviewedInstallations = StoryDeclarativePluginSettings.installationIDs
                                pluginChangeError = "插件已变更或文件不可用，已刷新列表。"
                            }
                        }
                    )
                )
                .labelsHidden()
                .tint(appearance.accent)
                .fixedSize()
                .accessibilityLabel("启用 \(plugin.name)")
            }
            StoryFittingRow(spacing: 6, stackedSpacing: 4) {
                Label(plugin.enabled ? "已启用" : "已停用", systemImage: plugin.enabled ? "checkmark.circle" : "pause.circle")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(plugin.enabled ? appearance.accent : appearance.secondary)
                Text(hasScript ? "扩展脚本" : "工具 \(plugin.tools.count) · 规则 \(plugin.rules.count)")
                    .font(.caption2)
                    .foregroundStyle(appearance.secondary)
                if let tier {
                    StoryPluginCompatibilityBadgePill(tier: tier, appearance: appearance)
                }
            }
            if let latestLog {
                StoryPluginLatestRunReceiptLine(entry: latestLog, appearance: appearance)
            }

            NavigationLink {
                StoryPluginRunDetail(plugin: plugin, sessionID: sessionID, appearance: appearance)
            } label: {
                Label("运行详情与最近回执", systemImage: StorySafeSymbol.resolved("list.bullet.rectangle", fallback: "list.bullet"))
                    .font(.subheadline).frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            .buttonStyle(YuePressStyle())
            if let tier, tier == .partialWithBrowserNetworkHook {
                let bridgeActive = StoryPluginBridgeSettings.isVirtualFetchBridgeActive()
                DisclosureGroup("高级详情") {
                    Text(tier.resolvedDetailNote(virtualBridgeActive: bridgeActive))
                        .font(.caption).foregroundStyle(bridgeActive ? appearance.accent : appearance.sealAccent)
                }
            }

            if hasScript {
                if !StoryTavernLibrary.isLibrary(plugin.id) {
                    StoryPluginSettingsLink(plugin: plugin, reviewed: reviewedInstallations[plugin.id],
                                            sessionID: sessionID, service: service, appearance: appearance)
                }
                Text(StoryDeclarativePluginSettings.scriptNotice)
                    .font(.caption)
                    .foregroundStyle(appearance.secondary)
                Button {
                    originalPanelPlugin = plugin
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: StorySafeSymbol.resolved("terminal.fill", fallback: "curlybraces"))
                            .font(.caption.weight(.semibold))
                        Text("查看原版面板")
                            .font(.subheadline.weight(.semibold))
                        Spacer(minLength: 4)
                        Image(systemName: StorySafeSymbol.resolved("arrow.up.forward.app", fallback: "arrow.up.right.square"))
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(appearance.accent)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 44)
                    .background(appearance.accentSoft.opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(YuePressStyle())
                .disabled(!plugin.enabled)
            }
        }
        .padding(14)
        .yuePaper(appearance, selected: plugin.enabled)
    }
}

// MARK: - <<taskjs>> WebView Host Sheet

/// In a story, display the existing page. Re-evaluating the entry as a loose
/// script loses ES-module dependencies and duplicates startup listeners.
@MainActor
struct StoryInstalledPluginPanel: View {
    let sessionID: UUID?
    let plugin: StoryDeclarativePluginSpec
    let service: LibraryService?
    let appearance: LibraryAppearance
    let buttons: [String]
    var reviewed: UUID? = nil
    @State private var temporarySessionID = UUID()
    private enum Route: Sendable { case unavailable, resident, standalone }
    @State private var route: Route?

    nonisolated private static func resolve(_ plugin: StoryDeclarativePluginSpec, inStory: Bool) async -> Route {
        guard await StoryDeclarativePluginSettings.canOpenInstalledScript(plugin) else { return .unavailable }
        return inStory || StoryPluginBundleStorage.load(forPluginID: plugin.id)?.files.isEmpty == false
            ? .resident : .standalone
    }

    var body: some View {
        if reviewed != StoryDeclarativePluginSettings.installationIDs[plugin.id] || route == .unavailable {
            StoryWorldEmptyState(
                motif: .plain, tint: appearance.accent, title: "当前版本未就绪",
                subtitle: "请先在酒馆工坊核对脚本来源，并启用当前版本。"
            ).padding()
        } else if route == nil {
            ProgressView("正在核对扩展…").task(id: plugin.id) {
                let checked = await Self.resolve(plugin, inStory: sessionID != nil)
                guard !Task.isCancelled else { return }
                route = reviewed == StoryDeclarativePluginSettings.installationIDs[plugin.id] ? checked : .unavailable
            }
        } else if route == .resident {
            if StoryTavernLibrary.isLibrary(plugin.id), let sessionID {
                StoryUniversalExtensionsHostSheet(sessionID: sessionID, service: service, appearance: appearance)
            } else if let target = StoryPluginSettingsTarget(plugin, reviewed: reviewed) {
                StoryPluginSettingsSheet(target: target, sessionID: sessionID, service: service,
                                         appearance: appearance, startInOriginal: true)
            } else {
                Text("这是供其他扩展调用的共享库，请在剧场打开本局扩展面板。").padding()
            }
        } else {
            let hostTask = StoryPresetScheduledTask(
                id: plugin.id,
                name: plugin.name,
                commands: plugin.scriptSource ?? "",
                interval: 0,
                floorType: "all",
                triggerTiming: "after_ai",
                disabled: false,
                buttonActivated: true,
                autoEnabled: false,
                extractRegex: StoryPresetScheduledTask.defaultExtractRegex,
                scaffold: [],
                specialIndex: nil,
                specialRoleType: nil,
                historyDepth: nil,
                includeWorldInfo: false,
                userPrefEnabled: false,
                userPrefRole: "user",
                userPrefBefore: "",
                userPrefAfter: "",
                userPrefInsertAt: nil,
                userPrefText: "",
                cleanAnchors: [],
                cleanBlockTags: [],
                cleanStripComments: false,
                archiveCallEnabled: false,
                archiveAutoSync: false,
                archiveEntries: [:]
            )
            let emptyVersion = StoryPresetVersion(
                summary: StoryPresetSummary(id: "tavern-script", name: plugin.name, canSelect: true),
                entries: [],
                issues: [],
                parameters: [:],
                ignoredFields: [],
                regexRules: []
            )
            StoryTaskJSWebViewSheet(
                sessionID: temporarySessionID,
                task: hostTask,
                version: emptyVersion,
                variables: [:],
                service: service,
                appearance: appearance,
                initialScriptButtons: buttons,
                onVersionUpdated: { _ in },
                onVariablesUpdated: { _ in }
            )
        }
    }
}

@MainActor
struct StoryTaskJSWebViewSheet: View {
    let sessionID: UUID
    let task: StoryPresetScheduledTask
    let version: StoryPresetVersion
    let variables: [String: String]
    let service: LibraryService?
    let appearance: LibraryAppearance
    var initialScriptButtons: [String] = []
    var extraScriptSources: [String] = []
    let onVersionUpdated: (StoryPresetVersion) -> Void
    let onVariablesUpdated: ([String: String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var bridgeNotice: String?
    @ObservedObject private var popupCenter = StoryHostPopupCenter.shared
    @State private var isRunningTask = false
    @State private var savingPage = false
    @State private var closingPage = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let bridgeNotice, !bridgeNotice.isEmpty {
                    StoryHostPanelNotice(message: bridgeNotice, appearance: appearance,
                                         working: isRunningTask || savingPage || closingPage)
                        .yueRevealTransition()
                } else if isRunningTask || savingPage || closingPage {
                    StoryHostPanelNotice(
                        message: closingPage ? "正在保存并关闭…" : (savingPage ? "正在保存…" : "正在执行任务…"),
                        appearance: appearance, working: true
                    )
                }

                if let service {
                    StoryPresetSwitchBar(sessionID: sessionID, service: service, manual: true) { dismiss() }
                        .disabled(savingPage || closingPage || isRunningTask)
                }
                StoryTaskJSWebViewRepresentable(
                    sessionID: sessionID,
                    task: task,
                    version: version,
                    variables: variables,
                    service: service,
                    initialScriptButtons: initialScriptButtons,
                    extraScriptSources: extraScriptSources,
                    onNotice: { msg in
                        bridgeNotice = msg
                    },
                    onRunningChanged: { running in
                        isRunningTask = running
                    },
                    onVersionUpdated: onVersionUpdated,
                    onVariablesUpdated: onVariablesUpdated,
                    closeRequested: closingPage,
                    onSavingChanged: { savingPage = $0 },
                    onClose: {
                        dismiss()
                    }
                )
                .id(sessionID.uuidString + ":" + task.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .sheet(item: Binding<StoryHostPopupRequest?>(
                    get: {
                        guard let popup = popupCenter.activePopup,
                              popup.kind == .service || popup.kind == .regex || popup.kind == .model ||
                              popup.kind == .worldbook || popup.kind == .imageCopy,
                              popup.presentWhenInteractive, popup.sessionID == sessionID else { return nil }
                        return popup
                    },
                    set: { _ in }
                )) { popup in
                    StoryHostPopupModalSheet(request: popup, appearance: appearance)
                        .presentationDetents([.medium, .large])
                }
            }
            .background(appearance.page.ignoresSafeArea())
            .navigationTitle(task.name)
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(savingPage || closingPage)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(closingPage ? "正在关闭…" : "关闭") { closingPage = true }
                        .disabled(closingPage)
                        .foregroundStyle(appearance.secondary)
                }
            }
        }
    }
}

@MainActor
struct StoryTaskJSWebViewRepresentable: UIViewRepresentable {
    let sessionID: UUID
    let task: StoryPresetScheduledTask
    let version: StoryPresetVersion
    let variables: [String: String]
    let service: LibraryService?
    var initialScriptButtons: [String] = []
    var extraScriptSources: [String] = []
    let onNotice: (String) -> Void
    let onRunningChanged: (Bool) -> Void
    let onVersionUpdated: (StoryPresetVersion) -> Void
    let onVariablesUpdated: ([String: String]) -> Void
    var closeRequested = false
    var onSavingChanged: (Bool) -> Void = { _ in }
    var onClose: () -> Void = {}
    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let controller = WKUserContentController()
        controller.add(context.coordinator, name: "xbTaskBridge")
        config.userContentController = controller

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        context.coordinator.webView = webView
        context.coordinator.loadScriptHTML(into: webView)
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if context.coordinator.parent.sessionID != sessionID ||
            context.coordinator.parent.version.summary.id != version.summary.id ||
            context.coordinator.parent.task.id != task.id ||
            (!context.coordinator.parent.task.disabled && task.disabled) {
            context.coordinator.retireHearingPage()
        }
        context.coordinator.parent = self
        if closeRequested { context.coordinator.requestClose() }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.cancelClose()
        coordinator.detach()
        uiView.stopLoading()
        uiView.navigationDelegate = nil
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "xbTaskBridge")
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, StoryHostTurnConsumer {
        var parent: StoryTaskJSWebViewRepresentable
        weak var webView: WKWebView?
        private var currentVersion: StoryPresetVersion
        private let switchOwner = UUID()
        private var mountedSelection: String?
        private var currentVariables: [String: String]
        private var snapshotTurnsByID: [UUID: StoryTurn] = [:]
        private var projectedSpeaker: StorySession?
        private let metadataPage = StoryTavernMetadataPage()
        private let helperGzipPage = StoryHelperGzipPage()
        private let scriptSources = StoryTavernBrowserRuntime.ScriptSources()
        private let worldbookApprovals = StoryWorldbookApprovals()
        private let extensionPromptEdits = StoryExtensionPromptEdits()
        private var awaitingInitialPage = true
        private let externalAllowedOnBoot = StoryPluginBridgeSettings.allowsExternalNetwork()
        private let pageWrites = StoryTavernPageWrites()
        private var newestWrite: UUID?
        private var closeTask: Task<Void, Never>?
        private var finishingPreferences = false
        private var operations: [UUID: Task<Void, Never>] = [:]
        private var serviceOperations: [String: UUID] = [:]

        func retireHearingPage() {
            guard let page = webView else { return }
            detach()
            Task { @MainActor [weak self] in self?.parent.onSavingChanged(false) }
            snapshotTurnsByID.removeAll()
            projectedSpeaker = nil
            page.navigationDelegate = nil
            page.stopLoading()
            page.loadHTMLString("<!doctype html><p>任务、预设、聊天记录、成员、知情范围或服务连接已变化。请回到任务列表核对后重新打开。</p>", baseURL: nil)
        }

        func detach() {
            Task { @MainActor [switchOwner] in StoryPresetSwitchCenter.shared.closeManualPage(switchOwner) }
            helperGzipPage.reset()
            extensionPromptEdits.reset()
            webView = nil
            StoryHostLiveBridgeState.shared.stopObserving(self)
            metadataPage.detach()
            newestWrite = nil
            pageWrites.cancelAll()
            cancelOperations()
        }

        private func cancelOperations() {
            worldbookApprovals.discard()
            for operation in operations.values { operation.cancel() }
            operations.removeAll()
            serviceOperations.removeAll()
        }

        func requestClose() {
            guard closeTask == nil else { return }
            // A preferences POST may still be awaiting the previous receipt.
            // Keep that bridge alive while refusing new actions and model calls.
            webView?.isUserInteractionEnabled = false
            cancelOperations()
            finishingPreferences = true
            closeTask = Task { @MainActor [weak self] in
                if let page = self?.webView { await Self.finishPreferences(in: page) }
                guard !Task.isCancelled else { return }
                self?.finishingPreferences = false
                await self?.pageWrites.tail?.value
                guard !Task.isCancelled, let self else { return }
                self.parent.onClose()
            }
        }

        static func finishPreferences(in page: WKWebView) async {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                page.__callAsyncJavaScript(
                    "await window.__yjFinishPreferences?.();", arguments: [:], inFrame: nil, in: .page
                ) { _, _ in done.resume() }
            }
        }

        func cancelClose() {
            closeTask?.cancel()
            closeTask = nil
            finishingPreferences = false
        }

        private func startOperation(serviceCall: String? = nil, _ perform: @escaping @MainActor (Coordinator) async -> Void) {
            let id = UUID()
            if let serviceCall {
                guard serviceOperations[serviceCall] == nil else { return }
                serviceOperations[serviceCall] = id
            }
            operations[id] = Task { @MainActor [weak self] in
                guard let self else { return }
                defer {
                    self.operations.removeValue(forKey: id)
                    if let serviceCall, self.serviceOperations[serviceCall] == id {
                        self.serviceOperations.removeValue(forKey: serviceCall)
                    }
                }
                guard self.webView != nil, !Task.isCancelled else { return }
                await perform(self)
            }
        }

        private func enqueueSave(_ operation: @escaping @MainActor () async -> Void) {
            guard closeTask == nil || finishingPreferences else { return }
            let id = UUID()
            if newestWrite == nil { parent.onSavingChanged(true) }
            newestWrite = id
            let sessionID = parent.sessionID
            pageWrites.enqueue { [weak self] in
                guard let self, self.parent.sessionID == sessionID, self.webView != nil, !Task.isCancelled else { return }
                await operation()
                guard !Task.isCancelled, self.newestWrite == id else { return }
                self.newestWrite = nil
                self.parent.onSavingChanged(false)
            }
        }

        init(parent: StoryTaskJSWebViewRepresentable, preferenceStore: StoryPluginWebStorageStore = .shared) {
            self.parent = parent
            self.preferenceStore = preferenceStore
            self.currentVersion = parent.version
            self.currentVariables = parent.variables
            super.init()
            StoryHostLiveBridgeState.shared.observe(self) { [weak self] id in
                guard let self, id == nil || self.parent.sessionID == id else { return }
                self.retireHearingPage()
            }
            metadataPage.observe { [weak self, sessionID = parent.sessionID] updated in
                guard let self, let webView = self.webView, self.parent.sessionID == sessionID,
                      updated.sessionID == sessionID, self.metadataPage.replace(updated) else { return }
                webView.evaluateJavaScript(self.metadataPage.script, completionHandler: nil)
            }
        }

        func receiveHostEdit(_ edit: StoryHostLiveBridgeState.Edit) {
            guard let webView, let speaker = projectedSpeaker, parent.sessionID == edit.sessionID,
                  snapshotTurnsByID[edit.original.id] == edit.original else { return }
            guard !speaker.heardTurn(edit.updated).isHearingProjection else {
                retireHearingPage()
                return
            }
            snapshotTurnsByID[edit.original.id] = edit.updated
            webView.evaluateJavaScript(edit.pageScript, completionHandler: nil)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            guard let target = action.targetFrame, webView === self.webView else { return .cancel }
            if !target.isMainFrame {
                return StoryTavernBrowserRuntime.permitsChildNavigation(
                    to: action.request.url, externalOnBoot: externalAllowedOnBoot
                ) ? .allow : .cancel
            }
            guard awaitingInitialPage, action.navigationType == .other,
                  let url = action.request.url, ["about:blank", "https://localhost/"].contains(url.absoluteString)
            else { return .cancel }
            awaitingInitialPage = false
            return .allow
        }

        func loadScriptHTML(into webView: WKWebView) {
            Task { @MainActor [weak self, weak webView] in
                guard let self, let webView, self.closeTask == nil, self.webView === webView else { return }
                guard !self.parent.task.disabled else {
                    self.parent.onNotice("此任务已停用。请先返回任务列表启用。")
                    return
                }
                let sessionID = self.parent.sessionID
                var turns: [StoryTurn] = []
                var userName = "User"
                var charName = "Character"
                var activeSession: StorySession?
                if let service = self.parent.service {
                    turns = (try? await service.store.storyTurns(sessionID: self.parent.sessionID)) ?? []
                    if self.currentVariables.isEmpty,
                       let latestVars = try? await service.storyTavernVariables(sessionID: self.parent.sessionID),
                       !latestVars.isEmpty {
                        self.currentVariables = latestVars
                    }
                    if let sessions = try? await service.store.storySessions(),
                       let session = sessions.first(where: { $0.id == self.parent.sessionID }) {
                        activeSession = session
                        let trimmedRole = session.playerName.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmedRole.isEmpty { userName = trimmedRole }
                        let trimmedBook = session.characterName.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmedBook.isEmpty { charName = trimmedBook }
                    }
                }
                let catalogPayload = await StoryTavernBrowserRuntime.catalog(
                    self.parent.service, sessionID: self.parent.sessionID, character: charName,
                    preset: self.currentVersion, session: activeSession
                )
                await StoryTavernBuiltins.prepare()
                await self.metadataPage.refresh(service: self.parent.service, sessionID: sessionID)
                guard self.parent.sessionID == sessionID, self.webView === webView, self.closeTask == nil,
                      !Task.isCancelled else { return }
                guard !self.parent.task.disabled else {
                    self.parent.onNotice("加载期间此任务已停用。")
                    return
                }
                self.projectedSpeaker = activeSession
                self.mountedSelection = StoryPresetSelection.active(sessionPresetID: activeSession?.presetID)
                let projected = activeSession.map { StoryTavernChatProjection.heardIncludingOpening(turns, session: $0) } ?? []
                self.snapshotTurnsByID = activeSession.map { StoryTavernChatProjection.editableOriginals(projected, session: $0) } ?? [:]
                if !StoryTavernBuiltins.install(into: webView.configuration.userContentController) {
                    self.parent.onNotice(StoryTavernBuiltins.unavailable)
                }
                let html = self.makeHTML(turns: projected, name1: userName, name2: charName, catalogPayload: catalogPayload)
                webView.loadHTMLString(html, baseURL: URL(string: "https://localhost/"))
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard webView === self.webView else { return }
            // A second surface may have committed while the document loaded.
            webView.evaluateJavaScript(metadataPage.script, completionHandler: nil)
        }

        private let preferenceStore: StoryPluginWebStorageStore
        private var preferencePage = StoryPluginWebStorageStore.Page()

        static func serializePersistedExtensionSettingsForJS(
            _ data: Data, rewindSessionID: UUID? = nil
        ) -> String {
            guard var object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return "{}" }
            removeProjectedGlobals(from: &object)
            object = StoryTavernHostData.sanitized(object)
            if let rewindSessionID {
                object = StoryTavernBrowserRuntime.sharedSwitches(object, duringRewindOf: rewindSessionID)
            }
            return StoryTavernBrowserRuntime.payload(object)
        }

        private static func removeProjectedGlobals(from settings: inout [String: Any]) {
            settings.removeValue(forKey: "regexBinding_scriptId")
            settings.removeValue(forKey: "apiKey")
            settings.removeValue(forKey: "apiUrl")
            settings.removeValue(forKey: "preset_allowed_regex")
            // Only the fields supplied by this host belong to the current
            // projection. A similarly named key in a different owner is data.
            for (owner, keys) in [
                "LittleWhiteBox": ["presetTasks", "tasksEnabled"],
                "xiaobai_ext": ["presetTasks", "scheduledTasks", "tasksEnabled"],
                "connectionManager": ["profiles"]
            ] {
                guard var values = settings[owner] as? [String: Any] else { continue }
                for key in keys { values.removeValue(forKey: key) }
                settings[owner] = values
            }
            guard var values = settings["variables"] as? [String: Any] else { return }
            values.removeValue(forKey: "global")
            settings["variables"] = values.isEmpty ? nil : values
        }

        // A direct settings POST may contain only the calling extension.
        // Merge those fields with this document's acknowledged view, never
        // with another page's newer disk state or unrelated in-flight edits.
        static func extensionSettingsRequest(
            _ message: [String: Any], page: StoryPluginWebStorageStore.Page, staged: [String: Any]? = nil
        ) -> [String: Any]? {
            guard let values = message["data"] as? [String: Any] else { return nil }
            guard message["patch"] as? Bool == true else { return values }
            func merge(_ patch: [String: Any], into result: inout [String: Any]) {
                for (key, value) in patch {
                    if let child = value as? [String: Any], var old = result[key] as? [String: Any] {
                        merge(child, into: &old)
                        result[key] = old
                    } else {
                        result[key] = value
                    }
                }
            }
            guard var result = staged ?? (try? JSONSerialization.jsonObject(with: page.settings) as? [String: Any])
            else { return nil }
            merge(values, into: &result)
            return result
        }

        static func replyToSettingsSave(_ message: [String: Any], in webView: WKWebView,
                                        saved: Bool, pending: Bool = false) {
            guard let id = message["callId"] as? String else { return }
            let result = StoryTavernBrowserRuntime.payload(["saved": saved, "pending": pending])
            let reply = "window.__stResolveHostCall?.(\(jsonLiteral(id)),\(result),null);void 0;"
            webView.evaluateJavaScript(reply, completionHandler: nil)
        }

        static func persistExtensionSettingsFromJS(
            _ rawDict: [String: Any], page: inout StoryPluginWebStorageStore.Page,
            to store: StoryPluginWebStorageStore = .shared
        ) -> Bool {
            var shared = rawDict
            removeProjectedGlobals(from: &shared)
            let dataOnly = StoryTavernHostData.sanitized(shared)
            guard JSONSerialization.isValidJSONObject(dataOnly),
                  let data = try? JSONSerialization.data(withJSONObject: dataOnly, options: [.sortedKeys]) else { return false }
            return page.saveSettings(data, to: store)
        }

        static func persistWebStorageFromJS(
            _ rawDict: [String: Any], page: inout StoryPluginWebStorageStore.Page,
            to store: StoryPluginWebStorageStore = .shared
        ) -> Bool {
            var normalized: [String: String] = [:]
            for (k, v) in rawDict {
                if let str = v as? String {
                    normalized[k] = str
                } else if let num = v as? NSNumber {
                    normalized[k] = num.stringValue
                } else if JSONSerialization.isValidJSONObject(v),
                          let data = try? JSONSerialization.data(withJSONObject: v),
                          let str = String(data: data, encoding: .utf8) {
                    normalized[k] = str
                } else { return false }
            }
            return page.saveStorage(normalized, to: store)
        }

        func makeHTML(turns: [StoryTurn] = [], name1: String = "User", name2: String = "Character", catalogPayload: String = "{}") -> String {
            let metadataPayload = StoryTavernBrowserRuntime.payload(metadataPage.projection)
            let rawScript = Self.stripTaskJSTag(from: parent.task.commands)
            let rewrittenScript = Self.rewriteRelativeImports(in: rawScript)
            helperGzipPage.reset()
            scriptSources.manual = true
            let tasksPayload = Self.serializeTasksForJS(currentVersion, sessionID: parent.sessionID,
                                                       helperPage: helperGzipPage, sources: scriptSources)
            // The manual page calls the task's reviewed binding. Projecting
            // the speaker's profile here would advertise a different model.
            let activeModel = try? StoryTavernBrowserRuntime.approvedProfile(for: parent.task, automatic: false)
            let activeModelName = activeModel?.model
            let limits = try? StoryTavernTokenLimits(runtime: activeModel?.runtime ?? .init(), preset: currentVersion)
            let oaiSettingsPayload = Self.serializeOAISettingsForJS(currentVersion, modelName: activeModelName,
                                                                   limits: limits, runtime: activeModel?.runtime,
                                                                   modelBinding: StoryHostGenerationRequest.modelBinding(for: activeModel))
            let hiddenModelControls = Self.hiddenModelControlsHTML(modelName: activeModelName)
            let jqShim = Self.jQueryShimJS()
            let variablesPayload = Self.serializeVariablesForJS(currentVariables)
            let globalVarsPayload = Self.serializeVariablesForJS(StoryGlobalVariablesStore.load())
            var manualItems: [[String: Any]] = []
            // Only the standalone, mayOpen-checked entry owns a plugin bundle.
            // A preset task can have the same id and must retain its own data.
            if currentVersion.summary.id == "tavern-script",
               let bundle = StoryPluginBundleStorage.load(forPluginID: parent.task.id), bundle.files.isEmpty,
               let metadata = bundle.helperScriptJSON {
                let helper = StoryTavernHostData.object(metadata)
                let id = helper["id"] as? String ?? parent.task.id
                let key = StoryTavernBrowserRuntime.variableKey(preset: currentVersion, scope: "global", id: id)
                var item: [String: Any] = [
                    "id": parent.task.id, "name": parent.task.name, "scope": "global", "helper": helper,
                    "disabled": false
                ]
                item["gzipToken"] = helperGzipPage.register(
                    id: parent.task.id, source: rewrittenScript,
                    original: parent.task.commands.trimmingCharacters(in: .whitespacesAndNewlines),
                    helperID: id, metadata: metadata
                )
                item["savedData"] = StoryTavernScriptState.load(parent.sessionID)[key]
                manualItems.append(item)
            }
            let manualItemsPayload = StoryTavernBrowserRuntime.payload(manualItems)
            let chatPayload = Self.serializeChatForJS(turns: turns, name1: name1, name2: name2)
            let savedProfilesPayload = Self.serializeSavedProfilesForJS()
            preferencePage.load(from: preferenceStore)
            let persistedStoragePayload = StoryTavernBrowserRuntime.payload(preferencePage.storage)
            let persistedExtSettingsPayload = Self.serializePersistedExtensionSettingsForJS(preferencePage.settings)
            let presetNameJSON = Self.jsonLiteral(currentVersion.summary.name)
            let name1JSON = Self.jsonLiteral(name1)
            let name2JSON = Self.jsonLiteral(name2)
            let initialButtonsData = (try? JSONSerialization.data(withJSONObject: parent.initialScriptButtons, options: [])) ?? Data("[]".utf8)
            let initialButtonsBase64 = initialButtonsData.base64EncodedString()
            let scriptBase64 = Data(rewrittenScript.utf8).base64EncodedString()
            let encodedExtraScripts: [String] = parent.extraScriptSources.compactMap { src in
                let trimmed = src.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return nil }
                let stripped = Self.stripTaskJSTag(from: trimmed)
                // Additional sources run directly in the document without
                // the selected task's lexical bindings.
                let rewritten = StoryTavernRemoteInstaller.rewriteHostImports(in: stripped)
                return Data(rewritten.utf8).base64EncodedString()
            }
            let extraScriptsJSON: String = {
                guard let data = try? JSONSerialization.data(withJSONObject: encodedExtraScripts),
                      let str = String(data: data, encoding: .utf8) else { return "[]" }
                return str
            }()
            let masterTasksEnabled = StoryCustomScheduledTaskStore.isMasterEnabled()
            let tasksEnabledLiteral = masterTasksEnabled ? "true" : "false"
            return """
            <!doctype html>
            <html>
            <head>
              <meta charset="utf-8">
              \(StoryTavernBrowserRuntime.networkPolicy(allowExternal: externalAllowedOnBoot && StoryPluginBridgeSettings.allowsExternalNetwork()))
              <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1">
              <style>
                body {
                  margin: 0;
                  padding: 12px;
                  font-family: -apple-system, BlinkMacSystemFont, sans-serif;
                  background: #14161d;
                  color: #eef1f8;
                }
                #xb-script-buttons-bar {
                  display: flex;
                  flex-wrap: wrap;
                  gap: 8px;
                  margin-bottom: 12px;
                }
                #xb-script-buttons-bar:empty {
                  display: none;
                }
                .xb-script-btn {
                  appearance: none;
                  border: 1px solid rgba(130, 155, 255, 0.35);
                  background: rgba(98, 125, 255, 0.18);
                  color: #eef1f8;
                  border-radius: 999px;
                  padding: 6px 12px;
                  font-size: 13px;
                  font-weight: 600;
                  cursor: pointer;
                }
                .xb-script-btn:active {
                  opacity: 0.75;
                }
              </style>
              <script>
              (function() {
                let flushPendingStorage;
                (function setupSafeStorage() {
                  const memStore = Object.assign({}, \(persistedStoragePayload));
                  // A manual sheet may close in the same event as setItem.
                  // Batch synchronous changes but do not wait for a timer.
                  let pending = false;
                  flushPendingStorage = function() {
                    if (!pending) return;
                    pending = false;
                    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.xbTaskBridge) {
                      window.webkit.messageHandlers.xbTaskBridge.postMessage({ type: 'syncWebStorage', items: memStore });
                    }
                  };
                  function scheduleStorageFlush() {
                    if (pending) return;
                    pending = true;
                    Promise.resolve().then(flushPendingStorage);
                  }
                  const safeStorage = {
                    getItem: function(k) { return Object.prototype.hasOwnProperty.call(memStore, String(k)) ? memStore[String(k)] : null; },
                    setItem: function(k, v) { memStore[String(k)] = String(v); scheduleStorageFlush(); },
                    removeItem: function(k) { delete memStore[String(k)]; scheduleStorageFlush(); },
                    clear: function() { Object.keys(memStore).forEach(function(k) { delete memStore[k]; }); scheduleStorageFlush(); },
                    key: function(i) { const ks = Object.keys(memStore); return ks[i] !== undefined ? ks[i] : null; },
                    get length() { return Object.keys(memStore).length; }
                  };
                  window.__stSafeStorage = safeStorage;
                  try {
                    Object.defineProperty(window, 'localStorage', {
                      configurable: true,
                      enumerable: true,
                      get: function() { return safeStorage; }
                    });
                  } catch (_) {}
                })();

                \(jqShim)

                const presetName = \(presetNameJSON);
                const initialTasks = \(tasksPayload);
                const initialChat = \(chatPayload);
                const userName1 = \(name1JSON);
                const charName2 = \(name2JSON);
                const savedModelProfiles = \(savedProfilesPayload);
                const initialOAISettings = \(oaiSettingsPayload);
                const initialScriptButtons = (function(b64) {
                  try {
                    const bin = atob(b64);
                    const bytes = new Uint8Array(bin.length);
                    for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
                    return JSON.parse(new TextDecoder('utf-8').decode(bytes));
                  } catch (_) { return []; }
                })("\(initialButtonsBase64)");
                function hydrateVariables(values) {
                  const out = Object.create(null);
                  for (const [key,value] of Object.entries(values || {})) {
                    if (typeof value === 'string' && /^[\\[{]/.test(value.trim())) {
                      try {out[key] = JSON.parse(value);continue;} catch (_) {}
                    }
                    out[key] = value;
                  }
                  return out;
                }
                let currentVariables = hydrateVariables(\(variablesPayload));
                let currentGlobalVariables = hydrateVariables(\(globalVarsPayload));
                function variablesType(opts) { return typeof opts === 'string' ? opts : opts?.type || 'chat'; }

                function normalizeScriptButtons(list) {
                  if (!Array.isArray(list)) return [];
                  const out = [];
                  for (let i = 0; i < list.length; i++) {
                    const item = list[i];
                    if (typeof item === 'string') {
                      const trimmed = item.trim();
                      if (trimmed) out.push({ name: trimmed, visible: true });
                    } else if (item && typeof item === 'object' && typeof item.name === 'string') {
                      const trimmed = item.name.trim();
                      if (trimmed) out.push({ name: trimmed, visible: item.visible !== false });
                    }
                  }
                  return out;
                }

                let scriptButtons = normalizeScriptButtons(initialScriptButtons);

                function renderScriptButtonsBar() {
                  const bar = document.getElementById('xb-script-buttons-bar');
                  if (!bar) return;
                  bar.innerHTML = '';
                  for (let i = 0; i < scriptButtons.length; i++) {
                    const btn = scriptButtons[i];
                    if (!btn || btn.visible === false || !btn.name) continue;
                    const el = document.createElement('button');
                    el.type = 'button';
                    el.className = 'xb-script-btn';
                    el.textContent = btn.name;
                    el.addEventListener('click', function() {
                      hostHelper.eventEmit(hostHelper.getButtonEvent(btn.name));
                    });
                    bar.appendChild(el);
                  }
                }
                window.__xbRenderScriptButtonsBar = renderScriptButtonsBar;
                const extSettings = \(persistedExtSettingsPayload);
                window.extension_settings = extSettings;

                function postBridge(payload) {
                  if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.xbTaskBridge) {
                    window.webkit.messageHandlers.xbTaskBridge.postMessage(payload);
                  }
                }

                function syncPresetEntriesToHost() {
                  const oai = window.__stOpenAIModule && window.__stOpenAIModule.oai_settings;
                  if (oai) window.__yjSyncActivePreset(oai,postBridge);
                }

                function saveAllToHost() {
                  flushPendingStorage();
                  syncPresetEntriesToHost();
                  postBridge({ type: 'saveAllTasks', tasks: initialTasks });
                  return runtime.savePreferences();
                }

                window.__stScriptModule = {
                  saveSettings: saveAllToHost,
                  saveSettingsDebounced: saveAllToHost,
                  eventSource: {
                    on: (ev, fn) => hostHelper.eventOn(ev, fn),
                    emit: (...args) => hostHelper.eventEmit(...args)
                  },
                  event_types: {}
                };

                window.__stOpenAIModule = {
                  oai_settings: initialOAISettings
                };

                window.__stWorldInfoModule = {
                  world_info: {},
                  selected_world_info: []
                };

                window.oai_settings = initialOAISettings;

                window.toastr = {
                  info: function(msg) { postBridge({ type: 'toast', level: 'info', message: String(msg || '') }); },
                  success: function(msg) { postBridge({ type: 'toast', level: 'success', message: String(msg || '') }); },
                  warning: function(msg) { postBridge({ type: 'toast', level: 'warning', message: String(msg || '') }); },
                  error: function(msg) { postBridge({ type: 'toast', level: 'error', message: String(msg || '') }); }
                };

                const pendingHostCalls = {};
                let nextHostCallId = 1;

                window.__stResolveHostCall = function(callId, result, error) {
                  const entry = pendingHostCalls[callId];
                  if (!entry) return;
                  delete pendingHostCalls[callId];
                  entry.detach?.();
                  if (error) {
                    entry.reject(new Error(String(error)));
                  } else {
                    entry.resolve(result !== undefined && result !== null ? result : '');
                  }
                };

                const eventListeners = Object.create(null);

                // Extensions can publish a different global on ready. Keep the native
                // bridge bound to this document and its original event bus.
                const hostHelper = {
                  getVariables: function(opts) {
                    const type = variablesType(opts);
                    const values = type==='global' ? currentGlobalVariables : type==='chat' ? currentVariables : {};
                    return JSON.parse(JSON.stringify(values || {}));
                  },
                  replaceVariables: function(nextVars, opts) {
                    const type = variablesType(opts);
                    if (!nextVars || typeof nextVars !== 'object') return this.getVariables(opts);
                    const values = hydrateVariables(nextVars);
                    if (type==='global') currentGlobalVariables = values;
                    else if (type==='chat') currentVariables = values;
                    else return {};
                    const normalized = Object.create(null);
                    for (const [key,value] of Object.entries(values)) {
                      normalized[key] = value == null ? '' : typeof value==='string' ? value : JSON.stringify(value);
                    }
                    postBridge({type:type==='global' ? 'replaceGlobalVariables' : 'replaceVariables', variables:normalized});
                    return {...values};
                  },
                  eventOn: (...args) => stEventSource.on(...args),
                  eventEmit: (...args) => stEventSource.emit(...args),
                  generateRaw: function(opts) {
                    const callId = 'call_' + (nextHostCallId++);
                    let promptText = '';
                    let systemPromptText = null;
                    if (typeof opts === 'string') {
                      promptText = opts;
                    } else if (opts && typeof opts === 'object') {
                      if (typeof opts.prompt === 'string') {
                        promptText = opts.prompt;
                      } else if (typeof opts.user_input === 'string') {
                        promptText = opts.user_input;
                      } else if (Array.isArray(opts.ordered_prompts)) {
                        const parts = [];
                        for (let i = 0; i < opts.ordered_prompts.length; i++) {
                          const item = opts.ordered_prompts[i];
                          if (typeof item === 'string') {
                            parts.push(item);
                          } else if (item && typeof item.content === 'string') {
                            if (item.role === 'system' && !systemPromptText) {
                              systemPromptText = item.content;
                            } else {
                              parts.push(item.content);
                            }
                          }
                        }
                        promptText = parts.join('\\n\\n');
                      }
                      if (typeof opts.systemPrompt === 'string') {
                        systemPromptText = opts.systemPrompt;
                      } else if (typeof opts.system_prompt === 'string') {
                        systemPromptText = opts.system_prompt;
                      }
                    }
                    return new Promise(function(resolve, reject) {
                      pendingHostCalls[callId] = { resolve: resolve, reject: reject };
                      postBridge({
                        type: 'generateRaw',
                        callId: callId,
                        prompt: promptText,
                        systemPrompt: systemPromptText
                      });
                    });
                  },
                  generateQuietPrompt: function(opts) {
                    if (typeof opts === 'string') {
                      return hostHelper.generateRaw({ prompt: opts });
                    }
                    if (opts && typeof opts === 'object') {
                      const qPrompt = opts.quiet_prompt || opts.quietPrompt || opts.prompt || '';
                      return hostHelper.generateRaw({
                        prompt: String(qPrompt),
                        systemPrompt: opts.systemPrompt || opts.system_prompt || null
                      });
                    }
                    return hostHelper.generateRaw('');
                  },
                  getScriptButtons: function() {
                    return scriptButtons.map(function(b) { return { name: b.name, visible: b.visible !== false }; });
                  },
                  appendInexistentScriptButtons: function(btns) {
                    const incoming = normalizeScriptButtons(btns);
                    for (let i = 0; i < incoming.length; i++) {
                      const item = incoming[i];
                      const exists = scriptButtons.some(function(b) { return b.name === item.name; });
                      if (!exists) {
                        scriptButtons.push(item);
                      }
                    }
                    renderScriptButtonsBar();
                    return hostHelper.getScriptButtons();
                  },
                  replaceScriptButtons: function(btns) {
                    scriptButtons = normalizeScriptButtons(btns);
                    renderScriptButtonsBar();
                    return hostHelper.getScriptButtons();
                  },
                  setChatMessages: function(messages) {
                    const updates = [];
                    if (Array.isArray(messages)) {
                      messages.forEach(function(item) {
                        if (!item || typeof item !== 'object') return;
                        const index = item.message_id;
                        if (!Number.isInteger(index)) return;
                        const id = index < 0 ? initialChat.length + index : index;
                        if (id >= 0 && id < initialChat.length && initialChat[id].sequence !== 0 && !initialChat[id].is_hearing_projection) {
                          const nextText = typeof item.message === 'string'
                            ? item.message
                            : (typeof item.mes === 'string' ? item.mes : null);
                          if (nextText !== null) {
                            initialChat[id].mes = nextText;
                            initialChat[id].message = nextText;
                            window.__yjSyncChatDOM?.(initialChat,id);
                            if (initialChat[id].turn_id) {
                              updates.push({
                                turn_id: String(initialChat[id].turn_id),
                                is_user: !!initialChat[id].is_user,
                                message: nextText
                              });
                            }
                          }
                        }
                      });
                    }
                    if (updates.length > 0) {
                      postBridge({ type: 'setChatMessages', updates: updates });
                    }
                    return initialChat;
                  },
                  injectPrompts: function(list) {
                    const items = Array.isArray(list) ? list : (list && typeof list === 'object' ? [list] : []);
                    postBridge({ type: 'injectPrompts', items: items });
                    return true;
                  },
                  uninjectPrompts: function(ids) {
                    const idList = Array.isArray(ids) ? ids.map(String) : (ids ? [String(ids)] : []);
                    postBridge({ type: 'uninjectPrompts', ids: idList });
                    return true;
                  },
                  getPreset: function(name) {
                    return initialOAISettings;
                  },
                  setPreset: function(name, data) {
                    if (name && name !== 'current' && name !== 'in_use' && name !== presetName)
                      throw new Error('Only the active preset can be edited');
                    if (data && typeof data === 'object') {
                      deepMergeObject(initialOAISettings, data);
                      syncPresetEntriesToHost();
                    }
                    return initialOAISettings;
                  },
                  loadPreset: function(name) {
                    const callId = 'call_' + (nextHostCallId++);
                    return new Promise(function(resolve, reject) {
                      pendingHostCalls[callId] = { resolve: resolve, reject: reject };
                      postBridge({ type: 'loadPreset', callId: callId, name: String(name || '') });
                    });
                  }
                };

                window.TavernHelper = hostHelper;
                window.injectPrompts = hostHelper.injectPrompts;
                window.uninjectPrompts = hostHelper.uninjectPrompts;
                window.getPreset = hostHelper.getPreset;
                window.setPreset = hostHelper.setPreset;
                window.loadPreset = hostHelper.loadPreset;
                window.eventOn = hostHelper.eventOn;
                window.eventEmit = hostHelper.eventEmit;
                window.generateRaw = hostHelper.generateRaw;
                window.generateQuietPrompt = hostHelper.generateQuietPrompt;
                window.getScriptButtons = hostHelper.getScriptButtons;
                window.appendInexistentScriptButtons = hostHelper.appendInexistentScriptButtons;
                window.replaceScriptButtons = hostHelper.replaceScriptButtons;
                const stEventTypes = {
                  MESSAGE_SENT: 'message_sent',
                  MESSAGE_RECEIVED: 'message_received',
                  CHARACTER_MESSAGE_RENDERED: 'character_message_rendered',
                  GENERATION_STARTED: 'generation_started',
                  GENERATION_AFTER_COMMANDS: 'generation_after_commands',
                  GENERATION_ENDED: 'generation_ended',
                  GENERATION_STOPPED: 'generation_stopped',
                  CHAT_COMPLETION_PROMPT_READY: 'chat_completion_prompt_ready',
                  CHAT_COMPLETION_SETTINGS_READY: 'chat_completion_settings_ready',
                  CHAT_CHANGED: 'chat_changed',
                  OAI_PRESET_CHANGED_AFTER: 'oai_preset_changed_after',
                  PRESET_CHANGED: 'preset_changed',
                  SETTINGS_UPDATED: 'settings_updated',
                  WORLDINFO_UPDATED: 'worldinfo_updated',
                  WORLD_INFO_ACTIVATED: 'world_info_activated',
                  CHARACTER_EDITED: 'character_edited'
                };

                const stEventSource = {events:eventListeners, __yjBusMode:'manual'};
                window.__stEventSource = stEventSource;
                window.__stScriptModule.eventSource = stEventSource;
                window.__stScriptModule.event_types = stEventTypes;

                function substituteParams(text) {
                  if (typeof text !== 'string') return '';
                  return text
                    .replace(/\\{\\{user\\}\\}/gi, userName1)
                    .replace(/\\{\\{char\\}\\}/gi, charName2)
                    .replace(/\\{\\{getvar::([^}]+)\\}\\}/gi, function(_, key) {
                      const k = String(key || '').trim();
                      return currentVariables[k] !== undefined ? String(currentVariables[k]) : '';
                    });
                }

                window.SillyTavern = {
                  getContext: function() {
                    return {
                      extensionSettings: extSettings,
                      maxContext: initialOAISettings.openai_max_context,
                      chatCompletionSettings: initialOAISettings,
                      oai_settings: initialOAISettings,
                      chat: initialChat,
                      name1: userName1,
                      name2: charName2,
                      characterId: 0,
                      characters: [{ name: charName2, avatar: 'character.png' }],
                      eventSource: stEventSource,
                      event_types: stEventTypes,
                      substituteParams: substituteParams,
                      savedModelProfiles: savedModelProfiles,
                      getPresetManager: function() {
                        return {
                          getSelectedPresetName: function() { return presetName; },
                          getCurrentPresetName: function() { return presetName; },
                          getPresetList: function() {
                            return {presets:[initialOAISettings],preset_names:{[presetName]:0}};
                          },
                          getCompletionPresetByName: function(name) {
                            return name==null || name===presetName ? initialOAISettings : undefined;
                          },
                          selectPreset: function(indexOrName) {
                            const name = typeof indexOrName === 'number' ? [presetName][indexOrName] : indexOrName;
                            return name ? hostHelper.loadPreset(name) : Promise.resolve(false);
                          }
                        };
                      },
                      saveSettings: saveAllToHost,
                      saveSettingsDebounced: saveAllToHost,
                      generateRaw: hostHelper.generateRaw,
                      generateQuietPrompt: hostHelper.generateQuietPrompt,
                      setExtensionPrompt: hostHelper.setExtensionPrompt,
                      injectPrompts: hostHelper.injectPrompts,
                      uninjectPrompts: hostHelper.uninjectPrompts,
                      getChatMessages: hostHelper.getChatMessages,
                      setChatMessages: hostHelper.setChatMessages
                    };
                  }
                };

                \(StoryTavernBrowserRuntime.javascript)
                const runtime = window.__yjInstall(
                  {...\(StoryTavernBrowserRuntime.configuration(preset: currentVersion, sessionID: parent.sessionID, automatic: false)),catalog:\(catalogPayload),metadata:\(metadataPayload),
                   hostPreferences:{presetName,tasksEnabled:\(tasksEnabledLiteral),profiles:savedModelProfiles}},
                  initialTasks, \(manualItemsPayload), postBridge, (payload,progress,signal) => new Promise((resolve,reject)=>{
                    const callId = 'call_' + (nextHostCallId++);
                    pendingHostCalls[callId] = {resolve,reject,progress};
                    if (signal && (payload.type==='serviceFetch' || payload.type==='generateRaw')) {
                      if (signal.aborted) {
                        delete pendingHostCalls[callId];
                        reject(new DOMException('Aborted','AbortError'));
                        return;
                      }
                      const cancel=()=>{
                        const entry=pendingHostCalls[callId];
                        if (!entry) return;
                        delete pendingHostCalls[callId];
                        entry.detach?.();
                        postBridge({type:'abortServiceFetch',callId});
                        reject(new DOMException('Aborted','AbortError'));
                      };
                      pendingHostCalls[callId].detach=()=>signal.removeEventListener('abort',cancel);
                      signal.addEventListener('abort',cancel,{once:true});
                      if (!pendingHostCalls[callId]) return;
                    }
                    postBridge({...payload,callId});
                  }));
                window.__yjTaskProgress=(id,text,streaming)=>pendingHostCalls[id]?.progress?.(text,streaming);
                Object.defineProperty(window,'__yjCloseTaskPanel',{value:async function() {
                  // Drain queued metadata/message receipts before asking
                  // native code to stop accepting writes on this document.
                  await Promise.resolve();
                  await runtime.drainWrites();
                  flushPendingStorage();
                  postBridge({type:'closePanel'});
                }});
              })();
              </script>
            </head>
            <body>
              <div id="top-settings-holder"></div>
              <div id="xb-script-buttons-bar"></div>
              <div id="extensions_settings"></div>
              <div id="extensions_settings2"></div>
              <div id="rm_extensions_block"></div>
              <div id="extensionsMenu"></div>
              <div id="qr--bar"><div class="qr--buttons"></div></div>
              <div id="yj-current-settings" hidden></div>
              <div id="user_avatar_block" hidden><div class="avatar-con selected"><div class="avatar"><img alt=""></div></div></div>
              <div id="yj-message-tools" hidden>
                <button id="yj-previous-message" type="button">上一条</button>
                <span id="yj-message-label" aria-live="polite"></span>
                <button id="yj-next-message" type="button">下一条</button>
              </div>
              <div id="chat"></div>
              <form id="send_form"><textarea id="send_textarea" hidden></textarea><button id="send_but" type="button" hidden></button></form>
              <button id="update_oai_preset" style="display:none"></button>
              \(hiddenModelControls)
              <div id="xb-taskjs-host"></div>
              <script>
              (function() {
                const updateBtn = document.getElementById('update_oai_preset');
                if (updateBtn) {
                  updateBtn.addEventListener('click', function() {
                    if (window.SillyTavern && window.SillyTavern.getContext) {
                      window.SillyTavern.getContext().saveSettings();
                    }
                  });
                }

                const seenVisiblePanels = new Set();
                let closePosted = false;
                const panelObserver = new MutationObserver(function() {
                  const panels = document.querySelectorAll('[id^="xb_task_panel"]');
                  for (let i = 0; i < panels.length; i++) {
                    const el = panels[i];
                    const id = el.id || ('panel_' + i);
                    const isHidden = (el.style && el.style.display === 'none') || el.hidden;
                    if (!isHidden) {
                      seenVisiblePanels.add(id);
                    } else if (seenVisiblePanels.has(id) && !closePosted) {
                      closePosted = true;
                      window.__yjCloseTaskPanel();
                    }
                  }
                });
                if (document.body) {
                  panelObserver.observe(document.body, {
                    attributes: true,
                    childList: true,
                    subtree: true,
                    attributeFilter: ['style', 'class', 'hidden']
                  });
                }
              })();
              (async function() {
                const hostEvents = window.__stEventSource, hostTypes = window.tavern_events;
                await window.__yjHostDOMReady;
                function decodeB64UTF8(b64) {
                  if (!b64) return '';
                  const binary = atob(b64);
                  const bytes = new Uint8Array(binary.length);
                  for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
                  return new TextDecoder('utf-8').decode(bytes);
                }
                const AsyncFunction = Object.getPrototypeOf(async function(){}).constructor;
                if (window.__xbRenderScriptButtonsBar) window.__xbRenderScriptButtonsBar();
                const primaryB64 = "\(scriptBase64)";
                if (primaryB64) {
                  try {
                    const source = decodeB64UTF8(primaryB64);
                    if (source.trim()) {
                      const id = \(Self.jsonLiteral(parent.task.id));
                      const item = window.__yjRuntime.selectedItem(id);
                      await window.__yjRuntime.executeTask({...item,manual:true},source);
                    }
                  } catch (err) {
                    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.xbTaskBridge) {
                      window.webkit.messageHandlers.xbTaskBridge.postMessage({
                        type:'toast',level:'error',kind:'task',scope:'manual',
                        cause:window.__yjRuntime.failureReason(err),
                        message:'脚本执行异常，请检查入口与依赖。'
                      });
                    }
                  }
                }
                const extraB64List = \(extraScriptsJSON);
                if (Array.isArray(extraB64List)) {
                  for (let i = 0; i < extraB64List.length; i++) {
                    try {
                      const extraSrc = decodeB64UTF8(extraB64List[i]);
                      if (extraSrc.trim()) {
                        const extraFn = new AsyncFunction(extraSrc);
                        await extraFn();
                      }
                    } catch (err) {
                      if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.xbTaskBridge) {
                        window.webkit.messageHandlers.xbTaskBridge.postMessage({
                          type: 'toast',
                          level: 'error',
                          message: '扩展脚本 #' + (i + 1) + ' 执行失败'
                        });
                      }
                    }
                  }
                }
                if (window.__xbRenderScriptButtonsBar) window.__xbRenderScriptButtonsBar();
                await window.__yjRuntime.announceExtras();
                // A plugin can publish its own global or mount controls in
                // jQuery.ready. Keep first delivery in the same order as the
                // resident page, before late subscriptions need event replay.
                await window.__yjFlushDocumentReady?.();
                await window.__yjRuntime.announceSettings();
                await hostEvents.emit(hostTypes.APP_INITIALIZED);
                await hostEvents.emit(hostTypes.APP_READY);
              })();
              </script>
            </body>
            </html>
            """
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let webView, message.webView === webView,
                  let dict = message.body as? [String: Any],
                  let type = dict["type"] as? String else { return }
            if closeTask != nil {
                // A single saveSettings() posts task/preset data before its
                // preference receipt. Finish that save without starting new actions.
                guard finishingPreferences else { return }
                switch type {
                case "syncExtensionSettings", "syncWebStorage", "saveAllTasks", "syncPresetEntries", "savePreset": break
                default: return
                }
            }
            switch type {
            case "clearPrompts":
                StoryHostPromptInjectionStore.clear(sessionID: parent.sessionID, scope: nil)
            case "eventReceipt":
                let failed = (dict["failed"] as? Int ?? 0) > 0
                StoryTavernBrowserRuntime.recordEvent(dict, sessionID: parent.sessionID,
                    issue: failed ? scriptSources.issue(.event, fields: dict) : nil)
            case "bindCharacterWorldbook":
                guard let callID = dict["callId"] as? String, !callID.isEmpty else { return }
                startOperation { coordinator in
                    guard coordinator.webView === webView, coordinator.closeTask == nil else { return }
                    await coordinator.resolveHostCallRaw(
                        callId: callID, rawJSON: "null", error: "请在剧场前台的扩展面板绑定讲者主书。"
                    )
                }
            case "savePluginTranscript", "readPluginTranscript", "generatePluginTurn":
                guard let callID = dict["callId"] as? String, !callID.isEmpty else { return }
                startOperation { coordinator in
                    guard coordinator.webView === webView, coordinator.closeTask == nil else { return }
                    await coordinator.resolveHostCallRaw(
                        callId: callID, rawJSON: "null", error: StoryPluginTranscriptHost.Failure.unavailable.message
                    )
                }
            case "saveBase64AsFile":
                guard let callID = dict["callId"] as? String else { return }
                let sessionID = parent.sessionID
                let taskID = parent.task.id
                let target = projectedSpeaker
                startOperation { coordinator in
                    let result = await StoryPluginGalleryImageHost.save(
                        dict, service: coordinator.parent.service, sessionID: sessionID, session: target, interactive: true
                    ) {
                        !Task.isCancelled && coordinator.closeTask == nil && coordinator.webView === webView &&
                        coordinator.parent.sessionID == sessionID && coordinator.parent.task.id == taskID &&
                        coordinator.projectedSpeaker == target
                    }
                    await coordinator.resolveHostCallRaw(callId: callID, rawJSON: result.json, error: result.error)
                }
            case "replaceTavernRegexes":
                guard let callID = dict["callId"] as? String else { return }
                let sessionID = parent.sessionID
                let taskID = parent.task.id
                let target = projectedSpeaker
                startOperation { coordinator in
                    let result = await StoryTavernRegexHost.replace(
                        dict, service: coordinator.parent.service, sessionID: sessionID, interactive: true,
                        speaker: target, didSaveCard: { coordinator.projectedSpeaker = $0 }
                    ) {
                        !Task.isCancelled && coordinator.closeTask == nil && coordinator.webView === webView &&
                        coordinator.parent.sessionID == sessionID && coordinator.parent.task.id == taskID &&
                        (dict["scope"] as? String != "character" || coordinator.projectedSpeaker == target)
                    }
                    await coordinator.resolveHostCallRaw(callId: callID, rawJSON: result.json, error: result.error)
                }
            case "refreshIframeHeights":
                StoryLiveWKWebViewPool.shared.remeasure(sessionID: parent.sessionID)
            case "helperProbe":
                let detail = StoryTavernBrowserRuntime.recordHelperProbe(dict, sessionID: parent.sessionID)
                if !detail.isEmpty { parent.onNotice(detail) }
            case "inflateHelper":
                guard let callID = dict["callId"] as? String, let id = dict["taskID"] as? String,
                      let scope = dict["scope"] as? String, let bytes = dict["payload"] as? String else { return }
                let selected = parent.task
                let currentID = parent.sessionID
                let token = dict["gzipToken"] as? String
                startOperation { host in
                    let current: @MainActor @Sendable () -> Bool = {
                        !Task.isCancelled && host.webView === webView && host.parent.sessionID == currentID &&
                        id == selected.id && !selected.disabled && !host.parent.task.disabled &&
                        host.parent.task.id == selected.id && host.parent.task.commands.utf8.elementsEqual(selected.commands.utf8)
                    }
                    var result = "null"
                    if let token, host.currentVersion.summary.id == "tavern-script" {
                        result = await host.helperGzipPage.unpack(
                            bytes, token: token, id: id, scope: scope, service: nil,
                            current: current, cardScope: { nil }
                        )
                    } else if token == nil, current(), host.currentVersion.summary.id != "tavern-script",
                              let source = host.helperGzipPage.source(
                                for: selected, scope: scope, preset: host.currentVersion.summary.id
                              ) {
                        result = await StoryTavernBrowserRuntime.unpackHelper(
                            bytes, task: selected, source: source, scope: scope, presetID: host.currentVersion.summary.id,
                            sessionID: currentID, service: host.parent.service, automatic: false
                        )
                    }
                    guard !Task.isCancelled, host.webView === webView, host.parent.sessionID == currentID,
                          host.parent.task.id == selected.id else { return }
                    if !current() { result = "null" }
                    await host.resolveHostCallRaw(callId: callID, rawJSON: result, error: nil)
                }
            case "serviceFetch":
                guard let callID = dict["callId"] as? String, let method = dict["method"] as? String,
                      let path = dict["path"] as? String else { return }
                let body = dict["body"] as? String
                let extrasID = dict["extrasID"] as? String
                startOperation(serviceCall: callID) { coordinator in
                    let response = await StoryTavernServiceConnection.request(
                        sessionID: coordinator.parent.sessionID, method: method, path: path,
                        body: body, interactive: true, networkAllowedOnBoot: coordinator.externalAllowedOnBoot, extrasID: extrasID
                    )
                    guard !Task.isCancelled, coordinator.webView === webView else { return }
                    await coordinator.resolveHostCallRaw(callId: callID, rawJSON: response, error: nil)
                }
            case "abortServiceFetch":
                if let call = dict["callId"] as? String, let id = serviceOperations[call] {
                    operations[id]?.cancel()
                }
            case "runtimeIssue", "toast":
                let kind = dict["kind"] as? String
                if type == "toast", !(kind == "task" && dict["scope"] as? String == "manual") {
                    if let msg = dict["message"] as? String, !msg.isEmpty { parent.onNotice(msg) }
                    return
                }
                let summary = StoryTavernBrowserRuntime.issue(kind, reason: dict["reason"] as? String)
                if let kind, let operation = StoryRequestDiagnostic.ScriptIssue.Operation(rawValue: kind) {
                    let issue = scriptSources.issue(operation, fields: dict)
                    StoryPluginExecutionLogCenter.shared.record(.init(sessionID: parent.sessionID,
                        pluginID: "manual-host", pluginName: issue.origin, phase: .scriptButton, engine: .wkWebViewHost,
                        status: .failed, detailSummary: summary, scriptIssue: issue))
                    parent.onNotice(issue.summary + "。" + summary)
                } else {
                    parent.onNotice(summary)
                }
            case "scriptVariables":
                do {
                    try StoryTavernBrowserRuntime.saveScriptData(dict, sessionID: parent.sessionID, preset: currentVersion)
                } catch { parent.onNotice(StoryTavernBrowserRuntime.issue("state")) }
            case "composeInput":
                if let text = dict["value"] as? String {
                    StoryHostLiveBridgeState.shared.compose(text, for: parent.sessionID)
                }
            case "setProps":
                let targetName = (dict["name"] as? String) ?? parent.task.id
                let props = (dict["props"] as? [String: Any]) ?? [:]
                if let scope = dict["scope"] as? String, scope == "character" || scope == "global" {
                    guard var task = StoryTavernBrowserRuntime.task(targetName, scope: scope, preset: currentVersion, sessionID: parent.sessionID) else { return }
                    Self.mergeJSProps(props, into: &task)
                    StoryCustomScheduledTaskStore.upsert(task, scope: scope == "global" ? .global : .character(parent.sessionID))
                    return
                }
                enqueueSave { await self.applySetProps(targetName: targetName, props: props) }
            case "saveAllTasks":
                if let tasksArray = dict["tasks"] as? [[String: Any]] {
                    enqueueSave { await self.applySaveAllTasks(tasksArray) }
                }
            case "savePreset":
                guard let callID = dict["callId"] as? String, !callID.isEmpty else { return }
                enqueueSave {
                    guard let edit = StoryTavernPresetWrite(dict, version: self.currentVersion) else {
                        await self.resolveHostCallRaw(callId: callID, rawJSON: "null", error: StoryTavernPresetWrite.failure)
                        return
                    }
                    let saved = await self.applySyncPresetEntries(order: edit.order, prompts: edit.prompts,
                                                                 extensionChanges: edit.extensionChanges, confirm: true)
                    await self.resolveHostCallRaw(callId: callID, rawJSON: saved ? StoryTavernPresetWrite.committed : "null",
                                                  error: saved ? nil : StoryTavernPresetWrite.failure)
                }
            case "syncPresetEntries":
                let orderArray = (dict["order"] as? [[String: Any]]) ?? []
                let promptsArray = (dict["prompts"] as? [[String: Any]]) ?? []
                enqueueSave {
                    _ = await self.applySyncPresetEntries(order: orderArray, prompts: promptsArray,
                                                          extensionChanges: dict["extensionChanges"])
                }
            case "loadPreset":
                guard let callID = dict["callId"] as? String, !callID.isEmpty else { return }
                let name = dict["name"] as? String ?? ""
                startOperation { host in
                    let loaded = await host.requestPreset(name, from: webView)
                    guard !Task.isCancelled, host.webView === webView, host.closeTask == nil else { return }
                    await host.resolveHostCallRaw(callId: callID, rawJSON: loaded ? "true" : "false", error: nil)
                }
            case "replaceGlobalVariables":
                if let vars = dict["variables"] as? [String: String] { StoryGlobalVariablesStore.save(vars) }
            case "replaceVariables":
                if let rawVars = dict["variables"] as? [String: Any] {
                    enqueueSave { await self.applyReplaceVariables(rawVars) }
                }
            case "generateRaw":
                guard let callId = dict["callId"] as? String, !callId.isEmpty else { return }
                startOperation(serviceCall: callId) { coordinator in
                    guard coordinator.webView === webView else { return }
                    await coordinator.handleGenerateRaw(callId: callId, message: dict)
                }
            case "runTask", "manualRun":
                let callId = dict["callId"] as? String
                let targetName = (dict["name"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "^task:", with: "", options: .regularExpression) ?? ""
                let scope = dict["scope"] as? String ?? "preset"
                startOperation { coordinator in await coordinator.triggerManualRun(targetName: targetName, scope: scope, callId: callId) }
            case "closePanel":
                requestClose()
            case "extensionPromptEdit":
                extensionPromptEdits.apply(dict, sessionID: parent.sessionID, scope: nil)
            case "injectPrompts":
                if let items = dict["items"] as? [[String: Any]] {
                    applyInjectPrompts(items)
                }
            case "uninjectPrompts":
                if let ids = dict["ids"] as? [String] {
                    StoryHostPromptInjectionStore.remove(ids: ids, sessionID: parent.sessionID, scope: nil)
                }
            case "getWorldbook", "upsertWorldbookEntries", "bindChatWorldbook", "createLocalWorldbook",
                 "previewWorldbook", "reviewWorldbookDeletion":
                guard let callID = dict["callId"] as? String, !callID.isEmpty else { return }
                let binding = type == "bindChatWorldbook"
                let naming = binding || type == "createLocalWorldbook"
                let name = (dict["name"] as? String) ?? (naming ? "" : "default")
                let writing = type == "upsertWorldbookEntries"
                let entries = writing ? dict["entries"] as? [[String: Any]] : nil
                let sessionID = parent.sessionID
                startOperation { host in
                    guard !writing || entries != nil else {
                        await host.resolveHostCallRaw(callId: callID, rawJSON: "null", error: "世界书条目列表无效。")
                        return
                    }
                    let result = await StoryTavernBrowserRuntime.worldbook(
                        host.parent.service, sessionID: sessionID, name: name, entries: entries,
                        session: host.projectedSpeaker, bindChatBook: binding, request: dict,
                        approvals: host.worldbookApprovals, interactive: true
                    ) {
                        !Task.isCancelled && host.webView === webView && host.parent.sessionID == sessionID &&
                            host.closeTask == nil
                    }
                    await host.resolveHostCallRaw(callId: callID, rawJSON: result.json, error: result.error)
                }
            case "worldbookCatalog":
                let callID = (dict["callId"] as? String) ?? ""
                let character = (dict["name"] as? String) ?? ""
                startOperation { host in
                    let result = await StoryTavernBrowserRuntime.catalog(
                        host.parent.service, sessionID: host.parent.sessionID, character: character, session: host.projectedSpeaker
                    )
                    await host.resolveHostCallRaw(callId: callID, rawJSON: result, error: nil)
                }
            case "syncWebStorage":
                if let items = dict["items"] as? [String: Any] {
                    if !Self.persistWebStorageFromJS(items, page: &preferencePage, to: preferenceStore) {
                        parent.onNotice(StoryTavernBrowserRuntime.issue("storage"))
                    }
                }
            case "syncExtensionSettings":
                let raw = Self.extensionSettingsRequest(dict, page: preferencePage)
                let saved = raw.map { Self.persistExtensionSettingsFromJS($0, page: &preferencePage, to: preferenceStore) } ?? false
                Self.replyToSettingsSave(dict, in: webView, saved: saved)
                if !saved { parent.onNotice(StoryTavernBrowserRuntime.issue("storage")) }
            case "saveMetadata":
                guard let callID = dict["callId"] as? String else { return }
                let sessionID = parent.sessionID
                enqueueSave { [weak self] in
                    guard let self, self.parent.sessionID == sessionID else { return }
                    let result = await self.metadataPage.save(dict, sessionID: sessionID, service: self.parent.service)
                    guard !Task.isCancelled, self.webView != nil, self.parent.sessionID == sessionID else { return }
                    await self.resolveHostCallRaw(callId: callID, rawJSON: result.json, error: nil)
                }
            case "replaceMessageVariables":
                guard let write = StoryHostMessageWrite(dict) else { return }
                let sessionID = parent.sessionID
                enqueueSave { [weak self] in
                    guard let self, self.parent.sessionID == sessionID else { return }
                    var success = false
                    if let service = self.parent.service, let original = self.snapshotTurnsByID[write.turnID],
                       let reply = try? await write.save(expected: original, sessionID: sessionID, service: service),
                       !Task.isCancelled, self.webView != nil, self.parent.sessionID == sessionID,
                       self.snapshotTurnsByID[write.turnID] == original {
                        success = reply.saved
                        StoryHostLiveBridgeState.shared.publish(sessionID: sessionID, original: original, updated: reply.turn)
                    }
                    let json = write.reply(current: self.snapshotTurnsByID[write.turnID], saved: success)
                    await self.resolveHostCallRaw(callId: write.callID, rawJSON: json, error: nil)
                }
            case "setChatMessages":
                if let updates = dict["updates"] as? [[String: Any]] {
                    enqueueSave { await self.applySetChatMessages(updates) }
                }
            case "stscript":
                if let cmd = dict["command"] as? String, !cmd.isEmpty {
                    parent.onNotice("该快捷命令没有可用的本机处理器。")
                }
            default:
                break
            }
        }

        private func applySetChatMessages(_ updates: [[String: Any]]) async {
            guard let service = parent.service else { return }
            for raw in updates {
                guard let idText = raw["turn_id"] as? String,
                      let turnID = UUID(uuidString: idText),
                      let snapshot = snapshotTurnsByID[turnID], !snapshot.isSystem, !Task.isCancelled,
                      let message = raw["message"] as? String else { continue }
                let isUser = (raw["is_user"] as? Bool) ?? false
                guard (isUser ? snapshot.userText : snapshot.assistantText) != nil else { continue }
                if let saved = try? await service.editStoryTurn(
                    sessionID: parent.sessionID,
                    turnID: turnID,
                    action: isUser ? message : nil,
                    narration: isUser ? nil : message,
                    expected: snapshot
                ), !Task.isCancelled, webView != nil, snapshotTurnsByID[turnID] == snapshot {
                    StoryHostLiveBridgeState.shared.publish(sessionID: parent.sessionID, original: snapshot, updated: saved)
                }
            }
        }

        private func applyInjectPrompts(_ items: [[String: Any]]) {
            let parsed: [StoryHostPromptInjection] = items.compactMap { raw in
                guard let id = (raw["id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !id.isEmpty,
                      let content = raw["content"] as? String else { return nil }
                let role = (raw["role"] as? String) ?? "system"
                let position = (raw["position"] as? String) ?? "before_prompt"
                let depth = (raw["depth"] as? Int) ?? (raw["depth"] as? NSNumber)?.intValue ?? 0
                let order = (raw["order"] as? Int) ?? (raw["order"] as? NSNumber)?.intValue ?? 0
                return StoryHostPromptInjection(
                    id: id,
                    role: role,
                    content: content,
                    position: position,
                    depth: depth,
                    order: order
                )
            }
            if !parsed.isEmpty {
                StoryHostPromptInjectionStore.upsert(parsed, sessionID: parent.sessionID)
            }
        }

        private func requestPreset(_ name: String, from page: WKWebView) async -> Bool {
            guard let service = parent.service, let speaker = projectedSpeaker,
                  speaker.id == parent.sessionID, webView === page else { return false }
            let versionID = currentVersion.summary.id
            let taskID = parent.task.id
            guard versionID == mountedSelection || versionID == "custom-task" || versionID == "tavern-script",
                  let catalog = try? await service.store.storyPresets(),
                  !Task.isCancelled, webView === page, closeTask == nil, parent.task.id == taskID,
                  parent.version.summary.id == versionID, projectedSpeaker?.id == speaker.id,
                  let target = StoryPresetSwitchRequest.resolve(name, in: catalog) else { return false }
            let request = StoryPresetSwitchRequest(sessionID: speaker.id, sessionPresetID: speaker.presetID,
                                                   sourceID: mountedSelection, target: target)
            guard request.isCurrent() else { return false }
            if target.id == mountedSelection { return currentVersion.summary == target }
            _ = StoryPresetSwitchCenter.shared.propose(
                request, automatic: false, stopping: false, manualPage: switchOwner
            ) { [weak self, weak page] in
                guard let self, let page else { return false }
                return self.webView === page && self.closeTask == nil && self.newestWrite == nil &&
                    self.parent.sessionID == request.sessionID && self.parent.task.id == taskID &&
                    self.parent.version.summary.id == versionID && self.operations.isEmpty
            }
            return false
        }

        private func resolveHostCallRaw(callId: String, rawJSON: String, error: String?) async {
            guard let webView, !Task.isCancelled else { return }
            let callIdJSON = Self.jsonLiteral(callId)
            let errorJSON = error.map { Self.jsonLiteral($0) } ?? "null"
            let js = "window.__stResolveHostCall && window.__stResolveHostCall(\(callIdJSON), \(rawJSON), \(errorJSON)); void 0;"
            _ = try? await webView.evaluateJavaScript(js)
        }

        private func applySetProps(targetName: String, props: [String: Any]) async {
            guard let service = parent.service else { return }
            var updated = currentVersion
            // XBTasks.setProps resolves the name in the page and sends the ID.
            guard let idx = updated.scheduledTasks.firstIndex(where: { $0.id == targetName }) else {
                return
            }
            Self.mergeJSProps(props, into: &updated.scheduledTasks[idx])
            guard updated != currentVersion else { return }
            do {
                let saved = try await service.editStoryPreset(updated, replacing: currentVersion)
                guard webView != nil, !Task.isCancelled else { return }
                currentVersion = saved
                parent.onVersionUpdated(saved)
                parent.onNotice("已同步「\(updated.scheduledTasks[idx].name)」配置。")
            } catch {
                guard webView != nil, !Task.isCancelled else { return }
                parent.onNotice("保存任务属性失败：\(error.localizedDescription)")
            }
        }

        static func mergeTaskSettings(_ rows: [[String: Any]], into tasks: inout [StoryPresetScheduledTask]) {
            let byID = Dictionary(grouping: tasks.indices) { tasks[$0].id }
            for row in rows where (row["scope"] as? String ?? "preset") == "preset" {
                let matches: [Int]
                if let id = row["id"] as? String, !id.isEmpty {
                    matches = byID[id] ?? []
                } else {
                    // Older save-all rows sometimes supplied only the name.
                    guard let name = row["name"] as? String, !name.isEmpty else { continue }
                    matches = tasks.indices.filter { tasks[$0].name == name }
                }
                guard matches.count == 1, let index = matches.first else { continue }
                mergeJSProps(row, into: &tasks[index])
            }
        }

        private func applySaveAllTasks(_ tasksArray: [[String: Any]]) async {
            guard let service = parent.service else { return }
            var updated = currentVersion
            Self.mergeTaskSettings(tasksArray, into: &updated.scheduledTasks)
            guard currentVersion != updated else { return }
            do {
                let saved = try await service.editStoryPreset(updated, replacing: currentVersion)
                guard webView != nil, !Task.isCancelled else { return }
                currentVersion = saved
                parent.onVersionUpdated(saved)
                parent.onNotice("已保存脚本面板配置。")
            } catch {
                guard webView != nil, !Task.isCancelled else { return }
                parent.onNotice("保存配置失败：\(error.localizedDescription)")
            }
        }

        private func applySyncPresetEntries(order: [[String: Any]], prompts: [[String: Any]],
                                            extensionChanges: Any? = nil, confirm: Bool = false) async -> Bool {
            guard let service = parent.service else { return false }
            do {
                let original = currentVersion
                let updated = try StoryTavernPresetWrite.applying(to: original, order: order, prompts: prompts,
                                                                 extensionChanges: extensionChanges)
                guard updated != original || confirm else { return true }
                let saved = try await StoryTavernPresetWrite.persist(updated, replacing: original, service: service)
                guard webView != nil, !Task.isCancelled else { return false }
                guard updated != original else { return true }
                currentVersion = saved
                parent.onVersionUpdated(saved)
                parent.onNotice("已同步当前预设。")
                return true
            } catch {
                guard webView != nil, !Task.isCancelled else { return false }
                parent.onNotice("同步预设条目失败：\(error.localizedDescription)")
                return false
            }
        }

        private func applyReplaceVariables(_ rawVars: [String: Any]) async {
            guard let service = parent.service else { return }
            var normalized: [String: String] = [:]
            for (key, value) in rawVars {
                if let str = value as? String {
                    normalized[key] = str
                } else if let num = value as? NSNumber {
                    normalized[key] = num.stringValue
                } else if JSONSerialization.isValidJSONObject(value),
                          let data = try? JSONSerialization.data(withJSONObject: value),
                          let str = String(data: data, encoding: .utf8) {
                    normalized[key] = str
                }
            }
            do {
                try await service.importStoryVariables(
                    StoryVariableSnapshot(sessionID: parent.sessionID, values: normalized)
                )
                guard webView != nil, !Task.isCancelled else { return }
                currentVariables = normalized
                parent.onVariablesUpdated(normalized)
            } catch {
                guard webView != nil, !Task.isCancelled else { return }
                parent.onNotice("更新变量失败：\(error.localizedDescription)")
            }
        }

        private func taskTransport(_ config: StoryModelConfiguration, callID: String?,
                                   source: StoryHostModelApproval.Source) -> StoryModelTransport {
            let sessionID = parent.sessionID
            let owner = parent.task.id
            let presetID = currentVersion.summary.id
            return StoryHostModelApproval.transport(configuration: config, sessionID: sessionID, interactive: true,
                                                     recheckBinding: { [weak self] in
                guard let self else { throw StoryHostGenerationRequest.Failure.target }
                if case let .template(task, scope) = source {
                    try await StoryHostModelApproval.recheckTemplate(task, scope: scope, presetID: presetID,
                        sessionID: sessionID, service: self.parent.service, approved: config, automatic: false)
                }
                guard self.webView != nil, self.parent.sessionID == sessionID, self.parent.task.id == owner,
                      self.currentVersion.summary.id == presetID else {
                    throw StoryHostGenerationRequest.Failure.target
                }
                guard case let .raw(request) = source else { return }
                try request.recheckBinding(
                    approved: config, current: self.generationModel(for: request),
                    allowCustomEndpoint: self.externalAllowedOnBoot && StoryPluginBridgeSettings.allowsExternalNetwork()
                )
            }) {
                [weak self] text, streaming in
                guard let callID else { return }
                await self?.taskProgress(callID, text: text, streaming: streaming, sessionID: sessionID, owner: owner)
            }
        }

        private func taskProgress(_ callID: String, text: String, streaming: Bool, sessionID: UUID, owner: String) {
            guard !Task.isCancelled, let webView, parent.sessionID == sessionID, parent.task.id == owner else { return }
            let args = StoryTavernBrowserRuntime.payload([callID, text, streaming] as [Any])
            webView.evaluateJavaScript("window.__yjTaskProgress?.(...\(args)); void 0;", completionHandler: nil)
        }

        private func generationModel(for request: StoryHostGenerationRequest) throws -> StoryModelConfiguration {
            let task: StoryPresetScheduledTask
            if request.taskID.isEmpty || request.taskID == parent.task.id {
                task = parent.task
            } else if !request.checksBinding,
                      let selected = StoryTavernBrowserRuntime.task(request.taskID, scope: request.scope,
                                                                   preset: currentVersion, sessionID: parent.sessionID) {
                task = selected
            } else {
                throw StoryTavernBrowserRuntime.ConfigurationError.unavailable
            }
            return try StoryTavernBrowserRuntime.approvedProfile(for: task, automatic: false)
        }

        private func handleGenerateRaw(callId: String, message: [String: Any]) async {
            guard let service = parent.service else {
                await resolveHostCall(callId: callId, result: nil, error: "服务不可用")
                return
            }
            let sessionID = parent.sessionID, owner = parent.task.id
            parent.onRunningChanged(true)
            defer {
                if webView != nil, parent.sessionID == sessionID, parent.task.id == owner { parent.onRunningChanged(false) }
            }
            do {
                let request = try StoryHostGenerationRequest(message)
                let config = try generationModel(for: request)
                let output = try await request.perform(
                    service: service, sessionID: sessionID, transport: taskTransport(config, callID: callId, source: .raw(request)),
                    allowCustomEndpoint: externalAllowedOnBoot && StoryPluginBridgeSettings.allowsExternalNetwork()
                )
                guard !Task.isCancelled, webView != nil, parent.sessionID == sessionID, parent.task.id == owner else { return }
                await resolveHostCall(callId: callId, result: output, error: nil)
            } catch {
                guard !Task.isCancelled, webView != nil, parent.sessionID == sessionID, parent.task.id == owner else { return }
                let safe = error is StoryTavernBrowserRuntime.ConfigurationError
                    ? "请先在任务中绑定本机模型并核对授权。"
                    : (error as? StoryHostGenerationRequest.Failure)?.errorDescription ?? StoryAuxiliaryModelFailure.safeMessage(for: error)
                parent.onNotice(safe)
                await resolveHostCall(callId: callId, result: nil, error: safe)
            }
        }

        private func resolveHostCall(callId: String, result: String?, error: String?) async {
            guard let webView else { return }
            let callIdJSON = Self.jsonLiteral(callId)
            let resultJSON = result.map { Self.jsonLiteral($0) } ?? "null"
            let errorJSON = error.map { Self.jsonLiteral($0) } ?? "null"
            let js = "window.__stResolveHostCall && window.__stResolveHostCall(\(callIdJSON), \(resultJSON), \(errorJSON));"
            _ = try? await webView.evaluateJavaScript(js)
        }

        private func triggerManualRun(targetName: String, scope: String, callId: String? = nil) async {
            guard let service = parent.service else {
                if let callId, !callId.isEmpty {
                    await resolveHostCall(callId: callId, result: nil, error: "服务不可用")
                }
                return
            }
            guard let resolvedTask = StoryTavernBrowserRuntime.task(targetName, scope: scope, preset: currentVersion, sessionID: parent.sessionID),
                  !resolvedTask.disabled, !resolvedTask.usesBrowserHost, !resolvedTask.scaffold.isEmpty,
                  !resolvedTask.requiresModelBinding || resolvedTask.assignedProfileID != nil else {
                if let callId { await resolveHostCall(callId: callId, result: nil, error: "任务不可用或尚未绑定模型") }
                return
            }
            parent.onRunningChanged(true)
            parent.onNotice("正在运行「\(resolvedTask.name)」…")
            defer { if webView != nil { parent.onRunningChanged(false) } }
            do {
                let extracted: [String: String]
                let config = try StoryTavernBrowserRuntime.approvedProfile(for: resolvedTask, automatic: false)
                let transport = taskTransport(config, callID: callId, source: .template(resolvedTask, scope: scope))
                if scope == "preset" {
                    extracted = try await service.runStoryPresetScheduledTask(
                        sessionID: parent.sessionID, taskID: resolvedTask.id, presetID: currentVersion.summary.id,
                        transport: transport
                    )
                } else {
                    extracted = try await service.runStoryCustomScheduledTask(sessionID: parent.sessionID,
                                                                              task: resolvedTask, transport: transport)
                }
                let latestVars = try await service.storyTavernVariables(sessionID: parent.sessionID)
                currentVariables = latestVars
                parent.onVariablesUpdated(latestVars)
                let summary = extracted.isEmpty
                    ? "「\(resolvedTask.name)」运行完成。"
                    : "「\(resolvedTask.name)」已更新 \(extracted.count) 项变量。"
                parent.onNotice(summary)
                if let callId, !callId.isEmpty {
                    await resolveHostCall(callId: callId, result: summary, error: nil)
                }
            } catch {
                parent.onNotice("运行「\(resolvedTask.name)」失败：\(error.localizedDescription)")
                if let callId, !callId.isEmpty {
                    await resolveHostCall(callId: callId, result: nil, error: error.localizedDescription)
                }
            }
        }

        static func stripTaskJSTag(from commands: String) -> String {
            var result = commands.trimmingCharacters(in: .whitespacesAndNewlines)
            if let range = result.range(of: "<<taskjs>>", options: [.caseInsensitive]) {
                result = String(result[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let endRange = result.range(of: "<</taskjs>>", options: [.caseInsensitive, .backwards]) {
                result = String(result[..<endRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return result
        }

        static func rewriteRelativeImports(in source: String) -> String {
            StoryTavernRemoteInstaller.rewriteScriptImports(in: source)
        }

        static func mergeJSProps(_ props: [String: Any], into task: inout StoryPresetScheduledTask) {
            // Neither setProps nor the older save-all API is a local permission grant.
            // In particular a JS edit to a native prompt must not start a paid job.
            guard !task.disabled else { return }
            let original = task
            defer {
                if !original.autoEnabled || task.disabled { task.autoEnabled = false }
                if task != original, !task.usesBrowserHost, !task.scaffold.isEmpty {
                    task.autoEnabled = false
                    task.automaticModelCallsAllowed = false
                }
            }
            if props["disabled"] as? Bool == true { task.disabled = true }
            if props["autoEnabled"] as? Bool == false { task.autoEnabled = false }
            if let interval = props["interval"] as? Int {
                task.interval = max(0, interval)
            } else if let intervalNum = props["interval"] as? NSNumber {
                task.interval = max(0, intervalNum.intValue)
            }
            if let floorType = props["floorType"] as? String {
                task.floorType = floorType
            }
            if let triggerTiming = props["triggerTiming"] as? String {
                task.triggerTiming = triggerTiming
            }
            if let buttonActivated = props["buttonActivated"] as? Bool {
                task.buttonActivated = buttonActivated
            }
            let box = (props["x"] as? [String: Any])?["LittleWhiteBox"] as? [String: Any]
                ?? (props["LittleWhiteBox"] as? [String: Any])
                ?? props
            if box["autoEnabled"] as? Bool == false { task.autoEnabled = false }
            if let extractRegex = box["extractRegex"] as? String {
                task.extractRegex = extractRegex
            }
            if let tpl = (box["tpl"] as? [String: Any]) ?? (box["tplRaw"] as? [String: Any]) {
                if let depth = tpl["historyDepth"] as? Int {
                    task.historyDepth = depth
                } else if let depthNum = tpl["historyDepth"] as? NSNumber {
                    task.historyDepth = depthNum.intValue
                }
                if let includeWI = tpl["includeWorldInfo"] as? Bool {
                    task.includeWorldInfo = includeWI
                }
                if let specialIdx = tpl["specialIndex"] as? Int {
                    task.specialIndex = specialIdx
                } else if let specialIdxNum = tpl["specialIndex"] as? NSNumber {
                    task.specialIndex = specialIdxNum.intValue
                } else if tpl["specialIndex"] is NSNull {
                    task.specialIndex = nil
                }
                if let specialRole = tpl["specialRoleType"] as? String {
                    task.specialRoleType = specialRole
                } else if tpl["specialRoleType"] is NSNull {
                    task.specialRoleType = nil
                }
                if let rawScaffold = tpl["scaffold"] as? [[String: Any]] {
                    task.scaffold = rawScaffold.compactMap { item in
                        guard let text = item["text"] as? String else { return nil }
                        let role = (item["role"] as? String) ?? "user"
                        return StoryPresetTaskMessage(role: role, text: text)
                    }
                }
            }
            if let pref = box["userPref"] as? [String: Any] {
                if let enabled = pref["enabled"] as? Bool {
                    task.userPrefEnabled = enabled
                }
                if let text = pref["text"] as? String {
                    task.userPrefText = text
                }
                if let role = pref["role"] as? String {
                    task.userPrefRole = role
                }
                if let before = pref["before"] as? String {
                    task.userPrefBefore = before
                }
                if let after = pref["after"] as? String {
                    task.userPrefAfter = after
                }
                if let insertAt = pref["insertAt"] as? Int {
                    task.userPrefInsertAt = insertAt
                } else if let insertAtNum = pref["insertAt"] as? NSNumber {
                    task.userPrefInsertAt = insertAtNum.intValue
                } else if pref["insertAt"] is NSNull {
                    task.userPrefInsertAt = nil
                }
            }
            if let clean = box["clean"] as? [String: Any] {
                if let anchors = clean["anchors"] as? [String] {
                    task.cleanAnchors = anchors
                }
                if let blockTags = clean["blockTags"] as? [String] {
                    task.cleanBlockTags = blockTags
                }
                if let stripComments = clean["stripComments"] as? Bool {
                    task.cleanStripComments = stripComments
                }
            }
            if let archive = box["archiveCall"] as? [String: Any] {
                if let enabled = archive["enabled"] as? Bool {
                    task.archiveCallEnabled = enabled
                }
                if let autoSync = archive["autoSync"] as? Bool {
                    task.archiveAutoSync = autoSync
                }
                if let entries = archive["entries"] as? [String: [String: Any]] {
                    var parsedEntries = task.archiveEntries
                    for (key, dict) in entries {
                        let existing = parsedEntries[key]
                        let enabled = (dict["enabled"] as? Bool) ?? existing?.enabled ?? false
                        let position = (dict["position"] as? String) ?? existing?.position ?? "at_depth"
                        let role = (dict["role"] as? String) ?? existing?.role ?? "system"
                        let order = (dict["order"] as? Int) ?? (dict["order"] as? NSNumber)?.intValue ?? existing?.order ?? 100
                        let depth = (dict["depth"] as? Int) ?? (dict["depth"] as? NSNumber)?.intValue ?? existing?.depth ?? 4
                        let probability = (dict["probability"] as? Int) ?? (dict["probability"] as? NSNumber)?.intValue ?? existing?.probability ?? 100
                        parsedEntries[key] = StoryPresetTaskArchiveRule(
                            enabled: enabled,
                            position: position,
                            role: role,
                            order: order,
                            depth: depth,
                            probability: probability
                        )
                    }
                    task.archiveEntries = parsedEntries
                }
            }
        }

        static func serializeTasksForJS(_ preset: StoryPresetVersion, sessionID: UUID,
                                        allowTaskBodies: Bool = true,
                                        scriptState: [String: [String: Any]]? = nil,
                                        helperPage: StoryHelperGzipPage? = nil,
                                        sources: StoryTavernBrowserRuntime.ScriptSources? = nil) -> String {
            let tasks = StoryTavernHostPlan.entries(preset: preset, sessionID: sessionID)
            sources?.tasks = allowTaskBodies ? tasks.map { ($0.task.id, $0.scope) } : []
            let stored = scriptState ?? StoryTavernScriptState.load(sessionID)
            let objects: [[String: Any]] = tasks.map { entry in
                let t = entry.task
                if !allowTaskBodies || t.disabled {
                    var blocked: [String: Any] = [
                        "id": t.id, "scope": entry.scope, "name": t.name, "disabled": true,
                        "commands": "", "autoRuns": false, "autoEnabled": false
                    ]
                    if let raw = t.helperScriptJSON {
                        let id = StoryTavernHostData.object(raw)["id"] as? String ?? t.id
                        blocked["helper"] = ["id": id, "name": t.name, "enabled": false] as [String: Any]
                    }
                    return blocked
                }
                let scaffoldArr: [[String: Any]] = t.scaffold.map { ["role": $0.role, "text": $0.text] }
                let tplDict: [String: Any] = [
                    "scaffold": scaffoldArr,
                    "historyDepth": t.historyDepth ?? 5,
                    "includeWorldInfo": t.includeWorldInfo,
                    "specialIndex": t.specialIndex.map { $0 as Any } ?? NSNull(),
                    "specialRoleType": t.specialRoleType.map { $0 as Any } ?? NSNull()
                ]
                let prefDict: [String: Any] = [
                    "enabled": t.userPrefEnabled,
                    "role": t.userPrefRole,
                    "before": t.userPrefBefore,
                    "after": t.userPrefAfter,
                    "insertAt": t.userPrefInsertAt.map { $0 as Any } ?? NSNull(),
                    "text": t.userPrefText
                ]
                let cleanDict: [String: Any] = [
                    "anchors": t.cleanAnchors,
                    "blockTags": t.cleanBlockTags,
                    "stripComments": t.cleanStripComments
                ]
                var archiveEntriesDict: [String: [String: Any]] = [:]
                for (key, rule) in t.archiveEntries {
                    archiveEntriesDict[key] = [
                        "enabled": rule.enabled,
                        "position": rule.position,
                        "role": rule.role,
                        "order": rule.order,
                        "depth": rule.depth,
                        "probability": rule.probability
                    ]
                }
                let archiveCallDict: [String: Any] = [
                    "enabled": t.archiveCallEnabled,
                    "autoSync": t.archiveAutoSync,
                    "entries": archiveEntriesDict
                ]
                var ext = StoryTavernHostData.object(t.taskExtensionJSON)
                var lwbDict = ext["LittleWhiteBox"] as? [String: Any] ?? [:]
                let genDict = lwbDict["gen"] as? [String: Any] ?? [:]
                let apiDict: [String: Any]
                var modelBinding: [String: String]?
                if let profileID = t.assignedProfileID,
                   let config = try? StoryModelVault.loadConfiguration(forProfileID: profileID) {
                    apiDict = ["url": "/api/backends/chat-completions/generate", "model": config.model]
                    if t.automaticModelCallsAllowed {
                        modelBinding = StoryHostGenerationRequest.modelBinding(for: config)
                    }
                } else { apiDict = [:] }
                let templateRaw = lwbDict["tplRaw"] as? [String: Any] ?? tplDict
                let fields: [String: Any] = [
                    "autoEnabled": t.autoEnabled,
                    "extractRegex": t.extractRegex,
                    "tpl": tplDict,
                    "tplRaw": templateRaw,
                    "userPref": prefDict,
                    "clean": cleanDict,
                    "archiveCall": archiveCallDict,
                    "gen": genDict,
                    "api": apiDict
                ]
                lwbDict.merge(fields) { _, value in value }
                ext["LittleWhiteBox"] = lwbDict
                ext["presetStart"] = t.presetStart
                var row: [String: Any] = [
                    "id": t.id, "scope": entry.scope, "presetStart": t.presetStart,
                    "autoRuns": entry.autoRuns,
                    "requiresModelBinding": t.requiresModelBinding,
                    "automaticModelCallsAllowed": t.automaticModelCallsAllowed,
                    "hasModel": t.assignedProfileID != nil,
                    "name": t.name,
                    "commands": t.commands,
                    "interval": t.interval,
                    "floorType": t.floorType,
                    "triggerTiming": t.triggerTiming,
                    "disabled": t.disabled,
                    "buttonActivated": t.buttonActivated,
                    "autoEnabled": t.autoEnabled,
                    "extractRegex": t.extractRegex,
                    "tpl": tplDict,
                    "tplRaw": templateRaw,
                    "userPref": prefDict,
                    "clean": cleanDict,
                    "archiveCall": archiveCallDict,
                    "gen": genDict,
                    "api": apiDict,
                    "x": ext,
                    "LittleWhiteBox": lwbDict
                ]
                row["modelBinding"] = modelBinding
                if let raw = t.helperScriptJSON {
                    let metadata = StoryTavernHostData.object(raw)
                    row["helper"] = metadata
                    let id = metadata["id"] as? String ?? t.id
                    row["savedData"] = stored[StoryTavernBrowserRuntime.variableKey(preset: preset, scope: entry.scope, id: id)]
                }
                if t.usesBrowserHost && t.commands.contains("import") {
                    let input = stripTaskJSTag(from: t.commands)
                    let output = rewriteRelativeImports(in: input)
                    if output != input { row["browserSource"] = output }
                }
                if let helperPage, t.helperScriptJSON != nil, t.commands.contains("H4sI"),
                   t.commands.contains("DecompressionStream") {
                    let source = row["browserSource"] as? String ?? stripTaskJSTag(from: t.commands)
                    helperPage.mount(entry, preset: preset.summary.id, source: source)
                }
                return row
            }
            return StoryTavernBrowserRuntime.payload(objects)
        }

        static func inferModelMetadata(modelName: String?) -> (source: String, model: String) {
            let trimmed = (modelName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = trimmed.lowercased()
            if lower.contains("gemini") {
                return ("makersuite", trimmed)
            } else if lower.contains("claude") {
                return ("claude", trimmed)
            } else {
                return ("openai", trimmed)
            }
        }

        private static func escapeHTMLAttribute(_ raw: String) -> String {
            raw
                .replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
        }

        static func hiddenModelControlsHTML(modelName: String?) -> String {
            let meta = inferModelMetadata(modelName: modelName)
            let source = escapeHTMLAttribute(meta.source)
            let model = escapeHTMLAttribute(meta.model)
            return """
            <div style="display:none" aria-hidden="true">
              <select id="chat_completion_source"><option value="\(source)" selected>\(source)</option></select>
              <select id="model_openai_select"><option value="\(model)" selected>\(model)</option></select>
              <select id="model_google_select"><option value="\(model)" selected>\(model)</option></select>
              <select id="model_claude_select"><option value="\(model)" selected>\(model)</option></select>
              <input id="custom_model_id" value="\(model)" />
            </div>
            """
        }

        static func mergedPresetEntries(
            existing: [StoryPresetEntry],
            order: [[String: Any]],
            prompts: [[String: Any]]
        ) -> (entries: [StoryPresetEntry], changed: Bool) {
            let builtinSlotIDs: Set<String> = [
                "chatHistory", "dialogueExamples", "personaDescription",
                "charDescription", "charPersonality", "scenario",
                "worldInfoBefore", "worldInfoAfter", "main", "nsfw", "jailbreak"
            ]
            let validRoles: Set<String> = ["system", "user", "assistant"]

            var existingByID: [String: StoryPresetEntry] = [:]
            for entry in existing {
                existingByID[entry.identifier] = entry
            }

            var promptByID: [String: [String: Any]] = [:]
            var promptIDOrder: [String] = []
            for item in prompts {
                guard let id = (item["identifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !id.isEmpty else { continue }
                promptByID[id] = item
                promptIDOrder.append(id)
            }

            var orderEnabledByID: [String: Bool] = [:]
            var orderedIDs: [String] = []
            var seenOrderIDs = Set<String>()
            for item in order {
                guard let id = (item["identifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !id.isEmpty else { continue }
                if let enabled = item["enabled"] as? Bool {
                    orderEnabledByID[id] = enabled
                }
                if seenOrderIDs.insert(id).inserted {
                    orderedIDs.append(id)
                }
            }

            guard !promptByID.isEmpty || !orderEnabledByID.isEmpty || !orderedIDs.isEmpty else {
                return (existing, false)
            }

            func buildEntry(for id: String) -> StoryPresetEntry? {
                let old = existingByID[id]
                let raw = promptByID[id]
                guard old != nil || raw != nil else { return nil }

                let name = (raw?["name"] as? String) ?? old?.name ?? id
                let rawRole = (raw?["role"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let role = (rawRole != nil && validRoles.contains(rawRole!)) ? rawRole! : (old?.role ?? "system")
                let content = (raw?["content"] as? String) ?? old?.content ?? ""
                // Tavern marks built-in placeholders (including world info)
                // as well as history. Only chatHistory is the history slot.
                let isHistory = id == "chatHistory"

                let rawPos = (raw?["injection_position"] as? Int) ?? (raw?["injection_position"] as? NSNumber)?.intValue
                let injectionPosition = (rawPos == 0 || rawPos == 1) ? rawPos! : (old?.injectionPosition ?? 0)

                let rawDepth = (raw?["injection_depth"] as? Int) ?? (raw?["injection_depth"] as? NSNumber)?.intValue
                let injectionDepth = (rawDepth != nil && rawDepth! >= 0) ? rawDepth! : (old?.injectionDepth ?? 0)

                let rawOrder = (raw?["injection_order"] as? Int) ?? (raw?["injection_order"] as? NSNumber)?.intValue
                let injectionOrder = rawOrder ?? old?.injectionOrder ?? 100

                var enabled = orderEnabledByID[id] ?? (raw?["enabled"] as? Bool) ?? old?.enabled ?? false
                if !isHistory && !builtinSlotIDs.contains(id) && content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    enabled = false
                }

                let injectionTriggers = (raw?["injection_trigger"] as? [String]) ?? old?.injectionTriggers ?? []

                return StoryPresetEntry(
                    identifier: id,
                    name: name,
                    role: role,
                    enabled: enabled,
                    content: content,
                    isHistory: isHistory,
                    injectionPosition: injectionPosition,
                    injectionDepth: injectionDepth,
                    injectionOrder: injectionOrder,
                    isBuiltinSlot: old?.isBuiltinSlot,
                    injectionTriggers: injectionTriggers,
                    menuGroup: old?.menuGroup,
                    menuLabel: old?.menuLabel,
                    isRadioMenu: old?.isRadioMenu ?? false,
                    forbidOverrides: old?.forbidOverrides ?? false
                )
            }

            var result: [StoryPresetEntry] = []
            var emitted = Set<String>()
            if !orderedIDs.isEmpty {
                for id in orderedIDs {
                    if let entry = buildEntry(for: id), emitted.insert(id).inserted {
                        result.append(entry)
                    }
                }
            }
            for id in promptIDOrder where !emitted.contains(id) {
                if let created = buildEntry(for: id), emitted.insert(id).inserted {
                    result.append(created)
                }
            }
            for entry in existing where !emitted.contains(entry.identifier) { result.append(entry) }

            let changed = result != existing
            return (result, changed)
        }

        static func jQueryShimJS() -> String {
            return """
            (function setupJQueryShim() {
              window.__yjActivateTavernUI?.();
              // Only projected rows from the current page enter this read-only view.
              const domReady = document.readyState === 'loading' ?
                new Promise(resolve=>document.addEventListener('DOMContentLoaded',()=>resolve(),{once:true})) :
                Promise.resolve();
              window.__yjHostDOMReady=domReady;
              window.__yjFlushDocumentReady=()=>{
                // A user-supplied jQuery has its own ready queue. Enqueue the
                // barrier behind the synchronous part of the extension callbacks.
                const jq=window.jQuery;
                return typeof jq==='function' && typeof jq.fn?.jquery==='string'
                  ? new Promise(resolve=>jq(()=>resolve())) : domReady;
              };
              const projected=new Map();
              let mounted=null,active=null,controls=[],observer=null,lastMarked=null;
              const node=(tag,cls,parent)=>{
                const item=document.createElement(tag);
                if(cls)item.className=cls;
                if(parent)parent.appendChild(item);
                return item;
              };
              function toolSelection(){
                const bar=document.getElementById('yj-message-tools');
                if (!bar || !mounted) return;
                controls=Array.from(projected.values()).filter(record=>record.buttons.childElementCount>0 &&
                  record.el.parentElement===mounted).sort((a,b)=>a.index-b.index);
                const target=controls.includes(active)?active:controls[controls.length-1];
                if(active!==target)active?.el.removeAttribute('data-yj-selected');
                active=target;
                bar.hidden=!active;
                if(!active)return;
                active.el.setAttribute('data-yj-selected','true');
                const label=document.getElementById('yj-message-label');
                if(label)label.textContent='#'+active.index+' '+active.name.textContent;
                const index=controls.indexOf(active);
                document.getElementById('yj-previous-message').disabled=index===0;
                document.getElementById('yj-next-message').disabled=index===controls.length-1;
              }
              function chooseTools(offset){
                const next=controls[controls.indexOf(active)+offset];
                if(!next)return;
                active?.el.removeAttribute('data-yj-selected');
                active=next;
                toolSelection();
              }
              function mount(chat){
                if(chat===mounted)return;
                observer?.disconnect?.();
                projected.clear();
                active=null;
                mounted=chat;
                document.getElementById('yj-previous-message')?.addEventListener?.('click',()=>chooseTools(-1));
                document.getElementById('yj-next-message')?.addEventListener?.('click',()=>chooseTools(1));
                if(typeof MutationObserver==='function'){
                  observer=new MutationObserver(list=>{
                    if(list.some(mutation=>mutation.target.closest?.('.mes_buttons')))toolSelection();
                  });
                  observer.observe(chat,{childList:true,subtree:true});
                }
              }
              function makeRow(){
                const el=node('div','mes');
                const avatar=node('div','mesAvatarWrapper',el);
                const image=node('img','',node('div','avatar',avatar));
                const number=node('span','mesIDDisplay',avatar);
                const body=node('div','mes_block',el);
                const head=node('div','ch_name',body);
                const name=node('span','name_text',head);
                const buttons=node('div','mes_buttons',head);
                const text=node('div','mes_text',body);
                // Text is available for selectors, never reinterpreted as HTML.
                for(const part of [avatar,name,text])part.hidden=true;
                return {el,image,number,name,buttons,text};
              }
              function showSetting(id,value,checkbox=false){
                const holder=document.getElementById('yj-current-settings');
                if(!holder)return;
                let field=document.getElementById(id);
                if(value==null){if(field?.parentElement===holder)field.remove();return;}
                if(field && field.parentElement!==holder)return;
                if(!field){
                  field=node(checkbox?'input':'select','',holder);
                  field.id=id;
                  field.disabled=true;
                  if(checkbox)field.type='checkbox';
                  else node('option','',field);
                }
                if(checkbox)field.checked=!!value;
                else {
                  field.firstElementChild.textContent=String(value);
                  field.firstElementChild.value=String(value);
                  field.value=String(value);
                }
              }
              function syncSettings(){
                const context=window.SillyTavern?.getContext?.();
                if(!context)return;
                showSetting('settings_preset_openai',context.getLoadedPresetName?.() || context.getPresetManager?.()?.getCurrentPresetName?.());
                showSetting('function_calling',context.isToolCallingSupported?.(),true);
                showSetting('custom_prompt_post_processing',window.__stOpenAIModule?.oai_settings?.custom_prompt_post_processing);
              }
              const rowKey=(row,i)=>JSON.stringify([row.turn_id ?? i,!!row.is_user,!!row.is_hearing_projection,row.swipe_id ?? 0]);
              function showText(record,value){
                if(record.value===value)return;
                record.text.textContent=value;
                record.value=value;
              }
              window.__yjSyncChatDOM=(rows,edited)=>{
                const chat=document.getElementById?.('chat');
                if(!chat?.insertBefore || !document.createElement || !Array.isArray(rows))return;
                mount(chat);
                // The text setter already knows the changed floor. Update it
                // before its event, retaining buttons and the listener's DOM.
                const changed=Number.isInteger(edited)?rows[edited]:null;
                if(changed && projected.size===rows.length && !changed.is_system && !changed.is_hidden && !changed.hidden){
                  const record=projected.get(rowKey(changed,edited));
                  const value=changed.mes ?? changed.message;
                  if(record?.index===edited && record.el.parentElement===chat && typeof value==='string'){
                    showText(record,value);
                    return;
                  }
                }
                syncSettings();
                const api=window.SillyTavern?.getContext?.();
                const keep=new Set();
                let previous=null;
                for(let i=0;i<rows.length;i++){
                  const row=rows[i];
                  if(!row || row.is_system || row.is_hidden || row.hidden)continue;
                  const value=row.mes ?? row.message;
                  // Existing blank or attachment-only rows still own a mesid.
                  if(typeof value!=='string')continue;
                  const user=!!row.is_user, who=String(row.name ?? '');
                  const key=rowKey(row,i);
                  if(keep.has(key))continue;
                  keep.add(key);
                  let record=projected.get(key);
                  if(!record){record=makeRow();projected.set(key,record);}
                  const {el,image,number,name}=record;
                  if(record.index!==i){
                    el.setAttribute('mesid',String(i));
                    el.setAttribute('is_user',String(user));
                    el.setAttribute('is_system','false');
                    el.setAttribute('swipeid',String(row.swipe_id ?? 0));
                    number.textContent='#'+i;
                    record.index=i;
                  }
                  if(name.textContent!==who){
                    name.textContent=who;
                    el.setAttribute('ch_name',who);
                    image.alt=who;
                  }
                  if(typeof api?.getThumbnailUrl==='function') {
                    const icon=api.getThumbnailUrl(user?'persona':'avatar',row.original_avatar);
                    if(icon && record.icon!==icon) {image.setAttribute('src',icon);record.icon=icon;}
                  }
                  showText(record,value);
                  const target=previous?previous.nextElementSibling:chat.firstElementChild;
                  if(el!==target)chat.insertBefore(el,target || null);
                  previous=el;
                }
                if(lastMarked!==previous){
                  lastMarked?.classList.remove('last_mes');
                  previous?.classList.add('last_mes');
                  lastMarked=previous;
                }
                for(const [key,record] of projected){
                  if(keep.has(key))continue;
                  record.text.textContent='';
                  record.name.textContent='';
                  record.el.remove();
                  projected.delete(key);
                }
                toolSelection();
              };
              domReady.then(()=>{
                if(document.head?.appendChild && document.createElement){
                  const style=node('style','',document.head);
                  document.fonts?.addEventListener?.('loadingerror',event=>{
                    if(Array.from(event.fontfaces || []).some(font=>font.family.includes('Font Awesome')))
                      document.documentElement.setAttribute('data-yj-icon-fallback','');
                  });
                  style.textContent=[
                    '#chat>.mes:not([data-yj-selected]), #chat .mes_text[hidden], #chat .mesAvatarWrapper[hidden], #chat .name_text[hidden],',
                    '#yj-message-tools[hidden], #user_avatar_block[hidden], #send_form>[hidden] {display:none!important}',
                    '#chat>.mes[data-yj-selected] .mes_buttons, #yj-message-tools:not([hidden]), #qr--bar .qr--buttons {display:flex;align-items:center;flex-wrap:wrap;gap:.5em}',
                    '#yj-message-tools {margin:1em 0 .5em} #yj-message-label {overflow-wrap:anywhere;flex:1;text-align:center}',
                    /* Keep the stock panel operable without the desktop theme or an icon font.
                       :where supplies defaults only. Extensions can still set their own palette. */
                    ':where(:root){--mainFontSize:1rem;--SmartThemeBodyColor:#eef1f8;--SmartThemeQuoteColor:#9ebaff;--SmartThemeEmColor:#c4cbe0;--SmartThemeBorderColor:#8892ac66;--SmartThemeBlurTintColor:#202533;--grey50:#a9b2c6;--grey5050a:#8993ab80}',
                    ':where(#extensions_settings,#extensions_settings2){accent-color:var(--SmartThemeQuoteColor);color-scheme:dark}',
                    ':is(#extensions_settings,#extensions_settings2) :is(input[type=radio],input[type=checkbox]):not(.sr-only){min-width:1.1em;min-height:1.1em;flex-shrink:0}',
                    ':is(#extensions_settings,#extensions_settings2) :has(>input[type=checkbox].peer.sr-only+label[for]:empty){position:relative;display:inline-flex;align-items:center;min-width:2.5rem;min-height:2rem;flex-shrink:0}',
                    ':is(#extensions_settings,#extensions_settings2) input[type=checkbox].peer.sr-only{position:absolute;width:1px;height:1px;clip-path:inset(50%)}',
                    ':is(#extensions_settings,#extensions_settings2) input[type=checkbox].peer.sr-only+label[for]:empty{display:block;position:relative;inset:auto;width:2.5rem;height:1.5rem;margin:0;border-radius:2rem;cursor:pointer;background:#677189;box-shadow:inset 0 0 0 1px #ffffff42}',
                    ':is(#extensions_settings,#extensions_settings2) input[type=checkbox].peer.sr-only+label[for]:empty:after{content:"";position:absolute;inset:0.1875rem auto auto 0.1875rem;transform:none;translate:none;width:1.125rem;height:1.125rem;border-radius:50%;background:white;box-shadow:0 1px 4px #0006}',
                    ':is(#extensions_settings,#extensions_settings2) input[type=checkbox].peer.sr-only:checked+label[for]:empty{background:var(--SmartThemeQuoteColor)}',
                    ':is(#extensions_settings,#extensions_settings2) input[type=checkbox].peer.sr-only:checked+label[for]:empty:after{left:1.1875rem;background:#142139}',
                    ':is(#extensions_settings,#extensions_settings2) input:focus-visible+label[for]{outline:2px solid currentColor;outline-offset:2px}',
                    ':is(#extensions_settings,#extensions_settings2) input:disabled+label[for]{opacity:.55;cursor:default}',
                    ':where(html:not(:has(style[data-yj-tavern="icons"])),html[data-yj-icon-fallback]) :where(#extensions_settings,#extensions_settings2) :where(.fa-toggle-on,.fa-toggle-off):empty:before{display:inline-block;min-width:2em;text-align:center;font:600 .85rem/1.8 -apple-system,sans-serif;border:1px solid currentColor;border-radius:1em;padding:0 .3em}',
                    ':where(html:not(:has(style[data-yj-tavern="icons"])),html[data-yj-icon-fallback]) :where(#extensions_settings,#extensions_settings2) :where(.fa-toggle-on):empty:before{content:"开";color:var(--SmartThemeQuoteColor)}',
                    ':where(html:not(:has(style[data-yj-tavern="icons"])),html[data-yj-icon-fallback]) :where(#extensions_settings,#extensions_settings2) :where(.fa-toggle-off):empty:before{content:"关";color:var(--grey50)}',
                    '#extensions_settings .inline-drawer, #extensions_settings2 .inline-drawer {border:1px solid #8885;border-radius:10px;margin:.6em 0;padding:.7em}',
                    '.inline-drawer-toggle {display:flex;align-items:center;justify-content:space-between;cursor:pointer}',
                    '.inline-drawer-content {display:none;padding-top:.5em} .inline-drawer-icon.down:empty:after {content:"⌄"}',
                    '.inline-drawer-icon.up:empty:after {content:"⌃"}',
                    '#chat .mes_buttons [title]:empty:after, #extensionsMenu [title]:empty:after {content:attr(title);font:inherit}',
                    '#chat .mes_buttons, #extensionsMenu .list-group-item {overflow-wrap:anywhere;cursor:pointer}',
                    '#extensions_settings :is(input,select,textarea), #extensions_settings2 :is(input,select,textarea) {max-width:100%;box-sizing:border-box}'
                  ].join(' ');
                }
                window.__yjSyncChatDOM(window.SillyTavern?.getContext?.()?.chat);
                document.getElementById?.('yj-current-settings')?.addEventListener?.('change',syncSettings);
                document.getElementById?.('send_form')?.addEventListener?.('submit',event=>event.preventDefault());
                document.addEventListener?.('click',event=>{
                  const toggle=event.target?.closest?.('.inline-drawer-toggle');
                  const drawer=toggle?.closest('.inline-drawer');
                  const content=drawer?.querySelector('.inline-drawer-content');
                  if(!toggle || !content || event.target?.closest?.('input,select,textarea,button,a'))return;
                  const before=content.style.display, hidden=content.hidden;
                  // Let an extension's own toggle win. ST normally supplies this handler.
                  queueMicrotask(()=>{
                    if(event.defaultPrevented || content.style.display!==before || content.hidden!==hidden)return;
                    const open=hidden || (window.getComputedStyle?.(content)?.display ?? before)==='none';
                    content.hidden=false;
                    content.style.display=open?'block':'none';
                    toggle.setAttribute('aria-expanded',String(open));
                    const icon=toggle.querySelector('.inline-drawer-icon');
                    icon?.classList.toggle('down',!open);
                    icon?.classList.toggle('up',open);
                    icon?.classList.toggle('fa-circle-chevron-down',!open);
                    icon?.classList.toggle('fa-circle-chevron-up',open);
                  });
                },true);
              });
              if (window.jQuery && window.$) return;
              // Fallback for classic extensions. A supplied jQuery takes precedence.
              const handlers=new WeakMap(), values=new WeakMap(), displays=new WeakMap();
              const list=s=>String(s||'').split(/\\s+/).filter(Boolean);
              const unique=array=>Array.from(new Set(array));
              function html(text){
                const template=document.createElement('template');
                template.innerHTML=text.trim();
                return Array.from(template.content.childNodes);
              }
              function nodes(value){
                if(value instanceof JQ)return value.els;
                if(value?.nodeType)return [value];
                if(typeof value==='string')return value.trim().startsWith('<')?html(value):[document.createTextNode(value)];
                if(value && typeof value.length==='number')return Array.from(value).flatMap(nodes);
                return [];
              }
              function visible(el){
                return !el.hidden && el.style?.display!=='none' && (!el.getClientRects || !!el.getClientRects().length);
              }
              function select(selector,root){
                const tail=selector.match(/:(visible|hidden|first|last|eq\\((-?\\d+)\\))$/);
                const query=tail?selector.slice(0,tail.index)||'*':selector;
                let rows;
                try {rows=Array.from(root.querySelectorAll(query));}catch(_){return [];}
                if(!tail)return rows;
                if(tail[1]==='visible'||tail[1]==='hidden')return rows.filter(el=>visible(el)===(tail[1]==='visible'));
                const index=tail[1]==='first'?0:tail[1]==='last'?-1:Number(tail[2]);
                return rows.length?[rows.at(index)].filter(Boolean):[];
              }
              function matches(el,test,index){
                if(typeof test==='function')return !!test.call(el,index,el);
                if(test instanceof JQ)return test.els.includes(el);
                if(typeof test!=='string')return el===test;
                if(test===':visible' || test===':hidden')return visible(el)===(test===':visible');
                try{return !!el.matches?.(test);}catch(_){return false;}
              }
              function ready(fn){
                domReady.then(()=>fn.call(document,$)).catch(()=>{
                  window.webkit?.messageHandlers?.xbTaskBridge?.postMessage?.({type:'runtimeIssue',kind:'load',pluginID:'ready'});
                });
              }
              function JQ(input,context){
                let rows=[];
                if(typeof input==='function'){ready(input);rows=[document];}
                else if(input instanceof JQ)rows=input.els.slice();
                else if(typeof input==='string'){
                  const text=input.trim();
                  if(text.startsWith('<'))rows=html(text);
                  else {
                    const roots=context instanceof JQ?context.els:typeof context==='string'?select(context,document):[context||document];
                    rows=unique(roots.flatMap(root=>select(text,root)));
                  }
                }else if(input===window || input===document || input?.nodeType)rows=[input];
                else if(input && typeof input.length==='number')rows=Array.from(input).filter(el=>el!=null);
                this.els=rows;
                this.length=rows.length;
                rows.forEach((row,i)=>this[i]=row);
              }
              function $(input,context){
                const result=new JQ(input,context);
                if(typeof input==='string' && input.trim().startsWith('<') && context &&
                   typeof context==='object' && !context.nodeType && !(context instanceof JQ)){
                  for(const [key,value] of Object.entries(context)){
                    if(['text','html','val','css','click','change'].includes(key))result[key](value);
                    else result.attr(key,value);
                  }
                }
                return result;
              }
              $.fn=JQ.prototype;
              const fn=$.fn;
              fn[Symbol.iterator]=function(){return this.els[Symbol.iterator]();};
              fn.ready=function(callback){if(typeof callback==='function')ready(callback);return this;};
              fn.each=function(callback){
                for(const [i,el] of this.els.entries())if(callback.call(el,i,el)===false)break;
                return this;
              };
              fn.get=function(i){return i==null?this.els.slice():this.els.at(Number(i));};
              fn.toArray=function(){return this.get();};
              fn.eq=function(i){return $([this.get(i)]);};
              fn.first=function(){return this.eq(0);};
              fn.last=function(){return this.eq(-1);};
              fn.map=function(callback){return $(this.els.flatMap((el,i)=>callback.call(el,i,el)));};
              fn.find=function(sel){return $(unique(this.els.flatMap(el=>select(sel,el))));};
              fn.filter=function(sel){return $(this.els.filter((el,i)=>matches(el,sel,i)));};
              fn.not=function(sel){return $(this.els.filter((el,i)=>!matches(el,sel,i)));};
              fn.is=function(sel){return this.els.some((el,i)=>matches(el,sel,i));};
              fn.closest=function(sel){return $(unique(this.els.map(el=>el.closest?.(sel)).filter(Boolean)));};
              for(const [name,read] of Object.entries({
                children:el=>Array.from(el.children||[]),parent:el=>[el.parentElement],next:el=>[el.nextElementSibling],
                prev:el=>[el.previousElementSibling],siblings:el=>Array.from(el.parentElement?.children||[]).filter(node=>node!==el)
              })){
                fn[name]=function(sel){
                  const result=$(unique(this.els.flatMap(read).filter(Boolean)));
                  return sel?result.filter(sel):result;
                };
              }
              for(const name of ['append','prepend','before','after','replaceWith']){
                fn[name]=function(...args){
                  const targets=this.els;
                  return this.each((index,el)=>{
                    const out=args.flatMap(value=>nodes(typeof value==='function'?value.call(el,index,el.innerHTML):value))
                      .map(item=>index===targets.length-1?item:item.cloneNode(true));
                    if(name==='append')for(const item of out)el.appendChild(item);
                    else if(name==='prepend'){const ref=el.firstChild;for(const item of out)el.insertBefore(item,ref);}
                    else if(el.parentNode){
                      const ref=name==='after'?el.nextSibling:el;
                      for(const item of out)el.parentNode.insertBefore(item,ref);
                      if(name==='replaceWith')el.remove();
                    }
                  });
                };
              }
              for(const [method,place] of Object.entries({appendTo:'append',prependTo:'prepend',insertBefore:'before',insertAfter:'after',replaceAll:'replaceWith'})){
                fn[method]=function(target){$(target)[place](this);return this;};
              }
              fn.clone=function(copyEvents=false){
                return $(this.els.map(el=>{
                  const result=el.cloneNode(true);
                  if(copyEvents){
                    for(const item of handlers.get(el)||[])bind(result,item.spec,item.selector,item.handler,item.once);
                    if(values.has(el))values.set(result,{...values.get(el)});
                  }
                  return result;
                }));
              };
              fn.remove=function(){return this.each((_,el)=>el.remove?.());};
              fn.detach=fn.remove;
              fn.empty=function(){return this.each((_,el)=>el.textContent='');};
              for(const [name,prop] of Object.entries({text:'textContent',html:'innerHTML',val:'value'})){
                fn[name]=function(value){
                  if(!arguments.length)return name==='text'?this.els.map(el=>el.textContent||'').join(''):this[0]?.[prop]??'';
                  return this.each((i,el)=>{
                    const next=typeof value==='function'?value.call(el,i,el[prop]):value;
                    el[prop]=String(next??'');
                  });
                };
              }
              for(const name of ['attr','prop','css']){
                const get=(el,key)=>{
                  if(name==='attr')return el?.getAttribute?.(key)??undefined;
                  if(name==='prop')return el?.[key];
                  return el?.style?.[key] || (el && window.getComputedStyle?.(el)?.[key]) || '';
                };
                fn[name]=function(key,value){
                  if(key && typeof key==='object'){
                    for(const [k,v] of Object.entries(key))this[name](k,v);
                    return this;
                  }
                  if(arguments.length===1)return get(this[0],key);
                  return this.each((i,el)=>{
                    const next=typeof value==='function'?value.call(el,i,get(el,key)):value;
                    if(name==='attr'){if(next==null)el.removeAttribute(key);else el.setAttribute(key,String(next));}
                    else if(name==='prop')el[key]=next;
                    else if(el.style){
                      if(key.startsWith('--'))el.style.setProperty(key,next);
                      else el.style[key]=typeof next==='number' && /^(width|height|top|left|right|bottom|margin|padding)/i.test(key)?next+'px':next;
                    }
                  });
                };
              }
              fn.removeAttr=function(keys){return this.each((_,el)=>list(keys).forEach(k=>el.removeAttribute(k)));};
              fn.data=function(key,value){
                if(key && typeof key==='object'){for(const [k,v] of Object.entries(key))this.data(k,v);return this;}
                const k=String(key).replace(/-([a-z])/g,(_,c)=>c.toUpperCase());
                if(arguments.length<2){
                  const el=this[0],data=values.get(el);
                  if(!arguments.length)return {...el?.dataset,...data};
                  if(data && Object.hasOwn(data,k))return data[k];
                  const raw=el?.dataset?.[k];
                  if(raw==='true'||raw==='false'||raw==='null'||String(Number(raw))===raw||/^[\\[{]/.test(raw||'')){
                    try{return JSON.parse(raw);}catch(_){}
                  }
                  return raw;
                }
                return this.each((_,el)=>{const data=values.get(el)||Object.create(null);data[k]=value;values.set(el,data);});
              };
              fn.removeData=function(key){return this.each((_,el)=>{if(key==null)values.delete(el);else if(values.has(el))delete values.get(el)[key];});};
              fn.hasClass=function(cls){return this.els.some(el=>el.classList?.contains(cls));};
              for(const [name,action] of Object.entries({addClass:'add',removeClass:'remove',toggleClass:'toggle'})){
                fn[name]=function(names,force){
                  return this.each((_,el)=>{
                    if(!el.classList)return;
                    if(action==='remove' && names===undefined)el.className='';
                    for(const cls of list(names)){
                      if(action==='toggle' && typeof force==='boolean')el.classList.toggle(cls,force);
                      else el.classList[action](cls);
                    }
                  });
                };
              }
              fn.toggle=function(force){
                return this.each((_,el)=>{
                  if(!el.style)return;
                  const show=typeof force==='boolean'?force:!visible(el);
                  if(!show){
                    if(el.style.display!=='none')displays.set(el,el.style.display);
                    el.style.display='none';
                  } else {
                    el.style.display=displays.get(el)||'';
                    if(window.getComputedStyle?.(el)?.display==='none')el.style.display='block';
                  }
                });
              };
              fn.show=function(){return this.toggle(true);};
              fn.hide=function(){return this.toggle(false);};
              fn.focus=function(handler){return handler?this.on('focus',handler):this.each((_,el)=>el.focus?.());};
              fn.blur=function(handler){return handler?this.on('blur',handler):this.each((_,el)=>el.blur?.());};
              function unbind(el,item) {
                el.removeEventListener(item.type,item.listener);
                handlers.get(el)?.delete(item);
              }
              function bind(el,spec,selector,handler,once){
                const [type,...scope]=spec.split('.');
                if(!type || !el?.addEventListener)return;
                const item={spec,type,scope,selector,handler,once};
                item.listener=function(event){
                  if(event.__yjScope && !event.__yjScope.every(part=>scope.includes(part)))return;
                  const target=selector?event.target?.closest?.(selector):el;
                  if(!target || (selector && el!==window && el!==document && !el.contains(target)))return;
                  if(once)unbind(el,item);
                  const e=selector?new Proxy(event,{get(source,key){
                    if(key==='currentTarget')return target;
                    if(key==='delegateTarget')return el;
                    const value=Reflect.get(source,key,source);
                    return typeof value==='function'?value.bind(source):value;
                  }}):event;
                  if(handler.call(target,e,...(event.__yjArgs||[]))===false){event.preventDefault();event.stopPropagation();}
                };
                if(!handlers.has(el))handlers.set(el,new Set());
                handlers.get(el).add(item);
                el.addEventListener(type,item.listener);
              }
              for(const method of ['on','one','off']){
                fn[method]=function(events,selector,handler){
                  if(events && typeof events==='object'){
                    for(const [spec,callback] of Object.entries(events))this[method](spec,selector,callback);
                    return this;
                  }
                  if(typeof selector==='function'){handler=selector;selector=undefined;}
                  const specs=list(events);
                  return this.each((_,el)=>{
                    if(method!=='off'){
                      if(typeof handler==='function')for(const spec of specs)bind(el,spec,selector,handler,method==='one');
                      return;
                    }
                    for(const item of handlers.get(el)||[]){
                      if(selector!=null && selector!==item.selector || handler && handler!==item.handler)continue;
                      if(!specs.length || specs.some(spec=>{
                        const [type,...scope]=spec.split('.');
                        return (!type || item.type===type) && scope.every(part=>item.scope.includes(part));
                      }))unbind(el,item);
                    }
                  });
                };
              }
              fn.trigger=function(event,details){
                const [type,...scope]=String(event?.type||event||'').split('.');
                if(!type)return this;
                return this.each((_,el)=>{
                  const e=event instanceof Event?event:new Event(type,{bubbles:true,cancelable:true});
                  e.__yjScope=scope;
                  e.__yjArgs=details==null?[]:Array.isArray(details)?details:[details];
                  el?.dispatchEvent?.(e);
                });
              };
              for(const event of ['click','change','input','keydown','keyup','dblclick']){
                fn[event]=function(callback){return typeof callback==='function'?this.on(event,callback):this.trigger(event);};
              }
              $.each=(object,callback)=>{
                for(const [key,value] of Object.entries(object||{})){
                  if(callback.call(value,Array.isArray(object)?Number(key):key,value)===false)break;
                }
                return object;
              };
              $.trim=value=>String(value??'').trim();
              $.ajax=function(options){
                // Preserve the manual panel's relative-only policy. The resident host
                // permits only assets and approval paths installed by the browser bridge.
                const opts=typeof options==='string'?{url:options}:options||{};
                const url=String(opts.url||'').trim();
                if(window.__stOrigFetch || !url || url.includes('\\\\') || /^(?:[a-z][a-z\\d+.-]*:|\\/\\/)/i.test(url))
                  return Promise.reject(new Error('Request outside the local panel'));
                return fetch(url,{method:opts.type||opts.method||'GET',headers:opts.headers,
                  body:opts.data && typeof opts.data!=='string'?JSON.stringify(opts.data):opts.data
                }).then(response=>response.text());
              };
              window.$=$;
              window.jQuery=$;
            })();
            """
        }

        static func serializeOAISettingsForJS(_ preset: StoryPresetVersion, modelName: String? = nil,
                                              limits: StoryTavernTokenLimits? = nil, runtime: StoryModelRuntimeSettings? = nil,
                                              modelBinding: [String: String]? = nil) -> String {
            let entries = preset.entries
            let meta = inferModelMetadata(modelName: modelName)
            let prompts: [[String: Any]] = entries.map { entry in
                [
                    "identifier": entry.identifier,
                    "name": entry.name,
                    "role": entry.role,
                    "enabled": entry.enabled,
                    "content": entry.content,
                    "marker": entry.isHistory || entry.isBuiltinSlot,
                    "forbid_overrides": entry.forbidOverrides,
                    "injection_trigger": entry.injectionTriggers,
                    "injection_position": entry.injectionPosition,
                    "injection_depth": entry.injectionDepth,
                    "injection_order": entry.injectionOrder
                ]
            }
            let order: [[String: Any]] = entries.map { entry in
                [
                    "identifier": entry.identifier,
                    "enabled": entry.enabled
                ]
            }
            var payload: [String: Any] = [
                "chat_completion_source": meta.source,
                "model": meta.model,
                "openai_model": meta.model,
                "custom_model": meta.model,
                "prompts": prompts,
                "extensions": preset.promptExtensionsForHost,
                "prompt_order": [
                    [
                        "character_id": 100001,
                        "order": order
                    ]
                ]
            ]
            let budget = limits ?? (try? StoryTavernTokenLimits(preset: preset))
            // Only project the preset's public controls. In particular a
            // task may be bound to a different model from the current chat.
            // The selected profile's override is applied on its own wire.
            if let effort = preset.chatFormat?.reasoningEffort,
               preset.chatFormat?.customExcludeBodyKeys?.contains("reasoning_effort") != true,
               ["min", "low", "medium", "high", "max"].contains(effort.lowercased()) {
                payload["reasoning_effort"] = effort
            }
            let samplers: [(String, String?, Double?)] = [
                ("temperature", "temp_openai", runtime?.defaultTemperature),
                ("top_p", "top_p_openai", runtime?.defaultTopP), ("top_k", "top_k_openai", nil),
                ("min_p", "min_p_openai", nil), ("top_a", "top_a_openai", nil),
                ("repetition_penalty", "repetition_penalty_openai", nil), ("seed", nil, nil),
                ("presence_penalty", "pres_pen_openai", runtime?.defaultPresencePenalty),
                ("frequency_penalty", "freq_pen_openai", runtime?.defaultFrequencyPenalty)
            ]
            for (name, alias, fallback) in samplers {
                guard preset.chatFormat?.customExcludeBodyKeys?.contains(name) != true,
                      let number = preset.parameters[name].flatMap({ Double($0) }) ?? fallback, number.isFinite else { continue }
                payload[name] = number
                if let alias { payload[alias] = number }
            }
            payload["stream_openai"] = runtime?.streamEnabled
            payload["yj_model_binding"] = modelBinding
            if let format = preset.chatFormat {
                payload["names_behavior"] = format.namesBehavior
                payload["send_if_empty"] = format.sendIfEmpty
                payload["squash_system_messages"] = format.squashSystem
                payload["scenario_format"] = format.scenarioFormat
                payload["personality_format"] = format.personalityFormat
                payload["wi_format"] = format.wiFormat
                payload["new_chat_prompt"] = format.newChatPrompt
                payload["new_group_chat_prompt"] = format.newGroupChatPrompt
                payload["new_example_chat_prompt"] = format.newExampleChatPrompt
                payload["group_nudge_prompt"] = format.groupNudgePrompt
                payload["impersonation_prompt"] = format.impersonationPrompt
                payload["continue_nudge_prompt"] = format.continueNudge
            }
            let effectivePostProcessing = StoryPromptPostProcessing.resolve(
                presetForced: preset.chatFormat?.forcedPromptPostProcessing,
                presetDefault: preset.chatFormat?.promptPostProcessing,
                runtime: runtime?.promptPostProcessing ?? .none
            )
            if effectivePostProcessing != .none {
                payload["custom_prompt_post_processing"] = effectivePostProcessing.rawValue
            }
            payload["openai_max_context"] = budget?.context
            payload["openai_max_tokens"] = budget?.response
            if meta.source == "makersuite" {
                payload["google_model"] = meta.model
            } else if meta.source == "claude" {
                payload["claude_model"] = meta.model
            }
            guard let data = try? JSONSerialization.data(withJSONObject: payload),
                  let str = String(data: data, encoding: .utf8) else {
                return "{\"prompts\":[],\"prompt_order\":[{\"character_id\":100001,\"order\":[]}]}"
            }
            return str.replacingOccurrences(of: "<", with: "\\u003c")
        }

        static func serializeVariablesForJS(_ variables: [String: String]) -> String {
            guard let data = try? JSONSerialization.data(withJSONObject: variables),
                  let str = String(data: data, encoding: .utf8) else {
                return "{}"
            }
            return str
        }

        static func serializeChatForJS(turns: [StoryTurn], name1: String, name2: String) -> String {
            StoryTavernChatProjection.json(turns: turns, name1: name1, name2: name2)
        }

        static func serializeSavedProfilesForJS() -> String {
            let profiles = (try? StoryModelVault.listProfiles()) ?? []
            let payload: [[String: Any]] = profiles.map { profile in
                [
                    "id": profile.id.uuidString,
                    "name": profile.name,
                    "role": profile.role.rawValue,
                    "model": profile.model
                ]
            }
            guard let data = try? JSONSerialization.data(withJSONObject: payload),
                  let str = String(data: data, encoding: .utf8) else {
                return "[]"
            }
            return str
        }

        static func jsonLiteral(_ value: String) -> String {
            guard let data = try? JSONEncoder().encode(value),
                  let str = String(data: data, encoding: .utf8) else {
                return "\"\""
            }
            return str
        }
    }
}

// MARK: - Universal SillyTavern Extensions Host Sheet (#extensions_settings)

struct StoryUniversalExtensionsHostSheet: View {
    let sessionID: UUID
    let service: LibraryService?
    let appearance: LibraryAppearance

    var body: some View {
        StoryPersistentWebHostInteractiveSheet(
            sessionID: sessionID,
            service: service,
            appearance: appearance
        )
    }
}

// MARK: - Headless Pre-Generation & Post-Reply <<taskjs>> / Plugin Hook Runner

@MainActor
enum StoryPresetScriptHookRunner {
    @discardableResult
    static func applyChatChangedHooks(
        session: StorySession,
        preset: StoryPresetVersion?,
        turns: [StoryTurn],
        modelName: String? = nil,
        service: LibraryService
    ) async -> [StoryTurn] {
        let resolvedModel = modelName ?? (try? StoryModelVault.load())?.model
        let result = await StoryPersistentWebHostPool.shared.host(for: session.id).runHooks(
            session: session,
            preset: preset,
            turns: turns,
            modelName: resolvedModel,
            service: service,
            phase: .chatChanged
        )
        return result.updatedTurns
    }

    static func applyPreGenerationHooks(
        requestID: UUID = UUID(),
        session: StorySession,
        preset: StoryPresetVersion?,
        turns: [StoryTurn],
        modelName: String? = nil,
        generationType: StoryGenerationType = .normal,
        service: LibraryService,
        workspace: StoryTavernHookWorkspace? = nil
    ) async -> StoryPresetVersion? {
        guard !Task.isCancelled else { workspace?.cancel(); return preset }
        if let workspace {
            guard workspace.requestID == requestID, workspace.sessionID == session.id, !workspace.isSealed else {
                workspace.cancel()
                return preset
            }
        }
        let pool = StoryPersistentWebHostPool.shared
        pool.prepareGeneration(session: session, requestID: requestID, usesHooks: true)
        let resolvedModel = modelName ?? (try? StoryModelVault.load())?.model
        let result = await pool.host(for: session.id).runHooks(
            session: session,
            preset: preset,
            turns: turns,
            modelName: resolvedModel,
            service: service,
            phase: .preGeneration(generationType, requestID: requestID),
            workspace: workspace
        )
        return result.preset
    }

    @discardableResult
    static func applyPostReplyHooks(
        session: StorySession,
        preset: StoryPresetVersion? = nil,
        turns: [StoryTurn],
        replyText: String,
        sentUserMessage: Bool = false,
        modelName: String? = nil,
        service: LibraryService
    ) async -> [StoryTurn] {
        let resolvedModel = modelName ?? (try? StoryModelVault.load())?.model
        let result = await StoryPersistentWebHostPool.shared.host(for: session.id).runHooks(
            session: session,
            preset: preset,
            turns: turns,
            modelName: resolvedModel,
            service: service,
            phase: .postReply(replyText: replyText, sentUserMessage: sentUserMessage)
        )
        return result.updatedTurns
    }
}
