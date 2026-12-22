import Combine
import Foundation
import ReaderDomain
import SwiftUI
import UIKit

// MARK: - 1. Floating Edge-Docked Quick-Access Orb (剧场悬浮快捷控件)

/// Draggable, edge-docking quick-access orb styled in the 「浑仪书阁」 visual system.
/// Keeps a minimal translucent footprint, remembers its edge and vertical fraction,
/// and expands an extensible quick-action menu without blocking the bottom composer or keyboard.
private struct StoryDeckButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

private struct StoryOrbPressStyle: ButtonStyle {
    let reduceMotion: Bool
    let dragging: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaleEffect(reduceMotion ? 1 : (dragging ? 1.05 : (configuration.isPressed ? 0.96 : 1)))
    }
}

private struct StoryBookmarkShape: Shape {
    let right: Bool
    func path(in rect: CGRect) -> Path {
        let r = min(rect.width * 0.60, rect.height / 2)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + r, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - r), control: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        path.addQuadCurve(to: CGPoint(x: rect.minX + r, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        path.closeSubpath()
        if right { return path }
        return path.applying(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: rect.midX * 2, ty: 0))
    }
}

@MainActor
struct StoryTheaterFloatingQuickOrb: View {
    let style: StoryResolvedStyle
    let characterCount: Int
    let hasVariables: Bool
    let isVariablesExpanded: Bool
    let isBusy: Bool
    let isComposing: Bool
    let sessionID: UUID
    let hasScriptButtons: Bool
    var hasPresetConsoles: Bool = false
    let onOpenMenu: () -> Void
    let onOpenCharacterDeck: () -> Void
    let onOpenExtensionsAndTasks: () -> Void
    let onToggleVariables: () -> Void
    let onOpenPlugin: (StoryTheaterPluginShortcut) -> Void

    @AppStorage("story.floatingOrb.dockRight") private var dockRight = true
    @AppStorage("story.floatingOrb.verticalFraction") private var verticalFraction = 0.56
    @State private var center = CGPoint.zero
    @State private var origin: CGPoint?
    @State private var tapReleaseTask: Task<Void, Never>?
    @State private var suppressTap = false
    @State private var isExpanded = false
    @State private var plugins: [StoryTheaterPluginShortcut] = []
    @State private var refresh = UUID()
    private var isDragging: Bool { origin != nil }
    private var tucked: Bool { !isExpanded && !isDragging }
    // The visible tab fits inside the current text margin. Keep a 48 pt
    // touch target even with compact prose or while the keyboard is up.
    private var tabWidth: CGFloat { style.proseHorizontalInset - 1 }
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let orbSize: CGFloat = 46
    private let edgeInset: CGFloat = 12

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private var orbAccent: Color { style.accent }

    private func dockPoint(in size: CGSize) -> CGPoint {
        let inset: CGFloat = isExpanded ? edgeInset + orbSize / 2 : 24
        return bounded(CGPoint(x: dockRight ? size.width - inset : inset, y: size.height * CGFloat(verticalFraction)), in: size)
    }

    private func bounded(_ point: CGPoint, in size: CGSize) -> CGPoint {
        // The parent already excludes the status bar, composer and immersive
        // dock. Re-clamp during interactive keyboard and text-height changes.
        let top = min(24, size.height / 2)
        let bottom = size.height - top
        return CGPoint(x: min(max(24, point.x), max(24, size.width - 24)), y: min(max(top, point.y), bottom))
    }

