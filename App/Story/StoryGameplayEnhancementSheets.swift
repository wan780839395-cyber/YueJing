import Foundation
import ImageIO
import ReaderDomain
import SwiftUI
import UIKit
import WebKit

// MARK: - 0A. Async Downsampled Local Portrait Image Cache

final class StoryLocalImageCache: @unchecked Sendable {
    static let shared = StoryLocalImageCache()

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
    let onTapImage: ((UIImage) -> Void)?
    let placeholder: () -> Placeholder

    @State private var loadedImage: UIImage?
    @State private var loadedPath: String?
    @State private var fullLoadTask: Task<Void, Never>?

    init(
        path: String?,
        maxPixelSize: Int,
        alignment: Alignment = .center,
        onTapImage: ((UIImage) -> Void)? = nil,
        @ViewBuilder placeholder: @escaping () -> Placeholder
    ) {
        self.path = path
        self.maxPixelSize = maxPixelSize
        self.alignment = alignment
        self.onTapImage = onTapImage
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
                if let onTapImage {
                    Button {
                        StoryHaptics.selection()
                        let targetPath = normalizedPath
                        fullLoadTask?.cancel()
                        fullLoadTask = Task { @MainActor in
                            let full = await StoryLocalImageCache.shared.loadFullImage(path: targetPath)
                            guard !Task.isCancelled else { return }
                            onTapImage(full ?? img)
                        }
                    } label: {
                        Image(uiImage: img)
                            .resizable()
                            .scaledToFill()
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
                            .clipped()
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
                        .clipped()
                }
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
        .onDisappear {
            fullLoadTask?.cancel()
            fullLoadTask = nil
        }
    }
}

// MARK: - 0. Unified Auto Character Portrait Coordinator (主角与配角统一自动定妆照协调器)

@MainActor
final class StoryCharacterAutoPortraitCoordinator: ObservableObject {
    static let shared = StoryCharacterAutoPortraitCoordinator()

    @Published private(set) var activeSessionID: UUID?
    @Published private(set) var activeCharacterName: String?
    @Published private(set) var lastUpdatedToken: Int = 0
    @Published private(set) var failureMessageBySession: [UUID: String] = [:]

    private struct SessionContext {
        let protagonistName: String
        let profile: StoryCharacterProfile?
        let worldGenre: StoryWorldGenre
    }

    private var tasksBySession: [UUID: Task<Void, Never>] = [:]
    private var generationsBySession: [UUID: UUID] = [:]
    private var latestContextBySession: [UUID: SessionContext] = [:]
    private var dirtySessions: Set<UUID> = []

    private init() {}

    static var portraitsDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("StoryCharacterPortraits", isDirectory: true)
    }

    static func resolvedWorldAnchorPrompt(sessionID: UUID, fallbackGenre: StoryWorldGenre) -> String {
        let worldProfile = StoryWorldVisualStore.load(sessionID: sessionID)
        guard worldProfile.enabled else { return "" }
        let effectiveGenre = StoryWorldVisualStore.effectiveGenre(sessionGenre: fallbackGenre, profile: worldProfile)
        return [effectiveGenre.imageWorldAnchorTokens, worldProfile.customWorldTokens]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
    }