    private func drag(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: tucked ? 12 : 5, coordinateSpace: .named("story.floatingOrb.canvas"))
            .onChanged { value in
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    let start = origin ?? (center == .zero ? dockPoint(in: size) : center)
                    if origin == nil {
                        tapReleaseTask?.cancel()
                        origin = start
                        suppressTap = true
                        isExpanded = false
                        StoryHaptics.cardTick()
                    }
                    center = bounded(CGPoint(x: start.x + value.translation.width, y: start.y + value.translation.height), in: size)
                }
            }
            .onEnded { value in
                guard let start = origin else { return }
                let projected = value.translation.width * 0.65 + value.predictedEndTranslation.width * 0.35
                let right = start.x + projected >= size.width / 2
                let fraction = Double(center.y / max(1, size.height))
                dockRight = right
                verticalFraction = fraction
                let target = dockPoint(in: size)
                withAnimation(reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.80)) {
                    origin = nil
                    center = target
                }
                tapReleaseTask = Task { @MainActor in
                    await Task.yield()
                    guard !Task.isCancelled else { return }
                    suppressTap = false
                }
            }
    }

    var body: some View {
        GeometryReader { geo in
            let safeWidth = max(geo.size.width, 160)
            let safeHeight = geo.size.height
            let resolvedCenter = center == .zero ? dockPoint(in: geo.size) : center
            let currentX = resolvedCenter.x
            let currentY = resolvedCenter.y
            let extras = plugins.count + ((!plugins.isEmpty || hasPresetConsoles) ? 1 : 0) + (hasScriptButtons ? 1 : 0)
            let menuHeight = min(max(0, safeHeight - 16), CGFloat(174 + min(extras, 4) * 50))

            ZStack {
                if isExpanded {
                    Color.black.opacity(0.001)
                        .ignoresSafeArea()
                        .onTapGesture {
                            collapseMenu()
                        }
                }

                if isExpanded {
                    quickMenuPanel(height: menuHeight)
                        .position(
                            x: dockRight ? max(100, currentX - 122) : min(safeWidth - 100, currentX + 122),
                            y: min(max(currentY, menuHeight / 2 + 8), safeHeight - menuHeight / 2 - 8)
                        )
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.86, anchor: dockRight ? .trailing : .leading).combined(with: .opacity))
                        .zIndex(2)
                }

                orbButton
                    .frame(width: tucked ? 32 : 48, height: 48, alignment: dockRight ? .trailing : .leading)
                    .contentShape(Rectangle())
                    .highPriorityGesture(drag(in: geo.size))
                    .position(
                        x: tucked ? (dockRight ? geo.size.width - 16 : 16) : resolvedCenter.x,
                        y: resolvedCenter.y
                    )
                    .zIndex(3)
            }
            .coordinateSpace(name: "story.floatingOrb.canvas")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onAppear {
                center = dockPoint(in: geo.size)
            }
            .onChange(of: geo.size) { size in
                if !isDragging { center = dockPoint(in: size) }
            }
            .onChange(of: tucked) { _ in
                guard !isDragging else { return }
                let target = dockPoint(in: geo.size)
                if target != center {
                    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { center = target }
                }
            }
            .onDisappear { tapReleaseTask?.cancel(); origin = nil; suppressTap = false }
        }
    }

    private var orbButton: some View {
        Button {
            guard !isDragging, !suppressTap else { return }
            if !isExpanded { onOpenMenu() }
            StoryHaptics.selection()
            if reduceMotion {
                isExpanded.toggle()
            } else {
                withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                    isExpanded.toggle()
                }
            }
        } label: {
            ZStack {
                if tucked {
                    StoryBookmarkShape(right: dockRight)
                        .fill(style.surface)
                        .overlay {
                            StoryBookmarkShape(right: dockRight).stroke(style.edge.opacity(0.48), lineWidth: 0.5)
                        }
                        .frame(width: tabWidth, height: 44)
                        .overlay {
                            Image(systemName: StorySafeSymbol.resolved("sparkle", fallback: "star.fill"))
                                .font(.system(size: min(13, tabWidth - 4), weight: .semibold))
                                .foregroundStyle(orbAccent)
                        }
                } else {
                    Circle().fill(style.surface)
                        .overlay { Circle().strokeBorder(style.edge.opacity(0.48), lineWidth: 0.5) }
                        .frame(width: orbSize, height: orbSize)
                    Image(systemName: isExpanded ? "xmark" : StorySafeSymbol.resolved("sparkles.rectangle.stack", fallback: "rectangle.stack"))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(orbAccent)
                }
            }
            .shadow(color: isDragging ? Color.black.opacity(0.22) : .clear, radius: isDragging ? 8 : 0, y: isDragging ? 4 : 0)
            .opacity(tucked && !reduceTransparency ? 0.84 : 1)
            .frame(width: tucked ? 32 : 48, height: 48, alignment: tucked ? (dockRight ? .trailing : .leading) : .center)
            .contentShape(Rectangle())
        }
        .buttonStyle(StoryOrbPressStyle(reduceMotion: reduceMotion, dragging: isDragging))
        .onChange(of: isComposing) { active in if active { collapseMenu() } }
        .onChange(of: isBusy) { busy in if busy { collapseMenu() } }
        .accessibilityLabel(isExpanded ? "收起剧场快捷菜单" : "展开剧场快捷菜单")
        .accessibilityHint("可拖到屏幕两侧，打开角色、插件和变量")
        .accessibilityIdentifier("story.floatingOrb.button")
    }

    private func quickMenuPanel(height: CGFloat) -> some View {
        ScrollView {
            quickMenuContent
        }
        .frame(width: 184, height: height)
        .background(style.surface, in: RoundedRectangle(cornerRadius: 16))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .accessibilityIdentifier("story.floatingOrb.menu")
        .task(id: refresh) {
            let entries = await StoryTheaterPluginShortcut.installed(in: sessionID)
            if !Task.isCancelled { plugins = entries }
        }
        .onReceive(NotificationCenter.default.publisher(for: .storyTavernSettingsDidChange)) { _ in
            refresh = UUID()
        }
    }

    private var quickMenuContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            quickMenuRow(
                icon: "person.crop.rectangle.stack",
                title: "角色卡手牌",
                badge: characterCount > 0 ? "\(characterCount) 张" : "主角",
                isHighlighted: true,
                disabled: false,
                accessibilityID: "story.floatingOrb.characterDeck"
            ) {
                collapseMenu()
                onOpenCharacterDeck()
            }

            quickMenuRow(
                icon: "puzzlepiece.extension",
                title: "插件与任务",
                badge: nil,
                isHighlighted: false,
                disabled: isBusy,
                accessibilityID: "story.floatingOrb.extensions"
            ) {
                collapseMenu()
                onOpenExtensionsAndTasks()
            }

            quickMenuRow(
                icon: "slider.horizontal.below.square.filled.and.square",
                title: "本局变量",
                badge: hasVariables ? (isVariablesExpanded ? "显示中" : "已收起") : "暂无",
                isHighlighted: hasVariables && isVariablesExpanded,
                disabled: !hasVariables,
                accessibilityID: "story.floatingOrb.variables"
            ) {
                collapseMenu()
                onToggleVariables()
            }

            if !plugins.isEmpty || hasScriptButtons || hasPresetConsoles {
                Divider()
                    .overlay(orbAccent.opacity(0.22))
                ForEach(plugins) { plugin in
                    pluginRow(plugin, icon: "puzzlepiece", badge: "菜单")
                }
                if !plugins.isEmpty || hasPresetConsoles {
                    pluginRow(.tools(in: sessionID), icon: "wrench.and.screwdriver", badge: hasPresetConsoles && plugins.isEmpty ? "控制台" : "共用")
                }
                if hasScriptButtons {
                    pluginRow(.buttons(in: sessionID), icon: "rectangle.grid.2x2", badge: "共用")
                }
            }
        }
        .padding(10)
    }

    private func pluginRow(_ shortcut: StoryTheaterPluginShortcut, icon: String, badge: String) -> some View {
        quickMenuRow(icon: icon, title: shortcut.title, badge: badge, isHighlighted: false, disabled: isBusy,
                     accessibilityID: shortcut.accessibilityID) {
            guard isExpanded, !isDragging, !suppressTap else { return }
            collapseMenu()
            onOpenPlugin(shortcut)
        }
    }

    private func quickMenuRow(
        icon: String,
        title: String,
        badge: String?,
        isHighlighted: Bool,
        disabled: Bool,
        accessibilityID: String,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            StoryHaptics.selection()
            action()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: StorySafeSymbol.resolved(icon, fallback: "rectangle.stack"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isHighlighted ? orbAccent : style.accent)
                    .frame(width: 24, height: 24)
                    .background((isHighlighted ? orbAccent : style.accent).opacity(0.14), in: Circle())
                    .accessibilityHidden(true)

                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(style.foreground)
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 4)

                if let badge {
                    Text(badge)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(isHighlighted ? orbAccent : style.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(style.subtleSurface.opacity(0.85), in: Capsule())
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(style.subtleSurface.opacity(style.isDark ? 0.55 : 0.65), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(StoryDeckButtonStyle())
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
        .accessibilityIdentifier(accessibilityID)
    }

    private func collapseMenu() {
        if reduceMotion {
            isExpanded = false
        } else {
            withAnimation(.spring(response: 0.26, dampingFraction: 0.86)) {
                isExpanded = false
            }
        }
    }
}

private struct StoryDieFacets: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let radius = min(rect.width, rect.height) / 2
        func point(_ angle: Double, _ scale: CGFloat) -> CGPoint {
            CGPoint(x: rect.midX + CGFloat(sin(angle)) * radius * scale,
                    y: rect.midY - CGFloat(cos(angle)) * radius * scale)
        }
        let step = Double.pi / 3
        for i in 0..<6 {
            let angle = step * Double(i)
            let outer = point(angle, 1)
            path.move(to: outer)
            path.addLine(to: point(angle + step, 1))
            path.addLine(to: point(angle + step / 2, 0.64))
            path.addLine(to: outer)
            path.move(to: point(angle + step / 2, 0.64))
            path.addLine(to: point(angle + 1.5 * step, 0.64))
        }
        return path
    }
}

/// A visual receipt for the already frozen ruling. No RNG, request, or wait in the send path.
@MainActor
struct StoryFateDiceRollOverlay: View {
    let result: StoryFateDiceRollResult
    let style: StoryResolvedStyle
    let onDismiss: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var raised = false
    @State private var spinning = false
    @State private var settled = false
    @State private var fading = false
    @State private var dismissed = false

    private var random: Bool { result.mode == .hybrid }
    private var caption: String {
        if result.isInlineMerged { return random ? "本轮偏折，并非胜负" : "纯 AI 写实 · 无随机骰" }
        guard let base = result.situationScore, let total = result.totalScore else { return result.badgeText }
        let luck = random ? " · 骰点 \(String(format: "%+d", result.roll))" : ""
        let floor = total == 72 && total > base + result.modifier + result.roll ? "（实力保底）" : ""
        return "\(result.attribute) · 局势 \(base) · 修正 \(String(format: "%+d", result.modifier))\(luck) → \(total)\(floor)"
    }
    private var face: String {
        if result.isInlineMerged { return String(format: "%+d", result.roll) }
        return result.totalScore.map { String($0) } ?? result.attribute
    }
    private func dismissOnce() {
        guard !dismissed else { return }
        dismissed = true
        onDismiss()
    }

    var body: some View {
        VStack(spacing: 0) {
            Button(action: dismissOnce) {
                VStack(spacing: 8) {
                    if random {
                        ZStack {
                            StoryDieFacets().stroke(style.accent, style: StrokeStyle(lineWidth: 1.3, lineJoin: .round))
                                .rotation3DEffect(.degrees(spinning ? 360 : 0), axis: (x: 0.3, y: 1, z: 0.2))
                            if settled || reduceMotion {
                                Text(face).font(.system(.title2, design: .serif).weight(.bold)).monospacedDigit()
                            }
                        }
                        .frame(width: 100, height: 100)
                        .background(RadialGradient(colors: [style.accentSoft, .clear], center: .center, startRadius: 8, endRadius: 72))
                    }
                    Text(result.outcome)
                        .font(.system(.title3, design: .serif).weight(.bold))
                        .foregroundStyle(style.sealAccent)
                        .padding(.horizontal, 12).padding(.vertical, 4)
                        .overlay { RoundedRectangle(cornerRadius: 5).stroke(style.sealAccent, lineWidth: 1) }
                        .opacity(settled || reduceMotion || !random ? 1 : 0)
                    Text(caption).font(.caption.monospacedDigit()).multilineTextAlignment(.center)
                        .opacity(settled || reduceMotion || !random ? 1 : 0)
                }
                .foregroundStyle(style.foreground)
                .frame(maxWidth: 244)
                .padding(14)
                .background(style.surface.opacity(0.96), in: RoundedRectangle(cornerRadius: 18))
                .overlay(alignment: .topLeading) {
                    StoryWorldSeal(motif: style.worldMotif, tint: style.accent, size: 26).padding(10)
                }
                .shadow(color: .black.opacity(0.13), radius: 12, y: 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(result.outcome)，\(caption)，轻点收起")
            .accessibilityIdentifier("story.theater.diceResult")
            .scaleEffect(reduceMotion || !random || raised ? 1 : 0.92)
            .opacity(fading || dismissed ? 0 : 1)
            .allowsHitTesting(!fading && !dismissed)
            Spacer(minLength: 0)
        }
        .padding(.top, 76)
        .task { @MainActor in
            do {
                if random && !reduceMotion {
                    withAnimation(.easeOut(duration: 0.12)) { raised = true }
                    try await Task.sleep(for: .milliseconds(120))
                    guard !dismissed else { return }
                    withAnimation(.easeOut(duration: 0.4)) { spinning = true }
                    try await Task.sleep(for: .milliseconds(400))
                    guard !dismissed else { return }
                    StoryHaptics.diceSettle()
                    withAnimation(.easeOut(duration: 0.12)) { settled = true }
                    try await Task.sleep(for: .milliseconds(580))
                } else {
                    try await Task.sleep(for: .milliseconds(1100))
                }
                guard !dismissed else { return }
                withAnimation(.easeOut(duration: 0.2)) { fading = true }
                try await Task.sleep(for: .milliseconds(200))
                dismissOnce()
            } catch { return }
        }
    }
}

// MARK: - 2. Translucent Scrim + Poker Hand Fan Character Deck Overlay (遮罩手牌角色卡)

// The live fan and the release use the same screen-space distance. Clamp
// before rounding so dragging past either end never selects a phantom card.
struct StoryHandFanPosition {
    let center: CGFloat
    let index: Int
    let drawsCard: Bool

    init(start: Int, count: Int, step: CGFloat, translation: CGSize) {
        let vertical = abs(translation.height) > abs(translation.width)
        let distance = vertical ? 0 : translation.width
        center = min(CGFloat(count - 1), max(0, CGFloat(start) - distance / step))
        index = Int(center.rounded())
        drawsCard = vertical && translation.height < -48
    }
}

// Keep continuous drag state out of the overlay and its mention/history
// tasks. GestureState also resets if the system interrupts a touch.
private struct StoryHandFanDrag<Content: View>: View {
    let start: Int
    let count: Int
    let step: CGFloat
    let settle: (StoryHandFanPosition) -> Void
    let content: (StoryHandFanPosition) -> Content
    @GestureState private var translation: CGSize = .zero
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func position(_ offset: CGSize) -> StoryHandFanPosition {
        StoryHandFanPosition(start: start, count: count, step: step, translation: offset)
    }

    var body: some View {
        content(position(translation))
            .gesture(
                DragGesture(minimumDistance: 10)
                    .updating($translation) { value, offset, transaction in
                        transaction.disablesAnimations = true
                        offset = value.translation
                    }
                    .onEnded { value in settle(position(value.translation)) }
            )
            .animation(reduceMotion || translation != .zero ? nil : .spring(response: 0.28, dampingFraction: 0.87),
                       value: translation == .zero)
    }
}

/// Floating character deck overlay presented directly above `StorySessionTheaterView`.
/// Displays protagonist + supporting bond cards in a curved poker-hand arc at the lower half;
/// swipe to fan-select, tap to draw a strict 3:4 portrait card to center, and flip 3D 180° in place.
@MainActor
struct StoryHandFanCharacterDeckOverlay: View {
    let session: StorySession
    let appearance: LibraryAppearance
    let style: StoryResolvedStyle
    var turns: [StoryTurn] = []
    let onCallCharacter: (String) -> Void
    let onOpenProfileEditor: () -> Void
    let onOpenVisualManager: () -> Void
    let onDismiss: () -> Void
    let onJumpToTurn: (Int) -> Void

    private struct DeckRequest: Equatable, Sendable {
        let sessionID: UUID
        let roleName: String
        let turn: Int
        let automaticRevision: Int
        let portraitRevision: Int
    }

    private struct MentionRequest: Equatable {
        let id: String?
        let turn: Int
        let names: [String]
    }

    private final class Subject: Sendable {
        let sheet: StoryCharacterVisualSheet
        let names: [String]
        init(sheet: StoryCharacterVisualSheet, names: [String]) {
            self.sheet = sheet
            self.names = names
        }
    }

    private enum DeckPanel: Identifiable {
        case roster(UUID?)
        case portrait(Subject)

        var id: String {
            switch self {
            case .roster(let person): "roster-" + (person?.uuidString ?? "")
            case .portrait(let subject): "portrait-" + subject.sheet.id.uuidString
            }
        }
    }

    private enum DeckCard: Identifiable, Sendable {
        case protagonist(UUID, String, Subject?)
        case supporting(Subject)

        var id: String {
            switch self {
            case .protagonist(let id, _, _): return "protagonist-\(id.uuidString)"
            case .supporting(let person): return "supporting-\(person.sheet.id.uuidString)"
            }
        }

        var displayName: String {
            switch self {
            case .protagonist(_, let name, _): return name
            case .supporting(let person): return person.sheet.name
            }
        }

        var imagePath: String? { visualSheet?.portraitDisplayPath }
        var visualSheet: StoryCharacterVisualSheet? { subject?.sheet }

        var subject: Subject? {
            switch self {
            case .protagonist(_, _, let person): return person
            case .supporting(let person): return person
            }
        }
    }

    @ObservedObject private var autoPortraitCoordinator = StoryCharacterAutoPortraitCoordinator.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Environment(\.accessibilityReduceTransparency) private var solidBackdrop
    private struct DeckInventory: Sendable {
        let sessionID: UUID
        let common: [DeckCard]
        let collection: [DeckCard]
        let initialScope: StoryPeople.HandScope
        let positions: [UUID: Int]

        func index(of card: DeckCard, scope: StoryPeople.HandScope) -> Int? {
            switch card {
            case .protagonist: return 0
            case .supporting(let person):
                guard let index = positions[person.sheet.id], scope == .collection || index < common.count else { return nil }
                return index
            }
        }
    }

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var deckTypeSize
    @State private var inventory: DeckInventory?
    @State private var choice: StoryPeople.HandScope?
    @State private var portraitRevision = 0
    @State private var focusedIndex: Int = 0
    @State private var latestMention: [String: Int] = [:]
    @Namespace private var cardMotion
    @State private var drawnCardID: String? = nil
    @State private var isDrawnCardFlipped: Bool = false
    @State private var fullscreenImage: UIImage? = nil
    @State private var panel: DeckPanel?
    @State private var pendingJump: Int?
    @Environment(\.storyWorldGenre) private var genre

    // The deck controls always sit on a dim scrim, even over a light reading theme.
    private var controlAccent: Color { Color(red: 0.96, green: 0.83, blue: 0.59) }

    private var goldAccent: Color {
        appearance.isDarkSurface
            ? Color(red: 0.85, green: 0.69, blue: 0.42)
            : appearance.accent
    }

    // Dragging the fan only consults the prepared array and its visible window.
    // The placeholder carries no sheet and never starts a portrait operation.
    private var deckCards: [DeckCard] {
        guard let inventory, inventory.sessionID == session.id else {
            return [.protagonist(session.id, session.playerName, nil)]
        }
        return (choice ?? inventory.initialScope) == .collection ? inventory.collection : inventory.common
    }

    private var safeFocusedIndex: Int {
        return min(max(0, focusedIndex), deckCards.count - 1)
    }

    private var drawnCard: DeckCard? {
        guard let drawnCardID else { return nil }
        let focused = deckCards[safeFocusedIndex]
        return focused.id == drawnCardID ? focused : nil
    }

    var body: some View {
        let request = DeckRequest(sessionID: session.id, roleName: session.playerName,
                                  turn: turns.last?.sequence ?? 0,
                                  automaticRevision: autoPortraitCoordinator.lastUpdatedToken,
                                  portraitRevision: portraitRevision)
        GeometryReader { _ in
            ZStack {
                ZStack {
                    if !solidBackdrop { Rectangle().fill(.ultraThinMaterial) }
                    Color.black.opacity(solidBackdrop ? 0.88 : 0.68)
                }
                // Keep the theater's own background under the system status bar.
                .ignoresSafeArea(edges: [.horizontal, .bottom])
                .onTapGesture {
                    handleScrimTap()
                }

                VStack(spacing: 0) {
                    topBar
                        .padding(.horizontal, 16)
                        .padding(.top, 12)

                    if drawnCard == nil, let inventory, inventory.sessionID == session.id,
                       inventory.collection.count > inventory.common.count {
                        handScopeBar(inventory)
                            .padding(.horizontal, 16)
                            .padding(.top, 6)
                    }

                    GeometryReader { space in
                        ZStack {
                            if inventory?.sessionID != session.id {
                                ProgressView("整理手牌").tint(controlAccent).foregroundStyle(Color.white)
                            } else if let activeDrawn = drawnCard {
                                drawnCardStage(activeDrawn, availableSize: space.size)
                                    .transition(.opacity)
                            } else {
                                handFanStage(availableSize: space.size)
                                    .transition(.opacity)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .padding(.vertical, 10)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .overlay {
            if let img = fullscreenImage {
                StoryFullScreenImageViewer(image: img) {
                    fullscreenImage = nil
                }
                .clipped()
                .zIndex(50)
            }
        }
        .task(id: request) {
            let loaded = await Self.loadCards(request, session: session)
            guard !Task.isCancelled else { return }
            if inventory?.sessionID != loaded.sessionID {
                choice = nil
                focusedIndex = 0
                drawnCardID = nil
                isDrawnCardFlipped = false
                latestMention.removeAll()
            } else {
                let selected = deckCards[safeFocusedIndex]
                let scope = choice ?? loaded.initialScope
                if let index = loaded.index(of: selected, scope: scope) {
                    focusedIndex = index
                } else {
                    focusedIndex = 0
                    drawnCardID = nil
                    isDrawnCardFlipped = false
                }
            }
            // Pinning a person from the directory can grow Common. Do not
            // collapse the collection under the player's finger on return.
            // Only a tap on the switch below persists across presentations.
            if choice == nil, loaded.initialScope == .collection { choice = .collection }
            inventory = loaded
        }
        .task(id: MentionRequest(id: inventory == nil ? nil : deckCards[safeFocusedIndex].id, turn: request.turn,
                                 names: deckCards[safeFocusedIndex].subject?.names ?? [])) {
            guard inventory?.sessionID == session.id else { return }
            let card = deckCards[safeFocusedIndex]
            guard let person = card.subject else { return }
            let sequence = await Self.findLastMention(names: person.names, turns: turns)
            guard !Task.isCancelled else { return }
            latestMention[card.id] = sequence
        }
        .onChange(of: request.turn) { _ in latestMention.removeAll() }
        .onReceive(NotificationCenter.default.publisher(for: StoryCharacterVisualStore.peopleDidChange)
            .receive(on: DispatchQueue.main)) { event in
            guard event.object as? UUID == session.id else { return }
            portraitRevision &+= 1
        }
        .sheet(item: $panel, onDismiss: finishPanel) { target in
            panelContent(target).environment(\.colorScheme, .dark)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("story.handDeck.overlay")
        .accessibilityAction(.escape) {
            if fullscreenImage != nil { fullscreenImage = nil }
            else { handleScrimTap() }
        }
        #if DEBUG && targetEnvironment(simulator)
        .overlay(alignment: .bottomTrailing) {
            if ReadingUITestFixture.requestsHandDeck { ReadingUITestHandDeckSchemeProbe() }
        }
        #endif
    }

    @ViewBuilder
    private func panelContent(_ target: DeckPanel) -> some View {
        switch target {
        case .roster(let person):
            StoryPeopleSheet(session: session, turns: turns, appearance: appearance, genre: genre, initialID: person) { turn in
                pendingJump = turn
                panel = nil
            }
            .foregroundStyle(appearance.foreground)
        case .portrait(let subject):
            StoryPortraitStudioSheet(sessionID: session.id, sheet: subject.sheet, protagonistName: session.playerName,
                                     profile: subject.sheet.isProtagonist ? session.profile : nil,
                                     worldGenre: genre, appearance: appearance, sourceSession: session)
        }
    }

    private func finishPanel() {
        if let turn = pendingJump {
            pendingJump = nil
            onDismiss()
            onJumpToTurn(turn)
        } else { portraitRevision &+= 1 }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                deckHeading
                Spacer(minLength: 4)
                deckTopActions
            }
            HStack(spacing: 4) {
                deckHeading
                Spacer(minLength: 0)
                deckTopActions.labelStyle(.iconOnly)
            }
            VStack(spacing: 0) {
                deckHeading
                deckTopActions.labelStyle(.iconOnly)
            }
        }
    }

    @ViewBuilder
    private var deckHeading: some View {
        if drawnCard != nil && deckCards.count > 1 {
            HStack(spacing: 0) {
                cardStepButton(-1)
                Text("\(safeFocusedIndex + 1)/\(deckCards.count)")
                    .font(.caption.monospacedDigit()).foregroundStyle(.white)
                    .lineLimit(1).minimumScaleFactor(0.75)
                cardStepButton(1)
            }
        } else {
            handTitle
        }
    }

    private func cardStepButton(_ delta: Int) -> some View {
        Button { stepDrawnCard(by: delta) } label: {
            Image(systemName: delta < 0 ? "chevron.left" : "chevron.right")
                .foregroundStyle(.white).frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(delta < 0 ? "上一张角色卡" : "下一张角色卡")
        .accessibilityIdentifier(delta < 0 ? "story.handDeck.previous" : "story.handDeck.next")
    }

    private var handTitle: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                Image(systemName: StorySafeSymbol.resolved("person.crop.rectangle.stack", fallback: "person"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(controlAccent)
                    .accessibilityHidden(true)
                Text("角色手牌")
                    .font(.system(.subheadline, design: .serif).weight(.bold))
                    .foregroundStyle(Color.white)
                Text(inventory?.sessionID == session.id ? "\(deckCards.count) 张" : "整理中")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.88))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.white.opacity(0.16), in: Capsule())
            }
            Text(deckGestureHint)
                .font(.caption2)
                .foregroundStyle(Color.white.opacity(0.75))
        }
    }

    private func handScopeBar(_ cards: DeckInventory) -> some View {
        let scope = choice ?? cards.initialScope
        return HStack(spacing: 4) {
            scopeButton(.common, title: "常用", count: cards.common.count, selected: scope == .common)
            scopeButton(.collection, title: "全部手牌", count: cards.collection.count, selected: scope == .collection)
        }
        .padding(3)
        .background(Color.white.opacity(0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .frame(maxWidth: 430)
    }

    private func scopeButton(_ scope: StoryPeople.HandScope, title: String, count: Int, selected: Bool) -> some View {
        Button {
            // Tapping the already visible default also makes it an explicit choice.
            let key = StoryPeople.HandScope.preferenceKey(sessionID: session.id)
            UserDefaults.standard.set(scope.rawValue, forKey: key)
            choice = scope
            guard !selected else { return }
            // Common is a prefix, so switching scope needs no linear search.
            if scope == .common, let inventory, focusedIndex >= inventory.common.count { focusedIndex = 0 }
            StoryHaptics.selection()
        } label: {
            StoryFittingRow(spacing: 6, stackedSpacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text("\(count)").font(.caption.monospacedDigit())
            }
            .foregroundStyle(selected ? Color.black : Color.white)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(selected ? controlAccent : Color.clear, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(StoryDeckButtonStyle())
        .accessibilityLabel("\(title)，\(count) 张")
        .accessibilityHint(scope == .common ? "主角、置顶、在场和同行的人物" : "包括暂未分类的人物。故人和已收纳的人物保留在人物册")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("story.handDeck.scope.\(scope.rawValue)")
    }

    private var deckGestureHint: String {
        guard let card = drawnCard else { return "轻扫选牌 · 上抽细看" }
        if isDrawnCardFlipped { return "双击翻回 · 从顶部下滑归位" }
        return card.imagePath?.isEmpty == false ? "双击看大图 · 下滑归位" : "双击翻面 · 下滑归位"
    }

    private var deckTopActions: some View {
        HStack(spacing: 4) {
            Button {
                StoryHaptics.selection()
                panel = .roster(nil)
            } label: {
                Label("人物册", systemImage: "person.2")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(controlAccent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(controlAccent.opacity(0.16), in: Capsule())
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(StoryDeckButtonStyle())
            .accessibilityIdentifier("story.handDeck.people")

            Button {
                StoryHaptics.selection()
                onDismiss()
                onOpenVisualManager()
            } label: {
                Label("形象库", systemImage: StorySafeSymbol.resolved("photo.on.rectangle.angled", fallback: "photo"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.white.opacity(0.16), in: Capsule())
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(StoryDeckButtonStyle())
            .accessibilityIdentifier("story.handDeck.openVisuals")

            Button {
                StoryHaptics.selection()
                onDismiss()
            } label: {
                Label("收起", systemImage: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(Color.black.opacity(0.55), in: Capsule())
                    .overlay {
                        Capsule()
                            .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.7)
                            .allowsHitTesting(false)
                    }
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(StoryDeckButtonStyle())
            .accessibilityLabel("收起角色手牌")
            .accessibilityIdentifier("story.handDeck.close")
        }
    }

    // MARK: - Poker Hand Fan Stage

    nonisolated static func findLastMention(names: [String], turns: [StoryTurn]) async -> Int {
        StoryPeople.lastMention(names: names, turns: turns)
    }

    private func handFanStage(availableSize: CGSize) -> some View {
        let cards = deckCards
        let start = safeFocusedIndex
        let horizontal = verticalSizeClass == .compact
        let layout = horizontal ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 14))
        let reserved: CGFloat = horizontal ? 90 : 190
        let maxFanWidthByHeight = max(60, min((availableSize.height - reserved) * 0.75, availableSize.height * 0.42))
        let miniWidth = min(maxFanWidthByHeight, min(250, max(168, availableSize.width * 0.56)))
        let miniHeight = miniWidth * (4.0 / 3.0)
        let fanWidth = horizontal ? availableSize.width * 0.5 : availableSize.width
        let spreadStep = min(84, max(54, (fanWidth - miniWidth) / CGFloat(max(2, min(cards.count, 5)))))
        // Keep the original fan spread after moving rotation to the centre.
        // This way one point of horizontal drag moves the image one point.
        let step = spreadStep + (reduceMotion ? 0 : miniHeight * sin(CGFloat.pi * 9.5 / 180) / 2)

        return StoryHandFanDrag(start: start, count: cards.count, step: step, settle: { landing in
            if landing.drawsCard {
                drawCard(cards[start])
            } else {
                selectFocusedIndex(landing.index)
            }
        }) { position in
            layout {
                fanHeader(cards, activeIdx: position.index)
                let window = max(0, position.index - 2)..<min(cards.count, position.index + 3)
                ZStack {
                    ForEach(window, id: \.self) { index in
                        let card = cards[index]
                        let delta = CGFloat(index) - position.center
                        let distance = abs(delta)
                        let isFocused = index == position.index
                        let lift = max(0, 1 - distance)
                        let scale = max(0.82, 0.96 - distance * 0.045) + lift * 0.12

                        fanMiniCard(card, width: miniWidth, height: miniHeight, isFocused: isFocused, leading: index < position.index)
                            .matchedGeometryEffect(id: card.id, in: cardMotion, properties: reduceMotion ? [] : .frame)
                            .scaleEffect(scale)
                            .rotationEffect(.degrees(reduceMotion ? 0 : Double(delta) * 9.5))
                            .offset(x: delta * step, y: distance * distance * 14 - lift * 26)
                            .zIndex(-Double(distance))
                            .onTapGesture {
                                if isFocused {
                                    drawCard(card)
                                } else {
                                    selectFocusedIndex(index)
                                }
                            }
                            .accessibilityIdentifier("story.handDeck.card.\(index)")
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: miniHeight + 68)
                .contentShape(Rectangle())
                .padding(.bottom, 22)
            }
        }
        .id((choice ?? inventory?.initialScope)?.rawValue)
    }

    @ViewBuilder private func fanHeader(_ cards: [DeckCard], activeIdx: Int) -> some View {
        if cards.indices.contains(activeIdx) {
            let focusedCard = cards[activeIdx]
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(focusedCard.displayName)
                        .font(.system(.headline, design: .serif).weight(.bold))
                        .foregroundStyle(Color.white)
                        .lineLimit(deckTypeSize.isAccessibilitySize ? 2 : 1)
                    let last = latestMention[focusedCard.id] ?? 0
                    Text(last > 0 ? "\(cardBadgeTitle(for: focusedCard)) · 第 \(last) 幕提及" : cardSubtitle(for: focusedCard))
                        .font(.caption2)
                        .foregroundStyle(Color.white.opacity(0.8))
                        .lineLimit(1)
                }
                .accessibilityElement(children: .combine)
                .accessibilityValue("第 \(activeIdx + 1) 张，共 \(cards.count) 张")
                .accessibilityAdjustableAction { direction in
                    switch direction {
                    case .increment: selectFocusedIndex(activeIdx + 1)
                    case .decrement: selectFocusedIndex(activeIdx - 1)
                    @unknown default: break
                    }
                }
                Spacer(minLength: 6)
                Button {
                    drawCard(focusedCard)
                } label: {
                    let label = Label("抽牌细看", systemImage: StorySafeSymbol.resolved("rectangle.portrait.and.arrow.right", fallback: "arrow.up"))
                    ViewThatFits(in: .horizontal) {
                        label
                        label.labelStyle(.iconOnly)
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.black.opacity(0.92))
                    .padding(.horizontal, 13)
                    .padding(.vertical, 7)
                    .background(controlAccent, in: Capsule())
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(StoryDeckButtonStyle())
                .accessibilityLabel("抽牌细看")
                .accessibilityValue("\(focusedCard.displayName)，第 \(activeIdx + 1) 张，共 \(cards.count) 张")
                .accessibilityIdentifier("story.handDeck.drawFocused")
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Color.black.opacity(0.54), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(controlAccent.opacity(0.45), lineWidth: 0.8)
                    .allowsHitTesting(false)
            }
            .padding(.horizontal, 20)
        }
    }

    private func fanMiniCard(_ card: DeckCard, width: CGFloat, height: CGFloat, isFocused: Bool, leading: Bool) -> some View {
        let tint = cardAccent(for: card)
        return ZStack(alignment: .bottomLeading) {
            portraitImageOrMonogram(name: card.displayName, imagePath: card.imagePath, tint: tint, maxPixelSize: Int(height * UIScreen.main.scale))
            if isFocused {
                StoryPortraitTitle(name: card.displayName, badge: cardBadgeTitle(for: card), identity: "")
            } else {
                Color.black.opacity(0.26)
                Text(card.displayName.prefix(5).map { String($0) }.joined(separator: "\n"))
                    .font(.system(.caption, design: .serif).weight(.semibold))
                    .foregroundStyle(.white).multilineTextAlignment(.center)
                    .padding(7).background(.black.opacity(0.36), in: RoundedRectangle(cornerRadius: 6))
                    .padding(9)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: leading ? .topLeading : .topTrailing)
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    isFocused ? tint : tint.opacity(0.45),
                    lineWidth: isFocused ? 0.8 : 0.5
                )
                .allowsHitTesting(false)
        }
        .shadow(
            color: Color.black.opacity(isFocused ? 0.25 : 0.12),
            radius: isFocused ? 9 : 4,
            x: 0,
            y: isFocused ? 8 : 4
        )
    }

    // MARK: - Centered Drawn 3:4 Card Stage

    private func drawnCardStage(_ card: DeckCard, availableSize: CGSize) -> some View {
        let maxWidthByHeight = max(1, (availableSize.height - 58 - 14) * 0.75)
        let cardWidth = min(max(1, availableSize.width - 28), min(420, maxWidthByHeight))
        let barWidth = min(420, max(1, availableSize.width - 28))
        let tint = cardAccent(for: card)

        return VStack(spacing: 14) {
            StoryCollectible3DCard(
                isFlipped: $isDrawnCardFlipped,
                borderTint: tint,
                isDarkSurface: appearance.isDarkSurface, worldMotif: style.worldMotif, highlightedOnDraw: true,
                portraitPath: card.imagePath, onOpenPortrait: { image in
                    guard drawnCardID == card.id, !isDrawnCardFlipped else { return }
                    fullscreenImage = image
                }
            ) {
                drawnCardFront(card, tint: tint)
            } back: {
                drawnCardBack(card, tint: tint)
            }
            .id(card.id)
            .frame(width: cardWidth)
            .matchedGeometryEffect(id: card.id, in: cardMotion, properties: reduceMotion ? [] : .frame)
            .simultaneousGesture(DragGesture(minimumDistance: 20).onEnded { value in
                guard drawnCardID == card.id else { return }
                // Reserve vertical drags on the back for the scrollable dossier.
                if deckCards.count > 1,
                   abs(value.translation.width) > 64,
                   abs(value.translation.width) > abs(value.translation.height) * 1.5 {
                    stepDrawnCard(by: value.translation.width < 0 ? 1 : -1)
                    return
                }
                guard !isDrawnCardFlipped || value.startLocation.y < 64,
                      value.translation.height > 64, value.translation.height > abs(value.translation.width) * 1.4 else { return }
                returnDrawnCardToHand()
            })
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("story.handDeck.drawnCard")

            HStack(spacing: 0) {
                deckAction("调用", icon: "at") { onDismiss(); onCallCharacter(card.displayName) }
                    .accessibilityIdentifier("story.handDeck.callCharacter")
                deckAction(isDrawnCardFlipped ? "正面" : "翻面", icon: "rectangle.2.swap") {
                    StoryHaptics.cardTick()
                    isDrawnCardFlipped.toggle()
                }
                .accessibilityIdentifier("story.handDeck.flipDrawn")
                deckAction(card.imagePath == nil ? "绘制" : "重画", icon: "paintbrush") {
                    if let person = card.subject { panel = .portrait(person) }
                }
                .disabled(card.subject == nil)
                .accessibilityIdentifier("story.handDeck.regeneratePortrait")
                if isProtagonistCard(card) {
                    deckAction("编辑", icon: "pencil") {
                        if let persona = session.profile?.cast?.activePersona, !persona.usesCharacterProfile {
                            panel = .roster(persona.id)
                        } else {
                            onDismiss()
                            onOpenProfileEditor()
                        }
                    }
                        .accessibilityIdentifier("story.handDeck.editProfile")
                } else {
                    deckAction("档案", icon: "person") { panel = .roster(card.visualSheet?.id) }
                        .accessibilityIdentifier("story.handDeck.person")
                }
                deckAction("归位", icon: "rectangle.stack") { returnDrawnCardToHand() }
                    .accessibilityIdentifier("story.handDeck.returnToHand")
            }
            .padding(.horizontal, 6)
            .frame(width: barWidth, height: 58)
            .background {
                ZStack {
                    if !solidBackdrop { Rectangle().fill(.ultraThinMaterial) }
                    Color.black.opacity(solidBackdrop ? 0.94 : 0.76)
                }
                .clipShape(Capsule())
            }
            .overlay { Capsule().strokeBorder(Color.white.opacity(0.2), lineWidth: 0.6).allowsHitTesting(false) }
        }
        .accessibilityAction(named: Text("上一张角色卡")) { if deckCards.count > 1 { stepDrawnCard(by: -1) } }
        .accessibilityAction(named: Text("下一张角色卡")) { if deckCards.count > 1 { stepDrawnCard(by: 1) } }
    }

    private func deckAction(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: StorySafeSymbol.resolved(icon, fallback: "circle"))
                    .font(.system(size: 15, weight: .medium)).frame(height: 18).accessibilityHidden(true)
                Text(title).font(.system(size: 10.5, weight: .semibold)).lineLimit(1)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: 48)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    @ViewBuilder
    private func drawnCardFront(_ card: DeckCard, tint: Color) -> some View {
        ZStack(alignment: .bottomLeading) {
            portraitImageOrMonogram(
                name: card.displayName,
                imagePath: card.imagePath,
                tint: tint,
                maxPixelSize: StoryLocalImageCache.cardPixels
            )

            StoryPortraitTitle(name: card.displayName, badge: cardBadgeTitle(for: card), identity: cardSummaryLine(for: card))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(cardBackdropGradient)
    }

    // Keep the fixed heading separate from the scrollable controls. The card
    // already owns the physical double tap on either face.
    private func backHeading(_ card: DeckCard, tint: Color) -> some View {
        let relation = cardBadgeTitle(for: card)
        let mention = latestMention[card.id] ?? 0
        let detail = mention > 0 ? "\(relation)，第 \(mention) 幕提及" : relation
        return StoryPortraitHeader(name: card.displayName, relation: relation, sheet: card.visualSheet,
                                   turns: [], tint: isProtagonistCard(card) ? tint : appearance.foreground,
                                   motif: style.worldMotif, knownMention: mention)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(card.displayName)，\(detail)，角色卡背面")
            .accessibilityAddTraits([.isHeader, .isButton])
            .accessibilityHint("翻回正面")
            .accessibilityAction(.default) {
                guard drawnCardID == card.id, isDrawnCardFlipped else { return }
                StoryHaptics.cardTick()
                isDrawnCardFlipped = false
            }
            .accessibilityIdentifier("story.handDeck.back")
    }

    private func dossierHeading(_ title: String) -> some View {
        Text(title)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(appearance.foreground)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private func drawnCardBack(_ card: DeckCard, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            backHeading(card, tint: tint)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 9) {
                    if let sheet = card.visualSheet {
                        Button { panel = .roster(sheet.id) } label: {
                            Label("完整档案与经历", systemImage: "person.text.rectangle")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(goldAccent)
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("story.handDeck.fullProfile")
                        StoryPortraitStatusLine(sessionID: session.id, sheet: sheet, appearance: appearance)
                        dossierRow(label: "身份", value: sheet.dossier.identityDescription)
                        dossierRow(label: "来历", value: sheet.dossier.describe([.faction, .realm, .identity]))
                    }
                    switch card {
                    case .protagonist(_, _, let person):
                        let sheet = person?.sheet
                        let profile = session.profile?.cast?.activePersona?.usesCharacterProfile == false
                            || sheet?.bodyIdentity != nil ? nil : session.profile
                        if let attrs = profile?.attributes, attrs.enabled {
                            StoryAttributeRadarView(
                                attributes: attrs,
                                appearance: appearance,
                                goldAccent: goldAccent
                            )
                        }
                        let traits = (profile?.pickedTraits ?? []) + (profile?.rolledTraits ?? [])
                        if !traits.isEmpty {
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 100), spacing: 6)], alignment: .leading, spacing: 6) {
                                ForEach(traits) { trait in
                                    Text("\(trait.tier.title)·\(trait.name)")
                                        .font(.caption2.weight(.semibold))
                                        .fixedSize(horizontal: false, vertical: true)
                                        .foregroundStyle(goldAccent)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(goldAccent.opacity(0.15), in: RoundedRectangle(cornerRadius: 10))
                                }
                            }
                        }
                        DisclosureGroup {
                            if let polished = profile?.polishedDossier { dossierRow(label: "小传", value: polished) }
                            if let realm = profile?.realm, !realm.name.isEmpty {
                                dossierRow(label: "境界", value: realm.summary.isEmpty ? realm.name : "\(realm.name)（\(realm.summary)）")
                            }
                            dossierRow(label: "身份与立场", value: sheet?.dossier.identity ?? "")
                            dossierRow(label: "性格与腔调", value: sheet?.dossier.personality ?? "")
                            dossierRow(label: "出身来历", value: sheet?.dossier.past ?? "")
                            dossierRow(label: "入场契机", value: profile?.entryHook ?? "")
                            if let anchor = sheet?.appearanceAnchor { dossierRow(label: "外貌锚点", value: anchor) }
                        } label: {
                            dossierHeading("人物小传与档案")
                        }
                    case .supporting(let person):
                        let sheet = person.sheet
                        dossierRow(label: "当前羁绊", value: "\(sheet.favorabilityTier.displayTitle) · \(sheet.favorabilityTier.promptDescription)")
                        dossierRow(label: "最新印象", value: sheet.favorabilityImpression)
                        dossierRow(label: "变动原因", value: sheet.favorabilityReason)
                        dossierRow(label: "最近变化", value: sheet.lastChangeNote)
                        DisclosureGroup {
                            dossierRow(label: "外貌锚点", value: sheet.appearanceTokens)
                            dossierRow(label: "常驻装束", value: sheet.outfitTokens)
                            dossierRow(label: "武器与随身物", value: sheet.weaponAndPropsTokens)
                        } label: {
                            dossierHeading("更多形象设定")
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        }
        .padding(19)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .foregroundStyle(appearance.foreground)
        .tint(goldAccent)
        .background(cardBackdropGradient)
    }

    // MARK: - Helpers & Actions

    private var cardBackdropGradient: LinearGradient {
        LinearGradient(
            colors: appearance.isDarkSurface
                ? [Color(red: 0.11, green: 0.12, blue: 0.16), Color(red: 0.08, green: 0.09, blue: 0.12)]
                : [appearance.surface, appearance.subtleSurface.opacity(0.82)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    @ViewBuilder
    private func portraitImageOrMonogram(
        name: String,
        imagePath: String?,
        tint: Color,
        maxPixelSize: Int
    ) -> some View {
        let monogram = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1))
        StoryCachedLocalImageView(
            path: imagePath,
            maxPixelSize: maxPixelSize,
            alignment: .top
        ) {
            ZStack {
                LinearGradient(
                    colors: [
                        tint.opacity(appearance.isDarkSurface ? 0.36 : 0.26),
                        appearance.isDarkSurface
                            ? Color(red: 0.09, green: 0.10, blue: 0.14)
                            : Color(red: 0.90, green: 0.86, blue: 0.78)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                StoryWorldSeal(motif: style.worldMotif, tint: tint, size: 22).offset(y: 40)
                Text(monogram.isEmpty ? "角" : monogram)
                    .font(.system(size: 32, weight: .bold, design: .serif))
                    .foregroundStyle(tint)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }

    @ViewBuilder
    private func dossierRow(label: String, value: String) -> some View {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(appearance.secondary)
                Text(trimmed)
                    .font(.caption)
                    .foregroundStyle(appearance.foreground)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func isProtagonistCard(_ card: DeckCard) -> Bool {
        if case .protagonist = card { return true }
        return false
    }

    private func cardAccent(for card: DeckCard) -> Color {
        switch card {
        case .protagonist:
            return goldAccent
        case .supporting(let person):
            switch person.sheet.favorabilityTier {
            case .hostile: return Color(red: 0.86, green: 0.28, blue: 0.28)
            case .wary: return Color(red: 0.84, green: 0.56, blue: 0.24)
            case .stranger: return appearance.secondary
            case .friendly: return Color(red: 0.28, green: 0.68, blue: 0.54)
            case .trusted: return appearance.accent
            case .intimate: return Color(red: 0.90, green: 0.44, blue: 0.62)
            }
        }
    }

    private func cardBadgeTitle(for card: DeckCard) -> String {
        switch card {
        case .protagonist: return "主角"
        case .supporting(let person):
            let dossier = person.sheet.dossier
            if dossier.life == .missing || dossier.life == .rumoredDead { return dossier.life.title }
            if dossier.companionship == .departed { return dossier.companionship.title }
            if dossier.presence == .away || dossier.presence == .longAbsent { return dossier.presence.title }
            return person.sheet.favorabilityTier.displayTitle
        }
    }

    private func cardSubtitle(for card: DeckCard) -> String {
        switch card {
        case .protagonist(_, _, let person):
            let parts = [person?.sheet.dossier.gender, person?.sheet.dossier.age, person?.sheet.dossier.realm]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            return parts.isEmpty ? "本局主角 · 3:4 收藏卡" : parts.joined(separator: " · ")
        case .supporting(let person):
            let sheet = person.sheet
            let tag = sheet.roleTag.trimmingCharacters(in: .whitespacesAndNewlines)
            return tag.isEmpty ? cardBadgeTitle(for: card) : "\(cardBadgeTitle(for: card)) · \(tag)"
        }
    }

    private func cardSummaryLine(for card: DeckCard) -> String {
        if let sheet = card.visualSheet {
            let d = sheet.dossier
            let social = [d.faction, d.identity.isEmpty ? sheet.roleTag : d.identity].filter { !$0.isEmpty }
            if !social.isEmpty { return social.joined(separator: " · ") }
        }
        return cardSubtitle(for: card)
    }

    private func handleScrimTap() {
        StoryHaptics.selection()
        if drawnCardID != nil {
            returnDrawnCardToHand()
        } else {
            onDismiss()
        }
    }

    private func selectFocusedIndex(_ index: Int) {
        guard deckCards.indices.contains(index), index != focusedIndex else { return }
        StoryHaptics.cardTick()
        if reduceMotion {
            focusedIndex = index
        } else {
            withAnimation(.spring(response: 0.34, dampingFraction: 0.82)) {
                focusedIndex = index
            }
        }
    }

    private func drawCard(_ card: DeckCard) {
        let index = safeFocusedIndex
        guard let inventory, inventory.sessionID == session.id else { return }
        let target = deckCards[index].id == card.id ? index : inventory.index(of: card, scope: choice ?? inventory.initialScope)
        guard let target else { return }
        StoryHaptics.selection()
        let action = {
            focusedIndex = target
            isDrawnCardFlipped = false
            drawnCardID = card.id
        }
        if reduceMotion {
            action()
        } else {
            withAnimation(.spring(response: 0.36, dampingFraction: 0.84)) {
                action()
            }
        }
    }

    private func returnDrawnCardToHand() {
        let action = {
            isDrawnCardFlipped = false
            drawnCardID = nil
        }
        if reduceMotion {
            action()
        } else {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) {
                action()
            }
        }
    }

    private func stepDrawnCard(by delta: Int) {
        guard !deckCards.isEmpty else { return }
        let nextIndex = (safeFocusedIndex + delta + deckCards.count) % deckCards.count
        StoryHaptics.cardTick()
        let action = {
            focusedIndex = nextIndex
            isDrawnCardFlipped = false
            drawnCardID = deckCards[nextIndex].id
        }
        if reduceMotion {
            action()
        } else {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.84)) {
                action()
            }
        }
    }

    nonisolated private static func loadCards(_ request: DeckRequest, session: StorySession) async -> DeckInventory {
        let saved = StoryCharacterVisualStore.load(sessionID: request.sessionID)
        let sheets = StoryPeople.project(session: session, sheets: saved)
        let names = StoryPeople.unambiguousNames(in: sheets)
        let hand = StoryPeople.handSelection(sheets)
        let preference = UserDefaults.standard.string(forKey: StoryPeople.HandScope.preferenceKey(sessionID: request.sessionID))
        var cards: [DeckCard] = [.protagonist(request.sessionID, request.roleName, nil)]
        var positions: [UUID: Int] = [:]
        for sheet in hand.common {
            if Task.isCancelled { break }
            let subject = Subject(sheet: sheet, names: names[sheet.id] ?? [])
            if sheet.isProtagonist { cards[0] = .protagonist(request.sessionID, request.roleName, subject) }
            else {
                positions[sheet.id] = cards.count
                cards.append(.supporting(subject))
            }
        }
        var collection = cards
        for sheet in hand.others {
            if Task.isCancelled { break }
            positions[sheet.id] = collection.count
            collection.append(.supporting(Subject(sheet: sheet, names: names[sheet.id] ?? [])))
        }
        return DeckInventory(sessionID: request.sessionID, common: cards, collection: collection,
                             initialScope: hand.scope(preference: preference), positions: positions)
    }
}