    @discardableResult
    static func ensureProtagonistSheetIfNeeded(sessionID: UUID, protagonistName: String) -> StoryCharacterVisualSheet? {
        let cleanName = protagonistName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty else { return nil }
        let existing = StoryCharacterVisualStore.load(sessionID: sessionID)
        if let found = existing.first(where: { $0.isProtagonist })
            ?? existing.first(where: { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) == cleanName }) {
            if !found.isProtagonist {
                var promoted = found
                promoted.isProtagonist = true
                StoryCharacterVisualStore.upsert(promoted, sessionID: sessionID)
                return promoted
            }
            return found
        }
        let created = StoryCharacterVisualSheet(
            name: cleanName,
            isProtagonist: true,
            roleTag: "主角"
        )
        StoryCharacterVisualStore.upsert(created, sessionID: sessionID)
        return created
    }

    func enqueueAutoPortraits(
        sessionID: UUID,
        protagonistName: String,
        profile: StoryCharacterProfile?,
        worldGenre: StoryWorldGenre = .general
    ) {
        guard StoryImageRuntimeSettings.autoGenerateEnabled(),
              (try? StoryImageModelVault.load()) != nil else {
            return
        }
        latestContextBySession[sessionID] = SessionContext(
            protagonistName: protagonistName,
            profile: profile,
            worldGenre: worldGenre
        )
        dirtySessions.insert(sessionID)
        failureMessageBySession.removeValue(forKey: sessionID)

        // If a drain task is already running for this session, let it finish and re-scan via dirtySessions.
        guard tasksBySession[sessionID] == nil else { return }

        let runID = UUID()
        generationsBySession[sessionID] = runID
        let directory = Self.portraitsDirectory

        tasksBySession[sessionID] = Task { @MainActor [weak self] in
            let lifecycleToken = StoryActiveRequestLifecycle.shared.begin(reason: "story.autoPortrait")
            var failedAttempts: Set<String> = []
            defer {
                StoryActiveRequestLifecycle.shared.end(lifecycleToken)
                if let self, self.generationsBySession[sessionID] == runID {
                    self.tasksBySession.removeValue(forKey: sessionID)
                    if self.activeSessionID == sessionID {
                        self.activeSessionID = nil
                        self.activeCharacterName = nil
                    }
                }
            }

            while let self,
                  !Task.isCancelled,
                  self.generationsBySession[sessionID] == runID,
                  self.dirtySessions.remove(sessionID) != nil {
                guard StoryImageRuntimeSettings.autoGenerateEnabled(),
                      let config = try? StoryImageModelVault.load(),
                      let context = self.latestContextBySession[sessionID] else {
                    break
                }
                _ = Self.ensureProtagonistSheetIfNeeded(
                    sessionID: sessionID,
                    protagonistName: context.protagonistName
                )
                let stylePreset = StoryImageStyleObservableStore.shared.selectedPreset
                let candidates = StoryCharacterVisualStore.portraitCandidates(
                    sessionID: sessionID,
                    profile: context.profile,
                    stylePreset: stylePreset
                )
                guard !candidates.isEmpty else { continue }

                let stylePrompt = Self.resolvedWorldAnchorPrompt(
                    sessionID: sessionID,
                    fallbackGenre: context.worldGenre
                )
                let baseTurnIndex = StoryContinuityLedgerStore.loadStateAnchor(sessionID: sessionID).effectiveTurnIndex

                for sheet in candidates {
                    guard !Task.isCancelled,
                          self.generationsBySession[sessionID] == runID,
                          StoryImageRuntimeSettings.autoGenerateEnabled() else {
                        return
                    }
                    let activeProfile = sheet.isProtagonist ? context.profile : nil
                    let attemptKey = "\(sheet.id.uuidString):\(sheet.majorPortraitFingerprint(profile: activeProfile, stylePreset: stylePreset))"
                    guard !failedAttempts.contains(attemptKey) else { continue }

                    self.activeSessionID = sessionID
                    self.activeCharacterName = sheet.name
                    let turnIndex = max(sheet.effectiveTurnIndex, baseTurnIndex)
                    let portraitStart = ProcessInfo.processInfo.systemUptime
                    do {
                        _ = try await StoryImageGenerator.generateCharacterPortrait(
                            for: sheet,
                            stylePrompt: stylePrompt,
                            configuration: config,
                            sessionID: sessionID,
                            effectiveTurnIndex: turnIndex,
                            directory: directory,
                            profile: activeProfile,
                            stylePreset: stylePreset,
                            automatic: true
                        )
                        let durationMs = Int((ProcessInfo.processInfo.systemUptime - portraitStart) * 1000)
                        StoryRequestLogCenter.shared.recordSuccess(sessionID: sessionID, role: .portrait, durationMs: durationMs)
                        guard !Task.isCancelled, self.generationsBySession[sessionID] == runID else { return }
                        self.lastUpdatedToken &+= 1
                    } catch is CancellationError {
                        let durationMs = Int((ProcessInfo.processInfo.systemUptime - portraitStart) * 1000)
                        StoryRequestLogCenter.shared.recordCancelled(sessionID: sessionID, role: .portrait, durationMs: durationMs)
                        continue
                    } catch {
                        let durationMs = Int((ProcessInfo.processInfo.systemUptime - portraitStart) * 1000)
                        StoryRequestLogCenter.shared.recordFailure(sessionID: sessionID, role: .portrait, error: error, durationMs: durationMs)
                        StoryAuxiliaryModelNoticeCenter.shared.report(
                            StoryAuxiliaryModelFailure(
                                kind: .portrait,
                                sessionID: sessionID,
                                taskID: sheet.id.uuidString,
                                taskName: "角色定妆照",
                                modelName: nil,
                                error: error
                            )
                        )
                        // Record failed fingerprint in this drain so we never retry infinitely; manual retry stays open.
                        failedAttempts.insert(attemptKey)
                        if self.generationsBySession[sessionID] == runID {
                            self.failureMessageBySession[sessionID] = "生图模型为「\(sheet.name)」自动绘制定妆照失败：\(StoryAuxiliaryModelFailure.safeMessage(for: error))"
                        }
                    }
                }
            }
        }
    }

    func clearFailure(sessionID: UUID) {
        failureMessageBySession.removeValue(forKey: sessionID)
    }

    func retryFailedPortraits(sessionID: UUID) {
        failureMessageBySession.removeValue(forKey: sessionID)
        guard let context = latestContextBySession[sessionID] else { return }
        cancel(sessionID: sessionID)
        enqueueAutoPortraits(
            sessionID: sessionID,
            protagonistName: context.protagonistName,
            profile: context.profile,
            worldGenre: context.worldGenre
        )
    }

    func cancel(sessionID: UUID) {
        dirtySessions.remove(sessionID)
        latestContextBySession.removeValue(forKey: sessionID)
        generationsBySession[sessionID] = UUID()
        tasksBySession[sessionID]?.cancel()
        tasksBySession.removeValue(forKey: sessionID)
        if activeSessionID == sessionID {
            activeSessionID = nil
            activeCharacterName = nil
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
                HStack(spacing: 8) {
                    Text("属性已用 \(attributes.totalAllocated) 点")
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(goldAccent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(goldAccent.opacity(0.16), in: Capsule())

                    if let rem = effectiveRemaining {
                        Text("可用 \(rem) 点")
                            .font(.caption2.weight(.medium).monospacedDigit())
                            .foregroundStyle(rem > 0 ? appearance.accent : appearance.secondary)
                    } else {
                        Text("∞ 无限点数")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(goldAccent)
                    }

                    Spacer(minLength: 4)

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
            HStack(spacing: 6) {
                Text(key.title)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(goldAccent)
                    .frame(width: 30, alignment: .leading)

                Text(tierText)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tierTint)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(tierTint.opacity(0.15), in: Capsule())

                Text(key.detail)
                    .font(.caption2)
                    .foregroundStyle(appearance.secondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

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
                            .frame(width: 24, height: 24)
                            .background(appearance.subtleSurface, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canDec)
                    .accessibilityLabel("减少\(key.title)")

                    Text("\(score)")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(tierTint)
                        .frame(width: 22, alignment: .center)

                    Button {
                        StoryHaptics.selection()
                        attributes = useExternalBudget
                            ? attributes.adjusted(key, by: 1, budgetRemaining: budgetRemaining)
                            : attributes.adjusted(key, by: 1)
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(canInc ? appearance.foreground : appearance.secondary.opacity(0.35))
                            .frame(width: 24, height: 24)
                            .background(appearance.subtleSurface, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canInc)
                    .accessibilityLabel("增加\(key.title)")
                }
            }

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

    private var keys: [StoryCharacterAttributeKey] {
        StoryCharacterAttributeKey.allCases
    }

    private var fractions: [CGFloat] {
        keys.map { CGFloat(attributes[$0]) / CGFloat(StoryCharacterAttributes.maxScore) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("六维面板（\(attributes.totalAllocated)/\(StoryCharacterAttributes.totalBudget)）")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(goldAccent)
                Spacer()
                Text("2 · 4 · 6 · 8 · 10")
                    .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(appearance.secondary.opacity(0.8))
            }

            GeometryReader { geo in
                let width = geo.size.width
                let height = geo.size.height
                let center = CGPoint(x: width * 0.5, y: height * 0.5)
                let radarRadius = min(width * 0.27, height * 0.31)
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

                    // 6 outer vertex labels: dimension + score + tier badge
                    ForEach(0..<6, id: \.self) { idx in
                        let key = keys[idx]
                        let score = attributes[key]
                        let tierTint = storyAttributeTierColor(for: score, appearance: appearance, goldAccent: goldAccent)
                        let angle = -CGFloat.pi / 2 + CGFloat(idx) * (CGFloat.pi / 3)
                        let isTopOrBottom = (idx == 0 || idx == 3)
                        let labelRadiusX = radarRadius + (isTopOrBottom ? 0 : 42)
                        let labelRadiusY = radarRadius + (isTopOrBottom ? 25 : 22)
                        let lx = center.x + cos(angle) * labelRadiusX
                        let ly = center.y + sin(angle) * labelRadiusY

                        VStack(spacing: 2) {
                            HStack(spacing: 3) {
                                Text(key.title)
                                    .font(.system(size: 10.5, weight: .bold))
                                    .foregroundStyle(appearance.foreground)
                                Text("\(score)")
                                    .font(.system(size: 10.5, weight: .bold, design: .rounded).monospacedDigit())
                                    .foregroundStyle(tierTint)
                            }
                            Text(key.tierLabel(for: score))
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(tierTint)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(tierTint.opacity(0.16), in: Capsule())
                        }
                        .fixedSize()
                        .position(x: lx, y: ly)
                    }
                }
            }
            .frame(height: 244)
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
}

/// Three-Kingdoms-Kill style collectible vertical 3D card:
/// drag to tilt in 3D with metallic specular highlight, spring snap-back on release,
/// double-tap or flip button for 180° unmirrored card flip.
@MainActor
struct StoryCollectible3DCard<Front: View, Back: View>: View {
    @Binding var isFlipped: Bool
    let borderTint: Color
    let isDarkSurface: Bool
    @ViewBuilder let front: () -> Front
    @ViewBuilder let back: () -> Back

    @State private var tiltX: Double = 0
    @State private var tiltY: Double = 0
    @State private var shineUnit: UnitPoint = .topLeading
    @State private var isDragging = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let flipAngle: Double = isFlipped ? 180 : 0
        return Color.clear
            .aspectRatio(3.0 / 4.0, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .overlay {
                ZStack {
                    if !isFlipped {
                        front()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        back()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .rotation3DEffect(.degrees(180), axis: (x: 0, y: 1, z: 0))
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay {
                if isDragging && !reduceMotion {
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
                        lineWidth: 1.4
                    )
                    .allowsHitTesting(false)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(borderTint.opacity(0.28), lineWidth: 0.6)
                    .padding(4.5)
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
            .rotation3DEffect(
                .degrees(reduceMotion ? 0 : flipAngle),
                axis: (x: 0, y: 1, z: 0),
                perspective: 0.55
            )
            .animation(reduceMotion ? nil : .spring(response: 0.48, dampingFraction: 0.8), value: isFlipped)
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
            .onTapGesture(count: 2) {
                StoryHaptics.selection()
                isFlipped.toggle()
            }
    }
}

// MARK: - 1. In-Session Character Card Book & Supporting Bond Cards (角色卡册与配角动态羁绊卡)

@MainActor
struct StoryCharacterProfileSheet: View {
    let session: StorySession
    let appearance: LibraryAppearance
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
    @State private var visualSheets: [StoryCharacterVisualSheet] = []
    @State private var savedTemplates: [StoryCharacterCardTemplate] = []
    @State private var isProtagonistFlipped = false
    @State private var isEditingProfile = false
    @State private var expandedBondIDs: Set<UUID> = []
    @State private var isPresentingTemplatePicker = false
    @State private var generatingPortraitID: UUID?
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
        onCallCharacter: ((String) -> Void)? = nil,
        onOpenVisuals: (() -> Void)? = nil,
        onSave: @escaping @MainActor (StoryCharacterProfile) async throws -> Void
    ) {
        self.session = session
        self.appearance = appearance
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

    private var protagonistVisualSheet: StoryCharacterVisualSheet? {
        visualSheets.first(where: { $0.isProtagonist })
            ?? visualSheets.first(where: { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) == session.roleName.trimmingCharacters(in: .whitespacesAndNewlines) })
    }

    private var supportingVisualSheets: [StoryCharacterVisualSheet] {
        let protagonistID = protagonistVisualSheet?.id
        return visualSheets.filter { sheet in
            !sheet.isProtagonist && sheet.id != protagonistID
        }
    }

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
                            Button {
                                StoryHaptics.selection()
                                autoPortraitCoordinator.retryFailedPortraits(sessionID: session.id)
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

                    protagonistCardSection
                    templateToolbarRow

                    if isEditingProfile {
                        StoryCharacterAttributesAllocatorView(
                            attributes: $attributes,
                            appearance: appearance
                        )
                        coreFieldsCard
                        traitsCard
                    }

                    supportingBondsSection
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
        let summaryLine = [personality, identity, entryHook]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty }) ?? "尚未填写角色判词，翻面点击「编辑」完善人设。"
        let genderTrimmed = gender.trimmingCharacters(in: .whitespacesAndNewlines)
        let ageTrimmed = age.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayedTraits = Array(traitItems.prefix(4))
        let allEquippedTraits = (session.profile?.pickedTraits ?? []) + (session.profile?.rolledTraits ?? [])
        let allKeepsakes = (session.profile?.pickedKeepsakes ?? []) + (session.profile?.rolledKeepsakes ?? [])

        return StoryCollectible3DCard(
            isFlipped: $isProtagonistFlipped,
            borderTint: goldAccent,
            isDarkSurface: appearance.isDarkSurface
        ) {
            ZStack(alignment: .bottomLeading) {
                cardPortraitFullBleed(
                    name: session.roleName,
                    imagePath: protagonistVisualSheet?.referenceImagePath,
                    tint: goldAccent,
                    onTapImage: { img in
                        fullscreenPortraitImage = img
                    }
                )

                LinearGradient(
                    colors: [
                        Color.clear,
                        Color.black.opacity(0.32),
                        Color.black.opacity(0.86)
                    ],
                    startPoint: UnitPoint(x: 0.5, y: 0.46),
                    endPoint: .bottom
                )
                .allowsHitTesting(false)

                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(session.roleName)
                                .font(.system(.title2, design: .serif).weight(.bold))
                                .foregroundStyle(Color.white)
                                .lineLimit(1)
                            Text("主角")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Color.black.opacity(0.9))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(goldAccent, in: Capsule())
                        }
                        HStack(spacing: 6) {
                            if !genderTrimmed.isEmpty {
                                Text(genderTrimmed)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Color.white.opacity(0.92))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.white.opacity(0.18), in: Capsule())
                            }
                            if !ageTrimmed.isEmpty {
                                Text(ageTrimmed)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Color.white.opacity(0.92))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(Color.white.opacity(0.18), in: Capsule())
                            }
                            Text(session.roleKind == .canon ? "原著角色" : "原创角色")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(Color.white.opacity(0.86))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.black.opacity(0.38), in: Capsule())
                        }
                    }

                    Text(summaryLine)
                        .font(.caption)
                        .foregroundStyle(Color.white.opacity(0.9))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    if !displayedTraits.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(displayedTraits) { trait in
                                    HStack(spacing: 4) {
                                        Text(trait.key)
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(goldAccent)
                                        Text(trait.value)
                                            .font(.caption2)
                                            .foregroundStyle(Color.white.opacity(0.9))
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3.5)
                                    .background(Color.black.opacity(0.42), in: Capsule())
                                }
                            }
                        }
                    }

                    HStack(spacing: 8) {
                        if let onCallCharacter {
                            Button {
                                StoryHaptics.selection()
                                dismiss()
                                onCallCharacter(session.roleName)
                            } label: {
                                Label("@ 调用进本幕", systemImage: "at")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(Color.black.opacity(0.92))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(goldAccent, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("story.profile.callProtagonist")
                        }

                        Spacer(minLength: 4)

                        Text("点立绘看大图 · 双击翻面")
                            .font(.caption2)
                            .foregroundStyle(Color.white.opacity(0.75))
                    }
                }
                .padding(14)
            }
            .overlay(alignment: .topTrailing) {
                Button {
                    StoryHaptics.selection()
                    isProtagonistFlipped.toggle()
                } label: {
                    Label("翻面", systemImage: "rectangle.2.swap")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.48), in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(12)
                .accessibilityIdentifier("story.profile.flipProtagonist")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(cardBackdropGradient)
        } back: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("\(session.roleName) · 背面档案")
                        .font(.system(.headline, design: .serif).weight(.bold))
                        .foregroundStyle(goldAccent)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button {
                        StoryHaptics.selection()
                        isProtagonistFlipped = false
                    } label: {
                        Label("正面", systemImage: "rectangle.2.swap")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(goldAccent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(goldAccent.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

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
                                        ForEach(allEquippedTraits) { trait in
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

                        if let compass = session.profile?.personalityCompass, !compass.anchorLines.isEmpty {
                            dossierDetailRow(label: "双极性情罗盘", value: compass.anchorLines.joined(separator: "\n"))
                        }

                        if let polished = session.profile?.polishedDossier?.trimmingCharacters(in: .whitespacesAndNewlines), !polished.isEmpty {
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
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        let protagonistHasPortrait = protagonistVisualSheet?.referenceImagePath?.isEmpty == false
                        let isDrawingProtagonist = generatingPortraitID != nil && generatingPortraitID == protagonistVisualSheet?.id
                        Button {
                            StoryHaptics.selection()
                            triggerDirectProtagonistPortrait()
                        } label: {
                            HStack(spacing: 5) {
                                if isDrawingProtagonist {
                                    ProgressView()
                                        .tint(goldAccent)
                                        .scaleEffect(0.68)
                                } else {
                                    Image(systemName: protagonistHasPortrait ? "arrow.clockwise" : "sparkles")
                                        .font(.caption2.weight(.semibold))
                                        .accessibilityHidden(true)
                                }
                                Text(isDrawingProtagonist ? "绘制中…" : (protagonistHasPortrait ? "按主画风重绘" : "生成定妆照"))
                                    .font(.caption.weight(.medium))
                            }
                            .foregroundStyle(goldAccent)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(goldAccent.opacity(0.14), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(generatingPortraitID != nil)
                        .accessibilityIdentifier("story.profile.generateProtagonistPortrait")

                        Button {
                            StoryHaptics.selection()
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.86)) {
                                isEditingProfile.toggle()
                            }
                        } label: {
                            Label(isEditingProfile ? "收起编辑" : "编辑档案", systemImage: "pencil")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(appearance.foreground)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 7)
                                .background(appearance.subtleSurface.opacity(0.85), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("story.profile.toggleEdit")

                        if let onOpenVisuals {
                            Button {
                                StoryHaptics.selection()
                                dismiss()
                                onOpenVisuals()
                            } label: {
                                Label("形象库", systemImage: "photo.badge.plus")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(appearance.secondary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 7)
                                    .background(appearance.subtleSurface.opacity(0.85), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("story.profile.openVisuals")
                        }
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(cardBackdropGradient)
        }
        .accessibilityIdentifier("story.profile.protagonistCard")
    }

    private var templateToolbarRow: some View {
        HStack(spacing: 10) {
            Button {
                saveCurrentAsTemplate()
            } label: {
                Label("存为角色卡模板", systemImage: "square.and.arrow.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .frame(maxWidth: .infinity, minHeight: 36)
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
                    .frame(maxWidth: .infinity, minHeight: 36)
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
                VStack(alignment: .leading, spacing: 6) {
                    Text("暂未收录配角羁绊卡")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                    Text("推进剧情或打开「生图角色形象库」录入配角后，此处将展示每位配角的立绘、动态好感档位与最新印象，并支持一键 @ 调用进本幕。")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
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
                    ForEach(supportingVisualSheets) { sheet in
                        supportingBondCard(sheet)
                    }
                }
            }
        }
    }

    private func supportingBondCard(_ sheet: StoryCharacterVisualSheet) -> some View {
        let isFlippedBinding = Binding<Bool>(
            get: { expandedBondIDs.contains(sheet.id) },
            set: { next in
                if next {
                    expandedBondIDs.insert(sheet.id)
                } else {
                    expandedBondIDs.remove(sheet.id)
                }
            }
        )
        let tierTint = favorabilityTint(for: sheet.favorabilityTier)
        let impression = sheet.favorabilityImpression.trimmingCharacters(in: .whitespacesAndNewlines)
        let reason = sheet.favorabilityReason.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasPortrait = sheet.referenceImagePath?.isEmpty == false
        let isDrawing = generatingPortraitID == sheet.id

        return StoryCollectible3DCard(
            isFlipped: isFlippedBinding,
            borderTint: tierTint,
            isDarkSurface: appearance.isDarkSurface
        ) {
            ZStack(alignment: .bottomLeading) {
                cardPortraitFullBleed(
                    name: sheet.name,
                    imagePath: sheet.referenceImagePath,
                    tint: tierTint,
                    onTapImage: { img in
                        fullscreenPortraitImage = img
                    }
                )

                LinearGradient(
                    colors: [
                        Color.clear,
                        Color.black.opacity(0.32),
                        Color.black.opacity(0.86)
                    ],
                    startPoint: UnitPoint(x: 0.5, y: 0.48),
                    endPoint: .bottom
                )
                .allowsHitTesting(false)

                VStack(alignment: .leading, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(sheet.name)
                                .font(.system(.title3, design: .serif).weight(.bold))
                                .foregroundStyle(Color.white)
                                .lineLimit(1)
                            Text(sheet.favorabilityTier.displayTitle)
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(Color.white)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(tierTint.opacity(0.88), in: Capsule())
                        }
                        if !sheet.roleTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text(sheet.roleTag)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(Color.white.opacity(0.86))
                                .lineLimit(1)
                        }
                    }

                    Text(impression.isEmpty ? sheet.favorabilityTier.promptDescription : impression)
                        .font(.caption)
                        .foregroundStyle(Color.white.opacity(0.9))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 8) {
                        if let onCallCharacter {
                            Button {
                                StoryHaptics.selection()
                                dismiss()
                                onCallCharacter(sheet.name)
                            } label: {
                                Label("@ 调用进本幕", systemImage: "at")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(Color.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(tierTint.opacity(0.92), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("story.profile.callSupporting.\(sheet.id.uuidString)")
                        }

                        Spacer(minLength: 4)
                        Text("点立绘看大图 · 双击翻面")
                            .font(.caption2)
                            .foregroundStyle(Color.white.opacity(0.75))
                    }
                }
                .padding(14)
            }
            .overlay(alignment: .topTrailing) {
                Button {
                    StoryHaptics.selection()
                    isFlippedBinding.wrappedValue.toggle()
                } label: {
                    Label("翻面", systemImage: "rectangle.2.swap")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.48), in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(10)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(cardBackdropGradient)
        } back: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("\(sheet.name) · 羁绊档案")
                        .font(.system(.subheadline, design: .serif).weight(.bold))
                        .foregroundStyle(tierTint)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button {
                        StoryHaptics.selection()
                        isFlippedBinding.wrappedValue = false
                    } label: {
                        Label("正面", systemImage: "rectangle.2.swap")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(tierTint)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(tierTint.opacity(0.15), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 6) {
                        if !impression.isEmpty {
                            dossierDetailRow(label: "最新印象", value: impression)
                        }
                        if !reason.isEmpty {
                            dossierDetailRow(label: "羁绊变动原因", value: reason)
                        }
                        dossierDetailRow(label: "外貌锚点", value: sheet.appearanceTokens)
                        dossierDetailRow(label: "常驻装束", value: sheet.outfitTokens)
                        dossierDetailRow(label: "武器与随身物", value: sheet.weaponAndPropsTokens)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Button {
                            StoryHaptics.selection()
                            triggerDirectPortrait(for: sheet, profile: nil)
                        } label: {
                            HStack(spacing: 4) {
                                if isDrawing {
                                    ProgressView()
                                        .tint(appearance.accent)
                                        .scaleEffect(0.65)
                                } else {
                                    Image(systemName: hasPortrait ? "arrow.clockwise" : "sparkles")
                                        .font(.caption2.weight(.semibold))
                                        .accessibilityHidden(true)
                                }
                                Text(isDrawing ? "绘制中…" : (hasPortrait ? "按主画风重绘" : "生成定妆照"))
                                    .font(.caption2.weight(.medium))
                            }
                            .foregroundStyle(appearance.accent)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(appearance.accentSoft.opacity(0.8), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(generatingPortraitID != nil)
                        .accessibilityIdentifier("story.profile.generateSupportingPortrait.\(sheet.id.uuidString)")
                    }
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(cardBackdropGradient)
        }
    }

    @ViewBuilder
    private func cardPortraitFullBleed(
        name: String,
        imagePath: String?,
        tint: Color,
        onTapImage: ((UIImage) -> Void)? = nil
    ) -> some View {
        let monogram = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1))
        let maxPixels = Int(520 * UIScreen.main.scale)
        StoryCachedLocalImageView(
            path: imagePath,
            maxPixelSize: maxPixels,
            alignment: .top,
            onTapImage: onTapImage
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
                Circle()
                    .strokeBorder(tint.opacity(0.45), lineWidth: 1.2)
                    .frame(width: 82, height: 82)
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
    private func characterPortraitAvatar(name: String, imagePath: String?, size: CGFloat) -> some View {
        let monogram = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1))
        let maxPixels = Int(max(size, 64) * UIScreen.main.scale)
        StoryCachedLocalImageView(
            path: imagePath,
            maxPixelSize: maxPixels,
            alignment: .center
        ) {
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [goldAccent.opacity(0.28), appearance.subtleSurface],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                Text(monogram.isEmpty ? "角" : monogram)
                    .font(.system(size: size * 0.42, weight: .bold, design: .serif))
                    .foregroundStyle(goldAccent)
            }
            .accessibilityHidden(true)
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .strokeBorder(goldAccent.opacity(0.6), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private func dossierDetailRow(label: String, value: String) -> some View {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(goldAccent)
                Text(trimmed)
                    .font(.caption)
                    .foregroundStyle(appearance.foreground.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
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
        let targetSessionID = session.id
        reloadLocalTask?.cancel()
        reloadLocalTask = Task {
            let loaded: (sheets: [StoryCharacterVisualSheet], templates: [StoryCharacterCardTemplate]) = await Task.detached(priority: .userInitiated) {
                let sheets = StoryCharacterVisualStore.load(sessionID: targetSessionID)
                let templates = (try? StoryCharacterCardStore.load()) ?? []
                return (sheets, templates)
            }.value
            await MainActor.run {
                guard !Task.isCancelled else { return }
                visualSheets = loaded.sheets
                savedTemplates = loaded.templates
                reloadLocalTask = nil
            }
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
        VStack(alignment: .leading, spacing: 12) {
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
        guard let sheet = StoryCharacterAutoPortraitCoordinator.ensureProtagonistSheetIfNeeded(
            sessionID: session.id,
            protagonistName: session.roleName
        ) else { return }
        reloadLocalState()
        triggerDirectPortrait(for: sheet, profile: buildDraftProfile())
    }

    private func triggerDirectPortrait(for sheet: StoryCharacterVisualSheet, profile: StoryCharacterProfile?) {
        errorMessage = nil
        feedbackMessage = nil
        guard let config = try? StoryImageModelVault.load() else {
            errorMessage = "请先配置生图模型后再生成角色定妆照。"
            return
        }
        let stylePreset = imageStyleStore.selectedPreset
        let stylePrompt = StoryCharacterAutoPortraitCoordinator.resolvedWorldAnchorPrompt(
            sessionID: session.id,
            fallbackGenre: .general
        )
        let directory = StoryCharacterAutoPortraitCoordinator.portraitsDirectory
        let turnIndex = max(
            sheet.effectiveTurnIndex,
            StoryContinuityLedgerStore.loadStateAnchor(sessionID: session.id).effectiveTurnIndex
        )
        generatingPortraitID = sheet.id
        Task { @MainActor in
            defer { generatingPortraitID = nil }
            do {
                _ = try await StoryImageGenerator.generateCharacterPortrait(
                    for: sheet,
                    stylePrompt: stylePrompt,
                    configuration: config,
                    sessionID: session.id,
                    effectiveTurnIndex: turnIndex,
                    directory: directory,
                    profile: profile,
                    stylePreset: stylePreset,
                    automatic: false
                )
                reloadLocalState()
                StoryHaptics.success()
                feedbackMessage = "已按当前主画风「\(stylePreset.name)」更新「\(sheet.name)」定妆照。"
            } catch is CancellationError {
                return
            } catch {
                errorMessage = "生成「\(sheet.name)」定妆照失败：\(error.localizedDescription)"
            }
        }
    }

    private func commitProfile() {
        let next = buildDraftProfile()
        isSaving = true
        errorMessage = nil
        Task { @MainActor in
            defer { isSaving = false }
            do {
                try await onSave(next)
                StoryCharacterAutoPortraitCoordinator.shared.enqueueAutoPortraits(
                    sessionID: session.id,
                    protagonistName: session.roleName,
                    profile: next
                )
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

@MainActor
struct StoryCharacterVisualManagerSheet: View {
    let sessionID: UUID
    let protagonistName: String?
    let appearance: LibraryAppearance
    var seedPrompt: String? = nil
    var defaultWorldGenre: StoryWorldGenre = .general
    var protagonistProfile: StoryCharacterProfile? = nil
    var embedded: Bool = false

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var autoPortraitCoordinator = StoryCharacterAutoPortraitCoordinator.shared
    @State private var worldProfile: StoryWorldVisualProfile = StoryWorldVisualProfile()
    @State private var sheets: [StoryCharacterVisualSheet] = []
    @State private var editingSheet: StoryCharacterVisualSheet?
    @State private var isCreatingNew = false
    @State private var generatingPortraitSheetID: UUID?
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
                    .navigationTitle("生图世界观与角色形象")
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
        .onAppear {
            reload()
        }
        .sheet(isPresented: $isCreatingNew) {
            StoryCharacterVisualEditorSheet(
                initial: StoryCharacterVisualSheet(
                    name: "",
                    isProtagonist: sheets.isEmpty,
                    appearanceTokens: seedPrompt ?? ""
                ),
                appearance: appearance
            ) { saved in
                StoryCharacterVisualStore.upsert(saved, sessionID: sessionID)
                reload()
            }
        }
        .sheet(item: $editingSheet) { target in
            StoryCharacterVisualEditorSheet(initial: target, appearance: appearance) { saved in
                StoryCharacterVisualStore.upsert(saved, sessionID: sessionID)
                reload()
            }
        }
        .accessibilityIdentifier("story.visuals.sheet")
    }

    private var visualManagerContent: some View {
        VStack(alignment: .leading, spacing: 14) {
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
                    Button {
                        StoryHaptics.selection()
                        autoPortraitCoordinator.retryFailedPortraits(sessionID: sessionID)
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
                    Text("角色形象采用“核心容貌锁定 + 服饰/武器随剧情变化”机制：跨幕保持主角与配角可辨认，但剧情换装、战损、换武器或日常无械时自动让位，不再僵硬套用旧衣旧剑。")
                        .font(.caption)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 10) {
                        Button {
                            isCreatingNew = true
                        } label: {
                            Label("新增角色形象", systemImage: "person.badge.plus")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(appearance.isDarkSurface ? Color.black.opacity(0.9) : Color.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 9)
                                .background(appearance.accent, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("story.visuals.add")

                        if let protagonistName, !protagonistName.isEmpty,
                           !sheets.contains(where: { $0.isProtagonist }) {
                            Button {
                                editingSheet = StoryCharacterVisualSheet(
                                    name: protagonistName,
                                    isProtagonist: true,
                                    appearanceTokens: seedPrompt ?? ""
                                )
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
                            Image(systemName: "person.2.crop.square.stack")
                                .font(.title2)
                                .foregroundStyle(appearance.secondary.opacity(0.7))
                            Text("暂未登记角色视觉形象")
                                .font(.subheadline.weight(.semibold))
                            Text("可随时登记主角和配角的发色、服饰、武器等特征，生图时将自动保持形象统一。")
                                .font(.caption)
                                .foregroundStyle(appearance.secondary)
                                .multilineTextAlignment(.center)
                        }
                        .padding(28)
                        .frame(maxWidth: .infinity)
                        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    } else {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(sheets) { sheet in
                                visualSheetRow(sheet)
                            }
                        }
                    }
        }
    }

    private func visualSheetRow(_ sheet: StoryCharacterVisualSheet) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(sheet.name)
                    .font(.subheadline.weight(.semibold))
                if sheet.isProtagonist {
                    Text("主角")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(appearance.accentSoft, in: Capsule())
                }
                if !sheet.roleTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(sheet.roleTag)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(appearance.foreground)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(appearance.subtleSurface, in: Capsule())
                }
                Text("好感：\(sheet.favorabilityTier.displayTitle)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(appearance.accentSoft, in: Capsule())
                if !sheet.aliases.isEmpty {
                    Text(sheet.aliases.joined(separator: " / "))
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Toggle("", isOn: Binding(
                    get: { sheet.locked },
                    set: { next in
                        var updated = sheet
                        updated.locked = next
                        StoryCharacterVisualStore.upsert(updated, sessionID: sessionID)
                        reload()
                    }
                ))
                .labelsHidden()
                .tint(appearance.accent)
            }

            HStack(alignment: .top, spacing: 12) {
                if let path = sheet.referenceImagePath,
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

            HStack(spacing: 6) {
                strategyBadge(sheet.allowSceneOutfitOverride ? "换装随剧情" : "服饰固定")
                strategyBadge("武器：\(sheet.weaponCarryMode.displayTitle)")
            }
            if !sheet.lastChangeNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text("近期演变：\(sheet.lastChangeNote)")
                    .font(.caption2)
                    .foregroundStyle(appearance.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 12) {
                let hasPortrait = (sheet.referenceImagePath?.isEmpty == false)
                let isGenerating = generatingPortraitSheetID == sheet.id
                Button {
                    generatePortrait(for: sheet)
                } label: {
                    HStack(spacing: 4) {
                        if isGenerating {
                            ProgressView()
                                .tint(appearance.accent)
                                .scaleEffect(0.75)
                        } else {
                            Image(systemName: "person.crop.rectangle.stack")
                        }
                        Text(isGenerating ? "生成中…" : (hasPortrait ? "重生成定妆照" : "生成定妆照"))
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(appearance.accentSoft, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(generatingPortraitSheetID != nil)

                Button("编辑") {
                    editingSheet = sheet
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(appearance.accent)
                .buttonStyle(.plain)

                Button("删除") {
                    StoryCharacterVisualStore.delete(id: sheet.id, sessionID: sessionID)
                    reload()
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(appearance.sealAccent)
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(sheet.locked ? appearance.accent.opacity(0.45) : appearance.edge.opacity(0.65), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }

    private func generatePortrait(for sheet: StoryCharacterVisualSheet) {
        portraitErrorMessage = nil
        guard let config = try? StoryImageModelVault.load() else {
            portraitErrorMessage = "请先配置生图模型后再生成角色定妆照。"
            return
        }
        let directory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("StoryCharacterPortraits", isDirectory: true)
        let stylePrompt = worldProfile.enabled
            ? [effectiveWorldGenre.imageWorldAnchorTokens, worldProfile.customWorldTokens]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .joined(separator: ", ")
            : ""
        let turnIndex = max(sheet.effectiveTurnIndex, StoryContinuityLedgerStore.loadStateAnchor(sessionID: sessionID).effectiveTurnIndex)
        let stylePreset = StoryImageStyleObservableStore.shared.selectedPreset
        generatingPortraitSheetID = sheet.id
        Task { @MainActor in
            defer { generatingPortraitSheetID = nil }
            do {
                _ = try await StoryImageGenerator.generateCharacterPortrait(
                    for: sheet,
                    stylePrompt: stylePrompt,
                    configuration: config,
                    sessionID: sessionID,
                    effectiveTurnIndex: turnIndex,
                    directory: directory,
                    profile: sheet.isProtagonist ? protagonistProfile : nil,
                    stylePreset: stylePreset,
                    automatic: false
                )
                reload()
                StoryHaptics.success()
            } catch {
                portraitErrorMessage = "生成定妆照失败：\(error.localizedDescription)"
            }
        }
    }

    private var worldAnchorCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "globe.asia.australia")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .accessibilityHidden(true)
                Text("世界观生图锚点")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text(effectiveWorldGenre.rawValue)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(appearance.accentSoft, in: Capsule())
            }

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
                    Text("确保中式修仙、武侠、现代等题材符合原著文化与建筑风貌，避免生图模型偏移成西幻或异域人种。")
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
        .padding(14)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(worldProfile.enabled ? appearance.accent.opacity(0.4) : appearance.edge.opacity(0.65), lineWidth: 0.75)
                .allowsHitTesting(false)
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
            Text(text)
                .font(.caption)
                .foregroundStyle(appearance.foreground)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func reload() {
        worldProfile = StoryWorldVisualStore.load(sessionID: sessionID)
        sheets = StoryCharacterVisualStore.load(sessionID: sessionID)
    }
}

@MainActor
private struct StoryCharacterVisualEditorSheet: View {
    let initial: StoryCharacterVisualSheet
    let appearance: LibraryAppearance
    let onSave: (StoryCharacterVisualSheet) -> Void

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
        onSave: @escaping (StoryCharacterVisualSheet) -> Void
    ) {
        self.initial = initial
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
        _referenceImagePath = State(initialValue: initial.referenceImagePath)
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
                VStack(alignment: .leading, spacing: 14) {
                    editorField("角色名", text: $name, multiline: false)
                    editorField("别名 / 英文名（逗号分隔，用于匹配 [img: ...]）", text: $aliasesText, multiline: false)
                    editorField("身份定位 / 角色标签（如：同门师姐、宿敌、神秘掌柜）", text: $roleTag, multiline: false)
                    Toggle("标记为主角", isOn: $isProtagonist).tint(appearance.accent)
                    Toggle("启用该角色形象管理", isOn: $locked).tint(appearance.accent)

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
                                Text(URL(fileURLWithPath: path).lastPathComponent)
                                    .font(.caption2)
                                    .foregroundStyle(appearance.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button("清除定妆照") {
                                referenceImagePath = nil
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(appearance.sealAccent)
                            .buttonStyle(.plain)
                        }
                        .padding(10)
                        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    editorField("不变辨识核：面部特征、族群、发色、瞳色与标志印记（跨幕锁定）", text: $appearanceTokens, multiline: true)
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
                        let result = StoryCharacterVisualSheet(
                            id: initial.id,
                            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                            aliases: aliases,
                            isProtagonist: isProtagonist,
                            appearanceTokens: appearanceTokens.trimmingCharacters(in: .whitespacesAndNewlines),
                            outfitTokens: outfitTokens.trimmingCharacters(in: .whitespacesAndNewlines),
                            weaponAndPropsTokens: weaponTokens.trimmingCharacters(in: .whitespacesAndNewlines),
                            allowSceneOutfitOverride: allowSceneOutfitOverride,
                            weaponCarryMode: weaponCarryMode,
                            lastChangeNote: lastChangeNote.trimmingCharacters(in: .whitespacesAndNewlines),
                            locked: locked,
                            referenceImagePath: referenceImagePath,
                            roleTag: roleTag.trimmingCharacters(in: .whitespacesAndNewlines),
                            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines),
                            favorabilityTier: favorabilityTier,
                            favorabilityImpression: favorabilityImpression.trimmingCharacters(in: .whitespacesAndNewlines),
                            favorabilityReason: favorabilityReason.trimmingCharacters(in: .whitespacesAndNewlines),
                            favorabilityUpdatedAtTurn: initial.favorabilityUpdatedAtTurn,
                            effectiveTurnIndex: initial.effectiveTurnIndex
                        )
                        onSave(result)
                        dismiss()
                    }
                    .font(AppVisualStyle.actionFont)
                    .foregroundStyle(appearance.accent)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
                            Label("将当前输入框内容存为常用收藏", systemImage: "star.badge.plus")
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
            stageSummaryCard
            stateAnchorCard
            continuityLedgerCard
        }
        .onAppear {
            reloadContinuityState()
        }
        .onChange(of: isRunningStageSummary) { running in
            if !running {
                reloadContinuityState()
            }
        }
        .onChange(of: latestStageSummary) { _ in
            reloadContinuityState()
        }
    }

    private func reloadContinuityState() {
        facts = StoryContinuityLedgerStore.load(sessionID: sessionID)
        stateAnchor = StoryContinuityLedgerStore.loadStateAnchor(sessionID: sessionID)
        contradictions = StoryContinuityLedgerStore.lastContradictions(sessionID: sessionID)
        draftCurrentTime = stateAnchor.currentTime
        draftCurrentLocation = stateAnchor.currentLocation
    }

    private var stateAnchorCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("当前场景与随身状态锚点（State Anchor）", systemImage: "location.viewfinder")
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
                        HStack(spacing: 6) {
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
                        HStack(spacing: 6) {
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
                VStack(alignment: .leading, spacing: 6) {
                    Label("已拦截设定冲突诊断（\(contradictions.count)）", systemImage: "exclamationmark.shield.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(appearance.sealAccent)
                    ForEach(Array(contradictions.enumerated()), id: \.offset) { _, item in
                        VStack(alignment: .leading, spacing: 3) {
                            Text("[\(item.kind.displayTitle)] \(item.subject) · 第\(item.turnIndex)幕")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(appearance.foreground)
                            Text("已锁定事实：\(item.existingFact.detail)")
                                .font(.caption2)
                                .foregroundStyle(appearance.secondary)
                            Text("拦截冲突项：\(item.rejectedCandidate.detail)（\(item.reason)）")
                                .font(.caption2)
                                .foregroundStyle(appearance.sealAccent)
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(appearance.sealSoft.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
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
    private var stageSummaryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("自动阶段摘要", systemImage: "doc.text.magnifyingglass")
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
                    Text(summaryError)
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

            if let latestStageSummary, !latestStageSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(latestStageSummary)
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
                        facts = StoryContinuityLedgerStore.upsert(item, sessionID: sessionID)
                        newSubject = ""
                        newDetail = ""
                        isAddingFact = false
                        StoryHaptics.success()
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
                ForEach(facts) { item in
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(item.kind.displayTitle)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(appearance.accent)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(appearance.accentSoft, in: Capsule())
                                Text(item.subject)
                                    .font(.caption.weight(.semibold))
                                if let seq = item.turnSequence {
                                    Text("第\(seq)幕")
                                        .font(.caption2)
                                        .foregroundStyle(appearance.secondary)
                                }
                            }
                            Text(item.detail)
                                .font(.caption)
                                .foregroundStyle(appearance.foreground)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 4)
                        Button {
                            StoryContinuityLedgerStore.delete(id: item.id, sessionID: sessionID)
                            facts = StoryContinuityLedgerStore.load(sessionID: sessionID)
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption2)
                                .foregroundStyle(appearance.sealAccent)
                                .padding(4)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(10)
                    .background(appearance.subtleSurface.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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

    private var resolvedPresetID: String? {
        if let trimmed = presetID?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            return trimmed
        }
        let global = UserDefaults.standard.string(forKey: "story.globalPresetID")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return global.isEmpty ? nil : global
    }

    private var allEnabledButtonTasks: [StoryPresetScheduledTask] {
        var seen = Set<String>()
        var result: [StoryPresetScheduledTask] = []
        let combined = globalTasks + (hasActiveSession ? characterTasks : []) + (version?.scheduledTasks ?? [])
        for task in combined where task.buttonActivated && !task.disabled {
            if seen.insert(task.id).inserted {
                result.append(task)
            }
        }
        return result
    }

    var body: some View {
        Group {
            if embedded {
                tasksScrollContent
            } else {
                NavigationStack {
                    tasksScrollContent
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
                Picker("任务作用域", selection: $selectedScope) {
                    ForEach(TaskScopeTab.allCases) { scope in
                        Text(scope.rawValue).tag(scope)
                    }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("story.scheduledTasks.scopeSegmented")

                if let statusMessage, !statusMessage.isEmpty {
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(appearance.accent)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(appearance.accentSoft.opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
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
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles.tv")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                Text(version.map { "当前预设：\($0.summary.name)" } ?? "未选择活跃预设")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                Spacer(minLength: 4)
                if let count = version?.scheduledTasks.count, count > 0 {
                    Text("\(count) 项任务")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(appearance.accentSoft, in: Capsule())
                }
            }
            Text("动态解析当前导入预设内的 scheduledTasks、关联条目开关与 <<taskjs>> 交互脚本面板；所有修改自动持久化至预设快照与当前分支变量。")
                .font(.caption2)
                .foregroundStyle(appearance.secondary)
            Divider()
                .overlay(appearance.edge.opacity(0.6))
                .padding(.vertical, 4)
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("启用循环任务")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                    Text("总开关：控制预设与自定义周期任务，以及随预设附带的 `<<taskjs>>` 后台脚本。关闭后仅保留手动面板运行。")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Toggle("启用循环任务", isOn: $masterTasksEnabled)
                    .labelsHidden()
                    .tint(appearance.accent)
                    .accessibilityLabel("启用循环任务")
                    .accessibilityIdentifier("story.presetTasks.masterToggle")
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

    private func quickLaunchButtonsBar(_ buttonTasks: [StoryPresetScheduledTask]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "capsule.lefthalf.filled")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.accent)
                Text("按钮栏")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(appearance.foreground)
                Spacer(minLength: 4)
                Text("\(buttonTasks.count) 个快捷脚本")
                    .font(.caption2)
                    .foregroundStyle(appearance.secondary)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(buttonTasks) { task in
                        Button {
                            activeScriptTask = task
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "terminal.fill")
                                    .font(.caption2.weight(.semibold))
                                Text(task.name)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(appearance.accent)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(appearance.accentSoft.opacity(0.85), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(12)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                .allowsHitTesting(false)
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
        VStack(alignment: .leading, spacing: 6) {
            Label("「\(presetName)」无周期任务", systemImage: "tray")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(appearance.foreground)
            Text("当前预设未定义 scheduledTasks 任务列表。")
                .font(.caption)
                .foregroundStyle(appearance.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
    private func customTasksActionBar(scope: StoryCustomTaskScope) -> some View {
        HStack(spacing: 8) {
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
                    Text("+ 新建任务")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(Color.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(appearance.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)

            Button {
                pickerHandoff.present(kind: .pluginRuleJSON, allowedExtensions: ["json"]) { _, outcome in
                    handleImportedTaskOutcome(outcome, scope: scope)
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "square.and.arrow.down")
                        .font(.caption.weight(.semibold))
                    Text("导入任务 (.json)")
                        .font(.caption.weight(.semibold))
                }
                .foregroundStyle(appearance.accent)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(appearance.accentSoft.opacity(0.85), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)

            Spacer(minLength: 0)
        }
    }

    private func emptyCustomTasksCard(scopeTitle: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("暂无\(scopeTitle)", systemImage: "tray")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(appearance.foreground)
            Text("点击上方「+ 新建任务」或「导入任务 (.json)」添加自定义周期任务。")
                .font(.caption)
                .foregroundStyle(appearance.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var inactiveCharacterScopeCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("未进入故事剧场", systemImage: "person.crop.circle.badge.exclamationmark")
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
                Section("任务基础信息") {
                    TextField("任务名称（例如：剧情状态总结）", text: $newTaskName)
                    Stepper(value: $newTaskInterval, in: 0...100) {
                        HStack {
                            Text("自动间隔")
                            Spacer()
                            Text(newTaskInterval <= 0 ? "0（仅手动）" : "每 \(newTaskInterval) 幕")
                                .foregroundStyle(.secondary)
                        }
                    }
                    Stepper(value: $newTaskHistoryDepth, in: 1...100) {
                        HStack {
                            Text("历史幕数 (historyDepth)")
                            Spacer()
                            Text("\(newTaskHistoryDepth) 幕")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Section("任务提示词") {
                    TextField("输入任务执行提示词（可用 [标签]...[/标签] 提取变量）", text: $newTaskPrompt, axis: .vertical)
                        .lineLimit(4...10)
                }
            }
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
                            historyDepth: max(1, newTaskHistoryDepth)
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
        let hasTaskJS = task.buttonActivated || (task.commands.contains("<<taskjs>>") && task.scaffold.isEmpty)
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
            if let defaultSummaryModelName, !defaultSummaryModelName.isEmpty {
                return "默认摘要 · \(defaultSummaryModelName)"
            }
            return "跟随默认摘要模型"
        }()

        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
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
                            Text("轨迹提示词 \(task.scaffold.count) 条")
                                .font(.caption2)
                                .foregroundStyle(appearance.secondary)
                        }
                    }
                    Text("时机：\(task.triggerTiming) · 楼层：\(task.floorType)")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                    HStack(spacing: 4) {
                        Image(systemName: "cpu")
                            .font(.system(size: 9, weight: .semibold))
                        Text(activeModelBadgeText)
                            .font(.caption2)
                            .lineLimit(1)
                    }
                    .foregroundStyle(assignedProfile != nil ? appearance.accent : appearance.secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(
                        (assignedProfile != nil ? appearance.accentSoft.opacity(0.75) : appearance.subtleSurface),
                        in: Capsule()
                    )
                }
                Spacer(minLength: 4)
                Toggle(
                    "自动运行",
                    isOn: Binding(
                        get: { task.autoEnabled && !task.disabled },
                        set: { enabled in
                            var updated = task
                            updated.autoEnabled = enabled
                            updated.disabled = !enabled
                            Task { await saveTask(updated, customScope: customScope) }
                        }
                    )
                )
                .labelsHidden()
                .tint(appearance.accent)
            }

            if hasTaskJS {
                Button {
                    activeScriptTask = task
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "terminal.fill")
                            .font(.caption.weight(.semibold))
                        Text("打开脚本面板 (WebView 宿主兼容)")
                            .font(.caption.weight(.semibold))
                        Spacer(minLength: 4)
                        Image(systemName: "arrow.up.forward.app")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(appearance.accent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(appearance.accentSoft.opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("执行模型")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(appearance.foreground)
                    Spacer(minLength: 4)
                    Menu {
                        Button {
                            var updated = task
                            updated.assignedProfileID = nil
                            Task { await saveTask(updated, customScope: customScope) }
                        } label: {
                            HStack {
                                Text("跟随默认摘要模型")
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
                            Text(assignedProfile.map { "\($0.name) · \($0.model)" } ?? "跟随默认摘要模型")
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(appearance.accent)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(appearance.accentSoft.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                }
                Stepper(
                    value: Binding(
                        get: { max(0, task.interval) },
                        set: { newVal in
                            var updated = task
                            updated.interval = max(0, newVal)
                            Task { await saveTask(updated, customScope: customScope) }
                        }
                    ),
                    in: 0...100
                ) {
                    HStack {
                        Text("自动间隔")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.foreground)
                        Spacer()
                        Text(task.interval <= 0 ? "0（仅手动）" : "每 \(task.interval) 幕自动运行")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(appearance.accent)
                    }
                }

                Stepper(
                    value: Binding(
                        get: { max(1, task.historyDepth ?? 5) },
                        set: { newVal in
                            var updated = task
                            updated.historyDepth = max(1, newVal)
                            Task { await saveTask(updated, customScope: customScope) }
                        }
                    ),
                    in: 1...100
                ) {
                    HStack {
                        Text("历史幕数 (historyDepth)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(appearance.foreground)
                        Spacer()
                        Text("\(max(1, task.historyDepth ?? 5)) 幕")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(appearance.secondary)
                    }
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
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(10)
            .background(appearance.subtleSurface.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            if !task.scaffold.isEmpty || (customScope != nil && !task.commands.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                Button {
                    Task { await runTaskNow(task, presetID: currentVersion?.summary.id, customScope: customScope) }
                } label: {
                    HStack(spacing: 6) {
                        if isRunning {
                            ProgressView().tint(Color.white).scaleEffect(0.8)
                        } else {
                            Image(systemName: "play.fill")
                                .font(.caption.weight(.semibold))
                        }
                        Text(isRunning ? "正在运行任务…" : (hasActiveSession ? "立即运行任务" : "请在故事剧场中运行"))
                            .font(.caption.weight(.semibold))
                    }
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .background(hasActiveSession ? appearance.accent : appearance.secondary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(runningTaskID != nil || !hasActiveSession)
            }

            HStack(spacing: 8) {
                Button {
                    exportTaskJSON(task)
                } label: {
                    Label("导出 JSON", systemImage: "square.and.arrow.up")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(appearance.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(appearance.accentSoft.opacity(0.65), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)

                if let customScope {
                    Button(role: .destructive) {
                        deleteCustomTask(task, scope: customScope)
                    } label: {
                        Label("删除", systemImage: "trash")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(Color.red)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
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
        .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(appearance.edge.opacity(0.75), lineWidth: 0.75)
                .allowsHitTesting(false)
        }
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
                if let pid = resolvedPresetID {
                    version = try await service.storyPresetVersion(id: pid)
                } else {
                    version = nil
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
        current.scheduledTasks[idx] = updatedTask
        savingTaskID = updatedTask.id
        defer { savingTaskID = nil }
        do {
            let saved = try await service.updateStoryPresetVersion(current)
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
        let old = current.entries[index]
        current.entries[index] = StoryPresetEntry(
            identifier: old.identifier,
            name: old.name,
            role: old.role,
            enabled: enabled,
            content: old.content,
            isHistory: old.isHistory,
            injectionPosition: old.injectionPosition,
            injectionDepth: old.injectionDepth,
            injectionOrder: old.injectionOrder,
            injectionTriggers: old.injectionTriggers
        )
        do {
            let saved = try await service.updateStoryPresetVersion(current)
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
        guard let service else { return }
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
        case importedScripts = "已导入脚本"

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
    @State private var selectedTab: Tab = .presetTasks
    @State private var importedPlugins: [StoryDeclarativePluginSpec] = []
    @State private var activeScriptPlugin: StoryDeclarativePluginSpec?

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("扩展与状态分区", selection: $selectedTab) {
                    ForEach(Tab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 10)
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
            .onAppear {
                Task {
                    let loaded = await Task.detached(priority: .userInitiated) {
                        StoryDeclarativePluginSettings.loadAll()
                    }.value
                    await MainActor.run {
                        importedPlugins = loaded
                    }
                }
            }
            .sheet(item: $activeScriptPlugin) { plugin in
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
                let initialButtons = StoryDeclarativePluginSettings.loadMetadataMap()[plugin.id]?.scriptButtons ?? []
                StoryTaskJSWebViewSheet(
                    sessionID: sessionID,
                    task: hostTask,
                    version: emptyVersion,
                    variables: [:],
                    service: service,
                    appearance: appearance,
                    initialScriptButtons: initialButtons,
                    onVersionUpdated: { _ in },
                    onVariablesUpdated: { _ in }
                )
            }
        }
        .accessibilityIdentifier("story.extensionsHub.sheet")
    }

    private var importedScriptsTabContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if importedPlugins.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Label("暂无已导入脚本", systemImage: "doc.badge.plus")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(appearance.foreground)
                        Text("在「酒馆工坊」导入第三方声明式插件或扩展脚本后，可在此统一开关或打开脚本面板。")
                            .font(.caption)
                            .foregroundStyle(appearance.secondary)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(appearance.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                } else {
                    ForEach(importedPlugins) { plugin in
                        importedPluginCard(plugin)
                    }
                }
            }
            .padding(16)
        }
        .background(appearance.page.ignoresSafeArea())
    }

    private func importedPluginCard(_ plugin: StoryDeclarativePluginSpec) -> some View {
        let hasScript = !(plugin.scriptSource?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(plugin.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(appearance.foreground)
                    Text(hasScript ? "包含可执行脚本 · ST-Host 宿主支持" : "工具 \(plugin.tools.count) · 规则 \(plugin.rules.count)")
                        .font(.caption2)
                        .foregroundStyle(appearance.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                Toggle(
                    "启用脚本",
                    isOn: Binding(
                        get: { plugin.enabled },
                        set: { enabled in
                            if let idx = importedPlugins.firstIndex(where: { $0.id == plugin.id }) {
                                importedPlugins[idx] = StoryDeclarativePluginSettings.updatingEnabled(importedPlugins[idx], to: enabled)
                                StoryDeclarativePluginSettings.saveAll(importedPlugins)
                            }
                        }
                    )
                )
                .labelsHidden()
                .tint(appearance.accent)
            }

            if hasScript {
                Button {
                    activeScriptPlugin = plugin
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "terminal.fill")
                            .font(.caption.weight(.semibold))
                        Text("打开脚本面板")
                            .font(.caption.weight(.semibold))
                        Spacer(minLength: 4)
                        Image(systemName: "arrow.up.forward.app")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(appearance.accent)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .background(appearance.accentSoft.opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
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

// MARK: - <<taskjs>> WebView Host Sheet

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
    @State private var isRunningTask = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let bridgeNotice, !bridgeNotice.isEmpty {
                    HStack(spacing: 6) {
                        if isRunningTask {
                            ProgressView().tint(appearance.accent).scaleEffect(0.75)
                        } else {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(appearance.accent)
                        }
                        Text(bridgeNotice)
                            .font(.caption)
                            .foregroundStyle(appearance.foreground)
                            .lineLimit(2)
                        Spacer(minLength: 4)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(appearance.surface)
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
                    onClose: {
                        dismiss()
                    }
                )
                .ignoresSafeArea(edges: .bottom)
            }
            .background(appearance.page.ignoresSafeArea())
            .navigationTitle(task.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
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
        webView.isOpaque = false
        webView.backgroundColor = .clear
        context.coordinator.webView = webView
        context.coordinator.loadScriptHTML(into: webView)
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.parent = self
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.configuration.userContentController.removeScriptMessageHandler(forName: "xbTaskBridge")
    }

    @MainActor
    final class Coordinator: NSObject, WKScriptMessageHandler {
        var parent: StoryTaskJSWebViewRepresentable
        weak var webView: WKWebView?
        private var currentVersion: StoryPresetVersion
        private var currentVariables: [String: String]

        init(parent: StoryTaskJSWebViewRepresentable) {
            self.parent = parent
            self.currentVersion = parent.version
            self.currentVariables = parent.variables
        }

        func loadScriptHTML(into webView: WKWebView) {
            Task { @MainActor [weak self, weak webView] in
                guard let self, let webView else { return }
                var turns: [StoryTurn] = []
                var userName = "User"
                var charName = "Character"
                if let service = self.parent.service {
                    turns = (try? await service.store.storyTurns(sessionID: self.parent.sessionID)) ?? []
                    if let sessions = try? await service.store.storySessions(),
                       let session = sessions.first(where: { $0.id == self.parent.sessionID }) {
                        let trimmedRole = session.roleName.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmedRole.isEmpty { userName = trimmedRole }
                        let trimmedBook = session.bookTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmedBook.isEmpty { charName = trimmedBook }
                    }
                }
                let html = self.makeHTML(turns: turns, name1: userName, name2: charName)
                webView.loadHTMLString(html, baseURL: URL(string: "https://localhost/"))
            }
        }

        func makeHTML(turns: [StoryTurn] = [], name1: String = "User", name2: String = "Character") -> String {
            let rawScript = Self.stripTaskJSTag(from: parent.task.commands)
            let rewrittenScript = Self.rewriteRelativeImports(in: rawScript)
            let tasksPayload = Self.serializeTasksForJS(currentVersion.scheduledTasks)
            let activeModelName = (try? StoryModelVault.load())?.model
            let oaiSettingsPayload = Self.serializeOAISettingsForJS(currentVersion.entries, modelName: activeModelName)
            let hiddenModelControls = Self.hiddenModelControlsHTML(modelName: activeModelName)
            let variablesPayload = Self.serializeVariablesForJS(currentVariables)
            let chatPayload = Self.serializeChatForJS(turns: turns, name1: name1, name2: name2)
            let savedProfilesPayload = Self.serializeSavedProfilesForJS()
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
                let rewritten = Self.rewriteRelativeImports(in: stripped)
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
                (function setupSafeStorage() {
                  const memStore = {};
                  const safeStorage = {
                    getItem: function(k) { return Object.prototype.hasOwnProperty.call(memStore, String(k)) ? memStore[String(k)] : null; },
                    setItem: function(k, v) { memStore[String(k)] = String(v); },
                    removeItem: function(k) { delete memStore[String(k)]; },
                    clear: function() { Object.keys(memStore).forEach(function(k) { delete memStore[k]; }); },
                    key: function(i) { const ks = Object.keys(memStore); return ks[i] !== undefined ? ks[i] : null; },
                    get length() { return Object.keys(memStore).length; }
                  };
                  window.__stSafeStorage = safeStorage;
                  try {
                    const testKey = '__st_storage_probe__';
                    window.localStorage.setItem(testKey, '1');
                    window.localStorage.removeItem(testKey);
                  } catch (_) {
                    try {
                      Object.defineProperty(window, 'localStorage', {
                        configurable: true,
                        enumerable: true,
                        get: function() { return safeStorage; }
                      });
                    } catch (__) {}
                  }
                })();

                (function setupJQueryShim() {
                  if (window.jQuery && window.$) return;
                  function isHtmlString(str) {
                    return typeof str === 'string' && str.trim().charAt(0) === '<';
                  }
                  function parseHtml(html) {
                    const tpl = document.createElement('template');
                    tpl.innerHTML = String(html || '').trim();
                    return Array.prototype.slice.call(tpl.content.childNodes);
                  }
                  function toNodes(input) {
                    if (!input) return [];
                    if (input instanceof JQ) return input.els.slice();
                    if (typeof input === 'string') {
                      return isHtmlString(input) ? parseHtml(input) : [document.createTextNode(input)];
                    }
                    if (input.nodeType) return [input];
                    if (Array.isArray(input) || (typeof input.length === 'number' && typeof input !== 'function')) {
                      const out = [];
                      for (let i = 0; i < input.length; i++) {
                        const sub = toNodes(input[i]);
                        for (let j = 0; j < sub.length; j++) out.push(sub[j]);
                      }
                      return out;
                    }
                    return [];
                  }
                  function JQ(selector, context) {
                    this.els = [];
                    if (!selector) {
                      this.length = 0;
                      return;
                    }
                    if (typeof selector === 'function') {
                      if (document.readyState === 'loading') {
                        document.addEventListener('DOMContentLoaded', selector);
                      } else {
                        setTimeout(selector, 0);
                      }
                      this.length = 0;
                      return;
                    }
                    if (selector instanceof JQ) {
                      this.els = selector.els.slice();
                    } else if (typeof selector === 'string') {
                      const trimmed = selector.trim();
                      if (isHtmlString(trimmed)) {
                        this.els = parseHtml(trimmed);
                      } else {
                        const root = (context instanceof JQ ? context.els[0] : context) || document;
                        try {
                          this.els = Array.prototype.slice.call(root.querySelectorAll(trimmed));
                        } catch (_) {
                          this.els = [];
                        }
                      }
                    } else if (selector === window || selector === document || selector.nodeType) {
                      this.els = [selector];
                    } else if (Array.isArray(selector) || typeof selector.length === 'number') {
                      this.els = Array.prototype.slice.call(selector).filter(Boolean);
                    }
                    this.length = this.els.length;
                    for (let i = 0; i < this.els.length; i++) this[i] = this.els[i];
                  }
                  JQ.prototype.each = function(fn) {
                    for (let i = 0; i < this.els.length; i++) {
                      if (fn.call(this.els[i], i, this.els[i]) === false) break;
                    }
                    return this;
                  };
                  JQ.prototype.map = function(fn) {
                    const out = [];
                    for (let i = 0; i < this.els.length; i++) {
                      const v = fn.call(this.els[i], i, this.els[i]);
                      if (v !== null && v !== undefined) out.push(v);
                    }
                    return new JQ(out);
                  };
                  JQ.prototype.append = function() {
                    const args = arguments;
                    return this.each(function(idx, el) {
                      if (!el || !el.appendChild) return;
                      for (let a = 0; a < args.length; a++) {
                        const nodes = toNodes(args[a]);
                        for (let n = 0; n < nodes.length; n++) {
                          el.appendChild(idx === 0 ? nodes[n] : nodes[n].cloneNode(true));
                        }
                      }
                    });
                  };
                  JQ.prototype.prepend = function() {
                    const args = arguments;
                    return this.each(function(idx, el) {
                      if (!el || !el.insertBefore) return;
                      for (let a = args.length - 1; a >= 0; a--) {
                        const nodes = toNodes(args[a]);
                        for (let n = nodes.length - 1; n >= 0; n--) {
                          el.insertBefore(idx === 0 ? nodes[n] : nodes[n].cloneNode(true), el.firstChild);
                        }
                      }
                    });
                  };
                  JQ.prototype.html = function(val) {
                    if (arguments.length === 0) return this.els[0] ? (this.els[0].innerHTML || '') : '';
                    return this.each(function(_, el) { if (el) el.innerHTML = String(val == null ? '' : val); });
                  };
                  JQ.prototype.text = function(val) {
                    if (arguments.length === 0) return this.els.map(function(e) { return e.textContent || ''; }).join('');
                    return this.each(function(_, el) { if (el) el.textContent = String(val == null ? '' : val); });
                  };
                  JQ.prototype.val = function(val) {
                    if (arguments.length === 0) return this.els[0] ? this.els[0].value : undefined;
                    return this.each(function(_, el) { if (el) el.value = val == null ? '' : val; });
                  };
                  JQ.prototype.attr = function(name, val) {
                    if (typeof name === 'object' && name) {
                      const keys = Object.keys(name);
                      return this.each(function(_, el) {
                        if (!el || !el.setAttribute) return;
                        keys.forEach(function(k) { el.setAttribute(k, String(name[k])); });
                      });
                    }
                    if (arguments.length === 1) return this.els[0] && this.els[0].getAttribute ? this.els[0].getAttribute(name) : undefined;
                    return this.each(function(_, el) {
                      if (!el || !el.setAttribute) return;
                      if (val === null) el.removeAttribute(name);
                      else el.setAttribute(name, String(val));
                    });
                  };
                  JQ.prototype.prop = function(name, val) {
                    if (arguments.length === 1) return this.els[0] ? this.els[0][name] : undefined;
                    return this.each(function(_, el) { if (el) el[name] = val; });
                  };
                  JQ.prototype.data = function(key, val) {
                    if (arguments.length === 0) return this.els[0] && this.els[0].dataset ? Object.assign({}, this.els[0].dataset) : {};
                    if (arguments.length === 1) return this.els[0] && this.els[0].dataset ? this.els[0].dataset[key] : undefined;
                    return this.each(function(_, el) { if (el && el.dataset) el.dataset[key] = String(val); });
                  };
                  JQ.prototype.on = function(events, selectorOrFn, maybeFn) {
                    const evList = String(events || '').split(/\\s+/).filter(Boolean);
                    const delegated = typeof selectorOrFn === 'string' && typeof maybeFn === 'function';
                    const handler = delegated ? maybeFn : selectorOrFn;
                    if (typeof handler !== 'function') return this;
                    return this.each(function(_, el) {
                      if (!el || !el.addEventListener) return;
                      el.__jqHandlers = el.__jqHandlers || [];
                      evList.forEach(function(ev) {
                        const baseEv = ev.split('.')[0];
                        const wrapped = function(e) {
                          if (delegated) {
                            const matched = e.target && e.target.closest ? e.target.closest(selectorOrFn) : null;
                            if (matched && el.contains(matched)) handler.call(matched, e);
                          } else {
                            handler.call(el, e);
                          }
                        };
                        el.__jqHandlers.push({ ev: ev, baseEv: baseEv, orig: handler, wrapped: wrapped });
                        el.addEventListener(baseEv, wrapped);
                      });
                    });
                  };
                  JQ.prototype.off = function(events, handler) {
                    const evList = events ? String(events).split(/\\s+/).filter(Boolean) : null;
                    return this.each(function(_, el) {
                      if (!el || !el.__jqHandlers) return;
                      el.__jqHandlers = el.__jqHandlers.filter(function(item) {
                        const matchEv = !evList || evList.indexOf(item.ev) !== -1 || evList.indexOf(item.baseEv) !== -1;
                        const matchFn = !handler || item.orig === handler;
                        if (matchEv && matchFn) {
                          el.removeEventListener(item.baseEv, item.wrapped);
                          return false;
                        }
                        return true;
                      });
                    });
                  };
                  JQ.prototype.click = function(fn) { return fn ? this.on('click', fn) : this.trigger('click'); };
                  JQ.prototype.change = function(fn) { return fn ? this.on('change', fn) : this.trigger('change'); };
                  JQ.prototype.trigger = function(ev) {
                    const name = String(ev || '').split('.')[0];
                    return this.each(function(_, el) {
                      if (!el || !el.dispatchEvent) return;
                      el.dispatchEvent(new Event(name, { bubbles: true, cancelable: true }));
                    });
                  };
                  JQ.prototype.find = function(sel) {
                    const out = [];
                    this.each(function(_, el) {
                      if (!el || !el.querySelectorAll) return;
                      try {
                        const found = el.querySelectorAll(sel);
                        for (let i = 0; i < found.length; i++) if (out.indexOf(found[i]) === -1) out.push(found[i]);
                      } catch (_) {}
                    });
                    return new JQ(out);
                  };
                  JQ.prototype.children = function(sel) {
                    const out = [];
                    this.each(function(_, el) {
                      if (!el || !el.children) return;
                      for (let i = 0; i < el.children.length; i++) {
                        const ch = el.children[i];
                        if (!sel || (ch.matches && ch.matches(sel))) out.push(ch);
                      }
                    });
                    return new JQ(out);
                  };
                  JQ.prototype.parent = function() {
                    const out = [];
                    this.each(function(_, el) {
                      if (el && el.parentElement && out.indexOf(el.parentElement) === -1) out.push(el.parentElement);
                    });
                    return new JQ(out);
                  };
                  JQ.prototype.closest = function(sel) {
                    const out = [];
                    this.each(function(_, el) {
                      if (el && el.closest) {
                        const m = el.closest(sel);
                        if (m && out.indexOf(m) === -1) out.push(m);
                      }
                    });
                    return new JQ(out);
                  };
                  JQ.prototype.addClass = function(cls) {
                    const parts = String(cls || '').split(/\\s+/).filter(Boolean);
                    return this.each(function(_, el) { if (el && el.classList) parts.forEach(function(c) { el.classList.add(c); }); });
                  };
                  JQ.prototype.removeClass = function(cls) {
                    const parts = String(cls || '').split(/\\s+/).filter(Boolean);
                    return this.each(function(_, el) { if (el && el.classList) parts.forEach(function(c) { el.classList.remove(c); }); });
                  };
                  JQ.prototype.toggleClass = function(cls, force) {
                    const parts = String(cls || '').split(/\\s+/).filter(Boolean);
                    return this.each(function(_, el) {
                      if (el && el.classList) parts.forEach(function(c) {
                        if (force === undefined) el.classList.toggle(c);
                        else el.classList.toggle(c, !!force);
                      });
                    });
                  };
                  JQ.prototype.hasClass = function(cls) {
                    return this.els.some(function(el) { return !!(el && el.classList && el.classList.contains(cls)); });
                  };
                  JQ.prototype.css = function(prop, val) {
                    if (typeof prop === 'object' && prop) {
                      const keys = Object.keys(prop);
                      return this.each(function(_, el) {
                        if (!el || !el.style) return;
                        keys.forEach(function(k) { el.style[k] = prop[k]; });
                      });
                    }
                    if (arguments.length === 1) return this.els[0] ? getComputedStyle(this.els[0])[prop] : '';
                    return this.each(function(_, el) { if (el && el.style) el.style[prop] = val; });
                  };
                  JQ.prototype.show = function() { return this.each(function(_, el) { if (el && el.style) el.style.display = ''; }); };
                  JQ.prototype.hide = function() { return this.each(function(_, el) { if (el && el.style) el.style.display = 'none'; }); };
                  JQ.prototype.is = function(sel) {
                    if (sel === ':checked') return !!(this.els[0] && this.els[0].checked);
                    if (sel === ':visible') return !!(this.els[0] && this.els[0].style && this.els[0].style.display !== 'none');
                    return this.els.some(function(el) { return !!(el && el.matches && el.matches(sel)); });
                  };
                  JQ.prototype.remove = function() {
                    return this.each(function(_, el) { if (el && el.parentNode) el.parentNode.removeChild(el); });
                  };
                  JQ.prototype.empty = function() {
                    return this.each(function(_, el) { if (el) el.innerHTML = ''; });
                  };
                  JQ.prototype.ready = function(fn) {
                    if (typeof fn === 'function') {
                      if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', fn);
                      else setTimeout(fn, 0);
                    }
                    return this;
                  };
                  function $(selector, context) { return new JQ(selector, context); }
                  $.fn = JQ.prototype;
                  $.ajax = function(opts) {
                    const url = typeof opts === 'string' ? opts : (opts && opts.url ? String(opts.url) : '');
                    const isRelative = url && !/^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(url) && !url.startsWith('//');
                    if (!isRelative) {
                      return Promise.reject(new Error('External $.ajax blocked by YueJing sandbox: ' + url));
                    }
                    return fetch(url, {
                      method: (opts && opts.type) || (opts && opts.method) || 'GET',
                      headers: (opts && opts.headers) || undefined,
                      body: (opts && opts.data && typeof opts.data !== 'string') ? JSON.stringify(opts.data) : (opts && opts.data)
                    }).then(function(r) { return r.text(); });
                  };
                  window.$ = $;
                  window.jQuery = $;
                })();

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
                let currentVariables = \(variablesPayload);
                const presetTaskMap = {};
                presetTaskMap[presetName] = initialTasks;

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
                      if (window.TavernHelper) {
                        window.TavernHelper.eventEmit(window.TavernHelper.getButtonEvent(btn.name));
                      }
                    });
                    bar.appendChild(el);
                  }
                }
                window.__xbRenderScriptButtonsBar = renderScriptButtonsBar;
                const extSettings = {
                  LittleWhiteBox: {
                    tasksEnabled: \(tasksEnabledLiteral),
                    presetTasks: presetTaskMap
                  },
                  xiaobai_ext: {
                    tasksEnabled: \(tasksEnabledLiteral),
                    presetTasks: presetTaskMap,
                    scheduledTasks: initialTasks
                  }
                };

                function postBridge(payload) {
                  if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.xbTaskBridge) {
                    window.webkit.messageHandlers.xbTaskBridge.postMessage(payload);
                  }
                }

                function syncPresetEntriesToHost() {
                  const oai = window.__stOpenAIModule && window.__stOpenAIModule.oai_settings;
                  if (!oai) return;
                  const orderGroup = Array.isArray(oai.prompt_order) && oai.prompt_order.length > 0
                    ? oai.prompt_order[0]
                    : null;
                  const orderList = (orderGroup && Array.isArray(orderGroup.order)) ? orderGroup.order : [];
                  postBridge({
                    type: 'syncPresetEntries',
                    order: orderList,
                    prompts: Array.isArray(oai.prompts) ? oai.prompts : []
                  });
                }

                function saveAllToHost() {
                  syncPresetEntriesToHost();
                  postBridge({ type: 'saveAllTasks', tasks: initialTasks });
                }

                window.__stScriptModule = {
                  saveSettings: saveAllToHost,
                  saveSettingsDebounced: saveAllToHost,
                  eventSource: {
                    on: function(ev, fn) { if (window.TavernHelper) window.TavernHelper.eventOn(ev, fn); },
                    emit: function(ev) {
                      if (window.TavernHelper) {
                        const args = Array.prototype.slice.call(arguments, 1);
                        return window.TavernHelper.eventEmit.apply(window.TavernHelper, [ev].concat(args));
                      }
                    }
                  },
                  event_types: {}
                };

                window.__stOpenAIModule = {
                  oai_settings: initialOAISettings,
                  sendOpenAIRequest: async function() { return ''; }
                };

                window.__stWorldInfoModule = {
                  world_info: {},
                  selected_world_info: [],
                  loadWorldInfo: async function() { return { entries: {} }; },
                  saveWorldInfo: async function() { return true; }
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
                  if (error) {
                    entry.reject(new Error(String(error)));
                  } else {
                    entry.resolve(result !== undefined && result !== null ? result : '');
                  }
                };

                const eventListeners = {};

                function deepMergeObject(target, source) {
                  if (!target || typeof target !== 'object' || !source || typeof source !== 'object') return target;
                  Object.keys(source).forEach(function(key) {
                    const srcVal = source[key];
                    const tgtVal = target[key];
                    if (srcVal && typeof srcVal === 'object' && !Array.isArray(srcVal) &&
                        tgtVal && typeof tgtVal === 'object' && !Array.isArray(tgtVal)) {
                      deepMergeObject(tgtVal, srcVal);
                    } else {
                      target[key] = srcVal;
                    }
                  });
                  return target;
                }

                window.TavernHelper = {
                  getVariables: function(opts) {
                    return Object.assign({}, currentVariables);
                  },
                  replaceVariables: function(nextVars, opts) {
                    if (nextVars && typeof nextVars === 'object') {
                      const normalized = {};
                      Object.keys(nextVars).forEach(function(k) {
                        const v = nextVars[k];
                        normalized[k] = (v === undefined || v === null) ? '' : (typeof v === 'string' ? v : JSON.stringify(v));
                      });
                      currentVariables = normalized;
                      postBridge({ type: 'replaceVariables', variables: currentVariables });
                    }
                    return Object.assign({}, currentVariables);
                  },
                  eventOn: function(eventName, handler) {
                    const key = String(eventName || '');
                    if (!key || typeof handler !== 'function') return function() {};
                    if (!eventListeners[key]) eventListeners[key] = [];
                    eventListeners[key].push(handler);
                    return function() {
                      if (!eventListeners[key]) return;
                      eventListeners[key] = eventListeners[key].filter(function(fn) { return fn !== handler; });
                    };
                  },
                  eventEmit: async function(eventName) {
                    const key = String(eventName || '');
                    const args = Array.prototype.slice.call(arguments, 1);
                    const list = eventListeners[key] ? eventListeners[key].slice() : [];
                    for (let i = 0; i < list.length; i++) {
                      try {
                        await list[i].apply(null, args);
                      } catch (_) {}
                    }
                    postBridge({ type: 'eventEmit', event: key });
                    return true;
                  },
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
                      return window.TavernHelper.generateRaw({ prompt: opts });
                    }
                    if (opts && typeof opts === 'object') {
                      const qPrompt = opts.quiet_prompt || opts.quietPrompt || opts.prompt || '';
                      return window.TavernHelper.generateRaw({
                        prompt: String(qPrompt),
                        systemPrompt: opts.systemPrompt || opts.system_prompt || null
                      });
                    }
                    return window.TavernHelper.generateRaw('');
                  },
                  triggerSlash: async function(cmd) {
                    return await window.STscript(cmd);
                  },
                  getButtonEvent: function(name) {
                    return 'xb_script_btn_' + String(name || '');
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
                    return window.TavernHelper.getScriptButtons();
                  },
                  replaceScriptButtons: function(btns) {
                    scriptButtons = normalizeScriptButtons(btns);
                    renderScriptButtonsBar();
                    return window.TavernHelper.getScriptButtons();
                  },
                  insertOrAssignVariables: function(vars) {
                    if (vars && typeof vars === 'object') {
                      Object.keys(vars).forEach(function(k) {
                        const v = vars[k];
                        currentVariables[k] = (v === undefined || v === null) ? '' : (typeof v === 'string' ? v : JSON.stringify(v));
                      });
                      postBridge({ type: 'replaceVariables', variables: currentVariables });
                    }
                    return Object.assign({}, currentVariables);
                  },
                  updateVariablesWith: function(fn) {
                    if (typeof fn === 'function') {
                      const draft = Object.assign({}, currentVariables);
                      const res = fn(draft);
                      return window.TavernHelper.replaceVariables(res && typeof res === 'object' ? res : draft);
                    }
                    return Object.assign({}, currentVariables);
                  },
                  deleteVariable: function(key) {
                    const k = String(key || '');
                    if (k && Object.prototype.hasOwnProperty.call(currentVariables, k)) {
                      delete currentVariables[k];
                      postBridge({ type: 'replaceVariables', variables: currentVariables });
                    }
                    return Object.assign({}, currentVariables);
                  },
                  getChatMessages: function(range, opts) {
                    const list = Array.isArray(initialChat) ? initialChat.map(function(m, idx) {
                      return Object.assign({ message_id: idx, message: m.mes || '', role: m.is_user ? 'user' : 'assistant' }, m);
                    }) : [];
                    if (range === undefined || range === null) return list;
                    if (typeof range === 'number') {
                      const i = range < 0 ? list.length + range : range;
                      return (i >= 0 && i < list.length) ? [list[i]] : [];
                    }
                    if (typeof range === 'string') {
                      const parts = range.split('-').map(function(s) { return parseInt(s.trim(), 10); });
                      if (parts.length === 2 && !isNaN(parts[0]) && !isNaN(parts[1])) {
                        const start = parts[0] < 0 ? Math.max(0, list.length + parts[0]) : parts[0];
                        const end = parts[1] < 0 ? list.length + parts[1] : parts[1];
                        return list.slice(start, end + 1);
                      }
                      const single = parseInt(range.trim(), 10);
                      if (!isNaN(single)) {
                        const i = single < 0 ? list.length + single : single;
                        return (i >= 0 && i < list.length) ? [list[i]] : [];
                      }
                    }
                    return list;
                  },
                  setChatMessages: function(messages) {
                    if (Array.isArray(messages)) {
                      messages.forEach(function(item) {
                        if (!item || typeof item !== 'object') return;
                        const id = typeof item.message_id === 'number' ? item.message_id : -1;
                        if (id >= 0 && id < initialChat.length) {
                          if (typeof item.message === 'string') initialChat[id].mes = item.message;
                          else if (typeof item.mes === 'string') initialChat[id].mes = item.mes;
                        }
                      });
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
                  setExtensionPrompt: function(key, value, position, depth) {
                    const id = String(key || '').trim();
                    if (!id) return false;
                    const text = value == null ? '' : String(value);
                    if (!text.trim()) {
                      postBridge({ type: 'uninjectPrompts', ids: [id] });
                    } else {
                      const pos = (position === 1 || position === 'in_chat') ? 'in_chat' : 'before_prompt';
                      postBridge({
                        type: 'injectPrompts',
                        items: [{ id: id, role: 'system', content: text, position: pos, depth: typeof depth === 'number' ? depth : 0, order: 0 }]
                      });
                    }
                    return true;
                  },
                  getWorldbookNames: function() {
                    return ['default'];
                  },
                  getCharWorldbookNames: function() {
                    return { primary: 'default', additional: [] };
                  },
                  getWorldbook: function(name) {
                    const callId = 'call_' + (nextHostCallId++);
                    return new Promise(function(resolve, reject) {
                      pendingHostCalls[callId] = { resolve: resolve, reject: reject };
                      postBridge({ type: 'getWorldbook', callId: callId, name: String(name || 'default') });
                    });
                  },
                  createWorldbookEntries: function(name, entries) {
                    const callId = 'call_' + (nextHostCallId++);
                    const list = Array.isArray(entries) ? entries : (entries ? [entries] : []);
                    return new Promise(function(resolve, reject) {
                      pendingHostCalls[callId] = { resolve: resolve, reject: reject };
                      postBridge({ type: 'upsertWorldbookEntries', callId: callId, name: String(name || 'default'), entries: list });
                    });
                  },
                  updateWorldbookWith: async function(name, updater) {
                    const current = await window.TavernHelper.getWorldbook(name);
                    if (typeof updater === 'function') {
                      const updated = await updater(Array.isArray(current) ? current : []);
                      if (Array.isArray(updated)) {
                        await window.TavernHelper.createWorldbookEntries(name, updated);
                        return updated;
                      }
                    }
                    return current;
                  },
                  getPreset: function(name) {
                    return initialOAISettings;
                  },
                  setPreset: function(name, data) {
                    if (data && typeof data === 'object') {
                      deepMergeObject(initialOAISettings, data);
                      syncPresetEntriesToHost();
                    }
                    return initialOAISettings;
                  }
                };

                window.getVariables = window.TavernHelper.getVariables;
                window.replaceVariables = window.TavernHelper.replaceVariables;
                window.insertOrAssignVariables = window.TavernHelper.insertOrAssignVariables;
                window.updateVariablesWith = window.TavernHelper.updateVariablesWith;
                window.deleteVariable = window.TavernHelper.deleteVariable;
                window.getChatMessages = window.TavernHelper.getChatMessages;
                window.setChatMessages = window.TavernHelper.setChatMessages;
                window.injectPrompts = window.TavernHelper.injectPrompts;
                window.uninjectPrompts = window.TavernHelper.uninjectPrompts;
                window.getWorldbookNames = window.TavernHelper.getWorldbookNames;
                window.getCharWorldbookNames = window.TavernHelper.getCharWorldbookNames;
                window.getWorldbook = window.TavernHelper.getWorldbook;
                window.createWorldbookEntries = window.TavernHelper.createWorldbookEntries;
                window.updateWorldbookWith = window.TavernHelper.updateWorldbookWith;
                window.getPreset = window.TavernHelper.getPreset;
                window.setPreset = window.TavernHelper.setPreset;
                window.eventOn = window.TavernHelper.eventOn;
                window.eventEmit = window.TavernHelper.eventEmit;
                window.generateRaw = window.TavernHelper.generateRaw;
                window.generateQuietPrompt = window.TavernHelper.generateQuietPrompt;
                window.triggerSlash = window.TavernHelper.triggerSlash;
                window.getButtonEvent = window.TavernHelper.getButtonEvent;
                window.getScriptButtons = window.TavernHelper.getScriptButtons;
                window.appendInexistentScriptButtons = window.TavernHelper.appendInexistentScriptButtons;
                window.replaceScriptButtons = window.TavernHelper.replaceScriptButtons;
                const stEventTypes = {
                  MESSAGE_SENT: 'message_sent',
                  MESSAGE_RECEIVED: 'message_received',
                  GENERATION_STARTED: 'generation_started',
                  GENERATION_AFTER_COMMANDS: 'generation_after_commands',
                  GENERATION_ENDED: 'generation_ended',
                  CHAT_COMPLETION_PROMPT_READY: 'chat_completion_prompt_ready',
                  CHAT_COMPLETION_SETTINGS_READY: 'chat_completion_settings_ready',
                  CHAT_CHANGED: 'chat_changed',
                  OAI_PRESET_CHANGED_AFTER: 'oai_preset_changed_after',
                  SETTINGS_UPDATED: 'settings_updated',
                  WORLDINFO_UPDATED: 'worldinfo_updated',
                  CHARACTER_EDITED: 'character_edited'
                };

                const stEventSource = {
                  events: eventListeners,
                  on: function(ev, fn) { return window.TavernHelper.eventOn(ev, fn); },
                  once: function(ev, fn) {
                    if (typeof fn !== 'function') return function() {};
                    let unsub = null;
                    unsub = window.TavernHelper.eventOn(ev, function() {
                      if (unsub) unsub();
                      return fn.apply(null, arguments);
                    });
                    return unsub;
                  },
                  emit: function(ev) {
                    const args = Array.prototype.slice.call(arguments, 1);
                    return window.TavernHelper.eventEmit.apply(window.TavernHelper, [ev].concat(args));
                  }
                };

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
                          getCompletionPresetByName: function() { return initialOAISettings; }
                        };
                      },
                      saveSettings: saveAllToHost,
                      saveSettingsDebounced: saveAllToHost,
                      generateRaw: window.TavernHelper.generateRaw,
                      generateQuietPrompt: window.TavernHelper.generateQuietPrompt,
                      setExtensionPrompt: window.TavernHelper.setExtensionPrompt,
                      injectPrompts: window.TavernHelper.injectPrompts,
                      uninjectPrompts: window.TavernHelper.uninjectPrompts,
                      getChatMessages: window.TavernHelper.getChatMessages,
                      setChatMessages: window.TavernHelper.setChatMessages
                    };
                  }
                };

                function splitSlashPipeline(raw) {
                  const out = [];
                  let cur = '';
                  let quote = null;
                  let escaped = false;
                  for (let i = 0; i < raw.length; i++) {
                    const ch = raw[i];
                    if (escaped) {
                      cur += ch;
                      escaped = false;
                      continue;
                    }
                    if (ch === '\\\\') {
                      cur += ch;
                      escaped = true;
                      continue;
                    }
                    if (quote) {
                      cur += ch;
                      if (ch === quote) quote = null;
                      continue;
                    }
                    if (ch === '"' || ch === "'" || ch === '`') {
                      quote = ch;
                      cur += ch;
                      continue;
                    }
                    if (ch === '|') {
                      const trimmed = cur.trim();
                      if (trimmed) out.push(trimmed);
                      cur = '';
                      continue;
                    }
                    cur += ch;
                  }
                  const tail = cur.trim();
                  if (tail) out.push(tail);
                  return out;
                }

                function decodeUrlSafeBase64UTF8(b64) {
                  const norm = String(b64 || '').replace(/-/g, '+').replace(/_/g, '/');
                  const pad = norm.length % 4 === 0 ? '' : '='.repeat(4 - (norm.length % 4));
                  const bin = atob(norm + pad);
                  const bytes = new Uint8Array(bin.length);
                  for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
                  return new TextDecoder('utf-8').decode(bytes);
                }

                function parseTop64Prompts(decoded) {
                  const ordered = [];
                  const regex = /(sys|user|assistant)\\s*=\\s*\\{([\\s\\S]*?)\\}(?=\\s*;\\s*(?:sys|user|assistant)\\s*=|\\s*;?\\s*$)/gi;
                  let match;
                  while ((match = regex.exec(decoded)) !== null) {
                    const rawRole = String(match[1] || '').toLowerCase();
                    const role = rawRole === 'sys' ? 'system' : rawRole;
                    ordered.push({ role: role, content: match[2] });
                  }
                  if (ordered.length === 0 && decoded.trim()) {
                    ordered.push({ role: 'user', content: decoded });
                  }
                  return ordered;
                }

                function unquoteSlashValue(val) {
                  const s = String(val || '').trim();
                  if ((s.startsWith('"') && s.endsWith('"')) || (s.startsWith("'") && s.endsWith("'")) || (s.startsWith('`') && s.endsWith('`'))) {
                    return s.slice(1, -1);
                  }
                  return s;
                }

                window.STscript = async function(cmd) {
                  const raw = String(cmd || '').trim();
                  if (!raw) return '';
                  const segments = splitSlashPipeline(raw);
                  let lastResult = '';
                  for (let i = 0; i < segments.length; i++) {
                    const seg = segments[i].trim();
                    if (!seg) continue;
                    if (/^\\/echo\\b/i.test(seg)) {
                      let rest = seg.replace(/^\\/echo\\s*/i, '');
                      let severity = 'info';
                      rest = rest.replace(/(?:^|\\s)severity=([a-zA-Z]+)/i, function(_, sev) {
                        severity = String(sev || 'info').toLowerCase();
                        return ' ';
                      }).trim();
                      const msg = unquoteSlashValue(rest);
                      if (window.toastr && typeof window.toastr[severity] === 'function') {
                        window.toastr[severity](msg);
                      } else {
                        postBridge({ type: 'toast', level: severity, message: msg });
                      }
                      lastResult = msg;
                    } else if (/^\\/getvar\\b/i.test(seg)) {
                      const keyMatch = seg.match(/(?:^|\\s)key=([^\\s]+)/i);
                      const idxMatch = seg.match(/(?:^|\\s)index=([^\\s]+)/i);
                      const key = keyMatch ? unquoteSlashValue(keyMatch[1]) : unquoteSlashValue(seg.replace(/^\\/getvar\\s*/i, ''));
                      const idx = idxMatch ? unquoteSlashValue(idxMatch[1]) : null;
                      const fullKey = idx ? (key + '.' + idx) : key;
                      lastResult = currentVariables[fullKey] !== undefined ? String(currentVariables[fullKey]) : '';
                    } else if (/^\\/setvar\\b/i.test(seg)) {
                      let rest = seg.replace(/^\\/setvar\\s*/i, '');
                      let key = '';
                      let idx = null;
                      rest = rest.replace(/(?:^|\\s)key=([^\\s]+)/i, function(_, k) {
                        key = unquoteSlashValue(k);
                        return ' ';
                      });
                      rest = rest.replace(/(?:^|\\s)index=([^\\s]+)/i, function(_, ix) {
                        idx = unquoteSlashValue(ix);
                        return ' ';
                      }).trim();
                      if (key) {
                        const fullKey = idx ? (key + '.' + idx) : key;
                        const val = unquoteSlashValue(rest);
                        currentVariables[fullKey] = val;
                        postBridge({ type: 'replaceVariables', variables: currentVariables });
                        lastResult = val;
                      }
                    } else if (/^\\/xbqte\\b/i.test(seg)) {
                      const taskName = unquoteSlashValue(seg.replace(/^\\/xbqte\\s*/i, '').replace(/^task:/i, ''));
                      const callId = 'call_' + (nextHostCallId++);
                      lastResult = await new Promise(function(resolve, reject) {
                        pendingHostCalls[callId] = { resolve: resolve, reject: reject };
                        postBridge({ type: 'runTask', callId: callId, name: taskName });
                      });
                    } else if (/^\\/(?:genraw|gen)\\b/i.test(seg)) {
                      let rest = seg.replace(/^\\/(?:genraw|gen)\\s*/i, '');
                      const top64Match = rest.match(/(?:^|\\s)top64=([^\\s]+)/i);
                      if (top64Match) {
                        const decoded = decodeUrlSafeBase64UTF8(top64Match[1]);
                        const orderedPrompts = parseTop64Prompts(decoded);
                        lastResult = await window.TavernHelper.generateRaw({ ordered_prompts: orderedPrompts });
                      } else {
                        const promptText = unquoteSlashValue(rest.replace(/(?:^|\\s)[a-zA-Z0-9_]+=[^\\s]+/g, ' ').trim() || rest);
                        lastResult = await window.TavernHelper.generateRaw({ prompt: promptText });
                      }
                    } else {
                      postBridge({ type: 'stscript', command: seg });
                    }
                  }
                  return lastResult;
                };

                window.XBTasks = {
                  list: function() {
                    return initialTasks.map(function(t) {
                      return { task: t, scope: 'preset' };
                    });
                  },
                  find: function(name, scope) {
                    for (let i = 0; i < initialTasks.length; i++) {
                      if (initialTasks[i].name === name || initialTasks[i].id === name) {
                        return { task: initialTasks[i], scope: 'preset' };
                      }
                    }
                    return null;
                  },
                  setProps: async function(name, props, scope) {
                    const ref = window.XBTasks.find(name, scope);
                    const target = (ref && ref.task) ? ref.task : ref;
                    if (target && props && typeof props === 'object') {
                      deepMergeObject(target, props);
                      if (props.x && props.x.LittleWhiteBox) {
                        target.LittleWhiteBox = target.LittleWhiteBox || {};
                        deepMergeObject(target.LittleWhiteBox, props.x.LittleWhiteBox);
                        deepMergeObject(target, props.x.LittleWhiteBox);
                      }
                    }
                    postBridge({ type: 'setProps', name: String(name || ''), props: props || {} });
                    return true;
                  }
                };

                const manualRunCallable = async function(nameOrId) {
                  const targetName = String(nameOrId || '').replace(/^task:/, '');
                  postBridge({ type: 'runTask', name: targetName });
                  return true;
                };
                window.__xbManualRunTasks = new Proxy(manualRunCallable, {
                  set: function(target, prop, value) {
                    target[prop] = value;
                    if (value) {
                      const targetName = String(prop || '').replace(/^task:/, '');
                      postBridge({ type: 'runTask', name: targetName });
                    }
                    return true;
                  }
                });
              })();
              </script>
            </head>
            <body>
              <div id="top-settings-holder"></div>
              <div id="xb-script-buttons-bar"></div>
              <div id="extensions_settings"></div>
              <div id="extensions_settings2"></div>
              <div id="rm_extensions_block"></div>
              <div id="chat" style="display:none"></div>
              <form id="send_form" style="display:none"><textarea id="send_textarea"></textarea></form>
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
                      if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.xbTaskBridge) {
                        window.webkit.messageHandlers.xbTaskBridge.postMessage({ type: 'closePanel' });
                      }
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
                      const fn = new AsyncFunction(source);
                      await fn();
                    }
                  } catch (err) {
                    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.xbTaskBridge) {
                      window.webkit.messageHandlers.xbTaskBridge.postMessage({
                        type: 'toast',
                        level: 'error',
                        message: '脚本执行异常: ' + (err && err.message ? err.message : String(err))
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
                          message: '扩展脚本 #' + (i + 1) + ' 异常: ' + (err && err.message ? err.message : String(err))
                        });
                      }
                    }
                  }
                }
                if (window.__xbRenderScriptButtonsBar) window.__xbRenderScriptButtonsBar();
                if (Array.isArray(window.TavernHelper && window.TavernHelper.getScriptButtons ? window.TavernHelper.getScriptButtons() : null)) {
                  const currentBtns = window.TavernHelper.getScriptButtons();
                  if (currentBtns.length === 1 && currentBtns[0] && currentBtns[0].name) {
                    const autoBtnName = currentBtns[0].name;
                    setTimeout(function() {
                      window.TavernHelper.eventEmit(window.TavernHelper.getButtonEvent(autoBtnName));
                    }, 150);
                  }
                }
              })();
              </script>
            </body>
            </html>
            """
        }

        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let dict = message.body as? [String: Any],
                  let type = dict["type"] as? String else { return }
            switch type {
            case "toast":
                if let msg = dict["message"] as? String, !msg.isEmpty {
                    parent.onNotice(msg)
                }
            case "setProps":
                let targetName = (dict["name"] as? String) ?? parent.task.name
                let props = (dict["props"] as? [String: Any]) ?? [:]
                Task { await applySetProps(targetName: targetName, props: props) }
            case "saveAllTasks":
                if let tasksArray = dict["tasks"] as? [[String: Any]] {
                    Task { await applySaveAllTasks(tasksArray) }
                }
            case "syncPresetEntries":
                let orderArray = (dict["order"] as? [[String: Any]]) ?? []
                let promptsArray = (dict["prompts"] as? [[String: Any]]) ?? []
                Task { await applySyncPresetEntries(order: orderArray, prompts: promptsArray) }
            case "replaceVariables":
                if let rawVars = dict["variables"] as? [String: Any] {
                    Task { await applyReplaceVariables(rawVars) }
                }
            case "generateRaw":
                let callId = (dict["callId"] as? String) ?? ""
                let prompt = (dict["prompt"] as? String) ?? ""
                let systemPrompt = dict["systemPrompt"] as? String
                Task { await handleGenerateRaw(callId: callId, prompt: prompt, systemPrompt: systemPrompt) }
            case "runTask", "manualRun":
                let callId = dict["callId"] as? String
                let targetName = (dict["name"] as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .replacingOccurrences(of: "^task:", with: "", options: .regularExpression) ?? ""
                Task { await triggerManualRun(targetName: targetName, callId: callId) }
            case "closePanel":
                parent.onClose()
            case "injectPrompts":
                if let items = dict["items"] as? [[String: Any]] {
                    applyInjectPrompts(items)
                }
            case "uninjectPrompts":
                if let ids = dict["ids"] as? [String] {
                    StoryHostPromptInjectionStore.remove(ids: ids, sessionID: parent.sessionID)
                }
            case "getWorldbook":
                let callId = (dict["callId"] as? String) ?? ""
                let name = (dict["name"] as? String) ?? "default"
                Task { await handleGetWorldbook(callId: callId, name: name) }
            case "upsertWorldbookEntries":
                let callId = (dict["callId"] as? String) ?? ""
                let name = (dict["name"] as? String) ?? "default"
                let entries = (dict["entries"] as? [[String: Any]]) ?? []
                Task { await handleUpsertWorldbookEntries(callId: callId, name: name, entries: entries) }
            case "stscript":
                if let cmd = dict["command"] as? String, !cmd.isEmpty {
                    parent.onNotice("已执行脚本命令：\(cmd)")
                }
            default:
                break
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

        private func resolveHostCallRaw(callId: String, rawJSON: String, error: String?) async {
            guard let webView else { return }
            let callIdJSON = Self.jsonLiteral(callId)
            let errorJSON = error.map { Self.jsonLiteral($0) } ?? "null"
            let js = "window.__stResolveHostCall && window.__stResolveHostCall(\(callIdJSON), \(rawJSON), \(errorJSON));"
            _ = try? await webView.evaluateJavaScript(js)
        }

        private func handleGetWorldbook(callId: String, name: String) async {
            guard !callId.isEmpty else { return }
            guard let service = parent.service else {
                await resolveHostCallRaw(callId: callId, rawJSON: "[]", error: nil)
                return
            }
            do {
                let records = try await service.storyWorldBookEntries(sessionID: parent.sessionID)
                let mapped: [[String: Any]] = records.map { rec in
                    [
                        "uid": rec.id,
                        "id": rec.id,
                        "name": rec.groupName ?? name,
                        "key": rec.keywords,
                        "keys": rec.keywords,
                        "content": rec.content,
                        "constant": rec.constant,
                        "enabled": rec.enabled,
                        "order": rec.priority,
                        "priority": rec.priority,
                        "depth": rec.scanDepth
                    ]
                }
                let data = (try? JSONSerialization.data(withJSONObject: mapped, options: [])) ?? Data("[]".utf8)
                let json = String(data: data, encoding: .utf8) ?? "[]"
                await resolveHostCallRaw(callId: callId, rawJSON: json, error: nil)
            } catch {
                await resolveHostCallRaw(callId: callId, rawJSON: "[]", error: error.localizedDescription)
            }
        }

        private func handleUpsertWorldbookEntries(callId: String, name: String, entries: [[String: Any]]) async {
            guard let service = parent.service else {
                if !callId.isEmpty {
                    await resolveHostCallRaw(callId: callId, rawJSON: "false", error: "服务不可用")
                }
                return
            }
            do {
                for item in entries {
                    let content = (item["content"] as? String) ?? ""
                    guard !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                    let id = (item["uid"] as? String) ?? (item["id"] as? String) ?? UUID().uuidString
                    let keywords: [String] = (item["key"] as? [String])
                        ?? (item["keys"] as? [String])
                        ?? (item["keywords"] as? [String])
                        ?? []
                    let constant = (item["constant"] as? Bool) ?? false
                    let enabled = (item["enabled"] as? Bool) ?? true
                    let priority = (item["order"] as? Int) ?? (item["priority"] as? Int) ?? 0
                    let scanDepth = (item["depth"] as? Int) ?? 4
                    let groupName = (item["name"] as? String) ?? name
                    let record = StoryWorldBookRecord(
                        id: id,
                        sessionID: parent.sessionID,
                        keywords: keywords,
                        content: content,
                        constant: constant,
                        priority: priority,
                        scanDepth: max(0, scanDepth),
                        position: .beforeHistory,
                        enabled: enabled,
                        groupName: groupName
                    )
                    try await service.saveStoryWorldBookEntry(record)
                }
                if !callId.isEmpty {
                    await resolveHostCallRaw(callId: callId, rawJSON: "true", error: nil)
                }
            } catch {
                if !callId.isEmpty {
                    await resolveHostCallRaw(callId: callId, rawJSON: "false", error: error.localizedDescription)
                }
            }
        }

        private func applySetProps(targetName: String, props: [String: Any]) async {
            guard let service = parent.service else { return }
            var updated = currentVersion
            guard let idx = updated.scheduledTasks.firstIndex(where: { $0.name == targetName || $0.id == targetName }) else {
                return
            }
            Self.mergeJSProps(props, into: &updated.scheduledTasks[idx])
            do {
                let saved = try await service.updateStoryPresetVersion(updated)
                currentVersion = saved
                parent.onVersionUpdated(saved)
                parent.onNotice("已同步「\(updated.scheduledTasks[idx].name)」配置。")
            } catch {
                parent.onNotice("保存任务属性失败：\(error.localizedDescription)")
            }
        }

        private func applySaveAllTasks(_ tasksArray: [[String: Any]]) async {
            guard let service = parent.service else { return }
            var updated = currentVersion
            var changed = false
            for item in tasksArray {
                let id = (item["id"] as? String) ?? ""
                let name = (item["name"] as? String) ?? id
                if let idx = updated.scheduledTasks.firstIndex(where: { $0.id == id || $0.name == name }) {
                    Self.mergeJSProps(item, into: &updated.scheduledTasks[idx])
                    changed = true
                }
            }
            guard changed else { return }
            do {
                let saved = try await service.updateStoryPresetVersion(updated)
                currentVersion = saved
                parent.onVersionUpdated(saved)
                parent.onNotice("已保存脚本面板配置。")
            } catch {
                parent.onNotice("保存配置失败：\(error.localizedDescription)")
            }
        }

        private func applySyncPresetEntries(order: [[String: Any]], prompts: [[String: Any]]) async {
            guard let service = parent.service else { return }
            let merged = Self.mergedPresetEntries(existing: currentVersion.entries, order: order, prompts: prompts)
            guard merged.changed else { return }
            var updated = currentVersion
            updated.entries = merged.entries
            do {
                let saved = try await service.updateStoryPresetVersion(updated)
                currentVersion = saved
                parent.onVersionUpdated(saved)
                parent.onNotice("已同步预设条目开关与内容。")
            } catch {
                parent.onNotice("同步预设条目失败：\(error.localizedDescription)")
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
            currentVariables = normalized
            do {
                try await service.importStoryVariables(
                    StoryVariableSnapshot(sessionID: parent.sessionID, values: normalized)
                )
                parent.onVariablesUpdated(normalized)
            } catch {
                parent.onNotice("更新变量失败：\(error.localizedDescription)")
            }
        }

        private func handleGenerateRaw(callId: String, prompt: String, systemPrompt: String?) async {
            guard !callId.isEmpty else { return }
            guard let service = parent.service else {
                await resolveHostCall(callId: callId, result: nil, error: "服务不可用")
                return
            }
            parent.onRunningChanged(true)
            defer { parent.onRunningChanged(false) }
            do {
                let output = try await service.runStoryHostRawGeneration(
                    sessionID: parent.sessionID,
                    prompt: prompt,
                    systemPrompt: systemPrompt,
                    profileID: parent.task.assignedProfileID
                )
                await resolveHostCall(callId: callId, result: output, error: nil)
            } catch {
                await resolveHostCall(callId: callId, result: nil, error: error.localizedDescription)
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

        private func triggerManualRun(targetName: String, callId: String? = nil) async {
            guard let service = parent.service else {
                if let callId, !callId.isEmpty {
                    await resolveHostCall(callId: callId, result: nil, error: "服务不可用")
                }
                return
            }
            let resolvedTask = currentVersion.scheduledTasks.first(where: {
                $0.name == targetName || $0.id == targetName
            }) ?? currentVersion.scheduledTasks.first(where: { !$0.scaffold.isEmpty }) ?? parent.task
            parent.onRunningChanged(true)
            parent.onNotice("正在运行「\(resolvedTask.name)」…")
            defer { parent.onRunningChanged(false) }
            do {
                let extracted = try await service.runStoryPresetScheduledTask(
                    sessionID: parent.sessionID,
                    taskID: resolvedTask.id,
                    presetID: currentVersion.summary.id
                )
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
            let rules: [(pattern: String, replacement: String)] = [
                (#"import\s*\(\s*['"](\/script\.js|\.\.?\/[^'"]*script\.js)['"]\s*\)"#, "Promise.resolve(window.__stScriptModule)"),
                (#"import\s*\(\s*['"](\/scripts\/openai\.js|\.\.?\/[^'"]*openai\.js)['"]\s*\)"#, "Promise.resolve(window.__stOpenAIModule)"),
                (#"import\s*\(\s*['"](\/scripts\/world-info\.js|\.\.?\/[^'"]*world-info\.js)['"]\s*\)"#, "Promise.resolve(window.__stWorldInfoModule)")
            ]
            var output = source
            for rule in rules {
                if let regex = try? NSRegularExpression(pattern: rule.pattern) {
                    let range = NSRange(output.startIndex..<output.endIndex, in: output)
                    output = regex.stringByReplacingMatches(in: output, range: range, withTemplate: rule.replacement)
                }
            }
            return output
        }

        static func mergeJSProps(_ props: [String: Any], into task: inout StoryPresetScheduledTask) {
            if let disabled = props["disabled"] as? Bool {
                task.disabled = disabled
                task.autoEnabled = !disabled
            }
            if let autoEnabled = props["autoEnabled"] as? Bool {
                task.autoEnabled = autoEnabled
            }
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
            if let autoEnabled = box["autoEnabled"] as? Bool {
                task.autoEnabled = autoEnabled
            }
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

        static func serializeTasksForJS(_ tasks: [StoryPresetScheduledTask]) -> String {
            let objects: [[String: Any]] = tasks.map { t in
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
                let genDict: [String: Any] = [:]
                let apiDict: [String: Any] = [:]
                let lwbDict: [String: Any] = [
                    "autoEnabled": t.autoEnabled,
                    "extractRegex": t.extractRegex,
                    "tpl": tplDict,
                    "tplRaw": tplDict,
                    "userPref": prefDict,
                    "clean": cleanDict,
                    "archiveCall": archiveCallDict,
                    "gen": genDict,
                    "api": apiDict
                ]
                return [
                    "id": t.id,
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
                    "tplRaw": tplDict,
                    "userPref": prefDict,
                    "clean": cleanDict,
                    "archiveCall": archiveCallDict,
                    "gen": genDict,
                    "api": apiDict,
                    "x": ["LittleWhiteBox": lwbDict],
                    "LittleWhiteBox": lwbDict
                ]
            }
            guard let data = try? JSONSerialization.data(withJSONObject: objects),
                  let str = String(data: data, encoding: .utf8) else {
                return "[]"
            }
            return str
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
                let isHistory = (raw?["marker"] as? Bool) ?? old?.isHistory ?? (id == "chatHistory")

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
                    injectionTriggers: injectionTriggers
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
            if !emitted.contains("chatHistory"),
               let chatHistory = existingByID["chatHistory"] {
                result.append(chatHistory)
            }

            let changed = result != existing
            return (result, changed)
        }

        static func jQueryShimJS() -> String {
            return """
            (function setupJQueryShim() {
              if (window.jQuery && window.$) return;
              function isHtmlString(str) {
                return typeof str === 'string' && str.trim().charAt(0) === '<';
              }
              function parseHtml(html) {
                const tpl = document.createElement('template');
                tpl.innerHTML = String(html || '').trim();
                return Array.prototype.slice.call(tpl.content.childNodes);
              }
              function toNodes(input) {
                if (!input) return [];
                if (input instanceof JQ) return input.els.slice();
                if (typeof input === 'string') {
                  return isHtmlString(input) ? parseHtml(input) : [document.createTextNode(input)];
                }
                if (input.nodeType) return [input];
                if (Array.isArray(input) || (typeof input.length === 'number' && typeof input !== 'function')) {
                  const out = [];
                  for (let i = 0; i < input.length; i++) {
                    const sub = toNodes(input[i]);
                    for (let j = 0; j < sub.length; j++) out.push(sub[j]);
                  }
                  return out;
                }
                return [];
              }
              function JQ(selector, context) {
                this.els = [];
                if (!selector) { this.length = 0; return; }
                if (typeof selector === 'function') {
                  if (document.readyState === 'loading') {
                    document.addEventListener('DOMContentLoaded', selector);
                  } else {
                    setTimeout(selector, 0);
                  }
                  this.length = 0;
                  return;
                }
                if (selector instanceof JQ) {
                  this.els = selector.els.slice();
                } else if (typeof selector === 'string') {
                  const trimmed = selector.trim();
                  if (isHtmlString(trimmed)) {
                    this.els = parseHtml(trimmed);
                  } else {
                    const root = (context instanceof JQ ? context.els[0] : context) || document;
                    try {
                      this.els = Array.prototype.slice.call(root.querySelectorAll(trimmed));
                    } catch (_) {
                      this.els = [];
                    }
                  }
                } else if (selector === window || selector === document || selector.nodeType) {
                  this.els = [selector];
                } else if (Array.isArray(selector) || typeof selector.length === 'number') {
                  this.els = Array.prototype.slice.call(selector).filter(Boolean);
                }
                this.length = this.els.length;
                for (let i = 0; i < this.els.length; i++) this[i] = this.els[i];
              }
              JQ.prototype.each = function(fn) {
                for (let i = 0; i < this.els.length; i++) {
                  if (fn.call(this.els[i], i, this.els[i]) === false) break;
                }
                return this;
              };
              JQ.prototype.map = function(fn) {
                const out = [];
                for (let i = 0; i < this.els.length; i++) {
                  const v = fn.call(this.els[i], i, this.els[i]);
                  if (v !== null && v !== undefined) out.push(v);
                }
                return new JQ(out);
              };
              JQ.prototype.append = function() {
                const args = arguments;
                return this.each(function(idx, el) {
                  if (!el || !el.appendChild) return;
                  for (let a = 0; a < args.length; a++) {
                    const nodes = toNodes(args[a]);
                    for (let n = 0; n < nodes.length; n++) {
                      el.appendChild(idx === 0 ? nodes[n] : nodes[n].cloneNode(true));
                    }
                  }
                });
              };
              JQ.prototype.prepend = function() {
                const args = arguments;
                return this.each(function(idx, el) {
                  if (!el || !el.insertBefore) return;
                  for (let a = args.length - 1; a >= 0; a--) {
                    const nodes = toNodes(args[a]);
                    for (let n = nodes.length - 1; n >= 0; n--) {
                      el.insertBefore(idx === 0 ? nodes[n] : nodes[n].cloneNode(true), el.firstChild);
                    }
                  }
                });
              };
              JQ.prototype.val = function(v) {
                if (arguments.length === 0) {
                  const el = this.els[0];
                  if (!el) return '';
                  return el.value !== undefined ? el.value : '';
                }
                return this.each(function(_, el) { if (el && 'value' in el) el.value = v == null ? '' : String(v); });
              };
              JQ.prototype.text = function(v) {
                if (arguments.length === 0) return this.els.map(function(el) { return el.textContent || ''; }).join('');
                return this.each(function(_, el) { el.textContent = v == null ? '' : String(v); });
              };
              JQ.prototype.html = function(v) {
                if (arguments.length === 0) return this.els[0] ? (this.els[0].innerHTML || '') : '';
                return this.each(function(_, el) { el.innerHTML = v == null ? '' : String(v); });
              };
              JQ.prototype.attr = function(k, v) {
                if (arguments.length === 1) return this.els[0] && this.els[0].getAttribute ? this.els[0].getAttribute(k) : undefined;
                return this.each(function(_, el) { if (el && el.setAttribute) el.setAttribute(k, String(v)); });
              };
              JQ.prototype.prop = function(k, v) {
                if (arguments.length === 1) return this.els[0] ? this.els[0][k] : undefined;
                return this.each(function(_, el) { if (el) el[k] = v; });
              };
              JQ.prototype.data = function(k, v) {
                if (arguments.length === 1) return this.els[0] && this.els[0].dataset ? this.els[0].dataset[k] : undefined;
                return this.each(function(_, el) { if (el && el.dataset) el.dataset[k] = String(v); });
              };
              JQ.prototype.on = function(events, selectorOrHandler, maybeHandler) {
                const handler = typeof selectorOrHandler === 'function' ? selectorOrHandler : maybeHandler;
                const delegateSel = typeof selectorOrHandler === 'string' ? selectorOrHandler : null;
                if (typeof handler !== 'function') return this;
                const evList = String(events || '').split(/\\s+/).filter(Boolean);
                return this.each(function(_, el) {
                  if (!el || !el.addEventListener) return;
                  evList.forEach(function(ev) {
                    const baseEv = ev.split('.')[0];
                    if (!baseEv) return;
                    el.addEventListener(baseEv, function(e) {
                      if (delegateSel) {
                        const target = e.target && e.target.closest ? e.target.closest(delegateSel) : null;
                        if (target && el.contains(target)) handler.call(target, e);
                      } else {
                        handler.call(el, e);
                      }
                    });
                  });
                });
              };
              JQ.prototype.off = function() { return this; };
              JQ.prototype.trigger = function(ev) {
                const name = typeof ev === 'string' ? ev.split('.')[0] : (ev && ev.type ? ev.type : '');
                if (!name) return this;
                return this.each(function(_, el) {
                  if (el && el.dispatchEvent) {
                    try { el.dispatchEvent(new Event(name, { bubbles: true, cancelable: true })); } catch (_) {}
                  }
                });
              };
              JQ.prototype.click = function(fn) { return typeof fn === 'function' ? this.on('click', fn) : this.trigger('click'); };
              JQ.prototype.change = function(fn) { return typeof fn === 'function' ? this.on('change', fn) : this.trigger('change'); };
              JQ.prototype.find = function(sel) {
                const out = [];
                this.each(function(_, el) {
                  if (!el || !el.querySelectorAll) return;
                  try {
                    const found = el.querySelectorAll(sel);
                    for (let i = 0; i < found.length; i++) out.push(found[i]);
                  } catch (_) {}
                });
                return new JQ(out);
              };
              JQ.prototype.children = function() {
                const out = [];
                this.each(function(_, el) {
                  if (el && el.children) {
                    for (let i = 0; i < el.children.length; i++) out.push(el.children[i]);
                  }
                });
                return new JQ(out);
              };
              JQ.prototype.parent = function() {
                const out = [];
                this.each(function(_, el) { if (el && el.parentElement) out.push(el.parentElement); });
                return new JQ(out);
              };
              JQ.prototype.closest = function(sel) {
                const out = [];
                this.each(function(_, el) {
                  if (el && el.closest) {
                    const hit = el.closest(sel);
                    if (hit) out.push(hit);
                  }
                });
                return new JQ(out);
              };
              JQ.prototype.addClass = function(c) {
                const list = String(c || '').split(/\\s+/).filter(Boolean);
                return this.each(function(_, el) { if (el && el.classList) list.forEach(function(n) { el.classList.add(n); }); });
              };
              JQ.prototype.removeClass = function(c) {
                const list = String(c || '').split(/\\s+/).filter(Boolean);
                return this.each(function(_, el) { if (el && el.classList) list.forEach(function(n) { el.classList.remove(n); }); });
              };
              JQ.prototype.toggleClass = function(c) {
                const list = String(c || '').split(/\\s+/).filter(Boolean);
                return this.each(function(_, el) { if (el && el.classList) list.forEach(function(n) { el.classList.toggle(n); }); });
              };
              JQ.prototype.hasClass = function(c) {
                return !!(this.els[0] && this.els[0].classList && this.els[0].classList.contains(c));
              };
              JQ.prototype.css = function(k, v) {
                if (typeof k === 'object' && k) {
                  return this.each(function(_, el) { if (el && el.style) Object.assign(el.style, k); });
                }
                if (arguments.length === 1) return this.els[0] && this.els[0].style ? this.els[0].style[k] : '';
                return this.each(function(_, el) { if (el && el.style) el.style[k] = v; });
              };
              JQ.prototype.show = function() { return this.each(function(_, el) { if (el && el.style) el.style.display = ''; }); };
              JQ.prototype.hide = function() { return this.each(function(_, el) { if (el && el.style) el.style.display = 'none'; }); };
              JQ.prototype.is = function(sel) {
                const el = this.els[0];
                if (!el || !el.matches) return false;
                try { return el.matches(sel); } catch (_) { return false; }
              };
              JQ.prototype.remove = function() { return this.each(function(_, el) { if (el && el.parentNode) el.parentNode.removeChild(el); }); };
              JQ.prototype.empty = function() { return this.each(function(_, el) { if (el) el.innerHTML = ''; }); };
              JQ.prototype.ready = function(fn) {
                if (typeof fn === 'function') {
                  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', fn);
                  else setTimeout(fn, 0);
                }
                return this;
              };
              const $ = function(sel, ctx) { return new JQ(sel, ctx); };
              $.fn = JQ.prototype;
              $.ajax = function() { return Promise.reject(new Error('Blocked in headless hook')); };
              window.$ = $;
              window.jQuery = $;
            })();
            """
        }

        static func serializeOAISettingsForJS(_ entries: [StoryPresetEntry], modelName: String? = nil) -> String {
            let meta = inferModelMetadata(modelName: modelName)
            let prompts: [[String: Any]] = entries.map { entry in
                [
                    "identifier": entry.identifier,
                    "name": entry.name,
                    "role": entry.role,
                    "enabled": entry.enabled,
                    "content": entry.content,
                    "marker": entry.isHistory,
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
                "openai_model": meta.model,
                "custom_model": meta.model,
                "prompts": prompts,
                "prompt_order": [
                    [
                        "character_id": 100001,
                        "order": order
                    ]
                ]
            ]
            if meta.source == "makersuite" {
                payload["google_model"] = meta.model
            } else if meta.source == "claude" {
                payload["claude_model"] = meta.model
            }
            guard let data = try? JSONSerialization.data(withJSONObject: payload),
                  let str = String(data: data, encoding: .utf8) else {
                return "{\"prompts\":[],\"prompt_order\":[{\"character_id\":100001,\"order\":[]}]}"
            }
            return str
        }

        static func serializeVariablesForJS(_ variables: [String: String]) -> String {
            guard let data = try? JSONSerialization.data(withJSONObject: variables),
                  let str = String(data: data, encoding: .utf8) else {
                return "{}"
            }
            return str
        }

        static func serializeChatForJS(turns: [StoryTurn], name1: String, name2: String) -> String {
            var messages: [[String: Any]] = []
            for turn in turns {
                let action = turn.action.trimmingCharacters(in: .whitespacesAndNewlines)
                if !action.isEmpty {
                    messages.append([
                        "turn_id": turn.id.uuidString,
                        "is_user": true,
                        "name": name1,
                        "mes": action
                    ])
                }
                let narration = turn.narration.trimmingCharacters(in: .whitespacesAndNewlines)
                if !narration.isEmpty {
                    messages.append([
                        "turn_id": turn.id.uuidString,
                        "is_user": false,
                        "name": name2,
                        "mes": narration
                    ])
                }
            }
            guard let data = try? JSONSerialization.data(withJSONObject: messages),
                  let str = String(data: data, encoding: .utf8) else {
                return "[]"
            }
            return str
        }

        static func serializeSavedProfilesForJS() -> String {
            let profiles = (try? StoryModelVault.listProfiles()) ?? []
            let payload: [[String: Any]] = profiles.map { profile in
                [
                    "id": profile.id.uuidString,
                    "name": profile.name,
                    "role": profile.role.rawValue,
                    "endpoint": profile.endpoint,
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
    var initialScriptButtons: [String] = []

    private var enabledScriptPlugins: [StoryDeclarativePluginSpec] {
        StoryDeclarativePluginSettings.enabledPlugins().filter {
            !($0.scriptSource?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
    }

    var body: some View {
        let plugins = enabledScriptPlugins
        let scripts = plugins.compactMap { $0.scriptSource?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let hostTask = StoryPresetScheduledTask(
            id: "universal-extensions-host",
            name: "通用扩展宿主 (#extensions_settings)",
            commands: "",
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
            summary: StoryPresetSummary(id: "universal-extensions-host", name: "Universal Host", canSelect: true),
            entries: [],
            issues: [],
            parameters: [:],
            ignoredFields: [],
            regexRules: []
        )
        StoryTaskJSWebViewSheet(
            sessionID: sessionID,
            task: hostTask,
            version: emptyVersion,
            variables: [:],
            service: service,
            appearance: appearance,
            initialScriptButtons: initialScriptButtons,
            extraScriptSources: scripts,
            onVersionUpdated: { _ in },
            onVariablesUpdated: { _ in }
        )
    }
}

// MARK: - Headless Pre-Generation & Post-Reply <<taskjs>> / Plugin Hook Runner

@MainActor
final class StoryPresetScriptHookRunner: NSObject, WKScriptMessageHandler {
    private enum HookPhase {
        case chatChanged
        case preGeneration
        case postReply(replyText: String)

        var jsPhaseName: String {
            switch self {
            case .chatChanged: return "chat_changed"
            case .preGeneration: return "pre_generation"
            case .postReply: return "post_reply"
            }
        }
    }

    private var currentVersion: StoryPresetVersion
    private let hasRealPreset: Bool
    private var currentVariables: [String: String]
    private let session: StorySession
    private let modelName: String?
    private let masterTasksEnabled: Bool
    private let service: LibraryService
    private var didMutatePreset = false
    private var didMutateVariables = false
    private var snapshotTurnsByID: [UUID: StoryTurn] = [:]
    private var pendingTurnEdits: [UUID: (action: String?, narration: String?)] = [:]
    private var persistedUpdatedTurns: [StoryTurn] = []
    private var continuation: CheckedContinuation<Void, Never>?
    private var webView: WKWebView?

    private init(
        session: StorySession,
        preset: StoryPresetVersion,
        hasRealPreset: Bool,
        variables: [String: String],
        modelName: String?,
        masterTasksEnabled: Bool,
        service: LibraryService
    ) {
        self.session = session
        self.currentVersion = preset
        self.hasRealPreset = hasRealPreset
        self.currentVariables = variables
        self.modelName = modelName
        self.masterTasksEnabled = masterTasksEnabled
        self.service = service
    }

    private static func emptyPresetPlaceholder() -> StoryPresetVersion {
        StoryPresetVersion(
            summary: StoryPresetSummary(id: "headless-plugin-host", name: "Default", canSelect: false),
            entries: [],
            issues: [],
            parameters: [:],
            ignoredFields: [],
            regexRules: []
        )
    }

    private static func enabledPluginScripts() -> [String] {
        StoryDeclarativePluginSettings.enabledPlugins().compactMap { plugin in
            let trimmed = plugin.scriptSource?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
    }

    private static func eligibleBackgroundHookTasks(in preset: StoryPresetVersion?, masterEnabled: Bool) -> [StoryPresetScheduledTask] {
        guard masterEnabled else { return [] }
        return (preset?.scheduledTasks ?? []).filter { task in
            task.autoEnabled
                && !task.disabled
                && !task.buttonActivated
                && task.scaffold.isEmpty
                && task.commands.localizedCaseInsensitiveContains("<<taskjs>>")
        }
    }

    @discardableResult
    static func applyChatChangedHooks(
        session: StorySession,
        preset: StoryPresetVersion?,
        turns: [StoryTurn],
        modelName: String? = nil,
        service: LibraryService
    ) async -> [StoryTurn] {
        let masterEnabled = StoryCustomScheduledTaskStore.isMasterEnabled()
        let hookTasks = eligibleBackgroundHookTasks(in: preset, masterEnabled: masterEnabled)
        let pluginScripts = enabledPluginScripts()
        guard !hookTasks.isEmpty || !pluginScripts.isEmpty else { return [] }

        let resolvedModel = modelName ?? (try? StoryModelVault.load())?.model
        let variables = (try? await service.storyTavernVariables(sessionID: session.id)) ?? [:]
        let runner = StoryPresetScriptHookRunner(
            session: session,
            preset: preset ?? emptyPresetPlaceholder(),
            hasRealPreset: preset != nil,
            variables: variables,
            modelName: resolvedModel,
            masterTasksEnabled: masterEnabled,
            service: service
        )
        _ = await runner.run(
            hookTasks: hookTasks,
            extraScripts: pluginScripts,
            turns: turns,
            phase: .chatChanged
        )
        return runner.persistedUpdatedTurns
    }

    static func applyPreGenerationHooks(
        session: StorySession,
        preset: StoryPresetVersion?,
        turns: [StoryTurn],
        modelName: String? = nil,
        service: LibraryService
    ) async -> StoryPresetVersion? {
        let masterEnabled = StoryCustomScheduledTaskStore.isMasterEnabled()
        let hookTasks = eligibleBackgroundHookTasks(in: preset, masterEnabled: masterEnabled)
        let pluginScripts = enabledPluginScripts()
        guard !hookTasks.isEmpty || !pluginScripts.isEmpty else { return preset }

        let resolvedModel = modelName ?? (try? StoryModelVault.load())?.model
        let variables = (try? await service.storyTavernVariables(sessionID: session.id)) ?? [:]
        let runner = StoryPresetScriptHookRunner(
            session: session,
            preset: preset ?? emptyPresetPlaceholder(),
            hasRealPreset: preset != nil,
            variables: variables,
            modelName: resolvedModel,
            masterTasksEnabled: masterEnabled,
            service: service
        )
        let updated = await runner.run(
            hookTasks: hookTasks,
            extraScripts: pluginScripts,
            turns: turns,
            phase: .preGeneration
        )
        return preset != nil ? updated : nil
    }

    @discardableResult
    static func applyPostReplyHooks(
        session: StorySession,
        preset: StoryPresetVersion? = nil,
        turns: [StoryTurn],
        replyText: String,
        modelName: String? = nil,
        service: LibraryService
    ) async -> [StoryTurn] {
        let masterEnabled = StoryCustomScheduledTaskStore.isMasterEnabled()
        let hookTasks = eligibleBackgroundHookTasks(in: preset, masterEnabled: masterEnabled)
        let pluginScripts = enabledPluginScripts()
        guard !hookTasks.isEmpty || !pluginScripts.isEmpty else { return [] }
        let resolvedModel = modelName ?? (try? StoryModelVault.load())?.model
        let variables = (try? await service.storyTavernVariables(sessionID: session.id)) ?? [:]
        let runner = StoryPresetScriptHookRunner(
            session: session,
            preset: preset ?? emptyPresetPlaceholder(),
            hasRealPreset: preset != nil,
            variables: variables,
            modelName: resolvedModel,
            masterTasksEnabled: masterEnabled,
            service: service
        )
        _ = await runner.run(
            hookTasks: hookTasks,
            extraScripts: pluginScripts,
            turns: turns,
            phase: .postReply(replyText: replyText)
        )
        return runner.persistedUpdatedTurns
    }

    private func run(
        hookTasks: [StoryPresetScheduledTask],
        extraScripts: [String],
        turns: [StoryTurn],
        phase: HookPhase
    ) async -> StoryPresetVersion {
        self.snapshotTurnsByID = Dictionary(uniqueKeysWithValues: turns.map { ($0.id, $0) })
        let config = WKWebViewConfiguration()
        let controller = WKUserContentController()
        controller.add(self, name: "xbTaskBridge")
        config.userContentController = controller

        let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
        self.webView = wv

        let html = makeHeadlessHTML(hookTasks: hookTasks, extraScripts: extraScripts, turns: turns, phase: phase)
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            self.continuation = cont
            wv.loadHTMLString(html, baseURL: URL(string: "https://localhost/"))
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 3_200_000_000)
                self?.finishIfNeeded()
            }
        }

        wv.configuration.userContentController.removeScriptMessageHandler(forName: "xbTaskBridge")
        self.webView = nil

        guard !Task.isCancelled else { return currentVersion }

        if didMutateVariables {
            try? await service.importStoryVariables(
                StoryVariableSnapshot(sessionID: session.id, values: currentVariables)
            )
        }
        if didMutatePreset, hasRealPreset {
            if let saved = try? await service.updateStoryPresetVersion(currentVersion) {
                currentVersion = saved
            }
        }
        if !pendingTurnEdits.isEmpty {
            for (turnID, edit) in pendingTurnEdits {
                guard !Task.isCancelled,
                      let snapshot = snapshotTurnsByID[turnID] else {
                    continue
                }
                if let saved = try? await service.editStoryTurn(
                    sessionID: session.id,
                    turnID: turnID,
                    action: edit.action,
                    narration: edit.narration,
                    expected: snapshot
                ) {
                    persistedUpdatedTurns.append(saved)
                }
            }
        }
        return currentVersion
    }

    private func finishIfNeeded() {
        guard let cont = continuation else { return }
        continuation = nil
        cont.resume()
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let dict = message.body as? [String: Any],
              let type = dict["type"] as? String else { return }
        switch type {
        case "syncPresetEntries":
            let orderArray = (dict["order"] as? [[String: Any]]) ?? []
            let promptsArray = (dict["prompts"] as? [[String: Any]]) ?? []
            applySyncPresetEntriesInMemory(order: orderArray, prompts: promptsArray)
        case "setProps":
            let targetName = (dict["name"] as? String) ?? ""
            let props = (dict["props"] as? [String: Any]) ?? [:]
            applySetPropsInMemory(targetName: targetName, props: props)
        case "replaceVariables":
            if let rawVars = dict["variables"] as? [String: Any] {
                applyReplaceVariablesInMemory(rawVars)
            }
        case "injectPrompts":
            if let items = dict["items"] as? [[String: Any]] {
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
                    StoryHostPromptInjectionStore.upsert(parsed, sessionID: session.id)
                }
            }
        case "uninjectPrompts":
            if let ids = dict["ids"] as? [String] {
                StoryHostPromptInjectionStore.remove(ids: ids, sessionID: session.id)
            }
        case "setChatMessages":
            if let updates = dict["updates"] as? [[String: Any]] {
                applySetChatMessagesInMemory(updates)
            }
        case "hookDone":
            finishIfNeeded()
        default:
            break
        }
    }

    private func applySetPropsInMemory(targetName: String, props: [String: Any]) {
        let trimmedTarget = targetName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTarget.isEmpty, !props.isEmpty else { return }
        guard let idx = currentVersion.scheduledTasks.firstIndex(where: { $0.name == trimmedTarget || $0.id == trimmedTarget }) else {
            return
        }
        var task = currentVersion.scheduledTasks[idx]
        var changed = false
        if let disabled = props["disabled"] as? Bool, disabled != task.disabled {
            task.disabled = disabled
            changed = true
        }
        if let interval = (props["interval"] as? Int) ?? (props["interval"] as? NSNumber)?.intValue, interval != task.interval {
            task.interval = max(0, interval)
            changed = true
        }
        if let commands = props["commands"] as? String, commands != task.commands {
            task.commands = commands
            changed = true
        }
        if let buttonActivated = props["buttonActivated"] as? Bool, buttonActivated != task.buttonActivated {
            task.buttonActivated = buttonActivated
            changed = true
        }
        if changed {
            currentVersion.scheduledTasks[idx] = task
            didMutatePreset = true
        }
    }

    private func applySyncPresetEntriesInMemory(order: [[String: Any]], prompts: [[String: Any]]) {
        let merged = StoryTaskJSWebViewRepresentable.Coordinator.mergedPresetEntries(
            existing: currentVersion.entries,
            order: order,
            prompts: prompts
        )
        guard merged.changed else { return }
        currentVersion.entries = merged.entries
        didMutatePreset = true
    }

    private func applyReplaceVariablesInMemory(_ rawVars: [String: Any]) {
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
        currentVariables = normalized
        didMutateVariables = true
    }

    private func applySetChatMessagesInMemory(_ updates: [[String: Any]]) {
        for raw in updates {
            guard let idText = raw["turn_id"] as? String,
                  let turnID = UUID(uuidString: idText),
                  snapshotTurnsByID[turnID] != nil,
                  let message = raw["message"] as? String else {
                continue
            }
            let isUser = (raw["is_user"] as? Bool) ?? false
            var current = pendingTurnEdits[turnID] ?? (action: nil, narration: nil)
            if isUser {
                current.action = message
            } else {
                current.narration = message
            }
            pendingTurnEdits[turnID] = current
        }
    }

    private func makeHeadlessHTML(
        hookTasks: [StoryPresetScheduledTask],
        extraScripts: [String],
        turns: [StoryTurn],
        phase: HookPhase
    ) -> String {
        typealias Host = StoryTaskJSWebViewRepresentable.Coordinator
        let name1 = session.roleName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "User" : session.roleName
        let name2 = session.bookTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Character" : session.bookTitle
        let tasksPayload = Host.serializeTasksForJS(currentVersion.scheduledTasks)
        let oaiSettingsPayload = Host.serializeOAISettingsForJS(currentVersion.entries, modelName: modelName)
        let hiddenModelControls = Host.hiddenModelControlsHTML(modelName: modelName)
        let variablesPayload = Host.serializeVariablesForJS(currentVariables)
        let chatPayload = Host.serializeChatForJS(turns: turns, name1: name1, name2: name2)
        let presetNameJSON = Host.jsonLiteral(currentVersion.summary.name)
        let name1JSON = Host.jsonLiteral(name1)
        let name2JSON = Host.jsonLiteral(name2)
        let jqShim = Host.jQueryShimJS()

        let taskScripts: [String] = hookTasks.map { task in
            let stripped = Host.stripTaskJSTag(from: task.commands)
            let rewritten = Host.rewriteRelativeImports(in: stripped)
            return Data(rewritten.utf8).base64EncodedString()
        }
        let pluginEncodedScripts: [String] = extraScripts.map { src in
            let stripped = Host.stripTaskJSTag(from: src)
            let rewritten = Host.rewriteRelativeImports(in: stripped)
            return Data(rewritten.utf8).base64EncodedString()
        }
        let encodedScripts = taskScripts + pluginEncodedScripts
        let scriptsArrayJSON: String = {
            guard let data = try? JSONSerialization.data(withJSONObject: encodedScripts),
                  let str = String(data: data, encoding: .utf8) else { return "[]" }
            return str
        }()

        let phaseNameJSON = Host.jsonLiteral(phase.jsPhaseName)
        let replyTextJSON: String
        switch phase {
        case .chatChanged, .preGeneration:
            replyTextJSON = "\"\""
        case .postReply(let replyText):
            replyTextJSON = Host.jsonLiteral(replyText)
        }
        let tasksEnabledLiteral = masterTasksEnabled ? "true" : "false"

        return """
        <!doctype html>
        <html>
        <head>
          <meta charset="utf-8">
          <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline' 'unsafe-eval'; style-src 'unsafe-inline';">
          <script>
          (function() {
            const blockedNetErr = function(api) { return new Error('Network blocked in headless hook sandbox: ' + api); };
            window.fetch = function() { return Promise.reject(blockedNetErr('fetch')); };
            window.XMLHttpRequest = function() { throw blockedNetErr('XMLHttpRequest'); };
            if (navigator) {
              try { navigator.sendBeacon = function() { return false; }; } catch (_) {}
            }
            window.WebSocket = function() { throw blockedNetErr('WebSocket'); };
            window.EventSource = function() { throw blockedNetErr('EventSource'); };
            const nativeSetTimeout = window.setTimeout.bind(window);
            const nativeClearTimeout = window.clearTimeout.bind(window);
            const pendingShortTimers = new Set();
            window.setTimeout = function(fn, delay) {
              const ms = Number(delay) || 0;
              const args = Array.prototype.slice.call(arguments, 2);
              if (typeof fn === 'function' && ms <= 2500) {
                let id = 0;
                id = nativeSetTimeout(function() {
                  pendingShortTimers.delete(id);
                  try { fn.apply(window, args); } catch (_) {}
                }, ms);
                pendingShortTimers.add(id);
                return id;
              }
              return nativeSetTimeout.apply(window, arguments);
            };
            window.clearTimeout = function(id) {
              pendingShortTimers.delete(id);
              return nativeClearTimeout(id);
            };
            function waitForShortTimers(maxMs) {
              return new Promise(function(resolve) {
                const deadline = Date.now() + (maxMs || 2400);
                function check() {
                  if (pendingShortTimers.size === 0 || Date.now() >= deadline) {
                    resolve();
                  } else {
                    nativeSetTimeout(check, 35);
                  }
                }
                nativeSetTimeout(check, 20);
              });
            }
            \(jqShim)
            const presetName = \(presetNameJSON);
            const initialTasks = \(tasksPayload);
            const initialOAISettings = \(oaiSettingsPayload);
            const initialChat = \(chatPayload);
            const userName1 = \(name1JSON);
            const charName2 = \(name2JSON);
            const hookPhase = \(phaseNameJSON);
            const latestReplyText = \(replyTextJSON);
            let currentVariables = \(variablesPayload);
            const presetTaskMap = {};
            presetTaskMap[presetName] = initialTasks;
            const extSettings = {
              LittleWhiteBox: { tasksEnabled: \(tasksEnabledLiteral), presetTasks: presetTaskMap },
              xiaobai_ext: { tasksEnabled: \(tasksEnabledLiteral), presetTasks: presetTaskMap, scheduledTasks: initialTasks }
            };
            window.extension_settings = extSettings;
            const eventListeners = {};
            const stEventTypes = {
              MESSAGE_SENT: 'message_sent',
              MESSAGE_RECEIVED: 'message_received',
              GENERATION_STARTED: 'generation_started',
              GENERATION_AFTER_COMMANDS: 'generation_after_commands',
              GENERATION_ENDED: 'generation_ended',
              CHAT_COMPLETION_PROMPT_READY: 'chat_completion_prompt_ready',
              CHAT_COMPLETION_SETTINGS_READY: 'chat_completion_settings_ready',
              CHAT_CHANGED: 'chat_changed',
              OAI_PRESET_CHANGED_AFTER: 'oai_preset_changed_after',
              SETTINGS_UPDATED: 'settings_updated',
              WORLDINFO_UPDATED: 'worldinfo_updated',
              CHARACTER_EDITED: 'character_edited'
            };
            function postBridge(payload) {
              if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.xbTaskBridge) {
                window.webkit.messageHandlers.xbTaskBridge.postMessage(payload);
              }
            }
            function syncPresetEntriesToHost() {
              const oai = window.__stOpenAIModule && window.__stOpenAIModule.oai_settings;
              if (!oai) return;
              const orderGroup = Array.isArray(oai.prompt_order) && oai.prompt_order.length > 0 ? oai.prompt_order[0] : null;
              const orderList = (orderGroup && Array.isArray(orderGroup.order)) ? orderGroup.order : [];
              postBridge({
                type: 'syncPresetEntries',
                order: orderList,
                prompts: Array.isArray(oai.prompts) ? oai.prompts : []
              });
            }
            const stEventSource = {
              events: eventListeners,
              on: function(ev, fn) {
                const key = String(ev || '');
                if (!key || typeof fn !== 'function') return function() {};
                if (!eventListeners[key]) eventListeners[key] = [];
                eventListeners[key].push(fn);
                return function() {
                  if (!eventListeners[key]) return;
                  eventListeners[key] = eventListeners[key].filter(function(f) { return f !== fn; });
                };
              },
              once: function(ev, fn) {
                let unsub = null;
                unsub = stEventSource.on(ev, function() {
                  if (unsub) unsub();
                  return fn.apply(null, arguments);
                });
                return unsub;
              },
              emit: async function(ev) {
                const key = String(ev || '');
                const args = Array.prototype.slice.call(arguments, 1);
                const list = eventListeners[key] ? eventListeners[key].slice() : [];
                for (let i = 0; i < list.length; i++) {
                  try { await list[i].apply(null, args); } catch (_) {}
                }
              }
            };
            window.__stScriptModule = {
              saveSettings: syncPresetEntriesToHost,
              saveSettingsDebounced: syncPresetEntriesToHost,
              eventSource: stEventSource,
              event_types: stEventTypes
            };
            window.__stOpenAIModule = {
              oai_settings: initialOAISettings,
              sendOpenAIRequest: async function() { return ''; }
            };
            window.__stWorldInfoModule = {
              world_info: {},
              selected_world_info: [],
              loadWorldInfo: async function() { return { entries: {} }; },
              saveWorldInfo: async function() { return true; }
            };
            window.oai_settings = initialOAISettings;
            window.toastr = { info: function(){}, success: function(){}, warning: function(){}, error: function(){} };
            window.TavernHelper = {
              getVariables: function() { return Object.assign({}, currentVariables); },
              replaceVariables: function(nextVars) {
                if (nextVars && typeof nextVars === 'object') {
                  const normalized = {};
                  Object.keys(nextVars).forEach(function(k) {
                    const v = nextVars[k];
                    normalized[k] = (v === undefined || v === null) ? '' : (typeof v === 'string' ? v : JSON.stringify(v));
                  });
                  currentVariables = normalized;
                  postBridge({ type: 'replaceVariables', variables: currentVariables });
                }
                return Object.assign({}, currentVariables);
              },
              insertOrAssignVariables: function(vars) {
                if (vars && typeof vars === 'object') {
                  Object.keys(vars).forEach(function(k) {
                    const v = vars[k];
                    currentVariables[k] = (v === undefined || v === null) ? '' : (typeof v === 'string' ? v : JSON.stringify(v));
                  });
                  postBridge({ type: 'replaceVariables', variables: currentVariables });
                }
                return Object.assign({}, currentVariables);
              },
              updateVariablesWith: function(fn) {
                if (typeof fn === 'function') {
                  const draft = Object.assign({}, currentVariables);
                  const res = fn(draft);
                  return window.TavernHelper.replaceVariables(res && typeof res === 'object' ? res : draft);
                }
                return Object.assign({}, currentVariables);
              },
              deleteVariable: function(key) {
                const k = String(key || '');
                if (k && Object.prototype.hasOwnProperty.call(currentVariables, k)) {
                  delete currentVariables[k];
                  postBridge({ type: 'replaceVariables', variables: currentVariables });
                }
                return Object.assign({}, currentVariables);
              },
              getChatMessages: function() {
                return Array.isArray(initialChat) ? initialChat.map(function(m, idx) {
                  return Object.assign({ message_id: idx, message: m.mes || '', role: m.is_user ? 'user' : 'assistant' }, m);
                }) : [];
              },
              setChatMessages: function(messages) {
                const updates = [];
                if (Array.isArray(messages)) {
                  messages.forEach(function(item) {
                    if (!item || typeof item !== 'object') return;
                    const id = typeof item.message_id === 'number' ? item.message_id : -1;
                    if (id >= 0 && id < initialChat.length) {
                      const nextText = typeof item.message === 'string'
                        ? item.message
                        : (typeof item.mes === 'string' ? item.mes : null);
                      if (nextText !== null) {
                        initialChat[id].mes = nextText;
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
              setExtensionPrompt: function(key, value, position, depth) {
                const id = String(key || '').trim();
                if (!id) return false;
                const text = value == null ? '' : String(value);
                if (!text.trim()) {
                  postBridge({ type: 'uninjectPrompts', ids: [id] });
                } else {
                  const pos = (position === 1 || position === 'in_chat') ? 'in_chat' : 'before_prompt';
                  postBridge({
                    type: 'injectPrompts',
                    items: [{ id: id, role: 'system', content: text, position: pos, depth: typeof depth === 'number' ? depth : 0, order: 0 }]
                  });
                }
                return true;
              },
              eventOn: stEventSource.on,
              eventEmit: stEventSource.emit
            };
            window.getVariables = window.TavernHelper.getVariables;
            window.replaceVariables = window.TavernHelper.replaceVariables;
            window.insertOrAssignVariables = window.TavernHelper.insertOrAssignVariables;
            window.updateVariablesWith = window.TavernHelper.updateVariablesWith;
            window.deleteVariable = window.TavernHelper.deleteVariable;
            window.getChatMessages = window.TavernHelper.getChatMessages;
            window.setChatMessages = window.TavernHelper.setChatMessages;
            window.injectPrompts = window.TavernHelper.injectPrompts;
            window.uninjectPrompts = window.TavernHelper.uninjectPrompts;
            window.eventOn = window.TavernHelper.eventOn;
            window.eventEmit = window.TavernHelper.eventEmit;
            window.SillyTavern = {
              getContext: function() {
                return {
                  extensionSettings: extSettings,
                  chatCompletionSettings: initialOAISettings,
                  oai_settings: initialOAISettings,
                  chat: initialChat,
                  name1: userName1,
                  name2: charName2,
                  characterId: 0,
                  characters: [{ name: charName2, avatar: 'character.png' }],
                  eventSource: stEventSource,
                  event_types: stEventTypes,
                  getPresetManager: function() {
                    return {
                      getSelectedPresetName: function() { return presetName; },
                      getCompletionPresetByName: function() { return initialOAISettings; }
                    };
                  },
                  setExtensionPrompt: window.TavernHelper.setExtensionPrompt,
                  injectPrompts: window.TavernHelper.injectPrompts,
                  uninjectPrompts: window.TavernHelper.uninjectPrompts,
                  getChatMessages: window.TavernHelper.getChatMessages,
                  saveSettings: syncPresetEntriesToHost,
                  saveSettingsDebounced: syncPresetEntriesToHost
                };
              }
            };
            window.XBTasks = {
              list: function() { return initialTasks.map(function(t) { return { task: t, scope: 'preset' }; }); },
              find: function(name) {
                for (let i = 0; i < initialTasks.length; i++) {
                  if (initialTasks[i].name === name || initialTasks[i].id === name) {
                    return { task: initialTasks[i], scope: 'preset' };
                  }
                }
                return null;
              },
              setProps: async function(name, props, scope) {
                const targetName = String(name || '');
                const ref = window.XBTasks.find(targetName, scope);
                const target = (ref && ref.task) ? ref.task : ref;
                if (target && props && typeof props === 'object') {
                  Object.assign(target, props);
                  if (props.x && props.x.LittleWhiteBox && typeof props.x.LittleWhiteBox === 'object') {
                    target.LittleWhiteBox = Object.assign(target.LittleWhiteBox || {}, props.x.LittleWhiteBox);
                    Object.assign(target, props.x.LittleWhiteBox);
                  }
                  if (typeof props.disabled === 'boolean') {
                    target.autoEnabled = !props.disabled;
                  }
                }
                if (targetName && props && typeof props === 'object') {
                  postBridge({ type: 'setProps', name: targetName, props: props });
                }
                return true;
              }
            };
            function buildOrderedPromptReadyList() {
              const prompts = Array.isArray(initialOAISettings.prompts) ? initialOAISettings.prompts : [];
              const promptById = {};
              for (let i = 0; i < prompts.length; i++) {
                const p = prompts[i];
                if (p && p.identifier) promptById[p.identifier] = p;
              }
              const orderGroup = Array.isArray(initialOAISettings.prompt_order) && initialOAISettings.prompt_order.length > 0
                ? initialOAISettings.prompt_order[0]
                : null;
              const orderList = (orderGroup && Array.isArray(orderGroup.order)) ? orderGroup.order : [];
              const list = [];
              let chatHistoryInserted = false;
              function appendChatHistory() {
                if (chatHistoryInserted || !Array.isArray(initialChat)) return;
                chatHistoryInserted = true;
                for (let c = 0; c < initialChat.length; c++) {
                  const m = initialChat[c];
                  if (!m) continue;
                  list.push({
                    role: m.is_user ? 'user' : 'assistant',
                    content: m.mes || '',
                    __isChatHistory: true
                  });
                }
              }
              if (orderList.length > 0) {
                for (let i = 0; i < orderList.length; i++) {
                  const item = orderList[i];
                  if (!item || !item.identifier) continue;
                  const p = promptById[item.identifier];
                  if (item.identifier === 'chatHistory') {
                    const chatEnabled = (typeof item.enabled === 'boolean') ? item.enabled : (p ? !!p.enabled : true);
                    if (chatEnabled) appendChatHistory();
                    continue;
                  }
                  if (!p || p.marker) continue;
                  const isEnabled = (typeof item.enabled === 'boolean') ? item.enabled : !!p.enabled;
                  if (!isEnabled) continue;
                  list.push({
                    role: p.role || 'system',
                    content: p.content || '',
                    identifier: p.identifier,
                    name: p.name || '',
                    enabled: true
                  });
                }
              } else {
                for (let i = 0; i < prompts.length; i++) {
                  const p = prompts[i];
                  if (!p) continue;
                  if (p.identifier === 'chatHistory') {
                    if (p.enabled !== false) appendChatHistory();
                    continue;
                  }
                  if (!p.enabled || p.marker) continue;
                  list.push({
                    role: p.role || 'system',
                    content: p.content || '',
                    identifier: p.identifier || '',
                    name: p.name || '',
                    enabled: true
                  });
                }
              }
              if (!chatHistoryInserted) {
                appendChatHistory();
              }
              return list;
            }
            function applyPromptReadyEditsBack(promptReadyList) {
              if (!Array.isArray(promptReadyList)) return;
              const prompts = Array.isArray(initialOAISettings.prompts) ? initialOAISettings.prompts : [];
              const promptById = {};
              for (let i = 0; i < prompts.length; i++) {
                const p = prompts[i];
                if (p && p.identifier) promptById[p.identifier] = p;
              }
              const orderGroup = Array.isArray(initialOAISettings.prompt_order) && initialOAISettings.prompt_order.length > 0
                ? initialOAISettings.prompt_order[0]
                : null;
              const orderById = {};
              if (orderGroup && Array.isArray(orderGroup.order)) {
                for (let i = 0; i < orderGroup.order.length; i++) {
                  const o = orderGroup.order[i];
                  if (o && o.identifier) orderById[o.identifier] = o;
                }
              }
              let firstChatHistoryIndex = -1;
              for (let i = 0; i < promptReadyList.length; i++) {
                if (promptReadyList[i] && promptReadyList[i].__isChatHistory) {
                  firstChatHistoryIndex = i;
                  break;
                }
              }
              const injectedItems = [];
              for (let i = 0; i < promptReadyList.length; i++) {
                const item = promptReadyList[i];
                if (!item || item.__isChatHistory) continue;
                const target = item.identifier ? promptById[item.identifier] : null;
                if (target) {
                  if (typeof item.content === 'string') {
                    target.content = item.content;
                  }
                  if (typeof item.enabled === 'boolean') {
                    target.enabled = item.enabled;
                    if (orderById[item.identifier]) {
                      orderById[item.identifier].enabled = item.enabled;
                    }
                  }
                  if (item.role === 'system' || item.role === 'user' || item.role === 'assistant') {
                    target.role = item.role;
                  }
                } else {
                  const content = (typeof item.content === 'string') ? item.content : '';
                  if (content.length > 0) {
                    const role = (item.role === 'system' || item.role === 'user' || item.role === 'assistant')
                      ? item.role
                      : 'system';
                    const position = (firstChatHistoryIndex >= 0 && i < firstChatHistoryIndex)
                      ? 'before_prompt'
                      : 'after_prompt';
                    injectedItems.push({
                      id: 'hook_prompt_ready_' + i,
                      role: role,
                      content: content,
                      position: position,
                      order: i
                    });
                  }
                }
              }
              if (injectedItems.length > 0) {
                postBridge({ type: 'injectPrompts', items: injectedItems });
              }
            }
            window.__runHeadlessHooks = async function() {
              const encodedList = \(scriptsArrayJSON);
              const AsyncFunction = Object.getPrototypeOf(async function(){}).constructor;
              for (let i = 0; i < encodedList.length; i++) {
                try {
                  const bin = atob(encodedList[i]);
                  const bytes = new Uint8Array(bin.length);
                  for (let j = 0; j < bin.length; j++) bytes[j] = bin.charCodeAt(j);
                  const src = new TextDecoder('utf-8').decode(bytes);
                  const fn = new AsyncFunction(src);
                  await fn();
                } catch (_) {}
              }
              await new Promise(function(r) { nativeSetTimeout(r, 0); });
              if (hookPhase === 'post_reply') {
                const msgIndex = Math.max(0, (Array.isArray(initialChat) ? initialChat.length : 1) - 1);
                try { await stEventSource.emit(stEventTypes.MESSAGE_RECEIVED, msgIndex); } catch (_) {}
                try { await stEventSource.emit(stEventTypes.GENERATION_ENDED, latestReplyText); } catch (_) {}
                await waitForShortTimers(2400);
                syncPresetEntriesToHost();
              } else if (hookPhase === 'chat_changed') {
                try { await stEventSource.emit(stEventTypes.CHAT_CHANGED, presetName); } catch (_) {}
                try { await stEventSource.emit(stEventTypes.OAI_PRESET_CHANGED_AFTER, presetName); } catch (_) {}
                try { await stEventSource.emit(stEventTypes.SETTINGS_UPDATED); } catch (_) {}
                await waitForShortTimers(2400);
                syncPresetEntriesToHost();
              } else {
                try { await stEventSource.emit(stEventTypes.GENERATION_STARTED, 'normal', {}, false); } catch (_) {}
                try { await stEventSource.emit(stEventTypes.CHAT_COMPLETION_SETTINGS_READY, initialOAISettings); } catch (_) {}
                const promptReadyList = buildOrderedPromptReadyList();
                try {
                  await stEventSource.emit(stEventTypes.CHAT_COMPLETION_PROMPT_READY, {
                    chat: promptReadyList,
                    dryRun: false
                  });
                } catch (_) {}
                applyPromptReadyEditsBack(promptReadyList);
                await waitForShortTimers(2400);
                syncPresetEntriesToHost();
              }
              postBridge({ type: 'hookDone' });
            };
          })();
          </script>
        </head>
        <body>
          <div id="extensions_settings"></div>
          <div id="extensions_settings2"></div>
          \(hiddenModelControls)
          <script>
            window.__runHeadlessHooks && window.__runHeadlessHooks();
          </script>
        </body>
        </html>
        """
    }
}
